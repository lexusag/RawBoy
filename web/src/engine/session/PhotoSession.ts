import { NO_NOISE, cameraMetered, type NoiseLevel } from '../auto/analysis/AutoTone';
import { WhiteBalance } from '../color/WhiteBalance';
import { WhitePicker, type WhitePick } from '../color/WhitePicker';
import { BrushRaster, makeGuide, type BrushGuide } from '../develop/BrushRaster';
import type { CensorLayer } from '../develop/Censor';
import { CensorRaster } from '../develop/CensorRaster';
import type { CensorLookup } from '../gl/CensorPass';
import type { CropRect } from '../develop/CropMath';
import { developParams, effectiveColorDenoise, type DevelopParams } from '../develop/DevelopParams';
import { effectiveParams } from '../develop/EditSections';
import { healKey, packHealStrokes, type HealSpot } from '../develop/HealSpots';
import { maxLayerRetouch, type MaskLayer } from '../develop/Masks';
import { exportImage } from '../export/Exporter';
import type { ExportSettings } from '../export/ExportSettings';
import type { NewImage } from '../export/ImageFile';
import { FilmStocks, type FilmData } from '../film/FilmStocks';
import { scatterBloomTail } from '../gl/BloomTail';
import { BOKEH_SOURCE_MAX_DIMENSION } from '../gl/BokehTexture';
import { FLARE_SOURCE_MAX_DIMENSION, makeFlareSource } from '../gl/FlareSource';
import type { BloomSources, PreviewImage } from '../gl/PreviewImage';
import { WAVELET_DENOISE_MARGIN } from '../gl/WaveletDenoise';
import { AI_DENOISE_MARGIN } from '../retouch/AiDenoiser';
import { ShaderParams, WIDE_DENOISE_MARGIN, wideDenoise, type BrushLookup } from '../gl/ShaderParams';
import { ZoomMath, contains, rect, type DetailTile, type PixelRect } from '../gl/Zoom';
import type { DepthMapData, PhotoMetadata } from '../../worker/protocol';
import { LensInfo, type RadialVignette, type Warp } from '../lens/LensInfo';
import { LensTransform } from '../lens/LensTransform';
import type { LutData } from '../lut/LutData';
import { loadLutCached } from '../lut/LutRepository';
import { RawImage } from '../raw/RawImage';
import { shotInfoLine } from '../raw/ShotInfo';
import {
  composeRetouchMap,
  hasModularRetouch,
  portraitBasis,
  retouchMap,
  retouchWeightsFromMaster,
  retouchWeightsKey,
  retouchWeightsOf,
  type PortraitBasis,
  type PortraitWeights,
  type RetouchMap,
} from '../retouch/PortraitRetouch';
import { segmentSkin } from '../retouch/SkinSegmenter';
import { estimateDepth } from '../retouch/DepthEstimator';
import type { SkinMask } from '../retouch/SkinMask';
import { halfToFloat } from '../util/half';
import { detectFisheyeCircle } from '../lens/FisheyeCircle';

/** On-screen preview size; WebGL2 guarantees 2048 px textures. */
export const PREVIEW_MAX_DIMENSION = 2048;
export const BASE_MAX_DIMENSION = 512;
export const BLOOM_TAIL_MAX_DIMENSION = 64;

export type SkinState = { kind: 'notComputed' } | { kind: 'computing' } | { kind: 'ready'; mask: SkinMask } | { kind: 'failed' };

export interface BlemishState {
  working: boolean;
  /** Spots currently healed in the image. */
  healed: number;
  /** Candidates found on this photo. */
  detected: number;
}

export interface SessionState {
  preview: PreviewImage | null;
  /** Original unhealed preview captured on open, so Before/After compare shows unhealed pixels. */
  unhealedPreview: PreviewImage | null;
  /** ~512 px copy of the whole image: the wide blur behind high-pass contrast. */
  base: PreviewImage | null;
  /** Highlight-boosted small copies that bloom scatters light from. */
  bloomSources: BloomSources | null;
  /** Whole-image copy the lens blur starts from; made the first time a layer or depth map blurs. */
  bokehSource: PreviewImage | null;
  /** What the anamorphic flare scatters from (FlareSource); made the first time the flare is on. */
  flareSource: PreviewImage | null;
  /** Portrait blur's depth map: from a RawBoy Camera DNG ("RBDP" trailer) or estimated ([depth]); null until there is one. */
  depthMap: DepthMapData | null;
  /** Where [depthMap] comes from: 'file', 'estimating' (the AI estimate is being made), 'ai', 'failed', or 'none' yet. */
  depth: 'none' | 'file' | 'estimating' | 'ai' | 'failed';
  skin: SkinState;
  blemish: BlemishState;
  /** Resolved donor anchor (image fractions) per heal spot id, including auto-source spots. */
  resolvedHealSources: ReadonlyMap<string, readonly [number, number]>;
  /** Portrait retouch's map for the preview (null until made, or with no face), and whether one is being made. */
  retouchMap: RetouchMap | null;
  retouchWorking: boolean;
  /** Centre of the 100% view in full-resolution pixels; null = fit to view. */
  zoomCenter: [number, number] | null;
  /** Device pixels per full-resolution pixel while zoomed: 1 = 100%, others from the web's wheel zoom. */
  zoomScale: number;
  /** Full-resolution region around the zoom centre, uploaded for the 100% view. */
  detail: DetailTile | null;
  lensInfo: LensInfo;
  /** The loaded LUT for the selected id (null while loading or when none is selected). */
  lutData: LutData | null;
  /** The loaded film stock for the selected id (null while loading or when none is selected). */
  filmData: FilmData | null;
}

/** What [open] found in the file. */
export interface Opened {
  description: string;
  defaults: DevelopParams;
  params: DevelopParams;
}

/** A decoded photo with its previews, not yet shown ([PhotoSession.prepare]). */
export interface Prepared {
  img: RawImage;
  preview: PreviewImage;
  base: PreviewImage;
  bloom: BloomSources;
}

/** The file's own white balance and depth focus as slider defaults; everything else untouched. */
export function asShotDefaults(image: RawImage): DevelopParams {
  const base = asShotDefaultsOf(image.asShotWhite, image.displayReferred, image.clipLevel);
  if (!image.depthMap) return base;
  return { ...base, depthFocus: Math.round(Math.min(1, Math.max(0, image.depthMap.focusDepth)) * 100) };
}

/** [asShotDefaults] from what it reads of the image (RawBoy Auto keeps these for photos it analysed before). */
export function asShotDefaultsOf(asShotWhite: readonly number[], displayReferred: boolean, clipLevel: number): DevelopParams {
  const [kelvin, tint] = WhiteBalance.tempTintFromXY(asShotWhite[0], asShotWhite[1]);
  return developParams({ temperature: kelvin, tint, displaySource: displayReferred, clipLevel });
}

/** The highlight-boosted halo (512 px) and tail (64 px, already scattered) copies bloom scatters light from. */
export async function bloomSourcesOf(image: RawImage): Promise<BloomSources> {
  return {
    halo: await image.createPreview(BASE_MAX_DIMENSION, true),
    tail: scatterBloomTail(await image.createPreview(BLOOM_TAIL_MAX_DIMENSION, true)),
  };
}

