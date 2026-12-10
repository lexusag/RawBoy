import { describe, expect, it } from 'vitest';
import { resolutionSuffix } from '../exportOptions';

describe('resolutionSuffix', () => {
  it('tags the common sizes', () => {
    expect(resolutionSuffix(3840, 2160)).toBe('4k');
    expect(resolutionSuffix(4096, 3072)).toBe('4k');
    expect(resolutionSuffix(2560, 1440)).toBe('2k');
    expect(resolutionSuffix(1920, 1080)).toBe('hd');
    expect(resolutionSuffix(1920, 1440)).toBe('hd');
    expect(resolutionSuffix(1280, 720)).toBe('720p');
  });
  it('uses the long side, so portrait clips match', () => {
    expect(resolutionSuffix(1080, 1920)).toBe('hd');
    expect(resolutionSuffix(2160, 3840)).toBe('4k');
  });
  it('leaves small or unknown sizes untagged', () => {
    expect(resolutionSuffix(640, 480)).toBe('');
    expect(resolutionSuffix(0, 0)).toBe('');
  });
});
