import type { MenuChanges, MenuEntry } from '@rawboy/viewer/host';
import type { AppModel } from '@rawboy/viewer/ui';
import type { AppControls } from '../App';
import { isImmersive } from './browse';
import type { ProBatchExport } from './ProBatchExport';
import type { PackerStore } from '../packer/PackerStore';
import { shortcutKey } from '../ui/common/shortcutKey';
import type { TabId } from '../ui/common/tabs';

/** The page, with what only the app has. */
export interface DesktopControls extends AppControls {
  packer: PackerStore;
  /** The export of the photos picked in Pro's strip. */
  batch: ProBatchExport;
  /** Browse mode, RawBoy Viewer. */
  browse: AppModel;
}

/** What a line of the menu does, and whether it can now. */
interface Command {
  id: string;
  label: string;
  /** "Ctrl+Shift+Z": shown in the menu. Without [run], the page itself handles them. */
  keys?: string;
  /** Without it, choosing the line presses [keys] on the page. */
  run?: () => void;
  enabled?: (app: DesktopControls) => boolean;
  checked?: (app: DesktopControls) => boolean;
}

type Entry = Command | 'separator';
export interface Menu {
  label: string;
  items: Entry[];
}

export interface CommandActions {
  open(): void;
  openFolder(): void;
  showInExplorer(): void;
  packRaws(): void;
  settings(): void;
  export(): void;
  sendToAuto(): void;
  goTo(tab: TabId): void;
  reset(): void;
  autoDev(): void;
  /** Presses a button of the page's tool bar, by its `data-command`. */
  press(button: string): void;
  rotate(quarterTurns: number): void;
  flip(vertical: boolean): void;
  fullScreen(): void;
  immersive(): void;
  openTheOtherWay(): void;
  help(): void;
  checkForUpdates(): void;
  crashReport(): void;
}

const pro = (a: DesktopControls) => a.stores.pro;
/** RawBoy shows a photo that can be worked on. */
const editing = (a: DesktopControls) => a.tab === 'pro' && pro(a).hasImage && !pro(a).busy;
const autoPhoto = (a: DesktopControls) => (a.tab === 'auto' && a.stores.auto.state.export == null ? a.stores.auto.state.selected : null);
/** Auto's grid shows, with photos that can be changed. */
const batchInGrid = (a: DesktopControls) => {
  const { selected, photos, export: running } = a.stores.auto.state;
  return a.tab === 'auto' && selected == null && photos.length > 0 && running == null;
};
const developing = (a: DesktopControls) => editing(a) || autoPhoto(a) != null;
const browsing = (a: DesktopControls) => a.tab === 'browser' && a.browse.browser.folder != null;
/** Photos are selected in Browse, or one is open there. */
const browsed = (a: DesktopControls) => browsing(a) && a.browse.actions.targets.photos.length > 0;

function canOpen(a: DesktopControls): boolean {
  if (a.tab === 'browser' || a.tab === 'pack') return true;
  return a.tab === 'auto' ? a.stores.auto.state.export == null : !pro(a).busy;
}

