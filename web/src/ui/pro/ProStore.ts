import { autoBase } from '../../engine/auto/AutoAnalysis';
import { NO_NOISE, applyAuto, autoNoiseSettings } from '../../engine/auto/analysis/AutoTone';
import { FILM_STOCKS } from '../../engine/auto/looks/FilmLooks';
import { cropOf, flipped, rotateCrop, rotatePerspective, withCrop, type CropRect } from '../../engine/develop/CropMath';
import { Orientation } from '@rawboy/viewer/kit';
import type { EditsSidecar } from '../../engine/browse/XmpSidecar';
import { developParams, type DevelopParams } from '../../engine/develop/DevelopParams';
import { decodeEdits, encodeEdits } from '../../engine/develop/Edits';
import { effectiveParams } from '../../engine/develop/EditSections';
import { MAX_LAYERS, SHAPE_NAMES, newBrushLayer, newLinearLayer, newRadialLayer, newStripeLayer, type BrushStroke, type MaskLayer } from '../../engine/develop/Masks';
import {
  MAX_CENSOR_LAYERS,
  MAX_CENSOR_POINTS,
  MAX_CENSOR_SHAPES,
  MAX_CENSOR_STROKES,
  censorFlareCount,
  censorLeakCount,
  withCover,
  newCensorLayer,
  type CensorEffect,
  type CensorLayer,
  type CensorShape,
  type CensorStroke,
} from '../../engine/develop/Censor';
import { MAX_EFFECTS, newLightEffect, type FxKind, type LightEffect } from '../../engine/develop/LightEffects';
import { MAX_FILM_LEAKS, randomFilmLeak, randomFilmRoll, type FilmLeak, type FilmLeakType } from '../../engine/develop/FilmLeaks';
import { MAX_HEAL_POINTS, MAX_HEAL_SPOTS, bumpHealSpots, type HealSpot } from '../../engine/develop/HealSpots';
import { MAX_FLARES, randomFlare, type FlareType, type LensFlare } from '../../engine/develop/LensFlares';
import { MAX_LEAKS, newLightLeak, type LeakKind, type LightLeak } from '../../engine/develop/LightLeaks';
import { copiedEdits, copyEdits } from '../common/EditClipboard';
import { applyPreset, captureLensPreset, capturePreset, decodePresets, encodePresets, putLensPreset, type Preset, type PresetGroup } from '../../engine/develop/Presets';
import { EXTENSIONS, ExportSettingsStore, baseNameOf, fileName, type ExportSettings } from '../../engine/export/ExportSettings';
import { blobImage, type NewImage } from '../../engine/export/ImageFile';
import { FrameColors } from '../../engine/gl/DevelopRenderer';
import { PhotoSession } from '../../engine/session/PhotoSession';
import { EditHistory } from '../common/EditHistory';
import { platform } from '../../platform/platform';
import { exportInto, localFolder, saveBlob, saveExports, savesToPhotos, type OutputFolder } from '../common/files';
import { LensfunStore } from './LensfunStore';
import { PresetStore } from './PresetStore';

export interface EditorState {
  loading: boolean;
  exporting: boolean;
  /** The Auto button is working out the auto develop. */
  autoRunning: boolean;
  exportProgress: number;
  fileName: string | null;
  info: string | null;
  params: DevelopParams;
  /** As-shot defaults for the current image (reset target, WB reference). */
  defaults: DevelopParams;
  message: string | null;
  frameColor: number;
  /** The editor's open tab (Light, Color…): kept while the panel is away (Auto, Presets, a photo loading). Remembered. */
  controlsTab: ControlsTab;
  exportSettings: ExportSettings;
  presets: Preset[];
  canUndo: boolean;
  canRedo: boolean;
  previousFileName: string | null;
  /** Exposure- and shadows-aware auto denoise is active (turns off when denoise is adjusted by hand). */
  autoDenoise: boolean;
}

export const CONTROLS_TABS = ['Light', 'Color', 'Detail', 'LUTs', 'Lens'] as const;
export type ControlsTab = (typeof CONTROLS_TABS)[number];
const CONTROLS_TAB_KEY = 'rawboy.pro.tab';
// The open tab lasts for the session only: a fresh page load opens Light. Drop the value older versions saved.
try {
  localStorage.removeItem(CONTROLS_TAB_KEY);
} catch {
  // storage unavailable
}

const FRAME_KEY = 'rawboy.frame';
const loadFrame = () => {
  try {
    const i = Number(localStorage.getItem(FRAME_KEY));
    return Number.isInteger(i) && i >= 0 && i < FrameColors.length ? i : 0;
  } catch {
    return 0;
  }
};

/** RawBoy (Pro) editor state and actions (port of app-pro's EditorViewModel.kt). */
/** Whether [a] and [b] have the same denoise, colour denoise and sharpening (what Pro's Auto denoise toggle keeps). */
function sameNoise(a: DevelopParams, b: DevelopParams): boolean {
  return a.denoise === b.denoise && a.colorDenoise === b.colorDenoise && a.sharpening === b.sharpening;
}

/** Edits on their way into a sidecar. */
interface UnwrittenEdits {
  sidecar: EditsSidecar;
  fileName: string;
  params: DevelopParams;
  edits: string | null;
  failed: boolean;
  exported: boolean;
}

/** What a sidecar has about a photo. */
interface KeptEdits {
  edits: string | null;
  orientation: number | null;
}

const messageOf = (e: unknown) => (e instanceof Error ? e.message : String(e));

/**
 * [start] turned as the sidecar's `tiff:Orientation` says (RawBoy Viewer turns photos with it), on top of the file's own
 * orientation, unless RawBoy's edits turn the photo themselves (the Mac's SidecarEdits.swift).
 */
function withSidecarTurn(start: DevelopParams, defaults: DevelopParams, sidecar: number | null, file: number): DevelopParams {
  const turned = start.rotation !== defaults.rotation || start.flipHorizontal !== defaults.flipHorizontal || start.flipVertical !== defaults.flipVertical;
  if (sidecar == null || turned) return start;
  const { quarterTurns, mirrored } = Orientation.delta(file, sidecar);
  return quarterTurns === 0 && !mirrored ? start : { ...start, rotation: quarterTurns, flipHorizontal: mirrored };
}

export class ProStore {
  private _state: EditorState = {
    loading: false, exporting: false, autoRunning: false, exportProgress: 0, fileName: null, info: null,
    params: developParams(), defaults: developParams(), message: null, frameColor: loadFrame(), controlsTab: 'Light',
    exportSettings: ExportSettingsStore.load(),
    presets: PresetStore.load(),
    canUndo: false,
    canRedo: false,
    previousFileName: null,
    autoDenoise: false,
  };
  private readonly listeners = new Set<() => void>();
  /** The open photo; the pipeline state comes from it. */
  readonly session = new PhotoSession((m) => this.set({ message: m }));

