import { useEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import { filmScanApplies } from '../../engine/gl/ScanScale';
import { FrameColors } from '../../engine/gl/DevelopRenderer';
import { anySide, cropAspectRatio, cropFromView, cropOf, cropToView, cropWithin, extendedView, FULL_CROP, NO_SIDES, sameSides, sidesOf, unionSides, withCrop, withoutCrop, cropWithAspect, type CropAspect, type CropRect, type ExtendSides } from '../../engine/develop/CropMath';
import type { ExportSettings } from '../../engine/export/ExportSettings';
import { platform, type Folder } from '../../platform/platform';
import { PHOTO_ACCEPT, canPickOutputFolder, intoSubfolder, localFolder, pickFiles, pickOutputFolder, type OutputFolder } from '../common/files';
import { isTabShown } from '../common/tabs';
import { Preview, PreviewLabel, zoomLabel } from '../common/Preview';
import { SplitCompare, clampSplit } from '../common/SplitCompare';
import { AutoWbOverlay } from './AutoWbOverlay';
import { ControlsPanel, GeometryPanel } from './Controls';
import { CropOverlay } from './CropOverlay';
import { MaskOverlay, type BrushSettings, type MaskTool } from './MaskOverlay';
import { MasksPanel, radiusToSize, sizeToRadius } from './MasksPanel';
import { FxPanel } from './FxPanel';
import { LeaksPanel } from './LeaksPanel';
import { HealOverlay } from './HealOverlay';
import { FlareOverlay } from './FlareOverlay';
import { FlaresPanel } from './FlaresPanel';
import { CensorOverlay, type CensorBrush, type CensorTool } from './CensorOverlay';
import { CensorPanel, DEFAULT_CENSOR_BRUSH, censorBrushSize, rememberCensorColour } from './CensorPanel';
import { CENSOR_BAR_WIDTH, INK_LOOKS, censorFlareCount, censorLeakCount, colourHex, newCensorShape, placedStripes, type CensorShape, type StripePlace } from '../../engine/develop/Censor';
import { samplePreview, sceneToDisplay } from '../../engine/develop/CensorColour';
import { HealPanel, checkViewCode, defaultHealBrush, healSize, rememberHealRadius, type HealBrush, type HealPinVisibility, type RetouchCheckMode } from './HealPanel';
import { HEAL_RADIUS_MAX, HEAL_RADIUS_MIN, newHealSpot } from '../../engine/develop/HealSpots';
import { LookSelector } from './LookSelector';
import type { FilmLeak } from '../../engine/develop/FilmLeaks';
import type { LightEffect } from '../../engine/develop/LightEffects';
import type { LightLeak } from '../../engine/develop/LightLeaks';
import type { MaskShape } from '../../engine/develop/Masks';
import { PresetsPanel, type PresetActions } from './PresetsPanel';
import { ExportDialog } from './ExportDialog';
import { SourceMenu } from '../common/SourceMenu';
import { driveConfigured, openFromDrive, pickDriveFolder } from '../../drive/Drive';
import { useAiDenoiseOffered, useAiDenoisePreview } from './useAiDenoisePreview';
import type { ProStore } from './ProStore';
import { UndoIcon } from '../common/UndoIcon';
import { AppSwitcher, HelpButton } from '../common/AppNav';
import { useMediaQuery, WIDE_WINDOW } from '../common/useMediaQuery';
import { HistogramView } from '../common/HistogramView';
import { PresetsIcon } from '../common/PresetsIcon';
import { histogramFromRgba, type Histogram } from '../../engine/develop/Histogram';
import { renderThumbnail } from '../../engine/gl/ThumbnailRenderer';
import { shortcutKey } from '../common/shortcutKey';
import { isPressedSlider } from '../common/sliderFocus';
import { desktopAction, nudgedExposure, type EditorTool } from './desktopKeys';
import { useEditClipboardKeys } from '../common/EditClipboardKeys';
import { hotkeys } from '../../hotkeys/Hotkeys';

/** Frame around the photo in the fit view, CSS pixels (click outside the photo to change its colour). */
const FRAME_WIDTH = 12;
/**
 * Empty space around the frame while the mask or light leak tool is open, so handles beyond the photo stay visible and reachable.
 * Phones get Android's 16 px: 72 left the photo ~60% of the screen's width.
 */
const MASK_MARGIN = 72;
const MASK_MARGIN_NARROW = 16;

const BRUSH_KEY = 'rawboy.brush';
const DEFAULT_BRUSH: BrushSettings = { radius: 0.03, hardness: 50, flow: 100, auto: false };
const loadBrush = (): BrushSettings => {
  try {
    const b = JSON.parse(localStorage.getItem(BRUSH_KEY) ?? 'null') as Partial<BrushSettings> | null;
    return b && typeof b === 'object' ? { ...DEFAULT_BRUSH, ...b } : DEFAULT_BRUSH;
  } catch {
    return DEFAULT_BRUSH;
  }
};
const saveBrush = (b: BrushSettings) => {
  try {
    localStorage.setItem(BRUSH_KEY, JSON.stringify(b));
  } catch {
    // not remembered
  }
};

/** Several photos exported in one go: those picked in the Windows app's strip. */
export interface PickedPhotos {
  subscribe: (l: () => void) => () => void;
  /** 0 unless there are two or more. */
  readonly count: number;
  readonly exporting: boolean;
  /** Saves them into [folder], or each beside its photo (null). */
  export(settings: ExportSettings, folder: Folder | null, subfolder: string): void;
}

const noChanges = () => () => {};

/**
 * RawBoy (Pro): every control (port of app-pro's EditorScreen.kt). [onSendToAuto] hands the photo and its edits to the
 * Auto tab; [backToAuto]: the photo came from there.
 */
export function ProApp({ store, backToAuto, onSendToAuto, desktop = false, filmstrip, picked }: {
  store: ProStore;
  backToAuto: boolean;
  onSendToAuto: () => void;
  /** The Windows app: its layout where the window is wide enough, and keys the website doesn't have. */
  desktop?: boolean;
  /** Goes under the photo (the Windows app's). */
  filmstrip?: ReactNode;
  /** The photos picked there. */
  picked?: PickedPhotos;
}) {
  const state = useSyncExternalStore(store.subscribe, () => store.state);
  const wide = useMediaQuery(WIDE_WINDOW) && desktop;
  useSyncExternalStore(hotkeys.subscribe, () => hotkeys.map); // the tooltips have the keys
  const session = useSyncExternalStore(store.session.subscribe, () => store.session.state);
  const aiDenoise = useAiDenoisePreview(session, state.params);
  const aiDenoiseOffered = useAiDenoiseOffered();
  // Before/after: press and hold the photo, or latch it with the Compare button or the \ key (as in Lightroom).
  const [comparing, setComparing] = useState(false);
  const [compareLatched, setCompareLatched] = useState(false);
  const showOriginal = comparing || compareLatched;
  useEffect(() => setCompareLatched(false), [state.fileName]);
  // Split compare: the as-shot render left of a draggable divider (Y or the Split button). The divider keeps its place
  // from photo to photo while editing.
  const [splitOn, setSplitOn] = useState(false);
  const splitOnRef = useRef(splitOn);
  splitOnRef.current = splitOn;
  const [splitAt, setSplitAt] = useState(0.5);
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (shortcutKey(e) !== '\\' || e.metaKey || e.ctrlKey || e.altKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (!isTabShown('pro')) return;
      e.preventDefault();
      setCompareLatched((v) => !v);
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, []);
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (shortcutKey(e) !== 'y' || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (!isTabShown('pro')) return;
      e.preventDefault();
      if (!splitOnRef.current) setCompareLatched(false);
      setSplitOn(!splitOnRef.current);
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, []);
  // D cycles the frame colour around the photo (grey, white, black), like clicking outside the photo.
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (shortcutKey(e) !== 'd' || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (!isTabShown('pro')) return;
      e.preventDefault();
      store.cycleFrameColor();
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [store]);
  const [geometryMode, setGeometryMode] = useState(false);
  const [presetsMode, setPresetsMode] = useState(false);
  const [masksMode, setMasksMode] = useState(false);
  const [leaksMode, setLeaksMode] = useState(false);
  const [fxMode, setFxMode] = useState(false);
  const [flaresMode, setFlaresMode] = useState(false);
  const [healMode, setHealMode] = useState(false);
  const [censorMode, setCensorMode] = useState(false);
  // White balance picker: armed from the Color tab, the next click on the photo picks.
  const [pickingWhite, setPickingWhite] = useState(false);
  // Focus depth picker: armed from the Detail tab (Portrait blur), the next click on the photo picks depthFocus.
  const [pickingDepth, setPickingDepth] = useState(false);
  // Auto white balance: armed from the Color tab with a draggable extendable rectangle.
  const [autoWb, setAutoWb] = useState(false);
  const [autoWbRect, setAutoWbRect] = useState<CropRect>({ left: 0.15, top: 0.15, right: 0.85, bottom: 0.85 });
  useEffect(() => {
    setPickingWhite(false);
    setPickingDepth(false);
    setAutoWb(false);
  }, [geometryMode, masksMode, leaksMode, fxMode, flaresMode, healMode, censorMode, presetsMode, state.fileName]);
  useEffect(() => {
    if (state.controlsTab !== 'Color') {
      setPickingWhite(false);
      setAutoWb(false);
    }
    if (state.controlsTab !== 'Detail') {
      setPickingDepth(false);
    }
  }, [state.controlsTab]);
  // Look selector (prototype): armed from the top bar, the next click on the photo opens it there.
  const [looksArmed, setLooksArmed] = useState(false);
  const [looksAt, setLooksAt] = useState<{ x: number; y: number } | null>(null);
  const closeLooks = () => {
    setLooksArmed(false);
    setLooksAt(null);
  };
  useEffect(() => {
    setLooksArmed(false);
    setLooksAt(null);
  }, [geometryMode, masksMode, leaksMode, fxMode, flaresMode, healMode, censorMode, presetsMode, autoWb, state.fileName]);
  // Esc puts down the active tool (white picker, depth picker, auto WB rectangle, Looks, Crop & rotate, Masks, Leaks, Light effects,
  // Presets), one per press. Not while typing, over a dialog (they handle Esc themselves) or when something else
  // already took the key.
  const exportOpen = useRef(false);
  const escState = useRef({ pickingWhite, pickingDepth, autoWb, looksArmed, geometryMode, masksMode, leaksMode, fxMode, flaresMode, healMode, censorMode, presetsMode });
  escState.current = { pickingWhite, pickingDepth, autoWb, looksArmed, geometryMode, masksMode, leaksMode, fxMode, flaresMode, healMode, censorMode, presetsMode };
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
      if (!isTabShown('pro')) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || t instanceof HTMLSelectElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (document.querySelector('[role="dialog"], [aria-modal="true"], dialog[open]')) return;
      const k = escState.current;
      if (exportOpen.current) return;
      if (k.pickingWhite) setPickingWhite(false);
      else if (k.pickingDepth) setPickingDepth(false);
      else if (k.autoWb) setAutoWb(false);
      else if (k.looksArmed) {
        setLooksArmed(false);
        setLooksAt(null);
      } else if (k.geometryMode) setGeometryMode(false);
      else if (k.masksMode) setMasksMode(false);
      else if (k.leaksMode) setLeaksMode(false);
      else if (k.fxMode) setFxMode(false);
      else if (k.flaresMode) setFlaresMode(false);
      else if (k.healMode) {
        // The first Esc lets go of the selected stroke, the next one puts the healing brush down.
        if (escHealId.current) setSelectedHeal(null);
        else setHealMode(false);
      }
      else if (k.censorMode) setCensorMode(false);
      else if (k.presetsMode) setPresetsMode(false);
      else return;
      e.preventDefault();
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, []);
  const [maskTool, setMaskTool] = useState<MaskTool>('move');
  const [brush, setBrushState] = useState<BrushSettings>(loadBrush);
  const setBrush = (b: BrushSettings) => {
    setBrushState(b);
    saveBrush(b);
  };
  const [spaceHeld, setSpaceHeld] = useState(false);
  /** Last pointer position over the preview and the view size, device pixels (Z zooms at the pointer). */
  const pointer = useRef<[number, number] | null>(null);
  const viewSize = useRef<[number, number]>([0, 0]);
  const [selectedLayer, setSelectedLayer] = useState<string | null>(null);
  const [selectedLeak, setSelectedLeak] = useState<string | null>(null);
  const [selectedFx, setSelectedFx] = useState<string | null>(null);
  const [selectedFlare, setSelectedFlare] = useState<string | null>(null);
  const [selectedHeal, setSelectedHeal] = useState<string | null>(null);
  /** The selected healing stroke, for the Esc handler (it is set up before healId is worked out). */
  const escHealId = useRef<string | null>(null);
  const [selectedCensor, setSelectedCensor] = useState<string | null>(null);
  const [selectedShape, setSelectedShape] = useState<string | null>(null);
  const [showCover, setShowCover] = useState(false);
  const [censorTool, setCensorTool] = useState<CensorTool>('ellipse');
  const [censorBrush, setCensorBrush] = useState<CensorBrush>(DEFAULT_CENSOR_BRUSH);
  const [healBrush, setHealBrush] = useState<HealBrush>(defaultHealBrush);
  const [healPinVisibility, setHealPinVisibility] = useState<HealPinVisibility>('auto');
  const [retouchCheckMode, setRetouchCheckMode] = useState<RetouchCheckMode>('off');
  const [spotSensitivity, setSpotSensitivity] = useState(55);
  const [portraitCheckView, setPortraitCheckView] = useState(0);
  const [altHeld, setAltHeld] = useState(false);
  const [showMask, setShowMask] = useState(false);
  const [showExport, setShowExport] = useState(false);
  const pickedCount = useSyncExternalStore(picked?.subscribe ?? noChanges, () => picked?.count ?? 0);
  const batchRunning = useSyncExternalStore(picked?.subscribe ?? noChanges, () => picked?.exporting ?? false);
  exportOpen.current = showExport;
  // Crop shape lock (UI only; the crop itself is in the params). Portrait null = follow the frame.
  const [cropAspect, setCropAspect] = useState<CropAspect>('free');
  const [cropPortrait, setCropPortrait] = useState<boolean | null>(null);
  // Extend: the tool shows the frame with room around the chosen sides and the crop may reach into it (the canvas is filled).
  const [cropSides, setCropSides] = useState<ExtendSides>(NO_SIDES);
  useEffect(() => {
    setCropAspect('free');
    setCropPortrait(null);
    setSelectedLayer(null);
    setSelectedLeak(null);
    setSelectedFx(null);
    setSelectedFlare(null);
    setSelectedHeal(null);
    setSelectedCensor(null);
  }, [state.fileName]);
  // Keep a layer selected while there are any (after a delete, or a preset brought new ones).
  const layers = state.params.masks;
  const selectedId = layers.some((l) => l.id === selectedLayer) ? selectedLayer : (layers[0]?.id ?? null);
  const leaks = state.params.leaks;
  const filmLeaks = state.params.filmLeaks;
  const allLeakIds = [...leaks.map((l) => l.id), ...filmLeaks.map((l) => l.id)];
  const leakId = allLeakIds.includes(selectedLeak ?? '') ? selectedLeak : (allLeakIds[allLeakIds.length - 1] ?? null);
  const effects = state.params.fx;
  const healSpots = state.params.healSpots;
  const healId = healSpots.some((h) => h.id === selectedHeal) ? selectedHeal : null;
  escHealId.current = healId;
  const censorLayers = state.params.censor;
  const censorId = censorLayers.some((l) => l.id === selectedCensor) ? selectedCensor : (censorLayers[censorLayers.length - 1]?.id ?? null);
  const censorLayer = censorLayers.find((l) => l.id === censorId) ?? null;
  const censorShapes = censorLayer?.shapes ?? [];
  const shapeId = censorShapes.some((s) => s.id === selectedShape) ? selectedShape : (censorShapes[censorShapes.length - 1]?.id ?? null);
  const fxId = effects.some((e) => e.id === selectedFx) ? selectedFx : (effects[effects.length - 1]?.id ?? null);
  const flares = state.params.flares;
  const flareId = flares.some((f) => f.id === selectedFlare) ? selectedFlare : (flares[flares.length - 1]?.id ?? null);
  // Overlay handles, also beyond the photo, in either tool.
  const shapesMode = masksMode || leaksMode || fxMode || flaresMode || healMode || censorMode;
  // Crop and Auto WB work on the fit view only; masks work at 100% too (frame-colour clicks stay off while masking).
  const zoomable = !geometryMode && !autoWb;
  const maskMargin = useMediaQuery('(max-width: 560px)') ? MASK_MARGIN_NARROW : MASK_MARGIN;
  const dpr = typeof window !== 'undefined' ? window.devicePixelRatio || 1 : 1;
  const zoomExtra = shapesMode ? maskMargin * dpr : 0;
  const hasImage = store.hasImage;
  const busy = store.busy;
  // C toggles Crop & rotate (Shift+C is Copy previous edits).
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (e.code !== 'KeyC' || e.metaKey || e.ctrlKey || e.altKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (!isTabShown('pro') || !hasImage || busy) return;
      if (document.querySelector('[role="dialog"], [aria-modal="true"], dialog[open]')) return;
      e.preventDefault();
      if (e.shiftKey) {
        store.copyPreviousEdits();
        return;
      }
      if (!geometryMode && store.session.state.zoomCenter) store.session.exitZoom();
      setGeometryMode(!geometryMode);
      setHealMode(false);
      setCensorMode(false);
      setPresetsMode(false);
      setMasksMode(false);
      setLeaksMode(false);
      setFxMode(false);
      setFlaresMode(false);
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [store, hasImage, busy, geometryMode]);
  // The Windows app's own keys, and photo only: the photo without the bar, the panel and the filmstrip.
  const [photoOnly, setPhotoOnly] = useState(false);
  const photoOnlyExplained = useRef(false);
  const tool: EditorTool | null = geometryMode ? 'geometry' : masksMode ? 'masks' : leaksMode ? 'leaks' : fxMode ? 'fx' : flaresMode ? 'flares' : healMode ? 'heal' : censorMode ? 'censor' : presetsMode ? 'presets' : null;
  useEffect(() => {
    if (tool || !hasImage) setPhotoOnly(false); // tools need their panel
  }, [tool, hasImage]);
  const nudgeExposure = (step: number | null) => {
    const { params, defaults } = store.state;
    store.update({ ...params, exposure: step == null ? defaults.exposure : nudgedExposure(params.exposure, step) });
  };
  const desktopKeys = useRef<(e: KeyboardEvent) => void>(() => {});
  desktopKeys.current = (e) => {
    if (!isTabShown('pro') || e.defaultPrevented || !hasImage) return;
    if (document.querySelector('[role="dialog"], [aria-modal="true"], dialog[open]')) return;
    const t = e.target;
    if (t instanceof HTMLTextAreaElement || t instanceof HTMLSelectElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
    const focus = t instanceof HTMLButtonElement || t instanceof HTMLAnchorElement ? 'button' : 'none';
    const byKeyboard = t instanceof Element && t !== document.body && t.matches(':focus-visible') && !isPressedSlider(t);
    const action = desktopAction(e, { tool, photoOnly, focus: byKeyboard && focus === 'none' ? 'keyboard' : e.key === 'Tab' && !byKeyboard ? 'none' : focus });
    if (!action || (busy && action !== 'togglePhotoOnly' && action !== 'leavePhotoOnly')) return;
    e.preventDefault();
    if (action === 'togglePhotoOnly') {
      if (tool) return; // its panel is needed
      if (!photoOnly && !photoOnlyExplained.current) {
        photoOnlyExplained.current = true;
        store.showMessage('Tab, F or Esc brings the panels back');
      }
      setPhotoOnly(!photoOnly);
    } else if (action === 'leavePhotoOnly') setPhotoOnly(false);
    else if (action === 'sendToAuto') onSendToAuto();
    else if (action === 'masks' || action === 'closeTool') {
      setGeometryMode(false);
      setPresetsMode(false);
      setLeaksMode(false);
      setFxMode(false);
      setFlaresMode(false);
      setCensorMode(false);
      setMasksMode(action === 'masks');
    } else {
      nudgeExposure(action.exposure);
    }
  };
  useEffect(() => {
    if (!desktop) return;
    const down = (e: KeyboardEvent) => desktopKeys.current(e);
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [desktop]);
  // Space pans under the light tools too (Masks, Healing and Censor see to it themselves).
  const lightTool = desktop && (leaksMode || fxMode || flaresMode);
  useEffect(() => {
    if (!lightTool) return;
    const down = (e: KeyboardEvent) => {
      if (e.key !== ' ' || !isTabShown('pro') || e.target instanceof HTMLButtonElement || e.target instanceof HTMLInputElement || e.target instanceof HTMLSelectElement) return;
      e.preventDefault();
      setSpaceHeld(true);
    };
    const up = () => setSpaceHeld(false);
    window.addEventListener('keydown', down);
    window.addEventListener('keyup', up);
    window.addEventListener('blur', up);
    return () => {
      window.removeEventListener('keydown', down);
      window.removeEventListener('keyup', up);
      window.removeEventListener('blur', up);
      setSpaceHeld(false);
    };
  }, [lightTool]);
  const skinMask = session.skin.kind === 'ready' ? session.skin.mask : null;

  // Compare keeps the current rotation, flips and crop so the frame doesn't jump; the crop tool shows the whole frame.
  const originalParams = useMemo(
    () => withCrop(
      {
        ...state.defaults,
        rotation: state.params.rotation,
        flipHorizontal: state.params.flipHorizontal,
        flipVertical: state.params.flipVertical,
        straighten: state.params.straighten,
        perspectiveVertical: state.params.perspectiveVertical,
        perspectiveHorizontal: state.params.perspectiveHorizontal,
        scale: state.params.scale,
      },
      cropOf(state.params),
    ),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [state.defaults, state.params.rotation, state.params.flipHorizontal, state.params.flipVertical, state.params.straighten, state.params.perspectiveVertical, state.params.perspectiveHorizontal, state.params.scale, JSON.stringify(cropOf(state.params))],
  );
  const edited = showOriginal ? originalParams : state.params;
  const sidesNow = unionSides(cropSides, sidesOf(cropOf(state.params)));
  const extendOn = anySide(sidesNow);
  const toolView = extendedView(sidesNow);
  const shownKey = JSON.stringify(geometryMode ? withCrop(edited, toolView) : edited);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const shown = useMemo(() => (geometryMode ? withCrop(edited, toolView) : edited), [shownKey]);
  const frameLens = hasImage ? store.session.lensFor(withoutCrop(state.params)) : null;
  const portrait = cropPortrait ?? (frameLens ? frameLens.frameHeight > frameLens.frameWidth : false);
  const cropRatio = frameLens ? cropAspectRatio(cropAspect, frameLens.frameWidth, frameLens.frameHeight, portrait) : null;
  const chooseAspect = (aspect: CropAspect, toPortrait: boolean) => {
    if (!frameLens) return;
    setCropAspect(aspect);
    setCropPortrait(toPortrait);
    const ratio = cropAspectRatio(aspect, frameLens.frameWidth, frameLens.frameHeight, toPortrait);
    store.setCrop(cropWithAspect(cropOf(state.params), ratio, frameLens.frameWidth, frameLens.frameHeight, sidesNow));
  };
  const maskView = masksMode && showMask && !showOriginal ? selectedId : null;
  const inInspector = !healMode && !masksMode && !geometryMode && !leaksMode && !fxMode && !flaresMode && !censorMode && !presetsMode;
  const checkView = !showOriginal && !maskView
    ? (healMode ? checkViewCode(retouchCheckMode, spotSensitivity) : inInspector ? portraitCheckView : 0)
    : 0;
  const censorView = censorMode && showCover && !showOriginal;
  const shaderParams = useMemo(
    () => (session.preview ? store.session.shaderParams(shown, state.defaults, session.lutData, maskView, session.filmData, session.retouchMap, checkView, censorView) : null),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [shown, state.defaults, session.lutData, session.filmData, session.lensInfo, session.base, session.bloomSources, session.bokehSource, session.flareSource, session.depthMap, skinMask, session.retouchMap, session.preview, maskView, checkView, censorView],
  );
  const splitShown = splitOn && !showOriginal && !autoWb && !geometryMode && !masksMode && !leaksMode && !fxMode && !flaresMode && !healMode && !censorMode
    && !looksArmed && !session.zoomCenter && !!session.preview;
  const splitParams = useMemo(
    () => (splitShown && session.preview
      ? store.session.shaderParams(originalParams, state.defaults, session.lutData, null, session.filmData, null, 0)
      : null),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [splitShown, originalParams, state.defaults, session.lutData, session.filmData, session.lensInfo, session.base, session.bloomSources, session.bokehSource, session.flareSource, session.depthMap, skinMask, session.preview],
  );

  // Histogram of the edited photo (not the crop tool's whole frame, no mask overlay), from the 512 px base copy,
  // a moment after the edits rest.
  const [histogram, setHistogram] = useState<Histogram | null>(null);
  const [clipWarning, setClipWarning] = useState(false);
  const editedKey = JSON.stringify(edited);
  useEffect(() => {
    const base = session.base;
    if (!session.preview || !base) {
      setHistogram(null);
      return;
    }
    const t = window.setTimeout(() => {
      try {
        const p = store.session.shaderParams(edited, state.defaults, session.lutData, null, session.filmData);
        setHistogram(histogramFromRgba(renderThumbnail(p, base, 256).data));
      } catch {
        setHistogram(null); // the warning stays usable; only the curve is missing
      }
    }, 150);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editedKey, state.defaults, session.lutData, session.filmData, session.base, session.bloomSources, session.bokehSource, session.flareSource, session.depthMap, skinMask, session.retouchMap, session.preview]);

  // Z: 100% at the pointer (or the middle of the photo when the pointer isn't on it), again to fit. Every mode but
  // Crop & rotate, which works on the uncropped fit view.
  const zoomKey = useRef({ zoomable, zoomExtra, hasImage });
  zoomKey.current = { zoomable, zoomExtra, hasImage };
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (!isTabShown('pro') || shortcutKey(e) !== 'z' || e.metaKey || e.ctrlKey || e.altKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      const k = zoomKey.current;
      if (!k.zoomable || !k.hasImage) return;
      e.preventDefault();
      if (store.session.state.zoomCenter) {
        store.session.exitZoom();
        return;
      }
      const p = pointer.current;
      if (p) store.toggleZoom(p[0], p[1], k.zoomExtra);
      if (!store.session.state.zoomCenter) store.toggleZoom(viewSize.current[0] / 2, viewSize.current[1] / 2, k.zoomExtra);
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [store]);

  // Ctrl/Cmd+Z undo, Shift+Ctrl/Cmd+Z or Ctrl+Y redo (a stroke is one step), except while typing a name.
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (!isTabShown('pro') || !(e.metaKey || e.ctrlKey) || e.altKey) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      const key = shortcutKey(e);
      if (key === 'z' && !e.shiftKey) store.undo();
      else if ((key === 'z' && e.shiftKey) || (key === 'y' && e.ctrlKey)) store.redo();
      else return;
      e.preventDefault();
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [store]);

  // Mask tool keys: B brush, E erase, V move, [ ] size, Space pan.
  const keys = useRef({ selectedId, brush });
  keys.current = { selectedId, brush };
  useEffect(() => {
    if (!masksMode) return;
    const typing = (t: EventTarget | null) =>
      t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox');
    const down = (e: KeyboardEvent) => {
      if (!isTabShown('pro') || typing(e.target)) return;
      const k = keys.current;
      const key = shortcutKey(e);
      if (e.metaKey || e.ctrlKey || e.altKey) {
        return;
      } else if (key === ' ') {
        setSpaceHeld(true);
      } else if (key === 'b' || key === 'e') {
        let id = k.selectedId;
        if (!id) {
          id = store.addLayer('brush');
          if (id) setSelectedLayer(id);
        }
        if (id) setMaskTool(key === 'b' ? 'brush' : 'erase');
      } else if (key === 'v') {
        setMaskTool('move');
      } else if (key === '[' || key === ']') {
        const size = radiusToSize(k.brush.radius) + (key === ']' ? 5 : -5);
        setBrush({ ...k.brush, radius: sizeToRadius(Math.min(100, Math.max(0, size))) });
      } else {
        return;
      }
      e.preventDefault();
    };
    const up = (e: KeyboardEvent) => {
      if (e.key === ' ') setSpaceHeld(false);
    };
    const blur = () => setSpaceHeld(false);
    window.addEventListener('keydown', down);
    window.addEventListener('keyup', up);
    window.addEventListener('blur', blur);
    return () => {
      window.removeEventListener('keydown', down);
      window.removeEventListener('keyup', up);
      window.removeEventListener('blur', blur);
      setSpaceHeld(false);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [masksMode, store]);

  // Censor (X toggles it from any tool but Masks, whose keys are its own).
  const openCensor = (open: boolean) => {
    setCensorMode(open);
    setHealMode(false);
    setFxMode(false);
    setFlaresMode(false);
    setGeometryMode(false);
    setPresetsMode(false);
    setMasksMode(false);
    setLeaksMode(false);
    if (open && censorTool === 'pick') setCensorTool('paint');
  };
  const censorToggle = useRef({ open: openCensor, censorMode, usable: false });
  censorToggle.current = { open: openCensor, censorMode, usable: hasImage && !busy };
  useEffect(() => {
    if (masksMode) return;
    const down = (e: KeyboardEvent) => {
      if (shortcutKey(e) !== 'x' || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (!isTabShown('pro') || !censorToggle.current.usable) return;
      if (document.querySelector('[role="dialog"], [aria-modal="true"], dialog[open]')) return;
      e.preventDefault();
      censorToggle.current.open(!censorToggle.current.censorMode);
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [masksMode]);

  /** The eyedropper: the photo's colour, as it develops, at image fractions (x, y) becomes the brush colour, or that of the layer's stripes or tape. */
  const pickCensorColour = (x: number, y: number) => {
    const preview = session.preview;
    if (!preview || !shaderParams) return;
    const ink = censorLayer != null && INK_LOOKS.includes(censorLayer.effect);
    const agxMatrices = ink && shaderParams.toneMapper === 0 && !shaderParams.displaySource;
    const hex = colourHex(sceneToDisplay(samplePreview(preview, x, y), shaderParams.whiteBalance, shaderParams.exposure, shaderParams.contrast, agxMatrices));
    rememberCensorColour(hex);
    if (ink) {
      store.updateCensor(censorLayer.id, (l) => ({ ...l, ink: hex }), true);
      setCensorTool('stripe');
      return;
    }
    setCensorBrush({ ...censorBrush, colour: hex });
    setCensorTool('paint');
  };
  /** Image fractions at the middle of what the preview shows (a new ellipse goes there). */
  const viewCentre = (): [number, number] => {
    if (!shaderParams) return [0.5, 0.5];
    const lens = shaderParams.lens;
    const c = session.zoomCenter ?? [lens.outputWidth / 2, lens.outputHeight / 2];
    const src = lens.source(c[0], c[1]);
    return [Math.min(1, Math.max(0, src[0] / lens.width)), Math.min(1, Math.max(0, src[1] / lens.height))];
  };

  /** The layer a press on the photo draws on: the selected one, or a new Lens blur layer. */
  const censorTarget = (): string | null => {
    if (censorId) return censorId;
    const id = store.addCensor('blur');
    if (id) setSelectedCensor(id);
    return id;
  };
  const addCensorShapes = (...shapes: CensorShape[]): boolean => {
    const id = censorTarget();
    if (!id || !store.addCensorShapes(id, ...shapes)) return false;
    setSelectedShape(shapes[shapes.length - 1].id);
    return true;
  };
  /** Stripes through the middle of the photo or along its sides, as wide as the layer's others. */
  const placeCensorStripes = (place: StripePlace) => {
    if (!shaderParams) return;
    addCensorShapes(...placedStripes(place, shaderParams.lens, censorShapes.find((s) => s.kind === 'stripe')?.ry ?? CENSOR_BAR_WIDTH));
  };

  // Censor keys: O ellipse, R rectangle, S stripe, P paint, E erase, I pick a colour, M show cover, [ ] brush size, Delete removes the
  // selected shape, Enter finishes, Space pans.
  const censorKeys = useRef({ censorBrush, censorId, shapeId });
  censorKeys.current = { censorBrush, censorId, shapeId };
  useEffect(() => {
    if (!censorMode) return;
    const typing = (t: EventTarget | null) =>
      t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox');
    const down = (e: KeyboardEvent) => {
      if (!isTabShown('pro') || typing(e.target) || e.metaKey || e.ctrlKey || e.altKey) return;
      const k = censorKeys.current;
      const key = shortcutKey(e);
      if (key === ' ') {
        setSpaceHeld(true);
      } else if (key === 'o') {
        setCensorTool('ellipse');
      } else if (key === 'r') {
        setCensorTool('rect');
      } else if (key === 's') {
        setCensorTool('stripe');
      } else if (key === 'm' && !e.repeat) {
        setShowCover((v) => !v);
      } else if ((e.key === 'Delete' || e.key === 'Backspace') && k.censorId && k.shapeId) {
        store.removeCensorShape(k.censorId, k.shapeId);
      } else if (key === 'p') {
        setCensorTool('paint');
      } else if (key === 'e') {
        setCensorTool('erase');
      } else if (key === 'i') {
        setCensorTool('pick');
      } else if (key === '[' || key === ']') {
        const size = censorBrushSize.to(k.censorBrush.radius) + (key === ']' ? 4 : -4);
        setCensorBrush({ ...k.censorBrush, radius: censorBrushSize.from(Math.min(100, Math.max(0, size))) });
      } else if (e.key === 'Enter' && !e.shiftKey && !e.repeat && !(e.target instanceof HTMLButtonElement)) {
        setCensorMode(false);
      } else {
        return;
      }
      e.preventDefault();
    };
    const up = (e: KeyboardEvent) => {
      if (e.key === ' ') setSpaceHeld(false);
    };
    const blur = () => setSpaceHeld(false);
    window.addEventListener('keydown', down);
    window.addEventListener('keyup', up);
    window.addEventListener('blur', blur);
    return () => {
      window.removeEventListener('keydown', down);
      window.removeEventListener('keyup', up);
      window.removeEventListener('blur', blur);
      setSpaceHeld(false);
    };
  }, [censorMode]);

  // B opens (or closes) the Healing brush from any other tool; inside Masks it stays that tool's brush.
  // The size last chosen, in Auto too.
  useEffect(() => {
    if (healMode) setHealBrush((b) => ({ ...b, radius: defaultHealBrush().radius }));
  }, [healMode]);
  const healToggle = useRef({ healMode, usable: false });
  healToggle.current = { healMode, usable: hasImage && !busy };
  useEffect(() => {
    if (masksMode) return;
    const down = (e: KeyboardEvent) => {
      if (shortcutKey(e) !== 'b' || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey || e.repeat) return;
      const t = e.target;
      if (t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox')) return;
      if (!isTabShown('pro') || !healToggle.current.usable) return;
      e.preventDefault();
      setHealMode(!healToggle.current.healMode);
      setCensorMode(false);
      setFxMode(false);
      setFlaresMode(false);
      setGeometryMode(false);
      setPresetsMode(false);
      setLeaksMode(false);
    };
    window.addEventListener('keydown', down);
    return () => window.removeEventListener('keydown', down);
  }, [masksMode]);

  // Healing brush keys: [ ] size, Shift+[ ] feather, 1/2/3 mode, H pins, V visualize spots, Alt source cursor, Delete removes selected, Enter finishes, Space pans.
  const healKeys = useRef({ healId, healBrush, healSpots, healPinVisibility, retouchCheckMode });
  healKeys.current = { healId, healBrush, healSpots, healPinVisibility, retouchCheckMode };
  useEffect(() => {
    if (!healMode) {
      setAltHeld(false);
      setRetouchCheckMode('off');
      return;
    }
    const typing = (t: EventTarget | null) =>
      t instanceof HTMLTextAreaElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox');
    const down = (e: KeyboardEvent) => {
      if (e.key === 'Alt') {
        setAltHeld(true);
        return;
      }
      if (!isTabShown('pro') || typing(e.target) || e.metaKey || e.ctrlKey || e.altKey) return;
      const k = healKeys.current;
      // With Shift, Latin layouts give { and } for the bracket keys: match those by the physical key.
      const key = e.shiftKey && (e.code === 'BracketLeft' || e.code === 'BracketRight') ? (e.code === 'BracketLeft' ? '[' : ']') : shortcutKey(e);
      const selSpot = k.healId ? k.healSpots.find((s) => s.id === k.healId) ?? null : null;
      if (key === ' ') {
        setSpaceHeld(true);
      } else if ((key === '[' || key === ']') && e.shiftKey) {
        const cur = selSpot ? selSpot.feather : k.healBrush.feather;
        const feather = Math.min(100, Math.max(0, cur + (key === ']' ? 10 : -10)));
        setHealBrush({ ...k.healBrush, feather });
        if (selSpot) store.updateHeal(selSpot.id, (s) => ({ ...s, feather }));
      } else if (key === '[' || key === ']') {
        const curR = selSpot ? selSpot.radius : k.healBrush.radius;
        const size = healSize.to(curR) + (key === ']' ? 5 : -5);
        const radius = Math.min(HEAL_RADIUS_MAX, Math.max(HEAL_RADIUS_MIN, healSize.from(Math.min(100, Math.max(0, size)))));
        rememberHealRadius(radius);
        setHealBrush({ ...k.healBrush, radius });
        if (selSpot) store.updateHeal(selSpot.id, (s) => ({ ...s, radius }));
      } else if (!e.shiftKey && !e.repeat && (key === '1' || key === '2')) {
        const m = key === '1' ? 'heal' : 'clone';
        setHealBrush({ ...k.healBrush, mode: m, chooseSource: m === 'clone' ? true : k.healBrush.chooseSource });
        if (selSpot) store.updateHeal(selSpot.id, (s) => ({ ...s, mode: m }), true);
      } else if (!e.shiftKey && !e.repeat && key === 'h') {
        const next: HealPinVisibility = k.healPinVisibility === 'auto' ? 'always' : k.healPinVisibility === 'always' ? 'hidden' : 'auto';
        setHealPinVisibility(next);
      } else if (!e.shiftKey && !e.repeat && key === 'v') {
        setRetouchCheckMode(k.retouchCheckMode === 'spots' ? 'off' : 'spots');
      } else if (e.key === 'Enter' && !e.shiftKey && !e.repeat && !(e.target instanceof HTMLButtonElement)) {
        setHealMode(false);
      } else if ((e.key === 'Delete' || e.key === 'Backspace') && k.healId) {
        store.removeHeal(k.healId);
        setSelectedHeal(null);
      } else {
        return;
      }
      e.preventDefault();
    };
    const up = (e: KeyboardEvent) => {
      if (e.key === ' ') setSpaceHeld(false);
      if (e.key === 'Alt') setAltHeld(false);
    };
    const blur = () => {
      setSpaceHeld(false);
      setAltHeld(false);
    };
    window.addEventListener('keydown', down);
    window.addEventListener('keyup', up);
    window.addEventListener('blur', blur);
    return () => {
      window.removeEventListener('keydown', down);
      window.removeEventListener('keyup', up);
      window.removeEventListener('blur', blur);
      setSpaceHeld(false);
      setAltHeld(false);
    };
  }, [healMode, store]);

  const presetActions = useMemo<PresetActions>(
    () => ({
      apply: store.applyPreset,
      save: store.savePreset,
      update: (p) => store.updatePreset(p.id),
      rename: (p, name) => store.renamePreset(p.id, name),
      delete: (p) => store.deletePreset(p.id),
      deleteBatch: (list) => store.deletePresets(list.map((p) => p.id)),
      export: store.exportPresets,
      import: (f) => void store.importPresets(f),
    }),
    [store],
  );

  const open = async () => {
    const [file] = await pickFiles(false, PHOTO_ACCEPT);
    if (file) void store.open(file);
  };
  const openFromGoogleDrive = async () => {
    try {
      const [file] = await openFromDrive(false, store.showMessage);
      if (file) void store.open(file);
    } catch (e) {
      store.showMessage(e instanceof Error ? e.message : String(e));
    }
  };

  // For keys the user gives to what has none from the start (the others are pressed as their usual key).
  const actions: Record<string, () => void> = {
    'pro.clipping': () => setClipWarning((on) => !on),
    'pro.exposureUp': () => nudgeExposure(0.1),
    'pro.exposureDown': () => nudgeExposure(-0.1),
    'pro.exposureUpMore': () => nudgeExposure(1 / 3),
    'pro.exposureDownMore': () => nudgeExposure(-1 / 3),
    'pro.exposureReset': () => nudgeExposure(null),
    'pro.rotateLeft': () => store.rotate(-1),
    'pro.rotateRight': () => store.rotate(1),
    'pro.flipHorizontal': () => store.flip(false),
    'pro.flipVertical': () => store.flip(true),
  };
  const latestActions = useRef(actions);
  latestActions.current = actions;
  const ready = useRef(false);
  ready.current = hasImage && !busy;
  useEffect(() => hotkeys.setActions(Object.fromEntries(Object.keys(latestActions.current).map((id) => [id, () => {
    if (isTabShown('pro') && ready.current) latestActions.current[id]();
  }]))), []);
  useEffect(() => {
    hotkeys.tool = looksAt ? 'looks' : tool === 'presets' ? null : tool;
    return () => {
      hotkeys.tool = null;
    };
  }, [looksAt, tool]);

  const copyDialog = useEditClipboardKeys('pro', hasImage && !busy, store.copyEdits, store.pasteEdits);
  // The tool bar's parts, which the website and the Windows app's wide window put in an order of their own.
  const bar = {
    title: (
      <div className="title">
        <div className="name">{state.fileName ?? 'RawBoy'}</div>
        {state.info && <div className="info">{state.info}</div>}
      </div>
    ),
    open: (
      <SourceMenu className="text open" title="Open" label="Open" onDevice={open} onDrive={openFromGoogleDrive} disabled={busy} alignLeft>
        <span className="label-wide">Open</span>
        <span className="icon-narrow"><OpenIcon /></span>
        <span className="tool-label">Open</span>
      </SourceMenu>
    ),
    crop: (
      <button type="button" className={`icon${geometryMode ? ' active' : ''}`} title={`Crop & rotate${hotkeys.hint('pro.crop')}`}
        onClick={() => {
          if (!geometryMode && session.zoomCenter) store.session.exitZoom(); // the crop tool works on the fit view
          setGeometryMode(!geometryMode);
          setHealMode(false);
          setCensorMode(false);
          setPresetsMode(false);
          setMasksMode(false);
          setLeaksMode(false);
          setFxMode(false);
          setFlaresMode(false);
        }} disabled={!hasImage || busy}>
        <CropRotateIcon />
        <span className="tool-label">Crop</span>
      </button>
    ),
    presets: (
      <button
        type="button"
        className={`icon${presetsMode ? ' active' : ''}`}
        title={`Presets${hotkeys.hint('pro.presets')}`}
        data-command="presets"
        onClick={() => {
          setPresetsMode(!presetsMode);
          setHealMode(false);
          setCensorMode(false);
          setGeometryMode(false);
          setMasksMode(false);
          setLeaksMode(false);
          setFxMode(false);
          setFlaresMode(false);
        }}
        disabled={busy}
      >
        <PresetsIcon />
        <span className="tool-label">Presets</span>
      </button>
    ),
    masks: (
      <button
        type="button"
        className={`icon${masksMode ? ' active' : ''}`}
        title={`Masks${hotkeys.hint('pro.masks')}`}
        data-command="masks"
        onClick={() => {
          setMasksMode(!masksMode);
          setHealMode(false);
          setCensorMode(false);
          setGeometryMode(false);
          setPresetsMode(false);
          setLeaksMode(false);
          setFxMode(false);
          setFlaresMode(false);
        }}
        disabled={!hasImage || busy}
      >
        <MasksIcon />
        <span className="tool-label">Masks</span>
      </button>
    ),
    leaks: (
      <button
        type="button"
        className={`icon${leaksMode ? ' active' : ''}`}
        title={`Light leaks${hotkeys.hint('pro.leaks')}`}
        data-command="leaks"
        onClick={() => {
          setLeaksMode(!leaksMode);
          setHealMode(false);
          setCensorMode(false);
          setFxMode(false);
          setFlaresMode(false);
          setGeometryMode(false);
          setPresetsMode(false);
          setMasksMode(false);
        }}
        disabled={!hasImage || busy}
      >
        <LeakIcon />
        <span className="tool-label">Leaks</span>
      </button>
    ),
    fx: (
      <button
        type="button"
        className={`icon${fxMode ? ' active' : ''}`}
        title={`Light effects${hotkeys.hint('pro.effects')}: lightning, sparks, trails, swirls`}
        data-command="effects"
        onClick={() => {
          setFxMode(!fxMode);
          setFlaresMode(false);
          setHealMode(false);
          setCensorMode(false);
          setGeometryMode(false);
          setPresetsMode(false);
          setMasksMode(false);
          setLeaksMode(false);
        }}
        disabled={!hasImage || busy}
      >
        <FxIcon />
        <span className="tool-label">Effects</span>
      </button>
    ),
    flares: (
      <button
        type="button"
        className={`icon${flaresMode ? ' active' : ''}`}
        title={`Lens flares${hotkeys.hint('pro.flares')}: sun stars, ghosts, streaks, glare`}
        data-command="flares"
        onClick={() => {
          setFlaresMode(!flaresMode);
          setFxMode(false);
          setHealMode(false);
          setCensorMode(false);
          setGeometryMode(false);
          setPresetsMode(false);
          setMasksMode(false);
          setLeaksMode(false);
        }}
        disabled={!hasImage || busy}
      >
        <FlareIcon />
        <span className="tool-label">Flares</span>
      </button>
    ),
    heal: (
      <button
        type="button"
        className={`icon${healMode ? ' active' : ''}`}
        title={`Healing brush${hotkeys.hint('pro.heal')}: remove dust, blemishes and small objects`}
        data-command="heal"
        onClick={() => {
          setHealMode(!healMode);
          setCensorMode(false);
          setFxMode(false);
          setFlaresMode(false);
          setGeometryMode(false);
          setPresetsMode(false);
          setMasksMode(false);
          setLeaksMode(false);
        }}
        disabled={!hasImage || busy}
      >
        <HealIcon />
        <span className="tool-label">Heal</span>
      </button>
    ),
    censor: (
      <button
        type="button"
        className={`icon${censorMode ? ' active' : ''}`}
        title={`Censor${hotkeys.hint('pro.censor')}: cover parts of the photo with a lens blur, light, stripes, tape or a painted look`}
        onClick={() => openCensor(!censorMode)}
        disabled={!hasImage || busy}
      >
        <CensorIcon />
        <span className="tool-label">Censor</span>
      </button>
    ),
    undo: (
      <button type="button" className="icon" title={`Undo${hotkeys.hint('app.undo')}`} aria-label="Undo" onClick={store.undo} disabled={!state.canUndo || busy}>
        <UndoIcon />
        <span className="tool-label">Undo</span>
      </button>
    ),
    redo: (
      <button type="button" className="icon" title={`Redo${hotkeys.hint('app.redo')}`} aria-label="Redo" onClick={store.redo} disabled={!state.canRedo || busy}>
        <UndoIcon redo />
        <span className="tool-label">Redo</span>
      </button>
    ),
    reset: (
      <button type="button" className="icon" title={`Reset all${hotkeys.hint('pro.reset')}`} data-command="reset" aria-label="Reset all" onClick={store.reset} disabled={!hasImage || busy}>
        <ResetIcon />
        <span className="tool-label">Reset</span>
      </button>
    ),
    looks: (
      <button
        type="button"
        className={`icon${looksArmed ? ' active' : ''}`}
        title={`Looks${hotkeys.hint('pro.looks')}: click the photo to see that area in every LUT and film stock`}
        data-command="looks"
        aria-pressed={looksArmed}
        onClick={() => {
          if (looksArmed) closeLooks();
          else {
            setLooksArmed(true);
            setPickingWhite(false);
            setPickingDepth(false);
          }
        }}
        disabled={!hasImage || busy || geometryMode || shapesMode || presetsMode || autoWb}
      >
        <LooksIcon />
        <span className="tool-label">Looks</span>
      </button>
    ),
    autoDev: (
      <button type="button" className={wide ? 'icon' : 'auto-button'} title={`Auto light and colour (keeps the LUT)${hotkeys.hint('pro.autoDev')}`} data-command="autoDev" onClick={store.applyAuto} disabled={!hasImage || busy}>{wide ? <><AutoIcon /><span className="tool-label">Auto Dev</span></> : 'Auto Dev'}</button>
    ),
    copyPrevious: (
      <button
        type="button"
        className={wide ? 'icon' : 'text copy-previous-edits'}
        title={`Copy edits from ${state.previousFileName ?? 'the previous photo'}${hotkeys.hint('pro.copyPrevious')}`}
        onClick={store.copyPreviousEdits}
        disabled={!hasImage || busy || state.previousFileName == null}
      >
        {wide ? <><CopyIcon /><span className="tool-label">Copy</span></> : 'Copy previous edits'}
      </button>
    ),
    toAuto: (
      <button
        type="button"
        className={wide ? 'icon' : 'text to-auto'}
        title={`${backToAuto ? 'Back to' : 'Add to'} the Auto tab with these edits${hotkeys.hint('pro.toAuto')}`}
        data-command="toAuto"
        onClick={onSendToAuto}
        disabled={!hasImage || busy}
      >
        {wide
          ? <><ToAutoIcon /><span className="tool-label">To Auto</span></>
          : <><span className="wide-only">{backToAuto ? 'Back to' : 'Send to'}</span><span className="narrow-only">To</span> Auto</>}
      </button>
    ),
    export: (
      <button type="button" className="primary" data-command="export" onClick={() => setShowExport(true)} disabled={!hasImage || busy || batchRunning}>{pickedCount ? `Export ${pickedCount}` : 'Export'}</button>
    ),
  };
  return (
    <div className={`editor${photoOnly ? ' photo-only' : ''}`}>
      {copyDialog}
      {wide ? (
        <header className="toolbar pro-toolbar desktop-bar">
          <AppSwitcher />
          {bar.open}
          {bar.title}
          <div className="bar-group">{bar.crop}{bar.masks}{bar.leaks}{bar.fx}{bar.flares}{bar.heal}{bar.censor}{bar.presets}{bar.looks}</div>
          <div className="bar-group">{bar.autoDev}{bar.toAuto}{bar.copyPrevious}{bar.reset}{bar.undo}{bar.redo}</div>
          {bar.export}
          <HelpButton />
        </header>
      ) : (
        <header className="toolbar pro-toolbar">
          <AppSwitcher />
          {bar.title}
          {bar.open}
          {bar.crop}
          {bar.presets}
          {bar.masks}
          {bar.leaks}
          {bar.fx}
          {bar.flares}
          {bar.heal}
          {bar.censor}
          {bar.undo}
          {bar.redo}
          {bar.reset}
          {bar.looks}
          {bar.autoDev}
          {bar.copyPrevious}
          <span className="row-break" />
          {bar.toAuto}
          {bar.export}
          <HelpButton />
        </header>
      )}
      <div className={`workspace${pickingWhite || pickingDepth ? ' picking-white' : ''}${filmstrip ? ' with-filmstrip' : ''}`}>
        <Preview
          session={showOriginal && session.unhealedPreview ? { ...session, preview: session.unhealedPreview, detail: null } : aiDenoise.displaySession}
          params={shaderParams}
          frame={FRAME_WIDTH}
          frameGrey={FrameColors[state.frameColor].level}
          clipWarning={clipWarning && !showOriginal}
          margin={shapesMode ? maskMargin : 0}
          onViewSize={(w, h, f) => {
            viewSize.current = [w, h];
            store.setViewSize(w, h, f);
          }}
          onPointerAt={(p) => {
            pointer.current = p;
          }}
          // Zoom and frame colour work on the cropped view; the crop tool shows the whole frame.
          onToggleZoom={(x, y) => zoomable && store.toggleZoom(x, y, zoomExtra)}
          onClick={(x, y) => {
            if (!zoomable || shapesMode) return;
            if (looksArmed) {
              const d = window.devicePixelRatio || 1;
              setLooksAt({ x: x / d, y: y / d });
            } else if (pickingWhite) {
              setPickingWhite(false);
              void store.pickWhite(x, y);
            } else if (pickingDepth) {
              setPickingDepth(false);
              store.pickDepth(x, y);
            } else {
              store.onPreviewClick(x, y);
            }
          }}
          onPan={(dx, dy) => zoomable && store.pan(dx, dy)}
          onZoomBy={(x, y, f) => zoomable && store.zoomBy(x, y, f, zoomExtra)}
          onCompare={setComparing}
          zoomHint={zoomable}
        >
          {geometryMode && !session.zoomCenter && shaderParams && (
            <CropOverlay
              frameWidth={shaderParams.lens.outputWidth}
              frameHeight={shaderParams.lens.outputHeight}
              crop={cropToView(cropOf(state.params), sidesNow)}
              ratio={cropRatio}
              frame={FRAME_WIDTH}
              onChange={(c) => store.setCrop(cropFromView(c, sidesNow))}
              snapTo={extendOn ? cropToView(FULL_CROP, sidesNow) : undefined}
              rotate={{ angle: state.params.straighten, onChange: (deg) => store.update({ ...state.params, straighten: deg }) }}
            />
          )}
          {autoWb && !geometryMode && !shapesMode && !session.zoomCenter && !showOriginal && shaderParams && (
            <AutoWbOverlay
              frameWidth={shaderParams.lens.outputWidth}
              frameHeight={shaderParams.lens.outputHeight}
              rect={autoWbRect}
              frame={FRAME_WIDTH}
              onChange={(next) => {
                setAutoWbRect(next);
                store.autoWhiteBalance(next);
              }}
            />
          )}
          {masksMode && !showOriginal && shaderParams && (
            <MaskOverlay
              lens={shaderParams.lens}
              layers={layers}
              selectedId={selectedId}
              frame={FRAME_WIDTH + maskMargin}
              zoomFrame={FRAME_WIDTH}
              zoomCenter={session.zoomCenter}
              zoomScale={session.zoomScale}
              tool={selectedId ? maskTool : 'move'}
              brush={brush}
              passThrough={spaceHeld}
              onSelect={setSelectedLayer}
              onChange={(id, shape) => store.updateLayer(id, (l) => ({ ...l, shape }))}
              onStrokeBegin={store.beginStroke}
              onStrokeExtend={store.extendStroke}
              onStrokeEnd={store.endStroke}
              onStrokeCancel={store.cancelStroke}
            />
          )}
          {leaksMode && !showOriginal && shaderParams && (
            <MaskOverlay
              lens={shaderParams.lens}
              layers={[...leaks.map(leakLayer), ...filmLeaks.map(filmLeakLayer)]}
              selectedId={leakId}
              frame={FRAME_WIDTH + maskMargin}
              zoomFrame={FRAME_WIDTH}
              zoomCenter={session.zoomCenter}
              zoomScale={session.zoomScale}
              tool="move"
              brush={brush}
              passThrough={spaceHeld}
              grabInside
              onSelect={setSelectedLeak}
              onChange={(id, shape) => store.updateLeak(id, (l) => withLeakShape(l, shape))}
              onBend={(id, bend) => store.updateLeak(id, (l) => ({ ...l, bend }))}
              onReshape={(id, radii) => store.updateLeak(id, (l) => ({ ...l, radii }))}
              onBoxChange={(id, box) => store.updateFilmLeak(id, (l) => ({ ...l, ...box }))}
              onStrokeBegin={() => {}}
              onStrokeExtend={() => {}}
              onStrokeEnd={() => {}}
            />
          )}
          {fxMode && !showOriginal && shaderParams && (
            <MaskOverlay
              lens={shaderParams.lens}
              layers={effects.map(fxLayer)}
              selectedId={fxId}
              frame={FRAME_WIDTH + maskMargin}
              zoomFrame={FRAME_WIDTH}
              zoomCenter={session.zoomCenter}
              zoomScale={session.zoomScale}
              tool="move"
              brush={brush}
              passThrough={spaceHeld}
              grabInside
              onSelect={setSelectedFx}
              onChange={(id, shape) => store.updateEffect(id, (e) => withFxShape(e, shape))}
              onStrokeBegin={() => {}}
              onStrokeExtend={() => {}}
              onStrokeEnd={() => {}}
            />
          )}
          {flaresMode && !showOriginal && shaderParams && (
            <FlareOverlay
              lens={shaderParams.lens}
              flares={flares}
              selectedId={flareId}
              frame={FRAME_WIDTH + maskMargin}
              zoomFrame={FRAME_WIDTH}
              zoomCenter={session.zoomCenter}
              zoomScale={session.zoomScale}
              passThrough={spaceHeld}
              onSelect={setSelectedFlare}
              onChange={(id, change) => store.updateFlare(id, (f) => ({ ...f, ...change }))}
            />
          )}
          {healMode && !showOriginal && shaderParams && (
            <HealOverlay
              lens={shaderParams.lens}
              spots={healSpots}
              selectedId={healId}
              resolvedSources={session.resolvedHealSources}
              radius={healBrush.radius}
              chooseSource={healBrush.chooseSource}
              sourceOffset={healBrush.offset}
              pickedSource={healBrush.pickedSource}
              pinVisibility={healPinVisibility}
              frame={FRAME_WIDTH + maskMargin}
              zoomFrame={FRAME_WIDTH}
              zoomCenter={session.zoomCenter}
              zoomScale={session.zoomScale}
              passThrough={spaceHeld}
              altHeld={altHeld}
              onSelect={setSelectedHeal}
              onPickSource={(x, y) => {
                setHealBrush({ ...healBrush, chooseSource: true, pickedSource: [x, y] });
                store.showMessage('Source sampled — click or paint to heal/clone from here');
              }}
              onAdd={(x, y, source) => {
                const spot = newHealSpot(x, y, healBrush.radius, source, healBrush.feather, healBrush.opacity, healBrush.mode);
                if (!store.addHeal(spot)) return null;
                if (source && healBrush.pickedSource) {
                  setHealBrush({ ...healBrush, offset: [source[0] - x, source[1] - y], pickedSource: null });
                }
                setSelectedHeal(spot.id);
                return spot.id;
              }}
              onExtend={(id, x, y) => store.extendHeal(id, [x, y])}
              onEnd={store.endHeal}
              onCancelAdd={store.cancelHeal}
              onSource={(id, x, y) => {
                const spot = healSpots.find((h) => h.id === id);
                if (spot) setHealBrush({ ...healBrush, offset: [x - spot.x, y - spot.y], pickedSource: null });
                store.updateHeal(id, (h) => ({ ...h, source: [x, y] }));
              }}
              onMove={(id, dx, dy) => {
                const clamp = (v: number) => Math.min(1, Math.max(0, v));
                store.updateHeal(id, (h) => ({
                  ...h,
                  x: clamp(h.x + dx),
                  y: clamp(h.y + dy),
                  path: h.path.map((v, idx) => clamp(v + (idx % 2 === 0 ? dx : dy))),
                }));
              }}
            />
          )}
          {censorMode && !showOriginal && shaderParams && (
            <CensorOverlay
              lens={shaderParams.lens}
              layer={censorLayer}
              shapeId={shapeId}
              tool={censorTool}
              brush={censorBrush}
              frame={FRAME_WIDTH + maskMargin}
              zoomFrame={FRAME_WIDTH}
              zoomCenter={session.zoomCenter}
              zoomScale={session.zoomScale}
              passThrough={spaceHeld}
              onBegin={(stroke) => {
                const id = censorTarget();
                return id != null && store.beginCensorStroke(id, stroke);
              }}
              onExtend={(strokeId, pts, widths) => censorId && store.extendCensorStroke(censorId, strokeId, pts, widths)}
              onEnd={store.endCensorStroke}
              onCancel={store.cancelCensorStroke}
              onSelectShape={setSelectedShape}
              onAddShape={addCensorShapes}
              onShape={(shape) => censorId && store.updateCensor(censorId, (l) => ({ ...l, shapes: l.shapes.map((x) => (x.id === shape.id ? shape : x)) }))}
              onPick={pickCensorColour}
            />
          )}
          {looksArmed && looksAt && !showOriginal && (
            <LookSelector
              key={state.fileName ?? ''}
              session={store.session}
              state={session}
              params={state.params}
              defaults={state.defaults}
              frame={FRAME_WIDTH}
              at={looksAt}
              onPick={(next) => {
                store.setLook(next);
                closeLooks();
              }}
              onClose={closeLooks}
            />
          )}
          {looksArmed && !looksAt && session.preview && <PreviewLabel>Click the photo to compare looks</PreviewLabel>}
          {maskView && !session.zoomCenter && <PreviewLabel>Mask</PreviewLabel>}
          {state.loading && <div className="center"><span className="spinner" /></div>}
          {!session.preview && !state.loading && (
            <div className="center empty">
              <button type="button" className="primary" onClick={open}>Open a photo</button>
              {driveConfigured() && <button type="button" className="text" onClick={openFromGoogleDrive}>Open from Google Drive</button>}
              <p>or drop one here. Double-click the photo (or press Z) for 100%, drag to pan; press and hold to compare with the as-shot render.</p>
            </div>
          )}
          {session.zoomCenter && !showOriginal && (
            <PreviewLabel>
              {[
                zoomLabel(session.zoomScale),
                maskView ? 'Mask' : null,
                aiDenoise.status.kind === 'running' ? `AI denoise ${aiDenoise.status.done}/${aiDenoise.status.total}` : null,
              ].filter(Boolean).join(' · ')}
            </PreviewLabel>
          )}
          {showOriginal && session.preview && <PreviewLabel>Original</PreviewLabel>}
          {splitShown && (session.unhealedPreview ?? session.preview) && (
            <SplitCompare
              image={(session.unhealedPreview ?? session.preview)!}
              params={splitParams}
              frame={FRAME_WIDTH}
              frameGrey={FrameColors[state.frameColor].level}
              fraction={splitAt}
              onFraction={(f) => setSplitAt(clampSplit(f))}
            />
          )}
          {session.preview && !state.loading && (
            <div className="compare-toggles">
              <button
                type="button"
                className={`compare-toggle${splitOn ? ' active' : ''}`}
                title="Before/after slider: drag the divider (Y)"
                aria-pressed={splitOn}
                onPointerDown={(e) => e.stopPropagation()}
                onClick={() => {
                  if (!splitOn) setCompareLatched(false);
                  setSplitOn(!splitOn);
                }}
              >
                Split
              </button>
              <button
                type="button"
                className={`compare-toggle${compareLatched ? ' active' : ''}`}
                title={'Compare with the as-shot render (\\)'}
                aria-pressed={compareLatched}
                onPointerDown={(e) => e.stopPropagation()}
                onClick={() => setCompareLatched(!compareLatched)}
              >
                {compareLatched ? 'Original' : 'Compare'}
              </button>
            </div>
          )}
          {state.exporting && <progress className="export-progress" value={state.exportProgress} max={1} />}
        </Preview>
        {filmstrip}
        {hasImage ? (
          <aside className="sidebar">
            {geometryMode ? (
              <GeometryPanel
                params={state.params}
                onChange={store.update}
                onRotate={(q) => {
                  store.rotate(q);
                  if (cropPortrait != null) setCropPortrait(!cropPortrait); // a locked shape turns with the picture
                }}
                onFlip={store.flip}
                aspect={cropAspect}
                portrait={portrait}
                sides={sidesNow}
                onSides={(next) => {
                  setCropSides(next);
                  if (!sameSides(next, sidesNow)) store.setCrop(cropWithin(cropOf(state.params), next));
                }}
                onAspect={chooseAspect}
                onResetCrop={() => {
                  setCropSides(NO_SIDES);
                  setCropAspect('free');
                  setCropPortrait(null);
                  store.setCrop(FULL_CROP);
                }}
                onDone={() => setGeometryMode(false)}
              />
            ) : masksMode ? (
              <MasksPanel
                layers={layers}
                selectedId={selectedId}
                showMask={showMask}
                onSelect={setSelectedLayer}
                onAdd={(kind) => {
                  const id = store.addLayer(kind);
                  if (id) setSelectedLayer(id);
                  setMaskTool(kind === 'brush' ? 'brush' : 'move');
                }}
                onUpdate={store.updateLayer}
                onRemove={store.removeLayer}
                onShowMask={setShowMask}
                onDone={() => setMasksMode(false)}
                tool={maskTool}
                onTool={setMaskTool}
                brush={brush}
                onBrush={setBrush}
                onUndoStroke={store.undoStroke}
                onClearBrush={store.clearBrush}
              />
            ) : leaksMode ? (
              <LeaksPanel
                leaks={leaks}
                filmLeaks={filmLeaks}
                selectedId={leakId}
                onSelect={setSelectedLeak}
                onAdd={(kind) => {
                  const id = store.addLeak(kind);
                  if (id) setSelectedLeak(id);
                }}
                onUpdate={store.updateLeak}
                onRemove={store.removeLeak}
                onAddFilm={(type, shortSideSprockets) => {
                  const aspect = shaderParams ? shaderParams.lens.width / shaderParams.lens.height : 1.5;
                  const id = store.addFilmLeak(type, aspect, Math.random(), shortSideSprockets);
                  if (id) setSelectedLeak(id);
                }}
                onRollFilm={(type, shortSideSprockets) => {
                  const aspect = shaderParams ? shaderParams.lens.width / shaderParams.lens.height : 1.5;
                  const id = store.rollFilmLeaks(type, aspect, leakId, Math.random(), shortSideSprockets);
                  if (id) setSelectedLeak(id);
                }}
                onUpdateFilm={store.updateFilmLeak}
                onRemoveFilm={store.removeFilmLeak}
                taken={censorLeakCount(censorLayers)}
                onDone={() => setLeaksMode(false)}
              />
            ) : fxMode ? (
              <FxPanel
                effects={effects}
                aspect={shaderParams ? shaderParams.lens.width / shaderParams.lens.height : 1.5}
                selectedId={fxId}
                onSelect={setSelectedFx}
                onAdd={(kind) => {
                  const id = store.addEffect(kind, shaderParams ? shaderParams.lens.width / shaderParams.lens.height : undefined);
                  if (id) setSelectedFx(id);
                }}
                onUpdate={store.updateEffect}
                onRemove={store.removeEffect}
                onDone={() => setFxMode(false)}
              />
            ) : flaresMode ? (
              <FlaresPanel
                flares={flares}
                taken={censorFlareCount(censorLayers)}
                selectedId={flareId}
                onSelect={setSelectedFlare}
                onAdd={(type) => {
                  const id = store.addFlare(type, shaderParams ? shaderParams.lens.width / shaderParams.lens.height : undefined);
                  if (id) setSelectedFlare(id);
                }}
                onUpdate={store.updateFlare}
                onRemove={store.removeFlare}
                onDone={() => setFlaresMode(false)}
              />
            ) : healMode ? (
              <HealPanel
                spots={healSpots}
                selectedId={healId}
                brush={healBrush}
                resolvedSources={session.resolvedHealSources}
                pinVisibility={healPinVisibility}
                checkMode={retouchCheckMode}
                spotSensitivity={spotSensitivity}
                working={session.blemish.working}
                onSelect={setSelectedHeal}
                onBrush={setHealBrush}
                onPinVisibility={setHealPinVisibility}
                onCheckMode={setRetouchCheckMode}
                onSpotSensitivity={setSpotSensitivity}
                onUpdate={store.updateHeal}
                onRemove={(id) => {
                  store.removeHeal(id);
                  if (id === healId) setSelectedHeal(null);
                }}
                onClear={() => {
                  store.clearHeal();
                  setSelectedHeal(null);
                }}
                onDone={() => setHealMode(false)}
              />
            ) : censorMode ? (
              <CensorPanel
                layers={censorLayers}
                selectedId={censorId}
                tool={censorTool}
                brush={censorBrush}
                onSelect={setSelectedCensor}
                onTool={setCensorTool}
                onBrush={setCensorBrush}
                onAdd={(effect) => {
                  const id = store.addCensor(effect);
                  if (id) setSelectedCensor(id);
                }}
                onUpdate={store.updateCensor}
                onRemove={store.removeCensor}
                onUndoStroke={store.undoCensorStroke}
                onClear={store.clearCensor}
                shapeId={shapeId}
                onAddShape={(kind) => addCensorShapes(newCensorShape(kind, ...viewCentre()))}
                onPlaceStripes={placeCensorStripes}
                onRemoveShape={(id) => censorId && store.removeCensorShape(censorId, id)}
                hasRoom={store.censorRoom}
                showCover={showCover}
                onShowCover={setShowCover}
                onDone={() => setCensorMode(false)}
              />
            ) : presetsMode ? (
              <PresetsPanel
                presets={state.presets}
                actions={presetActions}
                onDone={() => setPresetsMode(false)}
                hasStrokes={layers.some((l) => l.strokes.length > 0)}
              />
            ) : (
              <>
                <HistogramView histogram={histogram} active={clipWarning} onToggle={() => setClipWarning(!clipWarning)} />
                <ControlsPanel
                  params={state.params}
                  defaults={state.defaults}
                  onChange={store.update}
                  lutLoading={state.params.lut != null && session.lutData?.id !== state.params.lut}
                  onSelectLut={store.selectLut}
                  filmLoading={state.params.film != null && session.filmData?.stock.id !== state.params.film}
                  onToneMapper={store.setToneMapper}
                  onFilm={store.useFilm}
                  onSelectFilm={store.selectFilm}
                  onStepFilm={store.stepFilm}
                  lens={session.lensInfo}
                  lensfun={store.lensfun}
                  skin={session.skin}
                  blemish={session.blemish}
                  retouch={{ working: session.retouchWorking, ready: session.retouchMap != null }}
                  portraitCheckView={portraitCheckView}
                  onPortraitCheckView={(code) => {
                    setPortraitCheckView(code);
                    if (code === -1) store.session.requestSkinMask();
                  }}
                  depthMap={session.depthMap}
                  depthSource={session.depth}
                  pickingDepth={pickingDepth}
                  onPickDepth={() => {
                    const next = !pickingDepth;
                    setPickingDepth(next);
                    if (next) {
                      setPickingWhite(false);
                      setAutoWb(false);
                      setLooksArmed(false);
                    }
                  }}
                  pickingWhite={pickingWhite}
                  onPickWhite={() => {
                    const next = !pickingWhite;
                    setPickingWhite(next);
                    if (next) {
                      setAutoWb(false);
                      setPickingDepth(false);
                    }
                  }}
                  autoWb={autoWb}
                  onAutoWb={() => {
                    const next = !autoWb;
                    setAutoWb(next);
                    if (next) {
                      setPickingWhite(false);
                      store.session.exitZoom();
                      store.autoWhiteBalance(autoWbRect, true);
                    }
                  }}
                  onResetWb={() => {
                    setAutoWb(false);
                    setPickingWhite(false);
                    store.resetWhiteBalance();
                  }}
                  autoDenoise={state.autoDenoise}
                  onToggleAutoDenoise={() => void store.toggleAutoDenoise()}
                  aiDenoiseStatus={aiDenoise.status}
                  aiDenoiseFitOnly={aiDenoise.fitViewOnly}
                  aiDenoiseOffered={aiDenoiseOffered}
                  onEnableAutoDenoise={() => {
                    if (!store.state.autoDenoise) void store.toggleAutoDenoise();
                  }}
                  onSaveLensPreset={store.saveLensPreset}
                  chosenTab={state.controlsTab}
                  onTab={store.setControlsTab}
                  inspector={wide}
                />
              </>
            )}
          </aside>
        ) : presetsMode ? (
          // Without a photo the presets can still be imported, exported, renamed and deleted.
          <aside className="sidebar">
            <PresetsPanel presets={state.presets} actions={presetActions} onDone={() => setPresetsMode(false)} hasImage={false} />
          </aside>
        ) : null}
      </div>
      {showExport && shaderParams && (
        <ExportDialog
          initial={state.exportSettings}
          sourceName={state.fileName ?? 'image'}
          outputSize={[shaderParams.lens.outputWidth, shaderParams.lens.outputHeight]}
          film={filmScanApplies(shaderParams)}
          count={pickedCount || 1}
          beside={(store.file && platform().folderOf?.(store.file)) ?? null}
          onDismiss={() => setShowExport(false)}
          onExport={async (s, { destination, subfolder, place }) => {
            setShowExport(false);
            if (pickedCount) return picked!.export(s, place?.folder ?? null, subfolder);
            // A subfolder needs a folder to make it in: asked here, from the click, where the browser can write into one.
            if (!place && destination === 'device' && !(subfolder && canPickOutputFolder())) return void store.export(s);
            try {
              let folder: OutputFolder | null;
              if (place) {
                folder = localFolder(place.folder ?? place.beside);
              } else if (destination === 'drive') {
                folder = await pickDriveFolder();
              } else {
                const dir = await pickOutputFolder().catch(() => null); // cancelled
                folder = dir && localFolder(dir);
              }
              if (folder) void store.export(s, await intoSubfolder(folder, subfolder));
            } catch (e) {
              store.showMessage(e instanceof Error ? e.message : String(e));
            }
          }}
        />
      )}
    </div>
  );
}

/** Material "folder_open" icon (Apache 2.0), as in app-pro: Open on narrow screens. */
function OpenIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="currentColor" style={{ display: 'block' }} aria-hidden="true">
      <path d="M20,6h-8l-2,-2H4c-1.1,0 -1.99,0.9 -1.99,2L2,18c0,1.1 0.9,2 2,2h16c1.1,0 2,-0.9 2,-2V8c0,-1.1 -0.9,-2 -2,-2zM20,18H4V8h16v10z" />
    </svg>
  );
}

/** Material "crop_rotate" icon (Apache 2.0), as in app-pro: an arrow glyph looked like Reset next to it. */
export function CropRotateIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="currentColor" style={{ display: 'block' }} aria-hidden="true">
      <path d="M7.47,21.49C4.2,19.93 1.86,16.76 1.5,13H0c0.51,6.16 5.66,11 11.95,11 0.23,0 0.44,-0.02 0.66,-0.03L8.8,20.15l-1.33,1.34zM12.05,0c-0.23,0 -0.44,0.02 -0.66,0.04l3.81,3.81 1.33,-1.33C19.8,4.07 22.14,7.24 22.5,11H24c-0.51,-6.16 -5.66,-11 -11.95,-11zM16,14h2V8c0,-1.11 -0.9,-2 -2,-2h-6v2h6v6zM8,16V4H6v2H4v2h2v8c0,1.1 0.89,2 2,2h8v2h2v-2h2v-2H8z" />
    </svg>
  );
}

/** Material "settings_backup_restore" icon (Apache 2.0), as in app-pro: ↺ read as reload. */
function ResetIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="currentColor" style={{ display: 'block' }} aria-hidden="true">
      <path d="M14,12c0,-1.1 -0.9,-2 -2,-2s-2,0.9 -2,2 0.9,2 2,2 2,-0.9 2,-2zM12,3c-4.97,0 -9,4.03 -9,9H0l4,4 4,-4H5c0,-3.87 3.13,-7 7,-7s7,3.13 7,7 -3.13,7 -7,7c-1.51,0 -2.91,-0.49 -4.06,-1.3l-1.42,1.44C8.04,20.3 9.94,21 12,21c4.97,0 9,-4.03 9,-9s-4.03,-9 -9,-9z" />
    </svg>
  );
}

/**
 * A light leak as the overlay draws it: a radial shape with the leak's form; its feather ring marks where the blurred
 * core is fully white (the shader's blur, 0.03 + 0.6 x softness, in shape radii).
 */
const leakLayer = (l: LightLeak) => ({
  id: l.id,
  enabled: l.enabled,
  strokes: [],
  leak: { kind: l.kind, bend: l.bend, taper: l.taper, radii: l.radii },
  shape: { kind: 'radial' as const, cx: l.cx, cy: l.cy, rx: l.rx, ry: l.ry, angle: l.angle, feather: 3 + 0.6 * l.softness },
});

const withLeakShape = (l: LightLeak, s: MaskShape): LightLeak =>
  s.kind === 'radial' ? { ...l, cx: s.cx, cy: s.cy, rx: s.rx, ry: s.ry, angle: s.angle } : l;

/** A generated film leak as the overlay draws it: its box with the source side marked. */
const filmLeakLayer = (l: FilmLeak) => ({
  id: l.id,
  enabled: l.enabled,
  strokes: [],
  box: { cx: l.cx, cy: l.cy, w: l.w, h: l.h, angle: l.angle, turn: l.turn },
  shape: { kind: 'radial' as const, cx: l.cx, cy: l.cy, rx: l.w / 2, ry: l.h / 2, angle: 0, feather: 1 },
});

/** A light effect as the overlay draws it: a radial shape (an ellipse round its box) with no feather ring. */
const fxLayer = (e: LightEffect) => ({
  id: e.id,
  enabled: e.enabled,
  strokes: [],
  shape: { kind: 'radial' as const, cx: e.cx, cy: e.cy, rx: e.rx, ry: e.ry, angle: e.angle, feather: 1 },
});

const withFxShape = (e: LightEffect, s: MaskShape): LightEffect =>
  s.kind === 'radial' ? { ...e, cx: s.cx, cy: s.cy, rx: s.rx, ry: s.ry, angle: s.angle } : e;

/** Light effects: a forked lightning bolt. */
function FxIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round" style={{ display: 'block' }} aria-hidden="true">
      <path d="M13 2L8 11h5l-4 11" strokeWidth={2} />
      <path d="M10.5 16.5L15 19" strokeWidth={1.5} strokeOpacity={0.6} />
      <circle cx={18} cy={6} r={1} fill="currentColor" stroke="none" />
      <circle cx={20} cy={11} r={0.8} fill="currentColor" stroke="none" fillOpacity={0.7} />
    </svg>
  );
}