const delay = (ms: number) => new Promise((r) => setTimeout(r, ms));

/**
 * One open photo and everything the develop pipeline needs for it (port of session/PhotoSession.kt): the decoded
 * raw, its preview and whole-image textures, skin mask, blemish healing, the 100% view's tiles, LUTs and export.
 * Holds no UI state; apps keep their own and pass the current [DevelopParams] in through [setParams].
 * Observers subscribe to [state] changes.
 */
export class PhotoSession {
  private _state: SessionState = {
    preview: null,
    unhealedPreview: null,
    base: null,
    bloomSources: null,
    bokehSource: null,
    flareSource: null,
    depthMap: null,
    depth: 'none',
    skin: { kind: 'notComputed' },
    blemish: { working: false, healed: 0, detected: 0 },
    resolvedHealSources: new Map(),
    retouchMap: null,
    retouchWorking: false,
    zoomCenter: null,
    zoomScale: 1,
    detail: null,
    lensInfo: LensInfo.none(),
    lutData: null,
    filmData: null,
  };
  private readonly listeners = new Set<() => void>();
  private image: RawImage | null = null;
  private params: DevelopParams = developParams();
  /** The skin segmentation in progress or done, so the Auto button can wait for it. */
  private skinJob: Promise<void> | null = null;
  /** The lens blur's source copy being made, so export can wait for it. */
  private bokehJob: Promise<void> | null = null;
  private flareJob: Promise<void> | null = null;
  /** The healing pass in progress, so export waits for restored or newly painted strokes. */
  private blemishJob: Promise<void> | null = null;
  private depthJob: Promise<void> | null = null;
  /**
   * Serialises heal runs: each one patches the previews it finds in the state after healing, so a run must not start
   * before the previous one has stored its patched previews, or that run's area would show unhealed pixels again.
   */
  private healChain: Promise<void> = Promise.resolve();
  private viewWidth = 0;
  private viewHeight = 0;
  /** The middle of the photo's view, device pixels. */
  get viewCentre(): [number, number] {
    return [this.viewWidth / 2, this.viewHeight / 2];
  }
  /** The frame the zoomed view keeps around the photo, device pixels (ZoomMath's [frame]). */
  private viewFrame = 0;
  private tileLoading = false;
  private selectedLut: string | null = null;
  private selectedFilm: string | null = null;
  /** (x, y, radius, score) per candidate, most obvious first; detected once per photo. */
  private blemishSpots: Float32Array | null = null;
  /** What the full-resolution image is healed with now: the automatic spots' count and the healing brush's spots (healKey). */
  private healedKey = '';
  /** Painted masks by layer id (see brushRaster). */
  private readonly brushes = new Map<string, BrushRaster>();
  /** Censor layers' painted coverage by layer id (see censorRaster). */
  private readonly censorRasters = new Map<string, CensorRaster>();
  private guide: BrushGuide | null = null;
  private guideSource: PreviewImage | null = null;
  /** Bumped to cancel a pending blemish run. */
  private blemishRun = 0;
  private lensCache: { key: unknown[]; crop: number[]; lens: LensTransform } | null = null;
  /** Bumped to cancel a pending Portrait retouch analysis; cached per-preview basis + last composed key. */
  private retouchRun = 0;
  private retouchBasis: { preview: PreviewImage; basis: PortraitBasis | null } | null = null;
  private retouchFor: { preview: PreviewImage; key: string } | null = null;
  /**
   * One Stage 1 analysis at a time: slider events (no debounce) and heals each asked for a new one, and the worker
   * queued them all. A request made meanwhile only marks [retouchAgain]; the running one checks again when it ends.
   */
  private retouchPending = false;
  /** Small heals skip rebuilding the bloom copies while bloom and film are off; they are made again when one turns on. */
  private bloomStale = false;
  private retouchAgain = false;

  /** [onMessage]: soft failures to show the user (e.g. skin detection failing). */
  constructor(private readonly onMessage: (message: string) => void) {}

  get state(): SessionState {
    return this._state;
  }

  subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  };

  private update(patch: Partial<SessionState>) {
    this._state = { ...this._state, ...patch };
    for (const l of this.listeners) l();
  }

  get hasImage() {
    return this.image != null;
  }

  /** ISO of the open photo, 0 if unknown or nothing is open. */
  get iso() {
    return this.image?.iso ?? 0;
  }

  /** Cached noise level for the currently open image; cleared when another photo opens or closes. */
  private measuredNoise: NoiseLevel | null = null;

  /** Cached noise level if already measured for this photo, else null. */
  get cachedNoise(): NoiseLevel | null {
    return this.measuredNoise;
  }

  /** The open photo's measured noise (see RawImage.measureNoise); cached per photo. */
  async measureNoise(): Promise<NoiseLevel> {
    if (this.measuredNoise) return this.measuredNoise;
    const img = this.image;
    if (!img) return NO_NOISE;
    const n = await img.measureNoise();
    if (this.image === img) this.measuredNoise = n;
    return n;
  }

  /** Whether the open photo carries the camera's own exposure (see AutoTone's cameraMetered). */
  get cameraMetered() {
    const img = this.image;
    return img != null && cameraMetered(img.metadata.make, img.baselineExposure);
  }

  /** Starts skin segmentation immediately (e.g. when the user turns on "Show skin mask"). */
  requestSkinMask() {
    this.ensureSkinMask(true);
  }

  /** The skin mask, computed now if it hasn't been (for face metering); null if there is none or it failed. */
  async skinMask(): Promise<SkinMask | null> {
    this.ensureSkinMask(true);
    await this.skinJob;
    const s = this._state.skin;
    return s.kind === 'ready' ? s.mask : null;
  }

  /**
   * Blemish candidates on the photo as it stands (rawboy::detectBlemishes: (x, y, radius, score) per spot, a negative
   * radius = a shadowed bump), for the Heal brush's Find bumps; null without skin. Runs under the heal lock, so it
   * sees the photo with the current strokes healed, never half-way through a heal.
   */
  async findBlemishes(): Promise<Float32Array | null> {
    const img = this.image;
    const mask = await this.skinMask();
    if (!img || this.image !== img || !mask?.hasSkin) return null;
    let spots: Float32Array | null = null;
    await this.withHealLock(async () => {
      if (this.image === img) spots = await img.detectBlemishes(mask);
    });
    return spots;
  }

  get rawImage(): RawImage | null {
    return this.image;
  }

  /**
   * Decodes [file] and swaps it in. [initialParams] maps the file's as-shot defaults to the params to start with
   * (e.g. carrying edits over from the previous photo). Throws on failure; the previous photo stays open then.
   */
  async open(file: Blob, initialParams: (defaults: DevelopParams) => DevelopParams): Promise<Opened> {
    return this.adopt(await this.prepare(file), initialParams);
  }

  /**
   * Decodes [file] and builds its previews without touching the open photo, so the next photo can be ready before it
   * is shown (hand it to [adopt], or [RawImage.close] [Prepared.img] if it isn't needed). Holds a second full-resolution image.
   */
  async prepare(file: Blob): Promise<Prepared> {
    const img = await RawImage.open(file);
    try {
      return {
        img,
        preview: await img.createPreview(PREVIEW_MAX_DIMENSION),
        base: await img.createPreview(BASE_MAX_DIMENSION),
        bloom: await bloomSourcesOf(img),
      };
    } catch (e) {
      img.close();
      throw e;
    }
  }

  /** Swaps in a photo made by [prepare] (what [open] does after decoding). */
  adopt(prepared: Prepared, initialParams: (defaults: DevelopParams) => DevelopParams): Opened {
    const img = prepared.img;
    const loaded = prepared;
    // A circular fisheye's picture circle, for the Fisheye sliders' Auto circle.
    img.lens.fisheyeCircle = detectFisheyeCircle(loaded.base);
    this.exitZoom();
    this.image?.close();
    this.image = img;
    this.measuredNoise = null;
    this.blemishRun++;
    this.blemishJob = null;
    this.blemishSpots = null;
    this.healedKey = '';
    this.brushes.clear();
    this.censorRasters.clear();
    this.guide = null;
    this.retouchRun++;
    this.retouchBasis = null;
    this.bloomStale = false;
    this.retouchFor = null;
    const defaults = asShotDefaults(img);
    this.update({
      lensInfo: img.lens,
      preview: loaded.preview,
      unhealedPreview: loaded.preview,
      base: loaded.base,
      bloomSources: loaded.bloom,
      bokehSource: null,
      flareSource: null,
      depthMap: img.depthMap,
      depth: img.depthMap ? 'file' : 'none',
      skin: { kind: 'notComputed' },
      blemish: { working: false, healed: 0, detected: 0 },
      resolvedHealSources: new Map(),
      retouchMap: null,
      retouchWorking: false,
    });
    this.params = initialParams(defaults);
    this.ensureSkinMask();
    if (healSpotsOf(this.params).length) this.scheduleBlemishes(0); // restored from a sidecar
    this.ensureDepthMap();
    this.ensureBokehSource();
    this.ensureFlareSource();
    // Camera and exposure (ISO, shutter, aperture, focal length); the decoder's summary if none of it is known.
    return { description: shotInfoLine(img.camera, img.metadata) || img.description, defaults, params: this.params };
  }

  /** Applies new slider values: starts skin detection / blemish healing and keeps the zoom tile valid. */
  setParams(newParams: DevelopParams) {
    const before = this.params;
    this.params = newParams;
    const nextW = effectiveRetouchWeights(newParams);
    const prevW = effectiveRetouchWeights(before);
    if (newParams.skinRetouch > 0 || newParams.blemishRemoval > 0 || newParams.bumpRemoval > 0 || nextW != null) this.ensureSkinMask();
    if (newParams.blemishRemoval !== before.blemishRemoval || newParams.bumpRemoval !== before.bumpRemoval || healKey(healSpotsOf(newParams)) !== healKey(healSpotsOf(before))) this.scheduleBlemishes();
    if (weightsKeyOf(nextW) !== weightsKeyOf(prevW)) this.scheduleRetouch();
    if (this.bloomStale && (newParams.bloom > 0 || newParams.film != null)) this.refreshBloom();
    this.ensureDepthMap();
    this.ensureBokehSource();
    this.ensureFlareSource();
    // A 90 degree turn or a new crop changes the output shape, and a flip moves the content, so the zoom position
    // no longer applies.
    const cropChanged =
      newParams.cropLeft !== before.cropLeft || newParams.cropTop !== before.cropTop ||
      newParams.cropRight !== before.cropRight || newParams.cropBottom !== before.cropBottom;
    const flipChanged = newParams.flipHorizontal !== before.flipHorizontal || newParams.flipVertical !== before.flipVertical;
    if (newParams.rotation !== before.rotation || cropChanged || flipChanged) this.exitZoom();
    else this.recheckZoomTile();
  }

  /**
   * The painted mask of [layer] brought up to its strokes (incrementally while a stroke grows), or null without
   * strokes. Rasters are the preview's size and live as long as the photo.
   */
  brushRaster(layer: MaskLayer): BrushRaster | null {
    const preview = this._state.preview;
    if (layer.strokes.length === 0 || !preview) {
      this.brushes.delete(layer.id);
      return null;
    }
    let r = this.brushes.get(layer.id);
    if (!r || r.width !== preview.width || r.height !== preview.height) {
      r = new BrushRaster(preview.width, preview.height, () => this.brushGuide(preview));
      this.brushes.set(layer.id, r);
    }
    r.sync(layer.strokes);
    return r;
  }

  /** Forgets a deleted layer's painted mask. */
  dropBrush(layerId: string) {
    this.brushes.delete(layerId);
    this.censorRasters.delete(layerId);
  }

  /**
   * The painted coverage of censor [layer] brought up to its strokes (only the changed spans while a stroke grows), or
   * null without strokes. Rasters are the preview's size and live as long as the photo.
   */
  censorRaster(layer: CensorLayer): CensorRaster | null {
    const preview = this._state.preview;
    if (layer.strokes.length === 0 || !preview) {
      this.censorRasters.delete(layer.id);
      return null;
    }
    let r = this.censorRasters.get(layer.id);
    if (!r || r.width !== preview.width || r.height !== preview.height) {
      r = new CensorRaster(preview.width, preview.height);
      this.censorRasters.set(layer.id, r);
    }
    r.sync(layer.strokes);
    return r;
  }

  /** Auto mask guide, made from the preview the first time an Auto mask stroke needs it. */
  private brushGuide(preview: PreviewImage): BrushGuide {
    if (!this.guide || this.guideSource !== preview) {
      this.guide = makeGuide(preview);
      this.guideSource = preview;
    }
    return this.guide;
  }

  /** Uniforms for [p] with this photo's current textures. */
  shaderParams(
    p: DevelopParams,
    defaults: DevelopParams,
    lut: LutData | null = this._state.lutData,
    maskView: string | null = null,
    film: FilmData | null = this._state.filmData,
    retouch: RetouchMap | null = this._state.retouchMap,
    checkView = 0,
    censorView = false,
  ): ShaderParams {
    const s = this._state;
    p = effectiveParams(p, defaults);
    return ShaderParams.from(
      p, defaults, lut, this.lensFor(p), s.base, s.bloomSources, s.skin.kind === 'ready' ? s.skin.mask : null, 1, 1, maskView,
      (l) => this.brushRaster(l), film, s.bokehSource, s.flareSource, retouch, s.depthMap,
      (l) => this.censorRaster(l), s.preview, checkView, censorView,
    );
  }

  /**
   * Hears the focus depth (0..100) of a depth map estimated for the open photo, so the app can focus on the subject
   * while the user hasn't picked a focus depth.
   */
  onDepthEstimated: ((focus: number) => void) | null = null;

  /**
   * Estimates a depth map ([estimateDepth]) once Portrait blur is raised on a photo that has none of its own. Waits
   * for the skin segmentation, whose person mask keeps glasses from reading as background.
   */
  private ensureDepthMap(p: DevelopParams = this.params) {
    const img = this.image;
    const base = this._state.base;
    if (!img || !base || (p.depthBlur ?? 0) <= 0 || this._state.depth !== 'none') return;
    this.update({ depth: 'estimating' });
    this.depthJob = (async () => {
      try {
        const person = (await this.skinMask())?.person ?? null;
        if (this.image !== img) return;
        const map = await estimateDepth(base, person);
        if (this.image !== img) return;
        this.update({ depthMap: map, depth: 'ai' });
        this.ensureBokehSource();
        this.onDepthEstimated?.(Math.round(Math.min(1, Math.max(0, map.focusDepth)) * 100));
      } catch (e) {
        if (this.image !== img) return;
        this.onMessage(`Depth estimate failed: ${e instanceof Error ? e.message : String(e)}`);
        this.update({ depth: 'failed' });
      }
    })();
  }

  /** Makes the lens blur's source copy once a mask layer of [p] or portrait depth blur blurs (see BokehTexture). */
  private ensureBokehSource(p: DevelopParams = this.params) {
    const img = this.image;
    if (!img || this._state.bokehSource || this.bokehJob) return;
    const layerBlurs = p.masks.some((l) => l.enabled && l.opacity > 0 && l.adjust.lensBlur > 0);
    const depthBlurs = (p.depthBlur ?? 0) > 0 && this._state.depthMap != null;
    if (!layerBlurs && !depthBlurs) return;
    this.bokehJob = (async () => {
      try {
        const source = await img.createPreview(BOKEH_SOURCE_MAX_DIMENSION);
        if (this.image === img) this.update({ bokehSource: source });
      } catch (e) {
        this.onMessage(`Lens blur failed: ${e instanceof Error ? e.message : String(e)}`);
      } finally {
        this.bokehJob = null;
      }
      if (this.image !== img) this.ensureBokehSource(); // another photo opened meanwhile
    })();
  }

  /** Makes the anamorphic flare's source once the flare is on (see FlareSource). */
  private ensureFlareSource(p: DevelopParams = this.params) {
    const img = this.image;
    if (!img || this._state.flareSource || this.flareJob || p.anamorphic <= 0) return;
    this.flareJob = (async () => {
      try {
        const source = makeFlareSource(await img.createPreview(FLARE_SOURCE_MAX_DIMENSION, true));
        if (this.image === img) this.update({ flareSource: source });
      } catch (e) {
        this.onMessage(`Anamorphic flare failed: ${e instanceof Error ? e.message : String(e)}`);
      } finally {
        this.flareJob = null;
      }
      if (this.image !== img) this.ensureFlareSource(); // another photo opened meanwhile
    })();
  }

  setViewSize(width: number, height: number, frame = 0) {
    this.viewWidth = width;
    this.viewHeight = height;
    this.viewFrame = frame;
    const c = this._state.zoomCenter;
    if (c) this.setZoomCenter(c[0], c[1]);
  }

  /** Fit-view position -> full-resolution output pixel, or null outside the photo. */
  fitToImage(viewX: number, viewY: number, frameWidth: number): [number, number] | null {
    if (!this.image || this.viewWidth <= 0 || this.viewHeight <= 0) return null;
    const lens = this.lensFor(this.params);
    return ZoomMath.fitToImage(viewX, viewY, this.viewWidth, this.viewHeight, lens.outputWidth, lens.outputHeight, frameWidth);
  }

  /**
   * White balance picker at a point of the preview (fit or 100% view; [frameWidth] as for [fitToImage]): the decoded
   * pixels shown there, found through crop, rotation and lens correction, averaged before any develop step.
   * Null when the point is outside the photo or nothing is open.
   */
  async pickWhite(viewX: number, viewY: number, frameWidth: number, defaults: DevelopParams): Promise<WhitePick | null> {
    const img = this.image;
    if (!img || this.viewWidth <= 0 || this.viewHeight <= 0) return null;
    const lens = this.lensFor(this.params);
    const w = lens.outputWidth;
    const h = lens.outputHeight;
    const zoom = this._state.zoomCenter;
    const r = zoom
      ? ZoomMath.zoomedRect(zoom[0], zoom[1], this.viewWidth, this.viewHeight, w, h, this._state.zoomScale, this.viewFrame)
      : ZoomMath.fitRect(this.viewWidth, this.viewHeight, w, h, frameWidth);
    const outX = ((viewX - r[0]) / r[2]) * w;
    const outY = ((viewY - r[1]) / r[3]) * h;
    if (!(outX >= 0 && outX <= w && outY >= 0 && outY <= h)) return null;
    const src = lens.source(outX, outY);
    if (lens.clipFrame && (src[0] < 0 || src[1] < 0 || src[0] > img.width || src[1] > img.height)) return null;
    const [x0, x1, y0, y1] = WhitePicker.box(src[0], src[1], img.width, img.height);
    const halves = await img.copyTile(rect(x0, y0, x1 - x0, y1 - y0));
    const rgb = Float32Array.from(halves, halfToFloat);
    return WhitePicker.pick(rgb, defaults.temperature, defaults.tint);
  }

  /**
   * Samples the embedded depth map (`0..100`) at a point of the preview (fit or zoomed view, mapped through crop,
   * rotation and lens correction). Returns null if the point is outside the photo or no depth map is present.
   */
  pickDepth(viewX: number, viewY: number, frameWidth: number): number | null {
    const img = this.image;
    const depth = this._state.depthMap;
    if (!img || !depth || this.viewWidth <= 0 || this.viewHeight <= 0) return null;
    const lens = this.lensFor(this.params);
    const w = lens.outputWidth;
    const h = lens.outputHeight;
    const zoom = this._state.zoomCenter;
    const r = zoom
      ? ZoomMath.zoomedRect(zoom[0], zoom[1], this.viewWidth, this.viewHeight, w, h, this._state.zoomScale, this.viewFrame)
      : ZoomMath.fitRect(this.viewWidth, this.viewHeight, w, h, frameWidth);
    const outX = ((viewX - r[0]) / r[2]) * w;
    const outY = ((viewY - r[1]) / r[3]) * h;
    if (!(outX >= 0 && outX <= w && outY >= 0 && outY <= h)) return null;
    const src = lens.source(outX, outY);
    if (lens.clipFrame && (src[0] < 0 || src[1] < 0 || src[0] > img.width || src[1] > img.height)) return null;
    const u = Math.min(1, Math.max(0, src[0] / Math.max(1, img.width)));
    const v = Math.min(1, Math.max(0, src[1] / Math.max(1, img.height)));
    const dx = Math.min(depth.width - 1, Math.max(0, Math.round(u * (depth.width - 1))));
    const dy = Math.min(depth.height - 1, Math.max(0, Math.round(v * (depth.height - 1))));
    this.pickedMillimetres = depth.millimetres?.[dy * depth.width + dx] || null;
    return Math.round((depth.data[dy * depth.width + dx] / 255) * 100);
  }

  /** The distance at the last [pickDepth] spot in millimetres, when the depth map has distances (65535 = farther). */
  pickedMillimetres: number | null = null;

  /**
   * Auto white balance for an area of the photo ([rect], fractions 0..1 of the visible output picture).
   * Solves for temperature and tint so the non-clipped pixels in the area render neutral grey.
   */
  autoWhite(rect: CropRect, defaults: DevelopParams): WhitePick | null {
    const img = this.image;
    const b = this._state.base;
    if (!img || !b) return null;
    return autoWhiteArea(b, img.width, img.height, this.lensFor(this.params), rect, defaults);
  }

  /** Double click: zoom to 100% at the clicked point of the fit view, or back out. */
  toggleZoom(viewX: number, viewY: number, frameWidth: number) {
    if (!this.image) return;
    if (this._state.zoomCenter) {
      this.exitZoom();
      return;
    }
    const p = this.fitToImage(viewX, viewY, frameWidth);
    if (p) this.setZoomCenter(p[0], p[1], 1);
  }

  /**
   * Mouse-wheel zoom (web, desktop): scales the view by [factor] keeping the photo point under ([viewX], [viewY])
   * in place, from a quarter of the fit view (ZoomMath.MIN_OUT) up to ZoomMath.MAX_SCALE. Passing 100% or the fit
   * view stops there once. Below the fit view the photo is smaller than the view, so masks, leaks and effects can be
   * placed and reached beyond its edges (like the phones' pinch).
   */
  zoomBy(viewX: number, viewY: number, factor: number, frameWidth: number) {
    const vw = this.viewWidth;
    const vh = this.viewHeight;
    if (!this.image || vw <= 0 || vh <= 0) return;
    const lens = this.lensFor(this.params);
    const w = lens.outputWidth;
    const h = lens.outputHeight;
    const fit = ZoomMath.fitScale(vw, vh, w, h, frameWidth);
    const c = this._state.zoomCenter;
    const from = c ? this._state.zoomScale : fit;
    const r = c ? ZoomMath.zoomedRect(c[0], c[1], vw, vh, w, h, from, this.viewFrame) : ZoomMath.fitRect(vw, vh, w, h, frameWidth);
    const x = ((viewX - r[0]) / r[2]) * w;
    const y = ((viewY - r[1]) / r[3]) * h;
    let to = Math.min(ZoomMath.MAX_SCALE, Math.max(fit * ZoomMath.MIN_OUT, from * factor));
    if ((from < 1 && to > 1) || (from > 1 && to < 1)) to = 1;
    if ((from > fit * 1.001 && to < fit) || (from < fit * 0.999 && to > fit)) to = fit;
    if (Math.abs(to / fit - 1) < 0.001) {
      this.exitZoom();
      return;
    }
    if (c && to === from) return;
    this.setZoomCenter(x - (viewX - vw / 2) / to, y - (viewY - vh / 2) / to, to);
  }

  /** Drag in the zoomed view, in device pixels. */
  pan(dx: number, dy: number) {
    const c = this._state.zoomCenter;
    const s = this._state.zoomScale;
    if (c) this.setZoomCenter(c[0] - dx / s, c[1] - dy / s);
  }

  exitZoom() {
    this.tileLoading = false;
    if (this._state.zoomCenter || this._state.detail) this.update({ zoomCenter: null, zoomScale: 1, detail: null });
  }

  private setZoomCenter(cx: number, cy: number, scale = this._state.zoomScale) {
    const img = this.image;
    if (!img) return;
    const lens = this.lensFor(this.params);
    const c = ZoomMath.clampCenter(cx, cy, this.viewWidth, this.viewHeight, lens.outputWidth, lens.outputHeight, scale, this.viewFrame);
    this.update({ zoomCenter: c, zoomScale: scale });
    this.ensureDetail(img, c);
  }

  /** Loads a new tile only when the visible region leaves the current one (none while the preview is enough). */
  private ensureDetail(img: RawImage, c: [number, number]) {
    if (this.tileLoading) return;
    const scale = this._state.zoomScale;
    const preview = this._state.preview;
    if (preview && ZoomMath.previewSuffices(scale, preview.width, preview.fullWidth)) return;
    const lens = this.lensFor(this.params);
    const view = ZoomMath.viewRect(c[0], c[1], this.viewWidth, this.viewHeight, lens.outputWidth, lens.outputHeight, scale, this.viewFrame);
    // Source pixels the view needs, through rotation and lens geometry, plus the denoise halo (whole pixels: the
    // wheel zoom's view has fractional edges).
    const b = lens.sourceBounds(view, this.spatialMargin(this.params));
    const x0 = Math.max(0, Math.floor(b.x));
    const y0 = Math.max(0, Math.floor(b.y));
    const needed = rect(x0, y0, Math.min(img.width, Math.ceil(b.x + b.width)) - x0, Math.min(img.height, Math.ceil(b.y + b.height)) - y0);
    const current = this._state.detail;
    if (current && contains(current.rect, needed)) return;

    const r = ZoomMath.tileAround(needed, img.width, img.height);
    this.tileLoading = true;
    img.createTile(r).then(
      (tile) => {
        if (!this.tileLoading) return; // zoom left meanwhile
        this.tileLoading = false;
        if (this.image !== img || !this._state.zoomCenter) return;
        this.update({ detail: tile });
        // The user may have panned past this tile while it loaded.
        const now = this._state.zoomCenter;
        if (now) this.ensureDetail(img, now);
      },
      () => {
        this.tileLoading = false; // image closed or replaced meanwhile
      },
    );
  }

  /** Lens geometry changes can move the view's source outside the loaded tile. */
  private recheckZoomTile() {
    const img = this.image;
    const c = this._state.zoomCenter;
    if (img && c) this.ensureDetail(img, c);
  }

  /**
   * Runs skin segmentation once per photo, when Skin retouch, Blemish removal or Portrait retouch is first non-zero
   * (or when [force]d).
   */
  private ensureSkinMask(force = false) {
    const p = this.params;
    const wanted = p.skinRetouch > 0 || p.blemishRemoval > 0 || p.bumpRemoval > 0 || effectiveRetouchWeights(p) != null;
    if ((!force && !wanted) || this._state.skin.kind !== 'notComputed') return;
    const img = this.image;
    const base = this._state.base;
    if (!img || !base) return;
    this.update({ skin: { kind: 'computing' } });
    this.skinJob = segmentSkin(base, img.width, img.height).then(
      (mask) => {
        if (this.image !== img) return;
        this.update({ skin: { kind: 'ready', mask } });
        this.recheckZoomTile(); // the skin smoothing radius widens the tiles the view needs
        this.scheduleBlemishes();
        this.scheduleRetouch(0);
      },
      (e: unknown) => {
        if (this.image !== img) return;
        // Fail softly, never break the editor.
        this.onMessage(`Skin detection failed: ${e instanceof Error ? e.message : String(e)}`);
        this.update({ skin: { kind: 'failed' } });
      },
    );
  }

  /**
   * Heals the user's retouch strokes (and any legacy automatic blemishes) incrementally ~100 ms after edits settle,
   * patching only the dirty rectangle of the previews and 100% zoom tile instead of rebuilding the whole image.
   */
  private scheduleBlemishes(wait = 100) {
    const run = ++this.blemishRun;
    this.blemishJob = (async () => {
      if (wait > 0) await delay(wait);
      const img = this.image;
      if (run !== this.blemishRun || !img) return;
      const level = this.params.blemishRemoval;
      const bumpLevel = this.params.bumpRemoval;
      const brush = healSpotsOf(this.params);
      let wanted: Float32Array = new Float32Array(0);
      const skinMask = this._state.skin.kind === 'ready' ? this._state.skin.mask : null;
      if (level > 0 || bumpLevel > 0) {
        if (!skinMask && !brush.length) return; // runs again when the mask is ready
        if (skinMask?.hasSkin) {
          if (!this.blemishSpots) {
            this.update({ blemish: { ...this._state.blemish, working: true } });
            const spots = await img.detectBlemishes(skinMask);
            if (this.image !== img) return;
            this.blemishSpots = spots;
            if (run !== this.blemishRun) return;
          }
          wanted = blemishesToHeal(this.blemishSpots, level, bumpLevel);
        } else if (!brush.length) {
          return;
        }
      }
      const count = wanted.length / 4;
      await this.withHealLock(async () => {
      // A newer run (scheduled while this one waited) heals the latest strokes; this one has nothing left to do.
      if (run !== this.blemishRun || this.image !== img) return;
      // The levels pick which finds heal (count alone could match another set of the same size).
      const key = `${level}|${bumpLevel}|${count}|${healKey(brush)}`;
      if (key === this.healedKey) {
        this.update({ blemish: { ...this._state.blemish, working: false } });
        return;
      }
      this.update({ blemish: { ...this._state.blemish, working: true } });
      // Not cancelled from here on: the full-resolution image and its previews must stay in step.
      const { dirty, resolvedSources } = await img.syncHeal(
        wanted,
        packHealStrokes(brush, img.width, img.height),
        skinMask,
      );
      this.healedKey = key;
      const resolvedMap = new Map<string, readonly [number, number]>();
      for (let i = 0; i < brush.length && i < resolvedSources.length; i++) {
        resolvedMap.set(brush[i].id, resolvedSources[i]);
      }
      if (this.image !== img) return;
      if (!dirty) {
        this.update({
          resolvedHealSources: resolvedMap,
          blemish: { working: false, healed: count, detected: (this.blemishSpots?.length ?? 0) / 4 },
        });
        return;
      }

      const curPreview = this._state.preview;
      const curBase = this._state.base;
      const smallDirty = dirty.width * dirty.height < img.width * img.height * 0.45;
      const preview = curPreview && smallDirty ? await img.patchPreview(curPreview, dirty) : await img.createPreview(PREVIEW_MAX_DIMENSION);
      const base = curBase && smallDirty ? await img.patchPreview(curBase, dirty) : await img.createPreview(BASE_MAX_DIMENSION);
      // Only rebuild bloom sources when bloom/film is active or the dirty region is large.
      const needBloom = !smallDirty || this.params.bloom > 0 || this.params.film != null || this._state.bloomSources == null;
      const bloom = needBloom ? await bloomSourcesOf(img) : this._state.bloomSources;
      this.bloomStale = !needBloom;
      // Keep the 100% zoom tile crisp without flashing back to the preview: refresh it in place only if overlapped.
      const curDetail = this._state.detail;
      let detail = curDetail;
      if (curDetail && rectsOverlap(curDetail.rect, dirty)) {
        detail = await img.createTile(curDetail.rect);
      }
      if (this.image !== img) return;
      this.update({
        preview,
        base,
        bloomSources: bloom,
        bokehSource: null,
        flareSource: null,
        detail,
        resolvedHealSources: resolvedMap,
        blemish: { working: false, healed: count, detected: (this.blemishSpots?.length ?? 0) / 4 },
      });
      this.ensureBokehSource();
      this.ensureFlareSource();
      this.recheckZoomTile();
      this.scheduleRetouch(0); // the healed preview changes what's left to retouch
      });
    })().catch((e: unknown) => {
      this.onMessage(`Blemish removal failed: ${e instanceof Error ? e.message : String(e)}`);
      this.update({ blemish: { ...this._state.blemish, working: false } });
    });
  }

  /** Makes the bloom copies again from the healed image (see bloomStale), in turn with the heal runs. */
  private refreshBloom() {
    this.bloomStale = false;
    void this.withHealLock(async () => {
      const img = this.image;
      if (!img) return;
      const bloom = await bloomSourcesOf(img);
      if (this.image === img) this.update({ bloomSources: bloom });
    }).catch(() => {
      this.bloomStale = true;
    });
  }

  /** Runs [fn] after every earlier heal run has finished (see healChain). */
  private async withHealLock(fn: () => Promise<void>): Promise<void> {
    const prev = this.healChain;
    let release!: () => void;
    this.healChain = new Promise<void>((r) => (release = r));
    try {
      await prev;
      await fn();
    } finally {
      release();
    }
  }

  /**
   * Composes the Portrait retouch map for the current modular weights.
   * Once Stage 1 [PortraitBasis] is cached for the current preview, every slider move composes synchronously (< 5 ms)
   * with zero debounce; only the initial per-photo analysis runs in the background worker.
   */
  private scheduleRetouch(wait = 0) {
    const img = this.image;
    const preview = this._state.preview;
    const skin = this._state.skin;
    const weights = effectiveRetouchWeights(this.params);
    if (!img || !preview || !weights || skin.kind !== 'ready') return;
    const key = retouchWeightsKey(weights);
    if (this.retouchFor && this.retouchFor.preview === preview && this.retouchFor.key === key) return;

    // Fast path: cached basis for this preview -> synchronous real-time composition!
    if (this.retouchBasis && this.retouchBasis.preview === preview) {
      this.retouchRun++;
      const map = this.retouchBasis.basis ? composeFor(this.retouchBasis.basis, weights, this.params) : null;
      this.retouchFor = { preview, key };
      this.update({ retouchMap: map, retouchWorking: false });
      return;
    }

    // Slow path (once per photo or after healing updates preview): compute PortraitBasis off-thread.
    if (this.retouchPending) {
      this.retouchAgain = true;
      return;
    }
    this.retouchPending = true;
    this.retouchAgain = false;
    const run = ++this.retouchRun;
    void (async () => {
      try {
        if (wait > 0) await delay(wait);
        if (run !== this.retouchRun || this.image !== img || this._state.preview !== preview) return;
        this.update({ retouchWorking: true });
        const basis = await portraitBasis(preview, skin.mask);
        if (this.image !== img || this._state.preview !== preview) return;
        this.retouchBasis = { preview, basis };
        const latestWeights = effectiveRetouchWeights(this.params);
        if (!latestWeights) {
          this.update({ retouchWorking: false });
          return;
        }
        const map = basis ? composeFor(basis, latestWeights, this.params) : null;
        this.retouchFor = { preview, key: retouchWeightsKey(latestWeights) };
        this.update({ retouchMap: map, retouchWorking: false });
      } finally {
        this.retouchPending = false;
        if (run === this.retouchRun && this._state.retouchWorking) this.update({ retouchWorking: false });
        if (this.retouchAgain) {
          this.retouchAgain = false;
          this.scheduleRetouch(0);
        }
      }
    })().catch((e: unknown) => this.onMessage(`Portrait retouch failed: ${e instanceof Error ? e.message : String(e)}`));
  }

  /** The Portrait retouch map for exporting [p]: the current one if it fits, else composed from cached basis or built now. */
  private async retouchMapFor(p: DevelopParams): Promise<RetouchMap | null> {
    const weights = effectiveRetouchWeights(p);
    if (!weights) return null;
    const mask = await this.skinMask();
    const preview = this._state.preview;
    if (!mask || !preview) return null;
    const key = retouchWeightsKey(weights);
    if (this.retouchFor && this.retouchFor.preview === preview && this.retouchFor.key === key) return this._state.retouchMap;
    if (this.retouchBasis && this.retouchBasis.preview === preview) {
      return this.retouchBasis.basis ? composeFor(this.retouchBasis.basis, weights, p) : null;
    }
    const map = await retouchMap(preview, mask, weights);
    return map && { ...map, strength: retouchReference(p, weights) };
  }

  /** Source pixels needed around a region for the spatial effects (see ShaderParams.spatialMargin). */
  private spatialMargin(params: DevelopParams): number {
    const s = this._state.skin;
    const mask = s.kind === 'ready' ? s.mask : null;
    const retouch = params.skinRetouch > 0 && mask?.hasSkin ? Math.trunc(mask.sigmaPx * 2.4) + 4 : 0;
    const wide = wideDenoise(Math.max(params.denoise, effectiveColorDenoise(params))) > 0 ? WIDE_DENOISE_MARGIN : 0;
    const prePass = Math.max(params.denoise, effectiveColorDenoise(params)) > 0 ? WAVELET_DENOISE_MARGIN : 0;
    // AI denoise (useAiDenoisePreview) runs on the tile itself first, so its reach adds to the rest.
    const ai = (params.aiDenoise ?? 0) > 0 ? AI_DENOISE_MARGIN : 0;
    return Math.max(ZoomMath.HALO, retouch, wide) + prePass + ai;
  }

  /** The open photo's EXIF essentials, or null with no photo. */
  get metadata(): PhotoMetadata | null {
    return this.image?.metadata ?? null;
  }

  /**
   * Puts a Lensfun profile (distortion/CA warp, vignette) in place of the file's own, or takes it off again (null). The
   * file's shading stays; [label] names the profile in the Lens tab. Opening another photo clears it.
   */
  setLensfun(profile: { warp: Warp | null; vignette: RadialVignette | null; label: string } | null) {
    const img = this.image;
    if (!img) return;
    this.update({ lensInfo: profile ? img.lens.withLensfun(profile.warp, profile.vignette, profile.label) : img.lens });
  }

  /** Lens geometry for [params] on the current image; cached while the lens sliders are unchanged. */
  lensFor(params: DevelopParams): LensTransform {
    const info = this._state.lensInfo;
    const key = [
      info, params.lensProfile, params.lensDistortion, params.lensAnamorphic, params.lensCrop,
      params.lensFisheye, params.lensFisheyeFov, params.lensFisheyeAuto, info.fisheyeCircle, params.lensFisheyeCircle, params.lensFisheyeX, params.lensFisheyeY,
      params.caRed, params.caBlue, params.vignetteAmount, params.vignetteMidpoint,
      params.rotation, params.flipHorizontal, params.flipVertical, params.straighten, params.perspectiveVertical, params.perspectiveHorizontal, params.scale,
    ];
    const crop = [params.cropLeft, params.cropTop, params.cropRight, params.cropBottom];
    const c = this.lensCache;
    const sameLens = c != null && c.key.every((v, i) => v === key[i]);
    if (sameLens && c.crop.every((v, i) => v === crop[i])) return c.lens;
    // Only the crop changed: the auto scale is computed on the full frame, so reuse it.
    const lens = new LensTransform(info, params, sameLens ? c.lens.zoom : undefined);
    this.lensCache = { key, crop, lens };
    return lens;
  }

  /** Shows LUT [id] (null = none) once it is loaded. On failure [onError] runs, unless another LUT was picked meanwhile. */
  selectLut(id: string | null, onError: (message: string) => void) {
    if (id === this.selectedLut && (id == null || this._state.lutData?.id === id)) return; // already shown
    this.selectedLut = id;
    if (id == null) return;
    loadLutCached(id).then(
      (data) => {
        if (this.selectedLut === id) this.update({ lutData: data });
      },
      (e: unknown) => {
        if (this.selectedLut === id) onError(`Could not load LUT: ${e instanceof Error ? e.message : String(e)}`);
      },
    );
  }

  /** Shows film stock [id] (null = none) once both its LUTs are loaded, as [selectLut]. */
  selectFilm(id: string | null, onError: (message: string) => void) {
    if (id === this.selectedFilm && (id == null || this._state.filmData?.stock.id === id)) return;
    this.selectedFilm = id;
    if (id == null) return;
    FilmStocks.load(id).then(
      (data) => {
        if (this.selectedFilm === id) this.update({ filmData: data });
      },
      (e: unknown) => {
        if (this.selectedFilm === id) onError(`Could not load film: ${e instanceof Error ? e.message : String(e)}`);
      },
    );
  }

  /** Develops the full-resolution photo with [p] and encodes it. */
  async export<T>(p: DevelopParams, defaults: DevelopParams, settings: ExportSettings, onProgress: (f: number) => void, newImage: NewImage<T>): Promise<T> {
    const img = this.image;
    if (!img) throw new Error('No photo open');
    p = effectiveParams(p, defaults);
    await this.blemishJob;
    await this.healChain;
    const lut = p.lut && p.film == null ? await loadLutCached(p.lut) : null;
    const film = p.film ? await FilmStocks.load(p.film) : null;
    this.ensureBokehSource(p);
    this.ensureFlareSource(p);
    await this.bokehJob;
    await this.flareJob;
    const retouch = await this.retouchMapFor(p);
    return exportImage(img, this.shaderParams(p, defaults, lut, null, film, retouch), settings, onProgress, newImage);
  }

  /**
   * Waits for what the open photo's edits start by themselves: skin detection, healing and the depth estimate. The editor
   * shows them as they come; a photo opened only to be exported needs them first.
   */
  async settled(): Promise<void> {
    await this.skinJob;
    await this.blemishJob;
    await this.healChain;
    await this.depthJob;
  }

  close() {
    this.image?.close();
    this.image = null;
    this.measuredNoise = null;
  }
}

