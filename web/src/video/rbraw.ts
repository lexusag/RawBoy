/**
 * Reader for RawBoy Video's `.rbraw` v1 takes (`app-video/src/main/cpp/rbraw_format.h`, `raw_video_reader.cpp`;
 * keep in step). Reads through `Blob.slice`, so a take of many gigabytes on an external drive is never loaded whole:
 * only the header, the frame index and the frame being shown or exported.
 */

export const PIXEL_PACKED10 = 1;
export const PIXEL_RAW16 = 2;
export const PIXEL_LOSSLESS10 = 3;

const FILE_HEADER_SIZE = 4096;
const FRAME_HEADER_SIZE = 128;
const FRAME_ALIGN = 4096;
const INDEX_ENTRY_SIZE = 24;
const ROW_FLAG_RAW_PACKED10 = 0x80000000;
const FLAG_HAS_SHADING = 1 << 2;

/** The take's header (offset 0, 4096 bytes). Matrices are row-major. */
export interface RbrawHeader {
  sensorWidth: number;
  sensorHeight: number;
  cropX: number;
  cropY: number;
  /** Size of the recorded Bayer frame. */
  width: number;
  height: number;
  /** Camera2 CFA: 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR. */
  cfa: number;
  pixelFormat: number;
  whiteLevel: number;
  /** Clockwise degrees that turn the recorded frame upright (sensor + how the phone was held). */
  orientation: number;
  fpsNum: number;
  fpsDen: number;
  /** Camera RGB (white balanced) to linear sRGB, row-major: LibRaw's rgb_cam, as the phone's player uses it. */
  cameraToSrgb: number[];
  extraBlack: number;
  focalLengthMm: number;
  apertureF: number;
  cameraModel: string;
  lensLabel: string;
  audioSampleRate: number;
  audioChannels: number;
  audioBitsPerSample: number;
  /** Audio start minus frame 0's exposure midpoint (µs): negative = the WAV starts earlier. */
  audioOffsetUs: number;
  indexOffset: number;
  frameCount: number;
  droppedFrames: number;
}

export interface RbrawIndexEntry {
  offset: number;
  timestampNs: bigint;
  payloadSize: number;
  flags: number;
}

/** One frame's metadata (128-byte frame header). */
export interface RbrawFrameMeta {
  frameIndex: number;
  timestampNs: bigint;
  exposureTimeNs: number;
  frameDurationNs: number;
  iso: number;
  /** Camera2 post-raw boost: 100 = 1×. The ISP's extra gain, which the phone's monitor and export apply. */
  postRawBoost: number;
  blackLevel: number[];
  asShotNeutral: number[];
  flags: number;
}

export interface RbrawFrame {
  meta: RbrawFrameMeta;
  /** width × height Bayer samples (0..whiteLevel). */
  raw: Uint16Array;
  /** Lens shading gains (R, G, B, 1) over a cols × rows grid, or null. */
  shading: { cols: number; rows: number; data: Float32Array } | null;
}

const decoder = new TextDecoder();
const cString = (b: Uint8Array) => {
  const end = b.indexOf(0);
  return decoder.decode(end >= 0 ? b.subarray(0, end) : b);
};

