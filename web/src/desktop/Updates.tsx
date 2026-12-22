import type { QuitQuestion } from '@rawboy/viewer/host';
import { useSyncExternalStore } from 'react';

/** What `check()` of Tauri's updater finds. It has verified the signature by the time [download] ends. */
export interface FoundUpdate {
  version: string;
  download(onEvent?: (e: { event: string; data?: { contentLength?: number; chunkLength?: number } }) => void): Promise<void>;
  /** Runs the installer, which closes the app and starts the new one. */
  install(): Promise<void>;
}

export type UpdateState =
  | { step: 'none' }
  /** An answer to "Check for Updates…". */
  | { step: 'message'; text: string }
  | { step: 'offered'; version: string; problem?: string }
  | { step: 'loading'; version: string; percent: number | null }
  | { step: 'installing'; version: string };

/** Newer versions of the app: looked for as it starts and from the Help menu, installed only when asked. */
export class Updates {
  state: UpdateState = { step: 'none' };
  private found: FoundUpdate | null = null;
  private downloaded = false;
  private looking = false;
  private readonly listeners = new Set<() => void>();

  constructor(
    private readonly check: () => Promise<FoundUpdate | null>,
    private readonly whatWouldBeLost: () => Promise<QuitQuestion | null>,
  ) {}

  subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => void this.listeners.delete(listener);
  };

  /** [asked]: from the menu, so the answer is shown even when there is nothing, or no connection. */
  async look(asked = false) {
    if (this.looking || this.state.step === 'loading' || this.state.step === 'installing') return;
    this.looking = true;
    if (asked) this.show({ step: 'message', text: 'Looking for updates…' });
    try {
      if (!this.downloaded) this.found = await this.check();
      if (this.found) this.show({ step: 'offered', version: this.found.version });
      else if (asked) this.show({ step: 'message', text: 'This is the newest version.' });
    } catch (e) {
      console.info('No answer about updates:', e);
      if (asked) this.show({ step: 'message', text: 'Couldn’t check for updates. Try again later.' });
    } finally {
      this.looking = false;
    }
  }

  async install() {
    const update = this.found;
    if (!update || this.state.step !== 'offered') return;
    const { version } = update;
    try {
      if (!this.downloaded) {
        let total = 0;
        let read = 0;
        this.show({ step: 'loading', version, percent: null });
        await update.download(({ data }) => {
          total = data?.contentLength ?? total;
          read += data?.chunkLength ?? 0;
          const percent = total ? Math.min(100, Math.round((read / total) * 100)) : null;
          if (this.state.step === 'loading' && percent !== this.state.percent) this.show({ step: 'loading', version, percent });
        });
        this.downloaded = true;
      }
      // The installer closes the app without the question the close button asks.
      const lost = await this.whatWouldBeLost();
      if (lost) return this.show({ step: 'offered', version, problem: lost.message });
      this.show({ step: 'installing', version });
      await update.install();
    } catch (e) {
      console.warn('The update failed', e);
      this.show({ step: 'offered', version, problem: 'The update couldn’t be installed.' });
    }
  }

  dismiss = () => this.show({ step: 'none' });

  private show(state: UpdateState) {
    this.state = state;
    this.listeners.forEach((l) => l());
  }
}

export function UpdateOffer({ updates }: { updates: Updates }) {
  const state = useSyncExternalStore(updates.subscribe, () => updates.state);
  if (state.step === 'none') return null;
  return (
    <div className="update-banner" role="status">
      <span>{textOf(state)}</span>
      {state.step === 'offered' && <button type="button" className="primary" onClick={() => void updates.install()}>{state.problem ? 'Try Again' : 'Update and Restart'}</button>}
      {(state.step === 'offered' || state.step === 'message') && (
        <button type="button" className="text" onClick={updates.dismiss}>{state.step === 'offered' ? 'Later' : 'Close'}</button>
      )}
    </div>
  );
}

function textOf(state: Exclude<UpdateState, { step: 'none' }>): string {
  switch (state.step) {
    case 'message': return state.text;
    case 'offered': return state.problem ?? `RawBoy Desktop ${state.version} is available.`;
    case 'loading': return `Downloading ${state.version}${state.percent == null ? '…' : `: ${state.percent}%`}`;
    case 'installing': return `Installing ${state.version}…`;
  }
}
