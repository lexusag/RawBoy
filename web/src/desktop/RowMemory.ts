import type { SharedBuffers, SharedRef } from '@rawboy/viewer/host-tauri';
import { call, sharedBuffers } from './photos';

/** How much rows may take up at once. One band always fits, however large. */
const MAX_BYTES = 256 * 2 ** 20;
/** Memory is kept for the next band, or the next photo of a batch. */
const KEEP_MS = 5000;

interface Block {
  id: number;
  length: number;
  buffer: ArrayBuffer;
}

/** Rows where the app can read them. */
export interface HeldRows {
  /** For the command. */
  rows: SharedRef;
  /** Once the command is done with them. */
  release(): void;
}

/**
 * Memory the page and the app both see, for rows on their way to the app (windows/src-tauri/src/rows.rs). As the body of a
 * command they take over a second for 24 MP.
 */
export class RowMemory {
  private free: Block[] = [];
  /** Of all blocks, free or not. */
  private bytes = 0;
  private waiting: (() => void)[] = [];
  private timer?: ReturnType<typeof setTimeout>;

  constructor(private readonly shared: SharedBuffers = sharedBuffers()) {}

  /** Copies [band], which is the caller's again. Waits while there is no room. */
  async hold(band: Uint16Array): Promise<HeldRows> {
    const block = await this.block(band.byteLength);
    new Uint16Array(block.buffer, 0, band.length).set(band);
    return { rows: { id: block.id, length: band.byteLength }, release: () => this.give(block) };
  }

  private async block(length: number): Promise<Block> {
    for (;;) {
      const fits = this.free.findIndex((b) => b.length >= length);
      if (fits >= 0) return this.free.splice(fits, 1)[0];
      while (this.free.length > 0 && this.bytes + length > MAX_BYTES) this.drop(this.free.shift()!);
      if (this.bytes === 0 || this.bytes + length <= MAX_BYTES) return this.make(length);
      await new Promise<void>((ok) => this.waiting.push(ok));
    }
  }

  private async make(length: number): Promise<Block> {
    this.bytes += length;
    try {
      const ref = await call<SharedRef>('row_memory', { length });
      return { id: ref.id, length, buffer: await this.shared.take(ref) };
    } catch (e) {
      this.bytes -= length;
      this.wake();
      throw e;
    }
  }

  private give(block: Block) {
    this.free.push(block);
    this.wake();
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.free.splice(0).forEach((b) => this.drop(b)), KEEP_MS);
  }

  private wake() {
    this.waiting.splice(0).forEach((ok) => ok());
  }

  private drop({ id, length, buffer }: Block) {
    this.bytes -= length;
    this.shared.release(buffer);
    void call('drop_row_memory', { id });
  }
}

let memory: RowMemory | null = null;

/** The page's: exports at the same time share its limit. */
export const rowMemory = () => (memory ??= new RowMemory());