/**
 * The detected [spots] (x, y, radius, score; a negative radius = a shadowed bump) that Blemish removal [level] and Bump
 * removal [bumpLevel] (1..100, 0 = off) heal: dark or red spots, and bumps, that stand out at least 5 .. 3 standard
 * deviations from the surrounding skin texture (low values: only the most obvious ones).
 */
export function blemishesToHeal(spots: Float32Array, level: number, bumpLevel = 0): Float32Array {
  const out: number[] = [];
  for (let i = 0; i + 3 < spots.length; i += 4) {
    const l = spots[i + 2] < 0 ? bumpLevel : level;
    if (l > 0 && spots[i + 3] >= 5 - (2 * l) / 100) out.push(spots[i], spots[i + 1], spots[i + 2], spots[i + 3]);
  }
  return new Float32Array(out);
}

/**
 * Painted masks of [layers] rasterised on [image] (a whole-image copy) for a develop outside a session: Auto's grid
 * thumbnails (its 512 px base) and batch export (the session preview's size, see editTexturesOf). Each layer with
 * strokes gets its raster once; the Auto mask guide is made from [image] the first time a stroke needs it.
 */
export function brushLookup(image: PreviewImage, layers: readonly MaskLayer[]): BrushLookup {
  let guide: BrushGuide | null = null;
  const rasters = new Map<string, BrushRaster>();
  for (const l of layers) {
    if (!l.strokes.length) continue;
    const r = new BrushRaster(image.width, image.height, () => (guide ??= makeGuide(image)));
    r.sync(l.strokes);
    rasters.set(l.id, r);
  }
  return (l) => rasters.get(l.id) ?? null;
}

