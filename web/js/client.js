// SpanSend Web - High-level client state machine (compatible with lib/social.dart + delivery.dart)
import {
  Identity,
  b64Encode,
  b64UrlDecode,
  b64UrlEncode,
  decodeCard,
  secret,
  utf8Decode,
  utf8Encode,
  validId,
  validNumber,
  validPid,
} from './crypto.js?v=1.0.2';
import { Direct } from './rtc.js?v=1.0.2';
import { Transfers, isAttachment } from './transfers.js?v=1.0.2';

const STORAGE_KEY = 'spansend_web_v1';

export function decodeBridgeConfig(raw) {
  const trimmed = String(raw || '').trim();
  if (!trimmed.startsWith('MC-CFG:')) {
    throw new Error('Invalid config token (must start with MC-CFG:)');
  }
  const body = trimmed.slice(7).trim();
  const parsed = JSON.parse(utf8Decode(b64UrlDecode(body)));
  if (!parsed || typeof parsed !== 'object') throw new Error('Invalid config payload');
  return parsed;
}

export function encodeBridgeConfig({
  mqtt = '',
  mqttUser = '',
  mqttPass = '',
  turn = '',
  turnUser = '',
  turnPass = '',
} = {}) {
  const map = {};
  if (String(mqtt).trim()) map.mqtt = String(mqtt).trim();
  if (String(mqttUser).trim()) map.mqttUser = String(mqttUser).trim();
  if (String(mqttPass)) map.mqttPass = String(mqttPass);
  if (String(turn).trim()) map.turn = String(turn).trim();
  if (String(turnUser).trim()) map.turnUser = String(turnUser).trim();
  if (String(turnPass)) map.turnPass = String(turnPass);
  return `MC-CFG:${b64UrlEncode(utf8Encode(JSON.stringify(map)))}`;
}

export class SpanSendClient {
  constructor({ onChange, onToast, onIncomingNotify, onTrialExpired }) {
    this.onChange = onChange || (() => {});
    this.onToast = onToast || (() => {});
    this.onIncomingNotify = onIncomingNotify || (() => {});
    this.onTrialExpired = onTrialExpired || (() => {});

    this.config = {
      mqttUrl: 'wss://relay.minicastai.com/mqtt',
      mqttUser: '',
      mqttPass: '',
      stunUrls: ['stun:stun.cloudflare.com:3478', 'stun:stun.l.google.com:19302'],
      turnUrl: '',
      turnUser: '',
      turnPass: '',
      forceTurn: false,
    };

    this.trial = null; // { turnUrl, turnUser, turnPass, expiresAt }
    this._trialTimer = null;

    this.identity = null;
    this.account = '';
    this.nick = '';
    this.friends = {}; // id -> nick
    this.numbers = {}; // id -> account number
    this.requests = {}; // id -> nick
    this.inRequests = {}; // id -> token
    this.outRequests = {}; // id -> token
    this.asked = []; // [id]
    this.removed = []; // [id]
    this.unread = {}; // chatId -> count
    this.seen = []; // [`${id}:${mid}`]
    this.items = []; // chat items
    this.queue = []; // [{ to: [id], p: event }]
    this.activeChat = null;

    this._windows = new Map();
    this.net = null;
    this.transfers = new Transfers(this);
    this._batchTimer = null;
    this._pulseTimer = null;
  }

  get me() { return this.identity?.id || ''; }
  get registered() { return Boolean(this.account); }
  get qrText() { return this.registered ? `LX3:${this.account}:${this.me}` : ''; }
  get mqttOnline() { return Boolean(this.net?.online); }
  get trialActive() { return Boolean(this.trial && this.trial.expiresAt > Date.now()); }
  get trialRemainingSec() {
    if (!this.trial) return 0;
    return Math.max(0, Math.ceil((this.trial.expiresAt - Date.now()) / 1000));
  }
  get hasPermanentTurn() { return Boolean(String(this.config.turnUrl || '').trim()); }
  get hasEffectiveTurn() { return this.trialActive || this.hasPermanentTurn; }

  _buildIceServers() {
    const list = (this.config.stunUrls || [])
      .map((u) => u.trim())
      .filter(Boolean)
      .map((urls) => ({ urls }));
    if (list.length === 0) {
      list.push({ urls: 'stun:stun.cloudflare.com:3478' }, { urls: 'stun:stun.l.google.com:19302' });
    }
    if (this.trialActive) {
      const turnLines = String(this.trial.turnUrl || '').split(/\r?\n/).map((u) => u.trim()).filter(Boolean);
      for (const urls of turnLines) {
        list.push({ urls, username: this.trial.turnUser, credential: this.trial.turnPass });
      }
    } else if (this.config.turnUrl && this.config.turnUrl.trim()) {
      const turnLines = this.config.turnUrl.split(/\r?\n/).map((u) => u.trim()).filter(Boolean);
      for (const urls of turnLines) {
        const turn = { urls };
        if (this.config.turnUser) turn.username = this.config.turnUser;
        if (this.config.turnPass) turn.credential = this.config.turnPass;
        list.push(turn);
      }
    }
    return list;
  }

