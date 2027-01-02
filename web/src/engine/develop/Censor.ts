import { filmLeakIsIdentity, parseFilmLeak, randomFilmLeak, type FilmLeak, type FilmLeakType } from './FilmLeaks';
import { flareIsIdentity, parseFlare, randomFlare, type FlareType, type LensFlare } from './LensFlares';
import { newId } from './Masks';

/**
 * Censor (Pro's Artistic Paintbrush): areas of the photo covered with an effect that hides what is under them (nudity
 * for social media), applied to the *source* image before anything else develops it (CensorPass), so no later stage
 * (sharpening, clarity, bloom...) can bring the original back. See docs/rawboy.md, Censor.
 *
 * A layer is one look over its own cover: ellipses, rounded rectangles and stripes, and brush strokes (painted or erased, in
 * order). Positions are fractions of the decoded image (display orientation, before crop and lens), so a layer stays on
 * the content through crop, rotation, flips and lens corrections.
 *
 * What hides is always the same: every look starts from the photo averaged over a good part of the cover's own size
 * (coverRadius), so no shape smaller than the cover is left in it. The look goes on top: paint, tiles, glass, a lens
 * blur's discs, or light (a generated film leak or lens flare, fitted over the cover by fitLeak / fitFlare and drawn with
 * the photo's other leaks and flares, whose places it shares).
 *
 * Strokes are vectors: points (flat x, y image fractions) through which a centripetal Catmull-Rom spline is drawn as
 * capsules (CensorRaster), with an optional radius per point (pen pressure). A stroke's colour (display sRGB "#rrggbb",
 * or absent: the area's own colours) is the paint the effect moves towards by [colourMix].
 *
 * The edge always falls off smoothly over the soft part of the brush (Hardness).
 *
 * Layers belong to one photo's content: never carried over, never in presets; edits sidecars keep them. There the first
 * ellipse is still written as `ellipse`, the rest as `shapes`: RawBoy before shapes covers at least that one, and draws a
 * look it doesn't know as oil paint.
 */
export type CensorEffect = 'blur' | 'leak' | 'flare' | 'paint' | 'mosaic' | 'smear' | 'glass' | 'halftone' | 'hatching' | 'brush' | 'wash' | 'bar' | 'tape';
export type MosaicShape = 'square' | 'hex' | 'shards';
export type TapeKind = 'masking' | 'clear' | 'duct';

export const CENSOR_EFFECTS: readonly CensorEffect[] = ['blur', 'leak', 'flare', 'paint', 'mosaic', 'smear', 'glass', 'halftone', 'hatching', 'brush', 'wash', 'bar', 'tape'];
export const CENSOR_EFFECT_NAMES: Record<CensorEffect, string> = {
  blur: 'Lens blur',
  leak: 'Light leak',
  flare: 'Lens flare',
  paint: 'Oil paint',
  mosaic: 'Mosaic',
  smear: 'Smear',
  glass: 'Frosted glass',
  halftone: 'Halftone',
  hatching: 'Hatching',
  brush: 'Ink brush',
  wash: 'Soft colour',
  bar: 'Comic stripes',
  tape: 'Sticky tape',
};
export const MOSAIC_SHAPES: readonly MosaicShape[] = ['square', 'hex', 'shards'];

export const TAPE_KINDS: readonly TapeKind[] = ['masking', 'clear', 'duct'];
/** The looks with one colour of their own for shapes and strokes alike ([CensorLayer.ink]) and a hard edge: Edge softness doesn't apply. */
export const INK_LOOKS: readonly CensorEffect[] = ['bar', 'tape'];
const TAPE_INKS: Record<TapeKind, string> = { masking: '#e2cf9f', clear: '#f1ead0', duct: '#a9adb1' };

/** Shader ids of the effects (censor.frag's uCensorKind.x), mosaic shapes and tapes (uCensorKind.z). */
export const CENSOR_EFFECT_ID: Record<CensorEffect, number> = { paint: 0, mosaic: 1, smear: 2, glass: 3, halftone: 4, hatching: 5, brush: 6, blur: 7, leak: 8, flare: 9, wash: 10, bar: 11, tape: 12 };
export const TAPE_KIND_ID: Record<TapeKind, number> = { masking: 0, clear: 1, duct: 2 };
export const MOSAIC_SHAPE_ID: Record<MosaicShape, number> = { square: 0, hex: 1, shards: 2 };
/** Each effect's own default Effect size (fraction of the long side): oil strokes and mosaic read best finer. */
export const CENSOR_DEFAULT_SIZES: Record<CensorEffect, number> = {
  blur: 0.022,
  leak: 0.025,
  flare: 0.025,
  paint: 0.011,
  mosaic: 0.013,
  smear: 0.025,
  glass: 0.025,
  halftone: 0.02,
  hatching: 0.02,
  brush: 0.02,
  wash: 0.025,
  bar: 0.025,
  tape: 0.06,
};
/** Each effect's own default Edge softness: a blur and a wash fade out wide, patterns keep an edge. */
export const CENSOR_DEFAULT_SOFTNESS: Record<CensorEffect, number> = {
  blur: 50,
  leak: 30,
  flare: 30,
  paint: 0,
  mosaic: 0,
  smear: 0,
  glass: 0,
  halftone: 0,
  hatching: 0,
  brush: 0,
  wash: 60,
  bar: 0,
  tape: 0,
};
/** The least Edge softness a layer starts with once it has a stripe: pulled over the photo's side it fades out like a gradient. */
export const CENSOR_STRIPE_SOFTNESS = 80;
/** How far past its outline a shape fades out at Edge softness 100 (fraction of its radius). */
export const CENSOR_FADE_MAX = 1.5;
/** Old effect ids (first web version) and what they open as. */
const RETIRED_EFFECTS: Record<string, CensorEffect> = { ink: 'glass', heal: 'paint' };

