// SpanSend Web - WebRTC P2P engine (wire-compatible with lib/direct.dart + LotusRtc.kt + FileLane.kt)
import {
  asciiDecode,
  asciiEncode,
  b64Decode,
  b64Encode,
  secret,
  utf8Decode,
  utf8Encode,
} from './crypto.js?v=1.0.2';
import { Mailbox } from './mqtt.js?v=1.0.2';

const FILE_LANE_LABEL = 'lotus-files-3';
const PRIMARY_CHUNK = 12000;
const FAST_CHUNK = 48 * 1024;
const MAX_PRIMARY_FRAME = 427000;
const MAX_FAST_FRAME = 294941;
const RELAY_FALLBACK_MS = 6000;
const RELAY_INLINE_MAX = 16500;
const RELAY_PART_CHUNK = 12000;
const RELAY_PART_DELAY_MS = 45;

export function encodeFileBlock(mid, offset, bytes) {
  const raw = new Uint8Array(29 + bytes.length);
  raw[0] = 0xf1;
  raw.set(asciiEncode(mid), 1);
  new DataView(raw.buffer).setBigInt64(21, BigInt(offset), false);
  raw.set(bytes, 29);
  return raw;
}

export function decodeFileBlock(raw) {
  if (raw.length <= 29 || raw[0] !== 0xf1) throw new Error('Invalid binary fileBlock');
  const mid = asciiDecode(raw.subarray(1, 21));
  const offset = Number(new DataView(raw.buffer, raw.byteOffset, raw.byteLength).getBigInt64(21, false));
  const data = raw.subarray(29);
  return { t: 'fileBlock', id: mid, offset, data };
}

function concatChunks(chunks, totalLen) {
  const out = new Uint8Array(totalLen);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.length;
  }
  return out;
}

function parseCandidateMeta(candStr) {
  const s = String(candStr || '');
  const typMatch = s.match(/\btyp\s+(host|srflx|prflx|relay)\b/i);
  const type = typMatch ? typMatch[1].toLowerCase() : 'other';
  const parts = s.trim().split(/\s+/);
  const ip = parts[4] || '';
  const port = parts[5] || '';
  const proto = (parts[2] || '').toLowerCase();
  const family = ip.includes(':') ? 'ipv6' : ip.endsWith('.local') ? 'mdns' : ip ? 'ipv4' : 'unknown';
  return { type, family, proto, ip, port };
}

class PeerSession {
  constructor(owner, peerId, sid, offerer, iceServers, iceTransportPolicy = 'all') {
    this.owner = owner;
    this.peerId = peerId;
    this.sid = sid;
    this.offerer = offerer;
    this.iceTransportPolicy = iceTransportPolicy;
    this.closed = false;
    this.remoteSet = false;
    this.localSdpSent = false;
    this.earlyIce = [];
    this.pendingLocalIce = [];
    this.startedAt = Date.now();
    this.localCands = [];
    this.remoteCands = [];

    this.pc = new RTCPeerConnection({ iceServers, iceCandidatePoolSize: 2, iceTransportPolicy });
    this.primary = null;
    this.primaryRxChunks = [];
    this.primaryRxLen = 0;

    this.fileOut = null;
    this.fileOutTried = false;
    this.fileOutAcked = false;
    this.fileIn = null;
    this.fileInChunks = [];
    this.fileInLen = 0;

    this._setupPc();
  }

  _setupPc() {
    const pc = this.pc;
    pc.onicecandidate = (ev) => {
      if (this.closed || !ev.candidate || !ev.candidate.candidate) return;
      this.localCands.push(parseCandidateMeta(ev.candidate.candidate));
      this.owner._onSessionDiag(this.peerId, this.sid);
      const payload = {
        epoch: 0,
        kind: 'ice',
        sdp: ev.candidate.candidate,
        line: ev.candidate.sdpMLineIndex ?? 0,
        mid: ev.candidate.sdpMid ?? '0',
      };
      if (this.localSdpSent) {
        this.owner._onSessionSignal(this.peerId, this.sid, payload);
      } else {
        this.pendingLocalIce.push(payload);
      }
    };

    pc.onicegatheringstatechange = () => {
      if (!this.closed) this.owner._onSessionDiag(this.peerId, this.sid);
    };

    pc.oniceconnectionstatechange = () => {
      if (this.closed) return;
      this.owner._onSessionDiag(this.peerId, this.sid);
      const st = pc.iceConnectionState;
      if (st === 'failed' || st === 'closed') {
        this.owner._onSessionDown(this.peerId, this.sid);
      } else if (st === 'disconnected') {
        this.owner._onSessionUnstable(this.peerId, this.sid);
      }
    };

    pc.onconnectionstatechange = () => {
      if (this.closed) return;
      this.owner._onSessionDiag(this.peerId, this.sid);
      const st = pc.connectionState;
      if (st === 'failed' || st === 'closed') {
        this.owner._onSessionDown(this.peerId, this.sid);
      } else if (st === 'disconnected') {
        this.owner._onSessionUnstable(this.peerId, this.sid);
      }
    };

    pc.ondatachannel = (ev) => {
      if (this.closed) { try { ev.channel.close(); } catch {} return; }
      const ch = ev.channel;
      if (ch.label === FILE_LANE_LABEL) {
        this._attachFileIn(ch);
      } else if (!this.primary) {
        this._attachPrimary(ch);
      } else {
        try { ch.close(); } catch {}
      }
    };
  }

