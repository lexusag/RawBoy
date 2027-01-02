import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { capsOf, chordLabel, chordOf, eventOf } from './chord';
import { COMMANDS, SCOPES, type Scope } from './commands';
import { commandsFor } from './Hotkeys';
import { KeyMap } from './KeyMap';

const press = (key: string, code: string, mods: Partial<KeyboardEvent> = {}) =>
  chordOf({ key, code, ctrlKey: false, metaKey: false, altKey: false, shiftKey: false, ...mods });
const win = KeyMap.of(commandsFor('win'));
const web = KeyMap.of(commandsFor('web'));
/** The scopes that are on when [scope] is. */
const around = (scope: Scope): Scope[] =>
  scope === 'app' ? ['app'] : scope === 'pro' ? ['pro', 'app'] : scope === 'tools' ? ['censor', 'tools', 'pro', 'app'] : [scope, 'tools', 'pro', 'app'];

describe('chords', () => {
  it('are written one way, on any layout', () => {
    expect(press('z', 'KeyZ')).toBe('z');
    expect(press('я', 'KeyZ')).toBe('z');
    expect(press('Z', 'KeyZ', { ctrlKey: true, shiftKey: true })).toBe('Mod+Shift+z');
    expect(press('z', 'KeyZ', { metaKey: true, altKey: true, shiftKey: true })).toBe('Mod+Alt+Shift+z');
    expect(press('{', 'BracketLeft', { shiftKey: true })).toBe('Shift+[');
    expect(press('+', 'Equal', { shiftKey: true })).toBe('Shift+=');
    expect(press('∫', 'KeyB', { altKey: true })).toBe('Alt+b');
    expect(press('Dead', 'KeyE', { altKey: true })).toBe('Alt+e');
    expect(press(' ', 'Space')).toBe('Space');
    expect(press('z', 'KeyW')).toBe('z'); // AZERTY
    expect(press('F5', 'F5')).toBe('F5');
  });

  it('leave out modifiers alone and keys without a name', () => {
    expect(press('Shift', 'ShiftLeft', { shiftKey: true })).toBeNull();
    expect(press('AudioVolumeUp', 'AudioVolumeUp')).toBeNull();
    expect(press('Process', 'KeyA')).toBeNull();
  });

  it('come back from the event they stand for', () => {
    for (const c of COMMANDS) {
      for (const keys of c.keys) for (const apple of [true, false]) expect(chordOf(eventOf(keys, apple) as KeyboardEvent)).toBe(keys);
    }
  });

  it('have a label', () => {
    expect(chordLabel('Mod+Shift+z', false)).toBe('Ctrl+Shift+Z');
    expect(chordLabel('Mod+Shift+ArrowLeft', true)).toBe('⇧⌘←');
    expect(capsOf('Mod+[', false)).toEqual(['Ctrl', '[']);
  });
});