/** Parses the 4096-byte file header. Throws on anything that is not an `.rbraw` v1. */
export function parseHeader(buf: ArrayBuffer): RbrawHeader {
  if (buf.byteLength < FILE_HEADER_SIZE) throw new Error('Not a RawBoy Video take (file too small).');
  const v = new DataView(buf);
  const bytes = new Uint8Array(buf);
  if (decoder.decode(bytes.subarray(0, 8)) !== 'RBRAW001' || v.getUint32(8, true) !== 1 || v.getUint32(12, true) !== FILE_HEADER_SIZE) {
    throw new Error('Not a RawBoy Video take (.rbraw v1).');
  }
  const u = (o: number) => v.getUint32(o, true);
  const f = (o: number) => v.getFloat32(o, true);
  const width = u(32);
  const height = u(36);
  if (width === 0 || height === 0 || width % 4 !== 0) throw new Error('Damaged take header (frame size).');
  const matrix = (i: number) => Array.from({ length: 9 }, (_, k) => f(72 + i * 36 + k * 4));
  return {
    sensorWidth: u(16),
    sensorHeight: u(20),
    cropX: u(24),
    cropY: u(28),
    width,
    height,
    cfa: u(40),
    pixelFormat: u(44),
    whiteLevel: u(48) || 1023,
    orientation: u(52) % 360,
    fpsNum: u(56) || 24,
    fpsDen: u(60) || 1,
    cameraToSrgb: matrix(6),
    focalLengthMm: f(324),
    apertureF: f(328),
    extraBlack: f(332),
    cameraModel: cString(bytes.subarray(336, 400)),
    lensLabel: cString(bytes.subarray(400, 416)),
    audioSampleRate: u(420),
    audioChannels: u(424),
    audioBitsPerSample: u(428),
    audioOffsetUs: Number(v.getBigInt64(432, true)),
    indexOffset: Number(v.getBigUint64(440, true)),
    frameCount: u(448),
    droppedFrames: u(452),
  };
}

export function parseFrameMeta(v: DataView, at = 0): RbrawFrameMeta {
  if (v.getUint32(at, true) !== 0x4d464252) throw new Error('Damaged frame (no RBFM header).'); // "RBFM"
  return {
    frameIndex: v.getUint32(at + 4, true),
    timestampNs: v.getBigInt64(at + 8, true),
    exposureTimeNs: Number(v.getBigInt64(at + 16, true)),
    frameDurationNs: Number(v.getBigInt64(at + 24, true)),
    iso: v.getUint32(at + 32, true),
    postRawBoost: v.getUint32(at + 36, true),
    blackLevel: [0, 1, 2, 3].map((i) => v.getFloat32(at + 44 + i * 4, true)),
    asShotNeutral: [0, 1, 2].map((i) => v.getFloat32(at + 60 + i * 4, true)),
    flags: v.getUint32(at + 92, true),
  };
}

/** Bytes of one PACKED10 row (4 pixels in 5 bytes). */
export const packedRowBytes = (width: number) => ((width + 3) >> 2) * 5;

/** Largest payload a frame can have (exact for PACKED10 / RAW16). */
export function maxPayloadBytes(width: number, height: number, pixelFormat: number): number {
  if (pixelFormat === PIXEL_LOSSLESS10) return height * 4 + packedRowBytes(width) * height;
  if (pixelFormat === PIXEL_PACKED10) return packedRowBytes(width) * height;
  return width * 2 * height;
}

/** 4 pixels from 5 little-endian bytes (a 40-bit word p0 | p1 << 10 | p2 << 20 | p3 << 30). */
export function unpack10Row(src: Uint8Array, at: number, dst: Uint16Array, dstAt: number, width: number) {
  for (let g = 0; g < width >> 2; g++) {
    const b0 = src[at], b1 = src[at + 1], b2 = src[at + 2], b3 = src[at + 3], b4 = src[at + 4];
    dst[dstAt] = b0 | ((b1 & 0x03) << 8);
    dst[dstAt + 1] = (b1 >> 2) | ((b2 & 0x0f) << 6);
    dst[dstAt + 2] = (b2 >> 4) | ((b3 & 0x3f) << 4);
    dst[dstAt + 3] = (b3 >> 6) | (b4 << 2);
    at += 5;
    dstAt += 4;
  }
}

/** Reads `count` values of `bits` bits, packed little-endian from `src[at]` (byte by byte: same order as the writer's words). */
function unpackBlockBits(src: Uint8Array, at: number, count: number, bits: number, out: Uint16Array) {
  if (bits === 0) {
    out.fill(0, 0, count);
    return;
  }
  const mask = (1 << bits) - 1;
  let acc = 0;
  let n = 0;
  for (let i = 0; i < count; i++) {
    while (n < bits) {
      acc |= src[at++] << n;
      n += 8;
    }
    out[i] = acc & mask;
    acc >>>= bits;
    n -= bits;
  }
}

