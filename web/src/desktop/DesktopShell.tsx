import { check } from '@tauri-apps/plugin-updater';
import { useCallback, useEffect, useRef, useState } from 'react';
import type { MenuChanges, QuitQuestion, ShellHost } from '@rawboy/viewer/host';
import type { DesktopParts } from '../App';
import { LutRepository } from '../engine/lut/LutRepository';
import type { PackerStore } from '../packer/PackerStore';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import type { TabNames } from '../ui/common/AppNav';
import { openPhotos } from '../ui/browser/BrowserApp';
import { PHOTO_ACCEPT, pickFiles } from '../ui/common/files';
import { versionLabel } from '../ui/common/version';
import { changesBetween, commandFor, commandOf, keyEventOf, menuBar, menus, statesOf, type CommandActions, type DesktopControls, type Menu } from './commands';
import { helpOf } from './help';
import { openActions, type OpenAction } from './openRequest';
import { rawsIn } from './packFiles';
import { PackTab } from './PackTab';
import { quitQuestion } from './quitWork';
import { SettingsDialog } from './SettingsDialog';
import { UpdateOffer, Updates } from './Updates';

/** WebView2's own keys that would leave the page (its edits are only in memory), print it or search in it. */
const BROWSER_KEYS = /^(F3|F5|F7|(Ctrl\+)(Shift\+)?[FGPR])$/;

const SITE = 'https://app.rawboy.link/';

const dialogOpen = () => document.querySelector('.dialog, [role="dialog"], [aria-modal="true"], dialog[open]') != null;

const isTextEntry = (e: Element | null) =>
  e instanceof HTMLTextAreaElement || (e instanceof HTMLInputElement && !['range', 'checkbox', 'radio', 'button'].includes(e.type));

const TABS: TabNames = { pro: 'Pro', auto: 'Auto', browser: 'Browse', pack: 'Pack' };

/** The page as the Windows app shows it. */
export function desktopParts(shell: ShellHost, platform: DesktopPlatform, packer: PackerStore): DesktopParts {
  let controls: DesktopControls; // the page's, as last drawn
  const settings = { open: () => {} };
  const updates = new Updates(check, () => whatWouldBeLost(controls));
  const all = menus(actionsOf(shell, updates, settings, () => controls), versionLabel());
  return {
    tabs: TABS,
    shell(page) {
      controls = { ...page, packer };
      return <DesktopShell shell={shell} platform={platform} updates={updates} settings={settings} all={all} app={controls} />;
    },
    pack: <PackTab store={packer} shell={shell} platform={platform} />,
    help: (tab) => helpOf(tab, all),
  };
}

/**
 * What the Windows app adds to the page: the menu bar with its keys, files opened from outside, the question before
 * quitting, progress on the taskbar button, the last folder in Browse, settings, updates.
 */
