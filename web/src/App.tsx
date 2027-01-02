import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import { rawWorker } from './engine/raw/RawWorker';
import { LutRepository } from './engine/lut/LutRepository';
import { AutoApp, type AutoDesktop } from './ui/auto/AutoApp';
import { AutoStore, type ImportMode } from './ui/auto/AutoStore';
import { ProApp, type PickedPhotos } from './ui/pro/ProApp';
import { ProStore } from './ui/pro/ProStore';
import { isLensPreset } from './engine/develop/Presets';
import { LicensesDialog } from './ui/common/LicensesDialog';
import { SaveToPhotosSheet } from './ui/common/SaveToPhotosSheet';
import { HelpDialog, isHelpShortcut, type HelpSection } from './ui/common/HelpDialog';
import { AppNavContext, TAB_NAMES, type TabNames } from './ui/common/AppNav';
import { PRO_HELP } from './ui/pro/help';
import { AUTO_HELP } from './ui/auto/help';
import { BrowserApp, openPhotos } from './ui/browser/BrowserApp';
import { BrowserStore } from './ui/browser/BrowserStore';
import type { EditsSidecar } from './engine/browse/XmpSidecar';
import { BROWSER_HELP } from './ui/browser/help';
import type { TabId } from './ui/common/tabs';
import { platform } from './platform/platform';
import { UpdateBanner } from './ui/common/UpdateBanner';
import { versionLabel } from './ui/common/version';
import { SCOPES } from './hotkeys/commands';
import { hotkeys } from './hotkeys/Hotkeys';
import { HotkeysDialog } from './hotkeys/HotkeysDialog';
import { PHOTO_ACCEPT, pickFiles } from './ui/common/files';
import { createLeaveGuard } from './ui/common/leaveGuard';
import { PHONE_SCREEN, useMediaQuery } from './ui/common/useMediaQuery';

const TAB_KEY = 'rawboy.tab';

// One store per tab for the page's lifetime: switching tabs keeps each tab's photo and batch.
const pro = new ProStore();
const auto = new AutoStore();
const browser = new BrowserStore();
// A folder opened again brings the photos Auto edited back into Auto, with their settings (Edits in sidecars).
browser.onAutoEdited = (photos) => {
  const added = auto.add(photos.map((p) => p.file), photos.map((p) => p.sidecar));
  if (added) browser.showMessage(`${added} photo${added === 1 ? ' is' : 's are'} back in Auto with ${added === 1 ? 'its' : 'their'} edits`);
};
// Edits waiting for a photo's sidecar are written before the page may go away.
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) return;
  void pro.flushSidecar();
  void auto.flushSidecars();
});
// The browser asks before the tab goes away while an export or batch runs, or the RawBoy tab has edits not exported.
const leaveGuard = createLeaveGuard(() => pro.leaveWarning || auto.leaveWarning);
pro.subscribe(leaveGuard.refresh);
auto.subscribe(leaveGuard.refresh);
// Lens presets live with the RawBoy tab's presets; the Auto tab applies them by lens.
auto.saveLensPresets = pro.putLensPresets;
auto.deleteLensPreset = pro.deletePreset;
let presets = pro.state.presets;
// Stored presets hold no ids: each store makes its own on reading them. Auto takes Pro's from the start, or the first
// preset saved in Pro would drop every photo's picked lens preset.
auto.setLensPresets(presets.filter(isLensPreset));
pro.subscribe(() => {
  if (pro.state.presets === presets) return;
  presets = pro.state.presets;
  auto.setLensPresets(presets.filter(isLensPreset));
});
const stores = { pro, auto, browser };

/** What the Windows app's menu and command line work with (src/desktop). */
export interface AppControls {
  stores: typeof stores;
  tab: TabId;
  setTab: (tab: TabId) => void;
  openHelp: () => void;
  /** The list of keys, to change them. */
  openHotkeys: () => void;
  /** A short message over the page, whatever the tab. */
  showMessage: (message: string) => void;
  /** The RawBoy tab's photo to Auto, with its edits. */
  sendToAuto: () => void;
}

