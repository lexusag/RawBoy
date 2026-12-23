import { check } from '@tauri-apps/plugin-updater';
import { useCallback, useEffect, useRef, useState } from 'react';
import { CrashReport } from '@rawboy/viewer/ui';
import type { CrashReports, MenuChanges, QuitQuestion, ShellHost } from '@rawboy/viewer/host';
import type { DesktopParts } from '../App';
import { LutRepository } from '../engine/lut/LutRepository';
import { runProgress, type PackerStore } from '../packer/PackerStore';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import { PathFile } from '../platform/PathFile';
import type { ProStore } from '../ui/pro/ProStore';
import type { TabNames } from '../ui/common/AppNav';
import type { TabId } from '../ui/common/tabs';
import { jxlViewImageOf, thumbnailOf, viewImageOf } from '../ui/browser/Previews';
import { PHOTO_ACCEPT, pickFiles } from '../ui/common/files';
import { shortcutKey } from '../ui/common/shortcutKey';
import { isPressedSlider } from '../ui/common/sliderFocus';
import { versionLabel } from '../ui/common/version';
import { changesBetween, commandFor, commandOf, keyEventOf, menuBar, menus, statesOf, type CommandActions, type DesktopControls, type Menu } from './commands';
import { Filmstrip } from './Filmstrip';
import { BrowsePage, browseModel, toggleImmersive } from './browse';
import { FilmstripBar } from './FilmstripBar';
import { onGraphicsStopped } from './graphics';
import { browseHelp, helpOf } from './help';
import { openActions, photosIn, type OpenAction } from './openRequest';
import { rawsIn } from './packFiles';
import { PackTab } from './PackTab';
import { ProBatchExport } from './ProBatchExport';
import { quitQuestion } from './quitWork';
import { SettingsDialog } from './SettingsDialog';
import { UpdateOffer, Updates } from './Updates';

/** WebView2's own keys that would leave the page (its edits are only in memory), print it or search in it. */
const BROWSER_KEYS = /^(F3|F5|F7|(Ctrl\+)(Shift\+)?[FGPR])$/;

const SITE = 'https://app.rawboy.link/';

const dialogOpen = () => document.querySelector('.dialog, [role="dialog"], [aria-modal="true"], dialog[open]') != null;

const isTextEntry = (e: Element | null) =>
  e instanceof HTMLTextAreaElement || (e instanceof HTMLInputElement && !['range', 'checkbox', 'radio', 'button'].includes(e.type));

/** Whether ← and → are for what has the focus: text, or a control reached with Tab. */
const takesArrows = (target: EventTarget | null) => target instanceof Element && !isPressedSlider(target)
  && target.closest('textarea, select, input:not([type=checkbox], [type=button]), [role=slider], [role=radiogroup]') != null;

/** Long side of the filmstrip's thumbnails, enough for its largest interface size. */
const STRIP_THUMBNAIL = 240;
const stripThumbnail = async (photo: File) =>
  thumbnailOf((await jxlViewImageOf(photo, STRIP_THUMBNAIL)) ?? (await viewImageOf(photo)), STRIP_THUMBNAIL);

const TABS: TabNames = { pro: 'Pro', auto: 'Auto', browser: 'Browse', pack: 'Pack' };

/** The page as the Windows app shows it. */
export function desktopParts(shell: ShellHost, platform: DesktopPlatform, packer: PackerStore, crashes: CrashReports): DesktopParts {
  let controls: DesktopControls; // the page's, as last drawn
  const settings = { open: () => {} };
  const report = { open: () => {} };
  const updates = new Updates(check, async () => (await browse.saveBeforeQuit()) ?? whatWouldBeLost(controls));
  let strip: Filmstrip | undefined;
  const stripOf = (pro: ProStore) => (strip ??= new Filmstrip(pro, platform.files, stripThumbnail));
  let batch: ProBatchExport | undefined;
  const batchOf = (pro: ProStore) => (batch ??= new ProBatchExport(pro, stripOf(pro), platform));
  const addFolder = async () => {
    const folder = await platform.pickFolder('browse');
    if (folder) await perform({ kind: 'auto', ...(await photosIn(platform.files, [folder.path])) }, platform, controls);
  };
  const all = menus(actionsOf(shell, updates, settings, report, () => controls, () => void addFolder()), versionLabel());
  const browse = browseModel({
    shell, platform, crashes, version: versionLabel(), help: browseHelp(all),
    handOff: {
      isAvailable: true,
      async openInEditor(path) {
        if (controls.stores.pro.busy) throw new Error('it is busy; try again when it has finished');
        await perform({ kind: 'pro', path }, platform, controls);
      },
      async sendToAuto(paths, as) {
        if (controls.stores.auto.state.export != null) throw new Error('it is exporting; try again when it has finished');
        await perform({ kind: 'auto', ...(await photosIn(platform.files, [...paths])), mode: as, sidecarOnly: as === 'plain' }, platform, controls);
      },
      sendToPacker: (paths) => perform({ kind: 'pack', paths: [...paths] }, platform, controls),
    },
  });
  return {
    tabs: TABS,
    shell(page) {
      controls = { ...page, packer, batch: batchOf(page.stores.pro), browse };
      return <DesktopShell shell={shell} platform={platform} crashes={crashes} updates={updates} settings={settings} report={report} strip={stripOf(page.stores.pro)} all={all} app={controls} />;
    },
    pack: <PackTab store={packer} shell={shell} platform={platform} showMessage={(text) => controls.showMessage(text)} />,
    filmstrip: (pro) => <FilmstripBar strip={stripOf(pro)} batch={batchOf(pro)} />,
    picked: batchOf,
    auto: { addFolder: () => void addFolder() },
    browse: (state) => <BrowsePage browse={browse} {...state} />,
    openBrowseHelp: () => browse.showHelp(),
    help: (tab) => helpOf(tab, all),
  };
}

