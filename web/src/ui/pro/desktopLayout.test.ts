import { describe, expect, it } from 'vitest';
import { DEFAULT_PARAMS } from '../../engine/develop/DevelopParams';
import { sectionHasEdits, withSectionsEnabled } from '../../engine/develop/EditSections';
import { desktopAction, nudgedExposure, type EditorTool } from './desktopKeys';
import { closedSectionsFrom, resetSection } from './Inspector';

const press = (key: string, code: string, more: Partial<KeyboardEvent> = {}) =>
  ({ key, code, ctrlKey: false, metaKey: false, altKey: false, shiftKey: false, repeat: false, ...more });
const inTool = (tool: EditorTool | null, more = {}) => ({ tool, photoOnly: false, focus: 'none' as const, ...more });

describe('the Windows app’s keys in Pro', () => {
  it('photo only: F or Tab, and Esc back', () => {
    expect(desktopAction(press('f', 'KeyF'), inTool(null))).toBe('togglePhotoOnly');
    expect(desktopAction(press('а', 'KeyF'), inTool(null))).toBe('togglePhotoOnly'); // a Ukrainian layout
    expect(desktopAction(press('Tab', 'Tab'), inTool(null))).toBe('togglePhotoOnly');
    expect(desktopAction(press('Tab', 'Tab', { shiftKey: true }), inTool(null))).toBeNull();
    expect(desktopAction(press('Escape', 'Escape'), inTool(null))).toBeNull();
    expect(desktopAction(press('Escape', 'Escape'), inTool(null, { photoOnly: true }))).toBe('leavePhotoOnly');
  });

  it('a control with the keyboard keeps Tab, and a button Enter', () => {
    expect(desktopAction(press('Tab', 'Tab'), inTool(null, { focus: 'keyboard' }))).toBeNull();
    expect(desktopAction(press('Tab', 'Tab'), inTool(null, { focus: 'button' }))).toBeNull();
    expect(desktopAction(press('Enter', 'Enter'), inTool('masks', { focus: 'button' }))).toBeNull();
  });

  it('V, E and Enter leave the tools their own keys', () => {
    expect(desktopAction(press('v', 'KeyV'), inTool(null))).toBe('masks');
    expect(desktopAction(press('v', 'KeyV'), inTool('heal'))).toBeNull();
    expect(desktopAction(press('e', 'KeyE'), inTool('leaks'))).toBe('sendToAuto');
    expect(desktopAction(press('e', 'KeyE'), inTool('masks'))).toBeNull();
    expect(desktopAction(press('e', 'KeyE', { ctrlKey: true }), inTool(null))).toBeNull(); // Export
    expect(desktopAction(press('Enter', 'Enter'), inTool('geometry'))).toBe('closeTool');
    expect(desktopAction(press('Enter', 'Enter'), inTool('heal'))).toBeNull();
    expect(desktopAction(press('Enter', 'Enter'), inTool(null))).toBeNull();
  });

  it('exposure in steps', () => {
    expect(desktopAction(press('=', 'Equal'), inTool(null))).toEqual({ exposure: 0.1 });
    expect(desktopAction(press('_', 'Minus', { shiftKey: true, repeat: true }), inTool(null))).toEqual({ exposure: -1 / 3 });
    expect(desktopAction(press('0', 'Digit0'), inTool(null))).toEqual({ exposure: null });
    expect(nudgedExposure(0.2, 0.1)).toBe(0.3);
    expect(nudgedExposure(4.95, 0.1)).toBe(5);
  });
});

describe('the panel’s sections', () => {
  it('start as on the Mac, and stay as left', () => {
    expect([...closedSectionsFrom(null)]).toEqual(expect.arrayContaining(['curve', 'lens']));
    expect(closedSectionsFrom(null).has('light')).toBe(false);
    expect([...closedSectionsFrom('')]).toEqual([]);
    expect([...closedSectionsFrom('light,gone')]).toEqual(['light']);
  });

  it('reset puts back one section and switches it on', () => {
    const defaults = DEFAULT_PARAMS;
    const edited = withSectionsEnabled({ ...defaults, exposure: 1, saturation: 20 }, ['light'], false);
    const reset = resetSection(edited, defaults, 'light');
    expect([sectionHasEdits(reset, defaults, 'light'), reset.exposure, reset.saturation]).toEqual([false, defaults.exposure, 20]);
  });
});