/** Censor layers' coverage rasterised on [image] (a whole-image copy) for a develop outside a session, as brushLookup. */
export function censorLookup(image: PreviewImage, layers: readonly CensorLayer[]): CensorLookup {
  const rasters = new Map<string, CensorRaster>();
  for (const l of layers) {
    if (!l.strokes.length) continue;
    const r = new CensorRaster(image.width, image.height);
    r.sync(l.strokes);
    rasters.set(l.id, r);
  }
  return (l) => rasters.get(l.id) ?? null;
}

/** Every stroke healed in the full-resolution image: the healing brush's and the censor layers' Heal away. */
export const healSpotsOf = (p: DevelopParams): readonly HealSpot[] => p.healSpots;

/** What exporting RawBoy edits needs besides the analysis's small copies (see editTexturesOf). */
export interface EditTextures {
  brushFor: BrushLookup;
  /** The lens blur's source copy, or null when no layer blurs. */
  bokehSource: PreviewImage | null;
  /** The anamorphic flare's source copy, or null when the flare is off. */
  flareSource: PreviewImage | null;
  /** Censor layers' coverage and the copy their effects average (the session preview's size), or null: none. */
  censorFor: CensorLookup;
  censorSource: PreviewImage | null;
}

/**
 * The painted masks and the lens blur source for exporting [p] from [image] without a session (Auto's batch export),
 * made as the session makes them (brush rasters at the preview's size, the bokeh source copy), so the export matches
 * what RawBoy showed. Call after any blemish healing: the session makes them from the healed image too.
 */