  _flushLocalIce() {
    this.localSdpSent = true;
    const queued = this.pendingLocalIce.splice(0);
    for (const p of queued) {
      if (this.closed) return;
      this.owner._onSessionSignal(this.peerId, this.sid, p);
    }
  }

  async start() {
    if (this.offerer) {
      const ch = this.pc.createDataChannel('lotus', { ordered: true });
      this._attachPrimary(ch);
      const offer = await this.pc.createOffer();
      if (this.closed) return;
      await this.pc.setLocalDescription(offer);
      this.owner._onSessionSignal(this.peerId, this.sid, {
        epoch: 0,
        kind: 'offer',
        sdp: offer.sdp,
      });
      this._flushLocalIce();
    }
  }

  async handleSignal(e) {
    if (this.closed) return;
    const kind = e.kind;
    if (kind === 'ice') {
      this.remoteCands.push(parseCandidateMeta(e.sdp));
      this.owner._onSessionDiag(this.peerId, this.sid);
      const cand = {
        candidate: e.sdp,
        sdpMid: e.mid ?? '0',
        sdpMLineIndex: typeof e.line === 'number' ? e.line : 0,
      };
      if (this.remoteSet) {
        try { await this.pc.addIceCandidate(cand); } catch {}
      } else if (this.earlyIce.length < 128) {
        this.earlyIce.push(cand);
      }
      return;
    }

    if (this.offerer && kind !== 'answer') return;
    if (!this.offerer && kind !== 'offer') return;

    await this.pc.setRemoteDescription({ type: kind, sdp: e.sdp });
    if (this.closed) return;
    this.remoteSet = true;
    const queued = this.earlyIce.splice(0);
    for (const c of queued) {
      try { await this.pc.addIceCandidate(c); } catch {}
    }
    if (kind === 'offer') {
      const answer = await this.pc.createAnswer();
      if (this.closed) return;
      await this.pc.setLocalDescription(answer);
      this.owner._onSessionSignal(this.peerId, this.sid, {
        epoch: 0,
        kind: 'answer',
        sdp: answer.sdp,
      });
      this._flushLocalIce();
    }
  }

  _attachPrimary(ch) {
    this.primary = ch;
    ch.binaryType = 'arraybuffer';
    ch.onopen = () => {
      if (!this.closed) this.owner._onSessionUp(this.peerId, this.sid);
    };
    ch.onclose = () => {
      if (!this.closed) this.owner._onSessionDown(this.peerId, this.sid);
    };
    ch.onerror = () => {
      if (!this.closed) this.owner._onSessionDown(this.peerId, this.sid);
    };
    ch.onmessage = (ev) => {
      if (this.closed) return;
      const bytes = ev.data instanceof ArrayBuffer ? new Uint8Array(ev.data) : utf8Encode(String(ev.data));
      const n = bytes.length;
      if (n < 2 || n > 12500 || this.primaryRxLen + n > 430000) {
        this.primaryRxChunks = [];
        this.primaryRxLen = 0;
        this.owner._onSessionDown(this.peerId, this.sid);
        return;
      }
      const isLast = bytes[0] === 1;
      const payload = bytes.subarray(1);
      this.primaryRxChunks.push(payload);
      this.primaryRxLen += payload.length;
      if (isLast) {
        const frame = concatChunks(this.primaryRxChunks, this.primaryRxLen);
        this.primaryRxChunks = [];
        this.primaryRxLen = 0;
        this.owner._onSessionFrame(this.peerId, this.sid, frame);
      }
    };
    if (ch.readyState === 'open') {
      this.owner._onSessionUp(this.peerId, this.sid);
    }
  }

  _attachFileIn(ch) {
    if (this.closed || this.fileIn) { try { ch.close(); } catch {} return; }
    this.fileIn = ch;
    ch.binaryType = 'arraybuffer';
    let signalled = false;
    const ackOpen = () => {
      if (!this.closed && !signalled && ch.readyState === 'open') {
        try {
          ch.send(new Uint8Array([3]));
          signalled = true;
        } catch {}
      }
    };
    ch.onopen = ackOpen;
    ch.onclose = () => { if (this.fileIn === ch) this.fileIn = null; };
    ch.onmessage = (ev) => {
      if (this.closed || !(ev.data instanceof ArrayBuffer)) return;
      const bytes = new Uint8Array(ev.data);
      const n = bytes.length;
      if (n < 2 || n > 61441 || this.fileInLen + n - 1 > MAX_FAST_FRAME) {
        this.fileInChunks = [];
        this.fileInLen = 0;
        return;
      }
      const isLast = bytes[0] === 1;
      const payload = bytes.subarray(1);
      this.fileInChunks.push(payload);
      this.fileInLen += payload.length;
      if (isLast) {
        const block = concatChunks(this.fileInChunks, this.fileInLen);
        this.fileInChunks = [];
        this.fileInLen = 0;
        if (block.length > 29 && block[0] === 0xf1) {
          this.owner._onSessionFrame(this.peerId, this.sid, block);
        }
      }
    };
    ackOpen();
  }

