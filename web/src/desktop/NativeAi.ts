import type { SharedBuffers, SharedRef } from '@rawboy/viewer/host-tauri';
import { Channel } from '@tauri-apps/api/core';
import type { AiDenoiseProgress, AiDenoiseResult, AiProvider } from '../engine/retouch/AiDenoiser';
import type { AiDenoiseRun, AiHost } from '../engine/retouch/AiHost';
import { call, sharedBuffers } from './photos';
import { rowMemory, type RowMemory } from './RowMemory';

/** The networks on the graphics card, by the app's own ONNX Runtime (windows/src-tauri/src/ai.rs). */
export class NativeAi implements AiHost {
  readonly ready: Promise<{ graphics: boolean } | null>;
  private jobs = 0;

  constructor(private readonly shared: SharedBuffers = sharedBuffers(), private readonly memory: RowMemory = rowMemory()) {
    this.ready = call<{ graphics: boolean }>('ai').catch((e: unknown) => {
      console.warn('[ai] not in the app, the page runs the networks:', e);
      return null;
    });
  }

  denoise(pixels: Uint16Array, width: number, height: number, onProgress?: (p: AiDenoiseProgress) => void): AiDenoiseRun {
    const job = ++this.jobs;
    let cancel = () => {};
    const cancelled = new Promise<never>((_, no) => {
      cancel = () => no(new Error('cancelled'));
    });
    let running = false;
    let over = false;
    const run = async (): Promise<AiDenoiseResult> => {
      const t0 = performance.now();
      const { rows, release } = await this.memory.hold(pixels);
      try {
        if (over) throw new Error('cancelled');
        const progress = new Channel<AiDenoiseProgress>((p) => {
          if (!over) onProgress?.(p);
        });
        running = true;
        const done = await call<{ pixels: SharedRef; provider: AiProvider; tiles: number; milliseconds: number }>(
          'ai_denoise', { job, rows, width, height, progress },
        );
        const { provider, tiles, milliseconds } = done;
        console.info(`[ai] denoise: ${tiles} tiles, ${Math.round(milliseconds / tiles)} ms each (${provider})`);
        return { pixels: new Uint16Array(await this.copyOf(done.pixels)), elapsedMs: Math.round(performance.now() - t0), provider, tiles };
      } finally {
        running = false;
        release();
      }
    };
    const promise = Promise.race([run(), cancelled]).finally(() => (over = true));
    return {
      promise,
      cancel: () => {
        if (over) return;
        over = true;
        cancel();
        if (running) void call('ai_cancel', { job });
      },
    };
  }

  async depth(input: Float32Array<ArrayBuffer>, width: number, height: number) {
    const { rows, release } = await this.memory.hold(new Uint16Array(input.buffer));
    try {
      const { data, provider, milliseconds, ...size } = await call<{ width: number; height: number; data: SharedRef; provider: AiProvider; milliseconds: number }>(
        'ai_depth', { rows, width, height },
      );
      console.info(`[ai] depth: ${Math.round(milliseconds)} ms (${provider})`);
      return { ...size, data: new Float32Array(await this.copyOf(data)) };
    } finally {
      release();
    }
  }

  /** Not the shared memory itself: an export would keep that of every tile until the browser tidies up. */
  private async copyOf(ref: SharedRef): Promise<ArrayBuffer> {
    const buffer = await this.shared.take(ref);
    const copy = buffer.slice(0);
    this.shared.release(buffer);
    return copy;
  }
}
