import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import {
  PIXEL_COMPAND8,
  PIXEL_LOSSLESS10,
  PIXEL_LOSSLESS10_2D,
  PIXEL_PACKED10,
  PIXEL_WAVELET10,
  RbrawFile,
  colourOf,
  colourOf2020,
} from '../rbraw';
import { readWav } from '../wav';

// Written by RawBoy Video's own C++ writer (app-video/src/main/cpp/raw_video_writer.cpp): 64 × 32, GRBG, 3 frames,
// a shading map on frame 0 only, row 5 of frame 1 noisy enough that LOSSLESS10 stores it as a raw PACKED10 row.
const fixture = (name: string) => {
  const b = readFileSync(new URL(`./fixtures/${name}`, import.meta.url));
  return new Blob([b]);
};
const expected = (x: number, y: number, k: number) =>
  y === 5 && k === 1 ? (x * 389 + 7) % 1024 : (64 + x * 7 + y * 3 + k * 11 + ((x * y) % 13)) % 1024;

describe('rbraw', () => {
  for (const [name, format] of [
    ['packed10.rbraw', PIXEL_PACKED10],
    ['lossless10.rbraw', PIXEL_LOSSLESS10],
    ['lossless10_2d.rbraw', PIXEL_LOSSLESS10_2D],
  ] as const) {
    it(`reads ${name} bit-exactly`, async () => {
      const f = await RbrawFile.open(fixture(name));
      const h = f.header;
      expect(h.pixelFormat).toBe(format);
      expect([h.width, h.height, h.cfa, h.orientation, h.fpsNum]).toEqual([64, 32, 1, 90, 30]);
      expect([f.uprightWidth, f.uprightHeight]).toEqual([32, 64]);
      expect(h.cameraModel).toBe('Pixel 9 Pro');
      expect(h.lensLabel).toBe('W');
      expect(h.audioOffsetUs).toBe(-2500);
      expect(h.extraBlack).toBeCloseTo(0.001, 6);
      expect(h.cameraToSrgb[1]).toBeCloseTo(-0.4, 6);
      expect(f.frameCount).toBe(3);
      expect(f.timeOf(2)).toBeCloseTo(0.0666667, 6);
      for (const k of [2, 0, 1]) {
        const fr = await f.readFrame(k);
        expect(fr.meta.frameIndex).toBe(k);
        expect(fr.meta.iso).toBe(100 + k);
        expect(fr.meta.postRawBoost).toBe(200);
        expect(fr.meta.blackLevel[3]).toBeCloseTo(64.75, 5);
        expect(fr.meta.asShotNeutral[2]).toBeCloseTo(0.6, 6);
        // Frame 0 carries the map; the others reuse it.
        expect(fr.shading?.cols).toBe(4);
        expect(fr.shading?.data[5]).toBeCloseTo(1.5, 6);
        let bad = 0;
        for (let y = 0; y < 32; y++) for (let x = 0; x < 64; x++) if (fr.raw[y * 64 + x] !== expected(x, y, k)) bad++;
        expect(bad).toBe(0);
      }
    });
  }

  for (const [name, format, maxErr] of [
    ['compand8.rbraw', PIXEL_COMPAND8, 8],
    ['wavelet10.rbraw', PIXEL_WAVELET10, 24],
  ] as const) {
    it(`reads ${name} within bounded lossy error`, async () => {
      const f = await RbrawFile.open(fixture(name));
      expect(f.header.pixelFormat).toBe(format);
      expect(f.frameCount).toBe(3);
      for (const k of [0, 1, 2]) {
        const fr = await f.readFrame(k);
        let worst = 0;
        for (let y = 0; y < 32; y++) {
          for (let x = 0; x < 64; x++) {
            const d = Math.abs(fr.raw[y * 64 + x] - expected(x, y, k));
            if (d > worst) worst = d;
          }
        }
        expect(worst).toBeLessThanOrEqual(maxErr);
      }
    });
  }

  it('recovers a take without its footer index by scanning frames', async () => {
    const bytes = new Uint8Array(readFileSync(new URL('./fixtures/lossless10.rbraw', import.meta.url)));
    new DataView(bytes.buffer).setBigUint64(440, 0n, true);
    const cut = bytes.slice(0, bytes.length - 16); // a footer cut off by an unplugged drive
    const f = await RbrawFile.open(new Blob([cut]));
    expect(f.frameCount).toBe(3);
    const fr = await f.readFrame(1);
    expect(fr.raw[5 * 64 + 3]).toBe(expected(3, 5, 1));
  });

  it('refuses other files', async () => {
    await expect(RbrawFile.open(new Blob([new Uint8Array(8192)]))).rejects.toThrow(/RawBoy Video/);
  });

  it('builds the phone player’s colour', () => {
    expect(colourOf(1)).toEqual([1, 0, 2, 1]);
    const { wb, toRec2020 } = colourOf2020({ cameraToSrgb: [1, 0, 0, 0, 1, 0, 0, 0, 1] }, [0.5, 1, 0.6]);
    expect(wb[0]).toBeCloseTo(1);
    expect(wb[1]).toBeCloseTo(0.5);
    expect(wb[2]).toBeCloseTo(0.5 / 0.6);
    expect(toRec2020[0]).toBeCloseTo(0.627404);
  });
});

describe('wav', () => {
  const wav = (frames: number, channels: number) => {
    const data = frames * channels * 2;
    const b = new ArrayBuffer(44 + data);
    const v = new DataView(b);
    const s = (o: number, t: string) => [...t].forEach((c, i) => v.setUint8(o + i, c.charCodeAt(0)));
    s(0, 'RIFF'); v.setUint32(4, 36 + data, true); s(8, 'WAVE');
    s(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, channels, true);
    v.setUint32(24, 1000, true); v.setUint32(28, 1000 * channels * 2, true); v.setUint16(32, channels * 2, true); v.setUint16(34, 16, true);
    s(36, 'data'); v.setUint32(40, data, true);
    for (let i = 0; i < frames * channels; i++) v.setInt16(44 + i * 2, i + 1, true);
    return new Blob([b]);
  };

  it('trims audio that started before the first frame', async () => {
    const a = await readWav(wav(10, 2), -3000); // 3 ms at 1 kHz = 3 frames early
    expect(a.sampleRate).toBe(1000);
    expect(a.channels).toBe(2);
    expect(Array.from(a.samples.subarray(0, 2))).toEqual([7, 8]);
    expect(a.samples.length).toBe(14);
  });

  it('pads audio that started after the first frame with silence', async () => {
    const a = await readWav(wav(4, 1), 2000);
    expect(Array.from(a.samples)).toEqual([0, 0, 1, 2, 3, 4]);
  });
});