  _ensureFileOut() {
    if (this.fileOutTried || this.closed) return;
    this.fileOutTried = true;
    try {
      const ch = this.pc.createDataChannel(FILE_LANE_LABEL, { ordered: true });
      ch.binaryType = 'arraybuffer';
      this.fileOut = ch;
      ch.onmessage = (ev) => {
        if (this.closed || this.fileOut !== ch) return;
        if (ev.data instanceof ArrayBuffer) {
          const b = new Uint8Array(ev.data);
          if (b.length === 1 && b[0] === 3) this.fileOutAcked = true;
        }
      };
      ch.onclose = () => {
        if (this.fileOut === ch) this.fileOutAcked = false;
      };
    } catch {
      this.fileOutAcked = false;
    }
  }

  async _waitBuffer(ch, limit, timeoutMs = 4000) {
    const start = Date.now();
    while (!this.closed && ch.readyState === 'open' && ch.bufferedAmount > limit) {
      if (Date.now() - start > timeoutMs) return false;
      await new Promise((resolve) => {
        const low = Math.max(0, Math.floor(limit / 2));
        try { ch.bufferedAmountLowThreshold = low; } catch {}
        let done = false;
        const finish = () => {
          if (done) return;
          done = true;
          ch.onbufferedamountlow = null;
          clearTimeout(t);
          resolve();
        };
        ch.onbufferedamountlow = finish;
        const t = setTimeout(finish, 25);
      });
    }
    return !this.closed && ch.readyState === 'open';
  }

  sendPrimary(bytes, threshold = 2097152) {
    const ch = this.primary;
    if (this.closed || !ch || ch.readyState !== 'open') return false;
    if (bytes.length < 1 || bytes.length > MAX_PRIMARY_FRAME || ch.bufferedAmount > threshold) return false;
    let offset = 0;
    while (offset < bytes.length) {
      const amount = Math.min(PRIMARY_CHUNK, bytes.length - offset);
      const pkt = new Uint8Array(amount + 1);
      pkt[0] = offset + amount === bytes.length ? 1 : 0;
      pkt.set(bytes.subarray(offset, offset + amount), 1);
      try {
        ch.send(pkt);
      } catch {
        this.owner._onSessionDown(this.peerId, this.sid);
        return false;
      }
      offset += amount;
    }
    return true;
  }

  async sendFileFrame(bytes, budget = 524288) {
    if (this.closed || bytes.length < 30 || bytes.length > MAX_FAST_FRAME || bytes[0] !== 0xf1) return false;
    const limit = Math.max(196608, Math.min(3145728, budget));
    if (!this.fileOutTried && bytes.length > 98333) this._ensureFileOut();

    if (this.fileOutAcked && this.fileOut && this.fileOut.readyState === 'open') {
      const ok = await this._waitBuffer(this.fileOut, limit, 4000);
      if (!ok) return false;
      let offset = 0;
      while (offset < bytes.length) {
        const amount = Math.min(FAST_CHUNK, bytes.length - offset);
        const pkt = new Uint8Array(amount + 1);
        pkt[0] = offset + amount === bytes.length ? 1 : 0;
        pkt.set(bytes.subarray(offset, offset + amount), 1);
        try {
          this.fileOut.send(pkt);
        } catch {
          this.fileOutAcked = false;
          try { this.fileOut.close(); } catch {}
          return false;
        }
        offset += amount;
      }
      return true;
    }

    // Fallback to primary channel with backpressure
    const fallbackLimit = Math.min(limit, 393216);
    if (!this.primary || this.primary.readyState !== 'open') return false;
    const ok = await this._waitBuffer(this.primary, fallbackLimit, 4000);
    if (!ok) return false;
    return this.sendPrimary(bytes, Math.max(fallbackLimit * 2, 1048576));
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    for (const ch of [this.primary, this.fileOut, this.fileIn]) {
      if (ch) {
        try { ch.onopen = ch.onmessage = ch.onclose = ch.onerror = ch.onbufferedamountlow = null; ch.close(); } catch {}
      }
    }
    this.primary = this.fileOut = this.fileIn = null;
    try {
      this.pc.onicecandidate = this.pc.oniceconnectionstatechange = this.pc.onconnectionstatechange = this.pc.onicegatheringstatechange = this.pc.ondatachannel = null;
      this.pc.close();
    } catch {}
  }
}