function DesktopShell({ shell, platform, updates, settings, all, app }: {
  shell: ShellHost;
  platform: DesktopPlatform;
  updates: Updates;
  /** [open] is set here, for the menu. */
  settings: { open: () => void };
  all: Menu[];
  app: DesktopControls;
}) {
  const latest = useRef(app);
  latest.current = app;
  const [showSettings, setShowSettings] = useState(false);
  useEffect(() => void (settings.open = () => setShowSettings(true)), [settings]);
  const closeSettings = useCallback(() => setShowSettings(false), []);
  useEffect(() => void updates.look(), [updates]);

  // The folder of last time, once Browse is opened; not when it is opened for another folder.
  const folderChosen = useRef(false);
  useEffect(() => {
    if (app.tab !== 'browser' || folderChosen.current) return;
    folderChosen.current = true;
    const { browser } = latest.current.stores;
    if (!browser.state.folder && browser.state.lastFolder) void browser.reopenLastFolder();
  }, [app.tab]);

  const refreshMenu = useRef(() => {});
  useEffect(() => {
    let sent: MenuChanges = statesOf(all, latest.current);
    const choose = (id: string) => {
      const command = commandOf(all, id);
      if (!command || dialogOpen() || !(command.enabled?.(latest.current) ?? true)) return;
      if (command.run) command.run();
      else if ((id === 'undo' || id === 'redo') && isTextEntry(document.activeElement)) document.execCommand(id);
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
    const { stores: { pro, auto }, packer } = latest.current;
    const stops = [pro.subscribe(refresh), auto.subscribe(refresh), packer.subscribe(refresh)];
    return () => stops.forEach((stop) => stop());
  }, [all, shell]);
  // The tab is not in a store.
  useEffect(() => refreshMenu.current(), [app.tab]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const pressed = `${e.ctrlKey ? 'Ctrl+' : ''}${e.shiftKey ? 'Shift+' : ''}${e.code.replace(/^Key/, '')}`;
      if (BROWSER_KEYS.test(pressed) && !e.altKey && !import.meta.env.DEV) e.preventDefault();
      const command = commandFor(all, e);
      if (!command) return;
      e.preventDefault();
      if (!e.repeat && !dialogOpen() && (command.enabled?.(latest.current) ?? true)) command.run!();
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, [all]);

  // One at a time, each in the tab the one before it left open.
  useEffect(() => {
    let queue: Promise<unknown> = Promise.resolve();
    return shell.onOpenPaths((paths, options) => {
      queue = queue.then(async () => {
        try {
          for (const action of await openActions(platform.files, latest.current.tab, paths, options)) {
            if (action.kind === 'browser') folderChosen.current = true;
            await perform(action, platform, latest.current);
          }
        } catch (e) {
          latest.current.showMessage(`Couldn't open it: ${e instanceof Error ? e.message : String(e)}`);
        }
      });
    });
  }, [shell, platform]);

  useEffect(() => shell.confirmQuit(() => whatWouldBeLost(latest.current)), [shell]);

  // Auto's exports: how far on the taskbar button, and a notification when they end behind another window.
  useEffect(() => {
    const { auto } = latest.current.stores;
    let shown: number | null = null;
    let total = 0;
    const stop = auto.subscribe(() => {
      const { export: batch, message } = auto.state;
      const percent = batch && Math.round(((batch.done + batch.current) / batch.total) * 100);
      if (percent === shown) return;
      const finished = shown != null && percent == null;
      shown = percent;
      if (batch) total = batch.total;
      void shell.setProgress(percent == null ? null : percent / 100);
      if (finished && total > 1 && !document.hasFocus()) void shell.notify('RawBoy Auto: export finished', message ?? '');
    });
    return () => void stop();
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
      {showSettings && <SettingsDialog onDismiss={closeSettings} />}
    </>
  );
}

/** Writes what is waiting to be written, then says what quitting would still cut short. */
async function whatWouldBeLost({ stores: { pro, auto, browser }, packer }: DesktopControls): Promise<QuitQuestion | null> {
  await Promise.all([pro.flushSidecar(), auto.flushSidecars(), browser.flushWrites()]);
  return quitQuestion({
    proExporting: pro.state.exporting,
    proAutoRunning: pro.state.autoRunning,
    unsavedEditsOf: pro.hasUnsavedEdits ? pro.state.fileName : null,
    autoExporting: auto.state.export != null,
    autoPhotosInProgress: auto.state.photos.filter((p) => p.status === 'queued' || p.status === 'analyzing' || p.status === 'exporting').length,
    packerRunning: packer.getState().running,
  });
}

async function perform(action: OpenAction, platform: DesktopPlatform, app: DesktopControls) {
  const { pro, auto, browser } = app.stores;
  switch (action.kind) {
    case 'luts':
      LutRepository.addFiles(await Promise.all(action.paths.map((p) => platform.file(p))));
      app.showMessage(`Added ${action.paths.length} LUT${action.paths.length === 1 ? '' : 's'} to Your LUTs`);
      break;
    case 'pro':
      if (pro.busy) return app.showMessage('RawBoy is busy; try again when it has finished');
      app.setTab('pro');
      await pro.open(await platform.file(action.path));
      break;
    case 'auto':
      app.setTab('auto');
      auto.add(await Promise.all(action.paths.map((p) => platform.file(p))), [], action.mode);
      break;
    case 'browser':
      app.setTab('browser');
      await browser.openFolder(platform.folder(action.folder));
      break;
    case 'pack': {
      app.setTab('pack');
      const { files, skipped, onlineOnly } = await rawsIn(platform.files, action.paths);
      app.packer.add(files);
      if (!files.length && (skipped || onlineOnly)) app.showMessage(onlineOnly ? 'Those files are only in the cloud' : 'No raws there to pack');
      break;
    }
  }
}

function actionsOf(shell: ShellHost, updates: Updates, settings: { open: () => void }, app: () => DesktopControls): CommandActions {
  const press = (button: string) =>
    document.querySelector<HTMLElement>(`.page:not(.hidden) [data-command="${button}"]:not(:disabled)`)?.click();
  const openFolder = () => {
    app().setTab('browser');
    void openPhotos(app().stores.browser);
  };
  return {
    press,
    openFolder,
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
    export: () => press('export'),
    sendToAuto: () => app().sendToAuto(),
    goTo: (tab) => app().setTab(tab),
    reset: () => app().stores.pro.reset(),
    autoDev: () => void app().stores.pro.applyAuto(),
    rotate: (turns) => app().stores.pro.rotate(turns),
    flip: (vertical) => void app().stores.pro.flip(vertical),
    async fullScreen() {
      if (await shell.windows.isFullScreen()) await shell.windows.leaveFullScreen();
      else await shell.windows.enterFullScreen();
    },
    help: () => app().openHelp(),
    checkForUpdates: () => void updates.look(true),
  };
}