export interface CensorStroke {
  id: string;
  erase: boolean;
  /** Fraction of the image's long side (at full pressure). */
  radius: number;
  /** 0..100: the soft part of the radius (100 = a hard edge, as the mask brush's hardness). */
  hardness: number;
  /** Flat x, y pairs, image fractions. */
  points: readonly number[];
  /** Optional radius factor per point (0..1, pen pressure), one per point; absent = 1 everywhere. */
  widths?: readonly number[];
  /** Display sRGB "#rrggbb" the effect moves towards, or absent: the area's own colours. */
  colour?: string;
  /** 0..100: how far the effect moves towards [colour]. */
  colourMix?: number;
}

export type CensorShapeKind = 'ellipse' | 'rect' | 'stripe';

/** An ellipse, a rounded rectangle or a stripe (a long rounded rectangle that can bend): the quickest cover. */
export interface CensorShape {
  id: string;
  kind: CensorShapeKind;
  cx: number;
  cy: number;
  /** Radii (a rectangle's half sides) as fractions of the image's long side (circles stay round). */
  rx: number;
  ry: number;
  /** Degrees, clockwise. */
  angle: number;
  /** A stripe's bend, -100..100 (an arc: at 100 a half circle, its length kept); absent = straight. */
  bend?: number;
}

export interface CensorLayer {
  id: string;
  name: string;
  enabled: boolean;
  effect: CensorEffect;
  /** Effect scale (cell, dab, tile, smear length), fraction of the image's long side. */
  size: number;
  /** 0..100: how much of the original is replaced (100 = nothing of it). */
  strength: number;
  /** 0..100, Edge softness: how far its shapes fade out past their outline (what is inside stays covered). */
  softness: number;
  /** Pattern seed (New pattern rerolls it). */
  seed: number;
  mosaicShape: MosaicShape;
  /** 0..100, Mosaic: how strongly each piece is tinted like coloured glass (0 = the photo's own colours). */
  glassColour: number;
  /** 0..100, Halftone and Hatching: how far the print or the lines go from the area's own colour. */
  contrast: number;
  /** 0..100, Hatching: how much of the area's colour the paper and lines keep (0 = ink on paper). */
  keepColour: number;
  /** Sticky tape: what it is made of. */
  tapeKind: TapeKind;
  /** Comic stripes and Sticky tape: their colour (display sRGB "#rrggbb"), or null: the look's own (censorInk). */
  ink: string | null;
  /** 0..100, Comic stripes: the width of the line round them (100 = CENSOR_OUTLINE_MAX). */
  outline: number;
  /** Lens blur: the iris's blades (0 = round), 5..9. */
  blades: number;
  /** Light leak: the leak laid over the cover (its place comes from the cover, see fitLeak; angle adds to it), or null. */
  light: FilmLeak | null;
  /** Lens flare: the flare laid over the cover (placed by fitFlare; angle is its own), or null. */
  flare: LensFlare | null;
  /** Ellipses, rectangles and stripes; painted strokes add to them or erase from them. */
  shapes: readonly CensorShape[];
  strokes: readonly CensorStroke[];
}

/** Layers per photo (one 2x2 atlas, like the mask brush). */
export const MAX_CENSOR_LAYERS = 4;
/** Shapes per layer (their packed arrays hold MAX_CENSOR_LAYERS times this). */
export const MAX_CENSOR_SHAPES = 8;
/** Strokes per layer and points per stroke (a longer drag stops adding). */
export const MAX_CENSOR_STROKES = 200;
export const MAX_CENSOR_POINTS = 4000;
/** Brush radius range, fractions of the long side. */
export const CENSOR_RADIUS_MIN = 0.002;
export const CENSOR_RADIUS_MAX = 0.15;
/**
 * Effect size range, fractions of the long side. The floor keeps every effect coarse enough that no contour or shading
 * of what it covers survives inside a cell (0.6% of a 6000 px photo is 36 px).
 */
export const CENSOR_SIZE_MIN = 0.006;
export const CENSOR_SIZE_MAX = 0.08;
/** Lens blur goes on below that, down to a disc of this size: a light blur, which no longer hides what is under it. */
export const CENSOR_BLUR_MIN = 0.001;
export const DEFAULT_CENSOR_SIZE = 0.025;
/** Comic stripes' outline at 100 (fraction of the long side). */
export const CENSOR_OUTLINE_MAX = 0.02;
/** Half the width of the stripes put across the photo or along its sides, and the range of Stripe width (fractions of the long side). */
export const CENSOR_BAR_WIDTH = 0.05;
export const CENSOR_BAR_MIN = 0.003;
export const CENSOR_BAR_MAX = 0.3;
/** Defaults of the effects' own sliders. */
export const DEFAULT_GLASS_COLOUR = 0;
export const DEFAULT_HALFTONE_CONTRAST = 50;
export const DEFAULT_HATCHING_CONTRAST = 70;
export const DEFAULT_KEEP_COLOUR = 60;
export const CENSOR_BLADES: readonly number[] = [0, 5, 6, 7, 8, 9];
/** Pen pressure scales the radius between this and 1 (size only: opacity stays full, so a cover stays solid). */
export const PRESSURE_MIN_RADIUS = 0.3;

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const finite = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);

