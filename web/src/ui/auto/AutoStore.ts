import { resetName, resetTo, type ResetTarget } from '../../engine/auto/AutoReset';
import { decodeForAnalysis, finishAnalysis, type Analysis, type DecodedForAnalysis } from '../../engine/auto/AutoAnalysis';
import { ALL_LOOKS, Looks, type Look } from '../../engine/auto/looks/Look';
import { isFullCrop, rotateCrop, type CropRect } from '../../engine/develop/CropMath';
import { DEFAULT_STRENGTH, NO_ADJUSTMENTS, applyEditsDevelop, developAuto, sameAdjustments, whiteBalanceAdjust, type Adjustments } from '../../engine/auto/looks/LookApplier';
import { ALL_FILM_LOOKS, FilmLooks } from '../../engine/auto/looks/FilmLooks';
import { suggestFilm, suggestLook } from '../../engine/auto/looks/LookSuggester';
import { NO_NOISE, autoDenoise, autoDevelop } from '../../engine/auto/analysis/AutoTone';
import type { DevelopParams } from '../../engine/develop/DevelopParams';
import { decodeEdits } from '../../engine/develop/Edits';
import { randomFilmRoll, type FilmLeak } from '../../engine/develop/FilmLeaks';
import { copiedEdits, copyEdits } from '../common/EditClipboard';
import { applyPreset, chosenLensPreset, decodePresets, hasBrush, isLensPreset, keepingLens, layerPreset, NO_LENS_PRESET, PRESET_GROUPS, putLensPreset, replacesLook, sameLensPreset, type Preset, type PresetGroup } from '../../engine/develop/Presets';
import { PresetStore } from '../pro/PresetStore';
import { exportImage } from '../../engine/export/Exporter';
import { EXTENSIONS, ExportSettingsStore, type ExportSettings } from '../../engine/export/ExportSettings';
import { blobImage, type NewImage } from '../../engine/export/ImageFile';
import { applyNameTemplate, DEFAULT_NAME_TEMPLATE, templateFileName } from '../../engine/export/NameTemplate';
import { FilmStocks, type FilmData } from '../../engine/film/FilmStocks';
import type { LutData } from '../../engine/lut/LutData';
import { FrameColors } from '../../engine/gl/DevelopRenderer';
import { ShaderParams } from '../../engine/gl/ShaderParams';
import { renderThumbnailWhenBack } from '../../engine/gl/ThumbnailRenderer';
import { LensTransform } from '../../engine/lens/LensTransform';
import { loadLutCached } from '../../engine/lut/LutRepository';
import { RawImage } from '../../engine/raw/RawImage';
import { analysisLanes, analysisWorker, rawWorker } from '../../engine/raw/RawWorker';
import { Lock } from '../../engine/util/Lock';
import type { SkinMask } from '../../engine/retouch/SkinMask';
import type { PreviewImage } from '../../engine/gl/PreviewImage';
import { MAX_HEAL_POINTS, MAX_HEAL_SPOTS, packHealStrokes, type HealSpot } from '../../engine/develop/HealSpots';
import { blemishesToHeal, brushLookup, censorLookup, editTexturesOf, healSpotsOf, PhotoSession, PREVIEW_MAX_DIMENSION, type Prepared } from '../../engine/session/PhotoSession';
import type { CensorLookup } from '../../engine/gl/CensorPass';
import type { CensorLayer } from '../../engine/develop/Censor';
import { hasModularRetouch, retouchMap, retouchWeightsOf } from '../../engine/retouch/PortraitRetouch';
import { maxLayerRetouch, type MaskLayer } from '../../engine/develop/Masks';
import { segmentSkin } from '../../engine/retouch/SkinSegmenter';
import type { BrushLookup } from '../../engine/gl/ShaderParams';
import { quickImageOf, thumbnailOf } from '../browser/Previews';
import { EditHistory } from '../common/EditHistory';
import type { BatchState } from '../common/BatchProgress';
import { exportInto, imageUrl, saveExports, savesToPhotos, type OutputFolder } from '../common/files';
import type { EditsSidecar } from '../../engine/browse/XmpSidecar';
import { findCaptureDate } from '../../engine/browse/CaptureDate';
import { isMemoryLow } from '../../engine/util/lowMemory';
import { compareNames, fileDate, saveSort, savedSort, sortPhotos, type PhotoSort } from '../../engine/auto/PhotoOrder';
import { decodeAuto, encodeAuto } from './AutoSidecar';
import { AnalysisCache } from './AnalysisCache';
import { PreviewCache } from './PreviewCache';
import { platform } from '../../platform/platform';
import { NeighbourPreloader } from './NeighbourPreload';

/** Where a photo is in the batch. */
export type PhotoStatus = 'queued' | 'analyzing' | 'ready' | 'failed' | 'exporting' | 'exported';

/** Which strip the Look tab shows: the LUT looks or film stocks rendered as negative + print (ALL_FILM_LOOKS). */
export type LookMode = 'looks' | 'film';

/** How photos are added: in a look mode, or "As is" (plain): no auto develop and no look, only what the user applies. */
export type ImportMode = LookMode | 'plain';

/** Metadata filter criteria for Auto's grid. */
export interface AutoFilter {
  camera: string | null;
  lens: string | null;
  isoMin: number | null;
  isoMax: number | null;
  focalMin: number | null;
  focalMax: number | null;
  date: string | null;
  /** Only photos with nothing applied (see isUnedited). */
  unedited: boolean;
}

export const NO_FILTER: AutoFilter = {
  camera: null,
  lens: null,
  isoMin: null,
  isoMax: null,
  focalMin: null,
  focalMax: null,
  date: null,
  unedited: false,
};

export const isFilterActive = (f: AutoFilter): boolean =>
  f.camera !== null || f.lens !== null || f.isoMin !== null || f.isoMax !== null || f.focalMin !== null || f.focalMax !== null || f.date !== null || f.unedited;

export function photoCamera(p: AutoPhoto): string | null {
  if (!p.analysis) return null;
  return p.analysis.camera?.trim() || 'Unknown camera';
}

export function photoLens(p: AutoPhoto): string | null {
  if (!p.analysis) return null;
  return p.analysis.lens?.lensName?.trim() || 'Unknown lens';
}

export function photoIso(p: AutoPhoto): number | null {
  if (!p.analysis) return null;
  const iso = p.analysis.stats?.iso;
  return iso != null && iso > 0 ? Math.round(iso) : null;
}

export function photoFocalLength(p: AutoPhoto): number | null {
  if (!p.analysis) return null;
  const fl = p.analysis.focalLength;
  return fl != null && Number.isFinite(fl) && fl > 0 ? Math.round(fl) : null;
}

export function photoDate(p: AutoPhoto): string | null {
  const d = p.date?.trim();
  return d ? d.slice(0, 10).replace(/:/g, '-') : null;
}

/**
 * True for a photo shown "As is" (AS_IS_NAME): added "As is" (plain, so no auto develop) with the Natural look and
 * nothing on top: no preset, no lens preset, no RawBoy edits and every slider at 0. Auto denoise, which raws added As is
 * start with, doesn't count. Photos added in
 * a look mode always have the auto develop, so they never count. Settings kept in a sidecar are restored into these
 * same fields, so a photo that comes back edited is not unedited.
 */
export function isUnedited(p: AutoPhoto): boolean {
  return p.plain && activeLook(p) === Looks.NATURAL && !p.preset && !p.lensPreset && !p.edits && !p.filmLeaks?.length && !p.healSpots?.length
    && sameAdjustments(p.adjust, NO_ADJUSTMENTS);
}

export function photoMatchesFilter(p: AutoPhoto, filter: AutoFilter): boolean {
  if (filter.unedited && !isUnedited(p)) return false;
  if (filter.camera !== null && photoCamera(p) !== filter.camera) return false;
  if (filter.lens !== null && photoLens(p) !== filter.lens) return false;
  const iso = photoIso(p);
  if (filter.isoMin !== null && (iso == null || iso < filter.isoMin)) return false;
  if (filter.isoMax !== null && (iso == null || iso > filter.isoMax)) return false;
  const focal = photoFocalLength(p);
  if (filter.focalMin !== null && (focal == null || focal < filter.focalMin)) return false;
  if (filter.focalMax !== null && (focal == null || focal > filter.focalMax)) return false;
  if (filter.date !== null && photoDate(p) !== filter.date) return false;
  return true;
}

export interface FilterOption<T> {
  value: T;
  label: string;
  count: number;
}

export interface AvailableFilters {
  cameras: FilterOption<string>[];
  lenses: FilterOption<string>[];
  isos: FilterOption<number>[];
  focalLengths: FilterOption<number>[];
  dates: FilterOption<string>[];
}

export function availableFilterOptions(photos: readonly AutoPhoto[]): AvailableFilters {
  const cameras = new Map<string, number>();
  const lenses = new Map<string, number>();
  const isos = new Map<number, number>();
  const focalLengths = new Map<number, number>();
  const dates = new Map<string, number>();

  for (const p of photos) {
    const c = photoCamera(p);
    if (c) cameras.set(c, (cameras.get(c) ?? 0) + 1);

    const l = photoLens(p);
    if (l) lenses.set(l, (lenses.get(l) ?? 0) + 1);

    const iso = photoIso(p);
    if (iso != null) isos.set(iso, (isos.get(iso) ?? 0) + 1);

    const fl = photoFocalLength(p);
    if (fl != null) focalLengths.set(fl, (focalLengths.get(fl) ?? 0) + 1);

    const d = photoDate(p);
    if (d) dates.set(d, (dates.get(d) ?? 0) + 1);
  }

  return {
    cameras: [...cameras.entries()].map(([value, count]) => ({ value, label: value, count })).sort((a, b) => compareNames(a.value, b.value)),
    lenses: [...lenses.entries()].map(([value, count]) => ({ value, label: value, count })).sort((a, b) => compareNames(a.value, b.value)),
    isos: [...isos.entries()].map(([value, count]) => ({ value, label: `ISO ${value}`, count })).sort((a, b) => a.value - b.value),
    focalLengths: [...focalLengths.entries()].map(([value, count]) => ({ value, label: `${value} mm`, count })).sort((a, b) => a.value - b.value),
    dates: [...dates.entries()].map(([value, count]) => ({ value, label: value, count })).sort((a, b) => a.value.localeCompare(b.value)),
  };
}

/**
 * One photo of the batch (port of AutoPhoto). Only small whole-image copies are kept; the full-resolution raw is
 * decoded again for the detail view and for export.
 */
export interface AutoPhoto {
  id: string;
  file: File;
  name: string;
  /** When it was shot, else the file's date, as an EXIF date (CaptureDate); null if unknown. Orders the batch. */
  date: string | null;
  status: PhotoStatus;
  error: string | null;
  analysis: Analysis | null;
  look: Look;
  suggested: Look;
  /** The look applied: [look] in Looks mode, [filmLook] in Film mode; each mode keeps its own pick. */
  mode: LookMode;
  filmLook: Look;
  suggestedFilm: Look;
  strength: number;
  adjust: Adjustments;
  /** A RawBoy preset developing the photo in place of its look (see applyPresetDevelop), or null. */
  preset: Preset | null;
  /**
   * The develop the photo came back with from the RawBoy tab ("Back to Auto"), in place of its look or preset, with the
   * adjustments on top (see applyEditsDevelop); null = none. The look and preset stay for when it's removed.
   */
  edits: DevelopParams | null;
  /** Which lens preset the photo gets (see chosenLensPreset): null = by its lens, else a pick. */
  lensChoice: string | null;
  /** The lens preset lensChoice gives, on top of the look or preset; null = none. */
  lensPreset: Preset | null;
  /** True once "Apply to all" gave the photo its looks: its analysis then keeps them instead of the suggestions. */
  looksApplied: boolean;
  /** Object URL of the grid thumbnail. */
  thumbnail: string | null;
  /** Where the photo's Auto settings are kept (sent from RawBoy Browser with Edits in sidecars on), else null. */
  sidecar: EditsSidecar | null;
  /**
   * Added "As is": its analysis skips the auto develop (and the skin and noise measurements behind it), so the photo
   * starts as the file itself, Natural with nothing added; a preset, look or slider is all it gets.
   */
  plain: boolean;
  /**
   * "Auto denoise" was pressed on a photo added "As is": its analysis has no auto develop, so it gets the denoise,
   * colour denoise and sharpening of the auto develop's noise settings (autoNoiseOf) under its look or preset. Ignored for other photos.
   */
  autoDenoise: boolean;
  /** Generated film leaks rolled directly in Auto (on top of the look or preset). */
  filmLeaks?: readonly FilmLeak[];
  /**
   * Healing brush strokes painted in Auto. They belong to this photo's content: they stay whatever look or preset develops
   * it, and are never copied to another. With RawBoy edits the strokes are in [edits] instead (see healSpotsIn).
   */
  healSpots?: readonly HealSpot[];
}

