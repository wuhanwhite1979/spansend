// SpanSend Web - High-speed P2P file transfer engine (compatible with lib/transfers.dart v2/v3)
import { Sha256, b64Decode, sha256File, transferKey, validPid } from './crypto.js?v=1.0.1';

const BLOCK = 96 * 1024;
const RELAY_BLOCK = 12 * 1024;
const RELAY_WINDOW = 3;
const RELAY_DELAY_MS = 85;
const WINDOW = 24;
const MAX_WINDOW = 96;

export function formatBytes(size) {
  if (size < 1024) return `${size} B`;
  if (size < 1024 * 1024) return `${(size / 1024).toFixed(1)} KB`;
  if (size >= 1024 ** 3) return `${(size / (1024 ** 3)).toFixed(2)} GB`;
  return `${(size / (1024 * 1024)).toFixed(1)} MB`;
}

export function isAttachment(msg) {
  return msg.kind === 'file' || msg.kind === 'video';
}

export function sanitizeFilename(name) {
  const clean = String(name || 'file').replace(/[/\\<>:"|?*\x00-\x1f\x7f-\x9f]/g, '_').trim();
  return clean && clean !== '.' && clean !== '..' ? clean.slice(0, 200) : 'download.bin';
}

class TransferMeter {
  constructor() {
    this.last = -1;
    this.at = 0;
    this.rate = 0;
  }
  record(bytes, now) {
    const dt = now - this.at;
    if (this.last < 0 || dt < 0 || dt > 4500 || bytes < this.last) {
      this.rate = 0;
    } else if (dt < 180 || bytes === this.last) {
      return;
    } else {
      const sample = ((bytes - this.last) * 1000) / dt;
      this.rate = this.rate === 0 ? sample : this.rate * 0.68 + sample * 0.32;
    }
    this.at = now;
    this.last = bytes;
  }
  text(size, now) {
    if (this.rate < 1 || this.last <= 0 || this.last >= size || now - this.at > 4500) return null;
    const sec = Math.max(1, Math.ceil((size - this.last) / this.rate));
    const eta = sec >= 3600
      ? `${(sec / 3600).toFixed(1)}h`
      : sec >= 60
        ? `${Math.ceil(sec / 60)}m`
        : `${sec}s`;
    const speed = this.rate >= 1048576
      ? `${(this.rate / 1048576).toFixed(1)} MB/s`
      : this.rate >= 1024
        ? `${(this.rate / 1024).toFixed(1)} KB/s`
        : `${Math.round(this.rate)} B/s`;
    return `${speed} · ~${eta} left`;
  }
}

export class Transfers {
  constructor(client) {
    this.client = client;
    this.localFiles = new Map(); // mid -> File (outbound files kept as zero-RAM handles)
    this.completedBlobs = new Map(); // token -> { url, name, savedToDisk }
    this.sentStatus = new Map(); // mid -> Map<peerId, { bytes, state, meter }>
    this._uploads = new Map(); // `${mid}:${peerId}` -> upload job
    this._downloads = new Map(); // token -> DownloadTask
    this.saveDirHandle = null; // Optional FileSystemDirectoryHandle for streaming direct-to-disk
  }

  get saveDirName() {
    return this.saveDirHandle ? this.saveDirHandle.name : null;
  }

  async pickSaveDirectory() {
    if (!window.showDirectoryPicker) {
      throw new Error('Default folder streaming requires desktop Chrome or Edge');
    }
    const dir = await window.showDirectoryPicker({ mode: 'readwrite' });
    this.saveDirHandle = dir;
    this.client.emitChange();
    return dir.name;
  }

  clearSaveDirectory() {
    this.saveDirHandle = null;
    this.client.emitChange();
  }

  busy(peerId) {
    for (const u of this._uploads.values()) if (u.peer === peerId) return true;
    for (const d of this._downloads.values()) if (d.author === peerId) return true;
    return false;
  }

  offline(peerId) {
    for (const [k, u] of this._uploads) {
      if (u.peer === peerId) this._uploads.delete(k);
    }
    for (const d of this._downloads.values()) {
      if (d.author === peerId) d.resetSpeed();
    }
    for (const peers of this.sentStatus.values()) {
      const s = peers.get(peerId);
      if (s && s.state !== '已接收') {
        s.state = '等待重连';
        s.meter = new TransferMeter();
      }
    }
    this.client.emitChange();
  }

  connected(peerId) {
    for (const d of this._downloads.values()) {
      if (d.author === peerId && !d.checking) d.request();
    }
  }

  getOutboundStatus(msg) {
    const peers = this.sentStatus.get(msg.id);
    if (!peers || peers.size === 0) {
      if (msg.received) return { text: 'Received by peer', pct: 100, speed: null, done: true };
      if (!this.localFiles.has(msg.id)) return { text: 'Page reloaded — re-send file to share again', pct: 0, speed: null, done: false };
      return { text: 'Waiting for peer to accept', pct: 0, speed: null, done: false };
    }
    const s = peers.values().next().value;
    if (s.state === '已接收') return { text: 'Received by peer', pct: 100, speed: null, done: true };
    const pct = msg.size > 0 ? Math.min(100, Math.floor((s.bytes / msg.size) * 100)) : 0;
    const stateMap = { '接收中': 'Receiving', '已暂停': 'Paused', '校验中': 'Verifying', '校验失败': 'Verify failed', '等待重连': 'Reconnecting' };
    const stLabel = stateMap[s.state] || s.state;
    return {
      text: `Peer ${stLabel} · ${pct}% (${formatBytes(s.bytes)} / ${formatBytes(msg.size)})`,
      pct,
      speed: s.state === '接收中' ? s.meter.text(msg.size, Date.now()) : null,
      done: false,
    };
  }

  getInboundStatus(msg) {
    const token = transferKey(msg.from, msg.id);
    const done = this.completedBlobs.get(token);
    if (done) {
      return {
        state: 'done',
        text: done.savedToDisk ? `Saved to folder (${done.name})` : 'Download complete',
        pct: 100,
        speed: null,
        url: done.url,
        name: done.name,
        savedToDisk: done.savedToDisk,
      };
    }
    const dl = this._downloads.get(token);
    if (dl) {
      const pct = msg.size > 0 ? Math.min(100, Math.floor((dl.offset / msg.size) * 100)) : 0;
      return {
        state: dl.checking ? 'checking' : 'running',
        text: dl.checking
          ? 'Verifying SHA-256…'
          : `Receiving · ${pct}% (${formatBytes(dl.offset)} / ${formatBytes(msg.size)})`,
        pct,
        speed: dl.checking ? null : dl.meter.text(msg.size, Date.now()),
        streamed: Boolean(dl.writable),
      };
    }
    return {
      state: 'idle',
      text: 'Tap to receive file',
      pct: 0,
      speed: null,
    };
  }

  async prepareAndSend(peerId, file, onHashProgress) {
    const kind = file.size > 0 && ((file.type && file.type.startsWith('video/')) || /\.(mp4|mov|mkv|webm|m4v)$/i.test(file.name))
      ? 'video'
      : 'file';
    const sha = await sha256File(file, onHashProgress);
    const mid = this.client.createAttachmentMessage(peerId, {
      kind,
      name: sanitizeFilename(file.name),
      size: file.size,
      sha,
    });
    this.localFiles.set(mid, file);
    this.client.emitChange();
    return mid;
  }

  async getForwardableFile(msg) {
    if (msg.from === this.client.me) {
      return this.localFiles.get(msg.id) || null;
    }
    const token = transferKey(msg.from, msg.id);
    const done = this.completedBlobs.get(token);
    if (!done) return null;
    if (done.blob) return done.blob;
    if (done.fileHandle) {
      try {
        return await done.fileHandle.getFile();
      } catch {
        return null;
      }
    }
    return null;
  }

  canForwardAttachment(msg) {
    if (!isAttachment(msg)) return false;
    if (msg.from === this.client.me) return this.localFiles.has(msg.id);
    const done = this.completedBlobs.get(transferKey(msg.from, msg.id));
    return Boolean(done && (done.blob || done.fileHandle));
  }

  async forwardAttachment(peerId, originalMsg) {
    const file = await this.getForwardableFile(originalMsg);
    if (!file) {
      throw new Error(
        originalMsg.from === this.client.me
          ? `Local file handle for "${originalMsg.body}" expired after reload — please re-send`
          : `Receive "${originalMsg.body}" first before forwarding`
      );
    }
    const mid = this.client.createAttachmentMessage(peerId, {
      kind: originalMsg.kind,
      name: sanitizeFilename(originalMsg.body),
      size: originalMsg.size,
      sha: originalMsg.sha,
    });
    this.localFiles.set(mid, file);
    this.client.emitChange();
    return mid;
  }

  updateSent(peer, frame) {
    const { id: mid, bytes, state } = frame;
    if (!validPid(mid) || typeof bytes !== 'number' || bytes < 0) return;
    if (!['接收中', '已暂停', '校验中', '校验失败'].includes(state)) return;
    const msg = this.client.items.find((e) => e.id === mid && e.from === this.client.me && e.chat === peer);
    if (!msg || bytes > msg.size) return;
    if (state === '已暂停' || state === '校验失败') {
      this._uploads.delete(`${mid}:${peer}`);
    }
    if (!this.sentStatus.has(mid)) this.sentStatus.set(mid, new Map());
    const peers = this.sentStatus.get(mid);
    const entry = peers.get(peer) || { bytes: 0, state, meter: new TransferMeter() };
    entry.bytes = bytes;
    entry.state = state;
    if (state === '接收中') {
      entry.meter.record(bytes, Date.now());
    } else {
      entry.meter = new TransferMeter();
    }
    peers.set(peer, entry);
    this.client.emitChange();
  }

  receipt(peer, frame) {
    const { id: mid, sha } = frame;
    if (!validPid(mid)) return;
    const msg = this.client.items.find(
      (e) => e.from === this.client.me && e.id === mid && e.chat === peer && e.sha === sha
    );
    if (!msg) return;
    msg.received = true;
    if (!this.sentStatus.has(mid)) this.sentStatus.set(mid, new Map());
    this.sentStatus.get(mid).set(peer, { bytes: msg.size, state: '已接收', meter: new TransferMeter() });
    this._uploads.delete(`${mid}:${peer}`);
    this.client.persist();
    this.client.emitChange();
  }

  async serve(peer, req) {
    const mid = req.id;
    const start = req.offset;
    if (!validPid(mid) || typeof start !== 'number' || start < 0) return;
    const msg = this.client.items.find((e) => e.from === this.client.me && e.id === mid && e.chat === peer);
    const file = this.localFiles.get(mid);
    if (!msg || !file || file.size !== msg.size) {
      this.client.net.send(peer, { t: 'fileMissing', id: mid });
      return;
    }
    const size = file.size;
    if (start >= size) return;

    const relayed = this.client.net.isRelayed(peer);
    const reqBlockSize = typeof req.blockSize === 'number' && req.blockSize >= 4096 && req.blockSize <= BLOCK
      ? req.blockSize
      : BLOCK;
    const blockSize = relayed ? Math.min(reqBlockSize, RELAY_BLOCK) : reqBlockSize;
    const binary = !relayed && req.v === 2 && blockSize === BLOCK;
    const fast = binary && req.burst === 3;
    const maxCount = relayed ? 4 : (fast ? MAX_WINDOW : WINDOW);
    const count = (req.v === 2 || relayed) && typeof req.blocks === 'number'
      ? Math.max(1, Math.min(maxCount, req.blocks))
      : (relayed ? RELAY_WINDOW : 4);
    const limit = start + Math.min(size - start, count * blockSize);
    const key = `${mid}:${peer}`;
    const existing = this._uploads.get(key);
    const batch = fast && typeof req.batch === 'number' ? Math.max(1, Math.min(3, req.batch)) : 1;
    const budget = fast && typeof req.budget === 'number' ? Math.max(196608, Math.min(3145728, req.budget)) : 524288;

    if (existing && start === existing.limit && existing.fast === fast && existing.blockSize === blockSize && existing.relayed === relayed && limit - existing.pos <= maxCount * blockSize) {
      existing.limit = limit;
      existing.batch = batch;
      existing.budget = budget;
      return;
    }
    if (!existing && this._uploads.size >= 5) return;

    const job = { peer, pos: start, limit, fast, batch, budget, blockSize, relayed };
    this._uploads.set(key, job);
    const isLive = () => this._uploads.get(key) === job && this.client.net.isReachable(peer);

    try {
      while (isLive() && job.pos < job.limit) {
        const chunkLen = Math.min(job.limit - job.pos, job.blockSize * (fast ? job.batch : 1));
        const buf = await file.slice(job.pos, job.pos + chunkLen).arrayBuffer();
        if (!isLive()) return;
        const bytes = new Uint8Array(buf);
        let retries = 0;
        while (isLive()) {
          let ok;
          if (binary) {
            ok = await this.client.net.sendBinaryBlock(peer, mid, job.pos, bytes, {
              fast: job.fast,
              budget: job.budget,
            });
          } else {
            ok = this.client.net.sendLegacyBlock(peer, mid, job.pos, bytes, {
              v: req.v === 2 ? 2 : 1,
              bs: job.blockSize !== BLOCK ? job.blockSize : null,
            });
          }
          if (ok) break;
          if (++retries > 160 || !isLive()) return;
          await new Promise((r) => setTimeout(r, Math.min(24, Math.max(2, retries))));
        }
        job.pos += bytes.length;
        if (job.relayed || this.client.net.isRelayed(peer)) {
          await new Promise((r) => setTimeout(r, RELAY_DELAY_MS));
        }
      }
    } catch {
      if (isLive()) this.client.net.send(peer, { t: 'fileMissing', id: mid });
    } finally {
      if (this._uploads.get(key) === job) this._uploads.delete(key);
    }
  }

  async toggleDownload(msg, { forcePicker = false } = {}) {
    const token = transferKey(msg.from, msg.id);
    if (this._downloads.has(token)) {
      this.pauseDownload(token);
      return;
    }
    if (this.completedBlobs.has(token)) {
      const done = this.completedBlobs.get(token);
      if (done.url) triggerBrowserDownload(done.url, done.name);
      return;
    }
    if (this._downloads.size >= 2) {
      this.client.notifyToast('Two transfers are already running — please wait');
      return;
    }

    let writable = null;
    let fileHandle = null;
    let savedName = sanitizeFilename(msg.body);
    try {
      if (this.saveDirHandle && !forcePicker) {
        const fh = await this._uniqueFileHandle(this.saveDirHandle, savedName);
        fileHandle = fh;
        savedName = fh.name;
        writable = await fh.createWritable();
      } else if (forcePicker && window.showSaveFilePicker) {
        const fh = await window.showSaveFilePicker({ suggestedName: savedName });
        fileHandle = fh;
        savedName = fh.name;
        writable = await fh.createWritable();
      } else if (!this.saveDirHandle && msg.size >= 256 * 1024 * 1024 && window.showSaveFilePicker) {
        // For files >= 256MB without a default folder, prompt save location for streaming to disk
        const fh = await window.showSaveFilePicker({ suggestedName: savedName });
        fileHandle = fh;
        savedName = fh.name;
        writable = await fh.createWritable();
      }
    } catch (err) {
      if (err && err.name === 'AbortError') return;
      // Fallback to in-memory Blob download
      writable = null;
      fileHandle = null;
    }

    const task = new DownloadTask(this, msg, token, writable, savedName, fileHandle);
    this._downloads.set(token, task);
    this.client.emitChange();
    task.begin();
  }

  async _uniqueFileHandle(dirHandle, desiredName) {
    const dot = desiredName.lastIndexOf('.');
    const stem = dot > 0 ? desiredName.slice(0, dot) : desiredName;
    const ext = dot > 0 ? desiredName.slice(dot) : '';
    let candidate = desiredName;
    for (let i = 0; i < 100; i++) {
      try {
        await dirHandle.getFileHandle(candidate, { create: false });
        candidate = `${stem} (${i + 1})${ext}`;
      } catch {
        return await dirHandle.getFileHandle(candidate, { create: true });
      }
    }
    return await dirHandle.getFileHandle(`${stem}_${Date.now()}${ext}`, { create: true });
  }

  receiveFrame(from, frame) {
    if (!validPid(frame.id)) return;
    const token = transferKey(from, frame.id);
    const dl = this._downloads.get(token);
    if (!dl || dl.author !== from) return;
    if (frame.t === 'fileMissing') {
      this.pauseDownload(token, 'File is no longer available on the sender device');
      return;
    }
    dl.accept(frame);
  }

  pauseDownload(token, toastMsg) {
    const dl = this._downloads.get(token);
    if (!dl) return;
    this._downloads.delete(token);
    dl.cancel(toastMsg && toastMsg.includes('校验失败') ? '校验失败' : '已暂停');
    if (toastMsg) this.client.notifyToast(toastMsg);
    this.client.emitChange();
  }

  dispose() {
    this._uploads.clear();
    for (const token of [...this._downloads.keys()]) {
      this.pauseDownload(token);
    }
    for (const d of this.completedBlobs.values()) {
      if (d.url) URL.revokeObjectURL(d.url);
    }
    this.completedBlobs.clear();
  }
}

class DownloadTask {
  constructor(owner, msg, token, writable, savedName, fileHandle = null) {
    this.owner = owner;
    this.msg = msg;
    this.token = token;
    this.author = msg.from;
    this.size = msg.size;
    this.writable = writable;
    this.fileHandle = fileHandle;
    this.savedName = savedName;

    this.chunks = writable ? null : [];
    this.hasher = new Sha256();
    this.offset = 0;
    this.next = 0;
    this.until = 0;
    this.reqBlock = BLOCK;
    this.lastPaint = 0;
    this.checking = false;
    this.cancelled = false;
    this.legacy = false;
    this.accelerated = false;
    this.meter = new TransferMeter();
    this.pending = new Map();
    this.alarm = null;
    this._writeChain = Promise.resolve();
  }

  get current() {
    return !this.cancelled && this.owner._downloads.get(this.token) === this;
  }

  get window() {
    if (this.owner.client.net.isRelayed(this.author)) return RELAY_WINDOW;
    if (this.legacy) return 4;
    if (!this.accelerated) return WINDOW;
    if (this.meter.rate === 0) return WINDOW;
    return Math.max(12, Math.min(MAX_WINDOW, Math.ceil((this.meter.rate * 0.42) / BLOCK)));
  }

  resetSpeed() {
    this.meter = new TransferMeter();
    this.accelerated = false;
    this.pending.clear();
    this.lastPaint = 0;
  }

  report(state) {
    if (!this.owner.client.net.isReachable(this.author)) return;
    this.owner.client.net.send(this.author, {
      t: 'fileProgress',
      id: this.msg.id,
      bytes: this.offset,
      state,
    });
  }

  begin() {
    if (this.size === 0) {
      this._writeChain = this._finish();
      return;
    }
    this.request();
  }

  request({ extend = false } = {}) {
    if (!this.current || this.checking) return;
    if (this.alarm) clearTimeout(this.alarm);
    this.alarm = setTimeout(() => this.request(), 5000);
    if (!extend && this.next > this.offset) return;
    if (!this.owner.client.net.isReachable(this.author)) {
      this.owner.client.net.warm(this.author);
      return;
    }
    const relayed = this.owner.client.net.isRelayed(this.author);
    const step = relayed ? RELAY_BLOCK : BLOCK;
    if (extend && step !== this.reqBlock) return;
    const start = extend ? this.until : this.offset;
    if (!extend) {
      this.reqBlock = step;
      this.pending.clear();
      this.next = this.offset;
      if (this.meter.last < 0) this.meter.record(this.offset, Date.now());
      this.report('接收中');
    }
    const slots = this.window;
    const count = extend ? slots - Math.floor((this.until - this.offset) / step) : slots;
    if (count <= 0 || start >= this.size) return;
    this.until = start + Math.min(this.size - start, step * count);
    const bps = this.meter.rate;
    const batch = bps === 0 || bps >= 4194304 ? 3 : bps >= 1048576 ? 2 : 1;
    const packet = {
      t: 'filePull',
      id: this.msg.id,
      offset: start,
      blocks: count,
      v: 2,
    };
    if (relayed) {
      packet.blockSize = step;
    } else if (!this.legacy) {
      packet.burst = 3;
      packet.batch = batch;
      packet.budget = bps <= 0 ? 524288 : Math.max(196608, Math.min(3145728, Math.round(bps * 0.12)));
    }
    this.owner.client.net.send(this.author, packet);
  }

  accept(frame) {
    const at = frame.offset;
    const step = this.reqBlock;
    if (!this.current || this.checking || typeof at !== 'number' || at < this.next || at >= this.until || (at - this.next) % step !== 0) {
      return;
    }
    let bytes;
    if (frame.data instanceof Uint8Array) {
      bytes = frame.data;
    } else if (typeof frame.data === 'string') {
      if (frame.v !== 2 && !this.legacy && step === BLOCK) {
        this.legacy = true;
        this.until = this.offset + Math.min(this.size - this.offset, 4 * BLOCK);
      }
      bytes = b64Decode(frame.data);
    } else {
      return;
    }
    const end = at + bytes.length;
    if (
      bytes.length === 0 ||
      bytes.length > (frame.data instanceof Uint8Array ? 3 : 1) * step ||
      end > this.until ||
      end > this.size ||
      (end < this.size && bytes.length % step !== 0)
    ) {
      return;
    }
    if (bytes.length > step) this.accelerated = true;
    for (const [k, v] of this.pending) {
      if (at < k + v.length && end > k) return;
    }
    if (at !== this.next) {
      this.pending.set(at, bytes);
      return;
    }
    this._reserve(bytes);
    while (this.pending.has(this.next)) {
      const b = this.pending.get(this.next);
      this.pending.delete(this.next);
      this._reserve(b);
    }
  }

  _reserve(bytes) {
    this.next += bytes.length;
    this._writeChain = this._writeChain.then(async () => {
      if (!this.current) return;
      this.hasher.update(bytes);
      if (this.writable) {
        await this.writable.write(bytes);
      } else {
        this.chunks.push(bytes.slice());
      }
      if (!this.current) return;
      this.offset += bytes.length;
      if (this.offset === this.size) {
        await this._finish();
        return;
      }
      const now = Date.now();
      if (now - this.lastPaint >= 300) {
        this.lastPaint = now;
        this.meter.record(this.offset, now);
        this.report('接收中');
        this.owner.client.emitChange();
      }
      const step = this.reqBlock;
      if (this.offset === this.until) {
        this.request();
      } else if (!this.legacy && !this.owner.client.net.isRelayed(this.author) && this.until < this.size && this.until - this.offset <= Math.floor(this.window / 2) * step) {
        this.request({ extend: true });
      }
    }).catch(() => {
      this.owner.pauseDownload(this.token, 'Disk write failed — transfer paused');
    });
  }

  async _finish() {
    this.checking = true;
    if (this.alarm) { clearTimeout(this.alarm); this.alarm = null; }
    this.report('校验中');
    this.owner.client.emitChange();

    const hash = this.hasher.hex();
    if (!this.current) return;
    if (hash !== this.msg.sha) {
      if (this.writable) { try { await this.writable.abort(); } catch {} this.writable = null; }
      this.owner.pauseDownload(this.token, 'SHA-256 verification failed — please retry');
      return;
    }

    let url = null;
    let blob = null;
    let savedToDisk = false;
    if (this.writable) {
      await this.writable.close();
      this.writable = null;
      savedToDisk = true;
    } else {
      blob = new Blob(this.chunks, { type: 'application/octet-stream' });
      this.chunks = null;
      url = URL.createObjectURL(blob);
      triggerBrowserDownload(url, this.savedName);
    }

    this.owner.client.net.send(this.author, { t: 'fileReceived', id: this.msg.id, sha: hash });
    this.owner.completedBlobs.set(this.token, {
      url,
      blob,
      fileHandle: this.fileHandle,
      name: this.savedName,
      savedToDisk,
    });
    this.owner._downloads.delete(this.token);
    this.owner.client.notifyToast(savedToDisk ? `Saved: ${this.savedName}` : `Received: ${this.savedName}`);
    this.owner.client.emitChange();
  }

  cancel(reportState) {
    this.cancelled = true;
    if (this.alarm) { clearTimeout(this.alarm); this.alarm = null; }
    this.report(reportState);
    if (this.writable) {
      const w = this.writable;
      this.writable = null;
      this._writeChain.finally(() => { try { w.abort(); } catch {} });
    }
    this.chunks = null;
  }
}

export function triggerBrowserDownload(url, filename) {
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
}
