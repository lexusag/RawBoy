import { MenuHost, useMenu, type MenuItem } from '@rawboy/viewer/ui';
import type { ShellHost } from '@rawboy/viewer/host';
import { useMemo, useRef, type ReactNode } from 'react';
import { cleanSubfolder } from '../engine/export/Subfolder';
import { PackerApp, Row, Segmented, type PackerHost, type RowActions } from '../packer/PackerApp';
import { canPackAgain, type PackerStore, type PackItem } from '../packer/PackerStore';
import type { PackSettings } from '../packer/settings';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import { AppSwitcher, HelpButton } from '../ui/common/AppNav';
import { RAW_ACCEPT, pickOutputFolder } from '../ui/common/files';
import { rawsIn } from './packFiles';
import { pathOf } from './PlacedPacker';
import '../packer/packer.css';
import './desktop.css';

interface PackTabProps {
  store: PackerStore;
  shell: ShellHost;
  platform: DesktopPlatform;
  showMessage(text: string): void;
}

/** RawBoy Packer as the app's fourth mode. */
export function PackTab(props: PackTabProps) {
  return <MenuHost overPage><Pack {...props} /></MenuHost>;
}

function Pack({ store, shell, platform, showMessage }: PackTabProps) {
  const scroller = useRef<HTMLDivElement>(null);
  const menu = useMenu();
  const latest = useRef({ menu, showMessage });
  latest.current = { menu, showMessage };
  const host = useMemo<PackerHost>(() => {
    const reveal = (items: readonly PackItem[]) => {
      const [first] = items;
      if (!first) return;
      void platform.files.reveal(first.outPath ?? pathOf(first.file)).catch((e: Error) => latest.current.showMessage(`Couldn't show it in Explorer: ${e.message}`));
    };
    return {
      async pickFiles() {
        const extensions = RAW_ACCEPT.split(',').map((e) => e.slice(1));
        return rawsIn(platform.files, await shell.pickFiles([{ name: 'Raws', extensions }], { multiple: true }));
      },
      async pickFolder() {
        const folder = await shell.pickFolder();
        return rawsIn(platform.files, folder == null ? [] : [folder]);
      },
      placeSettings: (settings, change, running) => <PlaceSettings settings={settings} change={change} running={running} />,
      output: ({ outputFolder: root, subfolder, copySidecars, recycleSources }) => ({ kind: 'placed', root, subfolder, copySidecars, recycleSources }),
      reveal,
      openMenu: (event, items, actions) => latest.current.menu(event, menuOf(items, actions, () => reveal(items))),
      notify: (title, body) => void shell.notify(title, body),
      scroller,
    };
  }, [shell, platform]);
  return (
    <div className="editor">
      <header className="toolbar">
        <AppSwitcher />
        <span className="pack-space" />
        <HelpButton />
      </header>
      <div className="pack-scroller" ref={scroller}>
        <PackerApp store={store} host={host} />
      </div>
    </div>
  );
}

/** The right-click menu of [items], the Mac's. */
export function menuOf(items: readonly PackItem[], actions: RowActions, reveal: () => void): MenuItem[] {
  const has = (status: PackItem['status']) => items.some((it) => it.status === status);
  return [
    { label: 'Show in Explorer', run: reveal },
    ...(items.length === 1 && !items[0].onlineOnly ? [{ label: 'Preview', run: actions.preview }] : []),
    ...(has('error') ? [{ label: 'Retry', run: actions.retry }] : []),
    ...(items.some(canPackAgain) ? [{ label: 'Pack Again', run: actions.packAgain }] : []),
    ...(items.every((it) => it.status === 'packing') ? [] : [null, { label: 'Remove', run: actions.remove }]),
  ];
}

/** Where the DNGs go, and what happens to the raws. */
function PlaceSettings({ settings, change, running }: { settings: PackSettings; change: (patch: Partial<PackSettings>) => void; running: boolean }): ReactNode {
  const { outputFolder, subfolder, copySidecars, recycleSources } = settings;
  const choose = async () => {
    const folder = await pickOutputFolder().catch(() => null);
    if (folder) change({ outputFolder: folder.path });
  };
  const clean = cleanSubfolder(subfolder);
  const yesNo = (value: boolean, onChange: (value: boolean) => void) => (
    <Segmented<boolean> value={value} options={[{ value: false, label: 'No' }, { value: true, label: 'Yes' }]} onChange={onChange} />
  );
  return (
    <fieldset className="pack-place" disabled={running}>
      <Row
        label="Save to"
        hint={outputFolder == null ? 'Beside each raw. A file that is there is never overwritten: -1, -2… is added.' : 'The folders the raws came in are kept there. A file that is there is never overwritten: -1, -2… is added.'}
      >
        <Segmented<boolean>
          value={outputFolder != null}
          options={[{ value: false, label: 'Next to each file' }, { value: true, label: 'A folder…' }]}
          onChange={(isFolder) => (isFolder ? void choose() : change({ outputFolder: null }))}
        />
        {outputFolder != null && (
          <div className="pack-folder"><span title={outputFolder}>{outputFolder}</span> <button type="button" className="text" onClick={() => void choose()}>Change…</button></div>
        )}
      </Row>
      <Row label="Subfolder" hint={clean ? `Saved in a folder named “${clean}” there, made if it isn’t there yet.` : 'None. {date} is today’s date.'}>
        <input
          type="text" aria-label="Subfolder" value={subfolder} placeholder="None" maxLength={100} spellCheck={false} autoComplete="off"
          onChange={(e) => change({ subfolder: e.target.value })}
        />
      </Row>
      <Row label="Copy sidecars" hint="A raw’s XMP sidecar (ratings, edits) is copied beside its DNG, never over one that is there.">
        {yesNo(copySidecars, (v) => change({ copySidecars: v }))}
      </Row>
      <Row
        label="Move raws to the Recycle Bin"
        hint={recycleSources ? 'Each raw goes there once its DNG is written. Its sidecar stays.' : 'The raws stay where they are.'}
      >
        {yesNo(recycleSources, (v) => change({ recycleSources: v }))}
      </Row>
    </fieldset>
  );
}