export async function editTexturesOf(image: RawImage, p: DevelopParams): Promise<EditTextures> {
  const blurs = p.masks.some((l) => l.enabled && l.opacity > 0 && l.adjust.lensBlur > 0);
  const bokehSource = blurs ? await image.createPreview(BOKEH_SOURCE_MAX_DIMENSION) : null;
  const flareSource = p.anamorphic > 0 ? makeFlareSource(await image.createPreview(FLARE_SOURCE_MAX_DIMENSION, true)) : null;
  const censors = (p.censor ?? []).some((l) => l.enabled) || (p.filmLeaks ?? []).some((l) => l.enabled && l.hide) || (p.flares ?? []).some((f) => f.enabled && f.hide);
  const painted = p.masks.some((l) => l.strokes.length);
  const preview = censors || painted ? await image.createPreview(PREVIEW_MAX_DIMENSION) : null;
  return {
    brushFor: preview && painted ? brushLookup(preview, p.masks) : () => null,
    bokehSource,
    flareSource,
    censorFor: preview && censors ? censorLookup(preview, p.censor) : () => null,
    censorSource: censors ? preview : null,
  };
}

/**
 * Auto white balance for an area of the photo ([rect], fractions 0..1 of [lens]'s output picture), sampled from the
 * 512 px [base] copy before any develop step.
 */
