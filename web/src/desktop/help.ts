import type { HelpItem, HelpSection } from '../ui/common/HelpDialog';
import type { TabId } from '../ui/common/tabs';
import { PACKER_HELP } from '../packer/help';
import { AUTO_HELP } from '../ui/auto/help';
import { BROWSER_HELP } from '../ui/browser/help';
import { PRO_HELP } from '../ui/pro/help';
import type { Menu } from './commands';

const WEB: Record<TabId, { title: string; sections: HelpSection[] }> = {
  pro: { title: 'RawBoy Desktop: Pro', sections: PRO_HELP },
  auto: { title: 'RawBoy Desktop: Auto', sections: AUTO_HELP },
  browser: { title: 'RawBoy Desktop: Browse', sections: BROWSER_HELP },
  pack: { title: 'RawBoy Desktop: Pack', sections: PACKER_HELP },
};

/** What the website's help says about being a website, by the line's name: what is true here, or null for nothing. */
export const OTHERWISE: Record<string, Partial<HelpItem> | null> = {
  'RawBoy · Auto · Browser': { how: 'Pro · Auto · Browse · Pack', text: 'Switch between the modes (top left, or Ctrl+1 to Ctrl+4).' },
  'Tabs': { how: 'Sections', text: 'Light, Curve, Colour, Primaries, Detail, Portrait, Effects, LUT and Lens hold the sliders; click a name to open or close it. In a narrow window they are tabs: Light, Color, Detail, LUTs and Lens. A photo starts from its own saved edits, or as shot; Copy previous edits takes the last photo\'s.' },
  'Tab switch': { how: 'Dot, switch and Reset', text: 'A section with edits has an amber dot. Its switch turns them off and on again: the values are kept and the photo shows the defaults, to compare. Reset puts back this section only.' },
  'Histogram': { text: 'Above the sections: red, green and blue levels of the developed photo, with the share of crushed shadows (left) and clipped highlights (right). Click it to mark them blue and red on the photo.' },
  'Edits in sidecars': { text: 'About Auto; off at first. When on, Auto saves its edits of photos from here in the photos\' sidecars, and opening the folder again puts them back into Auto. Pro always saves its edits beside the photo.' },
  'Google Drive': null,
  'Safari, Firefox': null,
  'Export all': { text: 'Saves every photo into a folder you pick. While it runs, the elapsed time and an estimate of the time left show under the progress bar. Stop ends it after the current photo; saved ones stay.' },
  'Add, or drop files': { text: 'Repackages camera raws (ARW, RAF, CR3, NEF, ORF…) and DNGs as smaller DNGs. Folders are searched with everything in them; files that are only in the cloud are left out.' },
  'Pack to folder / Downloads': { text: 'Saves into a folder you pick, or into Downloads. Original files are never modified.' },
  'When done': { text: 'Shows a summary pop-up when packing finishes, and a notification when another window is in front.' },
};

/** What only the app's modes have. */
const OWN: Partial<Record<TabId, HelpSection[]>> = {
  pro: [{
    title: 'More keys',
    items: [
      { keys: ['F', 'Tab'], text: 'Photo only: hides the bar, the panel and the filmstrip, and brings them back; so does Esc. With the keyboard in a control, Tab moves to the next one.' },
      { keys: ['=', '-', '0'], text: 'Exposure up or down by 0.1 EV (with Shift 1/3 EV), or back to the photo\'s own.' },
      { keys: ['V'], text: 'Opens Masks.' },
      { keys: ['E'], text: 'Sends the photo to Auto with its edits (inside Masks: the eraser).' },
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
  browser: [{
    title: 'Where the photos are',
    items: [
      { how: 'The path at the top', text: 'The folder shown. Click it to open the folder in Explorer.' },
      { how: 'Right-click a photo', text: 'Show in Explorer: opens its folder with the photo selected (Ctrl+R for the current photo).' },
    ],
  }],
};

/** The help of the mode [tab]: the website's, corrected for the app, after the keys of the app's own [menus]. */
export function helpOf(tab: TabId, menus: Menu[]): { title: string; sections: HelpSection[] } {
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

/** The website's tabs whose section has another name. */
const SECTION_OF: Record<string, string> = { Color: 'Colour', LUTs: 'LUT' };

function corrected(item: HelpItem): HelpItem[] {
  const own = item.how == null ? undefined : OTHERWISE[item.how];
  if (own === null) return [];
  const text = item.text.replace('; remembered in this browser', '; remembered').replace(' (in the folder, Google Drive or the ZIP)', '').replace(/\b(Light|Color|Detail|LUTs|Lens) tab\b/g, (_, tab: string) => `${SECTION_OF[tab] ?? tab} section`);
  return [{ ...item, text, ...own }];
}

/** The menu's lines with keys that work in every mode or are the app's own; the rest are in the mode's [sections] already. */
function menuKeys(menus: Menu[], sections: HelpSection[]): HelpItem[] {
  const told = new Set(sections.flatMap((s) => s.items.flatMap((i) => i.keys ?? [])).map((k) => k.replace('Mod', 'Ctrl')));
  return menus.flatMap((m) => m.items).flatMap((i) =>
    i === 'separator' || !i.keys || !i.run || told.has(i.keys) ? [] : [{ keys: [i.keys], text: i.label.replace(/&(?!&)/g, '').replace(/…$/, '') }]);
}