  _armTrialTimer() {
    if (this._trialTimer) {
      clearTimeout(this._trialTimer);
      this._trialTimer = null;
    }
    if (!this.trial) return;
    const ms = this.trial.expiresAt - Date.now();
    if (ms <= 0) {
      this.stopProTrial({ expired: true });
      return;
    }
    this._trialTimer = setTimeout(() => {
      this._trialTimer = null;
      this.stopProTrial({ expired: true });
    }, ms + 50);
  }

  async startProTrial() {
    if (this.hasPermanentTurn) {
      throw new Error('You already have a custom or Pro TURN relay configured.');
    }
    if (this.trialActive) {
      return { ttlSec: this.trialRemainingSec, expiresAt: this.trial.expiresAt };
    }
    const trialUrl = `${['https:', '', 'relay.minicastai.com'].join('/')}/api/trial-turn`;
    const res = await fetch(trialUrl, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{}',
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || !data.ok || !data.turn || !data.turnUser || !data.turnPass) {
      throw new Error(data.message || 'Free Pro TURN trial is currently unavailable.');
    }
    const expiresAt = Number(data.expiresAt) || (Date.now() + (Number(data.ttlSec) || 600) * 1000);
    this.trial = {
      turnUrl: String(data.turn),
      turnUser: String(data.turnUser),
      turnPass: String(data.turnPass),
      expiresAt,
    };
    this.persist();
    this._armTrialTimer();
    if (this.net) {
      this.net.updateNetworkConfig({
        mqttUrl: this.config.mqttUrl,
        mqttUser: this.config.mqttUser || '',
        mqttPass: this.config.mqttPass || '',
        iceServers: this._buildIceServers(),
        forceTurn: Boolean(this.config.forceTurn),
      });
      const activePeers = this.activeChat && this.friends[this.activeChat] ? [this.activeChat] : [];
      this.net.forceReconnectAll(activePeers);
    }
    this.notifyToast('10-minute Pro TURN trial active — reconnecting at high speed!');
    this.emitChange();
    return data;
  }

  stopProTrial({ expired = false, silent = false } = {}) {
    if (this._trialTimer) {
      clearTimeout(this._trialTimer);
      this._trialTimer = null;
    }
    if (!this.trial) return;
    this.trial = null;
    if (!this.hasPermanentTurn) {
      this.config.forceTurn = false;
    }
    this.persist();
    if (this.net) {
      this.net.updateNetworkConfig({
        mqttUrl: this.config.mqttUrl,
        mqttUser: this.config.mqttUser || '',
        mqttPass: this.config.mqttPass || '',
        iceServers: this._buildIceServers(),
        forceTurn: Boolean(this.config.forceTurn),
      });
      const activePeers = this.activeChat && this.friends[this.activeChat] ? [this.activeChat] : [];
      this.net.forceReconnectAll(activePeers);
    }
    if (!silent) {
      this.notifyToast(
        expired
          ? '10-minute Pro TURN trial ended — reverted to standard mode. Unlock Early Bird Pro ($19/yr) anytime!'
          : 'Pro TURN trial stopped — reverted to standard mode.'
      );
    }
    this.emitChange();
    if (expired) this.onTrialExpired();
  }

  init() {
    this._load();
    if (!this.identity) {
      this.identity = Identity.create();
    }
    this._startNetwork();
    if (this.trial) this._armTrialTimer();
    window.addEventListener('online', () => {
      if (!this.net || !this.registered) return;
      this.net.rotateBoot();
      this.net.box.networkChanged();
      if (this.activeChat && this.friends[this.activeChat]) {
        this.net.forceReconnect(this.activeChat);
      }
    });
    document.addEventListener('visibilitychange', () => {
      if (document.hidden || !this.net || !this.registered) return;
      this.net.box.maintain();
      if (this.activeChat && this.friends[this.activeChat]) {
        if (this.net.isReachable(this.activeChat)) {
          this.net.check(this.activeChat, { urgent: true });
        } else {
          this.net.warm(this.activeChat);
        }
      }
    });
    this.emitChange();
  }