export const newCensorSeed = (): number => Math.floor(Math.random() * 100000) / 100;

/** Film leaks and flares that make a cover: broad and bright in their middle. */
export const CENSOR_LEAKS: readonly FilmLeakType[] = ['blob', 'streak', 'flare', 'fog', 'edge'];
export const CENSOR_FLARES: readonly FlareType[] = ['ball', 'veil', 'aperture', 'rays', 'star', 'orbs'];

/** A random leak for a cover: [type], or any that covers well; strong, and with no grade of the whole photo. */
export function censorLeak(type?: FilmLeakType, seed = Math.random()): FilmLeak {
  const t = type ?? CENSOR_LEAKS[Math.floor(((seed * 7919) % 1) * CENSOR_LEAKS.length)];
  const l = randomFilmLeak(t, 1.5, seed, false);
  const at = (seed * 104729) % 1;
  const placed = { ...l, cx: 0.5, cy: 0.5, w: 0.3, h: 0.3, turn: 0, amount: 50, intensity: Math.max(80, l.intensity), angle: Math.round(at * 360 - 180) };
  // A streak is a clean beam shot in from the photo's side, up to 25 degrees off level.
  if (t !== 'streak') return placed;
  const off = Math.round(((at * 100) % 50) - 25);
  return { ...placed, texture: 15, intensity: 100, angle: at < 0.5 ? off : off > 0 ? off - 180 : off + 180 };
}

/** What a Light leak starts with: the beam people put over a photo by hand, in warm light. */
const firstLeak = (): FilmLeak => ({ ...censorLeak('streak'), palette: 'warm' });

/** A random flare for a cover: [type], or any that covers well. */
export function censorFlare(type?: FlareType, seed = Math.random()): LensFlare {
  const t = type ?? CENSOR_FLARES[Math.floor(((seed * 7919) % 1) * CENSOR_FLARES.length)];
  return { ...randomFlare(t, 1.5, seed), x: 0.5, y: 0.5, size: 1, angle: Math.round(((seed * 104729) % 1) * 360 - 180) };
}

export function newCensorLayer(effect: CensorEffect = 'blur', name = CENSOR_EFFECT_NAMES[effect]): CensorLayer {
  return {
    id: newId(),
    name,
    enabled: true,
    effect,
    size: CENSOR_DEFAULT_SIZES[effect],
    strength: 100,
    softness: CENSOR_DEFAULT_SOFTNESS[effect],
    seed: newCensorSeed(),
    mosaicShape: 'square',
    glassColour: DEFAULT_GLASS_COLOUR,
    contrast: effect === 'hatching' ? DEFAULT_HATCHING_CONTRAST : DEFAULT_HALFTONE_CONTRAST,
    keepColour: DEFAULT_KEEP_COLOUR,
    tapeKind: 'masking',
    ink: null,
    outline: 0,
    blades: 0,
    light: effect === 'leak' ? firstLeak() : null,
    flare: effect === 'flare' ? censorFlare() : null,
    shapes: [],
    strokes: [],
  };
}

/** A new shape centred on image fractions (x, y). */
export const newCensorShape = (kind: CensorShapeKind = 'ellipse', x = 0.5, y = 0.5, r = 0.05): CensorShape =>
  kind === 'stripe' ? { id: newId(), kind, cx: x, cy: y, rx: r * 5, ry: r, angle: 0, bend: 0 } : { id: newId(), kind, cx: x, cy: y, rx: r, ry: r * 0.8, angle: 0 };

/** Where stripes can be put at once: through the middle, along a side, or all round. */
export type StripePlace = 'across' | 'down' | 'top' | 'bottom' | 'left' | 'right' | 'frame';
export const STRIPE_PLACES: readonly StripePlace[] = ['across', 'down', 'top', 'bottom', 'left', 'right', 'frame'];

/** What [placedStripes] needs of LensTransform: the photo as it is cropped and turned. */
export interface PhotoView {
  width: number;
  height: number;
  outputWidth: number;
  outputHeight: number;
  source(x: number, y: number): ArrayLike<number>;
}

/**
 * Stripes [half] wide to each side of their middle line, from end to end of the cropped and turned photo of [view]. Those
 * along a side have their middle line on it, so that half of them shows and a change of width never opens a gap there; those
 * through the middle are as long as the diagonal, to be turned.
 */
