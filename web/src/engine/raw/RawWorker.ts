import type { InitResult, OpenResult, Request } from '../../worker/protocol';
import { inWindowsApp } from '../util/windowsApp';

/** The Windows app notes a decoder request with no answer after this long in the console: the only trace of a hang. */
const SLOW_MS = 15_000;

/** What decodes photos and answers the requests of protocol.ts about them. */
export interface Decoder {
  readonly ready: Promise<InitResult>;
  /** How many photos it decodes at once by itself, once [ready]: RawBoy Auto then needs no workers beside it. */
  readonly lanes?: number;
  call<T>(req: Request, transfer?: Transferable[]): Promise<T>;
  /**
   * Decodes a file on disk without the page reading it; null when [call] has to open it. Only the Windows app's native
   * engine has it.
   */
  openPath?(path: string, options: { extraBlack: number; draft: boolean }): Promise<OpenResult | null>;
}

/** A decoder worker (WASM engine) and a promise-based call into it. */
export class RawWorker implements Decoder {
  private readonly worker = new Worker(new URL('../../worker/decoder.worker.ts', import.meta.url), { type: 'module' });
  private nextId = 1;
  private readonly pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();
  readonly ready: Promise<InitResult>;

  constructor() {
    this.worker.onmessage = (ev: MessageEvent<{ id: number; ok: boolean; result?: unknown; error?: string }>) => {
      const p = this.pending.get(ev.data.id);
      if (!p) return;
      this.pending.delete(ev.data.id);
      if (ev.data.ok) p.resolve(ev.data.result);
      else p.reject(new Error(ev.data.error));
    };
    const wasmBase = new URL('wasm/', document.baseURI).href;
    this.ready = this.send<InitResult>({ op: 'init', wasmBase });
  }

  private send<T>(req: Request, transfer: Transferable[] = []): Promise<T> {
    const id = this.nextId++;
    const answer = new Promise<T>((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject });
      this.worker.postMessage({ id, req }, transfer);
    });
    return inWindowsApp() ? this.noted(req.op, answer) : answer;
  }

  /** [answer], with the start and each photo's decode timed in the console, and any request that gets no answer. */
  private async noted<T>(op: Request['op'], answer: Promise<T>): Promise<T> {
    const t0 = performance.now();
    const slow = setTimeout(() => console.warn(`[decoder] ${op}: no answer after ${SLOW_MS / 1000} s`), SLOW_MS);
    try {
      return await answer;
    } finally {
      clearTimeout(slow);
      if (op === 'init' || op === 'open') console.info(`[decoder] ${op}: ${Math.round(performance.now() - t0)} ms`);
    }
  }

  async call<T>(req: Request, transfer: Transferable[] = []): Promise<T> {
    await this.ready;
    return this.send<T>(req, transfer);
  }
}

let instance: Decoder | null = null;
/** The page's decoder: open photos, export, previews. */
export const rawWorker = (): Decoder => (instance ??= new RawWorker());

/** Puts another decoder in the place of the page's worker, before anything uses it: the Windows app. */
export function setRawWorker(decoder: Decoder) {
  instance = decoder;
}

/**
 * How many photos RawBoy Auto analyses at once, each on its own decoder worker ([analysisWorker]): about one per three
 * cores on a computer, up to 3. A draft decode of a 50 MP raw holds about 0.5 GB in its worker's heap for good (WASM
 * memory doesn't shrink), so phones and devices reporting under 8 GB keep the one page worker.
 */
export function analysisLanes(): number {
  if (instance?.lanes) return instance.lanes;
  const cores = navigator.hardwareConcurrency || 2;
  const memory = (navigator as Navigator & { deviceMemory?: number }).deviceMemory;
  const phone = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches && !matchMedia('(any-pointer: fine)').matches;
  if (phone || (memory !== undefined && memory < 8) || typeof Worker === 'undefined') return 1;
  return Math.max(1, Math.min(3, Math.floor(cores / 3)));
}

const analysisPool: RawWorker[] = [];
/**
 * Lane [lane]'s decoder worker ([analysisLanes]): undefined (the page's decoder) when there's one lane or it takes several
 * photos at once itself, else workers of their own, so analyses run beside each other and beside the open photo's decode.
 */
export function analysisWorker(lane: number, lanes: number): RawWorker | undefined {
  if (lanes <= 1 || instance?.lanes) return undefined;
  return (analysisPool[lane] ??= new RawWorker());
}