export class Direct {
  constructor(identity, {
    mqttUrl = 'wss://relay.minicastai.com/mqtt',
    mqttUser = '',
    mqttPass = '',
    iceServers = null,
    forceTurn = false,
    allowed,
    onControl,
    onData,
    onPeerState,
    onMqttStatus,
    onDiagChange,
    keep = () => false,
    needed = () => false,
  }) {
    this.identity = identity;
    this.me = identity.id;
    this.allowed = allowed;
    this.onControl = onControl;
    this.onData = onData;
    this.onPeerState = onPeerState;
    this.onMqttStatus = onMqttStatus;
    this.onDiagChange = onDiagChange || (() => {});
    this.keep = keep;
    this.needed = needed;
    this.diag = new Map(); // peerId -> { lastEvent, lastHelloRx, lastSdpRx, lastDownAt }

    this.iceServers = iceServers || [
      { urls: 'stun:stun.cloudflare.com:3478' },
      { urls: 'stun:stun.l.google.com:19302' },
    ];
    this.forceTurn = Boolean(forceTurn);

    this.slots = 14;
    this.boot = secret(9);
    this.online = false;
    this.enabled = false;

    this.live = new Set();
    this.relayed = new Set();
    this.relayCapable = new Set();
    this.sessions = new Map(); // peerId -> PeerSession
    this.created = new Map();
    this.touched = new Map();
    this.activity = new Map();
    this.seenBoot = new Map();
    this._heard = new Map();
    this._cooldown = new Map();
    this._failures = new Map();
    this.tries = new Map();
    this._warmups = new Map();
    this._recover = new Map();
    this._relayTimers = new Map();
    this._relayParts = new Map();
    this._relayTxChain = Promise.resolve();
    this._iceBuffer = new Map();
    this._ops = Promise.resolve();

    this.box = new Mailbox(identity, {
      url: mqttUrl,
      username: mqttUser,
      password: mqttPass,
      onSignal: (from, event) => {
        const epoch = this.box.gen;
        this._ops = this._ops.then(async () => {
          if (epoch === this.box.gen && this.enabled) {
            await this.incoming(from, event);
          }
        }).catch(() => {});
      },
      onStatus: (up) => {
        this.online = up;
        if (!up) {
          this.resetAttempts();
          for (const t of this._relayTimers.values()) clearTimeout(t);
          this._relayTimers.clear();
          this._relayParts.clear();
          for (const id of [...this.relayed]) {
            this.relayed.delete(id);
            if (!this.live.has(id) && this.onPeerState) this.onPeerState(id, false);
          }
          for (const id of [...this.sessions.keys()]) {
            if (!this.live.has(id)) this.drop(id);
          }
        }
        if (this.onMqttStatus) this.onMqttStatus(up);
      },
    });
  }

  isDirect(id) {
    return this.live.has(id);
  }

  isRelayed(id) {
    return !this.live.has(id) && this.relayed.has(id);
  }

  isReachable(id) {
    return this.live.has(id) || this.relayed.has(id);
  }

  _cancelRelayTimer(id) {
    const t = this._relayTimers.get(id);
    if (t) {
      clearTimeout(t);
      this._relayTimers.delete(id);
    }
  }

  _scheduleRelayFallback(id) {
    if (!this.enabled || !this.online || !this.allowed(id) || this.live.has(id) || this.relayed.has(id) || !this.relayCapable.has(id)) {
      return;
    }
    if (this._relayTimers.has(id)) return;
    const t = setTimeout(() => {
      this._relayTimers.delete(id);
      if (this.enabled && this.online && this.allowed(id) && !this.live.has(id) && !this.relayed.has(id) && this.relayCapable.has(id) && this.heard(id)) {
        this._activateRelay(id);
      }
    }, RELAY_FALLBACK_MS);
    this._relayTimers.set(id, t);
  }

  _activateRelay(id, { reason = 'Direct P2P blocked — switched to encrypted MQTT relay' } = {}) {
    if (!this.enabled || !this.online || !this.allowed(id) || this.live.has(id)) return;
    this._cancelRelayTimer(id);
    const now = Date.now();
    this.activity.set(id, now);
    this.touched.set(id, now);
    const added = !this.relayed.has(id);
    if (added) {
      this.relayed.add(id);
      const d = this._diagRec(id);
      d.lastEvent = reason;
      this.onDiagChange();
      if (this.onPeerState) this.onPeerState(id, true);
    }
  }

  _dropRelay(id) {
    this._cancelRelayTimer(id);
    if (this.relayed.delete(id)) {
      if (!this.live.has(id) && this.onPeerState) this.onPeerState(id, false);
      this.onDiagChange();
    }
  }

  updateNetworkConfig({ mqttUrl, mqttUser = '', mqttPass = '', iceServers, forceTurn }) {
    if (iceServers) this.iceServers = iceServers;
    if (typeof forceTurn === 'boolean') this.forceTurn = forceTurn;
    this.box.setConfig({ url: mqttUrl, username: mqttUser, password: mqttPass });
  }

  start() {
    if (this.enabled) return;
    this.enabled = true;
    this.box.start();
  }

  dispose() {
    if (!this.enabled) return;
    this.enabled = false;
    for (const t of this._warmups.values()) clearInterval(t);
    this._warmups.clear();
    for (const t of this._recover.values()) clearTimeout(t);
    this._recover.clear();
    for (const t of this._relayTimers.values()) clearTimeout(t);
    this._relayTimers.clear();
    this._relayParts.clear();
    this.relayed.clear();
    this.relayCapable.clear();
    this.box.close();
    for (const id of [...this.sessions.keys()]) this.drop(id);
  }

  heard(id) {
    const age = Date.now() - (this._heard.get(id) || 0);
    return this.online && age >= 0 && age < 35000;
  }

  resetAttempts() {
    this._heard.clear();
    this.tries.clear();
    this._cooldown.clear();
    this._failures.clear();
    this._iceBuffer.clear();
  }

  forgetPeer(id) {
    this._heard.delete(id);
    this._cooldown.delete(id);
    this._failures.delete(id);
    this.seenBoot.delete(id);
    this.relayCapable.delete(id);
    this._cancelRelayTimer(id);
  }

  rotateBoot() {
    this.boot = secret(9);
  }

