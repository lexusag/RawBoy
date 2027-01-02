import type { HelpItem, HelpSection } from '../ui/common/HelpDialog';
import { isApple } from '../ui/common/isApple';
import { chordLabel, chordOf, eventOf, keyOf, partsOf, type Chord } from './chord';
import { COMMANDS, type HotkeyCommand, type Scope } from './commands';
import { KeyMap } from './KeyMap';

const STORAGE_KEY = 'rawboy.hotkeys';

const isTextEntry = (t: EventTarget | null) =>
  t instanceof HTMLTextAreaElement || t instanceof HTMLSelectElement || (t instanceof HTMLElement && t.isContentEditable)
  || (t instanceof HTMLInputElement && !['range', 'checkbox', 'radio', 'button'].includes(t.type));

/** What the browser or Windows does by itself with these, which is never wanted for a key that was given away. */
const isTheirs = (e: KeyboardEvent) => e.ctrlKey || e.metaKey || e.altKey || /^F\d+$/.test(e.key);

const dialogOpen = () => document.querySelector('.dialog, [role="dialog"], [aria-modal="true"], dialog[open]') != null;

/** The commands of the website, or of the Windows app, with the keys they have there. */
export function commandsFor(where: 'web' | 'win', apple = isApple): HotkeyCommand[] {
  return COMMANDS.filter((c) => !c.only || c.only === where).map((c) => {
    if (where === 'web' && c.web) return { ...c, keys: c.web };
    // Redo's second key is Windows' alone: ⌘Y is the browser's history.
    return where === 'web' && apple && c.id === 'app.redo' ? { ...c, keys: c.keys.filter((k) => k !== 'Mod+y') } : c;
  });
}

/**
 * The user's own keys. Every key passes here first: one that was given to a command is turned into the key the page's handlers know it by, or
 * runs the command if it never had one. With nothing changed, this does nothing.
 */
export class Hotkeys {
  map: KeyMap;
  /** Pro's open tool (not Presets, which has no keys), or the Look selector while it is over the photo. */
  tool: string | null = null;
  private listeners = new Set<() => void>();
  private actions: Record<string, () => void> = {};
  /** Gets the next keys instead of the page, while one is being chosen. */
  private recorder: ((e: KeyboardEvent) => void) | null = null;
  /** The events made here, which are not to be turned again. */
  private ours = new WeakSet<Event>();

  constructor(commands: readonly HotkeyCommand[]) {
    this.map = KeyMap.fromJson(commands, stored());
  }

  useCommands(commands: readonly HotkeyCommand[]) {
    this.map = KeyMap.fromJson(commands, stored());
  }

  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => void this.listeners.delete(l);
  };

  set(map: KeyMap) {
    this.map = map;
    try {
      if (Object.keys(map.changes).length) localStorage.setItem(STORAGE_KEY, map.toJson());
      else localStorage.removeItem(STORAGE_KEY);
    } catch {
      // kept until the page is closed
    }
    this.listeners.forEach((l) => l());
  }

  /** What commands without keys from the start do, by id. Returns what takes them away again. */
  setActions(actions: Record<string, () => void>): () => void {
    this.actions = { ...this.actions, ...actions };
    return () => {
      for (const id of Object.keys(actions)) if (this.actions[id] === actions[id]) delete this.actions[id];
    };
  }

  record(recorder: ((e: KeyboardEvent) => void) | null) {
    this.recorder = recorder;
  }

  /** Before anything else listens to keys on the window. */
  start() {
    window.addEventListener('keydown', this.onDown, true);
    window.addEventListener('keyup', this.onUp, true);
    window.addEventListener('storage', (e) => {
      if (e.key !== STORAGE_KEY) return;
      this.map = KeyMap.fromJson(this.map.commands, e.newValue);
      this.listeners.forEach((l) => l());
    });
  }

  /** " (B)" or " (Ctrl+Shift+Z, Ctrl+Y)" for a button's tooltip, nothing for a command without a key. */
  hint(id: string): string {
    const keys = this.map.keys(id).map((k) => chordLabel(k, isApple));
    return keys.length ? ` (${keys.join(', ')})` : '';
  }

  /** What to tell in the help, whose other lines have the keys from the start. */
  help(scopes: readonly Scope[]): HelpSection[] {
    const items = this.map.changed.filter((c) => scopes.includes(c.scope)).map((c): HelpItem => {
      const keys = this.map.keys(c.id);
      const before = c.keys.length ? ` (was ${c.keys.map((k) => chordLabel(k, isApple)).join(', ')})` : '';
      return { ...(keys.length ? { keys: [...keys] } : { how: 'No key' }), text: `${c.label}${before}` };
    });
    return items.length ? [{ title: 'Keys you have changed', items }] : [];
  }

  /** Presses [chord] on the page, which handles it by the keys from the start. True if something took it. */
  press(chord: Chord, type: 'keydown' | 'keyup' = 'keydown', target: EventTarget = document.body, repeat = false): boolean {
    const event = new KeyboardEvent(type, { ...eventOf(chord, isApple), repeat });
    this.ours.add(event);
    return !target.dispatchEvent(event);
  }

  /** Runs a command that has no keys from the start. */
  run(command: HotkeyCommand) {
    if (dialogOpen()) return;
    const action = this.actions[command.id];
    if (action) action();
    else if (command.button) document.querySelector<HTMLElement>(`.page:not(.hidden) [data-command="${command.button}"]:not(:disabled)`)?.click();
  }

  private scopes(): Scope[] {
    if (document.body.dataset.tab !== 'pro') return ['app'];
    if (this.tool == null) return ['pro', 'app'];
    if (this.tool === 'looks') return ['looks', 'pro', 'app'];
    return [this.tool as Scope, 'tools', 'pro', 'app']; // tools without keys of their own have no commands
  }

  private onDown = (e: KeyboardEvent) => {
    if (this.ours.has(e)) return;
    if (this.recorder) {
      e.preventDefault();
      e.stopImmediatePropagation();
      this.recorder(e);
      return;
    }
    if (!this.map.changed.length || e.isComposing || isTextEntry(e.target)) return;
    const chord = chordOf(e);
    if (!chord) return;
    const what = this.map.decide(chord, this.scopes());
    if (what.kind === 'pass') return;
    // A dialog's own keys (Space on a button) are its own, and nothing works behind it. Help's key closes Help.
    if (dialogOpen() && !(what.kind === 'press' && what.command.id === 'app.help')) return;
    e.stopImmediatePropagation();
    if (what.kind === 'block') {
      // Not the browser's Print or Save in its place.
      if (isTheirs(e)) e.preventDefault();
    } else if (what.kind === 'run') {
      e.preventDefault();
      if (!e.repeat) this.run(what.command);
    } else {
      // Not taken: a slider or a button keeps what it does with the key.
      if (this.press(what.chord, 'keydown', e.target ?? document.body, e.repeat) || isTheirs(e)) e.preventDefault();
    }
  };

  /** Lets go of what works while held, whatever else is held by now. */
  private onUp = (e: KeyboardEvent) => {
    if (this.ours.has(e) || !this.map.changed.length) return;
    const key = keyOf(e);
    for (const c of this.map.changed) {
      if (c.hold && this.map.keys(c.id).some((k) => partsOf(k).key === key)) this.press(c.keys[0], 'keyup', e.target ?? document.body);
    }
  };
}

function stored(): string | null {
  try {
    return localStorage.getItem(STORAGE_KEY);
  } catch {
    return null;
  }
}

/** The page's. The Windows app gives it its own commands before anything is drawn (src/desktop/install.ts). */
export const hotkeys = new Hotkeys(commandsFor('web'));
