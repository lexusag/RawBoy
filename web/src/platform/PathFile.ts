import type { FileHost } from '@rawboy/viewer/host';

/**
 * Part of a file on disk that is read only when something asks for it, as the browser's own files are: a batch holds
 * hundreds of raws. What the browser itself would read (createImageBitmap, object URLs, workers) needs [arrayBuffer] first:
 * to it, this is an empty Blob.
 */
class PathBlob extends Blob {
  constructor(private readonly host: FileHost, private readonly path: string, private readonly start: number, private readonly length: number, private readonly kind = '') {
    super();
  }

  override get size() {
    return this.length;
  }

  override get type() {
    return this.kind;
  }

  override async arrayBuffer(): Promise<ArrayBuffer> {
    return this.length === 0 ? new ArrayBuffer(0) : (await this.host.readRange(this.path, this.start, this.length)).buffer;
  }

  override async text(): Promise<string> {
    return new TextDecoder().decode(await this.arrayBuffer());
  }

  override stream(): ReadableStream<Uint8Array<ArrayBuffer>> {
    return streamOf(this);
  }

  override slice(start?: number, end?: number, type?: string): Blob {
    const [from, to] = range(this.length, start, end);
    return new PathBlob(this.host, this.path, this.start + from, to - from, type);
  }
}

/** The file at [path] as the engine takes it. The same rules as [PathBlob]'s. */
export class PathFile extends File {
  private constructor(private readonly host: FileHost, readonly path: string, private readonly length: number, lastModified: number) {
    super([], host.paths.name(path), { lastModified });
  }

  static async open(host: FileHost, path: string): Promise<PathFile> {
    const { size, modified } = await host.stat(path);
    return new PathFile(host, path, size ?? 0, modified ?? 0);
  }

  override get size() {
    return this.length;
  }

  override async arrayBuffer(): Promise<ArrayBuffer> {
    return (await this.host.readFile(this.path)).buffer;
  }

  override async text(): Promise<string> {
    return new TextDecoder().decode(await this.arrayBuffer());
  }

  override stream(): ReadableStream<Uint8Array<ArrayBuffer>> {
    return streamOf(this);
  }

  override slice(start?: number, end?: number, type?: string): Blob {
    const [from, to] = range(this.length, start, end);
    return new PathBlob(this.host, this.path, from, to - from, type);
  }
}

/** Blob.slice's bounds: negative ones count from the end. */
function range(size: number, start = 0, end = size): [number, number] {
  const at = (n: number) => (n < 0 ? Math.max(0, size + n) : Math.min(n, size));
  return [at(start), Math.max(at(start), at(end))];
}

const streamOf = (blob: Blob) => new ReadableStream<Uint8Array<ArrayBuffer>>({
  async pull(controller) {
    controller.enqueue(new Uint8Array(await blob.arrayBuffer()));
    controller.close();
  },
});

/** [blob] for what the browser reads itself: read into memory if it is (part of) a file on disk, else as it is. */
export async function inMemory(blob: Blob): Promise<Blob> {
  if (!(blob instanceof PathFile || blob instanceof PathBlob)) return blob;
  return new Blob([await blob.arrayBuffer()], { type: blob.type });
}