/** A photo's edits, as Undo and Redo bring them back. */
type Develop = Pick<AutoPhoto, 'look' | 'mode' | 'filmLook' | 'strength' | 'adjust' | 'preset' | 'edits' | 'looksApplied' | 'autoDenoise' | 'filmLeaks' | 'healSpots'>;

const developOf = ({ look, mode, filmLook, strength, adjust, preset, edits, looksApplied, autoDenoise, filmLeaks, healSpots }: AutoPhoto): Develop =>
  ({ look, mode, filmLook, strength, adjust, preset, edits, looksApplied, autoDenoise, filmLeaks, healSpots });

/**
 * [p] with the look (or preset), strength, warmth, tint, contrast, luma contrast, saturation and grain of [source] ("Apply to all", "Copy previous");
 * brightness, denoise and rotation stay (they follow this photo's exposure, noise and framing). RawBoy edits aren't
 * copied (they hold the source's crop and masks); [p]'s own are replaced by the look.
 */
function withLookOf(p: AutoPhoto, source: AutoPhoto): AutoPhoto {
  const { warmth, tint, contrast, lumaContrast, saturation, grain, retouch } = source.adjust;
  return {
    ...p, look: source.look, mode: source.mode, filmLook: source.filmLook, strength: source.strength, preset: source.preset,
    edits: null, looksApplied: true,
    adjust: { ...p.adjust, warmth, tint, contrast, lumaContrast, saturation, grain, retouch },
  };
}

/**
 * [p] given [preset]: one with the Light group (replacesLook) develops it in place of its look and RawBoy edits,
 * except when those edits hold brush work (healing brush or mask brush), which stays and takes only the preset's
 * groups; any other preset changes only its own groups, in the RawBoy edits, the preset or on top of the look the
 * photo has, and leaves the rest as it was. [layered] is what the photo's preset becomes when it has one (layerPreset
 * by default).
 */
export function withPreset(p: AutoPhoto, preset: Preset, layered: (under: Preset) => Preset = (under) => layerPreset(under, preset)): AutoPhoto {
  if (p.edits && (!replacesLook(preset) || hasBrush(p.edits))) return { ...p, edits: applyPreset(preset, p.edits) };
  if (replacesLook(preset)) return { ...p, preset, edits: null };
  return { ...p, preset: p.preset ? layered(p.preset) : preset };
}

/** The fields of a preset's Denoise & sharpening group, which "Auto denoise all" gives back to each photo's auto develop. */
const DENOISE_FIELDS = PRESET_GROUPS.find((g) => g.key === 'denoise')!.fields;

/**
 * Denoise, Color denoise and sharpening of the auto develop for analysis [a]: measured on the photo (its noise, ISO and
 * exposure). A photo added "As is" has no auto develop: its values are worked out here from the noise measured at import
 * (the ISO table's when it wasn't measured, e.g. analyses cached before it was).
 */
export function autoNoiseOf(a: Analysis, plain: boolean): Pick<DevelopParams, 'denoise' | 'colorDenoise' | 'sharpening'> {
  const auto = plain ? autoDevelop(a.stats, a.defaults, 1, a.cameraMetered, a.noise) : a.autoBase;
  return { denoise: auto.denoise, colorDenoise: auto.colorDenoise, sharpening: auto.sharpening };
}

/**
 * Denoise, Color denoise and sharpening "Auto denoise all" gives RawBoy edits: the measured noise at the edits' own
 * exposure and Shadows (as Android's withAutoNoise), sharpening from the auto develop.
 */
function editsNoiseOf(a: Analysis, plain: boolean, edits: DevelopParams): Pick<DevelopParams, 'denoise' | 'colorDenoise' | 'sharpening'> {
  const auto = autoNoiseOf(a, plain);
  const noise = a.noise ?? NO_NOISE;
  const iso = a.stats.iso ?? 0;
  // Nothing to work from (no measurement, no ISO): the auto develop's values, as LookApplier's denoiseBase keeps them.
  if (noise.luma <= 0 && iso <= 0) return auto;
  const [denoise, colorDenoise] = autoDenoise(noise, iso, edits.exposure, edits.shadows, a.defaults.displaySource);
  return { denoise, colorDenoise, sharpening: auto.sharpening };
}

/** [preset] without its Denoise & sharpening group (null when nothing else is left); [preset] itself when it has none. */
export function withoutDenoise(preset: Preset): Preset | null {
  if (!preset.groups.includes('denoise')) return preset;
  const groups = preset.groups.filter((g) => g !== 'denoise');
  if (groups.length === 0) return null;
  const values = { ...preset.values };
  for (const f of DENOISE_FIELDS) delete values[f];
  return { ...preset, groups, values };
}

export const activeLook = (p: AutoPhoto): Look => (p.mode === 'film' ? p.filmLook : p.look);

/** Label of RawBoy edits (AutoPhoto.edits) in place of a look. */
export const EDITS_NAME = 'RawBoy edits';

/** Label of a photo added "As is" while nothing is applied to it. */
export const AS_IS_NAME = 'As is';

/**
 * What develops the photo, for labels: RawBoy edits, the preset's name, else the active look's ("As is" for a plain
 * photo's Natural), with a partial preset's name after the look's (alone on a plain photo).
 */
export function lookName(p: AutoPhoto): string {
  if (p.edits) return EDITS_NAME;
  if (p.preset && replacesLook(p.preset)) return p.preset.name;
  const asIs = p.plain && activeLook(p) === Looks.NATURAL;
  if (p.preset) return asIs ? p.preset.name : `${activeLook(p).name} + ${p.preset.name}`;
  return asIs ? AS_IS_NAME : activeLook(p).name;
}

/** The develop settings for the current look (or preset) and controls (null until analysed). */
export function paramsOf(p: AutoPhoto): DevelopParams | null {
  const a = p.analysis;
  if (!a) return null;
  // Edits read back from a sidecar don't know the photo is display-referred; the analysis does.
  if (p.edits) return applyEditsDevelop({ ...p.edits, displaySource: a.defaults.displaySource }, p.adjust);
  const useAutoNoise = !p.plain || p.autoDenoise;
  const developed = developAuto(
    autoBaseOf(p, a), activeLook(p), p.strength, p.adjust, a.stats.hasFace, p.preset, p.lensPreset,
    useAutoNoise ? a.noise : NO_NOISE, useAutoNoise ? a.stats.iso : 0,
  );
  // p.filmLeaks set (even empty: leaks cleared on top of a preset that has some) wins over the preset's.
  return p.filmLeaks || p.healSpots
    ? { ...developed, ...(p.filmLeaks && { filmLeaks: p.filmLeaks }), ...(p.healSpots && { healSpots: p.healSpots }) }
    : developed;
}

/** [p]'s healing brush strokes: those in its RawBoy edits when it has them, else the ones painted in Auto. */
export const healSpotsIn = (p: AutoPhoto): readonly HealSpot[] => (p.edits ? p.edits.healSpots : p.healSpots ?? []);

function withHealSpots(p: AutoPhoto, healSpots: readonly HealSpot[]): AutoPhoto {
  if (p.edits) return { ...p, edits: { ...p.edits, healSpots } };
  return { ...p, healSpots: healSpots.length ? healSpots : undefined };
}

/** True when [p] has any generated film leaks (rolled in Auto, in its RawBoy edits, or from a preset). */
export function hasFilmLeak(p: AutoPhoto): boolean {
  if (p.edits) return p.edits.filmLeaks.length > 0;
  if (p.filmLeaks) return p.filmLeaks.length > 0;
  const presetLeaks = p.preset?.values.filmLeaks;
  return Array.isArray(presetLeaks) && presetLeaks.length > 0;
}

/**
 * The lens name a by-lens preset is matched on. A photo added "As is" that isn't a raw (JPEG, HEIC, PNG, TIFF: already
 * corrected by whatever made it) is never matched automatically, so importing it changes nothing; a preset picked by
 * hand still applies.
 */
export function matchLensName(p: AutoPhoto, a: Analysis): string {
  return p.plain && a.defaults.displaySource ? '' : a.lens.lensName;
}

/** The auto develop under [p]'s look or preset: [a]'s, with the ISO table's denoise on a plain photo given Auto denoise. */
function autoBaseOf(p: AutoPhoto, a: Analysis): DevelopParams {
  return p.plain && p.autoDenoise ? { ...a.autoBase, ...autoNoiseOf(a, true) } : a.autoBase;
}

/** Progress of "Export all". */
export interface BatchExport extends BatchState {
  failed: number;
  /**
   * "Export all": the photos not yet done, the one being exported included. The grid shows them desaturated, so the
   * batch can be followed as each turns to colour once saved.
   */
  waiting?: ReadonlySet<string>;
}

export const SETTINGS: ExportSettings = { format: 'jpeg', jpegQuality: 92, tiffBits: 16, maxLongSide: null, filmScan: false };
/** Export sizes offered (long side in pixels; null = full resolution). */
export const EXPORT_SIZES: (number | null)[] = [null, 5600, 4096, 2048, 1080];
const EXPORT_KEY = 'rawboy.auto.export';
const NAME_TEMPLATE_KEY = 'rawboy.auto.nameTemplate';
const GRID_THUMBNAIL = 512;
const LOOK_THUMBNAIL = 192;

export interface AutoState {
  photos: AutoPhoto[];
  filter: AutoFilter;
  export: BatchExport | null;
  message: string | null;
  /** Photo shown in the detail view, or null for the grid. */
  selected: string | null;
  /** Id of the photo [session] holds, once it has loaded. */
  sessionReady: string | null;
  /** The selected photo's cached preview while [session] is still decoding it (see PreviewCache). */
  cachedPreview: { id: string; image: PreviewImage } | null;
  /** The mode photos are added in, chosen in the grid before importing (remembered in this browser). */
  importMode: ImportMode;
  /** How the batch is ordered: by shoot date (the default) or file name (remembered in this browser). */
  sort: PhotoSort;
  /** Format, JPEG quality, TIFF bit depth and size of exports, chosen in the grid (remembered in this browser). */
  exportSettings: ExportSettings;
  /** Template of the exported files' names (see NameTemplate), remembered in this browser. */
  nameTemplate: string;
  /** The RawBoy preset applied to the whole batch, which photos added later get too; null = looks. */
  preset: Preset | null;
  /**
   * Lens presets from the RawBoy tab (isLensPreset): each photo taken with a preset's lens gets its lens corrections on
   * top of its look or preset.
   */
  lensPresets: Preset[];
  /** The lens preset choice for the whole batch, which photos added later get too (null = by lens). */
  lensChoice: string | null;
  /** Frame colour around the photo in the detail view (index into FrameColors, remembered in this browser). */
  frameColor: number;
  /** A waiting photo clicked in the grid: analysed next, ahead of the rest, then opened (null: none). */
  opening: string | null;
}

const IMPORT_MODE_KEY = 'rawboy.auto.importMode';
const SORT_KEY = 'rawboy.auto.sort';
const FRAME_KEY = 'rawboy.auto.frame';

