import type { HelpSection as BrowseSection } from '@rawboy/viewer/ui';
import type { HelpItem, HelpSection } from '../ui/common/HelpDialog';
import type { TabId } from '../ui/common/tabs';
import { PACKER_HELP } from '../packer/help';
import { AUTO_HELP } from '../ui/auto/help';
import { PRO_HELP } from '../ui/pro/help';
import type { Menu } from './commands';

/** The modes that have the website's help; Browse has RawBoy Viewer's. */
type WebTab = Exclude<TabId, 'browser'>;

const WEB: Record<WebTab, { title: string; sections: HelpSection[] }> = {
  pro: { title: 'RawBoy Desktop: Pro', sections: PRO_HELP },
  auto: { title: 'RawBoy Desktop: Auto', sections: AUTO_HELP },
  pack: { title: 'RawBoy Desktop: Pack', sections: PACKER_HELP },
};

/** What the website's help says about being a website, by the line's name: what is true here, or null for nothing. */
export const OTHERWISE: Record<string, Partial<HelpItem> | null> = {
  'RawBoy · Auto · Browser': { how: 'Pro · Auto · Browse · Pack', text: 'Switch between the modes (top left, or Ctrl+1 to Ctrl+4).' },
  'Tabs': { how: 'Sections', text: 'Light, Curve, Colour, Primaries, Detail, Portrait, Effects, LUT and Lens hold the sliders; click a name to open or close it. In a narrow window they are tabs: Light, Color, Detail, LUTs and Lens. A photo starts from its own saved edits, or as shot; Copy previous edits takes the last photo\'s.' },
  'Tab switch': { how: 'Dot, switch and Reset', text: 'A section with edits has an amber dot. Its switch turns them off and on again: the values are kept and the photo shows the defaults, to compare. Reset puts back this section only.' },
  'Histogram': { text: 'Above the sections: red, green and blue levels of the developed photo, with the share of crushed shadows (left) and clipped highlights (right). Click it to mark them blue and red on the photo.' },
  'Google Drive': null,
  'Add photos, or drop files': { text: 'Each photo is developed automatically and gets a film look. JPEG, PNG and TIFF work too, at lower quality. Add folder… takes the photos of a folder, without those that are only in the cloud.' },
  'Import as': { how: 'New photos as' },
  'Sort': { how: 'Order', text: 'Photos are in the order they were shot (one without a date in it by its file\'s date), or by file name; remembered.' },
  'Look, Adjust': { how: 'Sections', text: 'Look, Light, Colour, Detail and Retouch; click a name to open or close it. An amber dot tells that a section has changes, and Reset takes back this section only. In a narrow window they are two tabs, Look and Adjust.' },
  'Edit in RawBoy': { keys: ['E'], how: 'Edit in Pro', text: 'Opens the photo in Pro with this develop as the starting edits; Ctrl+Enter does it in the grid too, for the selected photo or the one with the frame. To Auto there (also E) brings it back with your edits (crop, masks, lens blur and light leaks too, in Export all as well), the sliders here adjust on top, and Use a look drops them. If Pro had saved other edits for the photo, Undo there brings them back.' },
  'Back to Auto': { how: 'To Auto', text: 'Develops the photo in Auto with these edits, in place of its look; it joins the batch if it isn\'t in it. A photo of the batch that has no saved edits here opens in Pro as Auto has it.' },
  'Export all': { text: 'Saves every photo beside the original or in another folder; both choices are remembered. While it runs, the elapsed time and an estimate of the time left show under the progress bar. Stop ends it after the current photo; saved ones stay.' },
  'Add, or drop files': { text: 'Repackages camera raws (ARW, RAF, CR3, NEF, ORF…) and DNGs as smaller DNGs. Folders are searched with everything in them. Files that are only in the cloud are listed, but not read: download them, then Retry. Files added while packing join it.' },
  'Pack to folder / Downloads': { how: 'Save to', text: 'Next to each raw, or in a folder you choose, which keeps the folders the raws came in; with a Subfolder, in a folder of that name there. Nothing is overwritten. The raws are never changed, and stay unless you choose Move raws to the Recycle Bin.' },
  'Stop': { keys: ['Esc'], text: 'Stops at once. Finished DNGs stay, nothing half-written is left, and the files that were being packed wait in the list.' },
  'When done': { text: 'Shows a summary pop-up when packing finishes. A notification comes in any case when another window is in front.' },
};