const u0 = new Uint16Array(16);
const u1 = new Uint16Array(16);

/**
 * Decodes one LOSSLESS10 row (`decodeLossless10Row`): a 3-byte seed of the first two pixels, then blocks of up to 16
 * even/odd pairs, each a header byte (bit widths of the two channels' zigzag deltas) and the packed deltas.
 */
export function decodeLossless10Row(src: Uint8Array, at: number, desc: number, dst: Uint16Array, dstAt: number, width: number): boolean {
  const len = desc & 0x7fffffff;
  if ((desc & ROW_FLAG_RAW_PACKED10) !== 0) {
    if (len !== packedRowBytes(width)) return false;
    unpack10Row(src, at, dst, dstAt, width);
    return true;
  }
  if (width < 4 || len < 3) return false;
  const end = at + len;
  const seed = src[at] | (src[at + 1] << 8) | (src[at + 2] << 16);
  let prev0 = seed & 0x3ff;
  let prev1 = (seed >> 10) & 0x3ff;
  dst[dstAt] = prev0;
  dst[dstAt + 1] = prev1;
  let p = at + 3;
  let x = 2;
  while (x < width) {
    if (p >= end) return false;
    const hdr = src[p++];
    const b0 = hdr & 0x0f;
    const b1 = hdr >> 4;
    if (b0 > 11 || b1 > 11) return false;
    const pairs = Math.min(16, (width - x) >> 1);
    const bytes0 = (pairs * b0 + 7) >> 3;
    const bytes1 = (pairs * b1 + 7) >> 3;
    if (p + bytes0 + bytes1 > end) return false;
    unpackBlockBits(src, p, pairs, b0, u0);
    p += bytes0;
    unpackBlockBits(src, p, pairs, b1, u1);
    p += bytes1;
    for (let i = 0; i < pairs; i++) {
      const z0 = u0[i], z1 = u1[i];
      prev0 += (z0 >>> 1) ^ -(z0 & 1);
      prev1 += (z1 >>> 1) ^ -(z1 & 1);
      dst[dstAt + x] = prev0;
      dst[dstAt + x + 1] = prev1;
      x += 2;
    }
  }
  return true;
}

/** Turns a frame's payload into width × height samples. */
export function decodePayload(payload: Uint8Array, h: Pick<RbrawHeader, 'width' | 'height' | 'pixelFormat'>, out: Uint16Array) {
  const { width: w, height: rows } = h;
  if (h.pixelFormat === PIXEL_RAW16) {
    const v = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
    for (let i = 0; i < w * rows; i++) out[i] = v.getUint16(i * 2, true);
    return;
  }
  if (h.pixelFormat === PIXEL_PACKED10) {
    const rb = packedRowBytes(w);
    for (let y = 0; y < rows; y++) unpack10Row(payload, y * rb, out, y * w, w);
    return;
  }
  if (h.pixelFormat !== PIXEL_LOSSLESS10) throw new Error(`Unknown pixel format ${h.pixelFormat}.`);
  const table = new DataView(payload.buffer, payload.byteOffset, rows * 4);
  let pos = rows * 4;
  for (let y = 0; y < rows; y++) {
    const desc = table.getUint32(y * 4, true);
    const len = desc & 0x7fffffff;
    if (pos + len > payload.byteLength) throw new Error('Damaged frame (truncated row).');
    if (!decodeLossless10Row(payload, pos, desc, out, y * w, w)) throw new Error('Damaged frame (bad row).');
    pos += len;
  }
}

const alignUp = (n: number, a: number) => Math.ceil(n / a) * a;