  constructor() {
    // An estimated depth map focuses on its subject, unless a focus depth was already picked (it becomes the default).
    this.session.onDepthEstimated = (focus) => {
      const s = this._state;
      const untouched = s.params.depthFocus === s.defaults.depthFocus;
      this.set({ defaults: { ...s.defaults, depthFocus: focus } });
      if (untouched) this.show({ ...this._state.params, depthFocus: focus });
    };
  }
  /** Lens corrections from the Lensfun database (the Lens tab). */
  readonly lensfun = new LensfunStore(this.session);
  private frameWidth = 0;
  /** This photo's edits, for Undo and Redo. */
  private readonly history = new EditHistory<DevelopParams>();
  private openFile: File | null = null;
  /** The photo open before the current one, for "Copy previous edits". */
  private previous: { fileName: string; params: DevelopParams; defaults: DevelopParams } | null = null;
  /**
   * Finds where the edits of a photo opened without a sidecar are kept (the Windows app: beside every photo). With it
   * a photo starts from its own edits or as shot, and takes none over from the photo before, as in the Mac app.
   */
  findSidecar: ((file: File) => Promise<EditsSidecar | null>) | null = null;
  /** What a photo without saved edits starts from instead of as shot (the Windows app: Auto's develop, if it is in the batch). */
  startingEdits: ((file: File) => DevelopParams | null) | null = null;
  /** Where this photo's edits are kept (the Windows app, or opened from RawBoy Browser with Edits in sidecars on), else null. */
  private sidecar: EditsSidecar | null = null;
  private sidecarTimer = 0;
  private sidecarDirty = false;
  /** Edits not in their sidecars yet, by the sidecar's path. What can't be written stays, and is tried again with the next write. */
  private readonly unwritten = new Map<string, UnwrittenEdits>();
  private writing: Promise<void> = Promise.resolve();
  /** The params the open photo started with or was last exported with; edits past them are unsaved. */
  private savedParams: DevelopParams | null = null;

  get state() {
    return this._state;
  }

  get hasImage() {
    return this._state.fileName != null && !this._state.loading;
  }

  /** The open photo's file (for "Back to Auto"), or null. */
  get file() {
    return this.hasImage ? this.openFile : null;
  }

  /** True while the photo has edits that no export (or edits sidecar) has kept: closing the tab would lose them. */
  get hasUnsavedEdits() {
    return this.unsavedEditsOf != null;
  }

  /** The photo whose latest edits are kept nowhere, or null: the open one, or one whose sidecar couldn't be written. */
  get unsavedEditsOf(): string | null {
    if (this.hasImage && this.sidecar == null && this._state.params !== this.savedParams) return this._state.fileName;
    return [...this.unwritten.values()].find((e) => e.failed && !e.exported)?.fileName ?? null;
  }

  /** True when leaving the page would lose work: an export or Auto running, or edits not exported. */
  get leaveWarning() {
    return this._state.exporting || this._state.autoRunning || this.hasUnsavedEdits;
  }

  get busy() {
    return this._state.loading || this._state.exporting || this._state.autoRunning;
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };

  private set(patch: Partial<EditorState>) {
    this._state = { ...this._state, ...patch };
    for (const l of this.listeners) l();
  }

  consumeMessage = () => this.set({ message: null });

  showMessage = (message: string) => this.set({ message });

  /**
   * Opens [file]; [params] (from Auto's Edit in RawBoy) are the starting edits, in place of the usual carry-over. With a [sidecar]
   * (given, or found by [findSidecar]) every edit is saved to it, and without [params] the photo starts from the edits saved
   * there, if any. Where [params] take the place of saved ones, Undo brings those back.
   */
  async open(file: File, params?: DevelopParams, sidecar: EditsSidecar | null = null) {
    if (this.busy) return;
    this.flushStroke();
    this.flushHeal();
    const prev = this._state.fileName != null ? { fileName: this._state.fileName, params: this._state.params, defaults: this._state.defaults } : null;
    this.set({ loading: true });
    try {
      await this.flushSidecar();
      let unreadable: string | null = null;
      if (!sidecar && this.findSidecar) {
        try {
          sidecar = await this.findSidecar(file);
        } catch (e) {
          unreadable = `Can't save edits next to ${file.name}: ${messageOf(e)}`;
        }
      }
      let kept: KeptEdits = { edits: null, orientation: null };
      if (sidecar) {
        try {
          kept = await this.keptIn(sidecar);
        } catch (e) {
          // starts as usual, and the first edit rewrites it
          unreadable = `Couldn't read the edits in ${sidecar.name}: ${messageOf(e)}`;
        }
      }
      let restored = false;
      let replaced: DevelopParams | null = null;
      const opened = await this.session.open(file, (d) => {
        const fromSidecar = kept.edits != null ? decodeEdits(kept.edits, d) : null;
        if (params && fromSidecar) {
          if (encodeEdits(fromSidecar, d) !== encodeEdits(params, d)) replaced = fromSidecar;
          return params;
        }
        restored = fromSidecar != null;
        const start = fromSidecar ?? params ?? this.startingEdits?.(file) ?? (prev && !this.findSidecar ? this.mergeCarriedEdits(prev, d, d) : d);
        return withSidecarTurn(start, d, kept.orientation, this.session.state.lensInfo?.orientation ?? 1);
      });
      this.history.clear();
      if (replaced) this.history.record(replaced, true);
      clearTimeout(this.autoDenoiseTimer);
      this.openFile = file;
      if (prev && prev.fileName !== file.name) this.previous = prev;
      this.sidecar = sidecar;
      this.savedParams = opened.params;
      this.set({
        loading: false, fileName: file.name, info: opened.description, params: opened.params, defaults: opened.defaults,
        canUndo: replaced != null, canRedo: false, previousFileName: this.previous?.fileName ?? null, autoDenoise: false,
        message: unreadable ?? (restored ? `Edits from ${sidecar!.name}` : replaced ? 'Opened as Auto has it. Undo brings back the edits saved here before.' : this._state.message),
      });
      this.session.selectLut(opened.params.lut, (m) => this.lutFailed(opened.params.lut, m));
      const meta = this.session.metadata;
      if (meta) this.lensfun.photoOpened(meta);
      // Film tone mapper (also from Auto's Film mode, or carried over from the previous photo).
      this.session.selectFilm(opened.params.film, (m) => this.filmFailed(opened.params.film, m));
    } catch (e) {
      this.set({ loading: false, message: e instanceof Error ? e.message : 'Could not open file' });
    }
  }

  private async keptIn(sidecar: EditsSidecar): Promise<KeptEdits> {
    const unwritten = this.unwritten.get(sidecar.path);
    return { edits: unwritten ? unwritten.edits : await sidecar.read(), orientation: await sidecar.readOrientation() };
  }