/**
 * What the Windows app adds to the page: the menu bar with its keys, files opened from outside, the question before
 * quitting, progress on the taskbar button, edits saved beside every photo, settings, updates.
 */
function DesktopShell({ shell, platform, crashes, updates, settings, report, strip, all, app }: {
  shell: ShellHost;
  platform: DesktopPlatform;
  crashes: CrashReports;
  updates: Updates;
  /** [open] of these is set here, for the menu. */
  settings: { open: () => void };
  report: { open: () => void };
  strip: Filmstrip;
  all: Menu[];
  app: DesktopControls;
}) {
  const latest = useRef(app);
  latest.current = app;
  const [showSettings, setShowSettings] = useState(false);
  useEffect(() => void (settings.open = () => setShowSettings(true)), [settings]);
  const closeSettings = useCallback(() => setShowSettings(false), []);
  const [showReport, setShowReport] = useState(false);
  useEffect(() => void (report.open = () => setShowReport(true)), [report]);
  useEffect(() => void updates.look(), [updates]);

  const refreshMenu = useRef(() => {});
  useEffect(() => {
    let sent: MenuChanges = statesOf(all, latest.current);
    const choose = (id: string) => {
      const command = commandOf(all, id);
      if (!command || dialogOpen() || !(command.enabled?.(latest.current) ?? true)) return;
      if (command.run) command.run();
      else if ((id === 'undo' || id === 'redo' || id === 'selectAll') && isTextEntry(document.activeElement)) document.execCommand(id);
      else if (command.keys) document.body.dispatchEvent(new KeyboardEvent('keydown', keyEventOf(command.keys)));
    };
    const refresh = () => {
      const now = statesOf(all, latest.current);
      const changes = changesBetween(sent, now);
      sent = now;
      if (Object.keys(changes).length) void shell.updateMenu(changes);
    };
    void shell.setMenu(menuBar(all, latest.current), choose).then(refresh);
    refreshMenu.current = refresh;
    const { stores: { pro, auto }, packer, batch, browse } = latest.current;
    const stops = [
      ...[batch, pro, auto, packer].map((store) => store.subscribe(refresh)),
      ...[browse, browse.browser, browse.culling, browse.viewer, browse.compare].map((model) => model.subscribe(refresh)),
      browse.hosts.settings.onChange(refresh),
    ];
    return () => stops.forEach((stop) => stop());
  }, [all, shell]);
  // The tab is not in a store.
  useEffect(() => refreshMenu.current(), [app.tab]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const pressed = `${e.ctrlKey ? 'Ctrl+' : ''}${e.shiftKey ? 'Shift+' : ''}${e.code.replace(/^Key/, '')}`;
      // In Browse, Ctrl+F searches the folder.
      const isPages = pressed === 'Ctrl+F' && latest.current.tab === 'browser';
      if (BROWSER_KEYS.test(pressed) && !e.altKey && !isPages && !import.meta.env.DEV) e.preventDefault();
      const command = commandFor(all, e);
      if (!command) return;
      e.preventDefault();
      if (!e.repeat && !dialogOpen() && (command.enabled?.(latest.current) ?? true)) command.run!();
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, [all]);

  // Pro and Auto keep every photo's edits beside it, and Pro starts none from the edits of the one before.
  useEffect(() => {
    const { pro, auto, browser } = latest.current.stores;
    pro.findSidecar = async (file) => (file instanceof PathFile ? browser.sidecarBeside(file.path) : null);
    pro.startingEdits = (file) => auto.developOf(file);
    browser.setEditsInSidecars(false); // the website's switch: it would also send every folder's photos to Auto
    auto.findSidecars = (files) => browser.sidecarsBeside(files.map((f) => (f as PathFile).path));
    const stop = strip.follow();
    const leave = () => void Promise.all([pro.flushSidecar(), auto.flushSidecars()]);
    const back = () => void strip.reload();
    window.addEventListener('blur', leave);
    window.addEventListener('focus', back);
    return () => {
      stop();
      window.removeEventListener('blur', leave);
      window.removeEventListener('focus', back);
    };
  }, [strip]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (shortcutKey(e) === 'a' && e.ctrlKey && !e.shiftKey && !e.altKey && latest.current.tab === 'pro' && !dialogOpen() && !isTextEntry(e.target as Element | null)) {
        e.preventDefault();
        strip.pickAll();
      }
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
      if (e.ctrlKey || e.shiftKey || e.altKey || e.metaKey || e.defaultPrevented || latest.current.tab !== 'pro') return;
      // The look selector turns its pages with them.
      if (dialogOpen() || takesArrows(e.target) || document.querySelector('.look-selector')) return;
      e.preventDefault();
      strip.step(e.key === 'ArrowLeft' ? -1 : 1);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [strip]);

  // One at a time.
  const opening = useRef<Promise<unknown>>(Promise.resolve());
  const open = useCallback((tab: TabId, paths: string[], options: Record<string, string[]> = {}) => {
    opening.current = opening.current.then(async () => {
      try {
        for (const action of await openActions(platform.files, tab, paths, options)) await perform(action, platform, latest.current);
      } catch (e) {
        latest.current.showMessage(`Couldn't open it: ${e instanceof Error ? e.message : String(e)}`);
      }
    });
  }, [platform]);
  // As on the Mac: whatever Explorer or a second start hands over opens in Browse. The last folder, unless there was something.
  useEffect(() => {
    const stop = shell.onOpenPaths((paths, options) => open('browser', paths, options));
    void opening.current.then(() => latest.current.browse.openLastFolderIfWanted());
    return stop;
  }, [shell, open]);
  // Drops are for the mode on screen; Browse takes its own.
  useEffect(() => {
    if (app.tab === 'browser') return;
    return shell.onFileDrag((drag) => drag.kind === 'drop' && open(app.tab, [...drag.paths]));
  }, [shell, open, app.tab]);

  useEffect(() => onGraphicsStopped(shell, (text) => latest.current.showMessage(text)), [shell]);

  useEffect(() => shell.confirmQuit(() => whatWouldBeLost(latest.current)), [shell]);

  // Batch exports and packing: how far on the taskbar button; and a notification when an export ends behind another window.
  useEffect(() => {
    const { stores: { pro, auto }, batch: picked, packer } = latest.current;
    let shown: number | null = null;
    let total = 0;
    let autos = false;
    const look = () => {
      const batch = picked.progress ?? auto.state.export;
      const pack = packer.getState();
      const fraction = batch ? (batch.done + batch.current) / batch.total : pack.running ? runProgress(pack).fraction : null;
      const percent = fraction == null ? null : Math.round(fraction * 100);
      if (percent === shown) return;
      const finished = shown != null && percent == null;
      shown = percent;
      if (percent != null) [total, autos] = [batch?.total ?? 0, !picked.progress]; // the Packer tells of its end itself
      void shell.setProgress(percent == null ? null : percent / 100);
      if (finished && total > 1 && !document.hasFocus()) void shell.notify(autos ? 'RawBoy Auto: export finished' : 'RawBoy: export finished', (autos ? auto : pro).state.message ?? '');
    };
    const stops = [auto, picked, packer].map((store) => store.subscribe(look));
    return () => stops.forEach((stop) => stop());
  }, [shell]);

  // The page's links lead to websites; the pages about RawBoy are on its own.
  useEffect(() => {
    const onClick = (e: MouseEvent) => {
      const link = e.target instanceof Element ? e.target.closest('a[target="_blank"]') : null;
      if (!link) return;
      e.preventDefault();
      void shell.openExternal(new URL(link.getAttribute('href')!, SITE).href);
    };
    document.addEventListener('click', onClick, true); // before a dialog keeps the click to itself
    return () => document.removeEventListener('click', onClick, true);
  }, [shell]);

  return (
    <>
      <UpdateOffer updates={updates} />
      <CrashReport
        crashes={crashes} appName="RawBoy Desktop" reveal={(path) => platform.files.reveal(path)}
        isOpen={showReport} onOpen={() => setShowReport(true)} onClose={() => setShowReport(false)}
      />
      {showSettings && <SettingsDialog browse={app.browse} onDismiss={closeSettings} />}
    </>
  );
}