/** An open `.rbraw` take: header, frame index, random access to frames. */
export class RbrawFile {
  private shadingCache: { offset: number; value: RbrawFrame['shading'] } | null = null;
  /** For each frame, the offset of the nearest frame at or before it that carries a shading map (-1: none). */
  private shadingAt: number[];

  private constructor(readonly file: Blob, readonly header: RbrawHeader, readonly index: RbrawIndexEntry[]) {
    let last = -1;
    this.shadingAt = index.map((e) => (last = (e.flags & FLAG_HAS_SHADING) !== 0 ? e.offset : last));
  }

  get frameCount() { return this.index.length; }
  get fps() { return this.header.fpsNum / this.header.fpsDen; }
  /** Upright size (the orientation applied). */
  get uprightWidth() { return this.header.orientation % 180 === 0 ? this.header.width : this.header.height; }
  get uprightHeight() { return this.header.orientation % 180 === 0 ? this.header.height : this.header.width; }

  private async read(offset: number, len: number): Promise<ArrayBuffer> {
    const b = await this.file.slice(offset, offset + len).arrayBuffer();
    if (b.byteLength !== len) throw new Error('The take ended early (is the drive still connected?).');
    return b;
  }

  /** Opens a take: its footer index, or (a take cut off by a crash or an unplugged drive) a scan of its frames. */
  static async open(file: Blob): Promise<RbrawFile> {
    const header = parseHeader(await file.slice(0, FILE_HEADER_SIZE).arrayBuffer());
    const size = file.size;
    let index: RbrawIndexEntry[] | null = null;
    if (header.indexOffset >= FILE_HEADER_SIZE && header.indexOffset + 8 <= size) {
      const ih = new DataView(await file.slice(header.indexOffset, header.indexOffset + 8).arrayBuffer());
      if (ih.getUint32(0, true) === 0x58494252) { // "RBIX"
        const count = ih.getUint32(4, true);
        const start = header.indexOffset + 8;
        if (start + count * INDEX_ENTRY_SIZE <= size) {
          const v = new DataView(await file.slice(start, start + count * INDEX_ENTRY_SIZE).arrayBuffer());
          index = [];
          for (let i = 0; i < count; i++) {
            const o = i * INDEX_ENTRY_SIZE;
            index.push({ offset: Number(v.getBigUint64(o, true)), timestampNs: v.getBigInt64(o + 8, true), payloadSize: v.getUint32(o + 16, true), flags: v.getUint32(o + 20, true) });
          }
        }
      }
    }
    if (!index) index = await RbrawFile.scan(file, size);
    return new RbrawFile(file, header, index);
  }

  /** Walks the frame headers from the start (what the phone's reader does for a take without a footer). */
  private static async scan(file: Blob, size: number): Promise<RbrawIndexEntry[]> {
    const out: RbrawIndexEntry[] = [];
    let off = FILE_HEADER_SIZE;
    while (off + FRAME_HEADER_SIZE <= size) {
      const v = new DataView(await file.slice(off, off + FRAME_HEADER_SIZE).arrayBuffer());
      if (v.byteLength < FRAME_HEADER_SIZE || v.getUint32(0, true) !== 0x4d464252) break;
      const payloadSize = v.getUint32(84, true);
      const shadingBytes = v.getUint32(88, true);
      const end = off + FRAME_HEADER_SIZE + shadingBytes + payloadSize;
      if (end > size) break;
      out.push({ offset: off, timestampNs: v.getBigInt64(8, true), payloadSize, flags: v.getUint32(92, true) });
      off = alignUp(end, FRAME_ALIGN);
    }
    return out;
  }

  /** Seconds from frame 0 to frame [i], by the sensor's own timestamps (dropped frames leave gaps). */
  timeOf(i: number): number {
    if (this.index.length === 0) return 0;
    const t = Number(this.index[i].timestampNs - this.index[0].timestampNs) / 1e9;
    return t >= 0 ? t : i / this.fps;
  }