  /**
   * How [file] is developed without opening it here: the open photo as it stands on screen, another one as [open] would
   * start it (its saved edits, else as shot). The answer takes the photo's as-shot defaults and its file's orientation.
   */
  async editsOf(file: File, isOpen: boolean): Promise<(defaults: DevelopParams, orientation: number) => DevelopParams> {
    if (isOpen && this.hasImage) {
      const { params } = this._state;
      return () => params;
    }
    const sidecar = await this.findSidecar?.(file);
    if (!sidecar) return (d) => d;
    const { edits, orientation } = await this.keptIn(sidecar);
    return (d, fileOrientation) => withSidecarTurn((edits != null && decodeEdits(edits, d)) || d, d, orientation, fileOrientation);
  }

  /** Edits carry over to the next file (and "Copy previous edits"). White balance only if the user changed it; rotation, flips, perspective, crop, masks, light leaks, effects, lens flares, healing spots, censor layers and AI denoise (a network run per photo: chosen per photo) never. */
  private mergeCarriedEdits(previous: { params: DevelopParams; defaults: DevelopParams }, base: DevelopParams, defaults: DevelopParams): DevelopParams {
    const p = withCrop(
      {
        ...previous.params,
        rotation: base.rotation,
        flipHorizontal: base.flipHorizontal,
        flipVertical: base.flipVertical,
        straighten: base.straighten,
        perspectiveVertical: base.perspectiveVertical,
        perspectiveHorizontal: base.perspectiveHorizontal,
        scale: base.scale,
        masks: base.masks,
        leaks: base.leaks,
        filmLeaks: base.filmLeaks,
        fx: base.fx,
        healSpots: base.healSpots,
        censor: base.censor,
        flares: base.flares,
        aiDenoise: base.aiDenoise,
        disabledSections: [],
      },
      cropOf(base),
    );
    const wbEdited = p.temperature !== previous.defaults.temperature || p.tint !== previous.defaults.tint;
    return {
      ...p,
      ...(wbEdited ? {} : { temperature: defaults.temperature, tint: defaults.tint }),
      depthFocus: defaults.depthFocus,
    };
  }

  /**
   * Copies edits from the previous photo onto the open photo as one undo step. White balance is copied only if the
   * user changed it on the previous photo; the open photo's rotation, flips, perspective, crop, masks, light leaks,
   * effects and healing spots stay.
   */
  copyPreviousEdits = () => {
    if (!this.hasImage || this.busy || !this.previous) return;
    this.flushStroke();
    this.flushHeal();
    const prev = this.previous;
    const next = this.mergeCarriedEdits(prev, this._state.params, this._state.defaults);
    if (next.film) this.lastFilm = next.film;
    this.commit(next, true);
    this.set({ message: `Copied edits from ${prev.fileName}` });
  };

  /**
   * Cmd/Ctrl+C: keeps the open photo's [groups] of edits (the preset defaults when null: not Lens, Masks, Denoise,
   * Detail or generated leaks) for pasteEdits, here or in Auto. Geometry never.
   */
  copyEdits = (groups: readonly PresetGroup[] | null = null) => {
    if (!this.hasImage || this.busy) return;
    this.flushStroke();
    this.flushHeal();
    const copied = copyEdits(this._state.params, groups ?? undefined);
    this.set({ message: copied ? `Copied ${copied.groups.length === 1 ? '1 group' : `${copied.groups.length} groups`} of edits` : 'Nothing to copy: no group chosen' });
  };

  /** Cmd/Ctrl+V: gives the open photo the copied edits as one undo step. */
  pasteEdits = () => {
    if (!this.hasImage || this.busy) return;
    const preset = copiedEdits();
    if (!preset) {
      this.set({ message: 'Nothing copied yet: press Cmd/Ctrl+C on a photo first' });
      return;
    }
    this.flushStroke();
    this.flushHeal();
    const next = applyPreset(preset, this._state.params);
    if (next.film) this.lastFilm = next.film;
    this.commit(next, true);
    this.set({ message: 'Pasted edits' });
  };

  setViewSize(width: number, height: number, frame: number) {
    this.frameWidth = frame;
    this.session.setViewSize(width, height, frame);
  }

  /** Single click in the preview: outside the photo (fit view) cycles the frame colour. Remembered. */
  onPreviewClick(x: number, y: number) {
    if (this.session.state.zoomCenter || !this.session.hasImage) return;
    if (this.session.fitToImage(x, y, this.frameWidth)) return;
    this.cycleFrameColor();
  }

  /** Next frame colour (grey, white, black), remembered in this browser. Also the D key. */
  cycleFrameColor() {
    const next = (this._state.frameColor + 1) % FrameColors.length;
    try {
      localStorage.setItem(FRAME_KEY, String(next));
    } catch {
      // not remembered
    }
    this.set({ frameColor: next });
  }

  setControlsTab = (tab: ControlsTab) => {
    this.set({ controlsTab: tab });
  };

  /** White balance picker: sets temperature and tint so the clicked spot of the preview (fit or 100% view) renders neutral grey. */
  pickWhite = async (x: number, y: number) => {
    const s = this._state;
    if (!this.hasImage || this.busy) return;
    let pick;
    try {
      pick = await this.session.pickWhite(x, y, this.frameWidth, s.defaults);
    } catch {
      return; // the photo was closed meanwhile
    }
    if (!pick || this._state.fileName !== s.fileName) return;
    if (pick.kind === 'white') this.commit({ ...this._state.params, temperature: pick.kelvin, tint: pick.tint }, true);
    else if (pick.kind === 'clipped') this.set({ message: "That spot is blown out: pick a grey that isn't clipped" });
    else this.set({ message: 'No white balance makes that spot grey' });
  };

  /** Focus depth picker: sets depthFocus (0..100) from the embedded depth map at the clicked spot of the preview. */
  pickDepth = (x: number, y: number) => {
    if (!this.hasImage || this.busy) return;
    const focus = this.session.pickDepth(x, y, this.frameWidth);
    if (focus == null) return;
    this.commit({ ...this._state.params, depthFocus: focus }, true);
    const mm = this.session.pickedMillimetres;
    if (mm) this.set({ message: mm >= 65535 ? 'Focus: far away' : `Focus: ${(mm / 1000).toFixed(mm < 10000 ? 2 : 1)} m away` });
  };

  /** Auto white balance for an area of the photo, setting temperature and tint. */
  autoWhiteBalance = (rect: CropRect, force = false) => {
    const s = this._state;
    if (!this.hasImage || this.busy) return;
    const pick = this.session.autoWhite(rect, s.defaults);
    if (!pick) return;
    if (pick.kind === 'white') this.commit({ ...s.params, temperature: pick.kelvin, tint: pick.tint }, force);
    else if (pick.kind === 'clipped') this.set({ message: "That region is blown out: pick an area that isn't clipped" });
    else this.set({ message: 'No white balance makes that area grey' });
  };