/** The menu bar and its keys, in one place. A key that only this table knows has a [Command.run]. */
export function menus(on: CommandActions, version: string): Menu[] {
  return [
    {
      label: '&File',
      items: [
        { id: 'open', label: '&Open…', keys: 'Ctrl+O', run: on.open, enabled: canOpen },
        { id: 'openFolder', label: 'Open &Folder…', keys: 'Ctrl+Shift+O', run: on.openFolder },
        { id: 'showInExplorer', label: 'Show in E&xplorer', keys: 'Ctrl+R', run: on.showInExplorer, enabled: browsing },
        { id: 'newFolder', label: '&New Folder…', keys: 'Ctrl+Shift+N', enabled: browsing },
        { id: 'rename', label: '&Rename…', keys: 'F2', enabled: browsing },
        'separator',
        { id: 'export', label: '&Export…', keys: 'Ctrl+E', run: on.export, enabled: canExport },
        { id: 'collage', label: 'Co&llage…', keys: 'Ctrl+Shift+K', enabled: browsed },
        { id: 'editInPro', label: 'Edit &in Pro', keys: 'Ctrl+Enter', enabled: (a) => browsed(a) || (a.tab === 'auto' && a.stores.auto.state.export == null && a.stores.auto.state.photos.length > 0) },
        { id: 'sendToAuto', label: 'Send to &Auto', keys: 'Ctrl+Shift+A', run: on.sendToAuto, enabled: (a) => editing(a) || browsed(a) },
        'separator',
        { id: 'packRaws', label: '&Pack Raws…', keys: 'Ctrl+Shift+P', run: on.packRaws },
        'separator',
        { id: 'settings', label: '&Settings…', keys: 'Ctrl+,', run: on.settings },
      ],
    },
    {
      label: '&Edit',
      items: [
        { id: 'undo', label: '&Undo', keys: 'Ctrl+Z', enabled: (a) => canUndo(a, false) },
        { id: 'redo', label: '&Redo', keys: 'Ctrl+Shift+Z', enabled: (a) => canUndo(a, true) },
        'separator',
        { id: 'copyEdits', label: '&Copy Edits', keys: 'Ctrl+C', enabled: developing },
        { id: 'pasteEdits', label: '&Paste Edits', keys: 'Ctrl+V', enabled: developing },
        { id: 'copyPrevious', label: 'Copy Pre&vious Photo’s Edits', keys: 'Shift+C', enabled: (a) => (a.tab === 'pro' ? editing(a) && pro(a).state.previousFileName != null : developing(a)) },
        { id: 'selectAll', label: 'Select &All Photos', keys: 'Ctrl+A', enabled: (a) => a.tab !== 'pack' || a.packer.getState().items.length > 0 },
        'separator',
        { id: 'autoDev', label: 'Auto &Dev', run: on.autoDev, enabled: editing },
        { id: 'reset', label: 'Re&set All', run: on.reset, enabled: editing },
        'separator',
        { id: 'resetPhotos', label: 'Reset All P&hotos…', run: () => on.press('resetAll'), enabled: batchInGrid },
        { id: 'clearBatch', label: 'Clear &Batch…', run: () => on.press('clearBatch'), enabled: batchInGrid },
      ],
    },
    {
      label: '&Photo',
      items: [
        { id: 'crop', label: '&Crop && Rotate', keys: 'C', enabled: developing },
        { id: 'masks', label: '&Masks', run: () => on.press('masks'), enabled: editing },
        { id: 'heal', label: '&Healing Brush', run: () => on.press('heal'), enabled: editing },
        { id: 'leaks', label: 'Light &Leaks', run: () => on.press('leaks'), enabled: editing },
        { id: 'effects', label: 'Light &Effects', run: () => on.press('effects'), enabled: editing },
        { id: 'flares', label: 'Le&ns Flares', run: () => on.press('flares'), enabled: editing },
        { id: 'presets', label: '&Presets', run: () => on.press('presets'), enabled: (a) => a.tab === 'pro' && !pro(a).busy },
        'separator',
        { id: 'rotateLeft', label: 'Rotate Le&ft', keys: 'Ctrl+[', run: () => on.rotate(-1), enabled: (a) => editing(a) || browsed(a) },
        { id: 'rotateRight', label: 'Rotate &Right', keys: 'Ctrl+]', run: () => on.rotate(1), enabled: (a) => editing(a) || browsed(a) },
        { id: 'flipHorizontal', label: 'Flip H&orizontal', run: () => on.flip(false), enabled: editing },
        { id: 'flipVertical', label: 'Flip &Vertical', run: () => on.flip(true), enabled: editing },
      ],
    },
    {
      label: '&View',
      items: [
        { id: 'zoom', label: '&100% or Whole Photo', keys: 'Z', enabled: editing },
        { id: 'compare', label: '&Compare with As Shot', keys: '\\', enabled: editing },
        { id: 'split', label: '&Before/After Slider', keys: 'Y', enabled: editing },
        { id: 'frame', label: 'Frame C&olour', keys: 'D', enabled: editing },
        { id: 'photoOnly', label: '&Photo Only', keys: 'F', enabled: editing },
        'separator',
        { id: 'fullScreen', label: '&Full Screen', keys: 'F11', run: on.fullScreen },
      ],
    },
    {
      label: '&Mode',
      items: [...(['pro', 'auto', 'browser', 'pack'] as const).map((tab, i) => ({
        id: tab,
        label: {
          pro: '&Pro: One Photo', auto: '&Auto: a Batch Developed Automatically', browser: '&Browse: Folders, Ratings and Culling', pack: 'Pac&k: Raws as Smaller DNGs',
        }[tab],
        keys: `Ctrl+${i + 1}`,
        run: () => on.goTo(tab),
        checked: (a: DesktopControls) => a.tab === tab,
      })),
      'separator',
      { id: 'immersive', label: '&Full-Screen Viewer in Browse', run: on.immersive, checked: (a) => isImmersive(a.browse) },
      { id: 'otherWay', label: 'Open Photo the &Other Way', keys: 'Ctrl+Alt+Enter', run: on.openTheOtherWay, enabled: (a) => browsing(a) && !a.browse.viewer.isOpen && !a.browse.compare.isOpen },
      ],
    },
    {
      label: '&Help',
      items: [
        { id: 'help', label: '&Help and Shortcuts', keys: 'F1', run: on.help },
        { id: 'updates', label: 'Check for &Updates…', run: on.checkForUpdates },
        { id: 'crashReport', label: '&Crash Report…', run: on.crashReport },
        'separator',
        { id: 'version', label: version.replaceAll('&', '&&'), run: () => {}, enabled: () => false },
      ],
    },
  ];
}

