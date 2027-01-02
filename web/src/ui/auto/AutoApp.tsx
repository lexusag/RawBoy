import { useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { ALL_LOOKS, LOOK_GROUP_LABELS, lookSections, type Look } from '../../engine/auto/looks/Look';
import { DEFAULT_STRENGTH, NO_ADJUSTMENTS, type Adjustments } from '../../engine/auto/looks/LookApplier';
import { FrameColors } from '../../engine/gl/DevelopRenderer';
import type { PreviewImage } from '../../engine/gl/PreviewImage';
import type { ShaderParams } from '../../engine/gl/ShaderParams';
import { besidePhotos, canPickOutputFolder, intoSubfolder, localFolder, PHOTO_ACCEPT, pickFiles, pickOutputFolder, savesToPhotos, type OutputFolder } from '../common/files';
import { SourceMenu } from '../common/SourceMenu';
import { BatchProgress } from '../common/BatchProgress';
import { useExportDestination, type ExportDestination } from '../common/ExportDestination';
import { useAiDenoiseOffered, useAiDenoisePreview } from '../pro/useAiDenoisePreview';
import { useExportPlace, type ExportPlace } from '../common/ExportPlace';
import { InspectorSection, useKeptClosed } from '../common/InspectorSection';
import { platform } from '../../platform/platform';
import { RESET_FILM, RESET_LOOK, type ResetTarget } from '../../engine/auto/AutoReset';
import { gridStep } from './gridStep';
import { canUseSubfolder, useExportSubfolder } from '../common/ExportSubfolder';
import { cleanSubfolder } from '../../engine/export/Subfolder';
import { driveConfigured, openFromDrive, pickDriveFolder } from '../../drive/Drive';
import { isTabShown } from '../common/tabs';
import { ParamSlider, formatPlain, formatSigned } from '../common/ParamSlider';
import { isPressedSlider } from '../common/sliderFocus';
import { Preview, PreviewLabel, zoomLabel } from '../common/Preview';
import { CropOverlay } from '../pro/CropOverlay';
import { CopyIcon, CropRotateIcon, HealIcon } from '../pro/ProApp';
import { useAutoHeal } from './AutoHeal';
import { CropPanel } from './CropPanel';
import { anySide, cropAspectRatio, cropFromView, cropToView, cropWithAspect, cropWithin, extendedView, FULL_CROP, NO_SIDES, sameSides, sidesOf, unionSides, withCrop, withoutCrop, type CropAspect, type ExtendSides } from '../../engine/develop/CropMath';
import { useTabScroll } from '../common/useTabScroll';
import { PHONE_WIDTH, SHORT_SCREEN, useMediaQuery, WIDE_WINDOW } from '../common/useMediaQuery';
import { ALL_FILM_LOOKS } from '../../engine/auto/looks/FilmLooks';
import { isLensPreset, NO_LENS_PRESET, presetSections, replacesLook, type Preset } from '../../engine/develop/Presets';
import { groupSummary } from '../pro/PresetsPanel';
import { PresetStore } from '../pro/PresetStore';
import { PresetsIcon } from '../common/PresetsIcon';
import { DeleteIcon } from '../common/DeleteIcon';
import { DenoiseIcon } from '../common/DenoiseIcon';
import { UndoIcon } from '../common/UndoIcon';
import { AppSwitcher, HelpButton, useProName } from '../common/AppNav';
import { EXTENSIONS } from '../../engine/export/ExportSettings';
import { LongSideSelect } from '../common/LongSideSelect';
import { ExportFrameControls } from '../common/ExportFrameControls';
import { DEFAULT_NAME_TEMPLATE, NAME_KEYWORDS } from '../../engine/export/NameTemplate';
import { activeLook, availableFilterOptions, EDITS_NAME, EXPORT_SIZES, hasFilmLeak, isFilterActive, lookName, paramsOf, SETTINGS, type AutoPhoto, type AutoStore, withPreset, type ImportMode, type LookMode } from './AutoStore';
import { shortcutKey } from '../common/shortcutKey';
import { useEditClipboardKeys } from '../common/EditClipboardKeys';
import { HistogramView } from '../common/HistogramView';
import { histogramFromRgba, type Histogram } from '../../engine/develop/Histogram';
import { renderThumbnail } from '../../engine/gl/ThumbnailRenderer';

/** The frame around the photo in the fit view, CSS pixels, as RawBoy's (grey, white or black: click outside the photo). */
const FRAME_WIDTH = 12;

/** RawBoy Auto: grid of the batch, or one photo in detail (port of app-auto's AutoApp/GridScreen/DetailScreen). */
export function AutoApp({ store, onEditInRawBoy, desktop = null }: {
  store: AutoStore;
  onEditInRawBoy: (id: string) => void;
  /** What only the Windows app has here. */
  desktop?: AutoDesktop | null;
}) {
  const state = useSyncExternalStore(store.subscribe, () => store.state);
  // The grid unmounts while a photo is open: it comes back at the same scroll position, with the last photo viewed in view.
  const gridScroll = useRef(0);
  const lastViewed = useRef<string | null>(null);
  if (state.selected) lastViewed.current = state.selected;
  return state.selected
    ? <DetailView store={store} id={state.selected} onEditInRawBoy={onEditInRawBoy} desktop={desktop} />
    : <GridView store={store} scroll={gridScroll} lastViewed={lastViewed} onEditInRawBoy={onEditInRawBoy} desktop={desktop} />;
}

export interface AutoDesktop {
  /** Asks for a folder and adds the photos in it. */
  addFolder: () => void;
}

/**
 * The Windows app's brightness keys: = and - by 0.1 EV (with Shift 1/3 EV), 0 back to none, for the photos [ids] gives. By key
 * position, so they work on any layout.
 */
function useBrightnessKeys(store: AutoStore, on: boolean, ids: () => Iterable<string>) {
  const latest = useRef(ids);
  latest.current = ids;
  useEffect(() => {
    if (!on) return;
    const onKey = (e: KeyboardEvent) => {
      if (!isTabShown('auto') || e.ctrlKey || e.metaKey || e.altKey || isTextEntry(e.target) || document.querySelector('.dialog')) return;
      const step = e.shiftKey ? 1 / 3 : 0.1;
      const ev = { Equal: step, Minus: -step, Digit0: e.shiftKey ? undefined : null }[e.code];
      if (ev === undefined) return;
      e.preventDefault();
      store.nudgeBrightness(latest.current(), ev);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [store, on]);
}

/** The Windows app's Ctrl+Enter, and E where [letter], for Edit in Pro. A held key does it once, not back and forth between the modes. */
function useEditInProKeys(on: boolean, letter: boolean, edit: () => void) {
  const latest = useRef(edit);
  latest.current = edit;
  useEffect(() => {
    if (!on) return;
    const onKey = (e: KeyboardEvent) => {
      if (!isTabShown('auto') || e.defaultPrevented || e.repeat || e.altKey || e.metaKey || e.shiftKey || isTextEntry(e.target) || document.querySelector('.dialog')) return;
      if (e.ctrlKey ? e.key !== 'Enter' : !letter || shortcutKey(e) !== 'e') return;
      e.preventDefault();
      latest.current();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [on, letter]);
}

/** Before the Windows app gives photos a look or preset that takes the place of their RawBoy edits: the question, and what a yes does. */
interface Replacing {
  count: number;
  what: string;
  proceed: () => void;
}

/** Runs [proceed] at once if none of [photos] would lose RawBoy edits by it, else asks. */
function useReplacing(on: boolean): [(photos: AutoPhoto[], what: string, proceed: () => void) => void, React.ReactElement | null] {
  const [asked, setAsked] = useState<Replacing | null>(null);
  const dialog = asked && (
    <ConfirmDialog
      title={asked.count === 1 ? 'Replace this photo’s RawBoy edits?' : `Replace the RawBoy edits of ${asked.count} photos?`}
      note="Edits made in Pro, such as heal strokes, masks and crops, give way to the look or preset. Undo in the photo’s view brings them back."
      action={`Replace with ${asked.what}`}
      onConfirm={() => {
        setAsked(null);
        asked.proceed();
      }}
      onDismiss={() => setAsked(null)}
    />
  );
  return [(photos, what, proceed) => (on && photos.length ? setAsked({ count: photos.length, what, proceed }) : proceed()), dialog];
}

/** Those of [photos] whose RawBoy edits [preset] would replace. */
const losingEditsTo = (preset: Preset, photos: readonly AutoPhoto[]) => photos.filter((p) => p.edits && !withPreset(p, preset).edits);
const withEdits = (photos: readonly AutoPhoto[]) => photos.filter((p) => p.edits);

/**
 * Asks for a Google Drive folder, or where to save when the browser can write to a folder; null = downloads / ZIP,
 * undefined = cancelled. Call from the Export click: the Drive window is opened before the first await.
 */
async function outputFolder(store: AutoStore, destination: ExportDestination, subfolder: string, place: ExportPlace | null): Promise<OutputFolder | null | undefined> {
  if (place && !place.folder) return besidePhotos(place.beside, subfolder);
  let folder: OutputFolder | null;
  if (place?.folder) folder = localFolder(place.folder);
  else if (destination === 'drive') {
    try {
      folder = (await pickDriveFolder()) ?? null;
      if (!folder) return undefined;
    } catch (e) {
      store.showMessage(e instanceof Error ? e.message : String(e));
      return undefined;
    }
  } else {
    if (!canPickOutputFolder()) return null;
    try {
      const picked = await pickOutputFolder();
      if (!picked) return undefined; // cancelled
      folder = localFolder(picked);
    } catch {
      return undefined; // refused
    }
  }
  if (!folder) return folder;
  try {
    return await intoSubfolder(folder, subfolder);
  } catch (e) {
    store.showMessage(`Couldn’t make the folder ${subfolder}: ${e instanceof Error ? e.message : String(e)}`);
    return undefined;
  }
}

/** Downloads photos picked in Google Drive and adds them to the batch. */
async function addFromDrive(store: AutoStore) {
  try {
    const files = await openFromDrive(true, (m) => store.showMessage(m));
    if (files.length) store.add(files);
  } catch (e) {
    store.showMessage(e instanceof Error ? e.message : String(e));
  }
}

const AUTO_DENOISE_ALL = 'Give every photo the denoise and sharpening measured on it (its noise and ISO), in place of what presets, RawBoy edits or the Denoise slider set. Looks, presets, lens corrections and other settings stay.';
const SORTS: readonly ['date' | 'name', string][] = [['date', 'Shoot date'], ['name', 'File name']];

function GridView({ store, scroll, lastViewed, onEditInRawBoy, desktop }: {
  store: AutoStore;
  scroll: React.MutableRefObject<number>;
  lastViewed: React.MutableRefObject<string | null>;
  onEditInRawBoy: (id: string) => void;
  desktop: AutoDesktop | null;
}) {
  const proName = useProName();
  // The Mac app's layout: the batch's settings beside a grid of even cells.
  const wide = useMediaQuery(WIDE_WINDOW) && desktop != null;
  const state = useSyncExternalStore(store.subscribe, () => store.state);
  const gridRef = useRef<HTMLDivElement>(null);
  // Before paint, so the top of the grid never flashes. Arrow keys / swipes may have moved on in the detail view.
  useLayoutEffect(() => {
    const el = gridRef.current;
    if (!el) return;
    el.scrollTop = scroll.current;
    const id = lastViewed.current;
    lastViewed.current = null;
    const cell = id ? el.querySelector<HTMLElement>(`[data-id="${CSS.escape(id)}"]`) : null;
    if (!cell) return;
    if (desktop) cell.focus({ preventScroll: true }); // the arrow keys go on from it
    // Scrolled by hand rather than scrollIntoView, which would also move the page's hidden-overflow ancestors.
    const g = el.getBoundingClientRect();
    const c = cell.getBoundingClientRect();
    if (c.top < g.top) el.scrollTop += c.top - g.top - 8;
    else if (c.bottom > g.bottom) el.scrollTop += c.bottom - g.bottom + 8;
  }, []);
  const filtered = isFilterActive(state.filter);
  const photos = filtered ? store.shown : state.photos;
  const filterOptions = useMemo(() => availableFilterOptions(state.photos), [state.photos]);
  const photosRef = useRef(photos);
  photosRef.current = photos;
  const exporting = state.export != null;
  const exportable = photos.filter((p) => p.analysis).length;
  // Long-press (or Ctrl/Cmd-click) a photo to start selecting; click then toggles, Shift-click adds the range from the
  // photo last toggled, Ctrl/Cmd+A selects all. Selection is for rotating, removing, exporting and giving photos (one
  // scene) their own RawBoy preset.
  const [selection, setSelection] = useState<Set<string>>(new Set());
  const anchor = useRef<string | null>(null);
  // The preset picker: for the whole batch ('all') or the selection as it was when Preset was pressed.
  const [choosingPreset, setChoosingPreset] = useState<'all' | ReadonlySet<string> | null>(null);
  const [managingLensPresets, setManagingLensPresets] = useState(false);
  // The export sheet: for every photo ('all') or the selection as it was when Export was pressed.
  const [exportSheet, setExportSheet] = useState<'all' | ReadonlySet<string> | null>(null);
  // Confirmation before taking selected photos out of the batch (Delete/Backspace or the selection bar's Remove button).
  const [confirmRemove, setConfirmRemove] = useState<ReadonlySet<string> | null>(null);
  const [resetting, setResetting] = useState(false);
  const [clearing, setClearing] = useState(false);
  const [replacing, replacingDialog] = useReplacing(desktop != null);
  const selecting = selection.size > 0;
  const exportableSelected = photos.filter((p) => p.analysis && selection.has(p.id)).length;
  const selectionRef = useRef(selection);
  selectionRef.current = selection;
  const exportingRef = useRef(exporting);
  exportingRef.current = exporting;
  useEffect(() => {
    const ids = new Set(photos.map((p) => p.id));
    if ([...selection].some((id) => !ids.has(id))) setSelection(new Set([...selection].filter((id) => ids.has(id))));
  }, [photos, selection]);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!isTabShown('auto')) return;
      if (e.key === 'Escape') setSelection(new Set());
      else if (shortcutKey(e) === 'a' && (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && !isTextEntry(e.target)) {
        e.preventDefault();
        setSelection(new Set(photosRef.current.map((p) => p.id)));
      } else if ((e.key === 'Delete' || e.key === 'Backspace') && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && !e.repeat && !isTextEntry(e.target) && !document.querySelector('.dialog')) {
        if (exportingRef.current || selectionRef.current.size === 0) return;
        e.preventDefault();
        setConfirmRemove(new Set(selectionRef.current));
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);
  useBrightnessKeys(store, desktop != null, () => selectionRef.current);
  // The photo that had the keyboard's focus last: another tab in front takes the focus itself away.
  const focused = useRef<string | null>(null);
  // Edit in Pro: the only selected photo, else the focused one.
  const editInPro = () => {
    const id = selection.size === 1 ? [...selection][0] : focused.current;
    if (id && photos.some((p) => p.id === id)) onEditInRawBoy(id);
    else store.showMessage('Select a photo to edit in Pro');
  };
  useEditInProKeys(desktop != null && !exporting, false, editInPro);
  // Arrows from photo to photo, Enter opens the one with the focus, also while selecting.
  useEffect(() => {
    if (!desktop) return;
    const onKey = (e: KeyboardEvent) => {
      if (!isTabShown('auto') || e.ctrlKey || e.metaKey || e.altKey || e.shiftKey || isTextEntry(e.target) || document.querySelector('.dialog')) return;
      const cells = [...(gridRef.current?.querySelectorAll<HTMLElement>('.cell') ?? [])];
      const at = cells.findIndex((c) => c === document.activeElement);
      if (e.key === 'Enter') {
        if (at < 0 || e.repeat || exportingRef.current) return;
        e.preventDefault();
        store.openFromGrid(cells[at].dataset.id!);
      } else if ((e.key === 'ArrowLeft' || e.key === 'ArrowRight' || e.key === 'ArrowUp' || e.key === 'ArrowDown') && cells.length) {
        e.preventDefault();
        const from = at < 0 ? cells.findIndex((c) => c.dataset.id === focused.current) : at;
        cells[gridStep(cells.map((c) => c.offsetTop), from, e.key)].focus();
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [desktop, store]);
  const add = async () => store.add(await pickFiles(true, PHOTO_ACCEPT));
  const toggle = (id: string) => {
    const s = new Set(selection);
    if (s.has(id)) s.delete(id);
    else s.add(id);
    anchor.current = id;
    setSelection(s);
  };
  const selectRange = (id: string) => {
    const from = photos.findIndex((p) => p.id === anchor.current);
    const to = photos.findIndex((p) => p.id === id);
    if (from < 0 || to < 0 || selection.size === 0) return toggle(id);
    const s = new Set(selection);
    for (let i = Math.min(from, to); i <= Math.max(from, to); i++) s.add(photos[i].id);
    anchor.current = id;
    setSelection(s);
    window.getSelection()?.removeAllRanges(); // Shift-click also extends the page's text selection
  };

  const modeSwitch = <ModeSwitch modes={IMPORT_MODES} mode={state.importMode} onChange={(m) => store.setImportMode(m)} disabled={exporting} title={importModeHint(state.importMode)} />;
  const presetControl = state.preset ? (
    <span
      className="preset-chip"
      title={replacesLook(state.preset)
        ? `${groupSummary(state.preset)}. Every photo, and those you add next, is developed with this preset (lens corrections included) instead of its look.`
        : `${groupSummary(state.preset)}. Every photo you add next gets only these settings from the preset, on top of its look.`}
    >
      <span className="batch-preset">Preset: {state.preset.name}</span>
      <button type="button" className="icon" title="Remove preset" aria-label="Remove preset" disabled={exporting} onClick={() => store.removePreset()}>✕</button>
    </span>
  ) : (
    <button type="button" className="text" disabled={exporting} onClick={() => setChoosingPreset('all')}>Apply RawBoy preset…</button>
  );
  const lensControl = (
    <>
      {state.lensPresets.length > 0 && (
        // Lens presets saved in the RawBoy tab's Lens tab: by lens they correct every photo taken with their lens,
        // whatever its look; a named one (manual lenses) is picked for the batch here or for a selection.
        <LensPresetSelect
          presets={state.lensPresets}
          choice={state.lensChoice}
          disabled={exporting}
          title={`Lens preset for every photo and those you add next: by lens, none, or a named one (manual lenses). Manage them in the ${proName} tab's presets.`}
          onChange={(c) => store.chooseLensPreset(c)}
        />
      )}
      {state.lensPresets.length > 0 && (
        <button type="button" className="text" disabled={exporting} onClick={() => setManagingLensPresets(true)}>Manage…</button>
      )}
    </>
  );
  const filters = (
    <div className="auto-filters">
      <span className="auto-filters-label">Filter</span>
      <select
        aria-label="Filter by camera"
        title="Filter by camera"
        className={state.filter.camera ? 'active' : ''}
        value={state.filter.camera ?? ''}
        disabled={exporting || (filterOptions.cameras.length === 0 && !state.filter.camera)}
        onChange={(e) => store.setFilter({ camera: e.target.value || null })}
      >
        <option value="">All cameras</option>
        {filterOptions.cameras.map((c) => (
          <option key={c.value} value={c.value}>{c.label} ({c.count})</option>
        ))}
      </select>
      <select
        aria-label="Filter by lens"
        title="Filter by lens"
        className={state.filter.lens ? 'active' : ''}
        value={state.filter.lens ?? ''}
        disabled={exporting || (filterOptions.lenses.length === 0 && !state.filter.lens)}
        onChange={(e) => store.setFilter({ lens: e.target.value || null })}
      >
        <option value="">All lenses</option>
        {filterOptions.lenses.map((l) => (
          <option key={l.value} value={l.value}>{l.label} ({l.count})</option>
        ))}
      </select>
      <select
        aria-label="Filter by minimum ISO"
        title="Filter by minimum ISO"
        className={state.filter.isoMin != null ? 'active' : ''}
        value={state.filter.isoMin != null ? String(state.filter.isoMin) : ''}
        disabled={exporting || (filterOptions.isos.length === 0 && state.filter.isoMin == null)}
        onChange={(e) => store.setFilter({ isoMin: e.target.value ? Number(e.target.value) : null })}
      >
        <option value="">Min ISO</option>
        {filterOptions.isos.map((i) => (
          <option key={i.value} value={String(i.value)}>{i.label} ({i.count})</option>
        ))}
      </select>
      <select
        aria-label="Filter by maximum ISO"
        title="Filter by maximum ISO"
        className={state.filter.isoMax != null ? 'active' : ''}
        value={state.filter.isoMax != null ? String(state.filter.isoMax) : ''}
        disabled={exporting || (filterOptions.isos.length === 0 && state.filter.isoMax == null)}
        onChange={(e) => store.setFilter({ isoMax: e.target.value ? Number(e.target.value) : null })}
      >
        <option value="">Max ISO</option>
        {filterOptions.isos.map((i) => (
          <option key={i.value} value={String(i.value)}>{i.label} ({i.count})</option>
        ))}
      </select>
      <select
        aria-label="Filter by minimum focal length"
        title="Filter by minimum focal length"
        className={state.filter.focalMin != null ? 'active' : ''}
        value={state.filter.focalMin != null ? String(state.filter.focalMin) : ''}
        disabled={exporting || (filterOptions.focalLengths.length === 0 && state.filter.focalMin == null)}
        onChange={(e) => store.setFilter({ focalMin: e.target.value ? Number(e.target.value) : null })}
      >
        <option value="">Min mm</option>
        {filterOptions.focalLengths.map((f) => (
          <option key={f.value} value={String(f.value)}>{f.label} ({f.count})</option>
        ))}
      </select>
      <select
        aria-label="Filter by maximum focal length"
        title="Filter by maximum focal length"
        className={state.filter.focalMax != null ? 'active' : ''}
        value={state.filter.focalMax != null ? String(state.filter.focalMax) : ''}
        disabled={exporting || (filterOptions.focalLengths.length === 0 && state.filter.focalMax == null)}
        onChange={(e) => store.setFilter({ focalMax: e.target.value ? Number(e.target.value) : null })}
      >
        <option value="">Max mm</option>
        {filterOptions.focalLengths.map((f) => (
          <option key={f.value} value={String(f.value)}>{f.label} ({f.count})</option>
        ))}
      </select>
      <select
        aria-label="Filter by date"
        title="Filter by shoot date"
        className={state.filter.date ? 'active' : ''}
        value={state.filter.date ?? ''}
        disabled={exporting || (filterOptions.dates.length === 0 && !state.filter.date)}
        onChange={(e) => store.setFilter({ date: e.target.value || null })}
      >
        <option value="">All dates</option>
        {filterOptions.dates.map((d) => (
          <option key={d.value} value={d.value}>{d.label} ({d.count})</option>
        ))}
      </select>
      <button
        type="button"
        className={`text filter-toggle${state.filter.unedited ? ' active' : ''}`}
        aria-pressed={state.filter.unedited}
        title="Show only photos As is: no look, preset, edits or adjustments"
        disabled={exporting}
        onClick={() => store.setFilter({ unedited: !state.filter.unedited })}
      >
        Unedited
      </button>
      {filtered && (
        <>
          <button
            type="button"
            className="text clear-filter"
            title="Clear all filters"
            disabled={exporting}
            onClick={() => store.clearFilter()}
          >
            Clear filter
          </button>
          <span className="filter-count">{photos.length} of {state.photos.length}</span>
        </>
      )}
    </div>
  );
  const resetAndClear = (
    <>
      <button type="button" className="text" data-command="resetAll" disabled={exporting} title="Every photo back to one look, film stock or As is, without its adjustments" onClick={() => setResetting(true)}>
        Reset all photos…
      </button>
      <button type="button" className="text" data-command="clearBatch" disabled={exporting} title="Takes every photo out of the batch; the files stay" onClick={() => setClearing(true)}>
        Clear batch…
      </button>
    </>
  );
  const sidebar = (
    <>
      <h3>New photos as</h3>
      {modeSwitch}
      <p className="note">{importModeHint(state.importMode)}</p>
      <h3>Order</h3>
      <ModeSwitch modes={SORTS} mode={state.sort} onChange={(sort) => store.setSort(sort)} />
      <h3>Preset</h3>
      <div>{presetControl}</div>
      {state.lensPresets.length > 0 && (
        <>
          <h3>Lens preset</h3>
          <div className="batch-lens">{lensControl}</div>
        </>
      )}
      {state.photos.length > 0 && (
        <>
          <h3>Filter</h3>
          {filters}
          <h3>Batch</h3>
          <p className="note">{state.photos.length === 1 ? '1 photo' : `${state.photos.length} photos`}{selecting && ` · ${selection.size} selected`}</p>
          <button type="button" className="text" disabled={exporting} title={AUTO_DENOISE_ALL} onClick={() => store.autoDenoiseAll()}>Auto denoise all</button>
          {resetAndClear}
        </>
      )}
    </>
  );
  const main = (
    <>
      {state.export && <BatchProgress batch={state.export} onStop={() => store.stopExport()} />}
      {photos.length === 0 ? (
        <div className="center empty">
          {state.photos.length === 0 ? (
            <>
              <p>
                {state.importMode === 'plain'
                  ? 'Pick photos, e.g. TIFFs finished elsewhere. Each is added as it is, with no automatic edits: apply a preset (just grain, say) or a look yourself.'
                  : state.importMode === 'film'
                    ? 'Pick RAW photos. Each is developed automatically as film, on a suggested stock.'
                    : 'Pick RAW photos. Each is developed automatically and gets a suggested film look.'}
                {state.importMode !== 'plain' && ' JPEG, HEIC, PNG and TIFF work too, at lower quality.'}
              </p>
              <button type="button" className="primary" onClick={add}>Choose photos</button>
              {desktop && <button type="button" className="text" onClick={desktop.addFolder}>Choose a folder</button>}
              {driveConfigured() && <button type="button" className="text" onClick={() => void addFromDrive(store)}>Choose from Google Drive</button>}
              <p>or drop them here.</p>
            </>
          ) : (
            <>
              <p>No photos match this filter.</p>
              <button type="button" className="text" onClick={() => store.clearFilter()}>Clear filter</button>
            </>
          )}
        </div>
      ) : (
        <div className={`grid ${wide ? 'even-grid' : 'auto-grid'}`} ref={gridRef} onScroll={(e) => (scroll.current = e.currentTarget.scrollTop)} onFocus={(e) => (focused.current = (e.target as HTMLElement).dataset.id ?? focused.current)}>
          {photos.map((p) => (
            <PhotoCell
              key={p.id}
              photo={p}
              captionUnder={wide}
              next={state.opening === p.id}
              waiting={state.export?.waiting?.has(p.id) ?? false}
              selected={selection.has(p.id)}
              disabled={exporting}
              onClick={(e) => {
                if (e.shiftKey) selectRange(p.id);
                else if (selecting || e.metaKey || e.ctrlKey) toggle(p.id);
                else store.openFromGrid(p.id);
              }}
              onLongPress={() => toggle(p.id)}
            />
          ))}
        </div>
      )}
    </>
  );
  // Cmd/Ctrl+C on one selected photo copies its edits, Cmd/Ctrl+V gives them to the selected photos.
  const copySource = selection.size === 1 ? [...selection][0] : null;
  const copyDialog = useEditClipboardKeys(
    'auto',
    !exporting,
    (groups) => store.copyEdits(copySource, groups),
    () => store.pasteEdits(selectionRef.current),
  );
  return (
    <div className="editor">
      {copyDialog}
      <header className={`toolbar${selecting ? ' selection-bar' : ''}`}>
        {selecting ? (
          <>
            <button type="button" className="icon" title="Cancel selection" onClick={() => setSelection(new Set())}>✕</button>
            <div className="title"><div className="name">{selection.size}<span className="wide-only"> selected</span></div></div>
            <button type="button" className="text" onClick={() => setSelection(new Set(photos.map((p) => p.id)))}>All</button>
            {desktop && selection.size === 1 && (
              <button type="button" className="text" disabled={exporting} title="Open this photo in Pro with its settings (Ctrl+Enter)" onClick={editInPro}>Edit in Pro</button>
            )}
            {state.lensPresets.length > 0 && (
              // A lens preset for these photos: manual lenses record no lens name to match by.
              <LensPresetSelect
                presets={state.lensPresets}
                choice={selectionLensChoice(photos, selection)}
                disabled={exporting}
                title="Lens preset for these photos (manual lenses record no lens to match by)"
                onChange={(c) => {
                  store.chooseLensPreset(c, new Set(selection));
                  setSelection(new Set());
                }}
              />
            )}
            <button type="button" className="icon" title="Rotate left" disabled={exporting} onClick={() => store.rotate(selection, -1)}>↺</button>
            <button type="button" className="icon" title="Rotate right" disabled={exporting} onClick={() => store.rotate(selection, 1)}>↻</button>
            <button
              type="button"
              className="icon"
              title="Auto denoise: the denoise and sharpening measured on each selected photo, in place of what presets, RawBoy edits or the Denoise slider set"
              aria-label="Auto denoise"
              disabled={exporting}
              onClick={() => store.autoDenoiseAll(new Set(selection))}
            >
              <DenoiseIcon />
            </button>
            <button
              type="button"
              className="icon"
              title="RawBoy preset for these photos (one per scene)"
              aria-label="Preset"
              disabled={exporting}
              onClick={() => setChoosingPreset(new Set(selection))}
            >
              <PresetsIcon />
            </button>
            <button
              type="button"
              className="icon"
              title="Remove from the batch (Delete)"
              aria-label="Remove"
              disabled={exporting}
              onClick={() => setConfirmRemove(new Set(selection))}
            >
              <DeleteIcon />
            </button>
            <button
              type="button"
              className="primary"
              data-command="export"
              disabled={exporting || exportableSelected === 0}
              title={exportableSelected < selection.size ? 'Photos still being analysed are left out' : undefined}
              onClick={() => setExportSheet(new Set(selection))}
            >
              Export{exportableSelected > 1 && <span className="wide-only"> ({exportableSelected})</span>}
            </button>
          </>
        ) : (
          <>
            <AppSwitcher />
            <div className="title" />
            <SourceMenu className="text" onDevice={add} onDrive={() => void addFromDrive(store)} disabled={exporting}>{desktop ? 'Add photos…' : 'Add'}</SourceMenu>
            {desktop && <button type="button" className="text" disabled={exporting} onClick={desktop.addFolder}>Add folder…</button>}
            <button
              type="button"
              className="primary"
              data-command="export"
              disabled={exporting || exportable === 0}
              onClick={() => setExportSheet('all')}
            >
              {exportable > 1 ? (filtered ? `Export filtered (${exportable})` : `Export all (${exportable})`) : 'Export'}
            </button>
            <HelpButton />
          </>
        )}
      </header>
      {!wide && !selecting && (
        // One line: the mode for photos added next (each can switch in its detail view) and the batch's RawBoy
        // preset. Export format and size are asked for when exporting, so the grid keeps the screen.
        <div className="import-mode">
          <div className="import-mode-row batch-bar">
            <span className="import-mode-label">Import as</span>
            {modeSwitch}
            {presetControl}
            {state.photos.length > 0 && (
              // The batch's order: by shoot date (photos without one by their file's date), or by file name.
              <button
                type="button"
                className="text"
                title={state.sort === 'date' ? 'Photos in the order they were shot. Click to sort by file name.' : 'Photos by file name. Click to sort by shoot date.'}
                onClick={() => store.setSort(state.sort === 'date' ? 'name' : 'date')}
              >
                Sort: {state.sort === 'date' ? 'Shoot date' : 'File name'}
              </button>
            )}
            {state.photos.length > 0 && (
              // For a finished series: each photo's own measured denoise, over presets, RawBoy edits and the slider.
              <button
                type="button"
                className="text"
                disabled={exporting}
                title={AUTO_DENOISE_ALL}
                onClick={() => store.autoDenoiseAll()}
              >
                Auto denoise all
              </button>
            )}
            {lensControl}
            {desktop && state.photos.length > 0 && resetAndClear}
          </div>
        </div>
      )}
      {!wide && !selecting && state.photos.length > 0 && filters}
      {wide ? (
        <div className="batch-page">
          <aside className="batch-side">{sidebar}</aside>
          <div className="batch-main">{main}</div>
        </div>
      ) : main}
      {exportSheet && (
        <ExportSheet
          store={store}
          count={exportSheet === 'all' ? exportable : state.photos.filter((p) => p.analysis && exportSheet.has(p.id)).length}
          sample={(exportSheet === 'all' ? photos : state.photos.filter((p) => exportSheet.has(p.id))).find((p) => p.analysis)}
          onDismiss={() => setExportSheet(null)}
          onExport={async (destination, subfolder, place) => {
            const ids = exportSheet === 'all'
              ? (filtered ? new Set(photos.map((p) => p.id)) : undefined)
              : exportSheet;
            setExportSheet(null);
            const folder = await outputFolder(store, destination, subfolder, place);
            if (folder === undefined) return;
            if (ids) setSelection(new Set()); // the grid's badges then show each photo's export
            void store.exportAll(folder, ids);
          }}
        />
      )}
      {managingLensPresets && state.lensPresets.length > 0 && (
        <LensPresetsDialog store={store} presets={state.lensPresets} onDismiss={() => setManagingLensPresets(false)} />
      )}
      {choosingPreset && (
        <PresetPicker
          store={store}
          count={choosingPreset === 'all' ? null : choosingPreset.size}
          onPick={(p) => {
            const ids = choosingPreset;
            setChoosingPreset(null);
            replacing(losingEditsTo(p, ids === 'all' ? state.photos : state.photos.filter((q) => ids.has(q.id))), p.name, () => {
              if (ids === 'all') store.applyPresetToAll(p);
              else {
                store.applyPresetTo(p, ids);
                setSelection(new Set());
              }
            });
          }}
          onDismiss={() => setChoosingPreset(null)}
        />
      )}
      {confirmRemove && (
        <ConfirmDialog
          title={confirmRemove.size === 1 ? 'Remove the selected photo from the batch?' : `Remove ${confirmRemove.size} selected photos from the batch?`}
          note={leavesTheBatch(confirmRemove.size)}
          action={confirmRemove.size === 1 ? 'Remove 1 photo' : `Remove ${confirmRemove.size} photos`}
          onConfirm={() => {
            const ids = confirmRemove;
            setConfirmRemove(null);
            store.remove(new Set(ids));
            setSelection(new Set());
            store.showMessage(ids.size === 1 ? '1 photo removed from the batch' : `${ids.size} photos removed from the batch`);
          }}
          onDismiss={() => setConfirmRemove(null)}
        />
      )}
      {clearing && (
        <ConfirmDialog
          title={state.photos.length === 1 ? 'Remove the photo from the batch?' : `Remove all ${state.photos.length} photos from the batch?`}
          note={leavesTheBatch(state.photos.length)}
          action={state.photos.length === 1 ? 'Remove 1 photo' : `Remove ${state.photos.length} photos`}
          onConfirm={() => {
            setClearing(false);
            store.clearFilter();
            store.remove(new Set(state.photos.map((p) => p.id)));
          }}
          onDismiss={() => setClearing(false)}
        />
      )}
      {resetting && (
        <ResetAllDialog
          count={state.photos.length}
          onConfirm={(target) => {
            setResetting(false);
            store.resetAll(target);
          }}
          onDismiss={() => setResetting(false)}
        />
      )}
      {replacingDialog}
    </div>
  );
}

/**
 * Esc closes an Auto dialog. Capture on window runs before the page's own window listeners, which then don't see
 * the key: it doesn't also clear the selection or leave the photo.
 */
function useEscToDismiss(onDismiss: () => void) {
  const dismiss = useRef(onDismiss);
  dismiss.current = onDismiss;
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || !isTabShown('auto')) return;
      e.preventDefault();
      e.stopPropagation();
      dismiss.current();
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, []);
}

/**
 * Picks the preset to apply to the batch, or to [count] selected photos: one saved in the RawBoy tab, or one from a preset file (.rawboy.json, as
 * RawBoy exports them on the web or Android). A file with several presets lists them.
 */
function PresetPicker({ store, count, onPick, onDismiss }: {
  store: AutoStore;
  count: number | null;
  onPick: (p: Preset) => void;
  onDismiss: () => void;
}) {
  const proName = useProName();
  // Lens presets aren't listed: they already apply to the photos taken with their lens.
  const [saved] = useState(() => PresetStore.load().filter((p) => !isLensPreset(p)));
  const [fromFile, setFromFile] = useState<Preset[] | null>(null);
  const list = fromFile ?? saved;
  useEscToDismiss(onDismiss);
  const openFile = async () => {
    const [file] = await pickFiles(false, '.json,application/json');
    const presets = file ? await store.readPresetFile(file) : null;
    if (!presets) return;
    if (presets.length === 1) onPick(presets[0]);
    else setFromFile(presets);
  };
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog" onClick={(e) => e.stopPropagation()} role="dialog" aria-label="Apply a RawBoy preset">
        <h2>{count == null ? 'Apply a RawBoy preset' : `RawBoy preset for ${count === 1 ? '1 photo' : `${count} photos`}`}</h2>
        <div className="note">
          {fromFile
            ? 'Presets in the file:'
            : list.length
              ? `Your presets from the ${proName} tab, or a preset file:`
              : `No presets saved in the ${proName} tab yet. Open a preset file (.rawboy.json) exported from RawBoy.`}
        </div>
        {list.length > 0 && (
          <div className="preset-list">
            {presetSections(list).map((section) => (
              <div key={section.label ?? 'all'}>
                {section.label && <div className="section-label">{section.label}</div>}
                {section.presets.map((p) => (
                  <div key={p.id} className="preset-row">
                    <button type="button" className="preset-apply" onClick={() => onPick(p)}>
                      <span className="preset-name">{p.name}</span>
                      <span className="preset-groups">{groupSummary(p)}</span>
                    </button>
                  </div>
                ))}
              </div>
            ))}
          </div>
        )}
        <div className="dialog-actions">
          <button type="button" className="text" onClick={onDismiss}>Cancel</button>
          <button type="button" className="primary" onClick={openFile}>From file…</button>
        </div>
      </div>
    </div>
  );
}

/** The lens presets (saved in the RawBoy tab's Lens tab, or opened from files), each with the lens it corrects and Remove. */
function LensPresetsDialog({ store, presets, onDismiss }: { store: AutoStore; presets: readonly Preset[]; onDismiss: () => void }) {
  useEscToDismiss(onDismiss);
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog" onClick={(e) => e.stopPropagation()} role="dialog" aria-label="Lens presets">
        <h2>Lens presets</h2>
        <div className="note">Removing one takes its corrections off the photos that use it.</div>
        <div className="preset-list">
          {presets.map((p) => (
            <div key={p.id} className="preset-row">
              <span className="preset-apply">
                <span className="preset-name">{p.name}</span>
                <span className="preset-groups">{p.lens?.trim() ? `Photos taken with ${p.lens.trim()}` : 'Manual lens: picked by name'}</span>
              </span>
              <button type="button" className="text" onClick={() => store.removeLensPreset(p.id)}>Remove</button>
            </div>
          ))}
        </div>
        <div className="dialog-actions">
          <button type="button" className="primary" onClick={onDismiss}>Done</button>
        </div>
      </div>
    </div>
  );
}

const leavesTheBatch = (count: number) =>
  (count === 1 ? 'It only leaves the batch: the file stays where it is.' : 'They only leave the batch: the files stay where they are.');

/** Asks before [action], which is also what its button says. */
function ConfirmDialog({ title, note, action, onConfirm, onDismiss }: {
  title: string;
  note: string;
  action: string;
  onConfirm: () => void;
  onDismiss: () => void;
}) {
  useEscToDismiss(onDismiss);
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog" onClick={(e) => e.stopPropagation()} role="dialog" aria-label={title}>
        <h2>{title}</h2>
        <div className="note">{note}</div>
        <div className="dialog-actions">
          <button type="button" className="text" autoFocus onClick={onDismiss}>Cancel</button>
          <button type="button" className="primary" onClick={onConfirm}>{action}</button>
        </div>
      </div>
    </div>
  );
}

const RESET_KINDS: readonly [ResetTarget['kind'], string][] = [['look', 'Look'], ['film', 'Film stock'], ['asIs', 'As is']];

/** The Windows app's "Reset all photos": what every photo goes back to, and the confirmation. */
function ResetAllDialog({ count, onConfirm, onDismiss }: { count: number; onConfirm: (target: ResetTarget) => void; onDismiss: () => void }) {
  const [kind, setKind] = useState<ResetTarget['kind']>('look');
  const [look, setLook] = useState(RESET_LOOK);
  const [film, setFilm] = useState(RESET_FILM);
  useEscToDismiss(onDismiss);
  const pick = (name: string, value: Look, all: readonly Look[], set: (l: Look) => void) => (
    <select aria-label={name} value={value.id} onChange={(e) => set(all.find((l) => l.id === e.target.value)!)}>
      {all.map((l) => <option key={l.id} value={l.id}>{l.name}</option>)}
    </select>
  );
  const title = count === 1 ? 'Reset the photo?' : `Reset all ${count} photos?`;
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog" onClick={(e) => e.stopPropagation()} role="dialog" aria-label={title}>
        <h2>{title}</h2>
        <ModeSwitch modes={RESET_KINDS} mode={kind} onChange={setKind} />
        {kind === 'look' && pick('Look', look, ALL_LOOKS, setLook)}
        {kind === 'film' && pick('Film stock', film, ALL_FILM_LOOKS, setFilm)}
        {kind === 'asIs' && <div>No look: just the automatic exposure and tone.</div>}
        <div className="note">
          This clears each photo’s Strength, adjustments, rotation and crop, its film leak and healing brush strokes, and any RawBoy preset or edits. The photos stay in the batch, and
          their saved settings are updated. Undo in a photo’s view brings its edits back.
        </div>
        <div className="dialog-actions">
          <button type="button" className="text" autoFocus onClick={onDismiss}>Cancel</button>
          <button type="button" className="primary" onClick={() => onConfirm(kind === 'asIs' ? { kind } : { kind, look: kind === 'film' ? film : look })}>
            {count === 1 ? 'Reset 1 photo' : `Reset ${count} photos`}
          </button>
        </div>
      </div>
    </div>
  );
}

/** Minimal 🎲 Leak button in Auto's photo view: click to place or reroll a random film leak, long-press or × to remove it. */
function LeakRollButton({ active, disabled, onRoll, onClear }: { active: boolean; disabled: boolean; onRoll: () => void; onClear: () => void }) {
  const timer = useRef(0);
  const longPressed = useRef(false);
  return (
    <span className="leak-roll">
      <button
        type="button"
        className={`text${active ? ' active' : ''}`}
        disabled={disabled}
        title={active ? 'Reroll film leak (long-press to remove)' : 'Add a random film leak'}
        onPointerDown={() => {
          longPressed.current = false;
          if (!active) return;
          timer.current = window.setTimeout(() => {
            longPressed.current = true;
            onClear();
          }, 500);
        }}
        onPointerUp={() => clearTimeout(timer.current)}
        onPointerLeave={() => clearTimeout(timer.current)}
        onClick={() => {
          if (!longPressed.current) onRoll();
        }}
      >
        🎲 Leak
      </button>
      {active && (
        <button type="button" className="icon" disabled={disabled} title="Remove film leak" aria-label="Remove film leak" onClick={onClear}>
          ×
        </button>
      )}
    </span>
  );
}

/** True for elements where Ctrl/Cmd+A should keep selecting text. */
function isTextEntry(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  if (target.isContentEditable || target instanceof HTMLTextAreaElement || target instanceof HTMLSelectElement) return true;
  return target instanceof HTMLInputElement && !['button', 'checkbox', 'radio', 'range', 'submit', 'reset', 'file', 'color'].includes(target.type);
}

function PhotoCell({ photo, captionUnder, next, waiting, selected, disabled, onClick, onLongPress }: {
  photo: AutoPhoto;
  /** The name and look under the photo instead of over its foot. */
  captionUnder: boolean;
  /** Clicked while waiting: analysed next, then opened. */
  next: boolean;
  /** Still to be saved by the running "Export all": shown desaturated. */
  waiting: boolean;
  selected: boolean;
  disabled: boolean;
  onClick: (e: React.MouseEvent) => void;
  onLongPress: () => void;
}) {
  const timer = useRef(0);
  const longPressed = useRef(false);
  // The thumbnail's own width / height: rows are justified, each photo at its aspect (3:2 until it has loaded).
  const [aspect, setAspect] = useState(1.5);
  const iso = isoLabel(photo);
  const caption = (
    <div className="cell-caption">
      <div className="cell-name-row">
        <div className="cell-name">{photo.name}</div>
        {iso && <span className="cell-iso">{iso}</span>}
      </div>
      {photo.analysis && <div className="cell-look">{lookName(photo)}</div>}
    </div>
  );
  return (
    <button
      type="button"
      data-id={photo.id}
      className={`cell${selected ? ' selected' : ''}`}
      style={{ '--a': aspect } as React.CSSProperties}
      disabled={disabled}
      onPointerDown={() => {
        longPressed.current = false;
        timer.current = window.setTimeout(() => {
          longPressed.current = true;
          onLongPress();
        }, 500);
      }}
      onPointerUp={() => clearTimeout(timer.current)}
      onPointerLeave={() => clearTimeout(timer.current)}
      onContextMenu={(e) => e.preventDefault()}
      onClick={(e) => {
        if (!longPressed.current) onClick(e);
      }}
    >
      <div className="thumb">
        {photo.thumbnail && (
          <img
            src={photo.thumbnail}
            alt={photo.name}
            className={waiting ? 'export-waiting' : undefined}
            onLoad={(e) => {
              const img = e.currentTarget;
              if (img.naturalWidth && img.naturalHeight) setAspect(img.naturalWidth / img.naturalHeight);
            }}
          />
        )}
        {photo.status === 'queued' && <span className="badge">{next ? 'Next' : 'Waiting'}</span>}
        {(photo.status === 'analyzing' || photo.status === 'exporting') && <span className="spinner" />}
        {photo.status === 'failed' && <span className="badge error">{photo.error ?? 'Failed'}</span>}
        {photo.status === 'exported' && <span className="badge corner">Saved</span>}
        {selected && <span className="check">✓</span>}
        {!captionUnder && caption}
      </div>
      {captionUnder && caption}
    </button>
  );
}

/** "ISO 6400" from the photo's EXIF, to judge its noise without zooming in; null until analysed or when unknown. */
function isoLabel(photo: AutoPhoto): string | null {
  const iso = photo.analysis?.stats.iso ?? 0;
  return iso > 0 ? `ISO ${Math.round(iso)}` : null;
}

/** A button of the Windows app's one-row bar: an icon with its name, or the icon alone where the names don't fit. */
function BarTool({ label, title, icon, active, command, disabled, onClick }: {
  label: string;
  title: string;
  icon: React.ReactNode;
  active?: boolean;
  /** Its name for the Windows app's menu (data-command). */
  command?: string;
  disabled?: boolean;
  onClick: () => void;
}) {
  return (
    <button type="button" className={`icon${active ? ' active' : ''}`} title={title} aria-label={label} data-command={command} disabled={disabled} onClick={onClick}>
      {icon}
      <span className="tool-label">{label}</span>
    </button>
  );
}

const barIcon = (d: string) => (
  <svg width={20} height={20} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" style={{ display: 'block' }} aria-hidden="true">
    <path d={d} />
  </svg>
);
const GridIcon = () => barIcon('M4 4h6.5v6.5H4zM13.5 4H20v6.5h-6.5zM4 13.5h6.5V20H4zM13.5 13.5H20V20h-6.5z');
const ChevronIcon = ({ right }: { right?: boolean }) => barIcon(right ? 'M9 5l7 7-7 7' : 'M15 5l-7 7 7 7');
/** Pro's sliders. */
const EditIcon = () => barIcon('M3 7h9M18 7h3M15 4.5v5M3 17h3M12 17h9M9 14.5v5');
/** One photo's settings on all the others. */
const ToAllIcon = () => barIcon('M3 6h7v7H3zM14 4h7v5h-7zM14 15h7v5h-7zM6.5 16v2.5H11');

/** Crop & rotate starts on the photo's own shape; the last one chosen is kept until the page is closed. */
const DEFAULT_CROP_ASPECT: CropAspect = 'original';
let sessionCropAspect: CropAspect = DEFAULT_CROP_ASPECT;

const DETAIL_SECTIONS = ['look', 'light', 'colour', 'detail', 'retouch'] as const;

function DetailView({ store, id, onEditInRawBoy, desktop }: {
  store: AutoStore;
  id: string;
  onEditInRawBoy: (id: string) => void;
  desktop: AutoDesktop | null;
}) {
  const proName = useProName();
  // The Mac app's layout: one bar, and a panel of sections in place of the tabs.
  const wide = useMediaQuery(WIDE_WINDOW) && desktop != null;
  const [closed, toggleSection] = useKeptClosed('rawboy.auto.closedSections', DETAIL_SECTIONS);
  const [replacing, replacingDialog] = useReplacing(desktop != null);
  const state = useSyncExternalStore(store.subscribe, () => store.state);
  const session = useSyncExternalStore(store.session.subscribe, () => store.session.state);
  const [showAuto, setShowAuto] = useState(false);
  const [exportOpen, setExportOpen] = useState(false);
  const [choosingPreset, setChoosingPreset] = useState(false);
  // Look: the look and the two everyday controls; Adjust: every adjustment (those two again, then the offsets from the auto develop).
  const [tab, setTab] = useState<'Look' | 'Adjust'>('Look');
  const [pickingWhite, setPickingWhite] = useState(false);
  useEffect(() => { setPickingWhite(false); }, [id, tab]);
  // Crop & rotate: the photo shows whole with a crop frame on it; the shape lock is UI only (portrait null = follow the frame).
  const [cropMode, setCropMode] = useState(false);
  const [cropAspect, setCropAspectState] = useState<CropAspect>(sessionCropAspect);
  const [cropPortrait, setCropPortrait] = useState<boolean | null>(null);
  // Extend: the tool shows room around the chosen sides and the crop may reach into it (the canvas is filled).
  const [cropSides, setCropSides] = useState<ExtendSides>(NO_SIDES);
  const [shortSideSprockets, setShortSideSprockets] = useState(false);
  // The shape is remembered for the session (not saved): the next photo opens with the last one used.
  const setCropAspect = (aspect: CropAspect) => {
    sessionCropAspect = aspect;
    setCropAspectState(aspect);
  };
  useEffect(() => {
    setCropMode(false);
    setCropSides(NO_SIDES);
    setCropAspectState(sessionCropAspect);
    setCropPortrait(null);
  }, [id]);
  const scroll = useTabScroll(tab);
  // Regular iPhones in Safari: the tabs go on top and the look strip into the Look tab, so Adjust gets the whole panel.
  const short = useMediaQuery(SHORT_SCREEN);
  // Phones upright: Apply to all, Edit in RawBoy and Remove go into a ⋯ menu, so the file name keeps room (UI.md A4).
  const phone = useMediaQuery(PHONE_WIDTH);
  const photo = state.photos.find((p) => p.id === id);
  const analysis = photo?.analysis;
  const loaded = state.sessionReady === id;
  // Photos that can be opened, in grid order.
  const pages = useMemo(() => store.shown.filter((p) => p.analysis), [store, state.photos, state.filter]);
  const index = pages.findIndex((p) => p.id === id);
  // The healing brush, Pro's on this photo. A tool has the photo and the keys to itself.
  const heal = useAutoHeal(store, photo, loaded && state.export == null);
  const toolOpen = cropMode || heal.open;
  const skinMask = session.skin.kind === 'ready' ? session.skin.mask : null;
  const params = useMemo(() => (photo ? paramsOf(photo) : null), [photo]);
  // Press and hold shows the auto develop without the look.
  const shownUncropped = showAuto ? analysis?.autoBase : params ?? analysis?.autoBase;
  const sidesNow = unionSides(cropSides, photo?.adjust.crop ? sidesOf(photo.adjust.crop) : NO_SIDES);
  const extendOn = anySide(sidesNow);
  const sidesKey = `${+sidesNow.left}${+sidesNow.top}${+sidesNow.right}${+sidesNow.bottom}`;
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const shown = useMemo(() => (cropMode && shownUncropped ? withCrop(shownUncropped, extendedView(sidesNow)) : shownUncropped), [cropMode, shownUncropped, sidesKey]);
  const aiDenoise = useAiDenoisePreview(session, loaded && !showAuto ? shown : null);
  const aiDenoiseOffered = useAiDenoiseOffered();
  const shaderParams = useMemo(
    () => (loaded && shown && analysis && session.preview
      ? store.session.shaderParams(shown, analysis.defaults, shown.lut != null ? session.lutData : null, null, shown.film != null ? session.filmData : null, session.retouchMap, heal.checkView)
      : null),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [loaded, shown, analysis, session.lutData, session.filmData, session.lensInfo, session.base, session.bloomSources, session.bokehSource, session.flareSource, skinMask, session.retouchMap, session.preview, heal.checkView],
  );
  // Until the raw is decoded, the photo's cached preview shows its develop (no 100% view yet).
  const cached = !loaded && state.cachedPreview?.id === id ? state.cachedPreview.image : null;
  const [cachedParams, setCachedParams] = useState<{ image: PreviewImage; params: ShaderParams } | null>(null);
  useEffect(() => {
    if (!cached || !params) return;
    let live = true;
    void store.cachedShaderParams(id, params).then((p) => {
      if (live && p) setCachedParams({ image: cached, params: p });
    });
    return () => {
      live = false;
    };
  }, [store, id, cached, params]);
  const frameLens = loaded && params ? store.session.lensFor(withoutCrop(params)) : null;
  const cropPortraitNow = cropPortrait ?? (frameLens ? frameLens.frameHeight > frameLens.frameWidth : false);
  const cropRatio = frameLens ? cropAspectRatio(cropAspect, frameLens.frameWidth, frameLens.frameHeight, cropPortraitNow) : null;
  const chooseAspect = (aspect: CropAspect, toPortrait: boolean) => {
    if (!frameLens || !photo) return;
    setCropAspect(aspect);
    setCropPortrait(toPortrait);
    const ratio = cropAspectRatio(aspect, frameLens.frameWidth, frameLens.frameHeight, toPortrait);
    const current = photo.adjust.crop ?? { left: 0, top: 0, right: 1, bottom: 1 };
    store.setCrop(id, cropWithAspect(current, ratio, frameLens.frameWidth, frameLens.frameHeight, sidesNow), true);
  };
  const startCrop = () => {
    if (session.zoomCenter) store.session.exitZoom(); // the crop tool works on the fit view
    heal.setOpen(false);
    setCropMode(true);
    // A remembered shape other than Original / Free shapes the frame at once, so the chip and the frame agree.
    if (frameLens && photo && !photo.adjust.crop && cropAspect !== 'free' && cropAspect !== 'original') {
      const ratio = cropAspectRatio(cropAspect, frameLens.frameWidth, frameLens.frameHeight, cropPortraitNow);
      store.setCrop(id, cropWithAspect({ left: 0, top: 0, right: 1, bottom: 1 }, ratio, frameLens.frameWidth, frameLens.frameHeight), true);
    }
  };
  const quick = cached && cachedParams?.image === cached ? cachedParams : null;
  const previewSession = useMemo(
    () => (loaded && heal.unhealed && session.unhealedPreview ? { ...session, preview: session.unhealedPreview, detail: null } : loaded || !quick ? aiDenoise.displaySession : { ...session, preview: quick.image, zoomCenter: null, detail: null }),
    [loaded, quick, session, aiDenoise.displaySession, heal.unhealed],
  );
  // The thumbnail shown until the raw is decoded, by its size: the frame goes around it (Preview's placeholderSize).
  const [thumbSize, setThumbSize] = useState<{ src: string; size: [number, number] } | null>(null);
  const zoomed = session.zoomCenter != null;
  // Also while zoomed: the next photo opens fitted (openDetail leaves the zoom).
  const go = (delta: number) => {
    if (state.export) return;
    const next = pages[index + delta];
    if (next) store.openDetail(next.id);
  };
  // Histogram of the developed photo (without the crop tool's whole frame or the press-and-hold view), in windows with
  // room for a side panel on the website too: from the 512 px base copy, a moment after the edits rest.
  const histogramShown = useMediaQuery(WIDE_WINDOW);
  const [histogram, setHistogram] = useState<Histogram | null>(null);
  const [clipWarning, setClipWarning] = useState(false);
  useEffect(() => {
    const base = session.base;
    if (!histogramShown || !loaded || !params || !analysis || !session.preview || !base) {
      setHistogram(null);
      return;
    }
    const t = window.setTimeout(() => {
      try {
        const p = store.session.shaderParams(params, analysis.defaults, params.lut != null ? session.lutData : null, null, params.film != null ? session.filmData : null);
        setHistogram(histogramFromRgba(renderThumbnail(p, base, 256).data));
      } catch {
        setHistogram(null); // the warning stays usable; only the curve is missing
      }
    }, 150);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [histogramShown, loaded, params, analysis, session.lutData, session.filmData, session.lensInfo, session.base, session.bloomSources, session.bokehSource, session.flareSource, skinMask, session.retouchMap, session.preview]);
  useBrightnessKeys(store, desktop != null && !toolOpen, () => [id]);
  useEditInProKeys(desktop != null && !toolOpen && !state.export, true, () => onEditInRawBoy(id));
  const copyPrevious = () => {
    const previous = store.previousPhoto(id);
    if (photo && previous) replacing(withEdits([photo]), lookName(previous), () => store.copyPrevious(id));
  };
  const applyToAll = () => {
    if (photo) replacing(withEdits(state.photos.filter((p) => p.id !== id)), lookName(photo), () => store.applyLookToAll(id));
  };
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!isTabShown('auto')) return;
      const key = shortcutKey(e);
      if ((e.metaKey || e.ctrlKey) && !e.altKey && (key === 'z' || (key === 'y' && e.ctrlKey))) {
        // Undo, or Redo with Shift (or Ctrl+Y), also while a slider has focus.
        const t = e.target;
        if (t instanceof HTMLInputElement && t.type !== 'range') return;
        e.preventDefault();
        if (key === 'z' && !e.shiftKey) store.undo(id);
        else store.redo(id);
        return;
      }
      if (cropMode) {
        // Enter confirms the crop and Esc puts the tool down (the crop stays as drawn); the batch keys wait until it is.
        // Enter on a focused button presses that button instead.
        if (e.key === 'Escape' || (e.code === 'KeyC' && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && !isTextEntry(e.target)) || (e.key === 'Enter' && !(e.target instanceof HTMLButtonElement) && !isTextEntry(e.target))) {
          e.preventDefault();
          setCropMode(false);
        }
        return;
      }
      if (heal.open) return; // the brush has keys of its own (useAutoHeal)
      if (isTextEntry(e.target) || e.metaKey || e.ctrlKey || e.altKey || document.querySelector('.dialog')) return;
      // Space / Backspace as in darktable, also while a slider or button has focus (Enter still presses a button).
      if (e.key === ' ' || e.key === 'Backspace') {
        e.preventDefault();
        go(e.key === ' ' ? 1 : -1);
        return;
      }
      // Delete: out of the batch, on to the next photo.
      if (e.key === 'Delete') {
        e.preventDefault();
        store.removeOpened(id);
        return;
      }
      // C: Crop & rotate (Shift+C is Copy previous).
      if (e.code === 'KeyC' && !e.shiftKey && !e.repeat) {
        e.preventDefault();
        if (loaded) startCrop();
        return;
      }
      // B: the healing brush.
      if (shortcutKey(e) === 'b' && !e.shiftKey && !e.repeat) {
        e.preventDefault();
        if (loaded) {
          setPickingWhite(false);
          heal.setOpen(true);
        }
        return;
      }
      // Shift+C: Copy previous. By key position (code), so it works on any layout (e.g. Ukrainian).
      if (e.code === 'KeyC' && e.shiftKey) {
        e.preventDefault();
        copyPrevious();
        return;
      }
      if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
        // A slider reached with Tab keeps its arrows; one just dragged gives them back to the photos.
        const t = e.target;
        if (t instanceof HTMLInputElement && !isPressedSlider(t)) return;
        e.preventDefault();
        go(e.key === 'ArrowLeft' ? -1 : 1);
      } else if (e.key === 'Escape') store.closeDetail();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  });
  // Swipe left/right on touch screens, when not zoomed (one finger pans then; the ‹ › buttons still work).
  const swipe = useRef<{ x: number; y: number } | null>(null);
  const copyDialog = useEditClipboardKeys('auto', loaded && !toolOpen, (groups) => store.copyEdits(id, groups), () => store.pasteEdits(new Set([id])));
  if (!photo || !analysis) return null;
  // What the look strip's place holds and what press-and-hold takes away: RawBoy edits, a preset or the look.
  const develop = photo.edits ? 'RawBoy edits' : photo.preset ? 'preset' : 'look';
  const adjustSlider = (label: string, key: Exclude<keyof Adjustments, 'crop'>, range: number) => (
    <ParamSlider label={label} value={photo.adjust[key]} min={-range} max={range} defaultValue={0} format={formatSigned} onChange={(v) => store.setAdjust(id, { [key]: v })} />
  );

  const strength = !(photo.preset && replacesLook(photo.preset)) && !photo.edits
    && <ParamSlider label="Strength" value={photo.strength} min={0} max={100} defaultValue={DEFAULT_STRENGTH} format={formatPlain} onChange={(v) => store.setStrength(id, v)} />;
  const lightSliders = (
    <>
      {adjustSlider('Brightness', 'brightness', 100)}
      {adjustSlider('Contrast', 'contrast', 50)}
      {adjustSlider('Luma contrast', 'lumaContrast', 50)}
    </>
  );
  const colourSliders = (
    <>
      <div className="chips">
        <button type="button" className={pickingWhite ? 'active' : ''} onClick={() => setPickingWhite(!pickingWhite)}>
          {pickingWhite ? 'Click something neutral grey' : 'Pick white balance'}
        </button>
      </div>
      {adjustSlider('Warmth', 'warmth', 100)}
      {adjustSlider('Tint', 'tint', 50)}
      {adjustSlider('Saturation', 'saturation', 100)}
    </>
  );
  const denoiseSliders = (
    <>
      {adjustSlider('Grain', 'grain', 50)}
      {adjustSlider('Denoise', 'denoise', 100)}
      {(aiDenoiseOffered || photo.adjust.aiDenoise > 0) && (
        <ParamSlider label="AI denoise (experimental)" value={photo.adjust.aiDenoise} min={0} max={100} defaultValue={0} format={formatPlain} onChange={(v) => store.setAdjust(id, { aiDenoise: v })} />
      )}
      {photo.adjust.aiDenoise > 0 && aiDenoise.status.kind === 'running' && (
        <div className="note">
          {aiDenoise.status.provider === 'loading'
            ? 'Loading AI denoise model…'
            : `AI denoise (${aiDenoise.status.provider}): ${aiDenoise.status.done}/${aiDenoise.status.total} tiles…`}
        </div>
      )}
      {photo.adjust.aiDenoise > 0 && aiDenoise.fitViewOnly && <div className="note">AI denoise shows at 100% and in exports.</div>}
    </>
  );
  const retouchSlider = (
    <>
      <ParamSlider label="Retouch" value={photo.adjust.retouch} min={0} max={100} defaultValue={0} format={formatPlain} onChange={(v) => store.setAdjust(id, { retouch: v })} />
      {photo.adjust.retouch > 0 && session.retouchWorking && <div className="note">Retouching…</div>}
    </>
  );
  const leakButton = (
    <LeakRollButton
      active={hasFilmLeak(photo)}
      disabled={state.export != null}
      onRoll={() => store.rollFilmLeak(id, Math.random(), shortSideSprockets)}
      onClear={() => store.clearFilmLeak(id)}
    />
  );

  const lookControls = (
    <>
      {photo.edits ? (
        <div className="photo-preset">
          <div className="title">
            <div className="name">{EDITS_NAME}</div>
            <div className="info">From {desktop ? 'Pro' : `the ${proName} tab`} · the sliders below adjust on top</div>
          </div>
          <button type="button" className="text" disabled={state.export != null} onClick={() => setChoosingPreset(true)}>Apply preset…</button>
          <button type="button" className="text" disabled={state.export != null} onClick={() => store.removeEdits(photo.id)}>
            Use {photo.preset ? 'the preset' : 'a look'}
          </button>
        </div>
      ) : photo.preset && replacesLook(photo.preset) ? (
        <div className="photo-preset">
          <div className="title">
            <div className="name">{photo.preset.name}</div>
            <div className="info">RawBoy preset · {groupSummary(photo.preset)}</div>
          </div>
          <button type="button" className="text" disabled={state.export != null} onClick={() => setChoosingPreset(true)}>Change</button>
          <button type="button" className="text" disabled={state.export != null} onClick={() => store.removePhotoPreset(photo.id)}>Use a look</button>
        </div>
      ) : (
        <>
          {photo.preset && (
            // A preset without Light changes only its groups, on top of the look below.
            <div className="photo-preset">
              <div className="title">
                <div className="name">{photo.preset.name}</div>
                <div className="info">RawBoy preset · {groupSummary(photo.preset)} · on top of the look</div>
              </div>
              <button type="button" className="text" disabled={state.export != null} onClick={() => setChoosingPreset(true)}>Change</button>
              <button type="button" className="text" disabled={state.export != null} onClick={() => store.removePhotoPreset(photo.id)}>Remove</button>
            </div>
          )}
          <ModeSwitch modes={LOOK_MODES} mode={photo.mode} onChange={(m) => store.setMode(photo.id, m)} className="look-mode" />
          <LookStrip store={store} photo={photo} />
        </>
      )}
      {state.lensPresets.length > 0 && (
        // This photo's lens preset, to check or change it photo by photo.
        <div className="photo-lens">
          <LensPresetSelect
            presets={state.lensPresets}
            choice={photo.lensChoice}
            disabled={state.export != null}
            title={photo.lensPreset ? `Lens preset: ${photo.lensPreset.name}` : 'No lens preset on this photo'}
            onChange={(c) => store.chooseLensPreset(c, new Set([photo.id]))}
          />
          {photo.lensChoice === null && (
            <span className="muted">{photo.lensPreset ? photo.lensPreset.name : 'none for this lens'}</span>
          )}
        </div>
      )}
      <label className="preset-group" title="Also generate sprocket holes on the short edges; off keeps them on the long edges only">
        <input type="checkbox" checked={shortSideSprockets} onChange={(e) => setShortSideSprockets(e.target.checked)} />
        Short-side sprockets
      </label>
    </>
  );
  const exporting = state.export != null;
  const toggleHeal = () => {
    setCropMode(false);
    setPickingWhite(false);
    heal.setOpen(!heal.open);
  };
  const exportButton = (
    <button
      type="button"
      className="primary"
      data-command="export"
      disabled={!loaded || state.export != null}
      onClick={() => setExportOpen(true)}
    >
      Export
    </button>
  );
  const hint = <div className="note">Double-click the photo for 100%. Press and hold it to see it without the {develop}. Space / Backspace (or ← / →) move through the batch.</div>;
  const cleared = (keys: (keyof Adjustments)[]) => Object.fromEntries(keys.map((k) => [k, NO_ADJUSTMENTS[k]]));
  const section = (name: (typeof DETAIL_SECTIONS)[number], title: string, keys: (keyof Adjustments)[], content: React.ReactNode) => (
    <InspectorSection
      title={title}
      open={!closed.has(name)}
      onToggle={() => toggleSection(name)}
      edited={keys.some((k) => photo.adjust[k] !== NO_ADJUSTMENTS[k])}
      onReset={() => store.setAdjust(id, cleared(keys), true)}
    >
      {content}
    </InspectorSection>
  );
  const sections = (
    <div className="controls-body inspector" ref={scroll.ref} onScroll={scroll.onScroll}>
      {section('look', photo.edits ? 'Edits' : photo.preset ? 'Preset' : photo.mode === 'film' ? 'Film' : 'Look', [], <>{strength}{lookControls}{leakButton}</>)}
      {section('light', 'Light', ['brightness', 'contrast', 'lumaContrast'], lightSliders)}
      {section('colour', 'Colour', ['warmth', 'tint', 'saturation'], colourSliders)}
      {section('detail', 'Detail', ['grain', 'denoise', 'aiDenoise'], denoiseSliders)}
      {section('retouch', 'Retouch', ['retouch'], retouchSlider)}
      {hint}
    </div>
  );
  const tabs = (
    <nav className="tabs small">
      {(['Look', 'Adjust'] as const).map((t) => (
        <button key={t} type="button" className={t === tab ? 'active' : ''} onClick={() => setTab(t)}>
          {t}
        </button>
      ))}
      {leakButton}
      {/* By the controls it changes; the top bar is full on phones. */}
      <button
        type="button"
        className="text copy-previous"
        disabled={state.export != null || index < 1}
        title={index > 0 ? `Copy the look and settings of ${pages[index - 1].name} (Shift+C)` : 'Copy the look and settings of the photo before this one (Shift+C)'}
        onClick={copyPrevious}
      >
        Copy previous
      </button>
      {/* The top bar has no room for it on short phones (phones upright have it in the ⋯ menu). */}
      {!phone && (
        <button type="button" className="text short-only" disabled={state.export != null || state.photos.length < 2} onClick={applyToAll}>
          Apply to all
        </button>
      )}
    </nav>
  );

  return (
    <div className="editor">
      {copyDialog}
      {wide ? (
        <header className="toolbar desktop-bar">
          <AppSwitcher />
          <BarTool label="Grid" title="Back to the grid (Esc)" icon={<GridIcon />} onClick={() => store.closeDetail()} />
          <div className="title">
            <div className="name" title={photo.name}>{photo.name}</div>
            {index >= 0 && <div className="info">Photo {index + 1} of {pages.length}</div>}
          </div>
          <div className="bar-group">
            <BarTool label="Previous" title="Previous photo (← or Backspace)" icon={<ChevronIcon />} disabled={exporting || toolOpen || index < 1} onClick={() => go(-1)} />
            <BarTool label="Next" title="Next photo (→ or Space)" icon={<ChevronIcon right />} disabled={exporting || toolOpen || index >= pages.length - 1} onClick={() => go(1)} />
          </div>
          <div className="bar-group">
            <BarTool label="Crop" title="Crop & rotate (C)" icon={<CropRotateIcon />} active={cropMode} disabled={!loaded || exporting} onClick={() => (cropMode ? setCropMode(false) : startCrop())} />
            <BarTool label="Heal" title="Healing brush (B): remove dust, blemishes and small objects" icon={<HealIcon />} active={heal.open} command="heal" disabled={!loaded || exporting} onClick={toggleHeal} />
            <BarTool label="Preset" title="Apply a RawBoy preset to this photo" icon={<PresetsIcon />} disabled={exporting} onClick={() => setChoosingPreset(true)} />
          </div>
          <div className="bar-group">
            <BarTool label="Edit in Pro" title="Open this photo in Pro with these settings (E)" icon={<EditIcon />} disabled={exporting} onClick={() => onEditInRawBoy(id)} />
            <BarTool label="Copy" title={index > 0 ? `Copy the look and settings of ${pages[index - 1].name} (Shift+C)` : 'Copy the look and settings of the photo before this one (Shift+C)'} icon={<CopyIcon />} disabled={exporting || index < 1} onClick={copyPrevious} />
            <BarTool label="Apply to all" title="Give every photo of the batch this look and settings" icon={<ToAllIcon />} disabled={exporting || state.photos.length < 2} onClick={applyToAll} />
            <BarTool label="Remove" title="Remove from the batch (Delete); the file stays" icon={<DeleteIcon />} disabled={exporting} onClick={() => store.removeOpened(id)} />
            <BarTool label="Undo" title="Undo (Ctrl+Z)" icon={<UndoIcon />} disabled={exporting || !store.canUndo(id)} onClick={() => store.undo(id)} />
            <BarTool label="Redo" title="Redo (Ctrl+Shift+Z)" icon={<UndoIcon redo />} disabled={exporting || !store.canRedo(id)} onClick={() => store.redo(id)} />
          </div>
          {exportButton}
          <HelpButton />
        </header>
      ) : (
        <header className="toolbar">
          <AppSwitcher />
          <button type="button" className="icon" title="Back" onClick={() => store.closeDetail()}>←</button>
          <div className="title">
            <div className="name">{photo.name}</div>
            {pages.length > 1 && index >= 0 && <div className="info">{index + 1} / {pages.length}</div>}
          </div>
          <button type="button" className="icon" title="Undo (Ctrl/⌘ Z)" aria-label="Undo" disabled={state.export != null || !store.canUndo(id)} onClick={() => store.undo(id)}>
            <UndoIcon />
          </button>
          <button type="button" className="icon" title="Redo (Shift Ctrl/⌘ Z)" aria-label="Redo" disabled={state.export != null || !store.canRedo(id)} onClick={() => store.redo(id)}>
            <UndoIcon redo />
          </button>
          {phone ? (
            <MoreMenu
              disabled={state.export != null}
              items={[
                { label: 'Crop & rotate', disabled: !loaded, onClick: startCrop },
                { label: 'Apply RawBoy preset…', onClick: () => setChoosingPreset(true) },
                { label: 'Apply to all', disabled: state.photos.length < 2, onClick: applyToAll },
                { label: `Edit in ${proName}`, onClick: () => onEditInRawBoy(id) },
                { label: 'Remove from batch', onClick: () => store.removeOpened(id) },
              ]}
            />
          ) : (
            <>
              <button type="button" className={`icon${cropMode ? ' active' : ''}`} title="Crop & rotate (C)" aria-label="Crop" disabled={!loaded || state.export != null} onClick={() => (cropMode ? setCropMode(false) : startCrop())}>
                <CropRotateIcon />
              </button>
              <button type="button" className={`icon heal-tool${heal.open ? ' active' : ''}`} title="Healing brush (B): remove dust, blemishes and small objects" aria-label="Healing brush" data-command="heal" disabled={!loaded || exporting} onClick={toggleHeal}>
                <HealIcon />
              </button>
              <button
                type="button"
                className="icon"
                title="Apply RawBoy preset to this photo"
                aria-label="Preset"
                disabled={state.export != null}
                onClick={() => setChoosingPreset(true)}
              >
                <PresetsIcon />
              </button>
              <button type="button" className="icon" title="Remove from the batch (Delete); the file stays" aria-label="Remove from batch" disabled={state.export != null} onClick={() => store.removeOpened(id)}>
                <DeleteIcon />
              </button>
              <button type="button" className="text short-hide" disabled={state.export != null || state.photos.length < 2} onClick={applyToAll}>Apply to all</button>
              <button type="button" className="text" disabled={state.export != null} title={`Open in the ${proName} tab with these settings`} onClick={() => onEditInRawBoy(id)}>Edit<span className="wide-only"> in {proName}</span></button>
            </>
          )}
          {exportButton}
          <HelpButton wideOnly />
        </header>
      )}
      {exportOpen && (
        <ExportSheet
          store={store}
          count={1}
          sample={state.photos.find((p) => p.id === state.selected)}
          onDismiss={() => setExportOpen(false)}
          onExport={async (destination, subfolder, place) => {
            setExportOpen(false);
            const folder = await outputFolder(store, destination, subfolder, place);
            if (folder !== undefined) void store.exportSelected(folder);
          }}
        />
      )}
      {choosingPreset && (
        <PresetPicker
          store={store}
          count={1}
          onPick={(p) => {
            setChoosingPreset(false);
            replacing(losingEditsTo(p, [photo]), p.name, () => store.applyPresetTo(p, new Set([id])));
          }}
          onDismiss={() => setChoosingPreset(false)}
        />
      )}
      {replacingDialog}
      <div className={`workspace auto${pickingWhite ? ' picking-white' : ''}`}>
        <div
          className="preview-wrap"
          // One finger swipes; a second one is a pinch and cancels the swipe.
          onTouchStart={(e) => (swipe.current = e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null)}
          onTouchEnd={(e) => {
            const s = swipe.current;
            swipe.current = null;
            if (!s || zoomed || heal.open) return;
            const dx = e.changedTouches[0].clientX - s.x;
            const dy = e.changedTouches[0].clientY - s.y;
            if (Math.abs(dx) > 60 && Math.abs(dx) > 2 * Math.abs(dy)) go(dx < 0 ? 1 : -1);
          }}
        >
          <Preview
            session={previewSession}
            params={shaderParams ?? quick?.params ?? null}
            frame={FRAME_WIDTH}
            frameGrey={FrameColors[state.frameColor].level}
            placeholderSize={thumbSize?.src === photo.thumbnail ? thumbSize.size : null}
            onViewSize={(w, h, f) => store.setViewSize(w, h, f)}
            onToggleZoom={(x, y) => loaded && !cropMode && store.toggleZoom(x, y)}
            onClick={(x, y) => {
              if (!loaded) return;
              if (pickingWhite) {
                setPickingWhite(false);
                void store.pickWhite(id, x, y);
              } else {
                store.onPreviewClick(x, y);
              }
            }}
            onPan={(dx, dy) => !cropMode && store.session.pan(dx, dy)}
            onZoomBy={(x, y, f) => loaded && !cropMode && store.zoomBy(x, y, f)}
            onCompare={setShowAuto}
            onPointerAt={heal.onPointerAt}
            zoomHint={loaded && !toolOpen}
            clipWarning={histogramShown && clipWarning && loaded && !showAuto && !toolOpen}
          >
            {cropMode && loaded && !session.zoomCenter && shaderParams && (
              <CropOverlay
                frameWidth={shaderParams.lens.outputWidth}
                frameHeight={shaderParams.lens.outputHeight}
                crop={cropToView(photo.adjust.crop ?? FULL_CROP, sidesNow)}
                ratio={cropRatio}
                frame={FRAME_WIDTH}
                onChange={(c) => store.setCrop(id, cropFromView(c, sidesNow))}
                snapTo={extendOn ? cropToView(FULL_CROP, sidesNow) : undefined}
                rotate={{ angle: photo.adjust.straighten, onChange: (deg) => store.setStraighten(id, deg) }}
              />
            )}
            {loaded && !showAuto && shaderParams && heal.overlay(shaderParams.lens, session, FRAME_WIDTH)}
            {!loaded && quick && <span className="spinner corner" />}
            {!loaded && !quick && (
              <>
                {/* Inset by the frame so the photo doesn't move when the decoded preview replaces it. */}
                {photo.thumbnail && (
                  <img
                    className="placeholder"
                    src={photo.thumbnail}
                    alt=""
                    style={{ padding: FRAME_WIDTH, boxSizing: 'border-box' }}
                    onLoad={(e) => setThumbSize({ src: e.currentTarget.src, size: [e.currentTarget.naturalWidth, e.currentTarget.naturalHeight] })}
                  />
                )}
                <div className="center"><span className="spinner" /></div>
              </>
            )}
            {isoLabel(photo) && <div className="preview-iso">{isoLabel(photo)}</div>}
            {loaded && (showAuto || zoomed || heal.unhealed) && <PreviewLabel>{showAuto ? `Without ${develop}` : heal.unhealed ? 'Before healing' : zoomLabel(session.zoomScale)}</PreviewLabel>}
            {state.export && <progress className="export-progress" value={state.export.current} max={1} />}
          </Preview>
          {index > 0 && !heal.open && <button type="button" className="nav prev" onClick={() => go(-1)} title="Previous (← or Backspace)">‹</button>}
          {index < pages.length - 1 && !heal.open && <button type="button" className="nav next" onClick={() => go(1)} title="Next (→ or Space)">›</button>}
        </div>
        <aside className="sidebar auto-controls">
          {cropMode ? (
            <CropPanel
              photo={photo}
              aspect={cropAspect}
              portrait={cropPortraitNow}
              sides={sidesNow}
              onSides={(next) => {
                setCropSides(next);
                if (!sameSides(next, sidesNow) && photo.adjust.crop) store.setCrop(id, cropWithin(photo.adjust.crop, next), true);
              }}
              onAspect={chooseAspect}
              onRotate={(q) => {
                store.rotate(new Set([id]), q);
                if (cropPortrait != null) setCropPortrait(!cropPortrait); // a locked shape turns with the picture
              }}
              onStraighten={(v) => store.setStraighten(id, v)}
              onReset={() => {
                setCropSides(NO_SIDES);
                setCropAspect(DEFAULT_CROP_ASPECT);
                setCropPortrait(null);
                store.setAdjust(id, { crop: null, straighten: 0 }, true);
              }}
              onDone={() => setCropMode(false)}
            />
          ) : heal.open ? heal.panel(session) : (
          <>
          {histogramShown && <HistogramView histogram={histogram} active={clipWarning} onToggle={() => setClipWarning(!clipWarning)} />}
          {wide ? sections : (
          <>
          {short ? tabs : lookControls}
          <div className="controls-body" ref={scroll.ref} onScroll={scroll.onScroll}>
            {!short && tabs}
            {short && tab === 'Look' && <div className="look-controls">{lookControls}</div>}
            {tab === 'Look' ? (
              <>
                {strength}
                {adjustSlider('Brightness', 'brightness', 100)}
                {adjustSlider('Warmth', 'warmth', 100)}
              </>
            ) : (
              <>
                {lightSliders}
                {colourSliders}
                {denoiseSliders}
                {retouchSlider}
              </>
            )}
            {hint}
          </div>
          </>
          )}
          </>
          )}
        </aside>
      </div>
    </div>
  );
}