  /** Resets white balance (temperature and tint) back to the as-shot defaults. */
  resetWhiteBalance = () => {
    const d = this._state.defaults;
    this.commit({ ...this._state.params, temperature: d.temperature, tint: d.tint }, true);
  };

  /** [extra]: device pixels around the frame in the fit view (the mask tool's margin). */
  toggleZoom = (x: number, y: number, extra = 0) => this.session.toggleZoom(x, y, this.frameWidth + extra);
  pan = (dx: number, dy: number) => this.session.pan(dx, dy);
  zoomBy = (x: number, y: number, factor: number, extra = 0) => this.session.zoomBy(x, y, factor, this.frameWidth + extra);

  private autoDenoiseTimer = 0;
  private applyingAutoDenoise = false;

  /** A slider or drag: quick changes in a row are one undo step. */
  update = (params: DevelopParams) => this.commit(params, false);

  /** Applies [params] as an edit; [force] makes it its own undo step (a button, not a drag). */
  private commit(params: DevelopParams, force: boolean) {
    const stateNow = this._state;
    const before = stateNow.params;
    let next = params;
    if (stateNow.autoDenoise && !this.applyingAutoDenoise) {
      if (!sameNoise(params, before)) {
        clearTimeout(this.autoDenoiseTimer);
        this.set({ autoDenoise: false });
      } else if (params.exposure !== before.exposure || params.shadows !== before.shadows) {
        if (force) {
          clearTimeout(this.autoDenoiseTimer);
          next = this.withAutoDenoise(params);
        } else {
          this.scheduleAutoDenoise();
        }
      }
    }
    this.history.record(before, force);
    this.show(next);
  }

  /** Shows [params], loading a LUT or film stock that changed. */
  private show(params: DevelopParams) {
    const before = this._state.params;
    this.set({ params, canUndo: this.history.canUndo, canRedo: this.history.canRedo });
    this.session.setParams(effectiveParams(params, this._state.defaults));
    this.saveToSidecar();
    if (params.lut !== before.lut) this.session.selectLut(params.lut, (m) => this.lutFailed(params.lut, m));
    if (params.film !== before.film) this.session.selectFilm(params.film, (m) => this.filmFailed(params.film, m));
  }

  /** [params] with luma denoise, colour denoise and sharpening for its exposure and shadows (cached noise or ISO). */
  private withAutoDenoise(params: DevelopParams): DevelopParams {
    const noise = this.session.cachedNoise ?? NO_NOISE;
    const [denoise, colorDenoise, sharpening] = autoNoiseSettings(
      noise, this.session.iso, params.exposure, params.shadows, this._state.defaults.displaySource,
    );
    return { ...params, denoise, colorDenoise, sharpening };
  }

  /** After Undo or Redo: the toggle stays on only where the restored edit still has the auto values. */
  private keepAutoDenoise(p: DevelopParams): boolean {
    return this._state.autoDenoise && sameNoise(this.withAutoDenoise(p), p);
  }

  /** Debounces live auto-denoise updates while dragging Exposure or Shadows so WaveletDenoise doesn't thrash. */
  private scheduleAutoDenoise() {
    clearTimeout(this.autoDenoiseTimer);
    this.autoDenoiseTimer = window.setTimeout(() => this.flushAutoDenoise(), 120);
  }

  /** Applies any pending exposure/shadows auto-denoise update immediately (e.g. after drag settles or before export). */
  private flushAutoDenoise() {
    clearTimeout(this.autoDenoiseTimer);
    this.autoDenoiseTimer = 0;
    const s = this._state;
    if (!s.autoDenoise || !this.hasImage || s.defaults.displaySource) return;
    const next = this.withAutoDenoise(s.params);
    if (!sameNoise(next, s.params)) {
      this.applyingAutoDenoise = true;
      try {
        this.show(next);
      } finally {
        this.applyingAutoDenoise = false;
      }
    }
  }

  /** Toggles live exposure- and shadows-aware auto denoise (little button beside the denoise slider). */
  toggleAutoDenoise = async () => {
    const s = this._state;
    if (!this.hasImage || this.busy || s.defaults.displaySource) return;
    if (s.autoDenoise) {
      clearTimeout(this.autoDenoiseTimer);
      this.set({ autoDenoise: false });
      return;
    }
    this.set({ autoDenoise: true });
    if (this.session.cachedNoise) {
      this.applyingAutoDenoise = true;
      try {
        this.commit(this.withAutoDenoise(s.params), true);
      } finally {
        this.applyingAutoDenoise = false;
      }
      return;
    }
    const openedFile = s.fileName;
    try {
      await this.session.measureNoise();
      const now = this._state;
      if (!now.autoDenoise || now.fileName !== openedFile || now.defaults.displaySource) return;
      this.applyingAutoDenoise = true;
      try {
        this.commit(this.withAutoDenoise(now.params), true);
      } finally {
        this.applyingAutoDenoise = false;
      }
    } catch {
      this.set({ autoDenoise: false });
    }
  };

  /** Saves the edits to the sidecar once they rest for a moment (a slider drag is one write). */
  private saveToSidecar() {
    if (!this.sidecar) return;
    this.sidecarDirty = true;
    clearTimeout(this.sidecarTimer);
    this.sidecarTimer = window.setTimeout(() => void this.flushSidecar(), 800);
  }

  /** Writes edits waiting for their sidecars now; done once they are written, or can't be. */
  flushSidecar(): Promise<void> {
    clearTimeout(this.sidecarTimer);
    if (this.sidecar && this.sidecarDirty) {
      const { params, defaults, fileName } = this._state;
      this.unwritten.set(this.sidecar.path, { sidecar: this.sidecar, fileName: fileName!, params, edits: encodeEdits(params, defaults), failed: false, exported: params === this.savedParams });
    }
    this.sidecarDirty = false;
    return (this.writing = this.writing.then(() => this.writeEdits()));
  }

  private async writeEdits() {
    for (const [path, entry] of [...this.unwritten]) {
      try {
        await entry.sidecar.write(entry.edits);
        if (this.unwritten.get(path) === entry) this.unwritten.delete(path); // else newer ones came meanwhile
      } catch (e) {
        entry.failed = true;
        this.set({ message: `Couldn't save the edits to ${entry.sidecar.name}: ${messageOf(e)}` });
      }
    }
  }

  /** [params] went into an exported file. */
  keptByExport(params: DevelopParams) {
    this.savedParams = params;
    for (const entry of this.unwritten.values()) if (entry.params === params) entry.exported = true;
  }

