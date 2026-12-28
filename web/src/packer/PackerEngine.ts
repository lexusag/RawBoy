import type { Folder } from '../platform/platform';
import { localFolder, saveBlob } from '../ui/common/files';
import type { PackInfo, PackOptions, PackerRequest } from './protocol';

export interface EngineInitResult {
  dngSdk: boolean;
  threads: boolean;
}

/**
 * Where packed files go: a folder (where the browser can write to one), the browser's downloads, or, in the Windows app, a place
 * that depends on each file (src/desktop/PlacedPacker.ts).
 */
export type Output = { kind: 'folder'; folder: Folder } | { kind: 'downloads' } | {
  kind: 'placed';
  /** The folder's path; null: each beside its raw. */
  root: string | null;
  /** As typed: a folder made where the files would be otherwise; '': none. */
  subfolder: string;
  copySidecars: boolean;
  recycleSources: boolean;
};

export interface Packed {
  name: string;
  size: number;
  info: PackInfo;
  /** Where it is, if that is known. */
  path?: string;
  /** The DNG itself, where it can be read again. */
  dng?: File;
  /** The raw isn't where it was any more: it went into the Recycle Bin. */
  recycled?: boolean;
  /** What didn't work beside the packing itself, for the list. */
  notes?: string[];
}

/** About one file while it is packed; an engine may not know about any of it. */
export interface PackRunning {
  /** Stops it: nothing is written, and `pack` rejects with an `AbortError`. Once the DNG has its name, the file counts as packed. */
  signal?: AbortSignal;
  /** 0 to 1. */
  onProgress?: (fraction: number) => void;
  /** The names of the folders the file came in, for an output that keeps them. */
  under?: readonly string[];
}

/** The file is only a placeholder of a cloud sync folder: reading it would download it. */
export class OnlineOnlyError extends Error {
  constructor() {
    super('Online only: download it first');
  }
}

/** What reads and packs files: a WebAssembly worker, or the Windows app's native engine (src/desktop/NativePacker.ts). */
export interface PackerEngine {
  readonly ready: Promise<EngineInitResult>;
  /** What the file is, without decoding the picture. */
  inspect(file: File): Promise<PackInfo>;
  /** Packs [file] into [output] under the first free name from [nameFor] (counter 0, 1, ...). */
  pack(file: File, options: PackOptions, output: Output, nameFor: (counter: number) => string, running?: PackRunning): Promise<Packed>;
  terminate(): void;
}

/** A packer worker (WASM engine with the DNG SDK) and a promise-based call into it. Packs one file at a time. */
export class PackerWorker implements PackerEngine {
  private readonly worker = new Worker(new URL('../worker/packer.worker.ts', import.meta.url), { type: 'module' });
  private nextId = 1;
  private readonly pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();
  readonly ready: Promise<EngineInitResult>;

  /** [stops]: gives a file up when asked to. Else it is packed to its end and written, as the web page's "Stop after these" says. */
  constructor(private readonly stops = false) {
    this.worker.onmessage = (ev: MessageEvent<{ id: number; ok: boolean; result?: unknown; error?: string }>) => {
      const p = this.pending.get(ev.data.id);
      if (!p) return;
      this.pending.delete(ev.data.id);
      if (ev.data.ok) p.resolve(ev.data.result);
      else p.reject(new Error(ev.data.error));
    };
    this.worker.onerror = (ev) => {
      for (const p of this.pending.values()) p.reject(new Error(ev.message || 'The packer stopped (out of memory?)'));
      this.pending.clear();
    };
    this.ready = this.send<EngineInitResult>({ op: 'init', wasmBase: new URL('wasm/', document.baseURI).href });
  }

  private send<T>(req: PackerRequest, transfer: Transferable[] = []): Promise<T> {
    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject });
      this.worker.postMessage({ id, req }, transfer);
    });
  }

  private async call<T>(req: PackerRequest & { bytes: ArrayBuffer }): Promise<T> {
    await this.ready;
    return this.send<T>(req, [req.bytes]);
  }

  async inspect(file: File): Promise<PackInfo> {
    return this.call({ op: 'inspect', bytes: await file.arrayBuffer() });
  }

  async pack(file: File, options: PackOptions, output: Output, nameFor: (counter: number) => string, { signal }: PackRunning = {}): Promise<Packed> {
    const { dng, info } = await this.call<{ dng: Uint8Array; info: PackInfo }>({ op: 'pack', bytes: await file.arrayBuffer(), options });
    const blob = new Blob([dng as BlobPart], { type: 'image/x-adobe-dng' });
    // The worker can't be interrupted, but what it made needn't be written.
    if (this.stops) signal?.throwIfAborted();
    let name = nameFor(0);
    if (output.kind === 'folder') name = await localFolder(output.folder).write(nameFor, blob);
    else saveBlob(name, blob);
    return { name, size: dng.byteLength, info };
  }

  terminate() {
    this.worker.terminate();
  }
}