export function placedStripes(place: StripePlace, view: PhotoView, half = CENSOR_BAR_WIDTH): CensorShape[] {
  if (place === 'frame') return (['top', 'bottom', 'left', 'right'] as const).flatMap((p) => placedStripes(p, view, half));
  const { width, height, outputWidth: w, outputHeight: h } = view;
  const ends: Record<Exclude<StripePlace, 'frame'>, [number, number, number, number]> = {
    across: [0, h / 2, w, h / 2],
    down: [w / 2, 0, w / 2, h],
    top: [0, 0, w, 0],
    bottom: [0, h, w, h],
    left: [0, 0, 0, h],
    right: [w, 0, w, h],
  };
  const [x0, y0, x1, y1] = ends[place];
  const [a, b] = [view.source(x0, y0), view.source(x1, y1)];
  const [dx, dy] = [b[0] - a[0], b[1] - a[1]];
  const middle = place === 'across' || place === 'down';
  // What the photo measures along the stripe, as far as the stripe has to reach.
  const length = Math.hypot(dx, dy) * (middle ? Math.hypot(w, h) / (place === 'across' ? w : h) : 1);
  const angle = Math.round(((Math.atan2(dy, dx) * 180) / Math.PI) * 100) / 100;
  return [{
    id: newId(), kind: 'stripe', cx: (a[0] + b[0]) / 2 / width, cy: (a[1] + b[1]) / 2 / height,
    rx: Math.min(1, (0.51 * length) / Math.max(width, height)), ry: half, angle, bend: 0,
  }];
}

/** A rounded rectangle's (and a stripe's) corner radius over its short half side (censor.frag's shapeCover). */
export const CENSOR_CORNER = 0.35;

/** The curvature of the arc [s] bends along (1 / its radius, in fractions of the long side); 0 for all but a bent stripe. */
export const shapeCurve = (s: CensorShape): number => (s.kind === 'stripe' ? ((s.bend ?? 0) / 100) * (Math.PI / 2 / Math.max(s.rx, 1e-4)) : 0);

/** The point of [s]'s own, unturned frame [along] from its middle on its middle line and [across] from it (fractions of the long side). */
export function shapeAt(s: CensorShape, along: number, across = 0): [number, number] {
  const k = shapeCurve(s);
  if (!k) return [along, across];
  // From the arc's centre; what lies past it on the inside is the centre.
  const r = Math.max(0, 1 - k * across) / k;
  return [Math.sin(k * along) * r, 1 / k - Math.cos(k * along) * r];
}

/** The bend of a stripe whose handle, halfway to its end, is pulled towards (u, v) in its own frame; null too near its middle to tell. */
export function bendTowards(s: CensorShape, u: number, v: number): number | null {
  if (Math.hypot(u, v) < 0.15 * s.rx) return null;
  // Seen from the middle, a half circle's handle lies 22.5 degrees off its straight line.
  return Math.round(clamp((800 / Math.PI) * Math.atan2(v, Math.abs(u)), -100, 100) * 10) / 10;
}

/** Half the length [s] has with its end pulled to (u, v) in its own frame, its bend kept. */
export function lengthTo(s: CensorShape, u: number, v: number): number {
  const [eu, ev] = shapeAt(s, s.rx);
  return (s.rx * Math.abs(u * eu + v * ev)) / (eu * eu + ev * ev);
}

/**
 * [s]'s outline in its own, unturned frame (flat u, v, fractions of the long side), [grow] wider on every side: a stripe's
 * where its soft edge ends. The same shape as censor.frag's shapeCover ([corner] 0: as the looks with a hard edge draw it).
 */
export function shapeOutline(s: CensorShape, grow = 0, corner = CENSOR_CORNER): number[] {
  const out: number[] = [];
  if (s.kind === 'ellipse') {
    for (let i = 0; i < 72; i++) out.push((s.rx + grow) * Math.cos((i / 36) * Math.PI), (s.ry + grow) * Math.sin((i / 36) * Math.PI));
    return out;
  }
  const c = corner * Math.min(s.rx, s.ry);
  const add = (along: number, across: number) => out.push(...shapeAt(s, along, across));
  for (let quarter = 0; quarter < 4; quarter++) {
    const sx = quarter === 0 || quarter === 3 ? 1 : -1;
    const sy = quarter < 2 ? 1 : -1;
    for (let i = 0; i < 10; i++) {
      const t = ((quarter + i / 9) / 2) * Math.PI;
      add(sx * (s.rx - c) + (c + grow) * Math.cos(t), sy * (s.ry - c) + (c + grow) * Math.sin(t));
    }
    // A bent stripe's long sides are curves.
    if (shapeCurve(s) && quarter % 2 === 0) for (let i = 1; i < 24; i++) add(sx * (s.rx - c) * (1 - i / 12), sy * (s.ry + grow));
  }
  return out;
}

const hasStripe = (l: CensorLayer): boolean => l.shapes.some((s) => s.kind === 'stripe');

/** The Edge softness [l] starts with: its look's own, more once it has a stripe (but for the looks with a hard edge). */
export const censorSoftness = (l: CensorLayer): number => INK_LOOKS.includes(l.effect) ? 0 : Math.max(CENSOR_DEFAULT_SOFTNESS[l.effect], hasStripe(l) ? CENSOR_STRIPE_SOFTNESS : 0);

/** The colour [l]'s stripes or tape have: the one picked, or the look's own. */
export const censorInk = (l: CensorLayer): string => l.ink ?? (l.effect === 'tape' ? TAPE_INKS[l.tapeKind] : '#ffffff');

/** Whether the layer covers anything at all. */
export const censorHasCoverage = (l: CensorLayer): boolean => l.shapes.length > 0 || l.strokes.some((s) => !s.erase);

/** Layers the GPU pass draws: enabled, covering something, with some strength. */
export const activeCensorLayers = (layers: readonly CensorLayer[]): CensorLayer[] =>
  layers.filter((l) => l.enabled && l.strength > 0 && censorHasCoverage(l)).slice(0, MAX_CENSOR_LAYERS);