/** What the Windows app adds to the page, and has in place of the website's own. */
export interface DesktopParts {
  shell: (controls: AppControls) => ReactNode;
  tabs: TabNames;
  /** The Pack tab, there from the first time it is opened. */
  pack: ReactNode;
  /** The other photos of the folder, under the RawBoy tab's photo. */
  filmstrip: (pro: ProStore) => ReactNode;
  /** Those picked there, to export in one go. */
  picked: (pro: ProStore) => PickedPhotos;
  auto: AutoDesktop;
  /** RawBoy Viewer in place of the website's Browser. [isShown]: its tab is; [isActive]: and nothing is over it. */
  browse: (state: { isShown: boolean; isActive: boolean }) => ReactNode;
  help: (tab: Exclude<TabId, 'browser'>) => { title: string; sections: HelpSection[] };
  /** Browse has a help of its own. */
  openBrowseHelp: () => void;
}

const WEB_HELP: Partial<Record<TabId, { title: string; sections: HelpSection[] }>> = {
  pro: { title: 'RawBoy', sections: PRO_HELP },
  auto: { title: 'RawBoy Auto', sections: AUTO_HELP },
  browser: { title: 'RawBoy Browser', sections: BROWSER_HELP },
};
// The Auto photo the RawBoy tab's photo came from (Edit in RawBoy): "Back to Auto" gives that photo the edits.
let proFromAuto: { id: string; file: File } | null = null;

const isLutFile = (f: File) => /\.(cube|png)$/i.test(f.name);

/** Not a phone or tablet on its own. */
const HAS_KEYBOARD = window.matchMedia('(any-hover: hover)').matches;

/** Open, by a key of the user's (the website has none for it from the start; the Windows app has its own Open). */
async function openIn(tab: TabId) {
  if (tab === 'browser') return openPhotos(browser);
  if (tab === 'auto' ? auto.state.export != null : pro.busy) return;
  const files = await pickFiles(tab === 'auto', PHOTO_ACCEPT);
  if (!files.length) return;
  if (tab === 'auto') auto.add(files);
  else void pro.open(files[0]);
}

/** The store whose messages show in [tab]; the Packer has none, so RawBoy's do there. */
const storeOf = (tab: TabId) => stores[tab === 'pack' ? 'pro' : tab];