/** Writes what is waiting to be written, then says what quitting would still cut short. */
async function whatWouldBeLost({ stores: { pro, auto, browser }, packer, batch }: DesktopControls): Promise<QuitQuestion | null> {
  await Promise.all([pro.flushSidecar(), auto.flushSidecars(), browser.flushWrites()]);
  return quitQuestion({
    proExporting: pro.state.exporting,
    proBatchLeft: batch.progress ? batch.progress.total - batch.progress.done : 0,
    proAutoRunning: pro.state.autoRunning,
    unsavedEditsOf: pro.unsavedEditsOf,
    autoExporting: auto.state.export != null,
    autoPhotosInProgress: auto.state.photos.filter((p) => p.status === 'queued' || p.status === 'analyzing' || p.status === 'exporting').length,
    packerRunning: packer.getState().running,
  });
}

async function perform(action: OpenAction, platform: DesktopPlatform, app: DesktopControls) {
  const { pro, auto } = app.stores;
  switch (action.kind) {
    case 'luts':
      LutRepository.addFiles(await Promise.all(action.paths.map((p) => platform.file(p))));
      app.showMessage(`Added ${action.paths.length} LUT${action.paths.length === 1 ? '' : 's'} to Your LUTs`);
      break;
    case 'pro':
      if (pro.busy) return app.showMessage('Pro is busy; try again when it has finished');
      app.setTab('pro');
      await pro.open(await platform.file(action.path));
      break;
    case 'auto':
      app.setTab('auto');
      auto.closeDetail(); // the grid shows that they have arrived, not the photo that was open there
      if (action.paths.length) auto.add(await Promise.all(action.paths.map((p) => platform.file(p))), [], action.mode, action.sidecarOnly);
      if (action.onlineOnly) {
        app.showMessage(`${action.onlineOnly === 1 ? '1 photo is' : `${action.onlineOnly} photos are`} only in the cloud and left out`);
      } else if (!action.paths.length) app.showMessage('No photos there');
      break;
    case 'browser':
      app.setTab('browser');
      await app.browse.open(action.path);
      break;
    case 'pack': {
      app.setTab('pack');
      const { files } = await rawsIn(platform.files, action.paths);
      app.packer.add(files);
      if (!files.length) app.showMessage('No raws there to pack');
      break;
    }
  }
}

