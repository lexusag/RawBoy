import type { Chord } from './chord';

/**
 * Where a command's keys work. `app`: in every mode. `pro`: with a photo in Pro. `tools`: while any of Pro's tools is open. The rest belong to
 * one tool, or to the Look selector while it is over the photo; `video` is the Mac app's Video mode.
 */
export type Scope = 'app' | 'pro' | 'tools' | 'masks' | 'heal' | 'censor' | 'looks' | 'video';

/** Something a key can do. Its [id] is what saved key maps hold (and what scripts will call): never change or reuse one. */
export interface HotkeyCommand {
  id: string;
  label: string;
  scope: Scope;
  /** Keys it has from the start: the Windows app's, and the website's unless it has [web]. */
  keys: readonly Chord[];
  web?: readonly Chord[];
  /** Only there. */
  only?: 'win' | 'web';
  /** Without a key from the start: the tool bar's button to press, by `data-command`. Others have an action (Hotkeys.setActions). */
  button?: string;
  /** Works while it is held down. */
  hold?: boolean;
}

/**
 * Everything in Pro that can have a key. The Mac app's list is `HotkeyCommands.swift`: an id means the same in both (`hotkeys.test.ts`
 * compares them). Without an entry here a shortcut can't be changed, so new ones go here too.
 */