export function autoWhiteArea(
  base: PreviewImage,
  imgWidth: number,
  imgHeight: number,
  lens: LensTransform,
  rect: CropRect,
  defaults: DevelopParams,
): WhitePick | null {
  const w = lens.outputWidth;
  const h = lens.outputHeight;
  const minX = Math.max(0, Math.min(1, rect.left)) * w;
  const maxX = Math.max(0, Math.min(1, rect.right)) * w;
  const minY = Math.max(0, Math.min(1, rect.top)) * h;
  const maxY = Math.max(0, Math.min(1, rect.bottom)) * h;
  if (maxX <= minX || maxY <= minY) return null;

  const stepsX = Math.max(1, Math.min(64, Math.trunc(maxX - minX)));
  const stepsY = Math.max(1, Math.min(64, Math.trunc(maxY - minY)));
  const dx = (maxX - minX) / stepsX;
  const dy = (maxY - minY) / stepsY;
  let sumR = 0;
  let sumG = 0;
  let sumB = 0;
  let n = 0;
  for (let iy = 0; iy <= stepsY; iy++) {
    const outY = minY + iy * dy;
    for (let ix = 0; ix <= stepsX; ix++) {
      const outX = minX + ix * dx;
      const src = lens.source(outX, outY);
      if (lens.clipFrame && (src[0] < 0 || src[1] < 0 || src[0] > imgWidth || src[1] > imgHeight)) continue;
      const bx = Math.max(0, Math.min(base.width - 1, Math.trunc((src[0] / imgWidth) * base.width)));
      const by = Math.max(0, Math.min(base.height - 1, Math.trunc((src[1] / imgHeight) * base.height)));
      const idx = (by * base.width + bx) * 3;
      const r = halfToFloat(base.pixels[idx]);
      const g = halfToFloat(base.pixels[idx + 1]);
      const bVal = halfToFloat(base.pixels[idx + 2]);
      if (r < 0 || g < 0 || bVal < 0 || r >= WhitePicker.CLIP || g >= WhitePicker.CLIP || bVal >= WhitePicker.CLIP) continue;
      sumR += r;
      sumG += g;
      sumB += bVal;
      n++;
    }
  }
  return WhitePicker.pickFromSum(sumR, sumG, sumB, n, defaults.temperature, defaults.tint);
}