  _startNetwork() {
    if (this.net) this.net.dispose();
    if (this._batchTimer) clearInterval(this._batchTimer);
    if (this._pulseTimer) clearInterval(this._pulseTimer);

    this.net = new Direct(this.identity, {
      mqttUrl: this.config.mqttUrl,
      mqttUser: this.config.mqttUser || '',
      mqttPass: this.config.mqttPass || '',
      iceServers: this._buildIceServers(),
      forceTurn: Boolean(this.config.forceTurn),
      allowed: (id) => this.registered && Object.prototype.hasOwnProperty.call(this.friends, id),
      onControl: (id, e) => this._control(id, e),
      onData: (id, p) => this._receive(id, p),
      onPeerState: (id, up) => this._peerState(id, up),
      onMqttStatus: (up) => {
        if (up) this._pulse();
        this.emitChange();
      },
      onDiagChange: () => this.emitChange(),
      keep: (id) => id === this.activeChat || this.transfers.busy(id),
      needed: (id) => id === this.activeChat || this.transfers.busy(id) || this.queue.some((q) => q.to.includes(id)),
    });
    this.net.start();
    if (this.registered) this.net.box.bind(this.account);

    this._batchTimer = setInterval(() => {
      if (!this.registered) return;
      if (this.activeChat && this.friends[this.activeChat] && !this.net.isReachable(this.activeChat)) {
        this.net.box.maintain();
        this.net.check(this.activeChat, { urgent: true });
      }
      if (this.queue.length > 0) this._scheduleContacts();
    }, 3000);

    this._pulseTimer = setInterval(() => this._pulse(), 14000);
  }

  updateConfig(newCfg, { toastMsg = 'Server & relay settings saved — reconnecting via WebRTC…' } = {}) {
    this.config = { ...this.config, ...newCfg };
    if (this.hasPermanentTurn && this.trial) {
      if (this._trialTimer) { clearTimeout(this._trialTimer); this._trialTimer = null; }
      this.trial = null;
    }
    if (!this.hasEffectiveTurn) {
      this.config.forceTurn = false;
    }
    this.persist();
    this.net.updateNetworkConfig({
      mqttUrl: this.config.mqttUrl,
      mqttUser: this.config.mqttUser || '',
      mqttPass: this.config.mqttPass || '',
      iceServers: this._buildIceServers(),
      forceTurn: Boolean(this.config.forceTurn),
    });
    const activePeers = this.activeChat && this.friends[this.activeChat] ? [this.activeChat] : [];
    this.net.forceReconnectAll(activePeers);
    if (toastMsg) this.notifyToast(toastMsg);
    this.emitChange();
  }

  setForceTurn(enabled) {
    const want = Boolean(enabled);
    if (want && !this.hasEffectiveTurn) {
      throw new Error('Configure a TURN relay, import an MC-CFG token, or start the 10-min free trial first');
    }
    this.updateConfig(
      { forceTurn: want },
      { toastMsg: want ? 'Force TURN Relay ON — reconnecting via TURN…' : 'Force TURN Relay OFF — restored auto P2P + TURN' }
    );
  }

  async register(accountInput, nickInput) {
    const account = String(accountInput || '').trim();
    const nick = String(nickInput || '').trim() || `Web-${account}`;
    if (!validNumber(account)) throw new Error('SpanSend ID must be 1–11 letters or digits');
    if (nick.length > 18) throw new Error('Display name max 18 characters');
    if (!this.mqttOnline) throw new Error('Signaling server is connecting, please retry');

    const conflict = await this.net.box.lookup(account, { claim: true });
    if (conflict.size > 0) throw new Error('This SpanSend ID is currently online on another device — pick another');

    this.account = account;
    this.nick = nick;
    this.net.box.bind(this.account);
    this.persist();
    this._pulse();
    this.emitChange();
  }

  rename(newNick) {
    const clean = String(newNick || '').trim().slice(0, 18);
    if (!clean) return;
    this.nick = clean;
    for (const id of new Set([...this.net.live, ...this.net.relayed])) this._sendProfile(id);
    this.persist();
    this.emitChange();
  }