/** What only the app's modes have. */
const OWN: Partial<Record<WebTab, HelpSection[]>> = {
  pro: [{
    title: 'More keys',
    items: [
      { keys: ['F', 'Tab'], text: 'Photo only: hides the bar, the panel and the filmstrip, and brings them back; so does Esc. With the keyboard in a control, Tab moves to the next one.' },
      { keys: ['=', '-', '0'], text: 'Exposure up or down by 0.1 EV (with Shift 1/3 EV), or back to the photo\'s own.' },
      { keys: ['V'], text: 'Opens Masks.' },
      { keys: ['E'], text: 'To Auto: the photo with its edits (inside Masks: the eraser).' },
      { keys: ['Enter', 'Esc'], text: 'Closes the open tool.' },
    ],
  }, {
    title: 'Exporting',
    items: [
      { how: 'Export', text: 'Saves NAME-rawboy.jpg or .tif beside the photo, or in another folder; both choices are remembered. Nothing is overwritten.' },
      { how: 'Ctrl-click, Shift-click in the strip', keys: ['Ctrl+A'], text: 'Picks several photos: one more, a run, or all that are on this computer. Export then saves them one after another, each with its own edits, while you go on working. The bar over the strip shows the time left; Stop ends it after the current photo. A plain click clears the pick.' },
    ],
  }, {
    title: 'Photos and their edits',
    items: [
      { keys: ['←', '→'], how: 'or click it in the strip', text: 'The photo before or after in the folder. Photos that are only in the cloud are left out until you click them, which downloads them.' },
      { how: 'Saved edits', text: 'Written as you work into the photo\'s XMP sidecar (NAME.xmp beside it), so a photo opens again as you left it, here and in RawBoy on the Mac. What other apps keep in that file stays.' },
    ],
  }],
  pack: [{
    title: 'The list',
    items: [
      { how: 'Click, Ctrl-click, Shift-click', keys: ['↑', '↓', 'Ctrl+A'], text: 'Picks files: one, one more, a run, or all.' },
      { how: 'Right-click', text: 'Show in Explorer (the DNG once it is packed), Preview, Retry for files that failed, Pack Again for finished ones, and Remove.' },
      { keys: ['Space'], how: 'or double-click', text: 'Previews the file.' },
      { keys: ['Delete'], text: 'Takes the picked files off the list. The files themselves stay.' },
      { how: 'Copy sidecars', text: 'A raw\'s XMP sidecar (ratings, edits) is copied beside its DNG, never over one that is there.' },
    ],
  }],
  auto: [{
    title: 'More keys',
    items: [
      { keys: ['←', '→', '↑', '↓'], text: 'In the grid: from photo to photo; Enter opens it.' },
      { keys: ['=', '-', '0'], text: 'Brightness of the open photo or the selected ones up or down by 0.1 EV (with Shift 1/3 EV), or back to none.' },
    ],
  }, {
    title: 'The batch and its settings',
    items: [
      { how: 'Saved settings', text: 'Written as you work into each photo\'s XMP sidecar (NAME.xmp beside it). Add the photo again, here or in RawBoy on the Mac, and it comes back as you left it.' },
      { how: 'Reset all photos…', text: 'Puts every photo back to one look, one film stock or As is, without its adjustments, preset, crop, healing brush strokes and edits. Undo in a photo\'s view brings that photo\'s back.' },
      { how: 'Clear batch…', text: 'Takes every photo out of the batch. The files and their saved settings stay.' },
      { how: 'Replace the RawBoy edits?', text: 'Asked before a look or preset takes the place of what you did to a photo in Pro.' },
    ],
  }],
};

/** The help of the mode [tab]: the website's, corrected for the app, after the keys of the app's own [menus]. */
export function helpOf(tab: WebTab, menus: Menu[]): { title: string; sections: HelpSection[] } {
  const { title, sections } = WEB[tab];
  return {
    title,
    sections: [
      { title: 'Menu and keys', items: menuKeys(menus, sections) },
      ...(OWN[tab] ?? []),
      ...sections.map((s) => ({ ...s, items: s.items.flatMap(corrected) })).filter((s) => s.items.length > 0),
    ],
  };
}

/** What RawBoy adds to the Viewer's help in Browse. */
export function browseHelp(menus: Menu[]): BrowseSection[] {
  return [{
    title: 'RawBoy Desktop',
    items: [
      { keys: 'Ctrl+Enter', text: 'Edit in RawBoy Pro, as E' },
      ...menuKeys(menus, []).map(({ keys, text }) => ({ keys: keys![0], text })),
    ],
  }];
}

/** The website's tabs whose section has another name. */
const SECTION_OF: Record<string, string> = { Color: 'Colour', LUTs: 'LUT' };

function corrected(item: HelpItem): HelpItem[] {
  const own = item.how == null ? undefined : OTHERWISE[item.how];
  if (own === null) return [];
  const text = item.text.replace('; remembered in this browser', '; remembered').replace(' (in the folder, Google Drive or the ZIP)', '').replace(/\b(the|your) RawBoy tab\b/g, (_, w: string) => (w === 'the' ? 'Pro' : 'your Pro')).replace(/\b(Light|Color|Detail|LUTs|Lens) tab\b/g, (_, tab: string) => `${SECTION_OF[tab] ?? tab} section`);
  return [{ ...item, text, ...own }];
}

/** The menu's lines with keys that work in every mode or are the app's own; the rest are in the mode's [sections] already. */
function menuKeys(menus: Menu[], sections: HelpSection[]): HelpItem[] {
  const told = new Set(sections.flatMap((s) => s.items.flatMap((i) => i.keys ?? [])).map((k) => k.replace('Mod', 'Ctrl')));
  return menus.flatMap((m) => m.items).flatMap((i) =>
    i === 'separator' || !i.keys || !i.run || told.has(i.keys) ? [] : [{ keys: [i.keys], text: i.label.replace(/&(?!&)/g, '').replace(/…$/, '') }]);
}
