import { filmLookById } from '../../engine/auto/looks/FilmLooks';
import { lookById, type Look } from '../../engine/auto/looks/Look';
import { isFullCrop, MAX_EXTEND, type CropRect } from '../../engine/develop/CropMath';
import { NO_ADJUSTMENTS, type Adjustments } from '../../engine/auto/looks/LookApplier';
import { developParams, type DevelopParams } from '../../engine/develop/DevelopParams';
import { decodeEdits, encodeEdits, EDITS_FORMAT, EDITS_VERSION } from '../../engine/develop/Edits';
import { parseFilmLeaks, type FilmLeak } from '../../engine/develop/FilmLeaks';
import { parseHealSpots, type HealSpot } from '../../engine/develop/HealSpots';
import { decodePresets, encodePresets, isLensPreset, NO_LENS_PRESET, type Preset } from '../../engine/develop/Presets';

/**
 * A photo's RawBoy Auto settings as kept in its XMP sidecar (rawboy:Auto, opt-in: RawBoy Browser's Edits in sidecars),
 * so the photo comes back to Auto as it was left. The analysis isn't kept: it is made again from the raw.
 */
export interface SavedAuto {
  mode: 'looks' | 'film';
  look: Look;
  filmLook: Look;
  strength: number;
  adjust: Adjustments;
  /** The preset itself (name, groups, values), so it doesn't depend on this browser's preset list. */
  preset: Preset | null;
  /** RawBoy edits (Back to Auto); stored as edits JSON against the global defaults, so no analysis is needed to read them. */
  edits: DevelopParams | null;
  /** The lens preset choice (see chosenLensPreset): null = by lens, NO_LENS_PRESET, or a picked preset's id. */
  lensChoice: string | null;
  /** The picked lens preset itself (kept with lensChoice = its id), as for preset; else null. */
  lensPreset: Preset | null;
  /** Added "As is" (AutoPhoto.plain): analysed again without the auto develop. */
  plain: boolean;
  /** Auto denoise given to a photo added "As is" (AutoPhoto.autoDenoise). */
  autoDenoise: boolean;
  /** Generated film leaks rolled in Auto on top of the look or preset. */
  filmLeaks?: readonly FilmLeak[];
  /** Healing brush strokes painted in Auto (those of RawBoy edits are in [edits]). */
  healSpots?: readonly HealSpot[];
}

export const AUTO_FORMAT = 'rawboy-auto';
export const AUTO_VERSION = 1;

export function encodeAuto(s: SavedAuto): string {
  const edits = s.edits ? JSON.parse(encodeEdits(s.edits, developParams()) ?? JSON.stringify({ format: EDITS_FORMAT, version: EDITS_VERSION, values: {} })) : null;
  const filmLeaks = s.filmLeaks ? s.filmLeaks.map(({ id: _id, ...l }) => l) : undefined;
  const healSpots = s.healSpots?.length ? s.healSpots.map(({ id: _id, ...h }) => h) : undefined;
  return JSON.stringify({
    format: AUTO_FORMAT, version: AUTO_VERSION, mode: s.mode, look: s.look.id, filmLook: s.filmLook.id, strength: s.strength,
    adjust: s.adjust, preset: s.preset ? JSON.parse(encodePresets([s.preset])) : null, edits,
    // By lens is the default and isn't kept: the photo's lens finds its preset again.
    plain: s.plain || undefined,
    autoDenoise: s.autoDenoise || undefined,
    filmLeaks,
    healSpots,
    lens: s.lensChoice === NO_LENS_PRESET ? NO_LENS_PRESET : s.lensChoice !== null && s.lensPreset ? JSON.parse(encodePresets([s.lensPreset])) : undefined,
  });
}

const num = (v: unknown, min: number, max: number, fallback: number) =>
  typeof v === 'number' && Number.isFinite(v) ? Math.min(max, Math.max(min, v)) : fallback;

/** A saved crop: four edges in 0..1 (or past it, up to MAX_EXTEND: a filled canvas) with something left between them, else none. */
function decodeCrop(v: unknown): CropRect | null {
  if (!v || typeof v !== 'object') return null;
  const c = v as Record<string, unknown>;
  const r = { left: num(c.left, -MAX_EXTEND, 1 + MAX_EXTEND, 0), top: num(c.top, -MAX_EXTEND, 1 + MAX_EXTEND, 0), right: num(c.right, -MAX_EXTEND, 1 + MAX_EXTEND, 1), bottom: num(c.bottom, -MAX_EXTEND, 1 + MAX_EXTEND, 1) };
  return r.right - r.left > 0.001 && r.bottom - r.top > 0.001 && !isFullCrop(r) ? r : null;
}

/** The settings in [text]; unknown or broken parts fall back to Auto's defaults. null when it isn't Auto's JSON. */
export function decodeAuto(text: string): SavedAuto | null {
  let o: Record<string, unknown>;
  try {
    o = JSON.parse(text);
  } catch {
    return null;
  }
  if (!o || typeof o !== 'object' || o.format !== AUTO_FORMAT) return null;
  const a = o.adjust && typeof o.adjust === 'object' ? (o.adjust as Record<string, unknown>) : {};
  const adjust = { ...NO_ADJUSTMENTS };
  for (const k of Object.keys(NO_ADJUSTMENTS) as (keyof Adjustments)[]) {
    if (k === 'crop') continue;
    adjust[k] = num(a[k], k === 'rotation' || k === 'retouch' || k === 'aiDenoise' ? 0 : k === 'straighten' ? -45 : -100, k === 'rotation' ? 3 : k === 'straighten' ? 45 : 100, 0);
  }
  adjust.rotation = Math.round(adjust.rotation);
  adjust.crop = decodeCrop(a.crop);
  let lensPreset: Preset | null = null;
  try {
    lensPreset = o.lens && typeof o.lens === 'object' ? decodePresets(JSON.stringify(o.lens)).find(isLensPreset) ?? null : null;
  } catch {
    // not a lens preset: by lens
  }
  let preset: Preset | null = null;
  try {
    preset = o.preset ? decodePresets(JSON.stringify(o.preset))[0] ?? null : null;
  } catch {
    // not a preset: the look develops it
  }
  const healSpots = parseHealSpots(o.healSpots);
  return {
    mode: o.mode === 'film' ? 'film' : 'looks',
    look: lookById(typeof o.look === 'string' ? o.look : ''),
    filmLook: filmLookById(typeof o.filmLook === 'string' ? o.filmLook : ''),
    strength: num(o.strength, 0, 100, 100),
    adjust,
    preset,
    edits: o.edits ? decodeEdits(JSON.stringify(o.edits), developParams()) : null,
    lensChoice: o.lens === NO_LENS_PRESET ? NO_LENS_PRESET : lensPreset?.id ?? null,
    lensPreset,
    plain: o.plain === true,
    autoDenoise: o.autoDenoise === true,
    ...(Array.isArray(o.filmLeaks) ? { filmLeaks: parseFilmLeaks(o.filmLeaks) } : {}),
    ...(healSpots.length ? { healSpots } : {}),
  };
}