  async addByNumber(rawNumber) {
    const n = String(rawNumber || '').trim();
    if (!validNumber(n)) throw new Error('Enter a 1–11 character alphanumeric ID');
    if (n.toLowerCase() === this.account.toLowerCase()) throw new Error('That is your own device ID');
    for (const [id, num] of Object.entries(this.numbers)) {
      if (this.friends[id] && num.toLowerCase() === n.toLowerCase()) {
        throw new Error('Already paired with this device');
      }
    }
    const found = await this.net.box.lookup(n, { claim: false });
    if (found.size === 0) {
      throw new Error('Device not found online (keep SpanSend open on the peer, or add via QR / LX3 card)');
    }
    let sent = 0;
    for (const id of found) {
      if (id === this.me || this.friends[id]) continue;
      this.numbers[id] = n;
      this._sendFriendRequest(id);
      sent++;
    }
    if (sent === 0) throw new Error('Already in your device list');
    this.persist();
    this.emitChange();
    return 'Pairing request sent — accept it under Contacts → Friend Requests on the peer device';
  }

  addByCard(rawCard) {
    const { account, id } = decodeCard(rawCard);
    if (id === this.me) throw new Error('That is your own QR code');
    if (this.friends[id]) {
      this.selectChat(id);
      return 'Already paired with this device';
    }
    this.numbers[id] = account;
    this._sendFriendRequest(id);
    this.persist();
    this.emitChange();
    return `Pairing request sent to ${account} — accept it on the peer device`;
  }

  _sendFriendRequest(id) {
    if (this.requests[id]) {
      this.approveRequest(id);
      return;
    }
    if (!this.outRequests[id]) this.outRequests[id] = secret();
    if (!this.asked.includes(id)) this.asked.push(id);
    this.removed = this.removed.filter((x) => x !== id);
    this.net.signal(id, {
      t: 'request',
      name: this.nick,
      a: this.account,
      r: this.outRequests[id],
    });
  }

  approveRequest(id) {
    const name = this.requests[id];
    if (!name) return;
    delete this.requests[id];
    this.asked = this.asked.filter((x) => x !== id);
    const token = this.inRequests[id];
    delete this.inRequests[id];
    this.friends[id] = name;
    this.net.signal(id, {
      t: 'approved',
      name: this.nick,
      a: this.account,
      r: token,
    });
    this.net.warm(id);
    this.activeChat = id;
    this.persist();
    this.notifyToast(`Paired with ${name}`);
    this.emitChange();
  }

  rejectRequest(id) {
    delete this.requests[id];
    delete this.inRequests[id];
    if (!this.removed.includes(id)) this.removed.push(id);
    this.net.signal(id, { t: 'rejected' });
    this.persist();
    this.emitChange();
  }

  removeFriend(id) {
    if (this.friends[id]) {
      const pkt = { t: 'unlink', token: secret() };
      this.net.signal(id, pkt);
      if (this.net.isReachable(id)) this.net.send(id, pkt);
    }
    delete this.friends[id];
    delete this.unread[id];
    this.net.drop(id);
    this.net.forgetPeer(id);
    if (this.activeChat === id) this.activeChat = Object.keys(this.friends)[0] || null;
    this.persist();
    this.emitChange();
  }

  selectChat(id) {
    this.activeChat = id;
    if (id && this.unread[id]) {
      delete this.unread[id];
      this.persist();
    }
    if (id && this.friends[id] && !this.net.isReachable(id)) {
      this.net.warm(id);
    }
    this.emitChange();
  }

  reconnectPeer(id) {
    if (!id || !this.friends[id]) return;
    this.net.forceReconnect(id);
    this.notifyToast('Session refreshed — reconnecting P2P / encrypted relay…');
    this.emitChange();
  }

  sendText(peerId, text) {
    const body = String(text || '').trim();
    if (!body) return;
    if (!this.friends[peerId]) throw new Error('Peer is not paired');
    if (body.length > 3000) throw new Error('Message limit is 3,000 characters');
    const p = {
      id: secret(),
      k: 'chat',
      gid: '',
      revision: 0,
      kind: 'text',
      body,
      seconds: 0,
      at: Date.now(),
    };
    this._enqueue(peerId, p);
    this._storeItem({ ...p, from: this.me, chat: peerId, name: this.nick });
    this.persist();
    this.emitChange();
  }

  async sendImageFile(peerId, file) {
    if (!this.friends[peerId]) throw new Error('Peer is not paired');
    const jpegBase64 = await compressImageToJpegBase64(file);
    this.sendImageBase64(peerId, jpegBase64);
  }

  sendImageBase64(peerId, jpegBase64) {
    if (!this.friends[peerId]) throw new Error('Peer is not paired');
    if (!jpegBase64) throw new Error('Image cache cleared');
    const p = {
      id: secret(),
      k: 'chat',
      gid: '',
      revision: 0,
      kind: 'image',
      body: jpegBase64,
      seconds: 0,
      at: Date.now(),
    };
    this._enqueue(peerId, p);
    this._storeItem({ ...p, from: this.me, chat: peerId, name: this.nick });
    this.persist();
    this.emitChange();
  }