export const COMMANDS: readonly HotkeyCommand[] = [
  { id: 'app.open', label: 'Open', scope: 'app', keys: ['Mod+o'], web: [] },
  { id: 'app.openFolder', label: 'Open folder', scope: 'app', keys: ['Mod+Shift+o'], only: 'win' },
  { id: 'app.export', label: 'Export', scope: 'app', keys: ['Mod+e'], web: [], button: 'export' },
  { id: 'app.undo', label: 'Undo', scope: 'app', keys: ['Mod+z'] },
  { id: 'app.redo', label: 'Redo', scope: 'app', keys: ['Mod+Shift+z', 'Mod+y'] },
  { id: 'app.modePro', label: 'Go to Pro', scope: 'app', keys: ['Mod+1'], web: [] },
  { id: 'app.modeAuto', label: 'Go to Auto', scope: 'app', keys: ['Mod+2'], web: [] },
  { id: 'app.modeBrowse', label: 'Go to Browse', scope: 'app', keys: ['Mod+3'], web: [] },
  { id: 'app.modePack', label: 'Go to Pack', scope: 'app', keys: ['Mod+4'], only: 'win' },
  { id: 'app.packRaws', label: 'Pack raws', scope: 'app', keys: ['Mod+Shift+p'], only: 'win' },
  { id: 'app.fullScreen', label: 'Full screen', scope: 'app', keys: ['F11'], only: 'win' },
  { id: 'app.settings', label: 'Settings', scope: 'app', keys: ['Mod+,'], only: 'win' },
  { id: 'app.help', label: 'Help and shortcuts', scope: 'app', keys: ['F1', 'Mod+/'], web: ['Mod+/'] },

  { id: 'pro.crop', label: 'Crop & rotate', scope: 'pro', keys: ['c'] },
  { id: 'pro.masks', label: 'Masks', scope: 'pro', keys: ['v'], web: [], button: 'masks' },
  { id: 'pro.heal', label: 'Healing brush', scope: 'pro', keys: ['b'] },
  { id: 'pro.censor', label: 'Censor', scope: 'pro', keys: ['x'] },
  { id: 'pro.leaks', label: 'Light leaks', scope: 'pro', keys: [], button: 'leaks' },
  { id: 'pro.effects', label: 'Light effects', scope: 'pro', keys: [], button: 'effects' },
  { id: 'pro.flares', label: 'Lens flares', scope: 'pro', keys: [], button: 'flares' },
  { id: 'pro.presets', label: 'Presets', scope: 'pro', keys: [], button: 'presets' },
  { id: 'pro.looks', label: 'Looks', scope: 'pro', keys: [], button: 'looks' },
  { id: 'pro.zoom', label: '100% at the pointer, or the whole photo', scope: 'pro', keys: ['z'] },
  { id: 'pro.compare', label: 'Compare with as shot', scope: 'pro', keys: ['\\'] },
  { id: 'pro.split', label: 'Before/after slider', scope: 'pro', keys: ['y'] },
  { id: 'pro.photoOnly', label: 'Photo only', scope: 'pro', keys: ['f', 'Tab'], only: 'win' },
  { id: 'pro.frame', label: 'Frame colour', scope: 'pro', keys: ['d'] },
  { id: 'pro.clipping', label: 'Mark clipped highlights and shadows', scope: 'pro', keys: [] },
  { id: 'pro.exposureUp', label: 'Exposure up 0.1 EV', scope: 'pro', keys: ['='], web: [] },
  { id: 'pro.exposureDown', label: 'Exposure down 0.1 EV', scope: 'pro', keys: ['-'], web: [] },
  { id: 'pro.exposureUpMore', label: 'Exposure up 1/3 EV', scope: 'pro', keys: ['Shift+='], web: [] },
  { id: 'pro.exposureDownMore', label: 'Exposure down 1/3 EV', scope: 'pro', keys: ['Shift+-'], web: [] },
  { id: 'pro.exposureReset', label: 'Exposure back to the photo’s own', scope: 'pro', keys: ['0'], web: [] },
  { id: 'pro.autoDev', label: 'Auto Dev', scope: 'pro', keys: [], button: 'autoDev' },
  { id: 'pro.reset', label: 'Reset all', scope: 'pro', keys: [], button: 'reset' },
  { id: 'pro.copyEdits', label: 'Copy edits (twice: choose which)', scope: 'pro', keys: ['Mod+c'] },
  { id: 'pro.pasteEdits', label: 'Paste edits', scope: 'pro', keys: ['Mod+v'] },
  { id: 'pro.copyPrevious', label: 'Copy previous photo’s edits', scope: 'pro', keys: ['Shift+c'] },
  { id: 'pro.toAuto', label: 'To Auto with these edits', scope: 'pro', keys: ['e', 'Mod+Shift+a'], web: [], button: 'toAuto' },
  { id: 'pro.rotateLeft', label: 'Rotate left', scope: 'pro', keys: ['Mod+['], web: [] },
  { id: 'pro.rotateRight', label: 'Rotate right', scope: 'pro', keys: ['Mod+]'], web: [] },
  { id: 'pro.flipHorizontal', label: 'Flip horizontal', scope: 'pro', keys: [] },
  { id: 'pro.flipVertical', label: 'Flip vertical', scope: 'pro', keys: [] },
  { id: 'pro.previousPhoto', label: 'Previous photo', scope: 'pro', keys: ['ArrowLeft'], only: 'win' },
  { id: 'pro.nextPhoto', label: 'Next photo', scope: 'pro', keys: ['ArrowRight'], only: 'win' },
  { id: 'pro.selectAll', label: 'Select all photos in the strip', scope: 'pro', keys: ['Mod+a'], only: 'win' },

  { id: 'tools.smaller', label: 'Smaller brush', scope: 'tools', keys: ['['] },
  { id: 'tools.larger', label: 'Larger brush', scope: 'tools', keys: [']'] },
  { id: 'tools.delete', label: 'Delete the selected stroke or shape', scope: 'tools', keys: ['Delete', 'Backspace'] },
  { id: 'tools.pan', label: 'Hold to pan', scope: 'tools', keys: ['Space'], hold: true },

  { id: 'masks.brush', label: 'Brush', scope: 'masks', keys: ['b'] },
  { id: 'masks.erase', label: 'Erase', scope: 'masks', keys: ['e'] },
  { id: 'masks.move', label: 'Move', scope: 'masks', keys: ['v'] },

  { id: 'heal.heal', label: 'Heal', scope: 'heal', keys: ['1'] },
  { id: 'heal.clone', label: 'Clone', scope: 'heal', keys: ['2'] },
  { id: 'heal.softer', label: 'Softer feather', scope: 'heal', keys: ['Shift+]'] },
  { id: 'heal.harder', label: 'Harder feather', scope: 'heal', keys: ['Shift+['] },
  { id: 'heal.pins', label: 'Show or hide pins', scope: 'heal', keys: ['h'] },
  { id: 'heal.spots', label: 'Visualize Spots', scope: 'heal', keys: ['v'] },

  { id: 'censor.ellipse', label: 'Ellipse', scope: 'censor', keys: ['o'] },
  { id: 'censor.rectangle', label: 'Rectangle', scope: 'censor', keys: ['r'] },
  { id: 'censor.stripe', label: 'Stripe', scope: 'censor', keys: ['s'] },
  { id: 'censor.paint', label: 'Paint', scope: 'censor', keys: ['p'] },
  { id: 'censor.erase', label: 'Erase', scope: 'censor', keys: ['e'] },
  { id: 'censor.pick', label: 'Pick a colour', scope: 'censor', keys: ['i'] },
  { id: 'censor.cover', label: 'Show cover', scope: 'censor', keys: ['m'] },

  { id: 'looks.previous', label: 'Previous page', scope: 'looks', keys: ['ArrowLeft'] },
  { id: 'looks.next', label: 'Next page', scope: 'looks', keys: ['ArrowRight'] },
];

/** The list's groups, in order. */
export const SCOPES: readonly { scope: Scope; title: string }[] = [
  { scope: 'app', title: 'Everywhere' },
  { scope: 'pro', title: 'Pro' },
  { scope: 'tools', title: 'In any tool' },
  { scope: 'masks', title: 'In Masks' },
  { scope: 'heal', title: 'In the Healing brush' },
  { scope: 'censor', title: 'In Censor' },
  { scope: 'looks', title: 'In Looks' },
];
