import type { ShellHost } from '@rawboy/viewer/host';
import { runProgress, type PackerStore } from '../packer/PackerStore';
import type { AutoStore } from '../ui/auto/AutoStore';
import type { ProStore } from '../ui/pro/ProStore';
import type { ProBatchExport } from './ProBatchExport';

/** What can take long. */
export interface Work {
  pro: { readonly state: Pick<ProStore['state'], 'message'> };
  auto: Pick<AutoStore, 'subscribe'> & { readonly state: Pick<AutoStore['state'], 'export' | 'message'> };
  /** The photos picked in Pro's filmstrip. */
  batch: Pick<ProBatchExport, 'subscribe' | 'progress'>;
  packer: Pick<PackerStore, 'subscribe' | 'getState'>;
}

/**
 * Shows on the taskbar button how far batch exports and packing are, and notifies when an export of several photos ends behind another
 * window. Each kind of export is followed by itself, as they and a Pack run can go on at once; the Packer tells of its end itself.
 * Returns what ends this.
 */
export function followWork(shell: Pick<ShellHost, 'setProgress' | 'notify'>, { pro, auto, batch, packer }: Work, isInFront = () => document.hasFocus()): () => void {
  let shown: number | null = null;
  const exports = [
    { title: 'RawBoy: export finished', progress: () => batch.progress, message: () => pro.state.message, total: 0 },
    { title: 'RawBoy Auto: export finished', progress: () => auto.state.export, message: () => auto.state.message, total: 0 },
  ];
  const look = () => {
    const going = batch.progress ?? auto.state.export;
    const pack = packer.getState();
    const fraction = going ? (going.done + going.current) / going.total : pack.running ? runProgress(pack).fraction : null;
    const percent = fraction == null ? null : Math.round(fraction * 100);
    if (percent !== shown) {
      shown = percent;
      void shell.setProgress(percent == null ? null : percent / 100);
    }
    for (const one of exports) {
      const before = one.total;
      one.total = one.progress()?.total ?? 0;
      if (before > 1 && !one.total && !isInFront()) void shell.notify(one.title, one.message() ?? '');
    }
  };
  const stops = [auto, batch, packer].map((store) => store.subscribe(look));
  return () => stops.forEach((stop) => stop());
}
