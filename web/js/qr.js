// SpanSend Web - Zero-dependency pure-JS QR Code generator (Byte mode, ECC-M, Versions 1..10)
// Generates standard ISO/IEC 18004 QR matrices compatible with ZXing / Android ScanActivity.

// ECC-M table for versions 1..10: [totalCodewords, ecPerBlock, numBlocksGroup1, dataPerBlockG1, numBlocksG2, dataPerBlockG2]
const VERSION_M = [
  null,
  [26, 10, 1, 16, 0, 0],     // V1 (21x21, 14 bytes)
  [44, 16, 1, 28, 0, 0],     // V2 (25x25, 26 bytes)
  [70, 26, 1, 44, 0, 0],     // V3 (29x29, 42 bytes)
  [100, 18, 2, 32, 0, 0],    // V4 (33x33, 62 bytes) - fits LX3:<11>:<43> (59 bytes)
  [134, 24, 2, 43, 0, 0],    // V5 (37x37, 84 bytes)
  [172, 16, 4, 27, 0, 0],    // V6 (41x41, 106 bytes)
  [196, 18, 4, 31, 0, 0],    // V7 (45x45, 122 bytes)
  [242, 22, 2, 38, 2, 39],   // V8 (49x49, 152 bytes)
  [292, 22, 3, 36, 2, 37],   // V9 (53x53, 180 bytes)
  [346, 26, 4, 43, 1, 44],   // V10 (57x57, 213 bytes)
];

const ALIGN_POS = [
  null,
  [],
  [6, 18],
  [6, 22],
  [6, 26],
  [6, 30],
  [6, 34],
  [6, 22, 38],
  [6, 24, 42],
  [6, 26, 46],
  [6, 28, 50],
];

// GF(256) with primitive polynomial x^8 + x^4 + x^3 + x^2 + 1 (0x11d)
const GF_EXP = new Uint8Array(512);
const GF_LOG = new Uint8Array(256);
{
  let x = 1;
  for (let i = 0; i < 255; i++) {
    GF_EXP[i] = x;
    GF_LOG[x] = i;
    x <<= 1;
    if (x & 0x100) x ^= 0x11d;
  }
  for (let i = 255; i < 512; i++) GF_EXP[i] = GF_EXP[i - 255];
}

function gfMul(a, b) {
  return a === 0 || b === 0 ? 0 : GF_EXP[GF_LOG[a] + GF_LOG[b]];
}

function rsGenerator(degree) {
  let poly = [1];
  for (let i = 0; i < degree; i++) {
    const next = new Array(poly.length + 1).fill(0);
    const factor = GF_EXP[i];
    for (let j = 0; j < poly.length; j++) {
      next[j] ^= poly[j];
      next[j + 1] ^= gfMul(poly[j], factor);
    }
    poly = next;
  }
  return poly;
}

function rsEncode(data, ecCount) {
  const gen = rsGenerator(ecCount);
  const res = new Uint8Array(ecCount);
  for (let i = 0; i < data.length; i++) {
    const factor = data[i] ^ res[0];
    for (let j = 0; j < ecCount - 1; j++) res[j] = res[j + 1] ^ gfMul(gen[j + 1], factor);
    res[ecCount - 1] = gfMul(gen[ecCount], factor);
  }
  return res;
}

function formatBits(mask) {
  // ECC Level M = 00, format 5-bit data = (0b00 << 3) | mask
  const data = mask & 7;
  let rem = data << 10;
  for (let i = 14; i >= 10; i--) {
    if ((rem >> i) & 1) rem ^= 0x537 << (i - 10);
  }
  return ((data << 10) | rem) ^ 0x5412;
}

function versionBits(ver) {
  let rem = ver << 12;
  for (let i = 17; i >= 12; i--) {
    if ((rem >> i) & 1) rem ^= 0x1f25 << (i - 12);
  }
  return (ver << 12) | rem;
}

