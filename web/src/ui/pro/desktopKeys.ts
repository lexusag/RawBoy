import { shortcutKey } from '../common/shortcutKey';

export type EditorTool = 'geometry' | 'masks' | 'leaks' | 'fx' | 'flares' | 'heal' | 'censor' | 'presets';

export type DesktopAction =
  | 'togglePhotoOnly'
  | 'leavePhotoOnly'
  | 'closeTool'
  | 'masks'
  | 'sendToAuto'
  /** Exposure by this much, in EV; null: back to the photo's own. */
  | { exposure: number | null };

type Press = Pick<KeyboardEvent, 'key' | 'code' | 'ctrlKey' | 'metaKey' | 'altKey' | 'shiftKey' | 'repeat'>;

/**
 * What the Windows app's own keys do in Pro, those the website doesn't have (the Mac app's `KeyboardShortcuts.swift`). The tools' keys
 * and the rest are ProApp's. [focus]: a control reached with the keyboard has the focus, which leaves Tab to it; a button takes Enter too.
 */
export function desktopAction(e: Press, { tool, photoOnly, focus }: { tool: EditorTool | null; photoOnly: boolean; focus: 'none' | 'keyboard' | 'button' }): DesktopAction | null {
  if (e.ctrlKey || e.metaKey || e.altKey) return null;
  if (e.code === 'Equal' || e.code === 'Minus') return { exposure: (e.code === 'Equal' ? 1 : -1) * (e.shiftKey ? 1 / 3 : 0.1) };
  if (e.shiftKey || e.repeat) return null;
  if (e.key === 'Tab') return focus === 'none' ? 'togglePhotoOnly' : null;
  if (e.key === 'Escape') return photoOnly && !tool ? 'leavePhotoOnly' : null;
  // Healing and Censor have an Enter of their own.
  if (e.key === 'Enter') return tool && tool !== 'heal' && tool !== 'censor' && focus !== 'button' ? 'closeTool' : null;
  switch (shortcutKey(e as KeyboardEvent)) {
    case 'f': return 'togglePhotoOnly';
    case 'v': return tool === 'masks' || tool === 'heal' ? null : 'masks';
    case 'e': return tool === 'masks' || tool === 'censor' || tool === 'geometry' ? null : 'sendToAuto';
    case '0': return tool === 'masks' || tool === 'heal' || tool === 'geometry' ? null : { exposure: null };
    default: return null;
  }
}

/** [exposure] changed by a key's step, kept within the slider and at whole hundredths. */
export const nudgedExposure = (exposure: number, step: number): number => Math.min(5, Math.max(-5, Math.round((exposure + step) * 100) / 100));