/** Lens flares: a star of light and two ghosts on its line. */
function FlareIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeLinecap="round" style={{ display: 'block' }} aria-hidden="true">
      <circle cx={7.5} cy={7.5} r={2} fill="currentColor" stroke="none" />
      <path d="M7.5 1.5v3M7.5 10.5v3M1.5 7.5h3M10.5 7.5h3M3.3 3.3l1.7 1.7M10 5l1.7 -1.7M3.3 11.7L5 10" strokeWidth={1.6} />
      <circle cx={13.5} cy={13.5} r={1.8} strokeWidth={1.4} strokeOpacity={0.7} />
      <circle cx={18.5} cy={18.5} r={3.2} strokeWidth={1.4} />
    </svg>
  );
}

/** Light leaks: a diagonal beam of light with a glow either side, film-burn style. */
function LeakIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeLinecap="round" style={{ display: 'block' }} aria-hidden="true">
      <path d="M3 17L21 7" strokeWidth={8} strokeOpacity={0.3} />
      <path d="M3 17L21 7" strokeWidth={3} />
    </svg>
  );
}

/** Looks: the photo cut into vertical stripes. */
function LooksIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="currentColor" style={{ display: 'block' }} aria-hidden="true">
      <rect x={3} y={4} width={3} height={16} rx={0.5} fillOpacity={0.35} />
      <rect x={7} y={4} width={3} height={16} rx={0.5} fillOpacity={0.6} />
      <rect x={11} y={4} width={3} height={16} rx={0.5} fillOpacity={0.85} />
      <rect x={15} y={4} width={3} height={16} rx={0.5} />
      <rect x={19} y={4} width={2} height={16} rx={0.5} fillOpacity={0.5} />
    </svg>
  );
}