  forceReconnect(id) {
    this.rotateBoot();
    this.drop(id, { reason: 'Reconnecting via WebRTC…' });
    this.forgetPeer(id);
    if (this.enabled && !this.online) {
      this.box.networkChanged();
    } else if (this.enabled) {
      this.box.verifyInbox();
    }
    this.warm(id);
    this.onDiagChange();
  }

  forceReconnectAll(peerIds = []) {
    this.rotateBoot();
    const targets = new Set([
      ...this.sessions.keys(),
      ...this.live,
      ...this.relayed,
      ...peerIds,
    ]);
    for (const id of targets) {
      this.drop(id, { keepRelay: false, reason: 'Relay settings updated — reconnecting…' });
      this.forgetPeer(id);
    }
    this.resetAttempts();
    if (this.enabled && !this.online) {
      this.box.networkChanged();
    } else if (this.enabled) {
      this.box.verifyInbox();
    }
    for (const id of targets) {
      if (this.allowed(id) && (peerIds.includes(id) || this.needed(id))) {
        this.warm(id);
      }
    }
    this.onDiagChange();
  }

  _diagRec(id) {
    let r = this.diag.get(id);
    if (!r) {
      r = { lastEvent: 'Idle', lastHelloRx: 0, lastSdpRx: 0, lastDownAt: 0 };
      this.diag.set(id, r);
    }
    return r;
  }

  _onSessionDiag(peerId, sid) {
    if (this.sessions.get(peerId)?.sid !== sid) return;
    this.onDiagChange();
  }

  getDiagnostics(id) {
    const sess = this.sessions.get(id);
    const rec = this._diagRec(id);
    const summarize = (list) => {
      const counts = { host: 0, srflx: 0, relay: 0, ipv4: 0, ipv6: 0, mdns: 0, srflxAddrs: [] };
      for (const c of list) {
        if (counts[c.type] != null) counts[c.type]++;
        if (counts[c.family] != null) counts[c.family]++;
        if (c.type === 'srflx' && c.ip) {
          const addr = `${c.ip}:${c.port}`;
          if (!counts.srflxAddrs.includes(addr)) counts.srflxAddrs.push(addr);
        }
      }
      return { total: list.length, ...counts };
    };
    return {
      mqttOnline: this.online,
      mqttUrl: this.box.url,
      live: this.live.has(id),
      relayed: this.isRelayed(id),
      reachable: this.isReachable(id),
      relayCapable: this.relayCapable.has(id),
      role: this.me < id ? 'Browser Initiator (Offerer)' : 'Peer Initiator (Answerer)',
      heardRecently: this.heard(id),
      heardAgeSec: this._heard.has(id) ? Math.round((Date.now() - this._heard.get(id)) / 1000) : null,
      failures: this._failures.get(id) || 0,
      hasTurn: this.iceServers.some((s) => String(s.urls || '').startsWith('turn')),
      forceTurn: Boolean(this.forceTurn && this.iceServers.some((s) => String(s.urls || '').startsWith('turn'))),
      icePolicy: (this.forceTurn && this.iceServers.some((s) => String(s.urls || '').startsWith('turn')))
        ? 'relay (Force TURN)'
        : 'all (Auto P2P + TURN)',
      lastEvent: rec.lastEvent,
      hasSession: Boolean(sess),
      iceState: sess ? sess.pc.iceConnectionState : 'none',
      connState: sess ? sess.pc.connectionState : 'none',
      gatheringState: sess ? sess.pc.iceGatheringState : 'none',
      local: summarize(sess ? sess.localCands : []),
      remote: summarize(sess ? sess.remoteCands : []),
    };
  }

  signal(to, obj) {
    if (this.enabled && this.online) this.box.send(to, obj);
  }

  roomFor(key, urgent) {
    if (this.sessions.has(key) || this.sessions.size < this.slots) return true;
    if (!urgent) return false;
    const now = Date.now();
    const spare = [...this.sessions.keys()].filter((s) => {
      if (this.keep(s)) return false;
      const age = now - (this.activity.get(s) ?? this.created.get(s) ?? now);
      if (!this.live.has(s)) return age > 25000;
      return age > (this.needed(s) ? 46000 : 7000);
    }).sort((a, b) => (this.activity.get(a) || 0) - (this.activity.get(b) || 0));
    if (spare.length === 0) return false;
    this.drop(spare[0]);
    return true;
  }

  warm(id) {
    if (this.enabled && !this.online) this.box.start();
    this.check(id, { urgent: true });
    if (!this.enabled || this.isReachable(id) || this.sessions.has(id) || this._warmups.has(id) || this._warmups.size >= this.slots) {
      return;
    }
    let ticks = 0;
    const iv = setInterval(() => {
      ticks++;
      if (this.enabled && !this.isReachable(id) && !this.sessions.has(id) && this.allowed(id) && this.needed(id)) {
        this.check(id, { urgent: true });
      }
      if (ticks >= 2 || !this.enabled || this.isReachable(id) || this.sessions.has(id) || !this.needed(id)) {
        clearInterval(iv);
        this._warmups.delete(id);
      }
    }, 1450);
    this._warmups.set(id, iv);
  }

