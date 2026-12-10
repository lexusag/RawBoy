import { describe, expect, it } from 'vitest';
import { dropPairs } from '../media';

const f = (name: string) => new File([], name);

describe('media', () => {
  it('keeps the JPEG of a raw + JPEG pair, and both of a raw + HEIC pair', () => {
    const names = dropPairs([f('A.RAF'), f('A.JPG'), f('B.ARW'), f('B.HEIC'), f('C.dng'), f('clip.mp4')]).map((x) => x.name);
    expect(names).toEqual(['A.JPG', 'B.ARW', 'B.HEIC', 'C.dng', 'clip.mp4']);
  });
});