/** Auto's own export choice, apart from RawBoy's; defaults are SETTINGS' (JPEG 92, 16-bit TIFF, full size). */
function savedExportSettings(): ExportSettings {
  const s = ExportSettingsStore.load(EXPORT_KEY);
  return { ...s, maxLongSide: s.maxLongSide };
}

function savedNameTemplate(): string {
  try {
    return localStorage.getItem(NAME_TEMPLATE_KEY) || DEFAULT_NAME_TEMPLATE;
  } catch {
    return DEFAULT_NAME_TEMPLATE;
  }
}

function savedFrame(): number {
  try {
    const i = Number(localStorage.getItem(FRAME_KEY));
    return Number.isInteger(i) && i >= 0 && i < FrameColors.length ? i : 0;
  } catch {
    return 0;
  }
}

function savedImportMode(): ImportMode {
  try {
    const mode = localStorage.getItem(IMPORT_MODE_KEY);
    return mode === 'film' || mode === 'plain' ? mode : 'looks';
  } catch {
    return 'looks';
  }
}

/** Files with the same name, size and date are the same photo. */
const fileKey = (f: File) => `${f.name}|${f.size}|${f.lastModified}`;

/** The same photo in the batch: the same file, in the same folder where that is known (a copy elsewhere has edits of its own). */
const photoKey = (f: File) => `${fileKey(f)}|${platform().folderOf?.(f)?.path.toLowerCase() ?? ''}`;

/** RawBoy Auto's batch, look and export logic (port of AutoViewModel.kt). */
export class AutoStore {
  private _state: AutoState = { photos: [], filter: NO_FILTER, export: null, message: null, selected: null, sessionReady: null, cachedPreview: null, importMode: savedImportMode(), sort: savedSort(SORT_KEY),
    exportSettings: savedExportSettings(), nameTemplate: savedNameTemplate(), preset: null, lensPresets: PresetStore.load().filter(isLensPreset), lensChoice: null, frameColor: savedFrame(),
    opening: null };
  /**
   * Keeps lens presets opened from a file with the RawBoy tab's presets (set by the page; null: in this browser's
   * preset store directly); the RawBoy tab then hands the new list back through setLensPresets.
   */
  saveLensPresets: ((presets: Preset[]) => void) | null = null;
  /** Deletes a lens preset from the RawBoy tab's presets (set by the page; null: from this browser's preset store). */
  deleteLensPreset: ((id: string) => void) | null = null;
  /** Finds the sidecars of photos added without one, in their order (the Windows app, which keeps every photo's settings). */
  findSidecars: ((files: File[]) => Promise<(EditsSidecar | null)[]>) | null = null;
  private readonly listeners = new Set<() => void>();
  /** The detail view's photo, decoded at full resolution (preview, 100% view, single export). */
  readonly session = new PhotoSession((m) => this.update({ message: m }));
  private readonly decodeLock = new Lock();
  /** Each analysed photo's detail preview, so a photo shows at once while [session] decodes it. */
  private readonly previews = new PreviewCache();
  /**
   * The next three and previous two photos' previews read back from [previews] ahead of time, with their LUT / film
   * stock warmed, so stepping to them shows at once. Starts only while the open photo has nothing pending, one photo
   * at a time and yielding to the browser between them; dropped again outside the window.
   */
  private readonly neighbours = new NeighbourPreloader<PreviewImage>(
    async (id) => {
      const image = await this.previews.get(id);
      const params = this.photo(id) && paramsOf(this.photo(id)!);
      if (params?.lut) await loadLutCached(params.lut).catch(() => null);
      if (params?.film) await FilmStocks.load(params.film).catch(() => null);
      return image;
    },
    () => this.whenIdle(),
  );
  /** Each analysed photo's small copies and skin mask, kept across visits. */
  private readonly analyses = new AnalysisCache();
  /** The open photo's full-resolution image was freed for the RawBoy tab ([editInRawBoy]); [resume] decodes it again. */
  private released = false;
  /** The detail preview's frame width in device pixels. */
  private frameWidth = 0;
  private analyzing = false;
  private nextId = 1;
  private readonly thumbTimers = new Map<string, number>();
  /** Painted masks of RawBoy edits on the analysis's base, by the edits' mask list (see smallShader). */
  private readonly brushes = new WeakMap<readonly MaskLayer[], BrushLookup>();
  private readonly censors = new WeakMap<readonly CensorLayer[], CensorLookup>();
  /** Each photo's edits, for Undo and Redo in the photo view. */
  private readonly histories = new Map<string, EditHistory<Develop>>();
  /** Settings read back from photos' sidecars; analysis waits for them, so it keeps their looks. */
  private restoring: Promise<unknown> = Promise.resolve();
  private readonly saveTimers = new Map<string, number>();
  /** What each photo's sidecar was last given, so unchanged settings aren't written again. */
  private readonly saved = new Map<string, string>();
  /** RawBoy edits (`rawboy:Develop`) of photos sent from Browser As is (`sidecarOnly`), decoded once analysed. */
  private readonly pendingSidecarEdits = new Map<string, string>();
  /** Grid thumbnails from the files' own previews, made one at a time while photos wait for their analysis. */
  private quickThumbs: Promise<unknown> = Promise.resolve();
  /** Look-strip thumbnails: the latest per photo and look, with the adjustments it was rendered at. */
  private readonly lookThumbs = new Map<string, { adjust: Adjustments; lensPreset: Preset | null; url: string }>();

  get state() {
    return this._state;
  }