/** [layer] switched to [effect]: the effect's own default size and slider defaults, the rest kept. */
export function withCensorEffect(layer: CensorLayer, effect: CensorEffect): CensorLayer {
  if (layer.effect === effect) return layer;
  return facingCover({
    ...layer,
    effect,
    name: layer.name === CENSOR_EFFECT_NAMES[layer.effect] ? CENSOR_EFFECT_NAMES[effect] : layer.name,
    size: CENSOR_DEFAULT_SIZES[effect],
    softness: censorSoftness({ ...layer, effect }),
    contrast: effect === 'hatching' ? DEFAULT_HATCHING_CONTRAST : effect === 'halftone' ? DEFAULT_HALFTONE_CONTRAST : layer.contrast,
    light: effect === 'leak' ? (layer.light ?? firstLeak()) : layer.light,
    flare: effect === 'flare' ? (layer.flare ?? censorFlare()) : layer.flare,
  });
}

/** What a layer covers, image pixels: centre, half sizes and the angle (radians) of a box round it. */
export interface CoverBox {
  cx: number;
  cy: number;
  hx: number;
  hy: number;
  angle: number;
}

/** The box round everything [l] covers on an image of [width] x [height] pixels (a lone shape's own, turned box), or null. */
export function coverBox(l: CensorLayer, width: number, height: number): CoverBox | null {
  const long = Math.max(width, height);
  const painted = l.strokes.filter((s) => !s.erase);
  if (l.shapes.length === 1 && !painted.length) {
    const s = l.shapes[0];
    const a = (s.angle * Math.PI) / 180;
    if (!shapeCurve(s)) return { cx: s.cx * width, cy: s.cy * height, hx: s.rx * long, hy: s.ry * long, angle: a };
    // A bent stripe hangs to one side of its middle.
    const p = shapeOutline(s);
    const v = p.filter((_, i) => i % 2 === 1);
    const [lo, hi] = [Math.min(...v), Math.max(...v)];
    const off = ((lo + hi) / 2) * long;
    const hx = Math.max(...p.filter((_, i) => i % 2 === 0)) * long;
    return { cx: s.cx * width - Math.sin(a) * off, cy: s.cy * height + Math.cos(a) * off, hx, hy: ((hi - lo) / 2) * long, angle: a };
  }
  let [x0, y0, x1, y1] = [Infinity, Infinity, -Infinity, -Infinity];
  const add = (x: number, y: number, ex: number, ey: number) => {
    x0 = Math.min(x0, x - ex);
    y0 = Math.min(y0, y - ey);
    x1 = Math.max(x1, x + ex);
    y1 = Math.max(y1, y + ey);
  };
  for (const s of l.shapes) {
    const a = (s.angle * Math.PI) / 180;
    if (shapeCurve(s)) {
      const p = shapeOutline(s);
      for (let i = 0; i < p.length; i += 2) {
        add(s.cx * width + (Math.cos(a) * p[i] - Math.sin(a) * p[i + 1]) * long, s.cy * height + (Math.sin(a) * p[i] + Math.cos(a) * p[i + 1]) * long, 0, 0);
      }
      continue;
    }
    const [c, n] = [Math.abs(Math.cos(a)), Math.abs(Math.sin(a))];
    const round = s.kind === 'ellipse';
    const ex = round ? Math.hypot(s.rx * c, s.ry * n) : s.rx * c + s.ry * n;
    const ey = round ? Math.hypot(s.rx * n, s.ry * c) : s.rx * n + s.ry * c;
    add(s.cx * width, s.cy * height, ex * long, ey * long);
  }
  for (const s of painted) {
    const r = s.radius * long;
    for (let i = 0; i + 1 < s.points.length; i += 2) add(s.points[i] * width, s.points[i + 1] * height, r, r);
  }
  if (!(x1 > x0) || !(y1 > y0)) return null;
  return { cx: (x0 + x1) / 2, cy: (y0 + y1) / 2, hx: (x1 - x0) / 2, hy: (y1 - y0) / 2, angle: 0 };
}

/**
 * The short radius of what [l] covers (fraction of the long side): its largest shape's short side or brush radius. The
 * looks average the photo over this much, so nothing smaller than the cover shows through it.
 */
export function coverRadius(l: CensorLayer): number {
  let r = 0;
  for (const s of l.shapes) r = Math.max(r, Math.min(s.rx, s.ry));
  for (const s of l.strokes) if (!s.erase) r = Math.max(r, s.radius);
  return r;
}

/**
 * A lens blur's disc for a layer covering [cover] pixels: Size goes from about the cover's radius to 2.6 times it, so a small
 * cover is always blurred enough. Over a large one it stops at what a lens does to a photo (2.8% to 8% of the long side,
 * 4.7% by default; blurs made by hand for posting measured 2% to 3.5%, but at 2% a small detail still showed). Below
 * CENSOR_SIZE_MIN it is a light blur, down to CENSOR_BLUR_MIN of the long side whatever the cover.
 */
export function blurRadius(size: number, cover: number, long: number): number {
  const s = Math.min(CENSOR_SIZE_MAX, Math.max(CENSOR_SIZE_MIN, size));
  const t = Math.log(s / CENSOR_SIZE_MIN) / Math.log(CENSOR_SIZE_MAX / CENSOR_SIZE_MIN);
  const hiding = Math.max(2, s * long, Math.min(cover * (0.9 + 1.7 * t), long * 0.028 * (0.08 / 0.028) ** t));
  if (size >= CENSOR_SIZE_MIN) return hiding;
  const least = Math.max(1, CENSOR_BLUR_MIN * long);
  return least * (hiding / least) ** (Math.log(Math.max(size, CENSOR_BLUR_MIN) / CENSOR_BLUR_MIN) / Math.log(CENSOR_SIZE_MIN / CENSOR_BLUR_MIN));
}

