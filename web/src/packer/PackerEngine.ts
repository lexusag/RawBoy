import type { Folder } from '../platform/platform';
import { localFolder, saveBlob } from '../ui/common/files';
import type { PackInfo, PackOptions, PackerRequest } from './protocol';

export interface EngineInitResult {
  dngSdk: boolean;
  threads: boolean;
}

/** Where packed files go: a folder (where the browser can write to one) or the browser's downloads. */
export type Output = { kind: 'folder'; folder: Folder } | { kind: 'downloads' };

export interface Packed {
  name: string;
  size: number;
  info: PackInfo;
}

/** What reads and packs files: a WebAssembly worker, or the Windows app's native engine (src/desktop/NativePacker.ts). */
export interface PackerEngine {
  readonly ready: Promise<EngineInitResult>;
  /** What the file is, without decoding the picture. */
  inspect(file: File): Promise<PackInfo>;
  /** Packs [file] into [output] under the first free name from [nameFor] (counter 0, 1, ...). */
  pack(file: File, options: PackOptions, output: Output, nameFor: (counter: number) => string): Promise<Packed>;
  terminate(): void;
}

/** A packer worker (WASM engine with the DNG SDK) and a promise-based call into it. Packs one file at a time. */
export class PackerWorker implements PackerEngine {
  private readonly worker = new Worker(new URL('../worker/packer.worker.ts', import.meta.url), { type: 'module' });
  private nextId = 1;
  private readonly pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();
  readonly ready: Promise<EngineInitResult>;

  constructor() {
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

  async pack(file: File, options: PackOptions, output: Output, nameFor: (counter: number) => string): Promise<Packed> {
    const { dng, info } = await this.call<{ dng: Uint8Array; info: PackInfo }>({ op: 'pack', bytes: await file.arrayBuffer(), options });
    const blob = new Blob([dng as BlobPart], { type: 'image/x-adobe-dng' });
    let name = nameFor(0);
    if (output.kind === 'folder') name = await localFolder(output.folder).write(nameFor, blob);
    else saveBlob(name, blob);
    return { name, size: dng.byteLength, info };
  }

  terminate() {
    this.worker.terminate();
  }
}