/** What importing in [mode] does, under the "Import as" switch. */
const BY_LENS = '';
const MIXED = 'mixed';

/** The selected photos' common lens preset choice, else MIXED. */
/** A ⋯ button with a short menu of actions (Auto's photo view on phones); closes on a choice, outside press or Esc. */
function MoreMenu({ items, disabled }: { items: { label: string; disabled?: boolean; onClick: () => void }[]; disabled?: boolean }) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const close = (e: Event) => {
      if (!ref.current?.contains(e.target as Node)) setOpen(false);
    };
    // Capture phase and stopped: Esc only closes the menu, the photo view / selection behind it stay as they are.
    const esc = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      e.preventDefault();
      e.stopImmediatePropagation();
      setOpen(false);
    };
    document.addEventListener('pointerdown', close);
    window.addEventListener('keydown', esc, true);
    return () => {
      document.removeEventListener('pointerdown', close);
      window.removeEventListener('keydown', esc, true);
    };
  }, [open]);
  return (
    <div className="source-menu" ref={ref}>
      <button type="button" className="icon more" title="More" aria-label="More actions" aria-haspopup="menu" aria-expanded={open} disabled={disabled} onClick={() => setOpen(!open)}>
        ⋯
      </button>
      {open && (
        <div className="menu" role="menu">
          {items.map((it) => (
            <button
              key={it.label}
              type="button"
              role="menuitem"
              disabled={it.disabled}
              onClick={() => {
                setOpen(false);
                it.onClick();
              }}
            >
              {it.label}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

function selectionLensChoice(photos: readonly AutoPhoto[], selection: ReadonlySet<string>): string | null {
  const choices = new Set(photos.filter((p) => selection.has(p.id)).map((p) => p.lensChoice));
  return choices.size === 1 ? [...choices][0] : MIXED;
}

/** Picks a lens preset choice (see chosenLensPreset): by lens, none, or one of presets by name. */
function LensPresetSelect({ presets, choice, disabled, title, onChange }: {
  presets: readonly Preset[];
  choice: string | null;
  disabled: boolean;
  title: string;
  onChange: (choice: string | null) => void;
}) {
  return (
    <select
      aria-label="Lens preset"
      title={title}
      value={choice ?? BY_LENS}
      disabled={disabled}
      onChange={(e) => {
        const select = e.currentTarget;
        onChange(select.value === BY_LENS ? null : select.value);
        // A focused select counts as text entry, so it would keep Space / arrows from going to the next photo.
        select.blur();
      }}
    >
      {choice === MIXED && <option value={MIXED} disabled>Lens: mixed</option>}
      <option value={BY_LENS}>Lens: by lens</option>
      <option value={NO_LENS_PRESET}>Lens: none</option>
      {presets.map((p) => (
        <option key={p.id} value={p.id}>Lens: {p.name}{p.lens?.trim() ? '' : ' (manual)'}</option>
      ))}
    </select>
  );
}

function importModeHint(mode: ImportMode): string {
  if (mode === 'plain') {
    return 'No automatic edits and no look: each photo stays as the file is, and imports faster. Apply a preset or pick a look yourself. For photos you add next.';
  }
  return mode === 'film'
    ? 'Auto develop as film on a suggested stock, with grain and halation. For photos you add next; each can switch later.'
    : 'Auto develop + a suggested colour look. For photos you add next; each can switch later.';
}

const LOOK_MODES: readonly [LookMode, string][] = [['looks', 'Looks'], ['film', 'Film']];
/** Import adds "As is": no auto develop, no look (finished files that only want a preset, e.g. grain). */
export const IMPORT_MODES: readonly [ImportMode, string][] = [...LOOK_MODES, ['plain', 'As is']];

/**
 * Looks (LUTs on the AgX develop) or Film (stocks rendered as negative + print), plus As is when importing: a
 * segmented switch, as in the apps, so it doesn't read as another row of tabs.
 */
export function ModeSwitch<M extends string>({ modes, mode, onChange, disabled, className, title }: {
  modes: readonly [M, string][];
  mode: M;
  onChange: (m: M) => void;
  disabled?: boolean;
  className?: string;
  title?: string;
}) {
  return (
    <div className={className ? `segmented ${className}` : 'segmented'} title={title}>
      {modes.map(([m, text]) => (
        <button key={m} type="button" className={mode === m ? 'active' : ''} aria-pressed={mode === m} disabled={disabled} onClick={() => onChange(m)}>
          {text}
        </button>
      ))}
    </div>
  );
}

/**
 * Asked on Export all and the photo view's Export: format, quality or bit depth, and size, kept for the next
 * exports (as RawBoy's export dialog).
 */
function ExportSheet({ store, count, sample, onDismiss, onExport }: {
  store: AutoStore;
  count: number;
  /** The photo the file name preview shows (the first to be exported). */
  sample: AutoPhoto | undefined;
  onDismiss: () => void;
  /** Called from the Export click (Google Drive opens its folder picker from it). */
  onExport: (destination: ExportDestination, subfolder: string, place: ExportPlace | null) => void;
}) {
  const [place, placeRow] = useExportPlace((sample && platform().folderOf?.(sample.file)) ?? null, count);
  const [destination, destinationRow] = useExportDestination(false);
  const [subfolder, subfolderRow] = useExportSubfolder('rawboy.auto.exportSubfolder', canUseSubfolder(destination), false, place ? (place.folder ? 'that folder' : 'the photo’s own folder') : undefined);
  const where = destination === 'drive'
    ? 'You pick the Google Drive folder next.'
    : canPickOutputFolder()
    ? 'You pick the folder next.'
    : savesToPhotos()
      ? `When it’s done, tap Save to Photos to add ${count > 1 ? 'them' : 'it'} to your gallery.`
      : count > 1
      ? 'Saved as one ZIP download.'
      : 'Saved as a download.';
  useEscToDismiss(onDismiss);
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog auto-export" onClick={(e) => e.stopPropagation()} role="dialog" aria-label="Export">
        <h2>{count > 1 ? `Export ${count} photos` : 'Export'}</h2>
        <ExportOptions store={store} disabled={false} />
        <FileNameRow store={store} sample={sample} count={count} />
        {placeRow ?? destinationRow}
        {subfolderRow}
        {!place && <small className="muted">{where}</small>}
        <div className="dialog-actions">
          <button type="button" className="text" onClick={onDismiss}>Cancel</button>
          <button type="button" className="primary" onClick={() => onExport(destination, canUseSubfolder(destination) ? cleanSubfolder(subfolder) : '', place)}>Export</button>
        </div>
      </div>
    </div>
  );
}

/** The file name template of exports, its keywords and a live preview (in ExportSheet). */
function FileNameRow({ store, sample, count }: { store: AutoStore; sample: AutoPhoto | undefined; count: number }) {
  const template = useSyncExternalStore(store.subscribe, () => store.state.nameTemplate);
  const ext = useSyncExternalStore(store.subscribe, () => EXTENSIONS[store.state.exportSettings.format]);
  const [draft, setDraft] = useState(template);
  const change = (value: string) => {
    setDraft(value);
    store.setNameTemplate(value.trim() ? value : DEFAULT_NAME_TEMPLATE);
  };
  const shown = draft.trim() ? draft : DEFAULT_NAME_TEMPLATE;
  const preview = (index: number) => (sample ? `${store.nameFor(sample, index, shown)}.${ext}` : null);
  return (
    <div className="export-name">
      <label className="import-mode-label" htmlFor="export-name-template">File name</label>
      <input
        id="export-name-template"
        type="text"
        value={draft}
        spellCheck={false}
        autoComplete="off"
        placeholder={DEFAULT_NAME_TEMPLATE}
        onChange={(e) => change(e.target.value)}
      />
      {preview(1) && (
        <small className="muted export-name-preview">
          {preview(1)}{count > 1 ? ` … ${preview(count)}` : ''}
        </small>
      )}
      <small className="muted export-name-keys">
        {NAME_KEYWORDS.map((k) => (
          <button key={k.token} type="button" className="text" title={k.text} onClick={() => change(draft + k.token)}>{k.token}</button>
        ))}
        <button type="button" className="text" onClick={() => change(DEFAULT_NAME_TEMPLATE)}>Reset</button>
      </small>
    </div>
  );
}

/** Format, JPEG quality or TIFF bit depth, and size of exports (in ExportSheet). */
function ExportOptions({ store, disabled }: { store: AutoStore; disabled: boolean }) {
  const s = useSyncExternalStore(store.subscribe, () => store.state.exportSettings);
  const hasFilm = useSyncExternalStore(store.subscribe, () => store.state.photos.some((p) => p.mode === 'film'));
  return (
    <>
      <div className="import-mode-row export-options">
        <span className="import-mode-label">Format</span>
        <div className="segmented">
          {(['jpeg', 'tiff'] as const).map((f) => (
            <button
              key={f}
              type="button"
              className={s.format === f ? 'active' : ''}
              aria-pressed={s.format === f}
              disabled={disabled}
              onClick={() => store.setExportSettings({ ...s, format: f })}
            >
              {f.toUpperCase()}
            </button>
          ))}
        </div>
        <LongSideSelect label="Export size" value={s.maxLongSide} presets={EXPORT_SIZES} fullLabel="Original size" disabled={disabled} onChange={(v) => store.setExportSettings({ ...s, maxLongSide: v })} />
      </div>
      <div className="import-mode-row export-options">
        <span className="import-mode-label" />
        {s.format === 'jpeg' ? (
          <div className="export-quality">
            <ParamSlider
              label="Quality"
              value={s.jpegQuality}
              min={1}
              max={100}
              step={1}
              defaultValue={SETTINGS.jpegQuality}
              format={formatPlain}
              disabled={disabled}
              onChange={(v) => store.setExportSettings({ ...s, jpegQuality: v })}
            />
          </div>
        ) : (
          <div className="segmented">
            {([8, 16] as const).map((b) => (
              <button
                key={b}
                type="button"
                className={s.tiffBits === b ? 'active' : ''}
                aria-pressed={s.tiffBits === b}
                disabled={disabled}
                onClick={() => store.setExportSettings({ ...s, tiffBits: b })}
              >
                {b}-bit
              </button>
            ))}
          </div>
        )}
      </div>
      {hasFilm && (
        <div className="import-mode-row export-options">
          <span className="import-mode-label">Film scan</span>
          <div className="segmented">
            {([false, true] as const).map((on) => (
              <button
                key={String(on)}
                type="button"
                className={s.filmScan === on ? 'active' : ''}
                aria-pressed={s.filmScan === on}
                disabled={disabled}
                onClick={() => store.setExportSettings({ ...s, filmScan: on })}
              >
                {on ? '1.5× size' : 'Off'}
              </button>
            ))}
          </div>
          <small className="muted">Film photos only, finer grain</small>
        </div>
      )}
      <ExportFrameControls settings={s} onChange={(next) => store.setExportSettings(next)} disabled={disabled} />
    </>
  );
}

/**
 * The looks: a grid in the sidebar (landscape; all visible); a row under the photo (portrait), where a mouse wheel scrolls it
 * sideways and the selected look is kept in view.
 */
function LookStrip({ store, photo }: { store: AutoStore; photo: AutoPhoto }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = ref.current!;
    // Not React's onWheel: that listener is passive, so it couldn't stop the vertical scroll.
    const onWheel = (e: WheelEvent) => {
      if (el.scrollWidth <= el.clientWidth || Math.abs(e.deltaX) >= Math.abs(e.deltaY)) return;
      e.preventDefault();
      el.scrollLeft += e.deltaY;
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, []);
  useEffect(() => {
    const el = ref.current!;
    if (el.scrollWidth <= el.clientWidth) return;
    el.querySelector<HTMLElement>('.look.selected')?.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }, [photo.id, photo.mode, activeLook(photo).id]);
  const looks = photo.mode === 'film' ? ALL_FILM_LOOKS : ALL_LOOKS;
  const sections = lookSections(looks);
  const chips = (list: Look[]) => list.map((look) => <LookChip key={look.id} store={store} photo={photo} look={look} />);
  return (
    <div className="look-strip" ref={ref}>
      {sections.length < 2 ? (
        <div className="look-section"><div className="look-chips">{chips(looks)}</div></div>
      ) : (
        // Colour, experimental and black and white looks in their own sections: a heading above each (a divider
        // between them in the row).
        sections.map((s) => (
          <div className="look-section" key={s.group}>
            <div className="look-section-label">{LOOK_GROUP_LABELS[s.group]}</div>
            <div className="look-chips">{chips(s.looks)}</div>
          </div>
        ))
      )}
    </div>
  );
}

function LookChip({ store, photo, look }: { store: AutoStore; photo: AutoPhoto; look: Look }) {
  const [thumb, setThumb] = useState<string | null>(null);
  // Keeps showing the previous thumbnail while a slider moves; re-renders once it rests.
  useEffect(() => {
    let alive = true;
    const current = store.hasCurrentLookThumbnail(photo.id, look);
    const t = window.setTimeout(async () => {
      const url = await store.lookThumbnail(photo.id, look);
      if (alive) setThumb(url);
    }, current ? 0 : 400);
    return () => {
      alive = false;
      clearTimeout(t);
    };
  }, [store, photo.id, look, photo.adjust]);
  const selected = activeLook(photo).id === look.id;
  const suggested = photo.mode === 'film' ? photo.suggestedFilm : photo.suggested;
  return (
    <button type="button" className={`look${selected ? ' selected' : ''}`} onClick={() => store.setLook(photo.id, look)}>
      <div className="look-thumb">
        {thumb && <img src={thumb} alt={look.name} />}
        {suggested.id === look.id && <span className="suggested">Suggested</span>}
      </div>
      <span className="look-name">{look.name}</span>
    </button>
  );
}