  /** True while a batch export runs or photos are still being analysed: leaving the page would lose that work. */
  get leaveWarning() {
    const { export: batch, photos, opening } = this._state;
    return batch != null || opening != null || photos.some((p) => p.status === 'analyzing' || p.status === 'queued' || p.status === 'exporting');
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  private update(patch: Partial<AutoState>) {
    this._state = { ...this._state, ...patch };
    for (const l of this.listeners) l();
  }

  private photo(id: string) {
    return this._state.photos.find((p) => p.id === id);
  }

  private updatePhoto(id: string, change: (p: AutoPhoto) => AutoPhoto) {
    this.update({ photos: this._state.photos.map((p) => (p.id === id ? change(p) : p)) });
  }

  consumeMessage() {
    this.update({ message: null });
  }

  showMessage(message: string) {
    this.update({ message });
  }

  /**
   * Adds photos; files already listed (same name, size and date, in the same folder) are skipped. Returns how many were added. [sidecars]
   * (same order as [files]; RawBoy Browser's): photos come back with the Auto settings kept there, and keep them there.
   * [importMode]: how they're added (RawBoy Browser's Send to Auto asks), else the batch's Import as.
   * [sidecarOnly] (RawBoy Browser's Send to Auto › As is): only what their sidecars hold (`rawboy:Auto`, else
   * `rawboy:Develop` once analysed), no measured denoise, batch preset or lens preset added.
   */
  add(files: File[], sidecars: readonly (EditsSidecar | null)[] = [], importMode: ImportMode = this._state.importMode, sidecarOnly = false): number {
    const known = new Set(this._state.photos.map((p) => photoKey(p.file)));
    const fresh: AutoPhoto[] = [];
    const effectiveMode: ImportMode = sidecarOnly ? 'plain' : importMode;
    const plain = effectiveMode === 'plain';
    const mode: LookMode = plain ? 'looks' : effectiveMode;
    const preset = sidecarOnly ? null : this._state.preset;
    const lensChoice = sidecarOnly ? NO_LENS_PRESET : this._state.lensChoice;
    for (const [i, file] of files.entries()) {
      if (known.has(photoKey(file))) continue;
      known.add(photoKey(file));
      fresh.push({ sidecar: sidecars[i] ?? null,
        id: String(this.nextId++), file, name: file.name, date: fileDate(file.lastModified), status: 'queued', error: null, analysis: null,
        look: Looks.NATURAL, suggested: Looks.NATURAL, mode, plain, filmLook: FilmLooks.PORTRA_400,
        suggestedFilm: FilmLooks.PORTRA_400, strength: DEFAULT_STRENGTH, adjust: NO_ADJUSTMENTS, preset, edits: null,
        // "As is": the file as it is; a raw gets its measured denoise (Auto denoise), a finished file nothing.
        // From Browser As is (sidecarOnly) it gets nothing at all.
        lensChoice, lensPreset: null, looksApplied: false, autoDenoise: plain && !sidecarOnly && isRawName(file.name),
        thumbnail: null,
      });
    }
    if (!fresh.length) return 0;
    // "As is" is for finished files: no note that they aren't raws.
    const note = plain ? null : nonRawNote(fresh.map((p) => p.name));
    this.update({ photos: sortPhotos([...this._state.photos, ...fresh], this._state.sort), ...(note ? { message: note } : {}) });
    void this.readDates(fresh);
    for (const p of fresh) this.quickThumbs = this.quickThumbs.then(() => this.quickThumbnail(p.id)).catch(() => undefined);
    const restore = this.sidecarsOf(fresh).then((found) => Promise.all(found.map(([id, sidecar]) => this.restoreSaved(id, sidecar, sidecarOnly))));
    this.restoring = Promise.all([this.restoring, restore]);
    void this.processQueue();
    return fresh.length;
  }

  /**
   * Gives [photos] their capture dates (they start with their files' dates) and reorders the batch once for all of
   * them, so a big import moves at most once.
   */
  private async readDates(photos: AutoPhoto[]) {
    const dates = new Map<string, string>();
    for (const p of photos) {
      const date = await findCaptureDate(p.file);
      if (date && date !== p.date) dates.set(p.id, date);
    }
    if (!dates.size) return;
    const photosNow = this._state.photos.map((p) => (dates.has(p.id) ? { ...p, date: dates.get(p.id)! } : p));
    this.update({ photos: sortPhotos(photosNow, this._state.sort) });
  }

  /** Orders the batch by [sort] from now on (remembered in this browser). */
  setSort(sort: PhotoSort) {
    saveSort(SORT_KEY, sort);
    this.update({ sort, photos: sortPhotos(this._state.photos, sort) });
  }

  /** Photos passing the active metadata filter, in batch order. */
  get shown(): AutoPhoto[] {
    const { photos, filter } = this._state;
    if (!isFilterActive(filter)) return photos;
    return photos.filter((p) => photoMatchesFilter(p, filter));
  }

  /** Updates the active metadata filter in the grid. */
  setFilter(filter: Partial<AutoFilter> & { iso?: number | null; focal?: number | null }) {
    const next: AutoFilter = { ...this._state.filter };
    if ('iso' in filter) {
      next.isoMin = filter.iso ?? null;
      next.isoMax = filter.iso ?? null;
    }
    if ('focal' in filter) {
      next.focalMin = filter.focal ?? null;
      next.focalMax = filter.focal ?? null;
    }
    if ('camera' in filter) next.camera = filter.camera ?? null;
    if ('lens' in filter) next.lens = filter.lens ?? null;
    if ('date' in filter) next.date = filter.date ?? null;
    if ('unedited' in filter) next.unedited = filter.unedited === true;
    if ('isoMin' in filter) {
      next.isoMin = filter.isoMin ?? null;
      if (next.isoMin !== null && next.isoMax !== null && next.isoMin > next.isoMax && !('isoMax' in filter)) {
        next.isoMax = null;
      }
    }
    if ('isoMax' in filter) {
      next.isoMax = filter.isoMax ?? null;
      if (next.isoMax !== null && next.isoMin !== null && next.isoMax < next.isoMin && !('isoMin' in filter)) {
        next.isoMin = null;
      }
    }
    if ('focalMin' in filter) {
      next.focalMin = filter.focalMin ?? null;
      if (next.focalMin !== null && next.focalMax !== null && next.focalMin > next.focalMax && !('focalMax' in filter)) {
        next.focalMax = null;
      }
    }
    if ('focalMax' in filter) {
      next.focalMax = filter.focalMax ?? null;
      if (next.focalMax !== null && next.focalMin !== null && next.focalMax < next.focalMin && !('focalMin' in filter)) {
        next.focalMin = null;
      }
    }
    this.update({ filter: next });
  }

  /** Resets the metadata filter back to all photos. */
  clearFilter() {
    this.update({ filter: NO_FILTER });
  }

  /** The sidecars of the just added [photos], by photo; those that came without one get theirs from [findSidecars]. */
  private async sidecarsOf(photos: AutoPhoto[]): Promise<[string, EditsSidecar][]> {
    const without = photos.filter((p) => !p.sidecar);
    if (this.findSidecars && without.length) {
      const found = await this.findSidecars(without.map((p) => p.file)).catch(() => []);
      for (const [i, { id }] of without.entries()) if (found[i]) this.updatePhoto(id, (p) => ({ ...p, sidecar: found[i] }));
    }
    return photos.flatMap(({ id }) => {
      const sidecar = this.photo(id)?.sidecar;
      return sidecar ? [[id, sidecar] as [string, EditsSidecar]] : [];
    });
  }

  /** Gives photo [id] the settings kept in its sidecar, if any (they count as given, so analysis keeps the look). */
  private async restoreSaved(id: string, sidecar: EditsSidecar, sidecarOnly = false) {
    let text: string | null = null;
    try {
      text = await sidecar.read('Auto');
    } catch {
      return; // unreadable: starts as a new photo, and the first change rewrites it
    }
    if (this.histories.has(id)) return this.scheduleSave(id); // changed before its sidecar was found: that is newer
    const saved = text != null ? decodeAuto(text) : null;
    if (!saved) {
      if (!sidecarOnly) return;
      let develop: string | null = null;
      try {
        develop = await sidecar.read('Develop');
      } catch {
        return;
      }
      if (develop == null || !this.photo(id)) return;
      this.pendingSidecarEdits.set(id, develop);
      this.updatePhoto(id, (p) => ({ ...p, looksApplied: true }));
      return;
    }
    if (!this.photo(id)) return;
    this.saved.set(id, text!);
    // A picked lens preset is found in this browser's lens presets (by lens, or name for manual lenses), else kept there.
    let lens = saved.lensPreset ? sameLensPreset(this._state.lensPresets, saved.lensPreset) : null;
    if (saved.lensPreset && !lens) {
      this.keepLensPresets([saved.lensPreset]);
      lens = sameLensPreset(this._state.lensPresets, saved.lensPreset);
    }
    const lensChoice = saved.lensChoice === NO_LENS_PRESET ? NO_LENS_PRESET : lens?.id ?? null;
    this.updatePhoto(id, (p) => ({ ...p, ...saved, lensChoice, lensPreset: lens, looksApplied: true }));
    this.refreshThumbnail(id, true);
  }

  /**
   * Shows photo [id] in the grid at once from the file's own preview (as RawBoy Browser does: a JPEG as it is, a raw's
   * embedded JPEG), until its analysis renders the develop; nothing when the file has none or it was rendered already.
   */
  private async quickThumbnail(id: string) {
    const p = this.photo(id);
    if (!p || p.thumbnail || p.analysis) return;
    const image = await quickImageOf(p.file);
    if (!image || this.photo(id)?.thumbnail) return;
    const url = URL.createObjectURL(await thumbnailOf(image, GRID_THUMBNAIL));
    const now = this.photo(id);
    if (!now || now.thumbnail) return URL.revokeObjectURL(url);
    this.updatePhoto(id, (q) => ({ ...q, thumbnail: url }));
  }

  /** Keeps photo [id]'s settings in its sidecar once they rest for a moment (a slider drag is one write). */
  private scheduleSave(id: string) {
    if (!this.photo(id)?.sidecar) return;
    clearTimeout(this.saveTimers.get(id));
    this.saveTimers.set(id, window.setTimeout(() => void this.saveSidecar(id), 800));
  }

  private async saveSidecar(id: string) {
    clearTimeout(this.saveTimers.get(id));
    this.saveTimers.delete(id);
    const p = this.photo(id);
    if (!p?.sidecar) return;
    const text = encodeAuto(p);
    if (this.saved.get(id) === text) return;
    this.saved.set(id, text);
    try {
      await p.sidecar.write(text, 'Auto');
    } catch (e) {
      this.saved.delete(id);
      this.update({ message: `Couldn't save ${p.name}'s settings to ${p.sidecar.name}: ${e instanceof Error ? e.message : String(e)}` });
    }
  }

  /** Writes settings waiting for sidecars now. */
  async flushSidecars() {
    await Promise.all([...this.saveTimers.keys()].map((id) => this.saveSidecar(id)));
  }

  setViewSize(width: number, height: number, frame: number) {
    this.frameWidth = frame;
    this.session.setViewSize(width, height, frame);
  }

  toggleZoom = (x: number, y: number) => this.session.toggleZoom(x, y, this.frameWidth);
  zoomBy = (x: number, y: number, factor: number) => this.session.zoomBy(x, y, factor, this.frameWidth);

  /** Single click in the detail preview: outside the photo (fit view) cycles the frame colour, as in RawBoy. Remembered. */
  onPreviewClick(x: number, y: number) {
    if (this.session.state.zoomCenter || !this.session.hasImage) return;
    if (this.session.fitToImage(x, y, this.frameWidth)) return;
    const next = (this._state.frameColor + 1) % FrameColors.length;
    try {
      localStorage.setItem(FRAME_KEY, String(next));
    } catch {
      // not remembered
    }
    this.update({ frameColor: next });
  }

  /** Mode for photos added from now on; photos already in the batch keep theirs. */
  setImportMode(importMode: ImportMode) {
    this.update({ importMode });
    try {
      localStorage.setItem(IMPORT_MODE_KEY, importMode);
    } catch {
      // not remembered (private window, blocked storage)
    }
  }

  /**
   * Develops every photo, and those added later, with [preset] in place of its look: all the preset holds, lens
   * corrections included, on top of each photo's auto develop. Each photo keeps its look for when the preset is removed.
   * A preset without the Light group changes only its own groups on every photo (see withPreset), and joins the batch
   * preset for photos added later.
   */
  applyPresetToAll(preset: Preset) {
    if (isLensPreset(preset)) return this.addLensPresets([preset]);
    if (this._state.export) return;
    const before = this._state.preset;
    const batch = before && !replacesLook(preset) ? layerPreset(before, preset) : preset;
    this.update({ preset: batch });
    // Photos with the batch preset keep sharing it (removePreset finds them by it).
    for (const p of this._state.photos) this.changeDevelop(p.id, (q) => withPreset(q, preset, (under) => (under === before ? batch : layerPreset(under, preset))), true);
    this.update({ message: `${preset.name} applied to all photos` });
  }

  /**
   * Develops only the photos in [ids] (the grid's selection, e.g. one scene) with [preset], so one batch can hold a
   * preset per scene. The batch preset, which photos added later get, stays as it is. A preset without the Light group
   * changes only its own groups (see withPreset).
   */
  applyPresetTo(preset: Preset, ids: ReadonlySet<string>) {
    if (isLensPreset(preset)) return this.addLensPresets([preset]);
    if (this._state.export) return;
    const photos = this._state.photos.filter((p) => ids.has(p.id));
    for (const p of photos) this.changeDevelop(p.id, (q) => withPreset(q, preset), true);
    this.update({ message: `${preset.name} applied to ${photos.length === 1 ? '1 photo' : `${photos.length} photos`}` });
  }

  /**
   * Cmd/Ctrl+C: keeps photo [id]'s develop (look, preset or RawBoy edits, with its sliders) as [groups] of edits (the
   * preset defaults when null) for pasteEdits, here or in Pro. Crop and rotation never.
   */
  copyEdits(id: string | null, groups: readonly PresetGroup[] | null = null) {
    const p = id ? this.photo(id) : undefined;
    if (!id) {
      this.update({ message: 'Select one photo to copy its edits' });
      return;
    }
    const params = p && paramsOf(p);
    if (!p || !params) {
      this.update({ message: 'Wait until the photo is analysed to copy its edits' });
      return;
    }
    const copied = copyEdits(params, groups ?? undefined);
    this.update({ message: copied ? `Copied ${copied.groups.length === 1 ? '1 group' : `${copied.groups.length} groups`} of edits from ${p.name}` : 'Nothing to copy: no group chosen' });
  }

  /**
   * Cmd/Ctrl+V: gives the photos in [ids] (the opened photo, or the grid's selection) the copied edits like a preset of
   * those groups (see withPreset), one undo step each. Not while exporting.
   */
  pasteEdits(ids: ReadonlySet<string>) {
    const preset = copiedEdits();
    if (!preset) {
      this.update({ message: 'Nothing copied yet: press Cmd/Ctrl+C on a photo first' });
      return;
    }
    if (ids.size === 0) {
      this.update({ message: 'Select photos to paste the copied edits onto' });
      return;
    }
    this.applyPresetTo(preset, ids);
    if (!isLensPreset(preset) && !this._state.export) this.update({ message: `Pasted edits onto ${ids.size === 1 ? '1 photo' : `${ids.size} photos`}` });
  }

  /**
   * Takes the batch preset off the photos it develops (and photos added later): each goes back to its look. Photos
   * given another preset on a selection keep theirs.
   */
  removePreset() {
    const batch = this._state.preset;
    if (this._state.export || !batch) return;
    this.update({ preset: null });
    for (const p of this._state.photos) if (p.preset === batch) this.changeDevelop(p.id, (q) => ({ ...q, preset: null }), true);
  }

  /**
   * Keeps lens presets (opened from a file) in place of those for the same lenses; photos taken with those lenses get
   * their lens corrections on top of their look or preset, here and in the RawBoy tab's presets.
   */
  addLensPresets(presets: readonly Preset[]) {
    this.keepLensPresets(presets);
    const name = presets.length === 1 ? `Lens preset ${presets[0].name}` : `${presets.length} lens presets`;
    if (presets.every((p) => !p.lens?.trim())) {
      this.update({ message: `${name} saved: pick ${presets.length === 1 ? 'it' : 'them'} under Lens presets` });
      return;
    }
    const lenses = new Set(presets.flatMap((p) => (p.lens?.trim() ? [p.lens.trim().toLowerCase()] : [])));
    const matched = this._state.photos.filter((p) => p.lensPreset?.lens && lenses.has(p.lensPreset.lens.trim().toLowerCase())).length;
    this.update({
      message: `${name} saved for photos taken with ${presets.length === 1 ? 'that lens' : 'those lenses'} (${matched === 1 ? '1 photo' : `${matched} photos`} here)`,
    });
  }

  /** Keeps lens presets with the RawBoy tab's presets, in place of those for the same lenses (see putLensPreset). */
  private keepLensPresets(presets: readonly Preset[]) {
    const save = this.saveLensPresets;
    if (save) save([...presets]);
    else {
      const all = presets.reduce(putLensPreset, PresetStore.load());
      if (!PresetStore.save(all)) this.update({ message: 'Could not save presets in this browser' });
      this.setLensPresets(all.filter(isLensPreset));
    }
  }

  /** Forgets lens preset id (here and in the RawBoy tab's presets); photos that picked it go back to matching by lens. */
  removeLensPreset(id: string) {
    const remove = this.deleteLensPreset;
    if (remove) remove(id);
    else {
      const all = PresetStore.load().filter((p) => p.id !== id);
      if (!PresetStore.save(all)) this.update({ message: 'Could not save presets in this browser' });
      this.setLensPresets(all.filter(isLensPreset));
    }
  }

  /**
   * The lens presets (from the RawBoy tab's presets); each analysed photo takes the one its lensChoice gives. A removed
   * preset's photos go back to matching by lens.
   */
  setLensPresets(lensPresets: Preset[]) {
    const kept = (c: string | null) => (c === null || c === NO_LENS_PRESET || lensPresets.some((p) => p.id === c) ? c : null);
    this.update({ lensPresets, lensChoice: kept(this._state.lensChoice) });
    for (const p of this._state.photos) {
      const lensChoice = kept(p.lensChoice);
      if (lensChoice !== p.lensChoice) this.updatePhoto(p.id, (q) => ({ ...q, lensChoice }));
      if (!p.analysis) continue;
      const next = chosenLensPreset(lensPresets, lensChoice, matchLensName(p, p.analysis));
      if (next !== p.lensPreset) this.changeDevelop(p.id, (q) => ({ ...q, lensPreset: next }), null);
    }
  }

  /**
   * Gives the photos in ids, or the whole batch and photos added later when null, the lens preset choice (see
   * chosenLensPreset): manual lenses record no lens name, so their presets are picked by hand.
   */
  chooseLensPreset(choice: string | null, ids: ReadonlySet<string> | null = null) {
    if (this._state.export) return;
    if (!ids) this.update({ lensChoice: choice });
    const photos = this._state.photos.filter((p) => !ids || ids.has(p.id));
    for (const p of photos) {
      // Before analysis by-lens finds nothing yet, but a picked preset is known (and kept in the photo's sidecar).
      const lensPreset = chosenLensPreset(this._state.lensPresets, choice, p.analysis ? matchLensName(p, p.analysis) : '');
      this.changeDevelop(p.id, (q) => ({ ...q, lensChoice: choice, lensPreset }), null);
    }
    const what = choice === null ? 'Lens presets by lens' : choice === NO_LENS_PRESET ? 'No lens preset'
      : this._state.lensPresets.find((p) => p.id === choice)?.name;
    if (!what) return;
    this.update({ message: `${what} for ${!ids ? 'all photos' : photos.length === 1 ? '1 photo' : `${photos.length} photos`}` });
  }

  /** Takes the RawBoy edits off one photo, back to its preset or look. */
  removeEdits = (id: string) => this.changeDevelop(id, (p) => ({ ...p, edits: null }), true);

  /**
   * "Back to Auto" from the RawBoy tab: develops [file]'s photo with [params] in place of its look or preset, Auto's
   * controls back at zero (the edits already hold what they did), as one undo step, and opens it. [id] is the photo the
   * RawBoy tab got it from (Edit in RawBoy); otherwise the photo with the same file, added to the batch if missing.
   * False while exporting.
   */
  receiveEdits(file: File, params: DevelopParams, id: string | null): boolean {
    if (this._state.export) return false;
    const find = () => (id && this.photo(id)?.file === file ? this.photo(id) : this._state.photos.find((p) => photoKey(p.file) === photoKey(file)));
    let p = find();
    if (!p) {
      this.add([file]);
      p = find();
      if (!p) return false;
    }
    this.changeDevelop(p.id, (q) => ({ ...q, edits: params, adjust: NO_ADJUSTMENTS, filmLeaks: undefined, healSpots: undefined }), true);
    if (p.analysis) this.openDetail(p.id);
    else {
      this.closeDetail();
      this.update({ message: `${p.name} added to Auto with its RawBoy edits` });
    }
    return true;
  }

  /** Takes the preset off one photo, back to its look; the batch preset stays for photos added later. */
  removePhotoPreset = (id: string) => this.changeDevelop(id, (p) => ({ ...p, preset: null }), true);

  /** Places or rerolls a random generated film leak on photo [id] (one undo step). */
  rollFilmLeak = (id: string, seed = Math.random(), shortSideSprockets = false) => {
    const p = this.photo(id);
    if (!p || this._state.export) return;
    const aspect = p.analysis ? p.analysis.lens.width / p.analysis.lens.height : 1.5;
    const filmLeaks = randomFilmRoll(aspect, seed, shortSideSprockets);
    this.changeDevelop(
      id,
      (q) => (q.edits ? { ...q, edits: { ...q.edits, filmLeaks } } : { ...q, filmLeaks }),
      true,
    );
  };

  /** Removes any generated film leak from photo [id]. */
  clearFilmLeak = (id: string) =>
    this.changeDevelop(
      id,
      (q) => ({
        ...q,
        // [] (not undefined) when the preset brings leaks, so they go too.
        filmLeaks: q.preset?.values.filmLeaks ? [] : undefined,
        edits: q.edits ? { ...q.edits, filmLeaks: [] } : null,
      }),
      true,
    );

  private changeHeal(id: string, change: (spots: readonly HealSpot[]) => readonly HealSpot[], force: boolean | null) {
    if (this._state.export) return;
    this.changeDevelop(id, (p) => withHealSpots(p, change(healSpotsIn(p))), force);
  }

  /** Starts a healing brush stroke on photo [id] (up to MAX_HEAL_SPOTS), one undo step; false when full or exporting. */
  addHeal = (id: string, spot: HealSpot): boolean => {
    this.flushHeal();
    const p = this.photo(id);
    if (!p || this._state.export || healSpotsIn(p).length >= MAX_HEAL_SPOTS) return false;
    this.changeHeal(id, (spots) => [...spots, spot], true);
    return true;
  };

  /** A stroke's slider, move or source drag; [force] for a button (source on/off). */
  updateHeal = (id: string, spotId: string, change: (s: HealSpot) => HealSpot, force = false) =>
    this.changeHeal(id, (spots) => spots.map((s) => (s.id === spotId ? change(s) : s)), force);

  /** Points of the stroke being painted that haven't reached its photo yet (one update per frame, as Pro's). */
  private pendingHeal: { id: string; spotId: string; points: number[] } | null = null;
  private healFrame = 0;

  /** The stroke [spotId] grows by flat x, y image fractions [points]; part of the step addHeal started. */
  extendHeal = (id: string, spotId: string, points: number[]) => {
    if (this.pendingHeal && this.pendingHeal.spotId !== spotId) this.flushHeal();
    if (!this.pendingHeal) this.pendingHeal = { id, spotId, points: [] };
    this.pendingHeal.points.push(...points);
    if (!this.healFrame) this.healFrame = requestAnimationFrame(this.flushHeal);
  };

  /** Gives the stroke being painted the points waiting for the next frame. */
  flushHeal = () => {
    if (this.healFrame) cancelAnimationFrame(this.healFrame);
    this.healFrame = 0;
    const pending = this.pendingHeal;
    this.pendingHeal = null;
    if (!pending) return;
    this.changeHeal(
      pending.id,
      (spots) => spots.map((s) => (s.id === pending.spotId ? { ...s, path: [...s.path, ...pending.points].slice(0, MAX_HEAL_POINTS * 2) } : s)),
      null,
    );
  };

  /** Drops the stroke just begun on photo [id], with no redo step (a second finger turned the press into a pinch). */
  cancelHeal = (id: string) => {
    this.flushHeal();
    const before = this.histories.get(id)?.drop();
    if (before) this.changeDevelop(id, (p) => ({ ...p, ...before }), null);
  };

  removeHeal = (id: string, spotId: string) => {
    this.flushHeal();
    this.changeHeal(id, (spots) => spots.filter((s) => s.id !== spotId), true);
  };

  /** Takes every healing brush stroke off photo [id] (one undo step). */
  clearHeal = (id: string) => {
    this.flushHeal();
    this.changeHeal(id, () => [], true);
  };

  /** The presets in a RawBoy preset file (.rawboy.json, as RawBoy exports them, also from Android); null if it isn't one. */
  async readPresetFile(file: File): Promise<Preset[] | null> {
    try {
      const presets = decodePresets(await file.text());
      if (presets.length) return presets;
    } catch {
      // not JSON, or not a preset
    }
    this.update({ message: `${file.name} isn't a RawBoy preset file` });
    return null;
  }

  /** Format, quality, bit depth and size for the next exports. */
  setExportSettings(exportSettings: ExportSettings) {
    this.update({ exportSettings });
    ExportSettingsStore.save(exportSettings, EXPORT_KEY);
  }

  /** The template of the next exports' file names. */
  setNameTemplate(nameTemplate: string) {
    this.update({ nameTemplate });
    try {
      localStorage.setItem(NAME_TEMPLATE_KEY, nameTemplate);
    } catch {
      // Storage may be unavailable (private mode); it then lasts for the session.
    }
  }

  /** The name (without extension) [template] gives [p], numbered [index] in the export; for the export sheet's preview. */
  nameFor(p: AutoPhoto, index = 1, template = this._state.nameTemplate): string {
    return exportStem(p, index, template);
  }

  /** Takes photos out of the batch (not while exporting). Nothing is deleted from disk. */
  remove(ids: Set<string>) {
    if (!ids.size || this._state.export) return;
    if (this._state.selected && ids.has(this._state.selected)) this.closeDetail();
    if (this._state.sessionReady && ids.has(this._state.sessionReady)) {
      this.discardNext();
      this.session.close(); // frees the full-resolution image
      this.update({ sessionReady: null });
    }
    for (const p of this._state.photos) {
      if (!ids.has(p.id)) continue;
      if (p.thumbnail) URL.revokeObjectURL(p.thumbnail);
      clearTimeout(this.thumbTimers.get(p.id));
      if (this.saveTimers.has(p.id)) void this.saveSidecar(p.id); // the photo's last change still reaches its sidecar
      this.histories.delete(p.id);
      this.pendingSidecarEdits.delete(p.id);
      void this.previews.remove(p.id);
      this.neighbours.forget(p.id);
    }
    if (this._state.cachedPreview && ids.has(this._state.cachedPreview.id)) this.update({ cachedPreview: null });
    if (this._state.opening && ids.has(this._state.opening)) this.update({ opening: null });
    for (const [k, t] of this.lookThumbs) {
      if (ids.has(k.split('|')[0])) {
        URL.revokeObjectURL(t.url);
        this.lookThumbs.delete(k);
      }
    }
    this.update({ photos: this._state.photos.filter((p) => !ids.has(p.id)) });
  }

  /**
   * Takes the detail view's photo [id] out of the batch (nothing is deleted from disk) and opens the next analysed
   * photo, or the one before it at the batch's end; back to the grid when it was the last one.
   */
  removeOpened(id: string) {
    const p = this.photo(id);
    if (!p || this._state.export) return;
    const pages = this.shown.filter((q) => q.analysis);
    const index = pages.findIndex((q) => q.id === id);
    const next = index < 0 ? undefined : pages[index + 1] ?? pages[index - 1];
    this.remove(new Set([id]));
    if (next) this.openDetail(next.id);
    this.showMessage(`${p.name} removed from the batch`);
  }

  /**
   * Analyses queued photos on [analysisLanes] lanes at once, each with its own decoder worker (one lane: the page's,
   * one decode at a time with the open photo's). Photos analysed in an earlier visit come back from [analyses] without
   * a decode.
   */
  private async processQueue() {
    if (this.analyzing) return;
    this.analyzing = true;
    try {
      const lanes = analysisLanes();
      await Promise.all(Array.from({ length: lanes }, (_, lane) => this.analysisLane(lane, lanes)));
    } finally {
      this.analyzing = false;
    }
    // Photos added while the last ones were finishing.
    if (this.nextQueued()) void this.processQueue();
  }

  /**
   * One lane of [processQueue]: decodes waiting photos one at a time (each decode needs the whole raw in memory) and
   * finishes each one's analysis (skin detection in its worker) while the next one decodes.
   */
  private async analysisLane(lane: number, lanes: number) {
    let finishing: Promise<void> = Promise.resolve();
    for (;;) {
      await this.restoring;
      const next = this.nextQueued();
      if (!next || (lane > 0 && isMemoryLow())) break;
      this.updatePhoto(next.id, (p) => ({ ...p, status: 'analyzing' }));
      const key = `${fileKey(next.file)}|${next.plain ? 'plain' : 'auto'}`;
      const kept = await this.analyses.get(key);
      let decoded: DecodedForAnalysis;
      if (kept) {
        decoded = kept.decoded;
      } else {
        try {
          const decode = () =>
            decodeForAnalysis(next.file, (preview) => void this.previews.put(next.id, preview), next.plain, analysisWorker(lane, lanes));
          decoded = await (lanes > 1 ? decode() : this.decodeLock.run(decode));
        } catch (e) {
          this.analysisFailed(next.id, e);
          continue;
        }
      }
      // At most one photo finishes behind the decodes, so a slow finish holds the lane rather than piling up.
      const before = finishing;
      finishing = before.then(() => (kept ? this.finishAnalysis(next, decoded, kept.skin) : this.finishAnalysis(next, decoded, undefined, key)));
      await before;
    }
    await finishing;
  }

  /** [knownSkin]: the mask kept with an earlier analysis; [saveAs]: the key to keep this one under. */
  private async finishAnalysis(next: AutoPhoto, decoded: DecodedForAnalysis, knownSkin?: SkinMask | null, saveAs?: string) {
    try {
      const analysis = await finishAnalysis(decoded, next.name, knownSkin);
      if (saveAs) void this.analyses.put(saveAs, decoded, analysis.skin);
      if (!this.photo(next.id)) void this.previews.remove(next.id); // removed while it was analysed
      const look = suggestLook(analysis.stats, analysis.defaults.temperature);
      const filmLook = suggestFilm(analysis.stats, analysis.defaults.temperature);
      // Sent from Browser As is: its sidecar's RawBoy edits, against the as-shot defaults the analysis has just found.
      const developText = this.pendingSidecarEdits.get(next.id);
      this.pendingSidecarEdits.delete(next.id);
      const fromSidecar = developText != null ? decodeEdits(developText, analysis.defaults) : null;
      this.updatePhoto(next.id, (p) => ({
        ...p, status: 'ready', analysis, suggested: look, suggestedFilm: filmLook,
        ...(fromSidecar && p.edits == null ? { edits: p.preset ? applyPreset(p.preset, fromSidecar) : fromSidecar, adjust: NO_ADJUSTMENTS } : {}),
        lensPreset: chosenLensPreset(this._state.lensPresets, p.lensChoice, matchLensName(p, analysis)),
        // A plain photo stays Natural (nothing added); its film suggestion is there if it switches to Film.
        look: p.looksApplied || p.plain ? p.look : look, filmLook: p.looksApplied ? p.filmLook : filmLook,
      }));
      this.refreshThumbnail(next.id, true);
      this.openIfWaiting(next.id);
    } catch (e) {
      this.analysisFailed(next.id, e);
    }
  }

  /** Marks photo [id] failed; the queue goes on with the rest. */
  private analysisFailed(id: string, e: unknown) {
    this.updatePhoto(id, (p) => ({ ...p, status: 'failed', error: e instanceof Error ? e.message : String(e) }));
    if (this._state.opening === id) this.update({ opening: null });
  }

  /** The photo to analyse next: the one clicked to open ([opening]) if it's still waiting, else the first waiting. */
  private nextQueued(): AutoPhoto | undefined {
    const opening = this._state.opening ? this.photo(this._state.opening) : undefined;
    return opening?.status === 'queued' ? opening : this._state.photos.find((p) => p.status === 'queued');
  }

  /** Opens photo [id] now that it's analysed, if it was clicked while waiting and the grid is still showing. */
  private openIfWaiting(id: string) {
    if (this._state.opening !== id) return;
    this.update({ opening: null });
    if (this._state.selected === null) this.openDetail(id);
  }

  // ---- Look and controls ----

  /** Sets the look of the photo's current mode (a film look in Film mode, a LUT look otherwise). */
  setLook = (id: string, look: Look) => this.changeDevelop(id, (p) => (p.mode === 'film' ? { ...p, filmLook: look } : { ...p, look }), true);
  setMode = (id: string, mode: LookMode) => this.changeDevelop(id, (p) => ({ ...p, mode }), true);
  setStrength = (id: string, strength: number) => this.changeDevelop(id, (p) => ({ ...p, strength }));
  /** Sliders (a drag is one undo step); [force] for a button. */
  setAdjust = (id: string, change: Partial<Adjustments>, force = false) =>
    this.changeDevelop(id, (p) => ({ ...p, adjust: { ...p.adjust, ...change } }), force);

  /** Brightness of the analysed photos among [ids] up or down by [ev] (100 is 3 EV), or back to 0 (null). Not while exporting. */
  nudgeBrightness(ids: Iterable<string>, ev: number | null) {
    if (this._state.export) return;
    for (const id of ids) {
      const p = this.photo(id);
      if (!p?.analysis) continue;
      this.setAdjust(id, { brightness: ev == null ? 0 : Math.min(100, Math.max(-100, Math.round((p.adjust.brightness + (ev * 100) / 3) * 10) / 10)) });
    }
  }

  /** White balance picker: sets warmth and tint so the clicked spot of the preview (fit or 100% view) renders neutral grey. */
  pickWhite = async (id: string, x: number, y: number) => {
    const p = this.photo(id);
    if (!p || !p.analysis || this._state.export) return;
    let pick;
    try {
      pick = await this.session.pickWhite(x, y, this.frameWidth, p.analysis.defaults);
    } catch {
      return; // photo was closed meanwhile
    }
    if (!pick || this.photo(id)?.id !== id) return;
    if (pick.kind === 'clipped') {
      this.update({ message: "That spot is blown out: pick a grey that isn't clipped" });
      return;
    }
    if (pick.kind === 'notNeutral') {
      this.update({ message: 'No white balance makes that spot grey' });
      return;
    }
    const current = this.photo(id);
    if (!current || !current.analysis) return;
    const a = current.analysis;
    const unadjusted = current.edits
      ? current.edits
      : developAuto(autoBaseOf(current, a), activeLook(current), current.strength, NO_ADJUSTMENTS, a.stats.hasFace, current.preset, current.lensPreset);
    const adjust = whiteBalanceAdjust(unadjusted, pick.kelvin, pick.tint);
    this.setAdjust(id, adjust, true);
  };

  canUndo = (id: string) => this.histories.get(id)?.canUndo ?? false;
  canRedo = (id: string) => this.histories.get(id)?.canRedo ?? false;

  /** Takes photo [id]'s last edit back (not while exporting). */
  undo = (id: string) => this.restore(id, (h, d) => h.undo(d));
  redo = (id: string) => this.restore(id, (h, d) => h.redo(d));

  private restore(id: string, step: (h: EditHistory<Develop>, current: Develop) => Develop | null) {
    const p = this.photo(id);
    const h = this.histories.get(id);
    if (!p || !h || this._state.export) return;
    this.flushHeal();
    const d = step(h, developOf(this.photo(id)!));
    if (d) this.changeDevelop(id, (q) => ({ ...q, ...d }), null);
  }

  /** Turns the analysed photos among [ids] by [quarterTurns] clockwise quarter turns (negative = left); not while exporting. */
  rotate(ids: Set<string>, quarterTurns: number) {
    if (this._state.export) return;
    for (const p of this._state.photos) {
      if (ids.has(p.id) && p.analysis) {
        // The crop turns with the picture (and the straighten angle stays: it is relative to the turned frame).
        const crop = p.adjust.crop ? rotateCrop(p.adjust.crop, quarterTurns) : null;
        this.setAdjust(p.id, { rotation: (((p.adjust.rotation + quarterTurns) % 4) + 4) % 4, crop }, true);
      }
    }
  }

  /** Crop & rotate: crops [id] to [crop] (fractions of the rotated + straightened frame; null or the whole frame = uncropped). */
  setCrop = (id: string, crop: CropRect | null, force = false) =>
    this.setAdjust(id, { crop: crop && !isFullCrop(crop) ? crop : null }, force);

  /** Crop & rotate: straightens [id] by [degrees] (-45..45). The crop is kept as drawn, so it is redrawn after. */
  setStraighten = (id: string, degrees: number, force = false) =>
    this.setAdjust(id, { straighten: Math.round(Math.min(45, Math.max(-45, degrees)) * 100) / 100 }, force);

  /**
   * Gives every photo of the batch the look (or preset), lens preset choice, strength, warmth, tint, contrast, luma contrast, saturation, grain and retouch of [id], including
   * photos still being analysed (they keep it rather than their suggestion); brightness and denoise stay per photo (they follow
   * each photo's exposure and noise). Not while exporting.
   */
  applyLookToAll(id: string) {
    if (this._state.export) return;
    const source = this.photo(id);
    if (!source) return;
    for (const p of this._state.photos) {
      if (p.id !== id) this.changeDevelop(p.id, (q) => this.withLensChoiceOf(withLookOf(q, source), source), true);
    }
    this.update({ message: `${lookName(source)} applied to all photos` });
  }

  /**
   * "Reset all photos": puts every photo of the batch back to [target] (see resetTo), those still being analysed
   * included, as one undo step for each. Not while exporting.
   */
  resetAll(target: ResetTarget) {
    if (this._state.export) return;
    const { photos } = this._state;
    for (const p of photos) this.changeDevelop(p.id, (q) => resetTo(q, target), true);
    this.update({ message: `${photos.length === 1 ? 'Photo' : `${photos.length} photos`} reset to ${resetName(target)}` });
  }

  /**
   * [p] given [source]'s lens preset choice (Apply to all): the same pick, or "by lens" / none, worked out
   * for [p]'s own lens (a photo still being analysed gets its preset when the analysis is in).
   */
  private withLensChoiceOf(p: AutoPhoto, source: AutoPhoto): AutoPhoto {
    const lensPreset = p.analysis ? chosenLensPreset(this._state.lensPresets, source.lensChoice, matchLensName(p, p.analysis)) : p.lensPreset;
    return { ...p, lensChoice: source.lensChoice, lensPreset };
  }

  /** The analysed photo before [id] in the batch (the one Backspace goes back to), for "Copy previous". */
  previousPhoto(id: string): AutoPhoto | null {
    const pages = this.shown.filter((p) => p.analysis);
    const index = pages.findIndex((p) => p.id === id);
    return index > 0 ? pages[index - 1] : null;
  }

  /**
   * Gives photo [id] what "Apply to all" copies, from the photo before it ([previousPhoto]): look (or preset), strength,
   * brightness, warmth, tint, contrast, luma contrast, saturation, grain and retouch, as one undo step (a neighbouring shot of the same scene usually wants its
   * brightness too, unlike Apply to all); denoise and rotation stay, and unlike Apply to all the lens does too (its
   * lens preset choice, and the Lens group of its preset). Not while exporting.
   */
  copyPrevious(id: string) {
    if (this._state.export) return;
    const source = this.previousPhoto(id);
    if (!source) return;
    this.changeDevelop(id, (q) => {
      const p = { ...withLookOf(q, source), preset: keepingLens(source.preset, q.preset) };
      return { ...p, adjust: { ...p.adjust, brightness: source.adjust.brightness } };
    }, true);
    this.update({ message: `Copied from ${source.name}` });
  }

  /**
   * "Auto denoise all", for a batch that's otherwise done: every photo gets the denoise, colour denoise and sharpening
   * the auto develop measured on it, whatever else develops it. The Denoise slider goes back to 0, presets (the batch's
   * too, for photos added later) lose their Denoise & sharpening group, and RawBoy edits take the auto values in place
   * of their own; a photo added "As is" (no auto develop) gets the ISO table's (autoDenoise); looks, presets, lens
   * corrections and the other sliders stay. One undo step per photo; RawBoy edits of
   * photos still being analysed are left as they are. [ids] (the grid's selection): only those photos, and the batch
   * preset stays as it is. Not while exporting.
   */
  autoDenoiseAll(ids?: ReadonlySet<string>) {
    if (this._state.export) return;
    const stripped = new Map<Preset, Preset | null>();
    const strip = (preset: Preset | null) => {
      if (!preset) return null;
      if (!stripped.has(preset)) stripped.set(preset, withoutDenoise(preset));
      return stripped.get(preset)!;
    };
    if (this._state.preset && !ids) this.update({ preset: strip(this._state.preset) });
    let count = 0;
    for (const p of this._state.photos) {
      if (ids && !ids.has(p.id)) continue;
      const noise = p.edits && p.analysis ? editsNoiseOf(p.analysis, p.plain, p.edits) : null;
      const edits = p.edits && noise && (Object.keys(noise) as (keyof typeof noise)[]).some((f) => p.edits![f] !== noise[f]) ? { ...p.edits, ...noise } : p.edits;
      const preset = strip(p.preset);
      // "As is" skipped the auto develop: the photo keeps the ISO table's denoise from now on (autoBaseOf).
      const autoDenoise = p.autoDenoise || p.plain;
      if (p.adjust.denoise === 0 && edits === p.edits && preset === p.preset && autoDenoise === p.autoDenoise) continue;
      this.changeDevelop(p.id, (q) => ({ ...q, adjust: { ...q.adjust, denoise: 0 }, preset, edits, autoDenoise }), true);
      count++;
    }
    const none = !ids ? 'Every photo already has its auto denoise'
      : ids.size === 1 ? 'This photo already has its auto denoise' : 'These photos already have their auto denoise';
    this.update({ message: count === 0 ? none : `Auto denoise on ${count === 1 ? '1 photo' : `${count} photos`}` });
  }

  /** [force]: its own undo step (false: a slider, coalesced; null: Undo or Redo itself, not recorded). */
  private changeDevelop(id: string, change: (p: AutoPhoto) => AutoPhoto, force: boolean | null = false) {
    const before = this.photo(id);
    const paramsBefore = before ? paramsOf(before) : null;
    if (before && force !== null) {
      let h = this.histories.get(id);
      if (!h) this.histories.set(id, (h = new EditHistory<Develop>()));
      h.record(developOf(before), force);
    }
    this.updatePhoto(id, change);
    const p = this.photo(id);
    if (!p) return;
    if (this._state.sessionReady === id) {
      const params = paramsOf(p);
      if (params) this.session.setParams(params);
      // Only a look change (or Strength reaching 0) changes the LUT or stock; slider drags must not reload them.
      const onError = (m: string) => this.update({ message: m });
      if (params?.lut !== paramsBefore?.lut) this.session.selectLut(params?.lut ?? null, onError);
      if (params?.film !== paramsBefore?.film) this.session.selectFilm(params?.film ?? null, onError);
    }
    this.refreshThumbnail(id, false);
    this.scheduleSave(id);
  }

  /** Re-renders the grid thumbnail; slider drags are debounced. */
  private refreshThumbnail(id: string, immediate: boolean) {
    clearTimeout(this.thumbTimers.get(id));
    const run = async () => {
      const p = this.photo(id);
      const params = p && paramsOf(p);
      if (!p || !params) return;
      try {
        const url = await imageUrl(await this.render(p, params, GRID_THUMBNAIL));
        const now = this.photo(id);
        if (!now) return URL.revokeObjectURL(url);
        if (now.thumbnail) URL.revokeObjectURL(now.thumbnail);
        this.updatePhoto(id, (q) => ({ ...q, thumbnail: url }));
      } catch {
        // keep the old thumbnail
      }
    };
    if (immediate) void run();
    else this.thumbTimers.set(id, window.setTimeout(run, 250));
  }

  /** [look] on photo [id] at the default strength with its adjustments, small, for the look strip. */
  async lookThumbnail(id: string, look: Look): Promise<string | null> {
    const p = this.photo(id);
    const a = p?.analysis;
    if (!p || !a) return null;
    const key = thumbKey(id, look);
    const hit = this.lookThumbs.get(key);
    if (hit && sameAdjustments(hit.adjust, p.adjust) && hit.lensPreset === p.lensPreset) return hit.url;
    const useAutoNoise = !p.plain || p.autoDenoise;
    const params = developAuto(
      autoBaseOf(p, a), look, DEFAULT_STRENGTH, p.adjust, a.stats.hasFace, null, p.lensPreset,
      useAutoNoise ? a.noise : NO_NOISE, useAutoNoise ? a.stats.iso : 0,
    );
    try {
      const url = await imageUrl(await this.render(p, params, LOOK_THUMBNAIL));
      if (hit) URL.revokeObjectURL(hit.url);
      this.lookThumbs.set(key, { adjust: p.adjust, lensPreset: p.lensPreset, url });
      return url;
    } catch {
      return null;
    }
  }

  /** True when the look-strip thumbnail of [look] on [id] matches the photo's current settings. */
  hasCurrentLookThumbnail(id: string, look: Look): boolean {
    const p = this.photo(id);
    const t = this.lookThumbs.get(thumbKey(id, look));
    return !!p && !!t && sameAdjustments(t.adjust, p.adjust) && t.lensPreset === p.lensPreset;
  }

  private async render(p: AutoPhoto, params: DevelopParams, size: number): Promise<ImageData> {
    const a = p.analysis;
    if (!a) throw new Error('not analysed');
    const lut = params.lut ? await loadLutCached(params.lut) : null;
    const film = params.film ? await FilmStocks.load(params.film) : null;
    return renderThumbnailWhenBack(this.smallShader(a, params, lut, film), a.base, size);
  }

  /**
   * Uniforms for [params] on the analysis's small copies (thumbnails, the cached preview): RawBoy edits' painted masks
   * are rasterised on the 512 px base (once per edit, see brushes) and their lens blur starts from the 512 px base
   * copy, so a thumbnail shows them as the export will, only coarser.
   */
  private smallShader(a: Analysis, params: DevelopParams, lut: LutData | null, film: FilmData | null): ShaderParams {
    let brushFor: BrushLookup = () => null;
    if (params.masks.some((l) => l.strokes.length)) {
      brushFor = this.brushes.get(params.masks) ?? brushLookup(a.base, params.masks);
      this.brushes.set(params.masks, brushFor);
    }
    let censorFor: CensorLookup = () => null;
    if ((params.censor ?? []).some((l) => l.strokes.length)) {
      censorFor = this.censors.get(params.censor) ?? censorLookup(a.base, params.censor);
      this.censors.set(params.censor, censorFor);
    }
    return ShaderParams.from(
      params, a.defaults, lut, new LensTransform(a.lens, params), a.base, a.bloom, a.skin, 1, 1, null, brushFor, film, a.base,
      null, null, null, censorFor, a.base,
    );
  }

  // ---- Detail view ----

  /**
   * A photo clicked in the grid: opens it if it's analysed; one still waiting (or being analysed) is analysed next,
   * ahead of the rest, and opens when that's done.
   */
  openFromGrid(id: string) {
    const p = this.photo(id);
    if (!p || this._state.export) return;
    if (p.analysis) this.openDetail(id);
    else if (p.status === 'queued' || p.status === 'analyzing') this.update({ opening: id });
  }

  /** Resolves once the open photo is decoded (or nothing is open) and the browser has a spare moment. */
  private async whenIdle(): Promise<void> {
    while (this._state.selected !== null && this._state.sessionReady !== this._state.selected) {
      await new Promise((r) => setTimeout(r, 200));
    }
    await new Promise<void>((r) => {
      const ric = (globalThis as { requestIdleCallback?: (cb: () => void, o?: { timeout: number }) => void }).requestIdleCallback;
      if (ric) ric(() => r(), { timeout: 1000 });
      else setTimeout(r, 50);
    });
  }

  /**
   * The photo after the open one, decoded at full resolution ahead of time (desktop-class devices only: it holds a
   * second raw in the WASM heap). Used by [openDetail] when stepping to it, thrown away when anything else opens.
   */
  private next: { id: string; ready: Promise<Prepared | null> } | null = null;

  /** Frees the pre-decoded next photo (once its decode finishes, if it's still running). */
  private discardNext() {
    const n = this.next;
    this.next = null;
    void n?.ready.then((prep) => prep?.img.close());
  }

  /** Starts decoding the photo after [id] once [id] is open and the browser is idle; the open photo's work goes first. */
  private prefetchNext(id: string) {
    if (analysisLanes() <= 1) return; // phones and small-memory devices: a second full raw doesn't fit
    const list = this.shown.filter((q) => q.analysis);
    const nextPhoto = list[list.findIndex((q) => q.id === id) + 1];
    if (!nextPhoto || nextPhoto.id === id) return this.discardNext();
    if (this.next?.id === nextPhoto.id) return;
    this.discardNext();
    const ready = (async (): Promise<Prepared | null> => {
      await this.whenIdle();
      // The user moved on while waiting: nothing to decode.
      if (this._state.selected !== id || this.next?.id !== nextPhoto.id) return null;
      return this.decodeLock.run(async () => {
        if (this._state.selected !== id || this.next?.id !== nextPhoto.id || this._state.export) return null;
        return this.session.prepare(nextPhoto.file).catch(() => null);
      });
    })();
    this.next = { id: nextPhoto.id, ready };
  }

  private preloadNeighbours(id: string | null) {
    if (id === null) {
      this.discardNext();
      return this.neighbours.clear();
    }
    this.neighbours.start(this.shown.filter((q) => q.analysis).map((q) => q.id), id);
  }

  openDetail(id: string) {
    const p = this.photo(id);
    if (!p?.analysis || this._state.export) return;
    // Another photo (arrow keys, the ‹ › buttons, Delete) opens fitted, also when the last one was zoomed in.
    if (this._state.selected !== id) this.session.exitZoom();
    this.update({ selected: id });
    this.preloadNeighbours(id);
    if (this.next && this.next.id !== id && this._state.sessionReady !== id) this.discardNext();
    if (this._state.sessionReady === id) return this.prefetchNext(id);

    this.released = false;
    this.update({ sessionReady: null });
    if (this._state.cachedPreview?.id !== id) {
      const warm = this.neighbours.get(id);
      this.update({ cachedPreview: warm ? { id, image: warm } : null });
      if (!warm) void this.previews.get(id).then((image) => {
        if (image && this._state.selected === id && this._state.sessionReady !== id) this.update({ cachedPreview: { id, image } });
      });
    }
    // Photos passed (arrow keys, swipes) while an earlier decode ran are skipped: each decode takes seconds.
    void this.decodeLock
      .run(async () => {
        if (this._state.selected !== id) return false;
        const initial = (d: DevelopParams) => (this.photo(id) && paramsOf(this.photo(id)!)) || d;
        const ahead = this.next?.id === id ? this.next : null;
        if (ahead) this.next = null;
        const prep = ahead ? await ahead.ready : null;
        if (prep) this.session.adopt(prep, initial);
        else await this.session.open(p.file, initial);
        return true;
      })
      .then((opened) => {
        if (!opened) return;
        // Handed to the RawBoy tab while decoding: free it again (resume() decodes it once Auto is back).
        if (this.released) return this.session.close();
        if (this._state.selected !== id) return;
        const now = this.photo(id);
        const params = now && paramsOf(now);
        this.session.selectLut(params?.lut ?? null, (m) => this.update({ message: m }));
        this.session.selectFilm(params?.film ?? null, (m) => this.update({ message: m }));
        this.update({ sessionReady: id, cachedPreview: null });
        this.prefetchNext(id);
      })
      .catch((e: unknown) => {
        this.update({ message: e instanceof Error ? e.message : `Could not open ${p.name}`, selected: null });
      });
  }

  closeDetail() {
    this.session.exitZoom();
    this.update({ selected: null, cachedPreview: null });
    this.preloadNeighbours(null);
  }

  /**
   * Uniforms for showing [params] on photo [id]'s cached preview: the analysis's small copies, skin mask and lens
   * stand in for the session's (made from the same decode, so the develop matches). Null if it isn't analysed.
   */
  async cachedShaderParams(id: string, params: DevelopParams): Promise<ShaderParams | null> {
    const a = this.photo(id)?.analysis;
    if (!a) return null;
    const lut = params.lut ? await loadLutCached(params.lut).catch(() => null) : null;
    const film = params.film ? await FilmStocks.load(params.film).catch(() => null) : null;
    return this.smallShader(a, params, lut, film);
  }

  /**
   * Hands photo [id] over to the RawBoy tab: its file and current develop settings. Auto's full-resolution image is
   * freed first so the two tabs don't hold two raws in the WASM heap. The photo stays open in Auto ([resume]).
   */
  editInRawBoy(id: string): { file: File; params: DevelopParams } | null {
    const p = this.photo(id);
    if (!p || this._state.export) return null;
    const params = paramsOf(p);
    if (!params) {
      this.update({ message: `${p.name} isn’t developed yet` });
      return null;
    }
    this.session.exitZoom();
    this.discardNext();
    this.session.close();
    this.released = true;
    this.update({ sessionReady: null });
    return { file: p.file, params };
  }

  /** How the batch has [file] developed, or null if it isn't in it or not analysed yet. */
  developOf(file: File): DevelopParams | null {
    const key = photoKey(file);
    const p = this._state.photos.find((q) => photoKey(q.file) === key);
    return p ? paramsOf(p) : null;
  }

  /**
   * The Auto tab is on screen again: a photo left open when its image was handed to the RawBoy tab is decoded again,
   * so Auto comes back on the photo it showed.
   */
  resume() {
    const id = this._state.selected;
    if (id && this.released) this.openDetail(id);
  }

  // ---- Export ----

  private clearExported(ids?: ReadonlySet<string>) {
    const shouldClear = (p: AutoPhoto) => p.status === 'exported' && (!ids || ids.has(p.id));
    if (!this._state.photos.some(shouldClear)) return;
    this.update({
      photos: this._state.photos.map((p) => (shouldClear(p) ? { ...p, status: 'ready' } : p)),
    });
  }

  /** Exports the detail view's photo from the already decoded image. */
  async exportSelected(folder: OutputFolder | null) {
    const id = this._state.sessionReady;
    const p = id ? this.photo(id) : null;
    const a = p?.analysis;
    const params = p && paramsOf(p);
    if (!id || !p || !a || !params || this._state.export) return;
    this.clearExported(new Set([id]));
    this.update({ export: { done: 0, total: 1, failed: 0, current: 0, startedAt: Date.now() } });
    this.updatePhoto(id, (q) => ({ ...q, status: 'exporting' }));
    const pages = this.shown.filter((q) => q.analysis);
    const frameNumber = Math.max(1, pages.findIndex((q) => q.id === id) + 1);
    const settings: ExportSettings = { ...this._state.exportSettings, frameNumber, captureDate: p.date };
    let ok = false;
    try {
      const name = await this.save(p, folder, settings, 1, (newImage) => this.decodeLock.run(() =>
        this.session.export(params, a.defaults, settings, (f) => this.update({ export: { ...this._state.export!, current: f } }), newImage)));
      // On iOS the Save to Photos sheet comes up instead.
      if (folder || !savesToPhotos()) this.update({ message: `Saved ${name}` });
      ok = true;
    } catch (e) {
      this.update({ message: `Export failed: ${e instanceof Error ? e.message : String(e)}` });
    }
    this.updatePhoto(id, (q) => ({ ...q, status: ok ? 'exported' : 'ready' }));
    this.update({ export: null });
  }

  /**
   * Exports every analysed photo in turn (only those in [ids] when given: the grid's selection), decoding each again;
   * a failure skips to the next. With a [folder] (this device's or Google Drive's) the files are written there; otherwise they're collected into one
   * ZIP download (on iOS, for Save to Photos).
   */
  async exportAll(folder: OutputFolder | null, ids?: ReadonlySet<string>) {
    if (this._state.export) return;
    const todo = this._state.photos.filter((p) => p.analysis && (!ids || ids.has(p.id)));
    if (!todo.length) return;
    this.closeDetail();
    // The detail view's full-resolution image would double the memory each export needs.
    this.session.close();
    this.clearExported(ids);
    this.update({ sessionReady: null, export: { done: 0, total: todo.length, failed: 0, current: 0, startedAt: Date.now(), waiting: new Set(todo.map((p) => p.id)) } });
    let failed = 0;
    const settings = this._state.exportSettings;
    const template = this._state.nameTemplate;
    const zipped: { name: string; blob: Blob }[] = [];
    let attempted = 0;
    let stopped = false;
    let next = 0;
    // Files that go straight to disk: several photos decode and encode at once, and take turns on the GPU.
    const lanes = folder?.image ? Math.min(rawWorker().lanes ?? 1, todo.length) : 1;
    /** How far each lane's photo is; together with the photos done, the batch's progress. */
    const progress = new Array<number>(lanes).fill(0);
    const progressed = (lane: number, f: number) => {
      progress[lane] = f;
      this.update({ export: { ...this._state.export!, current: progress.reduce((sum, v) => sum + v, 0) } });
    };
    const exportNext = async (lane: number) => {
      while (next < todo.length) {
        if (lane > 0 && isMemoryLow()) return;
        if (this._state.export?.stopping) {
          stopped = true;
          return;
        }
        const index = next++;
        const p = this.photo(todo[index].id);
        if (!p) continue; // removed meanwhile
        this.updatePhoto(p.id, (q) => ({ ...q, status: 'exporting' }));
        attempted++;
        let ok = false;
        try {
          const itemSettings: ExportSettings = { ...settings, frameNumber: index + 1, captureDate: p.date };
          const run = <T>(newImage: NewImage<T>) => this.exportOne(p, itemSettings, (f) => progressed(lane, f), newImage);
          const locked = <T>(newImage: NewImage<T>) => (lane === 0 ? this.decodeLock.run(() => run(newImage)) : run(newImage));
          if (folder) await this.save(p, folder, itemSettings, index + 1, locked);
          else zipped.push({ name: uniqueName(zipped, exportStem(p, index + 1, template), EXTENSIONS[settings.format]), blob: await locked(blobImage) });
          ok = true;
        } catch (e) {
          failed++;
          this.updatePhoto(p.id, (q) => ({ ...q, error: e instanceof Error ? e.message : String(e) }));
        }
        this.updatePhoto(p.id, (q) => ({ ...q, status: ok ? 'exported' : 'failed' }));
        const waiting = new Set(this._state.export!.waiting);
        waiting.delete(p.id);
        this.update({ export: { ...this._state.export!, done: this._state.export!.done + 1, failed, waiting } });
        progressed(lane, 0);
      }
    };
    await Promise.all(progress.map((_, lane) => exportNext(lane)));
    const saved = attempted - failed;
    // Photos finished before Stop are kept: written to the folder already, or still zipped.
    if (!folder) await saveExports(zipped, 'RawBoy Auto.zip');
    const where = folder ? ` to ${folder.name}` : savesToPhotos() ? '' : ' (ZIP)';
    // On iOS the Save to Photos sheet says how many are ready; the toast is left for a stop or failures.
    const quiet = !folder && savesToPhotos() && !stopped && failed === 0;
    this.update({
      export: null,
      message: quiet ? null : `${stopped ? 'Stopped · ' : ''}${folder || !savesToPhotos() ? 'Saved' : 'Exported'} ${saved} ${saved === 1 ? 'photo' : 'photos'}${where}${failed > 0 ? ` · ${failed} failed` : ''}`,
    });
  }

  /** Stops "Export all" after the photo being exported; photos already saved stay. */
  stopExport() {
    const e = this._state.export;
    if (e && e.total > 1 && !e.stopping) this.update({ export: { ...e, stopping: true } });
  }

  private async exportOne<T>(p: AutoPhoto, settings: ExportSettings, onProgress: (f: number) => void, newImage: NewImage<T>): Promise<T> {
    const a = p.analysis!;
    const params = paramsOf(p)!;
    const lut = params.lut ? await loadLutCached(params.lut) : null;
    const film = params.film ? await FilmStocks.load(params.film) : null;
    const img = await RawImage.open(p.file);
    try {
      const modular = hasModularRetouch(params);
      const wanted = Math.max(params.portraitRetouch, maxLayerRetouch(params.masks));
      const needsRetouch = modular || wanted > 0;
      // A photo added As is has no skin mask; RawBoy edits with skin retouch, portrait retouch or blemish removal still need one.
      const skin = a.skin ?? (params.skinRetouch > 0 || params.blemishRemoval > 0 || params.bumpRemoval > 0 || needsRetouch
        ? await segmentSkin(a.base, img.width, img.height).catch(() => null) : null);
      // A preset's Blemish and Bump removal heal the full-resolution image, as the detail view does.
      // RawBoy edits' healing brush strokes go in with it via the unified solver.
      const auto = (params.blemishRemoval > 0 || params.bumpRemoval > 0) && skin?.hasSkin
        ? blemishesToHeal(await img.detectBlemishes(skin), params.blemishRemoval, params.bumpRemoval) : null;
      const spots = healSpotsOf(params);
      if (auto || spots.length) {
        await img.syncHeal(auto ?? new Float32Array(0), packHealStrokes(spots, img.width, img.height), skin);
      }
      // RawBoy edits' painted masks and lens blur, made from the healed image as the detail view makes them.
      const textures = await editTexturesOf(img, params);
      // Portrait retouch's map from the session preview's size, as the detail view makes it.
      const retouch = needsRetouch && skin?.hasSkin
        ? await retouchMap(await img.createPreview(PREVIEW_MAX_DIMENSION), skin, modular ? retouchWeightsOf(params) : wanted) : null;
      // The stored 512/128 px copies were made from this same file, so they match.
      const shader = ShaderParams.from(
        params, a.defaults, lut, new LensTransform(img.lens, params), a.base, a.bloom, skin, 1, 1, null, textures.brushFor, film,
        textures.bokehSource, textures.flareSource, retouch, null, textures.censorFor, textures.censorSource,
      );
      return await exportImage(img, shader, settings, onProgress, newImage);
    } finally {
      img.close();
    }
  }

  /** Exports with [run] under the name template gives photo number [index] of this export; a name already taken gets -001, -002... */
  private async save(
    p: AutoPhoto, folder: OutputFolder | null, settings: ExportSettings, index: number, run: <T>(newImage: NewImage<T>) => Promise<T>,
  ): Promise<string> {
    const stem = exportStem(p, index, this._state.nameTemplate);
    const ext = EXTENSIONS[settings.format];
    if (folder) return exportInto((await folder.forPhoto?.(p.file)) ?? folder, (c) => templateFileName(stem, ext, c), run);
    const name = templateFileName(stem, ext, 0);
    await saveExports([{ name, blob: await run(blobImage) }], name);
    return name;
  }
}

/** Film stocks share ids with the LUT looks of the same name (portra400...), so their thumbnails get their own keys. */
const thumbKey = (id: string, look: Look) => `${id}|${look.film ? `film:${look.film}` : look.id}`;

/** The exported file's name without extension: [template] filled in from the photo (see NameTemplate). */
function exportStem(p: AutoPhoto, index: number, template: string): string {
  const a = p.analysis;
  return applyNameTemplate(template, {
    fileName: p.name, camera: a?.camera?.trim(), lens: a?.lens.lensName?.trim(), iso: a?.stats.iso, look: lookName(p), date: p.date, index,
  });
}

/** "<stem>.jpg" (or .tif), with -001, -002 ... when two photos in one ZIP get the same name (any letter case: ZIPs unpack on any system). */
function uniqueName(existing: { name: string }[], stem: string, ext: string): string {
  const taken = new Set(existing.map((e) => e.name.toLowerCase()));
  for (let c = 0; ; c++) {
    const name = templateFileName(stem, ext, c);
    if (!taken.has(name.toLowerCase())) return name;
  }
}

export { ALL_FILM_LOOKS, ALL_LOOKS };

/** File types Auto opens besides raws: already processed by the camera, so they give lower-quality results. */
const NON_RAW_EXTENSIONS = new Set(['jpg', 'jpeg', 'heic', 'heif', 'png', 'tif', 'tiff']);

/** A raw by its file name (not one of the finished formats Auto also opens). */
export function isRawName(name: string): boolean {
  return !NON_RAW_EXTENSIONS.has(name.split('.').pop()?.toLowerCase() ?? '');
}

/** The note shown when an import includes non-raw photos, or null. */
export function nonRawNote(names: string[]): string | null {
  const n = names.filter((name) => NON_RAW_EXTENSIONS.has(name.split('.').pop()?.toLowerCase() ?? '')).length;
  if (n === 0) return null;
  const which = n === 1 ? "1 photo isn't RAW" : `${n} photos aren't RAW`;
  return `${which}: JPEG, HEIC, PNG and TIFF are already processed by the camera, `
    + 'so results are lower quality than from RAW';
}
