import { describe, expect, it } from 'vitest';
import { ledColor, pickFrameColor } from '../export/FrameColorPicker';

function field(w: number, h: number, fn: (x: number, y: number) => number[]): Float32Array {
  const a = new Float32Array(w * h * 3);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) a.set(fn(x, y), (y * w + x) * 3);
  return a;
}
const one = (c: number[]) => pickFrameColor(field(64, 48, () => c), 64, 48);

describe('pickFrameColor', () => {
  it('blue picture gives a warm LED', () => {
    const led = one([0.15, 0.35, 0.9])!;
    expect(led[0]).toBeGreaterThan(led[2]);
  });
  it('green picture gives a red/magenta LED', () => {
    const led = one([0.2, 0.7, 0.2])!;
    expect(led[0]).toBeGreaterThan(led[1]);
  });
  it('orange picture gives a cool LED', () => {
    const led = one([0.95, 0.5, 0.1])!;
    expect(led[2]).toBeGreaterThan(led[0]);
  });
  it('matching keeps the picture\'s own hue', () => {
    const m = (c: number[]) => pickFrameColor(field(64, 48, () => c), 64, 48, true)!;
    const blue = m([0.15, 0.35, 0.9]);
    expect(blue[2]).toBeGreaterThan(blue[0]);
    const green = m([0.2, 0.7, 0.2]);
    expect(green[1]).toBeGreaterThan(green[0]);
    const orange = m([0.95, 0.5, 0.1]);
    expect(orange[0]).toBeGreaterThan(orange[2]);
    expect(pickFrameColor(field(64, 48, () => [0.5, 0.5, 0.5]), 64, 48, true)).toBeNull();
  });
  it('grey, black, white and faint tints fall back', () => {
    for (const c of [[0.5, 0.5, 0.5], [0.02, 0.02, 0.02], [0.99, 0.99, 0.99], [0.52, 0.5, 0.5]]) expect(one(c)).toBeNull();
  });
  it('the larger area wins', () => {
    const led = pickFrameColor(field(64, 48, (x) => (x < 48 ? [0.15, 0.35, 0.9] : [0.2, 0.7, 0.2])), 64, 48)!;
    expect(led[0]).toBeGreaterThan(led[2]);
  });
  it('LED colours are valid and the hue wraps', () => {
    for (let h = 0; h < 360; h += 15) {
      const led = ledColor(h);
      expect(Math.max(...led)).toBeCloseTo(1, 3);
      expect(Math.min(...led)).toBeGreaterThanOrEqual(0);
    }
    ledColor(0).forEach((v, i) => expect(v).toBeCloseTo(ledColor(360)[i], 4));
  });
});
