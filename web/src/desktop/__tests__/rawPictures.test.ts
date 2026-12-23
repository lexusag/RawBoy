import { Orientation } from '@rawboy/viewer/kit';
import { describe, expect, it } from 'vitest';
import { developParams } from '../../engine/develop/DevelopParams';
import { DEFAULT_EXPORT } from '../../engine/export/ExportSettings';
import { screenPixels, turnedTo } from '../RawPictures';

describe('Browse’s own previews of raws', () => {
  it('are turned from the raw’s orientation to the wanted one, once', () => {
    const defaults = developParams({ temperature: 5000 });
    const turn = (own: number, wanted?: number) => {
      const { rotation, flipHorizontal, ...rest } = turnedTo(defaults, own, wanted);
      expect(rest).toMatchObject({ temperature: 5000, flipVertical: false });
      return [rotation, flipHorizontal];
    };
    expect(turn(6)).toEqual([0, false]);
    expect(turn(6, 6)).toEqual([0, false]);
    expect(turn(1, 6)).toEqual([1, false]);
    expect(turn(6, 1)).toEqual([3, false]);
    expect(turn(6, 8)).toEqual([2, false]);
    expect(turn(1, 2)).toEqual([0, true]);
    // Developed upright, then turned as Pro would, it is as if the sensor's picture were shown as wanted.
    for (let own = 1; own <= 8; own++) {
      for (let wanted = 1; wanted <= 8; wanted++) {
        const [turns, mirrored] = turn(own, wanted) as [number, boolean];
        expect(Orientation.exif(Orientation.compose(Orientation.fromExif(own), Orientation.of(mirrored, turns)))).toBe(wanted);
      }
    }
  });

  it('come as opaque 8-bit pixels, band after band', async () => {
    const { format, jpegQuality, tiffBits } = DEFAULT_EXPORT;
    const writer = await screenPixels({ width: 2, height: 3, format, jpegQuality, tiffBits, metadata: {} as never });
    const band = new Uint16Array(2 * 2 * 3 + 5).fill(9999); // longer than what is in it
    band.set([0, 128, 129, 65535, 65407, 257, 0, 0, 0, 65535, 65535, 65535]);
    await writer.writeRows(band, 2);
    band.set([257, 514, 771, 0, 0, 0]);
    await writer.writeRows(band, 1);
    expect([...(await writer.finish())]).toEqual([
      0, 0, 1, 255, 255, 255, 1, 255,
      0, 0, 0, 255, 255, 255, 255, 255,
      1, 2, 3, 255, 0, 0, 0, 255,
    ]);
  });
});