/** Half the box's extent along direction [a] (radians). */
const extent = (b: CoverBox, a: number) => Math.abs(Math.cos(a - b.angle)) * b.hx + Math.abs(Math.sin(a - b.angle)) * b.hy;

/** Where film_leak.glsl's free streak starts in its box (behind the middle, in half lengths), and how much of its length still covers. */
const STREAK_LEAD = 0.6;
const STREAK_SOLID = 0.62;

/** How far the photo's edge lies behind (x, y), against direction [a] (radians); 0 outside the photo. */
function distanceToEdge(x: number, y: number, a: number, width: number, height: number): number {
  const along = (v: number, size: number, d: number) => (Math.abs(d) < 1e-6 ? Infinity : (d > 0 ? v : size - v) / Math.abs(d));
  return Math.max(0, Math.min(along(x, width, Math.cos(a)), along(y, height, Math.sin(a))));
}

/** [l] with its streak, if that is its light, coming in from the nearer side of the photo: for a layer that has just got its cover. */
export function facingCover(l: CensorLayer): CensorLayer {
  const b = l.effect === 'leak' && l.light?.type === 'streak' ? coverBox(l, 1, 1) : null;
  if (!b || !l.light) return l;
  const a = (l.light.angle * Math.PI) / 180;
  if ((b.cx - 0.5) * Math.cos(a) + (b.cy - 0.5) * Math.sin(a) <= 0) return l;
  return { ...l, light: { ...l.light, angle: l.light.angle > 0 ? l.light.angle - 180 : l.light.angle + 180 } };
}

/**
 * [next], which is [l] with a shape or a stroke more: its first cover turns its light the right way (facingCover), its first
 * stripe gives it a stripe's softness, unless that was set by hand.
 */
export function withCover(l: CensorLayer, next: CensorLayer): CensorLayer {
  const n = censorHasCoverage(l) ? next : facingCover(next);
  return hasStripe(next) && !hasStripe(l) && l.softness === censorSoftness(l) ? { ...n, softness: censorSoftness(n) } : n;
}

/** The stripe that is all [l] covers, or null. */
export const loneStripe = (l: CensorLayer): CensorShape | null =>
  l.shapes.length === 1 && l.shapes[0].kind === 'stripe' && l.strokes.every((s) => s.erase) ? l.shapes[0] : null;

/**
 * A streak of light over a lone stripe [s] is the stripe itself: a band as long and as bent, burnt white along its
 * middle and falling through orange to red where its soft edge ends (film_leak.glsl's FL_BAND).
 */
function bandLeak(light: FilmLeak, s: CensorShape, softness: number, width: number, height: number): FilmLeak {
  const long = Math.max(width, height);
  const fade = Math.max(0.15, (CENSOR_FADE_MAX * softness) / 100) * Math.min(s.rx, s.ry);
  const [hw, hh] = [s.rx + fade, s.ry + fade];
  return {
    ...light, enabled: true, band: true, turn: 0, mirror: false, angle: s.angle, cx: s.cx, cy: s.cy, w: (2 * hw * long) / width, h: (2 * hh * long) / height,
    amount: 100 * shapeCurve(s) * hw, variant: (100 * s.ry) / hh,
  };
}

/** [l]'s light leak with its box laid over the cover, so that the leak's brightest part lies on it; null without either. */
export function fitLeak(l: CensorLayer, width: number, height: number): FilmLeak | null {
  const b = l.effect === 'leak' && l.light ? coverBox(l, width, height) : null;
  if (!b || !l.light) return null;
  const stripe = l.light.type === 'streak' ? loneStripe(l) : null;
  if (stripe) return bandLeak(l.light, stripe, l.softness, width, height);
  const long = Math.max(width, height);
  const a = (l.light.angle * Math.PI) / 180;
  const [ax, ay] = [extent(b, a), extent(b, a + Math.PI / 2)];
  const r = Math.max(ax, ay);
  // Half sizes, and where the cover's middle lies in the box (-1..1 along it).
  let hw = 2 * ax;
  let hh = 2.2 * ay;
  let at = 0;
  switch (l.light.type) {
    case 'streak': {
      // A beam from the photo's edge behind the cover, over the cover, to a point as far past it again as film_leak.glsl's
      // STREAK_* say: the box starts STREAK_LEAD of its half length behind the edge.
      const back = Math.max(ax, distanceToEdge(b.cx, b.cy, a, width, height));
      hw = Math.max(0.35 * long, (back + ax) / STREAK_SOLID) / (1 + STREAK_LEAD);
      hh = 1.9 * ay;
      at = back / hw - STREAK_LEAD;
      break;
    }
    case 'flare':
      hw = 3.2 * r;
      hh = 3.2 * r;
      at = -0.75;
      break;
    case 'fog':
      hw = 2 * ax;
      hh = 2 * ay;
      break;
    case 'edge':
      hw = 2.6 * ax;
      hh = 2.2 * ay;
      at = -0.45;
      break;
  }
  const cx = b.cx - Math.cos(a) * at * hw;
  const cy = b.cy - Math.sin(a) * at * hw;
  // The box's w and h are fractions of the image's own width and height.
  return { ...l.light, enabled: true, turn: 0, cx: cx / width, cy: cy / height, w: (2 * hw) / width, h: (2 * hh) / height };
}

