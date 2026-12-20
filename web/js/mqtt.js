// SpanSend Web - Minimal MQTT 3.1.1 over WebSocket client (compatible with lib/signal.dart Mailbox)
import {
  asciiDecode,
  asciiEncode,
  findTopic,
  inboxTopic,
  secret,
  utf8Decode,
  utf8Encode,
  validId,
} from './crypto.js?v=1.0.2';

function mqttString(str) {
  const b = utf8Encode(str);
  const out = new Uint8Array(2 + b.length);
  out[0] = (b.length >> 8) & 0xff;
  out[1] = b.length & 0xff;
  out.set(b, 2);
  return out;
}

function concatBytes(...parts) {
  let len = 0;
  for (const p of parts) len += p.length;
  const out = new Uint8Array(len);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.length;
  }
  return out;
}

function mqttFrame(headerByte, payload) {
  let n = payload.length;
  const prefix = [headerByte];
  do {
    let part = n % 128;
    n = Math.floor(n / 128);
    prefix.push(n > 0 ? part | 128 : part);
  } while (n !== 0);
  return concatBytes(new Uint8Array(prefix), payload);
}

export class Mailbox {
  constructor(identity, {
    url = 'wss://relay.minicastai.com/mqtt',
    username = '',
    password = '',
    onSignal,
    onStatus,
  }) {
    this.identity = identity;
    this.url = url;
    this.username = String(username || '').trim();
    this.password = String(password || '');
    this.onSignal = onSignal;
    this.onStatus = onStatus;

    this.alias = '';
    this._candidate = '';
    this._queries = new Map();
    this._checks = new Set();
    this._rate = new Map();
    this._number = 16;

    this._ws = null;
    this._timer = null;
    this._retry = null;
    this._probe = null;
    this._challenge = null;
    this._lastCheck = 0;
    this._lastRx = Date.now();

    this.closed = false;
    this.online = false;
    this.connecting = false;
    this.gen = 0;
    this.attempts = 0;
    this._buffer = new Uint8Array(0);
    this._rxChain = Promise.resolve();
    this._txChain = Promise.resolve();
    this._queued = 0;
  }

  get _watch() {
    return this.alias || this._candidate || null;
  }

  setConfig({ url, username = '', password = '' }) {
    const nextUrl = String(url || '').trim() || 'wss://relay.minicastai.com/mqtt';
    const nextUser = String(username || '').trim();
    const nextPass = String(password || '');
    if (this.url === nextUrl && this.username === nextUser && this.password === nextPass) return;
    this.url = nextUrl;
    this.username = nextUser;
    this.password = nextPass;
    if (!this.closed) this.networkChanged();
  }

  setUrl(newUrl) {
    this.setConfig({ url: newUrl, username: this.username, password: this.password });
  }

  _ticket() {
    this._number = (this._number % 62000) + 1;
    return this._number;
  }

  _write(headerByte, payload) {
    if (!this._ws || this._ws.readyState !== WebSocket.OPEN) return;
    try {
      this._ws.send(mqttFrame(headerByte, payload));
    } catch {
      this._fail(this.gen);
    }
  }

  _sub(name, enable) {
    if (!this.online || !name) return;
    const n = this._ticket();
    const topicBytes = mqttString(findTopic(name));
    const head = new Uint8Array([n >> 8, n & 0xff]);
    const payload = enable
      ? concatBytes(head, topicBytes, new Uint8Array([0]))
      : concatBytes(head, topicBytes);
    this._write(enable ? 0x82 : 0xa2, payload);
  }

  bind(name) {
    const old = this._watch;
    this.alias = name || '';
    this._candidate = '';
    if (old !== this.alias) {
      if (old) this._sub(old, false);
      if (this.alias) this._sub(this.alias, true);
    }
  }

  _answer(packetBytes) {
    if (packetBytes.length > 180 || !this._watch) return;
    try {
      const q = JSON.parse(utf8Decode(packetBytes));
      const id = q.from;
      const stamp = q.stamp;
      if (typeof stamp !== 'string' || stamp.length !== 20 || !validId(id)) return;
      if (id === this.identity.id) {
        if (this._queries.has(stamp)) this._checks.add(stamp);
        return;
      }
      if (!this.alias && q.claim !== true) return;
      if (!this.alias && id < this.identity.id) return;
      const now = Date.now();
      for (const [k, t] of this._rate) {
        if (now - t > 5000) this._rate.delete(k);
      }
      const rk = `${id}:${stamp}`;
      if (this._rate.size >= 30 || this._rate.has(rk)) return;
      this._rate.set(rk, now);
      this.send(id, { t: 'found', stamp });
    } catch {
      // ignore malformed discovery query
    }
  }

