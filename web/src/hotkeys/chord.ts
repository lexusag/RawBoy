import { LATIN, shortcutKey } from '../ui/common/shortcutKey';

/**
 * A key combination as the key map writes it: modifiers in the order Mod, Ctrl, Alt, Shift, then the key ("Mod+Shift+z", "[", "ArrowLeft",
 * "Space"). Mod is ⌘ on Apple devices and Ctrl elsewhere; Ctrl is the Mac app's ⌃. `Chord.swift` in ios/Desktop/Hotkeys writes the same.
 */
export type Chord = string;

type Press = Pick<KeyboardEvent, 'key' | 'code' | 'ctrlKey' | 'metaKey' | 'altKey' | 'shiftKey'>;

const MODIFIERS = new Set(['Shift', 'Control', 'Alt', 'AltGraph', 'Meta', 'CapsLock', 'NumLock', 'Fn', 'Hyper', 'Super', 'OS']);
/** Keys with a name that a chord can use; letters, digits and punctuation are themselves. */
const NAMED = /^(Arrow(Left|Right|Up|Down)|Space|Tab|Enter|Escape|Delete|Backspace|Home|End|PageUp|PageDown|Insert|F([1-9]|1\d|2[0-4]))$/;

/** The key of [e] in a chord, null for a modifier alone and for keys no chord can use. */
export function keyOf(e: Press): string | null {
  if (MODIFIERS.has(e.key)) return null;
  // = and - by position, as the exposure keys are; with Shift or Alt a key types another character (+ ? { ∫).
  const latin = LATIN[e.code];
  if (latin && (e.code === 'Equal' || e.code === 'Minus' || e.key === 'Dead')) return latin;
  const key = shortcutKey(e as KeyboardEvent);
  if (key === ' ') return 'Space';
  if (key.length !== 1) return NAMED.test(key) ? key : null;
  if (/[a-z]/.test(key)) return key;
  return (e.shiftKey || e.altKey) && latin ? latin : key;
}

/** What was pressed. ⌘ and Ctrl are both Mod, as in the page's own handlers. */
export function chordOf(e: Press): Chord | null {
  const key = keyOf(e);
  if (key == null) return null;
  return [(e.ctrlKey || e.metaKey) && 'Mod', e.altKey && 'Alt', e.shiftKey && 'Shift', key].filter(Boolean).join('+');
}

const CODES = new Map(Object.entries(LATIN).map(([code, key]) => [key, code]));

export function partsOf(chord: Chord): { mods: string[]; key: string } {
  const mods = chord.split('+');
  return { key: mods.pop()!, mods };
}

/** The key event that [chord] stands for. */
export function eventOf(chord: Chord, apple: boolean): KeyboardEventInit {
  const { mods, key } = partsOf(chord);
  const shiftKey = mods.includes('Shift');
  return {
    key: key === 'Space' ? ' ' : shiftKey && /^[a-z]$/.test(key) ? key.toUpperCase() : key,
    code: CODES.get(key) ?? key,
    ctrlKey: mods.includes('Mod') && !apple,
    metaKey: mods.includes('Mod') && apple,
    altKey: mods.includes('Alt'),
    shiftKey,
    bubbles: true,
    cancelable: true,
  };
}

/** A menu's "Ctrl+Shift+Z" as a chord. */
export const chordFrom = (menuKeys: string): Chord => {
  const { mods, key } = partsOf(menuKeys);
  const order = ['Ctrl', 'Alt', 'Shift'].filter((m) => mods.includes(m)).map((m) => (m === 'Ctrl' ? 'Mod' : m));
  return [...order, key.length === 1 ? key.toLowerCase() : key].join('+');
};

const APPLE_MODIFIERS: Record<string, string> = { Mod: '⌘', Ctrl: '⌃', Alt: '⌥', Shift: '⇧' };
/** As macOS's menus write them. */
const APPLE_ORDER = ['Ctrl', 'Alt', 'Shift', 'Mod'];
const NAMES: Record<string, string> = { ArrowLeft: '←', ArrowRight: '→', ArrowUp: '↑', ArrowDown: '↓', PageUp: 'Page Up', PageDown: 'Page Down' };

/** The caps to draw for [chord], one each. */
export function capsOf(chord: Chord, apple: boolean): string[] {
  const { mods, key } = partsOf(chord);
  if (apple) mods.sort((a, b) => APPLE_ORDER.indexOf(a) - APPLE_ORDER.indexOf(b));
  return [...mods.map((m) => (apple ? APPLE_MODIFIERS[m] : m === 'Mod' ? 'Ctrl' : m)), NAMES[key] ?? (key.length === 1 ? key.toUpperCase() : key)];
}

/** "Ctrl+Shift+Z", "⌘⇧Z": for tooltips and menus. */
export const chordLabel = (chord: Chord, apple: boolean): string => capsOf(chord, apple).join(apple ? '' : '+');