export function App({ desktop }: { desktop?: DesktopParts }) {
  const [chosenTab, setTab] = useState<TabId>(() => {
    if (desktop) return 'browser'; // as the Mac app: always the same mode, not the last one
    try {
      const saved = localStorage.getItem(TAB_KEY) as TabId;
      return saved in TAB_NAMES ? saved : 'pro';
    } catch {
      return 'pro';
    }
  });
  // Browser is not offered on phones: a phone that had it open (saved, or turned upright) shows Auto instead.
  const phone = useMediaQuery(PHONE_SCREEN) && !desktop;
  const tab: TabId = phone && chosenTab === 'browser' ? 'auto' : chosenTab;
  const tabs = useMemo<TabNames>(() => desktop?.tabs ?? (phone ? { pro: TAB_NAMES.pro, auto: TAB_NAMES.auto } : TAB_NAMES), [desktop, phone]);
  const packOpened = useRef(false);
  packOpened.current ||= tab === 'pack';
  const [engine, setEngine] = useState<string>('Loading decoder…');
  const [dragging, setDragging] = useState(false);
  const [showLicenses, setShowLicenses] = useState(false);
  const [showHelp, setShowHelp] = useState(false);
  const [showHotkeys, setShowHotkeys] = useState(false);
  const proState = useSyncExternalStore(pro.subscribe, () => pro.state);
  const autoState = useSyncExternalStore(auto.subscribe, () => auto.state);
  const browserState = useSyncExternalStore(browser.subscribe, () => browser.state);
  const message = { pro: proState, auto: autoState, browser: browserState, pack: proState }[tab].message;

  useEffect(() => {
    document.body.dataset.tab = tab;
    if (tab === 'auto') auto.resume();
    if (desktop) return;
    try {
      localStorage.setItem(TAB_KEY, tab);
    } catch {
      // not remembered
    }
  }, [tab, desktop]);

  useEffect(() => {
    rawWorker().ready.then(
      (r) => setEngine(`LibRaw${r.dngSdk ? ' + Adobe DNG SDK (JPEG XL)' : ''}${r.native ? ' · native' : ''}${r.threads ? '' : ' · single-threaded'}`),
      (e: unknown) => setEngine(`Decoder failed to load: ${e instanceof Error ? e.message : String(e)}`),
    );
  }, []);

  const openHelp = useCallback(() => {
    if (desktop && tab === 'browser') desktop.openBrowseHelp();
    else setShowHelp(true);
  }, [desktop, tab]);

  // Ctrl+/ (⌘/ on Apple devices) opens the help, as in Google's apps; the open dialog handles closing it.
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (!isHelpShortcut(e)) return;
      e.preventDefault();
      openHelp();
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, [openHelp]);

  useEffect(() => hotkeys.setActions({
    'app.open': () => void openIn(document.body.dataset.tab as TabId),
    'app.modePro': () => setTab('pro'),
    'app.modeAuto': () => setTab('auto'),
    'app.modeBrowse': () => setTab('browser'),
  }), []);

  // Messages disappear after a few seconds, like Android's snackbar.
  useEffect(() => {
    if (!message) return;
    const t = setTimeout(() => storeOf(tab).consumeMessage(), Math.max(4000, message.length * 80)); // time to read it
    return () => clearTimeout(t);
  }, [message, tab]);

  // Drop photos onto the window: Pro opens the first, Auto adds them all; LUT files go to "Your LUTs".
  useEffect(() => {
    const over = (e: DragEvent) => {
      if (!e.dataTransfer?.types.includes('Files')) return;
      e.preventDefault();
      setDragging(true);
    };
    const leave = (e: DragEvent) => {
      if (e.relatedTarget == null) setDragging(false);
    };
    const drop = (e: DragEvent) => {
      e.preventDefault();
      setDragging(false);
      const files = Array.from(e.dataTransfer?.files ?? []);
      if (tab === 'browser') {
        // A dropped folder opens read-write where the browser hands it out (Chrome, Edge).
        void platform().droppedFolder(e.dataTransfer).then((folder) => {
          if (folder) return browser.openFolder(folder);
          const photos = files.filter((f) => !isLutFile(f) || /\.png$/i.test(f.name));
          if (photos.length) return browser.addFiles(photos);
        });
        return;
      }
      const luts = files.filter(isLutFile);
      const raws = files.filter((f) => !isLutFile(f));
      if (luts.length) LutRepository.addFiles(luts);
      if (!raws.length) return;
      if (tab === 'pro') void pro.open(raws[0]);
      else auto.add(raws);
    };
    window.addEventListener('dragover', over);
    window.addEventListener('dragleave', leave);
    window.addEventListener('drop', drop);
    return () => {
      window.removeEventListener('dragover', over);
      window.removeEventListener('dragleave', leave);
      window.removeEventListener('drop', drop);
    };
  }, [tab]);

  const closeHelp = useCallback(() => setShowHelp(false), []);
  const openHotkeys = useCallback(() => {
    setShowHelp(false);
    setShowHotkeys(true);
  }, []);
  const closeHotkeys = useCallback(() => setShowHotkeys(false), []);
  const help = tab === 'browser' && desktop ? undefined : ((tab !== 'browser' && desktop?.help(tab)) || WEB_HELP[tab]!);
  const nav = useMemo(() => ({ tabs, tab, setTab, openHelp }), [tabs, tab, openHelp]);

  // Browser → RawBoy: one photo; Browser → Auto: the chosen photos join Auto's batch.
  const browserEdit = (file: File, sidecar: EditsSidecar | null) => {
    if (pro.busy) return browser.showMessage(`${tabs.pro} is busy; try again when it has finished`);
    void pro.open(file, undefined, sidecar);
    setTab('pro');
  };
  const browserToAuto = (files: File[], sidecars: (EditsSidecar | null)[], mode: ImportMode) => {
    const note = auto.state.message;
    const added = auto.add(files, sidecars, mode, mode === 'plain');
    const skipped = files.length - added;
    // Auto's own note (such as JPEGs being lower quality than raws) wins over the count.
    if (auto.state.message === note) {
      auto.showMessage(added === 0
        ? 'Already in Auto'
        : `Added ${added} photo${added === 1 ? '' : 's'} to Auto${skipped ? ` (${skipped} already there)` : ''}`);
    }
    setTab('auto');
  };

  // Auto's detail view hands a photo to the RawBoy tab with its current look as the starting edits.
  const editInRawBoy = (id: string) => {
    if (pro.busy) return auto.showMessage(`${tabs.pro} is busy; try again when it has finished`);
    const handoff = auto.editInRawBoy(id);
    if (!handoff) return;
    proFromAuto = { id, file: handoff.file };
    void pro.open(handoff.file, handoff.params);
    setTab('pro');
  };

  // And back: the RawBoy tab's edits develop the photo in Auto (the one it came from, else it joins the batch).
  const fromAuto = proFromAuto != null && pro.file === proFromAuto.file;
  const sendToAuto = () => {
    const file = pro.file;
    if (!file || pro.busy) return;
    void pro.flushSidecar();
    if (!auto.receiveEdits(file, proState.params, fromAuto ? proFromAuto!.id : null)) {
      return pro.showMessage('Auto is exporting; try again when it has finished');
    }
    setTab('auto');
  };

  return (
    <AppNavContext.Provider value={nav}>
      <div className="app">
        {desktop?.shell({ stores, tab, setTab, openHelp: nav.openHelp, openHotkeys, showMessage: (text) => storeOf(tab).showMessage(text), sendToAuto })}
        <main>
          <section className={tab === 'pro' ? 'page' : 'page hidden'}>
            <ProApp store={pro} backToAuto={fromAuto} onSendToAuto={sendToAuto} desktop={desktop != null} filmstrip={desktop?.filmstrip(pro)} picked={desktop?.picked(pro)} />
          </section>
          <section className={tab === 'auto' ? 'page' : 'page hidden'}>
            <AutoApp store={auto} onEditInRawBoy={editInRawBoy} desktop={desktop?.auto} />
          </section>
          <section className={tab === 'browser' ? 'page' : 'page hidden'}>
            {desktop
              ? desktop.browse({ isShown: tab === 'browser', isActive: tab === 'browser' && !showHelp && !showLicenses })
              : <BrowserApp store={browser} active={tab === 'browser' && !showHelp && !showLicenses} autoImportMode={autoState.importMode} onEditInRawBoy={browserEdit} onSendToAuto={browserToAuto} />}
          </section>
          {desktop && packOpened.current && <section className={tab === 'pack' ? 'page' : 'page hidden'}>{desktop.pack}</section>}
        </main>
        {message && <Toast message={message} onDismiss={() => storeOf(tab).consumeMessage()} />}
        <SaveToPhotosSheet />
        {!desktop && <UpdateBanner />}
        {showLicenses && <LicensesDialog onDismiss={() => setShowLicenses(false)} />}
        {showHotkeys && <HotkeysDialog onDismiss={closeHotkeys} />}
        {showHelp && help && (
          <HelpDialog
            title={help.title}
            sections={tab === 'pro' ? [...hotkeys.help(SCOPES.map((s) => s.scope)), ...help.sections] : help.sections}
            onDismiss={closeHelp}
            onChangeKeys={tab === 'pro' && HAS_KEYBOARD ? openHotkeys : undefined}
            about={
              <>
                <span>
                  {versionLabel()}
                  <br />
                  Decoder: {engine}
                </span>
                <button
                  type="button"
                  className="text"
                  onClick={() => {
                    setShowHelp(false);
                    setShowLicenses(true);
                  }}
                >
                  Licences
                </button>
                <a className="text" href="about.html" target="_blank" rel="noopener">About</a>
                <a className="text" href="privacy.html" target="_blank" rel="noopener">Privacy</a>
                <a className="text" href="https://ko-fi.com/U7U011XOE" target="_blank" rel="noopener">Support me on Ko-fi</a>
              </>
            }
          />
        )}
        {dragging && (
          <div className="drop-hint">
            {{ pro: 'Drop a RAW file to open it', auto: 'Drop RAW files to add them', browser: 'Drop a folder or photos to browse them', pack: 'Drop raws or folders to pack them' }[tab]}
          </div>
        )}
      </div>
    </AppNavContext.Provider>
  );
}

/**
 * The message toast: at the window's foot, or, with a photo on screen, at the top of the photo. On phones the controls
 * sit under the photo, where a toast at the foot covered the sliders (Auto's "… applied to all photos" over Warmth).
 */
function Toast({ message, onDismiss }: { message: string; onDismiss: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  // After every render: App renders on each store change, so opening or closing a photo moves a toast already shown.
  useLayoutEffect(() => {
    const place = () => {
      const el = ref.current;
      if (!el) return;
      const r = document.querySelector('.page:not(.hidden) .preview')?.getBoundingClientRect();
      if (r && r.width > 0 && r.height > 0) {
        Object.assign(el.style, { left: `${r.left + r.width / 2}px`, top: `${r.top + 12}px`, bottom: 'auto', maxWidth: `${r.width - 24}px` });
      } else {
        el.removeAttribute('style');
      }
    };
    place();
    window.addEventListener('resize', place);
    return () => window.removeEventListener('resize', place);
  });
  return (
    <div className="toast" role="status" ref={ref} onClick={onDismiss}>
      {message}
    </div>
  );
}