  async forwardMessages(targetIds, msgs, { merged = false, comment = '' } = {}) {
    const targets = [...new Set(targetIds)].filter((id) => this.friends[id]);
    if (targets.length === 0) throw new Error('Select at least one recipient');
    const sorted = [...msgs]
      .filter((m) => m && m.kind !== 'gone')
      .sort((a, b) => (a.at || 0) - (b.at || 0));
    if (sorted.length === 0) throw new Error('No messages to forward');

    let sent = 0;
    const skipped = [];

    for (const targetId of targets) {
      if (merged && sorted.length > 1) {
        const lines = ['[Forwarded Chat History]'];
        for (const m of sorted) {
          const sender = m.from === this.me ? (this.nick || 'Me') : (this.friends[m.from] || m.name || 'Peer');
          const preview = m.kind === 'text'
            ? m.body
            : m.kind === 'image'
              ? '[Image]'
              : m.kind === 'audio'
                ? `[Voice ${m.seconds || 1}s]`
                : `[File] ${m.body}`;
          lines.push(`${sender}: ${preview}`);
        }
        let digest = lines.join('\n');
        if (digest.length > 2950) digest = `${digest.slice(0, 2945)}…`;
        this.sendText(targetId, digest);
        sent++;
      } else {
        for (const m of sorted) {
          if (m.kind === 'text') {
            this.sendText(targetId, m.body);
            sent++;
          } else if (m.kind === 'image') {
            if (!m.body) {
              skipped.push('[Image cache cleared]');
            } else {
              this.sendImageBase64(targetId, m.body);
              sent++;
            }
          } else if (isAttachment(m)) {
            try {
              await this.transfers.forwardAttachment(targetId, m);
              sent++;
            } catch (err) {
              skipped.push(err.message || m.body);
            }
          } else if (m.kind === 'audio') {
            this.sendText(targetId, `[Voice message ${m.seconds || 1}s]`);
            sent++;
          }
        }
      }
      if (comment && comment.trim()) {
        this.sendText(targetId, comment.trim());
      }
    }
    return { sent, skipped };
  }

  createAttachmentMessage(peerId, { kind, name, size, sha }) {
    if (!this.friends[peerId]) throw new Error('Peer is not paired');
    const mid = secret();
    const p = {
      id: mid,
      k: 'chat',
      gid: '',
      revision: 0,
      kind,
      body: name,
      sha,
      size,
      at: Date.now(),
    };
    this._enqueue(peerId, p);
    this._storeItem({ ...p, from: this.me, chat: peerId, name: this.nick });
    this.persist();
    return mid;
  }

  clearChatHistory(peerId) {
    this.items = this.items.filter((m) => m.chat !== peerId);
    this.persist();
    this.emitChange();
  }

  exportBackupJson() {
    return JSON.stringify({
      version: 1,
      seed: this.identity.seed,
      account: this.account,
      nick: this.nick,
      friends: this.friends,
      numbers: this.numbers,
      config: this.config,
    }, null, 2);
  }

  importBackupJson(text) {
    const data = JSON.parse(text);
    if (!data || typeof data.seed !== 'string') throw new Error('Invalid backup JSON');
    const idObj = Identity.create(data.seed);
    this.identity = idObj;
    this.account = data.account || '';
    this.nick = data.nick || '';
    this.friends = data.friends || {};
    this.numbers = data.numbers || {};
    if (data.config) this.config = { ...this.config, ...data.config };
    this.items = [];
    this.queue = [];
    this.requests = {};
    this.asked = [];
    this.activeChat = Object.keys(this.friends)[0] || null;
    this.persist();
    this._startNetwork();
    this.emitChange();
  }

  _enqueue(peerId, event) {
    this.queue.push({ to: [peerId], p: event });
    if (this.net.isReachable(peerId)) {
      this._flush(peerId);
    } else {
      this.net.warm(peerId);
    }
  }