  async lookup(name, { claim = false } = {}) {
    if (!this.online || this.closed) throw new Error('Connecting to signaling server, please retry');
    if (claim && (this.alias || this._candidate)) throw new Error('Account already registered');
    const epoch = this.gen;
    const token = secret();
    const found = new Set();
    this._queries.set(token, found);
    if (claim) {
      this._candidate = name;
      this._sub(name, true);
    }
    try {
      const body = utf8Encode(JSON.stringify({ from: this.identity.id, stamp: token, claim }));
      const packet = concatBytes(mqttString(findTopic(name)), body);
      this._write(0x30, packet);
      await new Promise((r) => setTimeout(r, 850));
      if (found.size === 0 && this.online && this.gen === epoch) {
        this._write(0x30, packet);
      }
      await new Promise((r) => setTimeout(r, 1350));
      if (!this.online || this.gen !== epoch || (claim && !this._checks.has(token))) {
        throw new Error('Signaling connection unstable, please retry');
      }
      return found;
    } finally {
      this._checks.delete(token);
      this._queries.delete(token);
      if (claim) {
        this._sub(name, false);
        this._candidate = '';
      }
    }
  }

  verifyInbox() {
    if (this.closed || !this.online || this._probe) return;
    const now = Date.now();
    if (Math.abs(now - this._lastCheck) < 25000) return;
    this._lastCheck = now;
    const epoch = this.gen;
    const challenge = `LX?${secret()}`;
    this._challenge = challenge;
    this._probe = setTimeout(() => {
      if (this.gen !== epoch || this.closed || this._challenge !== challenge) return;
      this.networkChanged();
    }, 7000);
    this._write(0x30, concatBytes(mqttString(inboxTopic(this.identity.id)), asciiEncode(challenge)));
  }

  _verified() {
    this._challenge = null;
    if (this._probe) {
      clearTimeout(this._probe);
      this._probe = null;
    }
    this._lastCheck = Date.now();
  }

  maintain() {
    if (this.closed || this.connecting) return;
    if (!this.online) {
      this.start();
    } else if (Date.now() - this._lastRx > 45000) {
      this.networkChanged();
    }
  }

  networkChanged() {
    if (this.closed) return;
    this._fail(this.gen);
    this.start();
  }

  close() {
    this.closed = true;
    this._fail(this.gen);
  }

  _fail(token) {
    if (this.gen !== token) return;
    this.gen++;
    this._verified();
    this._lastCheck = 0;
    if (this._timer) { clearInterval(this._timer); clearTimeout(this._timer); this._timer = null; }
    if (this._retry) { clearTimeout(this._retry); this._retry = null; }
    this.connecting = false;
    this._buffer = new Uint8Array(0);
    const ws = this._ws;
    this._ws = null;
    if (ws) {
      try { ws.onopen = ws.onmessage = ws.onerror = ws.onclose = null; ws.close(); } catch {}
    }
    const wasOnline = this.online;
    this.online = false;
    if (wasOnline && !this.closed && this.onStatus) this.onStatus(false);
    if (!this.closed) {
      this._retry = setTimeout(() => this.start(), this.attempts > 3 ? 12000 : 3500);
    }
  }