function canExport(a: DesktopControls): boolean {
  if (a.tab === 'pro') return editing(a) && !a.batch.exporting;
  if (a.tab === 'browser') return a.browse.actions.canExport;
  const { export: running, photos } = a.stores.auto.state;
  return a.tab === 'auto' && running == null && photos.some((p) => p.analysis);
}

function canUndo(a: DesktopControls, redo: boolean): boolean {
  if (a.tab === 'browser') return !redo && a.browse.culling.canUndo;
  if (a.tab === 'pro') return editing(a) && (redo ? pro(a).state.canRedo : pro(a).state.canUndo);
  const id = autoPhoto(a);
  return id != null && (redo ? a.stores.auto.canRedo(id) : a.stores.auto.canUndo(id));
}

const commandsIn = (all: Menu[]) => all.flatMap((m) => m.items).filter((i): i is Command => i !== 'separator');

/** The menu bar as the shell takes it. */
export function menuBar(all: Menu[], app: DesktopControls): MenuEntry[] {
  const now = statesOf(all, app);
  return all.map(({ label, items }) => ({
    label,
    items: items.map((i) => (i === 'separator' ? { separator: true } : { id: i.id, label: i.label, ...(i.keys && { keys: i.keys }), ...now[i.id] })),
  }));
}

/** Every command's state. */
export function statesOf(all: Menu[], app: DesktopControls): MenuChanges {
  return Object.fromEntries(commandsIn(all).map((c) => [c.id, {
    enabled: c.enabled?.(app) ?? true,
    ...(c.checked && { checked: c.checked(app) }),
  }]));
}

/** What differs in [now], to send only that. */
export function changesBetween(before: MenuChanges, now: MenuChanges): MenuChanges {
  return Object.fromEntries(Object.entries(now).filter(([id, s]) => before[id]?.enabled !== s.enabled || before[id]?.checked !== s.checked));
}

export const commandOf = (all: Menu[], id: string) => commandsIn(all).find((c) => c.id === id);

/** The command whose keys [e] is, among those the page doesn't handle itself. */
export function commandFor(all: Menu[], e: KeyboardEvent): Command | undefined {
  const pressed = [e.ctrlKey && 'Ctrl', e.shiftKey && 'Shift', e.altKey && 'Alt', shortcutKey(e).toUpperCase()].filter(Boolean).join('+');
  // Help also has the website's Ctrl+/, which App handles.
  return commandsIn(all).find((c) => c.run && c.keys?.toUpperCase() === pressed.toUpperCase());
}

/** The key event that [keys] ("Ctrl+Shift+Z") stand for. */
export function keyEventOf(keys: string): KeyboardEventInit {
  const parts = keys.split('+');
  const key = parts.pop()!;
  return {
    key: key.length === 1 && !parts.includes('Shift') ? key.toLowerCase() : key,
    code: /^[A-Z]$/.test(key) ? `Key${key}` : key === '\\' ? 'Backslash' : key,
    ctrlKey: parts.includes('Ctrl'), shiftKey: parts.includes('Shift'), altKey: parts.includes('Alt'),
    bubbles: true, cancelable: true,
  };
}