  undo = () => {
    if (this.busy) return;
    this.flushStroke();
    clearTimeout(this.autoDenoiseTimer);
    const p = this.history.undo(this._state.params);
    if (p) {
      this.set({ autoDenoise: this.keepAutoDenoise(p) });
      this.show(p);
    }
  };

  redo = () => {
    if (this.busy) return;
    clearTimeout(this.autoDenoiseTimer);
    const p = this.history.redo(this._state.params);
    if (p) {
      this.set({ autoDenoise: this.keepAutoDenoise(p) });
      this.show(p);
    }
  };

  reset = () => {
    clearTimeout(this.autoDenoiseTimer);
    this.set({ autoDenoise: false });
    this.commit({ ...this._state.defaults, lut: null, film: null }, true);
  };

  /** The stock last chosen for the Film tone mapper, so switching back to Film brings it back. */
  private lastFilm = 'portra400';

  /** Tone mapper chips: AgX, Filmic or Sigmoid turn the film off; the film's stock is kept for next time. */
  setToneMapper = (toneMapper: DevelopParams['toneMapper']) => {
    const p = this._state.params;
    if (p.film) this.lastFilm = p.film;
    this.commit({ ...p, toneMapper, film: null }, true);
  };

  /** The Film tone mapper with stock [id] (null = off); turning it on starts at full strength. */
  selectFilm = (id: string | null) => {
    const p = this._state.params;
    if (id) this.lastFilm = id;
    this.commit({ ...p, film: id, filmAmount: id && !p.film ? 100 : p.filmAmount }, true);
  };

  /** A look picked in the look selector: [next] is the current parameters with a LUT or a film stock set (one undo step). */
  setLook = (next: DevelopParams) => {
    if (next.film) this.lastFilm = next.film;
    this.commit(next, true);
  };

  /** Film chip: the last stock (Portra 400 at first). */
  useFilm = () => this.selectFilm(this._state.params.film ?? this.lastFilm);

  /**
   * Steps through film stocks by [delta] (e.g. +1 next, -1 previous). When Film is off, the first notch turns it back
   * on at the last stock before any remaining notches step further.
   */
  stepFilm = (delta: number) => {
    if (delta === 0) return;
    const filmOff = this._state.params.film == null;
    const current = this._state.params.film ?? this.lastFilm;
    const index = FILM_STOCKS.findIndex((s) => s.id === current);
    const base = index >= 0 ? index : 0;
    const shift = filmOff ? delta - Math.sign(delta) : delta;
    const nextIndex = Math.max(0, Math.min(FILM_STOCKS.length - 1, base + shift));
    const next = FILM_STOCKS[nextIndex];
    if (next && next.id !== this._state.params.film) {
      this.selectFilm(next.id);
    }
  };

  private filmFailed(id: string | null, message: string) {
    const p = this._state.params;
    this.set({ params: p.film === id ? { ...p, film: null } : p, message });
  }

  /**
   * Auto: RawBoy Auto's develop (exposure, tone, WB, saturation, denoise, sharpening) on the current edit, without a
   * look; the LUT and everything else the user set stay. Faces steer exposure, as in Auto.
   */
  applyAuto = async () => {
    const base = this.session.state.base;
    if (!base || !this.hasImage || this.busy) return;
    this.set({ autoRunning: true });
    try {
      const skin = await this.session.skinMask();
      const noise = await this.session.measureNoise();
      const auto = autoBase(base, skin, this.session.iso, this._state.defaults, this.session.cameraMetered, noise);
      clearTimeout(this.autoDenoiseTimer);
      this.applyingAutoDenoise = true;
      try {
        this.set({ autoRunning: false, autoDenoise: !this._state.defaults.displaySource });
        this.commit(applyAuto(this._state.params, auto), true);
      } finally {
        this.applyingAutoDenoise = false;
      }
    } catch (e) {
      this.set({ autoRunning: false, message: `Auto failed: ${e instanceof Error ? e.message : String(e)}` });
    }
  };

  rotate = (quarterTurns: number) => {
    const p = this._state.params;
    // The crop turns with the picture.
    this.commit(withCrop({ ...rotatePerspective(p, quarterTurns), rotation: (((p.rotation + quarterTurns) % 4) + 4) % 4 }, rotateCrop(cropOf(p), quarterTurns)), true);
  };

  /** Mirrors the picture as shown, left-right or top-bottom ([vertical]); the crop and straighten mirror with it. */
  flip = (vertical: boolean) => this.commit(flipped(this._state.params, vertical), true);

  setCrop = (crop: CropRect) => this.update(withCrop(this._state.params, crop));

  /** Adds a gradient layer (up to MAX_LAYERS); returns its id, or null when full. */
  addLayer = (kind: MaskLayer['shape']['kind']): string | null => {
    const p = this._state.params;
    if (p.masks.length >= MAX_LAYERS) return null;
    const name = `${SHAPE_NAMES[kind]} ${p.masks.filter((l) => l.shape.kind === kind).length + 1}`;
    const layer = kind === 'linear' ? newLinearLayer(name) : kind === 'radial' ? newRadialLayer(name) : kind === 'stripe' ? newStripeLayer(name) : newBrushLayer(name);
    this.commit({ ...p, masks: [...p.masks, layer] }, true);
    return layer.id;
  };

  /** A layer's slider or handle drag; [force] for a button (undo stroke, clear). */
  updateLayer = (id: string, change: (l: MaskLayer) => MaskLayer, force = false) => {
    const p = this._state.params;
    this.commit({ ...p, masks: p.masks.map((l) => (l.id === id ? change(l) : l)) }, force);
  };

  removeLayer = (id: string) => {
    const p = this._state.params;
    this.commit({ ...p, masks: p.masks.filter((l) => l.id !== id) }, true);
    this.session.dropBrush(id);
  };

  /** Adds a light leak (up to MAX_LEAKS across hand-made and generated leaks) at image fractions [cx], [cy]; returns its id, or null when full. */
  addLeak = (kind: LeakKind = 'streak', cx = 0.5, cy = 0.5): string | null => {
    const p = this._state.params;
    if (p.leaks.length + p.filmLeaks.length >= MAX_LEAKS) return null;
    const leak = newLightLeak(cx, cy, kind);
    this.commit({ ...p, leaks: [...p.leaks, leak] }, true);
    return leak.id;
  };

  /** A leak's slider or drag; [force] for a button (shuffle shape, show/hide). */
  updateLeak = (id: string, change: (l: LightLeak) => LightLeak, force = false) => {
    const p = this._state.params;
    this.commit({ ...p, leaks: p.leaks.map((l) => (l.id === id ? change(l) : l)) }, force);
  };

  removeLeak = (id: string) => {
    const p = this._state.params;
    this.commit({ ...p, leaks: p.leaks.filter((l) => l.id !== id) }, true);
  };