  _flush(peerId) {
    if (!this.net.isReachable(peerId)) return;
    let win = this._windows.get(peerId);
    if (!win) {
      win = { due: new Map(), alarm: null, writing: false, retryAfter: 0, failures: 0, silentSince: null };
      this._windows.set(peerId, win);
    }
    if (win.writing) return;
    win.writing = true;
    if (win.alarm) { clearTimeout(win.alarm); win.alarm = null; }
    try {
      const now = Date.now();
      const relayed = this.net.isRelayed(peerId);
      const waiting = this.queue.filter((q) => q.to.includes(peerId)).map((q) => q.p);
      const ids = new Set(waiting.map((p) => p.id));
      for (const k of [...win.due.keys()]) if (!ids.has(k)) win.due.delete(k);

      for (const p of waiting) {
        const due = win.due.get(p.id);
        if (due == null && win.due.size >= (relayed ? 4 : 8)) break;
        if (due == null || due <= now) {
          const light = p.k === 'chat' && p.kind === 'text';
          if (win.silentSince == null) win.silentSince = now;
          const lastActivity = this.net.touched.get(peerId) || 0;
          const silentLimit = relayed ? 22000 : 9500;
          // Mirror Android delivery.dart: if messages stay unacked and channel is silent,
          // rebuild the link.
          if (now - win.silentSince > silentLimit && now - lastActivity > silentLimit && (win.failures >= 4 || (light && win.due.has(p.id)))) {
            win.writing = false;
            this._windows.delete(peerId);
            this.net.forceReconnect(peerId);
            return;
          }
          const ok = this.net.send(peerId, { t: 'event', p });
          if (ok) {
            win.failures = 0;
            win.due.set(p.id, now + (light ? (relayed ? 3500 : 2400) : (relayed ? 16000 : 10000)));
          } else {
            win.failures++;
            win.retryAfter = now + (win.failures < 4 ? 200 : 850);
            break;
          }
        }
      }
    } finally {
      win.writing = false;
      if (this.net.isReachable(peerId)) {
        const now = Date.now();
        let nextWake = win.retryAfter > now ? win.retryAfter : null;
        for (const t of win.due.values()) {
          if (nextWake === null || t < nextWake) nextWake = t;
        }
        if (nextWake !== null) {
          win.alarm = setTimeout(() => this._flush(peerId), Math.max(50, Math.min(10000, nextWake - now)));
        } else {
          this._windows.delete(peerId);
        }
      }
    }
  }

  _ack(peerId, mid) {
    const entry = this.queue.find((q) => q.p.id === mid && q.to.includes(peerId));
    if (!entry) return;
    entry.to = entry.to.filter((x) => x !== peerId);
    if (entry.to.length === 0) {
      this.queue = this.queue.filter((q) => q !== entry);
    }
    const win = this._windows.get(peerId);
    if (win) {
      win.due.delete(mid);
      win.silentSince = null;
      win.failures = 0;
    }
    this.persist();
    this.emitChange();
    queueMicrotask(() => this._flush(peerId));
  }

  _sendProfile(peerId) {
    this.net.send(peerId, {
      t: 'name',
      a: this.account,
      name: this.nick,
      portrait: '',
    });
  }

  _peerState(id, up) {
    if (up) {
      this._flush(id);
      this.transfers.connected(id);
      this._sendProfile(id);
    } else {
      this.transfers.offline(id);
      const win = this._windows.get(id);
      if (win?.alarm) clearTimeout(win.alarm);
      this._windows.delete(id);
    }
    this.emitChange();
  }

  _control(id, e) {
    if (!this.registered || id === this.me || !validId(id)) return;
    if (e.t === 'rejected') {
      if (this.asked.includes(id)) {
        this.asked = this.asked.filter((x) => x !== id);
        delete this.outRequests[id];
        this.persist();
        this.notifyToast('Pairing request declined');
        this.emitChange();
      }
      return;
    }
    if (e.t === 'unlink') {
      if (!validPid(e.token)) return;
      const ackPkt = { t: 'unlinkOk', token: e.token };
      this.net.signal(id, ackPkt);
      if (this.net.isReachable(id)) this.net.send(id, ackPkt);
      if (this.friends[id]) {
        delete this.friends[id];
        delete this.unread[id];
        this.net.drop(id);
        this.net.forgetPeer(id);
        if (this.activeChat === id) this.activeChat = Object.keys(this.friends)[0] || null;
        this.persist();
        this.notifyToast('Peer removed this connection');
        this.emitChange();
      }
      return;
    }
    if (e.t === 'hello' || e.t === 'unlinkOk') return;

    const name = String(e.name || 'Peer Device').trim().slice(0, 18) || 'Peer Device';
    if (validNumber(e.a)) this.numbers[id] = e.a;

    if (e.t === 'request') {
      if (this.removed.includes(id)) {
        this.net.signal(id, { t: 'rejected' });
        return;
      }
      if (this.friends[id]) {
        this.net.signal(id, { t: 'approved', name: this.nick, a: this.account, r: e.r });
        this.net.check(id);
        return;
      }
      if (this.requests[id]) return;
      if (validPid(e.r)) this.inRequests[id] = e.r;
      this.requests[id] = name;
      if (this.asked.includes(id)) {
        this.approveRequest(id);
        return;
      }
      this.persist();
      this.notifyToast(`${name} wants to pair`);
      this.onIncomingNotify('New Pairing Request', `${name} wants to pair`);
      this.emitChange();
    } else if (e.t === 'approved' && this.asked.includes(id)) {
      if (e.r != null && e.r !== this.outRequests[id]) return;
      this.asked = this.asked.filter((x) => x !== id);
      delete this.outRequests[id];
      this.friends[id] = name;
      if (!this.activeChat) this.activeChat = id;
      this.persist();
      this.notifyToast(`Paired with ${name}`);
      this.net.warm(id);
      this.emitChange();
    }
  }