  check(id, { urgent = false } = {}) {
    const now = Date.now();
    if (this.live.has(id)) {
      if (now - (this.touched.get(id) || 0) > 29500) {
        this.drop(id);
      } else {
        this.send(id, { t: 'beat' });
        return;
      }
    }
    if (this.relayed.has(id)) {
      if (!this.online || now - (this.touched.get(id) || 0) > 38000) {
        this._dropRelay(id);
      } else {
        this.send(id, { t: 'beat' });
        return;
      }
    }
    if (this.sessions.has(id) && now - (this.created.get(id) || 0) < (urgent ? 9500 : 22000)) {
      return;
    }
    if (this.sessions.has(id)) this.drop(id, { keepRelay: true });
    if (!this.online) return;
    if (this.enabled && urgent && !this.heard(id)) this.box.verifyInbox();
    if ((this._cooldown.get(id) || 0) > now) return;
    if (now - (this.tries.get(id) || 0) < (urgent ? 1200 : 3500)) return;
    this.tries.set(id, now);
    this.signal(id, { t: 'hello', boot: this.boot, need: urgent || this.needed(id), relay: true });
  }

  async incoming(id, e) {
    if (!this.enabled) return;
    const t = e.t;
    if (t === 'request' || t === 'approved' || t === 'rejected' || t === 'unlink' || t === 'unlinkOk') {
      if (this.onControl) this.onControl(id, e);
      return;
    }
    if (t === 'hello' && this.onControl) this.onControl(id, e);
    if (!this.allowed(id)) return;
    if (t === 'phone') {
      if (this.onData) this.onData(id, { ...e, viaBox: true });
      return;
    }
    if (t === 'relay') {
      this.relayCapable.add(id);
      this._heard.set(id, Date.now());
      if (!this.live.has(id)) {
        this._activateRelay(id, { reason: 'Connected via encrypted MQTT relay' });
      }
      if (e.p && typeof e.p === 'object') {
        this._handleIncomingPacket(id, e.p);
      }
      return;
    }
    if (t === 'relayPart') {
      this.relayCapable.add(id);
      this._heard.set(id, Date.now());
      if (!this.live.has(id)) {
        this._activateRelay(id, { reason: 'Connected via encrypted MQTT relay' });
      }
      this._handleRelayPart(id, e);
      return;
    }
    if (t === 'hello' || t === 'ready') {
      const otherBoot = e.boot;
      if (typeof otherBoot !== 'string' || !otherBoot || otherBoot.length > 64) return;
      const prev = this.seenBoot.get(id);
      if (prev && prev !== otherBoot) {
        this.drop(id);
        this._cooldown.delete(id);
        this._failures.delete(id);
      }
      if (t === 'hello' && e.need === true && this.live.has(id) && Date.now() - (this.touched.get(id) || 0) > 5500) {
        this.drop(id);
      }
      this.seenBoot.set(id, otherBoot);
      this._heard.set(id, Date.now());
      if (e.relay === true) {
        this.relayCapable.add(id);
      }
      const d = this._diagRec(id);
      d.lastHelloRx = Date.now();
      d.lastEvent = t === 'hello' ? 'Received peer hello — handshaking' : 'Received peer ready — opening link';
      this.onDiagChange();
      const urgent = e.need === true || this.needed(id);
      if (t === 'hello') {
        this.signal(id, { t: 'ready', boot: this.boot, need: urgent, relay: true });
      }
      if (this.relayCapable.has(id) && !this.live.has(id) && !this.relayed.has(id)) {
        this._scheduleRelayFallback(id);
      }
      const canStart = urgent || (this.sessions.size < this.slots - 2 && this.sessions.size - this.live.size < 3);
      if (this.me < id && canStart && !this.sessions.has(id) && !this.relayed.has(id) && (this._cooldown.get(id) || 0) <= Date.now() && this.roomFor(id, urgent)) {
        await this.open(id, secret(), true);
      }
    } else if (t === 'sdp') {
      const sid = e.sid;
      if (typeof sid !== 'string' || sid.length !== 20 || !/^[\w-]+$/.test(sid)) return;
      const d = this._diagRec(id);
      d.lastSdpRx = Date.now();
      if (e.kind === 'offer' || e.kind === 'answer') {
        d.lastEvent = `Received peer SDP (${e.kind})`;
        this.onDiagChange();
      }
      if (e.kind === 'offer') {
        if (this.me < id || this.sessions.get(id)?.sid === sid || (this._cooldown.get(id) || 0) > Date.now()) {
          return;
        }
        this.drop(id, { keepRelay: true });
        if (!this.roomFor(id, true)) return;
        await this.open(id, sid, false);
      }
      const sess = this.sessions.get(id);
      if (!sess || sess.sid !== sid) {
        if (e.kind === 'ice' && this._iceBuffer.size < 50) {
          const bk = `${id}:${sid}`;
          if (!this._iceBuffer.has(bk)) this._iceBuffer.set(bk, []);
          const list = this._iceBuffer.get(bk);
          if (list.length < 32) list.push(e);
        }
        return;
      }
      await sess.handleSignal(e);
      const bk = `${id}:${sid}`;
      const buffered = this._iceBuffer.get(bk);
      if (buffered) {
        this._iceBuffer.delete(bk);
        for (const p of buffered) await sess.handleSignal(p);
      }
    }
  }

