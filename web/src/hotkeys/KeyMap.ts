import { partsOf, type Chord } from './chord';
import type { HotkeyCommand, Scope } from './commands';

/** What a key does now: [pass] as always; [block] nothing, its command has other keys; [press] what these keys did from the start; [run] a command without any. */
export type Decision = { kind: 'pass' } | { kind: 'block' } | { kind: 'press'; chord: Chord; command: HotkeyCommand } | { kind: 'run'; command: HotkeyCommand };

/** Why a command can't have a key. */
export type Refusal = 'reserved' | 'needsModifier';

/** Esc and Enter close what is open everywhere; the system or the browser keeps the others for itself. */
const RESERVED = new Set(['Escape', 'Enter', 'Mod+q', 'Mod+w', 'Mod+h', 'Mod+m', 'Mod+t', 'Mod+n', 'Mod+Shift+t', 'Mod+Shift+w', 'Mod+Shift+q', 'Mod+Tab', 'Mod+Shift+Tab', 'Alt+Tab', 'Alt+F4', 'Mod+Space']);

const TOOLS: readonly Scope[] = ['masks', 'heal', 'censor', 'looks'];

/** Whether both can be meant by one press. A tool's key may cover one of Pro's (E erases in Masks): the tool comes first. */
export function overlap(a: Scope, b: Scope): boolean {
  if (a === b || a === 'app' || b === 'app') return true;
  return (a === 'tools' && TOOLS.includes(b)) || (b === 'tools' && TOOLS.includes(a));
}

/**
 * Which keys each command has: [defaults], with the user's [changes] over them. Immutable. Port of `KeyMap.swift` (ios/Desktop/Hotkeys).
 */
export class KeyMap {
  private constructor(
    readonly commands: readonly HotkeyCommand[],
    /** By id; also those of commands this version doesn't know, which are kept. */
    readonly changes: Readonly<Record<string, readonly Chord[]>>,
  ) {}

  static of(commands: readonly HotkeyCommand[], changes: Readonly<Record<string, readonly Chord[]>> = {}): KeyMap {
    const real = Object.entries(changes).filter(([id, keys]) => {
      const command = commands.find((c) => c.id === id);
      return !command || !same(command.keys, keys);
    });
    return new KeyMap(commands, Object.fromEntries(real));
  }

  /** [text] as [toJson] wrote it; the keys from the start if it isn't that. */
  static fromJson(commands: readonly HotkeyCommand[], text: string | null): KeyMap {
    try {
      const keys = (JSON.parse(text ?? 'null') as { keys?: unknown } | null)?.keys;
      if (!keys || typeof keys !== 'object' || Array.isArray(keys)) return KeyMap.of(commands);
      const valid = Object.entries(keys).filter((e): e is [string, string[]] => Array.isArray(e[1]) && e[1].every((k) => typeof k === 'string' && k !== ''));
      return KeyMap.of(commands, Object.fromEntries(valid));
    } catch {
      return KeyMap.of(commands);
    }
  }

  toJson(): string {
    return JSON.stringify({ version: 1, keys: this.changes });
  }

  command(id: string): HotkeyCommand | undefined {
    return this.commands.find((c) => c.id === id);
  }

  keys(id: string): readonly Chord[] {
    return this.changes[id] ?? this.command(id)?.keys ?? [];
  }

  isChanged(id: string): boolean {
    return id in this.changes;
  }

  /** The commands with other keys than from the start, in the list's order. */
  get changed(): HotkeyCommand[] {
    return this.commands.filter((c) => this.isChanged(c.id));
  }

  refusal(id: string, chord: Chord): Refusal | null {
    if (RESERVED.has(chord)) return 'reserved';
    const { mods, key } = partsOf(chord);
    // Auto, Browse and Pack have plain keys of their own, which one that works everywhere would take.
    const plain = !mods.some((m) => m !== 'Shift') && !/^F\d+$/.test(key);
    return plain && this.command(id)?.scope === 'app' ? 'needsModifier' : null;
  }

  /** The other commands that [chord] stands for where [id] works too. */
  conflicts(id: string, chord: Chord): HotkeyCommand[] {
    const scope = this.command(id)?.scope;
    return scope == null ? [] : this.commands.filter((c) => c.id !== id && overlap(c.scope, scope) && this.keys(c.id).includes(chord));
  }

  /** With [chord] for [id] too, taken from whatever had it there. */
  adding(id: string, chord: Chord): KeyMap {
    return this.taking(id, [chord]).with(id, [...this.keys(id).filter((k) => k !== chord), chord]);
  }

  removing(id: string, chord: Chord): KeyMap {
    return this.with(id, this.keys(id).filter((k) => k !== chord));
  }

  /** With [id]'s keys from the start, taken back from whatever got them meanwhile. */
  resetting(id: string): KeyMap {
    const keys = this.command(id)?.keys ?? [];
    return this.taking(id, keys).with(id, keys);
  }

  /** Every command with its keys from the start. What belongs to commands of other versions stays. */
  reset(): KeyMap {
    return KeyMap.of(this.commands, Object.fromEntries(Object.entries(this.changes).filter(([id]) => !this.command(id))));
  }

  private taking(id: string, chords: readonly Chord[]): KeyMap {
    return chords.reduce((map: KeyMap, chord) => map.conflicts(id, chord).reduce((m: KeyMap, c) => m.removing(c.id, chord), map), this);
  }

  private with(id: string, keys: readonly Chord[]): KeyMap {
    return KeyMap.of(this.commands, { ...this.changes, [id]: keys });
  }

  /** The command [chord] is for in [scopes], the innermost first. */
  find(chord: Chord, scopes: readonly Scope[], fromTheStart = false): HotkeyCommand | undefined {
    for (const scope of scopes) {
      const found = this.commands.find((c) => c.scope === scope && (fromTheStart ? c.keys : this.keys(c.id)).includes(chord));
      if (found) return found;
    }
    return undefined;
  }

  /**
   * The handlers know only the keys from the start, so a command's other key is turned into one of those. That one may mean something else here
   * (To Auto's E is Masks' eraser): then the command isn't for here, whatever its key.
   */
  decide(chord: Chord, scopes: readonly Scope[]): Decision {
    const now = this.find(chord, scopes);
    const before = this.find(chord, scopes, true);
    if (!now) return { kind: before ? 'block' : 'pass' };
    if (now === before) return { kind: 'pass' };
    if (!now.keys.length) return { kind: 'run', command: now };
    const first = now.keys.find((k) => this.find(k, scopes, true) === now);
    return first ? { kind: 'press', chord: first, command: now } : { kind: 'block' };
  }
}

const same = (a: readonly string[], b: readonly string[]) => a.length === b.length && a.every((k) => b.includes(k));