  start() {
    if (this.closed || this.online || this.connecting) return;
    if (this._retry) { clearTimeout(this._retry); this._retry = null; }
    this.connecting = true;
    const token = ++this.gen;
    this.attempts++;
    this._timer = setTimeout(() => this._fail(token), 12000);
    try {
      const ws = new WebSocket(this.url, ['mqtt']);
      ws.binaryType = 'arraybuffer';
      this._ws = ws;
      ws.onopen = () => {
        if (token !== this.gen) { ws.close(); return; }
        const hasUser = this.username.length > 0;
        const hasPass = hasUser && this.password.length > 0;
        const flags = 2 | (hasUser ? 0x80 : 0) | (hasPass ? 0x40 : 0);
        const parts = [
          mqttString('MQTT'),
          new Uint8Array([4, flags, 0, 45]),
          mqttString(`mc${secret(12)}`),
        ];
        if (hasUser) parts.push(mqttString(this.username));
        if (hasPass) parts.push(mqttString(this.password));
        this._write(0x10, concatBytes(...parts));
      };
      ws.onmessage = (ev) => {
        if (token !== this.gen) return;
        try {
          this._parse(new Uint8Array(ev.data), token);
        } catch {
          this._fail(token);
        }
      };
      ws.onerror = () => this._fail(token);
      ws.onclose = () => this._fail(token);
    } catch {
      this._fail(token);
    }
  }

  _parse(chunk, token) {
    this._buffer = concatBytes(this._buffer, chunk);
    while (this._buffer.length > 1 && token === this.gen) {
      let n = 0;
      let pos = 1;
      let shift = 0;
      while (true) {
        if (pos >= this._buffer.length) return;
        const v = this._buffer[pos++];
        n |= (v & 127) << shift;
        if (n > 30000 || pos > 4) throw new Error('MQTT packet too large');
        if (v < 128) break;
        shift += 7;
      }
      if (pos + n > this._buffer.length) return;
      const type = this._buffer[0] >> 4;
      const b = this._buffer.slice(pos, pos + n);
      this._buffer = this._buffer.slice(pos + n);
      this._lastRx = Date.now();

      if (type === 2) {
        // CONNACK
        if (b[1] !== 0) throw new Error(`MQTT CONNACK rejected: ${b[1]}`);
        const subPayload = concatBytes(
          new Uint8Array([0, 1]),
          mqttString(inboxTopic(this.identity.id)),
          new Uint8Array([0])
        );
        this._write(0x82, subPayload);
      } else if (type === 9) {
        // SUBACK
        if (b[2] !== 0) throw new Error('MQTT SUBACK failed');
        if (b[0] !== 0 || b[1] !== 1) continue;
        this.connecting = false;
        this.online = true;
        this.attempts = 0;
        if (this._timer) { clearTimeout(this._timer); clearInterval(this._timer); }
        this._timer = setInterval(() => {
          if (Date.now() - this._lastRx > 53000) {
            this._fail(token);
          } else {
            this._write(0xc0, new Uint8Array(0));
          }
        }, 21000);
        if (this._watch) this._sub(this._watch, true);
        if (this.onStatus) this.onStatus(true);
      } else if (type === 3 && this._queued < 100) {
        // PUBLISH (QoS 0)
        const topicLen = (b[0] << 8) | b[1];
        const offset = 2 + topicLen;
        if (offset >= b.length) continue;
        const path = utf8Decode(b.subarray(2, offset));
        const body = b.subarray(offset);
        if (this._watch && path === findTopic(this._watch)) {
          this._answer(body);
          continue;
        }
        if (path !== inboxTopic(this.identity.id)) continue;
        if (body.length < 75) {
          if (this._challenge && body.length === this._challenge.length && asciiDecode(body) === this._challenge) {
            this._verified();
          }
          continue;
        }
        this._queued++;
        const copy = body.slice();
        this._rxChain = this._rxChain.then(async () => {
          try {
            const { from, event } = await this.identity.open(copy);
            if (!this.closed && this.gen === token) {
              this._verified();
              if (event.t === 'found') {
                this._queries.get(event.stamp)?.add(from);
              } else if (this.onSignal) {
                this.onSignal(from, event);
              }
            }
          } catch {
            // ignore undecryptable / replayed / stale frames
          } finally {
            this._queued--;
          }
        });
      }
    }
  }

  send(to, msg) {
    if (!this.online) return Promise.resolve();
    const epoch = this.gen;
    this._txChain = this._txChain.then(async () => {
      try {
        if (epoch !== this.gen || this.closed) return;
        const payload = await this.identity.seal(to, msg);
        if (this.online && !this.closed && epoch === this.gen && payload.length <= 24000) {
          this._write(0x30, concatBytes(mqttString(inboxTopic(to)), payload));
        }
      } catch {
        // ignore send errors
      }
    });
    return this._txChain;
  }
}
