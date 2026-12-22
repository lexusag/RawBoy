import { useMemo, useRef } from 'react';
import type { ShellHost } from '@rawboy/viewer/host';
import { PackerApp, type PackerHost } from '../packer/PackerApp';
import type { PackerStore } from '../packer/PackerStore';
import type { DesktopPlatform } from '../platform/DesktopPlatform';
import { AppSwitcher, HelpButton } from '../ui/common/AppNav';
import { RAW_ACCEPT } from '../ui/common/files';
import { rawsIn } from './packFiles';
import '../packer/packer.css';
import './desktop.css';

/** RawBoy Packer as the app's fourth mode. */
export function PackTab({ store, shell, platform }: { store: PackerStore; shell: ShellHost; platform: DesktopPlatform }) {
  const scroller = useRef<HTMLDivElement>(null);
  const host = useMemo<PackerHost>(() => ({
    async pickFiles() {
      const extensions = RAW_ACCEPT.split(',').map((e) => e.slice(1));
      return rawsIn(platform.files, await shell.pickFiles([{ name: 'Raws', extensions }], { multiple: true }));
    },
    async pickFolder() {
      const folder = await shell.pickFolder();
      return rawsIn(platform.files, folder == null ? [] : [folder]);
    },
    notify: (title, body) => void shell.notify(title, body),
    scroller,
  }), [shell, platform]);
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