  async open(id, sid, offerer) {
    const w = this._warmups.get(id);
    if (w) { clearInterval(w); this._warmups.delete(id); }
    const hasTurn = this.iceServers.some((s) => String(s.urls || '').startsWith('turn'));
    const policy = this.forceTurn && hasTurn ? 'relay' : 'all';
    const sess = new PeerSession(this, id, sid, offerer, this.iceServers, policy);
    this.sessions.set(id, sess);
    const now = Date.now();
    this.activity.set(id, now);
    this.created.set(id, now);
    if (this.relayCapable.has(id) && !this.live.has(id) && !this.relayed.has(id)) {
      this._scheduleRelayFallback(id);
    }
    try {
      await sess.start();
    } catch {
      if (this.sessions.get(id) === sess) this._lost(id);
    }
  }

  drop(id, { keepRelay = false, reason = '' } = {}) {
    const w = this._warmups.get(id);
    if (w) { clearInterval(w); this._warmups.delete(id); }
    const r = this._recover.get(id);
    if (r) { clearTimeout(r); this._recover.delete(id); }
    const sess = this.sessions.get(id);
    this.sessions.delete(id);
    this.created.delete(id);
    this.tries.delete(id);
    if (sess) {
      this._iceBuffer.delete(`${id}:${sess.sid}`);
      sess.close();
    }
    const wasLive = this.live.delete(id);
    let wasRelayed = false;
    if (!keepRelay) {
      this._cancelRelayTimer(id);
      wasRelayed = this.relayed.delete(id);
      this.activity.delete(id);
      this.touched.delete(id);
    } else if (!this.relayed.has(id)) {
      this.activity.delete(id);
      this.touched.delete(id);
    }
    const stillUp = this.isReachable(id);
    if (!stillUp) {
      const d = this._diagRec(id);
      if (reason) {
        d.lastEvent = reason;
      } else if (wasLive || wasRelayed || sess || d.lastEvent === 'WebRTC P2P direct channel open') {
        d.lastEvent = 'Idle — click Reconnect or send a message to wake';
      }
      this.onDiagChange();
    }
    if ((wasLive || wasRelayed) && !stillUp && this.onPeerState) {
      this.onPeerState(id, false);
    }
  }

  _lost(id) {
    const canRelay = this.enabled && this.online && this.allowed(id) && this.relayCapable.has(id) && this.heard(id);
    this.drop(id, { keepRelay: canRelay });
    if (!this.allowed(id)) return;
    if (canRelay) {
      this._activateRelay(id, { reason: 'P2P NAT traversal blocked — switched to encrypted MQTT relay' });
      return;
    }
    const n = Math.min(3, (this._failures.get(id) || 0) + 1);
    this._failures.set(id, n);
    const delay = 1000 << (n - 1);
    this._cooldown.set(id, Date.now() + delay);
    const d = this._diagRec(id);
    d.lastDownAt = Date.now();
    d.lastEvent = `Direct attempt failed (#${n}), retrying in ${(delay / 1000).toFixed(1)}s`;
    this.onDiagChange();
    if (this.enabled && this.needed(id)) {
      const t = setTimeout(() => {
        this._recover.delete(id);
        if (this.enabled && this.allowed(id) && this.needed(id) && !this.sessions.has(id) && !this.relayed.has(id)) {
          this.warm(id);
        }
      }, delay);
      this._recover.set(id, t);
    }
  }

  _onSessionSignal(peerId, sid, payload) {
    if (this.sessions.get(peerId)?.sid !== sid) return;
    this.signal(peerId, { ...payload, t: 'sdp', sid, id: sid, event: 'signal' });
  }

  _onSessionUp(peerId, sid) {
    if (this.sessions.get(peerId)?.sid !== sid || !this.allowed(peerId)) return;
    this._failures.delete(peerId);
    this._cooldown.delete(peerId);
    this._cancelRelayTimer(peerId);
    const r = this._recover.get(peerId);
    if (r) { clearTimeout(r); this._recover.delete(peerId); }
    const now = Date.now();
    this.activity.set(peerId, now);
    this.touched.set(peerId, now);
    const wasRelayed = this.relayed.delete(peerId);
    const d = this._diagRec(peerId);
    d.lastEvent = 'WebRTC P2P direct channel open';
    if (!this.live.has(peerId)) {
      this.live.add(peerId);
      if (!wasRelayed && this.onPeerState) this.onPeerState(peerId, true);
    }
    this.onDiagChange();
  }

  _onSessionUnstable(peerId, sid) {
    if (this.sessions.get(peerId)?.sid !== sid || !this.live.has(peerId) || this._recover.has(peerId)) return;
    const last = this.touched.get(peerId);
    this.send(peerId, { t: 'beat' });
    const t = setTimeout(() => {
      this._recover.delete(peerId);
      if (!this.enabled || this.sessions.get(peerId)?.sid !== sid || !this.allowed(peerId) || this.touched.get(peerId) !== last) {
        return;
      }
      this.drop(peerId);
      this.warm(peerId);
    }, 4000);
    this._recover.set(peerId, t);
  }

  _onSessionDown(peerId, sid) {
    if (this.sessions.get(peerId)?.sid !== sid) return;
    this._lost(peerId);
  }