  _receive(id, p) {
    if (p.t === 'unlink' || p.t === 'unlinkOk') {
      this._control(id, p);
      return;
    }
    switch (p.t) {
      case 'ack':
        this._ack(id, p.id);
        break;
      case 'phone': {
        if (p.op === 'ring' && typeof p.cid === 'string' && /^(voice|video)\/[\w-]{20}$/.test(p.cid)) {
          const busyPkt = { t: 'phone', cid: p.cid, op: 'busy' };
          if (p.viaBox || !this.net.isReachable(id)) this.net.signal(id, busyPkt);
          else this.net.send(id, busyPkt);
          this.notifyToast(`${this.friends[id] || 'Peer'} started a call (Web Bridge supports messages & files only)`);
        }
        break;
      }
      case 'name': {
        const n = String(p.name || '').trim().slice(0, 18);
        if (n && this.friends[id]) this.friends[id] = n;
        if (validNumber(p.a)) this.numbers[id] = p.a;
        this.persist();
        this.emitChange();
        break;
      }
      case 'event': {
        const e = p.p;
        if (!e || typeof e.id !== 'string' || e.id.length !== 20) return;
        const key = `${id}:${e.id}`;
        if (!this.seen.includes(key)) {
          this._applyEvent(id, e);
          this.seen.push(key);
          if (this.seen.length > 2400) this.seen.shift();
          this.persist();
          this.emitChange();
        }
        this.net.send(id, { t: 'ack', id: e.id });
        break;
      }
      case 'filePull':
        this.transfers.serve(id, p);
        break;
      case 'fileProgress':
        this.transfers.updateSent(id, p);
        break;
      case 'fileReceived':
        this.transfers.receipt(id, p);
        break;
      case 'fileBlock':
      case 'fileMissing':
        this.transfers.receiveFrame(id, p);
        break;
      default:
        break;
    }
  }

  _applyEvent(id, e) {
    if (e.k === 'chat') {
      if ((e.gid || '') !== '') return; // Desktop file/text assistant focuses on 1:1 direct chats
      const kind = e.kind;
      if (!['text', 'image', 'audio', 'file', 'video'].includes(kind)) return;
      const item = {
        id: e.id,
        chat: id,
        gid: '',
        from: id,
        name: this.friends[id] || 'Peer',
        kind,
        body: e.body,
        seconds: e.seconds || 0,
        at: Date.now(),
      };
      if (isAttachment(e)) {
        item.sha = e.sha;
        item.size = e.size;
      }
      this._storeItem(item);
      if (this.activeChat !== id || document.hidden) {
        this.unread[id] = (this.unread[id] || 0) + 1;
        const preview = kind === 'text' ? item.body : kind === 'image' ? '[Image]' : `[File] ${item.body}`;
        this.onIncomingNotify(item.name, preview);
      }
    } else if (e.k === 'undo') {
      const target = this.items.find((m) => m.from === id && m.id === e.ref);
      if (target) {
        target.kind = 'gone';
        target.body = '';
      }
    }
  }

  _storeItem(item) {
    this.items.push(item);
    while (this.items.length > 400) this.items.shift();
  }

  _pulse() {
    if (!this.registered) return;
    if (this.net.online) {
      for (const id of this.asked) {
        this.net.signal(id, {
          t: 'request',
          name: this.nick,
          a: this.account,
          r: this.outRequests[id] || (this.outRequests[id] = secret()),
        });
      }
    }
    this._scheduleContacts(true);
    this.emitChange();
  }