  get durationSec(): number {
    return this.index.length ? this.timeOf(this.index.length - 1) + 1 / this.fps : 0;
  }

  private async shadingFor(i: number): Promise<RbrawFrame['shading']> {
    const off = this.shadingAt[i];
    if (off < 0) return null;
    if (this.shadingCache?.offset === off) return this.shadingCache.value;
    const v = new DataView(await this.read(off, FRAME_HEADER_SIZE));
    const cols = v.getUint16(80, true), rows = v.getUint16(82, true), bytes = v.getUint32(88, true);
    const value = bytes && cols && rows ? { cols, rows, data: new Float32Array(await this.read(off + FRAME_HEADER_SIZE, bytes)) } : null;
    this.shadingCache = { offset: off, value };
    return value;
  }

  /** Reads and decodes frame [i] into [out] (width × height samples; a new array when omitted). */
  async readFrame(i: number, out?: Uint16Array): Promise<RbrawFrame> {
    const h = this.header;
    const e = this.index[i];
    if (!e) throw new Error(`No frame ${i}.`);
    const v = new DataView(await this.read(e.offset, FRAME_HEADER_SIZE));
    const meta = parseFrameMeta(v);
    const payloadSize = v.getUint32(84, true);
    const shadingBytes = v.getUint32(88, true);
    const max = maxPayloadBytes(h.width, h.height, h.pixelFormat);
    if (h.pixelFormat === PIXEL_LOSSLESS10 ? payloadSize < h.height * 4 || payloadSize > max : payloadSize !== max) {
      throw new Error('Damaged frame (payload size).');
    }
    const body = new Uint8Array(await this.read(e.offset + FRAME_HEADER_SIZE, shadingBytes + payloadSize));
    let shading: RbrawFrame['shading'];
    if (shadingBytes > 0) {
      const cols = v.getUint16(80, true), rows = v.getUint16(82, true);
      shading = { cols, rows, data: new Float32Array(body.slice(0, shadingBytes).buffer) };
      this.shadingCache = { offset: e.offset, value: shading };
    } else {
      shading = await this.shadingFor(i);
    }
    const raw = out ?? new Uint16Array(h.width * h.height);
    decodePayload(body.subarray(shadingBytes), h, raw);
    return { meta, raw, shading };
  }
}

/** Colour (0 R, 1 G, 2 B) at each 2×2 position, row-major, for a Camera2 CFA code (RawPreviewFrames.colourOf). */
export function colourOf(cfa: number): [number, number, number, number] {
  switch (cfa) {
    case 1: return [1, 0, 2, 1]; // GRBG
    case 2: return [1, 2, 0, 1]; // GBRG
    case 3: return [2, 1, 1, 0]; // BGGR
    default: return [0, 1, 1, 2]; // RGGB
  }
}

const SRGB_TO_REC2020 = [0.627404, 0.329282, 0.0433136, 0.069097, 0.91954, 0.0113612, 0.0163916, 0.0880132, 0.895595];

/**
 * White-balance multipliers (largest 1) from the as-shot neutral, and camera RGB → Rec.2020 (row-major): what the
 * phone's player gives its raw pass (`RawPreviewFrames.describe`).
 */
export function colourOf2020(h: Pick<RbrawHeader, 'cameraToSrgb'>, neutral: number[]): { wb: number[]; toRec2020: number[] } {
  const mul = neutral.map((n) => (n > 1e-6 ? 1 / n : 1));
  const top = Math.max(...mul);
  const wb = mul.map((m) => m / top);
  const m = h.cameraToSrgb;
  const toRec2020 = new Array(9).fill(0);
  for (let r = 0; r < 3; r++) for (let c = 0; c < 3; c++) {
    let s = 0;
    for (let k = 0; k < 3; k++) s += SRGB_TO_REC2020[r * 3 + k] * m[k * 3 + c];
    toRec2020[r * 3 + c] = s;
  }
  return { wb, toRec2020 };
}