  _handleIncomingPacket(peerId, p) {
    if (!p || typeof p !== 'object') return;
    const now = Date.now();
    this.touched.set(peerId, now);
    if (p.t === 'beat') {
      this.send(peerId, { t: 'pong' });
    } else if (p.t !== 'pong') {
      this.activity.set(peerId, now);
      if (this.onData) this.onData(peerId, p);
    }
  }

  _handleRelayPart(peerId, e) {
    const rid = e.rid;
    const i = e.i;
    const n = e.n;
    const d = e.d;
    if (typeof rid !== 'string' || !rid || rid.length > 32) return;
    if (typeof i !== 'number' || typeof n !== 'number' || n < 1 || n > 32 || i < 0 || i >= n) return;
    if (typeof d !== 'string' || d.length > 20000) return;

    const now = Date.now();
    for (const [k, v] of this._relayParts) {
      if (now - v.updated > 25000) this._relayParts.delete(k);
    }
    const key = `${peerId}:${rid}`;
    let entry = this._relayParts.get(key);
    if (!entry) {
      if (this._relayParts.size >= 16) {
        const oldest = this._relayParts.keys().next().value;
        this._relayParts.delete(oldest);
      }
      entry = { total: n, chunks: new Map(), updated: now };
      this._relayParts.set(key, entry);
    }
    if (entry.total !== n) return;
    entry.updated = now;
    try {
      entry.chunks.set(i, b64Decode(d));
    } catch {
      return;
    }
    if (entry.chunks.size === n) {
      this._relayParts.delete(key);
      let totalLen = 0;
      const parts = [];
      for (let idx = 0; idx < n; idx++) {
        const part = entry.chunks.get(idx);
        if (!part) return;
        parts.push(part);
        totalLen += part.length;
      }
      if (totalLen > MAX_PRIMARY_FRAME) return;
      try {
        const parsed = JSON.parse(utf8Decode(concatChunks(parts, totalLen)));
        this._handleIncomingPacket(peerId, parsed);
      } catch {
        // ignore malformed reassembled frame
      }
    }
  }

  _onSessionFrame(peerId, sid, frame) {
    if (this.sessions.get(peerId)?.sid !== sid || !this.allowed(peerId)) return;
    const r = this._recover.get(peerId);
    if (r) { clearTimeout(r); this._recover.delete(peerId); }
    let p;
    try {
      p = frame.length > 0 && frame[0] === 0xf1
        ? decodeFileBlock(frame)
        : JSON.parse(utf8Decode(frame));
    } catch {
      return;
    }
    this._handleIncomingPacket(peerId, p);
  }

  _sendRelay(peerId, packet) {
    if (!this.enabled || !this.online || !this.relayed.has(peerId)) return false;
    if (packet.t !== 'beat' && packet.t !== 'pong') this.activity.set(peerId, Date.now());
    const raw = utf8Encode(JSON.stringify(packet));
    if (raw.length <= RELAY_INLINE_MAX) {
      this._relayTxChain = this._relayTxChain
        .then(() => this.box.send(peerId, { t: 'relay', p: packet }))
        .catch(() => {});
      return true;
    }
    if (raw.length > MAX_PRIMARY_FRAME) return false;
    const total = Math.ceil(raw.length / RELAY_PART_CHUNK);
    if (total > 32) return false;
    const rid = secret(9);
    const epoch = this.box.gen;
    this._relayTxChain = this._relayTxChain.then(async () => {
      for (let idx = 0; idx < total; idx++) {
        if (!this.enabled || !this.online || this.box.gen !== epoch || !this.relayed.has(peerId)) return;
        const slice = raw.subarray(idx * RELAY_PART_CHUNK, Math.min((idx + 1) * RELAY_PART_CHUNK, raw.length));
        await this.box.send(peerId, {
          t: 'relayPart',
          rid,
          i: idx,
          n: total,
          d: b64Encode(slice),
        });
        if (idx + 1 < total) {
          await new Promise((r) => setTimeout(r, RELAY_PART_DELAY_MS));
        }
      }
    }).catch(() => {});
    return true;
  }

  send(peerId, packet) {
    if (this.live.has(peerId)) {
      const sess = this.sessions.get(peerId);
      if (!sess) return false;
      if (packet.t !== 'beat' && packet.t !== 'pong') this.activity.set(peerId, Date.now());
      const bytes = utf8Encode(JSON.stringify(packet));
      return sess.sendPrimary(bytes);
    }
    if (this.relayed.has(peerId)) {
      return this._sendRelay(peerId, packet);
    }
    return false;
  }

  async sendBinaryBlock(peerId, mid, offset, bytes, { fast = false, budget = 524288 } = {}) {
    if (!this.live.has(peerId)) return false;
    const sess = this.sessions.get(peerId);
    if (!sess) return false;
    this.activity.set(peerId, Date.now());
    const frame = encodeFileBlock(mid, offset, bytes);
    if (fast) {
      return await sess.sendFileFrame(frame, budget);
    }
    return sess.sendPrimary(frame, 1048576);
  }

  sendLegacyBlock(peerId, mid, offset, bytes, { v = 1, bs = null } = {}) {
    const pkt = {
      t: 'fileBlock',
      id: mid,
      offset,
      data: b64Encode(bytes),
    };
    if (v === 2) pkt.v = 2;
    if (bs != null) pkt.bs = bs;
    return this.send(peerId, pkt);
  }
}

export { b64Decode };