  /** How many generated leaks fit: MAX_LEAKS with the hand-made ones, and the shader's MAX_FILM_LEAKS with the Censor's. */
  private filmLeakRoom = (p: DevelopParams): number =>
    Math.max(0, Math.min(MAX_LEAKS - p.leaks.length, MAX_FILM_LEAKS - censorLeakCount(p.censor)));

  /** Adds a generated film leak (sharing MAX_LEAKS with hand-made leaks); returns its id, or null when full. */
  addFilmLeak = (type?: FilmLeakType, aspect = 1.5, seed = Math.random(), shortSideSprockets = false): string | null => {
    const p = this._state.params;
    if (this.filmLeakRoom(p) <= p.filmLeaks.length) return null;
    const leak = randomFilmLeak(type, aspect, seed, p.filmLeaks.length === 0, shortSideSprockets);
    this.commit({ ...p, filmLeaks: [...p.filmLeaks, leak] }, true);
    return leak.id;
  };

  /**
   * Random in the Light leaks panel: 'any' rolls a full set of generated film leaks (fitting in the remaining
   * MAX_LEAKS slots); a chosen type rerolls the selected generated leak (or adds one when none is selected).
   */
  rollFilmLeaks = (
    type: FilmLeakType | 'any',
    aspect = 1.5,
    selectedId: string | null = null,
    seed = Math.random(),
    shortSideSprockets = false,
  ): string | null => {
    const p = this._state.params;
    const room = this.filmLeakRoom(p);
    if (room === 0) return null;
    if (type === 'any') {
      const filmLeaks = randomFilmRoll(aspect, seed, shortSideSprockets).slice(0, room);
      this.commit({ ...p, filmLeaks }, true);
      return filmLeaks[0]?.id ?? null;
    }
    const idx = selectedId ? p.filmLeaks.findIndex((l) => l.id === selectedId) : -1;
    const leak = randomFilmLeak(type, aspect, seed, idx <= 0 && p.filmLeaks.length <= 1, shortSideSprockets);
    if (idx >= 0) {
      const replaced = { ...leak, id: p.filmLeaks[idx].id };
      this.commit({ ...p, filmLeaks: p.filmLeaks.map((l, i) => (i === idx ? replaced : l)) }, true);
      return replaced.id;
    }
    if (p.filmLeaks.length < room) {
      this.commit({ ...p, filmLeaks: [...p.filmLeaks, leak] }, true);
      return leak.id;
    }
    const last = p.filmLeaks[p.filmLeaks.length - 1];
    const replaced = { ...leak, id: last.id };
    this.commit({ ...p, filmLeaks: [...p.filmLeaks.slice(0, -1), replaced] }, true);
    return replaced.id;
  };

  updateFilmLeak = (id: string, change: (l: FilmLeak) => FilmLeak, force = false) => {
    const p = this._state.params;
    this.commit({ ...p, filmLeaks: p.filmLeaks.map((l) => (l.id === id ? change(l) : l)) }, force);
  };

  removeFilmLeak = (id: string) => {
    const p = this._state.params;
    this.commit({ ...p, filmLeaks: p.filmLeaks.filter((l) => l.id !== id) }, true);
  };

  /** Starts a healing brush stroke (up to MAX_HEAL_SPOTS); false when full. Healing follows ~300 ms after the edits rest. */
  addHeal = (spot: HealSpot): boolean => {
    this.flushHeal();
    const p = this._state.params;
    if (p.healSpots.length >= MAX_HEAL_SPOTS) return false;
    this.commit({ ...p, healSpots: [...p.healSpots, spot] }, true);
    return true;
  };

  /** A stroke's slider or source drag; [force] for a button (source on/off). */
  updateHeal = (id: string, change: (s: HealSpot) => HealSpot, force = false) => {
    const p = this._state.params;
    this.commit({ ...p, healSpots: p.healSpots.map((s) => (s.id === id ? change(s) : s)) }, force);
  };

  /** Points of the stroke being painted that haven't reached the params yet (one update per frame). */
  private pendingHeal: { id: string; points: number[] } | null = null;
  private healFrame = 0;

  /** The healing brush stroke [id] grows by flat x, y image fractions [points]; part of the step addHeal started. */
  extendHeal = (id: string, points: number[]) => {
    if (this.pendingHeal && this.pendingHeal.id !== id) this.flushHeal();
    if (!this.pendingHeal) this.pendingHeal = { id, points: [] };
    this.pendingHeal.points.push(...points);
    if (!this.healFrame) this.healFrame = requestAnimationFrame(() => this.flushHeal());
  };

  endHeal = () => this.flushHeal();

  private flushHeal() {
    cancelAnimationFrame(this.healFrame);
    this.healFrame = 0;
    const pending = this.pendingHeal;
    this.pendingHeal = null;
    if (!pending || pending.points.length === 0) return;
    const params = this._state.params;
    this.show({
      ...params,
      healSpots: params.healSpots.map((s) =>
        s.id === pending.id ? { ...s, path: [...s.path, ...pending.points].slice(0, MAX_HEAL_POINTS * 2) } : s,
      ),
    });
  }

  /** Drops the stroke just begun, with no redo step (a second finger turned the press into a pinch). */
  cancelHeal = () => {
    this.flushHeal();
    const p = this.history.drop();
    if (p) this.show(p);
  };

  removeHeal = (id: string) => {
    this.flushHeal();
    const p = this._state.params;
    this.commit({ ...p, healSpots: p.healSpots.filter((s) => s.id !== id) }, true);
  };

  /**
   * Find bumps: detects the shadowed bumps on the photo's skin (small raised spots casting a shadow under side light)
   * and adds a Bump (relief) spot on each as one undo step. Returns how many were added, or null without skin.
   */
  findBumps = async (): Promise<number | null> => {
    this.flushHeal();
    const img = this.session.rawImage;
    const spots = await this.session.findBlemishes();
    if (!spots || !img || this.session.rawImage !== img) return null;
    const p = this._state.params;
    const added = bumpHealSpots(spots, img.width, img.height, p.healSpots);
    if (added.length) this.commit({ ...p, healSpots: [...p.healSpots, ...added] }, true);
    return added.length;
  };

  clearHeal = () => {
    const p = this._state.params;
    if (p.healSpots.length) this.commit({ ...p, healSpots: [] }, true);
  };

  /** Adds a light effect (up to MAX_EFFECTS) with a new random pattern, covering the whole photo of [aspect] (width / height); returns its id, or null when full. */
  addEffect = (kind: FxKind = 'lightning', aspect = 1.5, cx = 0.5, cy = 0.5): string | null => {
    const p = this._state.params;
    if (p.fx.length >= MAX_EFFECTS) return null;
    const fx = newLightEffect(kind, cx, cy, aspect);
    this.commit({ ...p, fx: [...p.fx, fx] }, true);
    return fx.id;
  };

