import { Mat3, type M3 } from './Mat3';
import { REC2020_TO_SRGB } from './PrimariesTrack';

/**
 * Which of the photo's colour channels the red, green and blue of the picture show (port of color/ChannelOrder.kt): 'bgr'
 * puts blue into red and red into blue, the usual start for infrared colour photos. Applied to linear light right
 * after white balance, so greys stay grey and everything later (primaries, saturation, film, LUT) sees the new colours.
 * The channels are sRGB's, as in other photo editors: swapping Rec.2020's turned brown into a teal near the gamut's edge.
 * The key is stored in presets and edits.
 */
export type ChannelOrder = 'rgb' | 'bgr' | 'grb' | 'rbg' | 'gbr' | 'brg';

export const CHANNEL_ORDERS: readonly { key: ChannelOrder; label: string; note: string }[] = [
  { key: 'rgb', label: 'RGB', note: 'Channels as shot. BGR swaps red and blue, the usual start for infrared colour.' },
  { key: 'bgr', label: 'BGR', note: 'Red and blue swapped.' },
  { key: 'grb', label: 'GRB', note: 'Red and green swapped.' },
  { key: 'rbg', label: 'RBG', note: 'Green and blue swapped.' },
  { key: 'gbr', label: 'GBR', note: 'Red shows green, green shows blue, blue shows red.' },
  { key: 'brg', label: 'BRG', note: 'Red shows blue, green shows red, blue shows green.' },
];

/** The source channel (0..2) of each output channel; as shot for missing or unknown keys. */
const sources = (o: ChannelOrder | undefined): number[] =>
  [...(CHANNEL_ORDERS.find((x) => x.key === o)?.key ?? 'rgb')].map((c) => 'rgb'.indexOf(c));

/** Row-major matrix on linear Rec.2020: the channels change places in linear sRGB. Identity for 'rgb'. */
export function channelOrderMatrix(o: ChannelOrder | undefined): M3 {
  const from = sources(o);
  if (from.every((s, i) => s === i)) return Mat3.diagonal(1, 1, 1);
  const swap = from.flatMap((s) => [0, 1, 2].map((c) => (c === s ? 1 : 0)));
  return Mat3.multiply(Mat3.inverse(REC2020_TO_SRGB), Mat3.multiply(swap, REC2020_TO_SRGB));
}

/**
 * Per-channel values [v] (rgb, anything after that is kept) moved to the channels that end up as red, green and blue: for
 * light added before the channels change places (anamorphic flare, film halation), which has to keep its own colour (nearly: these are Rec.2020's channels).
 */
export function beforeChannelOrder<T extends Float32Array | number[]>(o: ChannelOrder | undefined, v: T): T {
  const out = v.slice() as T;
  sources(o).forEach((s, i) => (out[s] = v[i]));
  return out;
}
