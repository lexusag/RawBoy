import { check } from '@tauri-apps/plugin-updater';
import { useEffect, useMemo, useRef } from 'react';
import type { MenuChanges, QuitQuestion, ShellHost } from '@rawboy/viewer/host';
import type { AppControls } from '../App';
import { LutRepository } from '../engine/lut/LutRepository';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import { openPhotos } from '../ui/browser/BrowserApp';
import { PHOTO_ACCEPT, pickFiles } from '../ui/common/files';
import { versionLabel } from '../ui/common/version';
import { changesBetween, commandFor, commandOf, keyEventOf, menuBar, menus, statesOf, type CommandActions } from './commands';
import { openActions, type OpenAction } from './openRequest';
import { quitQuestion } from './quitWork';
import { UpdateOffer, Updates } from './Updates';

/** WebView2's own keys that would leave the page (its edits are only in memory), print it or search in it. */
const BROWSER_KEYS = /^(F3|F5|F7|(Ctrl\+)(Shift\+)?[FGPR])$/;

const SITE = 'https://app.rawboy.link/';

const dialogOpen = () => document.querySelector('.dialog, [role="dialog"], [aria-modal="true"], dialog[open]') != null;

const isTextEntry = (e: Element | null) =>
  e instanceof HTMLTextAreaElement || (e instanceof HTMLInputElement && !['range', 'checkbox', 'radio', 'button'].includes(e.type));

/**
 * What the Windows app adds to the page: the menu bar with its keys, files opened from outside, the question before
 * quitting, progress on the taskbar button, updates.
 */
export function DesktopShell({ shell, platform, app }: { shell: ShellHost; platform: DesktopPlatform; app: AppControls }) {
  const latest = useRef(app);
  latest.current = app;
  const updates = useMemo(() => new Updates(check, () => whatWouldBeLost(latest.current)), []);
  const all = useMemo(() => menus(actionsOf(shell, updates, () => latest.current), versionLabel()), [shell, updates]);
  useEffect(() => void updates.look(), [updates]);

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
    const { pro, auto } = latest.current.stores;
    const stops = [pro.subscribe(refresh), auto.subscribe(refresh)];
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
        const { tab, stores } = latest.current;
        try {
          for (const action of await openActions(platform.files, tab, paths, options)) await perform(action, platform, latest.current);
        } catch (e) {
          stores[tab].showMessage(`Couldn't open it: ${e instanceof Error ? e.message : String(e)}`);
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

  return <UpdateOffer updates={updates} />;
}

/** Writes what is waiting to be written, then says what quitting would still cut short. */
async function whatWouldBeLost({ stores: { pro, auto, browser } }: AppControls): Promise<QuitQuestion | null> {
  await Promise.all([pro.flushSidecar(), auto.flushSidecars(), browser.flushWrites()]);
  return quitQuestion({
    proExporting: pro.state.exporting,
    proAutoRunning: pro.state.autoRunning,
    unsavedEditsOf: pro.hasUnsavedEdits ? pro.state.fileName : null,
    autoExporting: auto.state.export != null,
    autoPhotosInProgress: auto.state.photos.filter((p) => p.status === 'queued' || p.status === 'analyzing' || p.status === 'exporting').length,
  });
}

async function perform(action: OpenAction, platform: DesktopPlatform, app: AppControls) {
  const { pro, auto, browser } = app.stores;
  switch (action.kind) {
    case 'luts':
      LutRepository.addFiles(await Promise.all(action.paths.map((p) => platform.file(p))));
      app.stores[app.tab].showMessage(`Added ${action.paths.length} LUT${action.paths.length === 1 ? '' : 's'} to Your LUTs`);
      break;
    case 'pro':
      if (pro.busy) return app.stores[app.tab].showMessage('RawBoy is busy; try again when it has finished');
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
  }
}

function actionsOf(shell: ShellHost, updates: Updates, app: () => AppControls): CommandActions {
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
      const files = await pickFiles(tab === 'auto', PHOTO_ACCEPT);
      if (!files.length) return;
      if (tab === 'auto') auto.add(files);
      else void pro.open(files[0]);
    },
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