  _scheduleContacts(refresh = false) {
    if (!this.registered) return;
    if (refresh) {
      for (const id of [...this.net.sessions.keys()]) {
        if (!this.friends[id]) { this.net.drop(id); continue; }
        if (this.net.live.has(id)) {
          this.net.check(id);
          this._flush(id);
        } else if (Date.now() - (this.net.created.get(id) || 0) > 26500) {
          this.net.drop(id, { keepRelay: true });
        }
      }
      for (const id of [...this.net.relayed]) {
        if (!this.friends[id]) { this.net.drop(id); continue; }
        this.net.check(id);
        this._flush(id);
      }
      if (this.activeChat && this.friends[this.activeChat]) {
        this.net.check(this.activeChat, { urgent: true });
      }
    }
    if (!this.net.online) return;
    for (const q of this.queue) {
      for (const peerId of q.to) {
        if (!this.net.isReachable(peerId) && this.friends[peerId]) {
          this.net.check(peerId, { urgent: true });
        } else if (this.net.isReachable(peerId)) {
          this._flush(peerId);
        }
      }
    }
    if (refresh) {
      for (const peerId of Object.keys(this.friends)) {
        if (!this.net.sessions.has(peerId) && !this.net.isReachable(peerId)) this.net.check(peerId);
      }
    }
  }

  isPendingMsg(mid) {
    return this.queue.some((q) => q.p.id === mid);
  }

  history(chatId) {
    return this.items.filter((m) => m.chat === chatId);
  }

  notifyToast(msg) {
    this.onToast(msg);
  }

  emitChange() {
    this.onChange();
  }

  persist() {
    try {
      // Keep text & attachment metadata in localStorage; trim huge inline base64 images if storage gets tight
      const persistItems = this.items.slice(-200).map((it) => {
        if (it.kind === 'image' && it.body && it.body.length > 200000) {
          return { ...it, body: '' };
        }
        return it;
      });
      localStorage.setItem(STORAGE_KEY, JSON.stringify({
        seed: this.identity.seed,
        account: this.account,
        nick: this.nick,
        friends: this.friends,
        numbers: this.numbers,
        requests: this.requests,
        inRequests: this.inRequests,
        outRequests: this.outRequests,
        asked: this.asked,
        removed: this.removed,
        unread: this.unread,
        seen: this.seen.slice(-500),
        items: persistItems,
        queue: this.queue.slice(-50),
        config: this.config,
        trial: this.trialActive ? this.trial : null,
      }));
    } catch {
      // ignore quota exceeded
    }
  }

  _load() {
    try {
      const raw = localStorage.getItem(STORAGE_KEY);
      if (!raw) return;
      const o = JSON.parse(raw);
      if (o.seed) this.identity = Identity.create(o.seed);
      this.account = o.account || '';
      this.nick = o.nick || '';
      this.friends = o.friends || {};
      this.numbers = o.numbers || {};
      this.requests = o.requests || {};
      this.inRequests = o.inRequests || {};
      this.outRequests = o.outRequests || {};
      this.asked = o.asked || [];
      this.removed = o.removed || [];
      this.unread = o.unread || {};
      this.seen = o.seen || [];
      this.items = o.items || [];
      this.queue = o.queue || [];
      if (o.config) this.config = { ...this.config, ...o.config };
      if (o.trial && typeof o.trial.expiresAt === 'number' && o.trial.expiresAt > Date.now() && !this.hasPermanentTurn) {
        this.trial = o.trial;
      } else {
        this.trial = null;
        if (!this.hasPermanentTurn) this.config.forceTurn = false;
      }
      this.activeChat = Object.keys(this.friends)[0] || null;
    } catch {
      // ignore corrupted storage
    }
  }
}

async function compressImageToJpegBase64(file) {
  const bitmap = await createImageBitmap(file);
  let w = bitmap.width;
  let h = bitmap.height;
  const maxDim = 1360;
  if (Math.max(w, h) > maxDim) {
    const scale = maxDim / Math.max(w, h);
    w = Math.max(1, Math.round(w * scale));
    h = Math.max(1, Math.round(h * scale));
  }
  const canvas = document.createElement('canvas');
  const ctx = canvas.getContext('2d');
  for (let attempt = 0; attempt < 6; attempt++) {
    canvas.width = w;
    canvas.height = h;
    ctx.fillStyle = '#ffffff';
    ctx.fillRect(0, 0, w, h);
    ctx.drawImage(bitmap, 0, 0, w, h);
    const blob = await new Promise((res) => canvas.toBlob(res, 'image/jpeg', 0.81));
    if (blob && blob.size <= 192 * 1024) {
      bitmap.close();
      return b64Encode(new Uint8Array(await blob.arrayBuffer()));
    }
    w = Math.max(1, Math.round(w * 0.76));
    h = Math.max(1, Math.round(h * 0.76));
  }
  bitmap.close();
  throw new Error('Image too large — send via "Send File" for original quality');
}