export function encodeQrMatrix(text) {
  const bytes = new TextEncoder().encode(text);
  let ver = 1;
  let spec = null;
  for (; ver <= 10; ver++) {
    const s = VERSION_M[ver];
    const cap = s[2] * s[3] + s[4] * s[5];
    const headerBits = 4 + (ver <= 9 ? 8 : 16);
    if (headerBits + bytes.length * 8 <= cap * 8) {
      spec = s;
      break;
    }
  }
  if (!spec) throw new Error('QR payload too long');

  const [, ecPerBlock, g1Count, g1Data, g2Count, g2Data] = spec;
  const totalData = g1Count * g1Data + g2Count * g2Data;

  // Build bit stream
  const bits = [];
  const pushBits = (val, len) => {
    for (let i = len - 1; i >= 0; i--) bits.push((val >> i) & 1);
  };
  pushBits(0b0100, 4); // Byte mode
  pushBits(bytes.length, ver <= 9 ? 8 : 16);
  for (const b of bytes) pushBits(b, 8);
  // Terminator
  const term = Math.min(4, totalData * 8 - bits.length);
  pushBits(0, term);
  while (bits.length % 8 !== 0) bits.push(0);

  const dataWords = new Uint8Array(totalData);
  let idx = 0;
  for (let i = 0; i < bits.length; i += 8) {
    let v = 0;
    for (let j = 0; j < 8; j++) v = (v << 1) | bits[i + j];
    dataWords[idx++] = v;
  }
  const padBytes = [0xec, 0x11];
  let pi = 0;
  while (idx < totalData) dataWords[idx++] = padBytes[pi++ & 1];

  // Split into blocks and compute RS ECC
  const dataBlocks = [];
  const ecBlocks = [];
  let off = 0;
  for (let i = 0; i < g1Count; i++) {
    const blk = dataWords.subarray(off, off + g1Data);
    off += g1Data;
    dataBlocks.push(blk);
    ecBlocks.push(rsEncode(blk, ecPerBlock));
  }
  for (let i = 0; i < g2Count; i++) {
    const blk = dataWords.subarray(off, off + g2Data);
    off += g2Data;
    dataBlocks.push(blk);
    ecBlocks.push(rsEncode(blk, ecPerBlock));
  }

  // Interleave
  const codewords = [];
  const maxDataLen = Math.max(g1Data, g2Data);
  for (let i = 0; i < maxDataLen; i++) {
    for (const blk of dataBlocks) if (i < blk.length) codewords.push(blk[i]);
  }
  for (let i = 0; i < ecPerBlock; i++) {
    for (const blk of ecBlocks) codewords.push(blk[i]);
  }

  // Construct matrix
  const size = ver * 4 + 17;
  const grid = Array.from({ length: size }, () => new Uint8Array(size));
  const isFunc = Array.from({ length: size }, () => new Uint8Array(size));

  const setFunc = (r, c, v) => {
    if (r >= 0 && r < size && c >= 0 && c < size) {
      grid[r][c] = v ? 1 : 0;
      isFunc[r][c] = 1;
    }
  };

  const drawFinder = (r0, c0) => {
    for (let dr = -1; dr <= 7; dr++) {
      for (let dc = -1; dc <= 7; dc++) {
        const dark =
          dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6 &&
          (dr === 0 || dr === 6 || dc === 0 || dc === 6 || (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4));
        setFunc(r0 + dr, c0 + dc, dark);
      }
    }
  };

  drawFinder(0, 0);
  drawFinder(0, size - 7);
  drawFinder(size - 7, 0);

  // Timing patterns
  for (let i = 8; i < size - 8; i++) {
    setFunc(6, i, (i & 1) === 0);
    setFunc(i, 6, (i & 1) === 0);
  }

  // Alignment patterns
  const pos = ALIGN_POS[ver];
  for (const r of pos) {
    for (const c of pos) {
      if ((r === 6 && c === 6) || (r === 6 && c === size - 7) || (r === size - 7 && c === 6)) continue;
      for (let dr = -2; dr <= 2; dr++) {
        for (let dc = -2; dc <= 2; dc++) {
          const dark = Math.max(Math.abs(dr), Math.abs(dc)) !== 1;
          setFunc(r + dr, c + dc, dark);
        }
      }
    }
  }

  // Reserve format info & dark module
  for (let i = 0; i <= 8; i++) {
    if (i !== 6) {
      setFunc(8, i, 0);
      setFunc(i, 8, 0);
    }
  }
  for (let i = 0; i < 8; i++) {
    setFunc(8, size - 1 - i, 0);
    setFunc(size - 1 - i, 8, 0);
  }
  setFunc(size - 8, 8, 1);

  // Version info for >= 7
  if (ver >= 7) {
    const vb = versionBits(ver);
    for (let i = 0; i < 18; i++) {
      const bit = (vb >> i) & 1;
      const a = Math.floor(i / 3);
      const b = size - 11 + (i % 3);
      setFunc(a, b, bit);
      setFunc(b, a, bit);
    }
  }

  // Place data bits
  const allBits = [];
  for (const cw of codewords) {
    for (let i = 7; i >= 0; i--) allBits.push((cw >> i) & 1);
  }
  let bitIdx = 0;
  let upward = true;
  for (let col = size - 1; col >= 1; col -= 2) {
    if (col === 6) col--;
    for (let step = 0; step < size; step++) {
      const r = upward ? size - 1 - step : step;
      for (let dc = 0; dc < 2; dc++) {
        const c = col - dc;
        if (!isFunc[r][c]) {
          grid[r][c] = bitIdx < allBits.length ? allBits[bitIdx++] : 0;
        }
      }
    }
    upward = !upward;
  }

  // Pick best mask (0..7) using penalty score
  const maskFns = [
    (r, c) => (r + c) % 2 === 0,
    (r) => r % 2 === 0,
    (_, c) => c % 3 === 0,
    (r, c) => (r + c) % 3 === 0,
    (r, c) => (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0,
    (r, c) => ((r * c) % 2) + ((r * c) % 3) === 0,
    (r, c) => (((r * c) % 2) + ((r * c) % 3)) % 2 === 0,
    (r, c) => (((r + c) % 2) + ((r * c) % 3)) % 2 === 0,
  ];

  const applyFormat = (m, mask) => {
    const fb = formatBits(mask);
    for (let i = 0; i <= 5; i++) m[8][i] = (fb >> (14 - i)) & 1;
    m[8][7] = (fb >> 8) & 1;
    m[8][8] = (fb >> 7) & 1;
    m[7][8] = (fb >> 6) & 1;
    for (let i = 9; i < 15; i++) m[14 - i][8] = (fb >> (14 - i)) & 1;
    for (let i = 0; i < 8; i++) m[8][size - 1 - i] = (fb >> i) & 1;
    for (let i = 0; i < 7; i++) m[size - 1 - i][8] = (fb >> (14 - i)) & 1;
    m[size - 8][8] = 1;
  };

  const penalty = (m) => {
    let score = 0;
    for (let r = 0; r < size; r++) {
      let run = 1;
      for (let c = 1; c < size; c++) {
        if (m[r][c] === m[r][c - 1]) {
          run++;
          if (run === 5) score += 3;
          else if (run > 5) score += 1;
        } else run = 1;
      }
    }
    for (let c = 0; c < size; c++) {
      let run = 1;
      for (let r = 1; r < size; r++) {
        if (m[r][c] === m[r - 1][c]) {
          run++;
          if (run === 5) score += 3;
          else if (run > 5) score += 1;
        } else run = 1;
      }
    }
    for (let r = 0; r < size - 1; r++) {
      for (let c = 0; c < size - 1; c++) {
        const v = m[r][c];
        if (v === m[r][c + 1] && v === m[r + 1][c] && v === m[r + 1][c + 1]) score += 3;
      }
    }
    return score;
  };

  let best = null;
  let bestScore = Infinity;
  for (let mask = 0; mask < 8; mask++) {
    const fn = maskFns[mask];
    const cand = grid.map((row, r) => {
      const copy = new Uint8Array(row);
      for (let c = 0; c < size; c++) {
        if (!isFunc[r][c] && fn(r, c)) copy[c] ^= 1;
      }
      return copy;
    });
    applyFormat(cand, mask);
    const sc = penalty(cand);
    if (sc < bestScore) {
      bestScore = sc;
      best = cand;
    }
  }

  return { size, matrix: best };
}

export function renderQrToCanvas(canvas, text, { sizePx = 260, dark = '#092f35', light = '#ffffff', margin = 4 } = {}) {
  const { size, matrix } = encodeQrMatrix(text);
  const total = size + margin * 2;
  const scale = Math.max(2, Math.floor(sizePx / total));
  const dim = total * scale;
  canvas.width = dim;
  canvas.height = dim;
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = light;
  ctx.fillRect(0, 0, dim, dim);
  ctx.fillStyle = dark;
  for (let r = 0; r < size; r++) {
    for (let c = 0; c < size; c++) {
      if (matrix[r][c]) {
        ctx.fillRect((c + margin) * scale, (r + margin) * scale, scale, scale);
      }
    }
  }
  return canvas;
}