/** [l]'s flare with its light, or for an aperture ghost the ghost, laid over the cover; null without either. */
export function fitFlare(l: CensorLayer, width: number, height: number): LensFlare | null {
  const b = l.effect === 'flare' && l.flare ? coverBox(l, width, height) : null;
  if (!b || !l.flare) return null;
  const f = l.flare;
  // Over a long stripe the flare lies on its middle: one as bright from end to end would wash out the whole photo.
  const r = loneStripe(l) ? Math.min(Math.max(b.hx, b.hy), 2.5 * Math.min(b.hx, b.hy)) : Math.max(b.hx, b.hy);
  // How far out (in flare sizes) each type is still bright.
  const reach: Partial<Record<FlareType, number>> = { ball: 0.13, veil: 0.2, aperture: 0.2, rays: 0.16, star: 0.12, orbs: 0.3 };
  const size = Math.min(3 * Math.max(width, height), r / (reach[f.type] ?? 0.2));
  const off = f.type === 'aperture' ? 0.54 * size : 0;
  const a = (f.angle * Math.PI) / 180;
  return { ...f, enabled: true, x: (b.cx - Math.cos(a) * off) / width, y: (b.cy - Math.sin(a) * off) / height, size: size / Math.max(width, height) };
}

/** Light leaks and flares the censor layers that show draw: they take places from the Light tool's (MAX_LEAKS, MAX_FLARES). */
export const censorLeakCount = (layers: readonly CensorLayer[]): number => layers.filter((l) => l.effect === 'leak').length;
export const censorFlareCount = (layers: readonly CensorLayer[]): number => layers.filter((l) => l.effect === 'flare').length;

/** The fitted leaks of the layers that show (fitLeak), brightness following each layer's Strength. */
export const censorLeaks = (layers: readonly CensorLayer[], width: number, height: number): FilmLeak[] =>
  activeCensorLayers(layers)
    .map((l) => ({ l, f: fitLeak(l, width, height) }))
    .flatMap(({ l, f }) => (f && !filmLeakIsIdentity(f) ? [{ ...f, intensity: (f.intensity * l.strength) / 100 }] : []));

/** The fitted flares of the layers that show (fitFlare), brightness following each layer's Strength. */
export const censorFlares = (layers: readonly CensorLayer[], width: number, height: number): LensFlare[] =>
  activeCensorLayers(layers)
    .map((l) => ({ l, f: fitFlare(l, width, height) }))
    .flatMap(({ l, f }) => (f && !flareIsIdentity(f) ? [{ ...f, intensity: (f.intensity * l.strength) / 100 }] : []));

