/// <reference lib="webworker" />
import { ALL_FORMATS, BlobSource, BufferTarget, CanvasSink, Conversion, Input, Mp4OutputFormat, Output } from 'mediabunny';
import { pickCodec, qualityOf, type ExportCodec, type QualityPreset } from './exportOptions';
import { VideoRenderer, type VideoGrade } from './render';
import { STAB_ZOOM, StabAnalyzer, analysisSize, toGrey } from './stab';

/**
 * Fast export: decodes the clip with WebCodecs, grades every frame with the same shader as the preview on an
 * OffscreenCanvas and encodes the result, as fast as the decoder and encoder go and without drawing anything on
 * screen. The clip's audio is copied over untouched.
 */
export interface ExportRequest {
  file: File;
  grade: VideoGrade;
  codec: ExportCodec;
  quality: QualityPreset;
  /** Seconds into the clip to export from and to (whole clip when omitted). */
  start?: number;
  end?: number;
  /** Measure the picture's motion first (a second pass over the range), then shift each frame onto the smoothed path. */
  stabilize?: boolean;
}
export type ExportMessage =
  | { type: 'progress'; progress: number; phase?: 'analysing' | 'exporting' }
  | { type: 'done'; buffer: ArrayBuffer; codec: ExportCodec; fellBack: boolean }
  | { type: 'error'; message: string }
  | { type: 'canceled' };

let conversion: Conversion | null = null;
let canceled = false;
const post = (m: ExportMessage, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(m, transfer);

self.onmessage = async (e: MessageEvent<ExportRequest | { cancel: true }>) => {
  if ('cancel' in e.data) {
    canceled = true;
    await conversion?.cancel();
    return;
  }
  const { file, grade, codec: wanted, quality, start, end, stabilize } = e.data;
  try {
    const input = new Input({ source: new BlobSource(file), formats: ALL_FORMATS });
    const track = await input.getPrimaryVideoTrack();
    if (!track) throw new Error('No video track in this file.');
    const codec = await pickCodec(wanted, track.displayWidth, track.displayHeight);
    if (!codec) throw new Error('This browser cannot encode H.264 or HEVC video.');
    const canvas = new OffscreenCanvas(track.displayWidth, track.displayHeight);
    const renderer = new VideoRenderer(canvas);
    const output = new Output({ format: new Mp4OutputFormat(), target: new BufferTarget() });
    let frame = 0;

    // Stabilisation pass: grey copies of every frame in the range, their motion, then one shift per frame.
    let stab: { x: Float32Array; y: Float32Array } | null = null;
    if (stabilize) {
      const [aw, ah] = analysisSize(track.displayWidth, track.displayHeight);
      const sink = new CanvasSink(track, { width: aw, height: ah, fit: 'fill' });
      const analyzer = new StabAnalyzer(aw, ah);
      const from = start ?? 0;
      const to = end ?? (await input.computeDuration());
      let first = -1, last = 0;
      for await (const { canvas, timestamp } of sink.canvases(from, end)) {
        if (canceled) throw Object.assign(new Error('canceled'), { name: 'ConversionCanceledError' });
        const ctx = (canvas as OffscreenCanvas).getContext('2d', { willReadFrequently: true }) as OffscreenCanvasRenderingContext2D;
        analyzer.add(toGrey(ctx.getImageData(0, 0, aw, ah).data, aw, ah));
        if (first < 0) first = timestamp;
        last = timestamp;
        post({ type: 'progress', progress: Math.min(1, (timestamp - from) / Math.max(1e-6, to - from)), phase: 'analysing' });
      }
      const n = analyzer.shifts.length;
      if (n > 1) stab = analyzer.finish((n - 1) / Math.max(1e-6, last - first));
    }

    conversion = await Conversion.init({
      input,
      output,
      trim: start !== undefined || end !== undefined ? { start, end } : undefined,
      video: {
        codec,
        quality: qualityOf(quality),
        forceTranscode: true,
        processedWidth: track.displayWidth,
        processedHeight: track.displayHeight,
        process: (sample) => {
          const f = sample.toVideoFrame();
          if (stab) {
            const i = Math.min(stab.x.length - 1, frame);
            renderer.stab = { x: stab.x[i], y: stab.y[i], zoom: STAB_ZOOM };
          }
          renderer.draw(f, f.displayWidth, f.displayHeight, grade, frame++);
          f.close();
          return canvas;
        },
      },
    });
    if (!conversion.isValid) throw new Error('This browser cannot convert that clip (no decoder or encoder for it).');
    conversion.onProgress = (progress) => post({ type: 'progress', progress, phase: 'exporting' });
    await conversion.execute();
    const buffer = (output.target as BufferTarget).buffer!;
    post({ type: 'done', buffer, codec, fellBack: codec !== wanted }, [buffer]);
  } catch (err) {
    if (err instanceof Error && err.name === 'ConversionCanceledError') post({ type: 'canceled' });
    else post({ type: 'error', message: err instanceof Error ? err.message : String(err) });
  } finally {
    conversion = null;
    canceled = false;
  }
};