/** Masks: a radial (circle) over a linear gradient (lines fading towards the bottom). */
function MasksIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} style={{ display: 'block' }} aria-hidden="true">
      <rect x={3} y={3} width={18} height={18} rx={2} />
      <path d="M3 8h18" />
      <path d="M3 12h18" strokeOpacity={0.6} />
      <path d="M3 16h18" strokeOpacity={0.3} />
      <circle cx={15} cy={14} r={4} fill="currentColor" stroke="none" fillOpacity={0.5} />
    </svg>
  );
}

/** Censor: a brush over a mosaic square. */
function CensorIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" style={{ display: 'block' }} aria-hidden="true">
      <rect x={3} y={3} width={11} height={11} rx={1} />
      <path d="M8.5 3v11M3 8.5h11" strokeWidth={1.2} strokeOpacity={0.6} />
      <path d="M20.5 9.5l-7.5 7.5" />
      <path d="M13 17c-1.5 0-3 1.2-3 3.5 2.3 0 3.5-1.5 3.5-3" fill="currentColor" />
    </svg>
  );
}

/** Auto Dev: a wand with sparks. */
function AutoIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" style={{ display: 'block' }} aria-hidden="true">
      <path d="M4 20L14.5 9.5" strokeWidth={3} />
      <path d="M17.5 2.5v5M15 5h5M20.5 11.5v3M19 13h3M9.5 3v3M8 4.5h3" strokeWidth={1.6} />
    </svg>
  );
}

/** To Auto: this photo onto a stack of them. */
function ToAutoIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinejoin="round" style={{ display: 'block' }} aria-hidden="true">
      <rect x={4} y={10} width={16} height={11} rx={1.5} />
      <path d="M6.5 6.5h11" strokeLinecap="round" />
      <path d="M9 3h6" strokeLinecap="round" />
    </svg>
  );
}

/** Copy the previous photo's edits: two sheets. */
export function CopyIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinejoin="round" style={{ display: 'block' }} aria-hidden="true">
      <rect x={8} y={8} width={12} height={13} rx={1.5} />
      <path d="M16 4.5V4a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v12a1 1 0 0 0 1 1h.5" strokeLinecap="round" />
    </svg>
  );
}

/** Healing brush: a bandage across a circle. */
export function HealIcon() {
  return (
    <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" style={{ display: 'block' }} aria-hidden="true">
      <rect x={2.5} y={8.5} width={19} height={7} rx={3.5} transform="rotate(-45 12 12)" />
      <path d="M10.5 10.5l3 3" strokeWidth={1.6} />
    </svg>
  );
}