function actionsOf(shell: ShellHost, updates: Updates, settings: { open: () => void }, report: { open: () => void }, app: () => DesktopControls, addFolder: () => void): CommandActions {
  const press = (button: string) =>
    document.querySelector<HTMLElement>(`.page:not(.hidden) [data-command="${button}"]:not(:disabled)`)?.click();
  const openFolder = () => {
    if (app().tab === 'auto') return app().stores.auto.state.export == null ? addFolder() : undefined;
    app().setTab('browser');
    void app().browse.chooseFolder();
  };
  /** What Browse's menu lines are for. */
  const targets = () => app().browse.actions.targets;
  return {
    press,
    openFolder,
    showInExplorer() {
      const { photos, folders } = targets();
      const { files } = app().browse.hosts;
      const path = photos[0]?.path ?? folders[0] ?? app().browse.browser.folder;
      if (path != null) void files.reveal(path).catch((e: Error) => app().showMessage(`Couldn't show it in Explorer: ${e.message}`));
    },
    async open() {
      const { tab, stores: { pro, auto } } = app();
      if (tab === 'browser') return openFolder();
      if (tab === 'pack') return press('add');
      const files = await pickFiles(tab === 'auto', PHOTO_ACCEPT);
      if (!files.length) return;
      if (tab === 'auto') auto.add(files);
      else void pro.open(files[0]);
    },
    packRaws: () => app().setTab('pack'),
    settings: () => settings.open(),
    export: () => (app().tab === 'browser' ? app().browse.actions.export() : press('export')),
    sendToAuto() {
      const { tab, browse, stores: { auto } } = app();
      if (tab === 'browser') void browse.actions.sendToAuto(auto.state.importMode);
      else app().sendToAuto();
    },
    goTo: (tab) => app().setTab(tab),
    reset: () => app().stores.pro.reset(),
    autoDev: () => void app().stores.pro.applyAuto(),
    rotate(turns) {
      if (app().tab === 'browser') void app().browse.culling.rotate(targets().photos.map((p) => p.id), turns > 0);
      else app().stores.pro.rotate(turns);
    },
    flip: (vertical) => void app().stores.pro.flip(vertical),
    immersive: () => toggleImmersive(app().browse),
    openTheOtherWay: () => app().browse.openTheOtherWay(),
    async fullScreen() {
      const { tab, browse } = app();
      if (tab === 'browser' && browse.canFillScreen && (browse.viewer.isOpen || browse.compare.isOpen)) return browse.setFillsScreen(!browse.fillsScreen);
      if (await shell.windows.isFullScreen()) await shell.windows.leaveFullScreen();
      else await shell.windows.enterFullScreen();
    },
    help: () => app().openHelp(),
    checkForUpdates: () => void updates.look(true),
    crashReport: () => report.open(),
  };
}