/**
 * Effective Portrait retouch weights to compose. With modular sliders set, those (mask layers scale that map). With the
 * master slider only, the master mix at max(master, strongest mask layer), as the single-strength map was made before,
 * so a layer stronger than the global slider still gets its own strength (see skinFixForParams).
 */
function effectiveRetouchWeights(p: DevelopParams): PortraitWeights | null {
  if (hasModularRetouch(p)) return retouchWeightsOf(p);
  const s = Math.max(p.portraitRetouch ?? 0, maxLayerRetouch(p.masks));
  return s > 0 ? retouchWeightsFromMaster(s) : null;
}

/** The map's reference strength for [p]: 100 for modular weights, else the master mix's strength. */
function retouchReference(p: DevelopParams, w: PortraitWeights): number {
  return hasModularRetouch(p) ? 100 : w.blemishes;
}

/** [basis] composed at [w], with the reference strength [p] needs. */
function composeFor(basis: PortraitBasis, w: PortraitWeights, p: DevelopParams): RetouchMap {
  return { ...composeRetouchMap(basis, w), strength: retouchReference(p, w) };
}

const weightsKeyOf = (w: PortraitWeights | null): string => (w ? retouchWeightsKey(w) : '');

function rectsOverlap(a: PixelRect, b: PixelRect): boolean {
  return a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y;
}