  /** An effect's slider or drag; [force] for a button (new pattern, show/hide). */
  updateEffect = (id: string, change: (e: LightEffect) => LightEffect, force = false) => {
    const p = this._state.params;
    this.commit({ ...p, fx: p.fx.map((e) => (e.id === id ? change(e) : e)) }, force);
  };

  removeEffect = (id: string) => {
    const p = this._state.params;
    this.commit({ ...p, fx: p.fx.filter((e) => e.id !== id) }, true);
  };

  /** Adds a lens flare (up to MAX_FLARES, the Censor's included) of [type], or any, on a photo of [aspect]; returns its id, or null when full. */
  addFlare = (type?: FlareType, aspect = 1.5, seed = Math.random()): string | null => {
    const p = this._state.params;
    if (p.flares.length + censorFlareCount(p.censor) >= MAX_FLARES) return null;
    const flare = randomFlare(type, aspect, seed);
    this.commit({ ...p, flares: [...p.flares, flare] }, true);
    return flare.id;
  };

  /** A flare's slider or drag; [force] for a button (new variation, show/hide). */
  updateFlare = (id: string, change: (f: LensFlare) => LensFlare, force = false) => {
    const p = this._state.params;
    this.commit({ ...p, flares: p.flares.map((f) => (f.id === id ? change(f) : f)) }, force);
  };

  removeFlare = (id: string) => {
    const p = this._state.params;
    this.commit({ ...p, flares: p.flares.filter((f) => f.id !== id) }, true);
  };

  /** Points of the stroke being painted that haven't reached the params yet (one update per frame). */
  private pendingStroke: { layerId: string; strokeId: string; points: number[] } | null = null;
  private strokeFrame = 0;

  beginStroke = (layerId: string, stroke: BrushStroke) => {
    this.flushStroke();
    this.updateLayer(layerId, (l) => ({ ...l, strokes: [...l.strokes, stroke] }), true);
  };

  extendStroke = (layerId: string, strokeId: string, points: number[]) => {
    const p = this.pendingStroke;
    if (p && (p.layerId !== layerId || p.strokeId !== strokeId)) this.flushStroke();
    if (!this.pendingStroke) this.pendingStroke = { layerId, strokeId, points: [] };
    this.pendingStroke.points.push(...points);
    if (!this.strokeFrame) this.strokeFrame = requestAnimationFrame(() => this.flushStroke());
  };

  endStroke = () => this.flushStroke();

  private flushStroke() {
    cancelAnimationFrame(this.strokeFrame);
    this.strokeFrame = 0;
    const p = this.pendingStroke;
    this.pendingStroke = null;
    if (!p || p.points.length === 0) return;
    // Part of the step beginStroke started, however slow the stroke.
    const params = this._state.params;
    this.show({
      ...params,
      masks: params.masks.map((l) =>
        l.id !== p.layerId ? l : { ...l, strokes: l.strokes.map((s) => (s.id === p.strokeId ? { ...s, points: [...s.points, ...p.points] } : s)) },
      ),
    });
  }

  /** Drops the stroke just begun, with no redo step (a second finger turned it into a pinch; EditorViewModel.cancelStroke). */
  cancelStroke = () => {
    this.flushStroke();
    const p = this.history.drop();
    if (p) this.show(p);
  };

  undoStroke = (layerId: string) => {
    this.flushStroke();
    this.updateLayer(layerId, (l) => ({ ...l, strokes: l.strokes.slice(0, -1) }), true);
  };

  clearBrush = (layerId: string) => this.updateLayer(layerId, (l) => ({ ...l, strokes: [] }), true);

  /** Whether another layer can have the light look [effect]: the shader draws MAX_FILM_LEAKS leaks and MAX_FLARES flares, the Light tool's included. */
  censorRoom = (effect: CensorEffect): boolean => {
    const p = this._state.params;
    if (effect === 'leak') return p.filmLeaks.length + censorLeakCount(p.censor) < MAX_FILM_LEAKS;
    if (effect === 'flare') return p.flares.length + censorFlareCount(p.censor) < MAX_FLARES;
    return true;
  };

  /** Adds a censor layer (up to MAX_CENSOR_LAYERS); returns its id, or null when full. */
  addCensor = (effect: CensorEffect = 'blur'): string | null => {
    const p = this._state.params;
    if (p.censor.length >= MAX_CENSOR_LAYERS || !this.censorRoom(effect)) return null;
    const layer = newCensorLayer(effect);
    this.commit({ ...p, censor: [...p.censor, layer] }, true);
    return layer.id;
  };

  /** A censor layer's slider or handle drag; [force] for a button. */
  updateCensor = (id: string, change: (l: CensorLayer) => CensorLayer, force = false) => {
    this.flushCensorStroke();
    const p = this._state.params;
    this.commit({ ...p, censor: p.censor.map((l) => (l.id === id ? change(l) : l)) }, force);
  };

  removeCensor = (id: string) => {
    this.flushCensorStroke();
    const p = this._state.params;
    this.commit({ ...p, censor: p.censor.filter((l) => l.id !== id) }, true);
    this.session.dropBrush(id);
  };

  /** Points (and pen widths) of the censor stroke being painted that haven't reached the params yet (one update per frame). */
  private pendingCensor: { layerId: string; strokeId: string; points: number[]; widths: number[] } | null = null;
  private censorFrame = 0;

  /** Starts a stroke (one undo step for the whole stroke); false when the layer is full. */
  beginCensorStroke = (layerId: string, stroke: CensorStroke): boolean => {
    this.flushCensorStroke();
    const layer = this._state.params.censor.find((l) => l.id === layerId);
    if (!layer || layer.strokes.length >= MAX_CENSOR_STROKES) return false;
    this.updateCensor(layerId, (l) => withCover(l, { ...l, strokes: [...l.strokes, stroke] }), true);
    return true;
  };

  /** [widths]: one per point when the stroke has pen widths, else empty. */
  extendCensorStroke = (layerId: string, strokeId: string, points: number[], widths: number[] = []) => {
    const p = this.pendingCensor;
    if (p && (p.layerId !== layerId || p.strokeId !== strokeId)) this.flushCensorStroke();
    if (!this.pendingCensor) this.pendingCensor = { layerId, strokeId, points: [], widths: [] };
    this.pendingCensor.points.push(...points);
    this.pendingCensor.widths.push(...widths);
    if (!this.censorFrame) this.censorFrame = requestAnimationFrame(() => this.flushCensorStroke());
  };

  endCensorStroke = () => this.flushCensorStroke();