/** "#rrggbb" -> display sRGB 0..1, or null. */
export function parseColour(hex: string | undefined): [number, number, number] | null {
  if (!hex || !/^#[0-9a-fA-F]{6}$/.test(hex)) return null;
  const v = parseInt(hex.slice(1), 16);
  return [((v >> 16) & 255) / 255, ((v >> 8) & 255) / 255, (v & 255) / 255];
}

export function colourHex(rgb: readonly number[]): string {
  const c = (v: number) => Math.round(clamp(v, 0, 1) * 255).toString(16).padStart(2, '0');
  return `#${c(rgb[0])}${c(rgb[1])}${c(rgb[2])}`;
}

function parseShape(raw: unknown, kind?: CensorShapeKind): CensorShape | null {
  if (!raw || typeof raw !== 'object') return null;
  const e = raw as Record<string, unknown>;
  if (!finite(e.cx) || !finite(e.cy) || !finite(e.rx) || !finite(e.ry)) return null;
  const k = kind ?? (e.kind === 'rect' || e.kind === 'stripe' ? e.kind : 'ellipse');
  return {
    id: newId(),
    kind: k,
    cx: clamp(e.cx, -0.5, 1.5),
    cy: clamp(e.cy, -0.5, 1.5),
    rx: clamp(e.rx, 0.001, 1),
    ry: clamp(e.ry, 0.001, 1),
    angle: finite(e.angle) ? e.angle : 0,
    ...(k === 'stripe' ? { bend: finite(e.bend) ? clamp(e.bend, -100, 100) : 0 } : {}),
  };
}

/** [raw] (edits JSON, anything) as layers: unknown fields dropped, values clamped, ids made when missing. */
export function parseCensor(raw: unknown): CensorLayer[] {
  if (!Array.isArray(raw)) return [];
  const out: CensorLayer[] = [];
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue;
    const l = item as Record<string, unknown>;
    const effect = CENSOR_EFFECTS.includes(l.effect as CensorEffect)
      ? (l.effect as CensorEffect)
      : (RETIRED_EFFECTS[String(l.effect)] ?? 'paint');
    const shapes = [parseShape(l.ellipse, 'ellipse'), ...(Array.isArray(l.shapes) ? l.shapes.map((x) => parseShape(x)) : [])]
      .filter((x): x is CensorShape => x != null)
      .slice(0, MAX_CENSOR_SHAPES);
    const strokes: CensorStroke[] = [];
    if (Array.isArray(l.strokes)) {
      for (const sv of l.strokes) {
        if (!sv || typeof sv !== 'object') continue;
        const s = sv as Record<string, unknown>;
        if (!Array.isArray(s.points)) continue;
        const pts = s.points.slice(0, MAX_CENSOR_POINTS * 2).map((v) => (finite(v) ? clamp(v, -0.5, 1.5) : 0));
        const points = pts.slice(0, Math.floor(pts.length / 2) * 2);
        if (points.length < 2) continue;
        const n = points.length / 2;
        const widths = Array.isArray(s.widths) && s.widths.length === n ? s.widths.map((v) => (finite(v) ? clamp(v, 0, 1) : 1)) : undefined;
        const colour = typeof s.colour === 'string' && parseColour(s.colour) ? s.colour.toLowerCase() : undefined;
        strokes.push({
          id: typeof s.id === 'string' ? s.id : newId(),
          erase: s.erase === true,
          radius: finite(s.radius) ? clamp(s.radius, CENSOR_RADIUS_MIN, CENSOR_RADIUS_MAX) : 0.02,
          hardness: finite(s.hardness) ? clamp(s.hardness, 0, 100) : 50,
          points,
          ...(widths ? { widths } : {}),
          ...(colour ? { colour, colourMix: finite(s.colourMix) ? clamp(s.colourMix, 0, 100) : 100 } : {}),
        });
        if (strokes.length >= MAX_CENSOR_STROKES) break;
      }
    }
    out.push({
      id: typeof l.id === 'string' ? l.id : newId(),
      name: typeof l.name === 'string' ? l.name : CENSOR_EFFECT_NAMES[effect],
      enabled: l.enabled !== false,
      effect,
      size: finite(l.size) ? clamp(l.size, effect === 'blur' ? CENSOR_BLUR_MIN : CENSOR_SIZE_MIN, CENSOR_SIZE_MAX) : DEFAULT_CENSOR_SIZE,
      softness: finite(l.softness) ? clamp(l.softness, 0, 100) : 0,
      strength: finite(l.strength) ? clamp(l.strength, 0, 100) : 100,
      seed: finite(l.seed) ? l.seed : 0,
      mosaicShape: MOSAIC_SHAPES.includes(l.mosaicShape as MosaicShape) ? (l.mosaicShape as MosaicShape) : 'square',
      glassColour: finite(l.glassColour) ? clamp(l.glassColour, 0, 100) : DEFAULT_GLASS_COLOUR,
      contrast: finite(l.contrast) ? clamp(l.contrast, 0, 100) : effect === 'hatching' ? DEFAULT_HATCHING_CONTRAST : DEFAULT_HALFTONE_CONTRAST,
      keepColour: finite(l.keepColour) ? clamp(l.keepColour, 0, 100) : DEFAULT_KEEP_COLOUR,
      tapeKind: TAPE_KINDS.includes(l.tapeKind as TapeKind) ? (l.tapeKind as TapeKind) : 'masking',
      ink: typeof l.ink === 'string' && parseColour(l.ink) ? l.ink.toLowerCase() : null,
      outline: finite(l.outline) ? clamp(l.outline, 0, 100) : 0,
      blades: CENSOR_BLADES.includes(l.blades as number) ? (l.blades as number) : 0,
      light: parseFilmLeak(l.light) ?? (effect === 'leak' ? censorLeak(undefined, 0.5) : null),
      flare: parseFlare(l.flare) ?? (effect === 'flare' ? censorFlare(undefined, 0.5) : null),
      shapes,
      strokes,
    });
    if (out.length >= MAX_CENSOR_LAYERS) break;
  }
  return out;
}

/** Stroke points rounded to 1/100000 of the image (edits JSON), widths to 1/1000. */
export function censorForEdits(layers: readonly CensorLayer[]): unknown[] {
  const r5 = (v: number) => Math.round(v * 1e5) / 1e5;
  const r3 = (v: number) => Math.round(v * 1e3) / 1e3;
  const shapeJson = ({ id: _id, kind, ...s }: CensorShape) => ({ kind, ...s });
  return layers.map(({ id: _id, shapes, light, flare, blades, tapeKind, ink, outline, ...l }) => {
    const first = shapes.find((s) => s.kind === 'ellipse');
    const rest = shapes.filter((s) => s !== first);
    // Only what a look uses: a lens blur's blades, the light of the light looks, the stripes' and the tape's own.
    const { id: _lid, ...leak } = l.effect === 'leak' && light ? light : { id: null };
    const { id: _fid, ...lens } = l.effect === 'flare' && flare ? flare : { id: null };
    return {
      ...l,
      ellipse: first ? { cx: first.cx, cy: first.cy, rx: first.rx, ry: first.ry, angle: first.angle } : null,
      ...(rest.length ? { shapes: rest.map(shapeJson) } : {}),
      ...(blades ? { blades } : {}),
      ...(l.effect === 'tape' ? { tapeKind } : {}),
      ...(ink ? { ink } : {}),
      ...(outline ? { outline } : {}),
      ...(l.effect === 'leak' ? { light: leak } : {}),
      ...(l.effect === 'flare' ? { flare: lens } : {}),
      strokes: l.strokes.map(({ id: _sid, ...s }) => ({ ...s, points: s.points.map(r5), ...(s.widths ? { widths: s.widths.map(r3) } : {}) })),
    };
  });
}
