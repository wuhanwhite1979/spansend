// SpanSend Web - Cryptographic primitives (100% wire-compatible with lib/signal.dart)
// Uses pure-BigInt RFC 7748 X25519 + streaming SHA-256 + WebCrypto HKDF-SHA256 / AES-256-GCM.

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

export function utf8Encode(str) {
  return textEncoder.encode(str);
}

export function utf8Decode(bytes) {
  return textDecoder.decode(bytes);
}

export function asciiEncode(str) {
  const out = new Uint8Array(str.length);
  for (let i = 0; i < str.length; i++) out[i] = str.charCodeAt(i) & 0x7f;
  return out;
}

export function asciiDecode(bytes) {
  let s = '';
  for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
  return s;
}

export function b64UrlEncode(bytes) {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

export function b64UrlDecode(str) {
  const norm = str.replace(/-/g, '+').replace(/_/g, '/');
  const pad = (4 - (norm.length % 4)) % 4;
  const bin = atob(norm + '='.repeat(pad));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function b64Encode(bytes) {
  let bin = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(bin);
}

export function b64Decode(str) {
  const bin = atob(str);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function randomBytes(n) {
  const b = new Uint8Array(n);
  crypto.getRandomValues(b);
  return b;
}

// Matches Dart secret([int n = 15]) => 20-char base64url when n=15, 43-char when n=32
export function secret(n = 15) {
  return b64UrlEncode(randomBytes(n));
}

export function validId(id) {
  if (typeof id !== 'string' || !/^[\w-]{43}$/.test(id)) return false;
  try {
    const b = b64UrlDecode(id);
    return b.length === 32 && b[31] < 128 && b64UrlEncode(b) === id;
  } catch {
    return false;
  }
}

export function validPid(id) {
  return typeof id === 'string' && /^[\w-]{20}$/.test(id);
}

export function validNumber(n) {
  return typeof n === 'string' && /^[a-zA-Z0-9]{1,11}$/.test(n);
}

export function decodeCard(str) {
  if (typeof str !== 'string') throw new Error('Invalid QR code content');
  const pieces = str.trim().split(':');
  if (pieces.length !== 3 || pieces[0] !== 'LX3' || !validNumber(pieces[1]) || !validId(pieces[2])) {
    throw new Error('Please use a valid SpanSend QR code (LX3 format)');
  }
  return { account: pieces[1], id: pieces[2] };
}

// --- Pure-JS Streaming SHA-256 (FIPS 180-4) ---
const K256 = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

export class Sha256 {
  constructor() {
    this._h = new Uint32Array([
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]);
    this._w = new Uint32Array(64);
    this._buf = new Uint8Array(64);
    this._bufLen = 0;
    this._totalBytes = 0n;
  }

  _compress(block, offset) {
    const w = this._w;
    for (let i = 0; i < 16; i++) {
      const j = offset + i * 4;
      w[i] = ((block[j] << 24) | (block[j + 1] << 16) | (block[j + 2] << 8) | block[j + 3]) >>> 0;
    }
    for (let i = 16; i < 64; i++) {
      const s0 = ((w[i - 15] >>> 7) | (w[i - 15] << 25)) ^ ((w[i - 15] >>> 18) | (w[i - 15] << 14)) ^ (w[i - 15] >>> 3);
      const s1 = ((w[i - 2] >>> 17) | (w[i - 2] << 15)) ^ ((w[i - 2] >>> 19) | (w[i - 2] << 13)) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
    }
    let [a, b, c, d, e, f, g, h] = this._h;
    for (let i = 0; i < 64; i++) {
      const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
      const ch = (e & f) ^ ((~e) & g);
      const t1 = (h + S1 + ch + K256[i] + w[i]) >>> 0;
      const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const t2 = (S0 + maj) >>> 0;
      h = g; g = f; f = e; e = (d + t1) >>> 0;
      d = c; c = b; b = a; a = (t1 + t2) >>> 0;
    }
    this._h[0] = (this._h[0] + a) >>> 0;
    this._h[1] = (this._h[1] + b) >>> 0;
    this._h[2] = (this._h[2] + c) >>> 0;
    this._h[3] = (this._h[3] + d) >>> 0;
    this._h[4] = (this._h[4] + e) >>> 0;
    this._h[5] = (this._h[5] + f) >>> 0;
    this._h[6] = (this._h[6] + g) >>> 0;
    this._h[7] = (this._h[7] + h) >>> 0;
  }

  update(data) {
    const bytes = data instanceof Uint8Array ? data : new Uint8Array(data);
    let pos = 0;
    const len = bytes.length;
    this._totalBytes += BigInt(len);
    if (this._bufLen > 0) {
      const need = 64 - this._bufLen;
      if (len < need) {
        this._buf.set(bytes, this._bufLen);
        this._bufLen += len;
        return this;
      }
      this._buf.set(bytes.subarray(0, need), this._bufLen);
      this._compress(this._buf, 0);
      this._bufLen = 0;
      pos = need;
    }
    while (pos + 64 <= len) {
      this._compress(bytes, pos);
      pos += 64;
    }
    if (pos < len) {
      this._buf.set(bytes.subarray(pos), 0);
      this._bufLen = len - pos;
    }
    return this;
  }

  digest() {
    const bitLen = this._totalBytes * 8n;
    const padLen = (this._bufLen < 56 ? 56 : 120) - this._bufLen;
    const pad = new Uint8Array(padLen + 8);
    pad[0] = 0x80;
    const dv = new DataView(pad.buffer);
    dv.setBigUint64(padLen, bitLen, false);
    this.update(pad);
    const out = new Uint8Array(32);
    const outDv = new DataView(out.buffer);
    for (let i = 0; i < 8; i++) outDv.setUint32(i * 4, this._h[i], false);
    return out;
  }

  hex() {
    const d = this.digest();
    let s = '';
    for (let i = 0; i < d.length; i++) s += d[i].toString(16).padStart(2, '0');
    return s;
  }
}

export function sha256Hex(input) {
  const bytes = typeof input === 'string' ? utf8Encode(input) : input;
  return new Sha256().update(bytes).hex();
}

export async function sha256File(file, onProgress) {
  const hasher = new Sha256();
  const chunkSize = 2 * 1024 * 1024;
  let offset = 0;
  while (offset < file.size) {
    const slice = file.slice(offset, Math.min(offset + chunkSize, file.size));
    const buf = await slice.arrayBuffer();
    hasher.update(new Uint8Array(buf));
    offset += buf.byteLength;
    if (onProgress) onProgress(offset, file.size);
  }
  return hasher.hex();
}

// --- Pure-BigInt RFC 7748 X25519 ---
const P25519 = (1n << 255n) - 19n;
const A24 = 121665n;

function modP(a) {
  const r = a % P25519;
  return r >= 0n ? r : r + P25519;
}

function modPow(base, exp, mod) {
  let result = 1n;
  let b = modP(base);
  let e = exp;
  while (e > 0n) {
    if (e & 1n) result = (result * b) % mod;
    b = (b * b) % mod;
    e >>= 1n;
  }
  return result;
}

function decodeLE(bytes) {
  let n = 0n;
  for (let i = 31; i >= 0; i--) n = (n << 8n) | BigInt(bytes[i]);
  return n;
}

function encodeLE(n) {
  const out = new Uint8Array(32);
  let v = modP(n);
  for (let i = 0; i < 32; i++) {
    out[i] = Number(v & 0xffn);
    v >>= 8n;
  }
  return out;
}

export function x25519(scalarBytes, uCoordBytes) {
  const kBytes = new Uint8Array(scalarBytes);
  kBytes[0] &= 248;
  kBytes[31] &= 127;
  kBytes[31] |= 64;
  const k = decodeLE(kBytes);

  const uBytes = new Uint8Array(uCoordBytes);
  uBytes[31] &= 127;
  const u = decodeLE(uBytes) % P25519;

  let x1 = u;
  let x2 = 1n;
  let z2 = 0n;
  let x3 = u;
  let z3 = 1n;
  let swap = 0n;

  for (let t = 254n; t >= 0n; t--) {
    const kt = (k >> t) & 1n;
    swap ^= kt;
    if (swap) {
      [x2, x3] = [x3, x2];
      [z2, z3] = [z3, z2];
    }
    swap = kt;

    const A = modP(x2 + z2);
    const AA = modP(A * A);
    const B = modP(x2 - z2);
    const BB = modP(B * B);
    const E = modP(AA - BB);
    const C = modP(x3 + z3);
    const D = modP(x3 - z3);
    const DA = modP(D * A);
    const CB = modP(C * B);
    const t1 = modP(DA + CB);
    x3 = modP(t1 * t1);
    const t2 = modP(DA - CB);
    z3 = modP(x1 * modP(t2 * t2));
    x2 = modP(AA * BB);
    z2 = modP(E * modP(AA + modP(A24 * E)));
  }

  if (swap) {
    [x2, x3] = [x3, x2];
    [z2, z3] = [z3, z2];
  }

  return encodeLE(modP(x2 * modPow(z2, P25519 - 2n, P25519)));
}

const X25519_BASEPOINT = new Uint8Array(32);
X25519_BASEPOINT[0] = 9;

export function inboxTopic(id) {
  return `lotus2/v1/${sha256Hex(`inbox/${id}`)}`;
}

export function findTopic(name) {
  return `lotus3/find/${sha256Hex(`莲信号/${name.toLowerCase()}`)}`;
}

export function transferKey(author, id) {
  return sha256Hex(`${author}:${id}`);
}

export class Identity {
  constructor(seed, seedBytes, pubBytes) {
    this.seed = seed;
    this._seedBytes = seedBytes;
    this._pubBytes = pubBytes;
    this.id = b64UrlEncode(pubBytes);
    this._keys = new Map();
    this._seen = new Set();
  }

  static create(seed) {
    const raw = seed || secret(32);
    const seedBytes = b64UrlDecode(raw);
    if (seedBytes.length !== 32) throw new Error('Invalid 32-byte identity seed');
    const pubBytes = x25519(seedBytes, X25519_BASEPOINT);
    return new Identity(raw, seedBytes, pubBytes);
  }

  async _key(other) {
    if (!validId(other) || other === this.id) throw new Error('Invalid peer identity');
    if (this._keys.has(other)) return this._keys.get(other);
    const remotePub = b64UrlDecode(other);
    const shared = x25519(this._seedBytes, remotePub);
    let nonZero = 0;
    for (let i = 0; i < 32; i++) nonZero |= shared[i];
    if (nonZero === 0) throw new Error('Weak shared secret');

    const hkdfKey = await crypto.subtle.importKey('raw', shared, 'HKDF', false, ['deriveKey']);
    const pairSorted = this.id < other ? `${this.id}/${other}` : `${other}/${this.id}`;
    const aesKey = await crypto.subtle.deriveKey(
      {
        name: 'HKDF',
        hash: 'SHA-256',
        salt: utf8Encode('lotus-signaling-2'),
        info: utf8Encode(pairSorted),
      },
      hkdfKey,
      { name: 'AES-GCM', length: 256 },
      false,
      ['encrypt', 'decrypt']
    );
    if (this._keys.size >= 128) {
      const first = this._keys.keys().next().value;
      this._keys.delete(first);
    }
    this._keys.set(other, aesKey);
    return aesKey;
  }

  async seal(dest, event) {
    const key = await this._key(dest);
    const iv = randomBytes(12);
    const plaintext = utf8Encode(JSON.stringify({ ...event, at: Date.now() }));
    const aad = utf8Encode(`${this.id}/${dest}`);
    const ctBuf = await crypto.subtle.encrypt(
      { name: 'AES-GCM', iv, additionalData: aad, tagLength: 128 },
      key,
      plaintext
    );
    const ct = new Uint8Array(ctBuf);
    const out = new Uint8Array(43 + 12 + ct.length);
    out.set(asciiEncode(this.id), 0);
    out.set(iv, 43);
    out.set(ct, 55);
    return out;
  }

  async open(msg, { skipClockCheck = false } = {}) {
    const bytes = msg instanceof Uint8Array ? msg : new Uint8Array(msg);
    if (bytes.length < 75 || bytes.length > 24000) throw new Error('Envelope size out of range');
    const other = asciiDecode(bytes.subarray(0, 43));
    const iv = bytes.subarray(43, 55);
    const ctAndTag = bytes.subarray(55);
    const key = await this._key(other);
    const aad = utf8Encode(`${other}/${this.id}`);
    const plainBuf = await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv, additionalData: aad, tagLength: 128 },
      key,
      ctAndTag
    );
    const event = JSON.parse(utf8Decode(new Uint8Array(plainBuf)));
    const tag = ctAndTag.subarray(ctAndTag.length - 16);
    const tagKey = b64UrlEncode(tag);
    if (!skipClockCheck && (typeof event.at !== 'number' || Math.abs(Date.now() - event.at) > 180000)) {
      throw new Error('Stale signaling envelope');
    }
    if (this._seen.has(tagKey)) throw new Error('Duplicate signaling envelope');
    this._seen.add(tagKey);
    if (this._seen.size > 4096) {
      const first = this._seen.values().next().value;
      this._seen.delete(first);
    }
    return { from: other, event };
  }
}