describe('the commands', () => {
  it('have an id each, a group, and no key twice where both work', () => {
    for (const map of [win, web]) {
      expect(new Set(map.commands.map((c) => c.id)).size).toBe(map.commands.length);
      for (const c of map.commands) {
        expect(SCOPES.map((s) => s.scope)).toContain(c.scope);
        for (const k of c.keys) {
          expect(map.conflicts(c.id, k), `${c.id} ${k}`).toEqual([]);
          expect(map.refusal(c.id, k), `${c.id} ${k}`).toBeNull();
        }
      }
    }
  });

  it('all work with another key, and leave their old one free', () => {
    for (const map of [win, web]) {
      for (const c of map.commands) {
        const mine = c.keys.reduce((m, k) => m.removing(c.id, k), map).adding(c.id, 'Mod+Alt+9');
        const what = mine.decide('Mod+Alt+9', around(c.scope));
        expect(what, c.id).toMatchObject({ kind: c.keys.length ? 'press' : 'run', command: { id: c.id } });
        for (const k of c.keys) expect(mine.decide(k, around(c.scope)).kind, `${c.id} ${k}`).not.toBe('run');
      }
    }
  });

  it('without a key have something to do', () => {
    const pages = ['../App.tsx', '../ui/pro/ProApp.tsx'].map((f) => readFileSync(new URL(f, import.meta.url), 'utf8')).join('');
    for (const c of [...win.commands, ...web.commands].filter((c) => !c.keys.length)) {
      expect(pages, c.id).toContain(c.button ? `data-command="${c.button}"` : `'${c.id}':`);
    }
  });

  it('mean the same on the Mac', () => {
    const swift = readFileSync(new URL('../../../ios/Desktop/Hotkeys/HotkeyCommands.swift', import.meta.url), 'utf8');
    const mac = new Map([...swift.matchAll(/HotkeyCommand\("([\w.]+)", "((?:[^"\\]|\\.)*)", \.(\w+), \[((?:"(?:[^"\\]|\\.)*"(?:, )?)*)\]/g)].map((m) => [m[1], { scope: m[3], keys: [...m[4].matchAll(/"((?:[^"\\]|\\.)*)"/g)].map((k) => JSON.parse(k[0]) as string) }]));
    expect(mac.size).toBeGreaterThan(80);
    // The Mac has Video before Pack, ⌘/ for the help, and no key for Masks.
    const other = ['pro.masks', 'app.modePack', 'app.help', 'app.redo'];
    for (const c of COMMANDS) {
      if (c.only) continue;
      expect(mac.get(c.id)?.scope, c.id).toBe(c.scope);
      if (!other.includes(c.id)) expect(mac.get(c.id)?.keys, c.id).toEqual([...c.keys]);
    }
  });

  it('are known where their ids are used', () => {
    const read = (path: string) => readFileSync(new URL(`../../../${path}`, import.meta.url), 'utf8');
    const ids = (text: string, pattern: RegExp) => [...text.matchAll(pattern)].map((m) => m[1]);
    const mac = new Set(ids(read('ios/Desktop/Hotkeys/HotkeyCommands.swift'), /HotkeyCommand\("([\w.]+)"/g));
    for (const file of ['Desktop/DesktopApp', 'Desktop/DesktopRoot', 'Desktop/KeyboardShortcuts', 'Desktop/Video/VideoEditorView', 'Desktop/Video/VideoHelp', 'Desktop/Video/VideoInspectorParts', 'Pro/ui/EditorScreen', 'Pro/ui/CensorPanel']) {
      const used = ids(read(`ios/${file}.swift`), /(?:\bhotkey\(|\bkey\(|\btitled\("[^"]*", |case )"((?:app|pro|tools|masks|heal|censor|looks|video)\.\w+)"/g);
      expect(used.length, file).toBeGreaterThan(0);
      expect(used.filter((id) => !mac.has(id)), file).toEqual([]);
    }
    const web = new Set(COMMANDS.map((c) => c.id));
    for (const file of ['App.tsx', 'ui/pro/ProApp.tsx', 'desktop/commands.ts']) {
      const used = ids(read(`web/src/${file}`), /'((?:app|pro|tools|masks|heal|censor|looks)\.\w+)'/g);
      expect(used.length, file).toBeGreaterThan(0);
      expect(used.filter((id) => !web.has(id)), file).toEqual([]);
    }
  });
});

it('Redo has Ctrl+Y, but not ⌘Y, which is the browser’s', () => {
  const redo = (apple: boolean) => commandsFor('web', apple).find((c) => c.id === 'app.redo')!.keys;
  expect(redo(false)).toEqual(['Mod+Shift+z', 'Mod+y']);
  expect(redo(true)).toEqual(['Mod+Shift+z']);
});

describe('a key map', () => {
  const inPro: Scope[] = ['pro', 'app'];
  const inMasks: Scope[] = ['masks', 'tools', 'pro', 'app'];

  it('changes nothing until it is changed', () => {
    for (const k of ['c', 'e', 'Mod+z', 'j', 'Escape', 'Space']) for (const scopes of [inPro, inMasks]) expect(win.decide(k, scopes)).toEqual({ kind: 'pass' });
  });

  it('moves a command to another key', () => {
    const map = win.removing('pro.crop', 'c').adding('pro.crop', 'k');
    expect(map.decide('k', inPro)).toMatchObject({ kind: 'press', chord: 'c' });
    expect(map.decide('c', inPro)).toEqual({ kind: 'block' });
    expect(map.decide('Shift+c', inPro)).toEqual({ kind: 'pass' });
  });

  it('swaps two keys', () => {
    const map = win.removing('pro.crop', 'c').removing('pro.compare', '\\').adding('pro.crop', '\\').adding('pro.compare', 'c');
    expect(map.decide('c', inPro)).toMatchObject({ kind: 'press', chord: '\\' });
    expect(map.decide('\\', inPro)).toMatchObject({ kind: 'press', chord: 'c' });
  });

  it('never reaches what the usual key means in a tool', () => {
    // E sends to Auto, but erases in Masks.
    const map = win.adding('pro.toAuto', 'j');
    expect(map.decide('j', inPro)).toMatchObject({ kind: 'press', chord: 'e' });
    expect(map.removing('pro.toAuto', 'Mod+Shift+a').decide('j', inPro)).toMatchObject({ chord: 'e' });
    const inMasksNow = map.decide('j', inMasks);
    expect(inMasksNow).toMatchObject({ kind: 'press', chord: 'Mod+Shift+a' }); // the other way to send it
    expect(win.adding('pro.heal', 'j').decide('j', inMasks)).toEqual({ kind: 'block' });
  });

  it('lets a tool’s key cover one of Pro’s', () => {
    const map = win.adding('masks.brush', 'c');
    expect(map.conflicts('masks.brush', 'c')).toEqual([]);
    expect(map.decide('c', inMasks)).toMatchObject({ kind: 'press', chord: 'b' });
    expect(map.decide('c', inPro)).toEqual({ kind: 'pass' });
  });

  it('takes a key from the command that had it, and gives it back', () => {
    expect(win.conflicts('pro.presets', 'c').map((c) => c.id)).toEqual(['pro.crop']);
    const map = win.adding('pro.presets', 'c');
    expect(map.keys('pro.crop')).toEqual([]);
    expect(map.decide('c', inPro)).toMatchObject({ kind: 'run', command: { id: 'pro.presets' } });
    const back = map.resetting('pro.crop');
    expect([back.keys('pro.crop'), back.keys('pro.presets')]).toEqual([['c'], []]);
    expect(back.changed).toEqual([]);
  });

  it('keeps Esc, Enter and the system’s keys, and plain keys from what works everywhere', () => {
    expect(win.refusal('pro.crop', 'Escape')).toBe('reserved');
    expect(win.refusal('pro.crop', 'Mod+w')).toBe('reserved');
    expect(win.refusal('app.export', 'k')).toBe('needsModifier');
    expect(win.refusal('app.export', 'Shift+k')).toBe('needsModifier');
    expect(win.refusal('app.export', 'F6')).toBeNull();
    expect(win.refusal('pro.presets', 'k')).toBeNull();
  });

  it('is saved as what differs, with what it doesn’t know', () => {
    const map = KeyMap.fromJson(win.commands, '{"version":1,"keys":{"script.mine":["Mod+Alt+1"],"pro.crop":["k"],"pro.zoom":["z"],"pro.split":"y"}}');
    expect(map.changed.map((c) => c.id)).toEqual(['pro.crop']);
    expect(JSON.parse(map.toJson())).toEqual({ version: 1, keys: { 'script.mine': ['Mod+Alt+1'], 'pro.crop': ['k'] } });
    expect(JSON.parse(map.reset().toJson()).keys).toEqual({ 'script.mine': ['Mod+Alt+1'] });
    for (const bad of [null, '', '{', '[]', '{"keys":[]}', '{"keys":{"pro.crop":[1]}}']) expect(KeyMap.fromJson(win.commands, bad).changed).toEqual([]);
  });
});