  private flushCensorStroke() {
    cancelAnimationFrame(this.censorFrame);
    this.censorFrame = 0;
    const p = this.pendingCensor;
    this.pendingCensor = null;
    if (!p || p.points.length === 0) return;
    const params = this._state.params;
    this.show({
      ...params,
      censor: params.censor.map((l) =>
        l.id !== p.layerId
          ? l
          : {
              ...l,
              strokes: l.strokes.map((s) => {
                if (s.id !== p.strokeId) return s;
                const room = MAX_CENSOR_POINTS * 2 - s.points.length;
                if (room <= 0) return s;
                const pts = p.points.slice(0, room);
                return {
                  ...s,
                  points: [...s.points, ...pts],
                  ...(s.widths ? { widths: [...s.widths, ...p.widths.slice(0, pts.length / 2)] } : {}),
                };
              }),
            },
      ),
    });
  }

  /** Drops the stroke just begun, with no redo step (a second finger turned it into a pinch). */
  cancelCensorStroke = () => {
    this.flushCensorStroke();
    const p = this.history.drop();
    if (p) this.show(p);
  };

  /** Puts shapes on a layer (one undo step); false when it can't take them all. */
  addCensorShapes = (layerId: string, ...shapes: CensorShape[]): boolean => {
    const layer = this._state.params.censor.find((l) => l.id === layerId);
    if (!layer || layer.shapes.length + shapes.length > MAX_CENSOR_SHAPES) return false;
    this.updateCensor(layerId, (l) => withCover(l, { ...l, shapes: [...l.shapes, ...shapes] }), true);
    return true;
  };

  removeCensorShape = (layerId: string, shapeId: string) =>
    this.updateCensor(layerId, (l) => ({ ...l, shapes: l.shapes.filter((s) => s.id !== shapeId) }), true);

  undoCensorStroke = (layerId: string) => this.updateCensor(layerId, (l) => ({ ...l, strokes: l.strokes.slice(0, -1) }), true);

  clearCensor = (layerId: string) => this.updateCensor(layerId, (l) => ({ ...l, strokes: [], shapes: [] }), true);

  private setPresets(presets: Preset[]) {
    this.set({ presets });
    if (!PresetStore.save(presets)) this.set({ message: 'Could not save presets in this browser' });
  }

  /** Saves the current edits of groups as a new preset. */
  savePreset = (name: string, groups: PresetGroup[]) =>
    this.setPresets([...this._state.presets, capturePreset(name, this._state.params, groups, this.session.state.lensInfo.lensName)]);

  /**
   * Saves the Lens tab's settings as the lens preset called name for this photo's lens (replacing the one saved for it
   * before; with no lens name, as manual lenses record, the one of that name); the Auto tab applies it to every photo
   * taken with that lens, or to the photos given it by name.
   */
  saveLensPreset = (name = '') => {
    const lensPreset = captureLensPreset(this._state.params, this.session.state.lensInfo.lensName, name);
    this.putLensPresets([lensPreset]);
    this.set({ message: `Saved lens preset ${lensPreset.name}` });
  };

  /** Keeps lens presets in place of those for the same lenses (Auto's lens preset files come here too). */
  putLensPresets = (lensPresets: readonly Preset[]) => this.setPresets(lensPresets.reduce(putLensPreset, this._state.presets));

  /** Overwrites a preset's values with the current edits (same groups). */
  updatePreset = (id: string) =>
    this.setPresets(this._state.presets.map((p) => (p.id === id ? { ...capturePreset(p.name, this._state.params, p.groups, p.lens ?? this.session.state.lensInfo.lensName), id } : p)));

  renamePreset = (id: string, name: string) =>
    this.setPresets(this._state.presets.map((p) => (p.id === id ? { ...p, name: name.trim() } : p)));

  deletePreset = (id: string) => this.setPresets(this._state.presets.filter((p) => p.id !== id));

  deletePresets = (ids: Set<string> | string[]) => {
    const set = ids instanceof Set ? ids : new Set(ids);
    this.setPresets(this._state.presets.filter((p) => !set.has(p.id)));
  };

  /** Applies the preset's groups to the current photo; a LUT goes through selectLut (load, error message). */
  applyPreset = (preset: Preset) => {
    this.flushStroke();
    this.flushHeal();
    if (preset.groups.includes('denoise')) {
      clearTimeout(this.autoDenoiseTimer);
      this.set({ autoDenoise: false });
    }
    this.commit(applyPreset(preset, this._state.params), true);
    this.set({ message: `Applied ${preset.name}` });
  };

  async importPresets(file: File) {
    try {
      const added = decodePresets(await file.text());
      this.setPresets([...this._state.presets, ...added]);
      this.set({ message: added.length === 1 ? `Imported ${added[0].name}` : `Imported ${added.length} presets` });
    } catch {
      this.set({ message: 'Not a RawBoy preset file' });
    }
  }

  /** Downloads presets (one, or all) as a preset file. */
  exportPresets = (presets: Preset[]) => {
    const name = presets.length === 1 ? `${presets[0].name}.rawboy.json` : 'RawBoy presets.rawboy.json';
    saveBlob(name, new Blob([encodePresets(presets)], { type: 'application/json' }));
  };

  /** null = "No LUT". */
  selectLut = (id: string | null) => this.commit({ ...this._state.params, lut: id }, true);

  private lutFailed(id: string | null, message: string) {
    const p = this._state.params;
    this.set({ params: p.lut === id ? { ...p, lut: null } : p, message });
  }

  /** Saves as a download (Photos on iOS), or into [folder] (Google Drive). */
  async export(settings: ExportSettings, folder: OutputFolder | null = null) {
    if (!this.session.hasImage || this.busy) return;
    this.flushAutoDenoise();
    const current = this._state;
    ExportSettingsStore.save(settings);
    const exported = current.params;
    this.set({ exporting: true, exportProgress: 0, exportSettings: settings });
    try {
      const run = <T>(newImage: NewImage<T>) =>
        this.session.export(current.params, current.defaults, settings, (f) => this.set({ exportProgress: f }), newImage);
      const nameFor = (counter: number) => fileName(baseNameOf(current.fileName ?? 'image'), EXTENSIONS[settings.format], counter, { suffix: 'rawboy' });
      const downloads = folder ? null : await platform().downloads?.();
      folder ??= downloads ? localFolder(downloads) : null;
      if (folder) {
        const name = await exportInto(folder, nameFor, run);
        this.keptByExport(exported);
        return this.set({ exporting: false, message: `Saved ${name} to ${folder.name}` });
      }
      const name = nameFor(0);
      await saveExports([{ name, blob: await run(blobImage) }], name);
      this.keptByExport(exported);
      // On iOS the Save to Photos sheet comes up instead.
      this.set({ exporting: false, message: savesToPhotos() ? null : `Saved ${name}` });
    } catch (e) {
      this.set({ exporting: false, message: `Export failed: ${e instanceof Error ? e.message : String(e)}` });
    }
  }
}
