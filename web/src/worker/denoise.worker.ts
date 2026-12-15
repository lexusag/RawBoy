/// <reference lib="webworker" />
// Runs tiled RawNIND AI denoising (AiDenoiser.denoiseHere) off the main thread, serialised with per-job cancellation.
import { denoiseHere, releaseAiDenoiseSession } from '../engine/retouch/AiDenoiser';

type WorkerIn =
  | { type: 'run'; id: number; pixels: Uint16Array; width: number; height: number; baseUrl: string }
  | { type: 'cancel'; id: number }
  | { type: 'release' };

const cancelled = new Set<number>();
let queue: Promise<void> = Promise.resolve();

self.onmessage = (ev: MessageEvent<WorkerIn>) => {
  const msg = ev.data;
  if (msg.type === 'cancel') {
    cancelled.add(msg.id);
    return;
  }
  if (msg.type === 'release') {
    queue = queue
      .then(async () => {
        await releaseAiDenoiseSession();
        self.postMessage({ type: 'released' });
        self.close();
      })
      .catch(() => {
        self.postMessage({ type: 'released' });
        self.close();
      });
    return;
  }
  const { id, pixels, width, height, baseUrl } = msg;
  const run = queue.then(async () => {
    if (cancelled.has(id)) {
      cancelled.delete(id);
      return;
    }
    try {
      const res = await denoiseHere(
        pixels,
        width,
        height,
        baseUrl,
        (p) => {
          if (!cancelled.has(id)) {
            self.postMessage({ id, type: 'progress', done: p.done, total: p.total, provider: p.provider });
          }
        },
        () => cancelled.has(id),
      );
      if (cancelled.has(id)) {
        cancelled.delete(id);
        return;
      }
      self.postMessage(
        { id, type: 'done', pixels: res.pixels, elapsedMs: res.elapsedMs, provider: res.provider, tiles: res.tiles },
        [res.pixels.buffer],
      );
    } catch (e) {
      if (cancelled.has(id)) {
        cancelled.delete(id);
        return;
      }
      self.postMessage({ id, type: 'error', error: e instanceof Error ? e.message : String(e) });
    }
  });
  queue = run.catch(() => undefined);
};
