/// <reference lib="webworker" />
import { AudioSample, AudioSampleSource, BufferTarget, CanvasSource, Mp4OutputFormat, Output, QUALITY_HIGH, StreamTarget, canEncodeAudio } from 'mediabunny';
import { pickCodec, qualityOf, type ExportCodec, type QualityPreset } from './exportOptions';
import { RbrawFile } from './rbraw';
import { VideoRenderer, rawOutputSize, type VideoGrade } from './render';
import { readWav } from './wav';

/**
 * Exports a RAW take (`take.rbraw` + `take.wav`, e.g. straight from the SSD it was recorded on): reads one frame at a
 * time, develops and grades it with the same shaders as the preview, and encodes it with the take's sound lined up
 * to frame 0. Written straight into [out] when the page has a file handle for it (nothing of the clip is held in
 * memory), else into a buffer that the page downloads.
 */
export interface RawExportRequest {
  rbraw: File;
  wav: File | null;
  grade: VideoGrade;
  codec: ExportCodec;
  quality: QualityPreset;
  /** 2x2 binned, half size (a 4K take → 1080p), else the take's full size. */
  half: boolean;
  out: FileSystemFileHandle | null;
}
export type RawExportMessage =
  | { type: 'progress'; progress: number }
  | { type: 'done'; buffer: ArrayBuffer | null; codec: ExportCodec; fellBack: boolean; audio: boolean; frames: number }
  | { type: 'error'; message: string }
  | { type: 'canceled' };

let canceled = false;
const post = (m: RawExportMessage, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(m, transfer);

self.onmessage = async (e: MessageEvent<RawExportRequest | { cancel: true }>) => {
  if ('cancel' in e.data) {
    canceled = true;
    return;
  }
  const { rbraw, wav, grade, codec: wanted, quality, half, out } = e.data;
  let writable: FileSystemWritableFileStream | null = null;
  let output: Output | null = null;
  try {
    const take = await RbrawFile.open(rbraw);
    if (take.frameCount === 0) throw new Error('The take has no frames.');
    const h = take.header;
    const [w, hh] = rawOutputSize(h, half);
    const codec = await pickCodec(wanted, w, hh);
    if (!codec) throw new Error(`This browser cannot encode H.264 or HEVC at ${w} × ${hh}.`);
    const audio = wav ? await readWav(wav, h.audioOffsetUs).catch(() => null) : null;
    let audioCodec: 'aac' | 'opus' | null = null;
    for (const c of ['aac', 'opus'] as const) {
      if (!audio || audioCodec) break;
      if (await canEncodeAudio(c, { numberOfChannels: audio.channels, sampleRate: audio.sampleRate }).catch(() => false)) audioCodec = c;
    }

    const canvas = new OffscreenCanvas(w, hh);
    const renderer = new VideoRenderer(canvas);
    writable = out ? await out.createWritable() : null;
    const target = writable ? new StreamTarget(writable as unknown as WritableStream, { chunked: true }) : new BufferTarget();
    output = new Output({ format: new Mp4OutputFormat(), target });
    const video = new CanvasSource(canvas, { codec, quality: qualityOf(quality) });
    output.addVideoTrack(video, { frameRate: take.fps });
    let sound: AudioSampleSource | null = null;
    if (audio && audioCodec) {
      sound = new AudioSampleSource({ codec: audioCodec, quality: QUALITY_HIGH });
      output.addAudioTrack(sound);
    }
    await output.start();

    // Sound goes in up to half a second ahead of the pictures, so the muxer can interleave without holding much.
    const audioFrames = audio ? audio.samples.length / audio.channels : 0;
    let audioAt = 0;
    const feedAudio = async (untilSec: number) => {
      if (!audio || !sound) return;
      const until = Math.min(audioFrames, Math.ceil(untilSec * audio.sampleRate));
      while (audioAt < until) {
        const n = Math.min(until - audioAt, audio.sampleRate);
        const sample = new AudioSample({
          data: audio.samples.subarray(audioAt * audio.channels, (audioAt + n) * audio.channels),
          format: 's16',
          numberOfChannels: audio.channels,
          sampleRate: audio.sampleRate,
          timestamp: audioAt / audio.sampleRate,
        });
        await sound.add(sample);
        sample.close();
        audioAt += n;
      }
    };

    const raw = new Uint16Array(h.width * h.height);
    const frameDur = 1 / take.fps;
    // Read ahead one frame while the last one is developed and encoded (the drive is the slow part).
    let next = take.readFrame(0, raw);
    for (let i = 0; i < take.frameCount; i++) {
      if (canceled) throw Object.assign(new Error('canceled'), { name: 'ConversionCanceledError' });
      const f = await next;
      renderer.drawRaw(f, h, half, grade, i); // uploads [raw], so the next read may reuse it
      if (i + 1 < take.frameCount) next = take.readFrame(i + 1, raw);
      const t = take.timeOf(i);
      const dur = i + 1 < take.frameCount ? Math.max(take.timeOf(i + 1) - t, frameDur / 2) : frameDur;
      await video.add(t, dur);
      await feedAudio(t + 0.5);
      post({ type: 'progress', progress: (i + 1) / take.frameCount });
    }
    await feedAudio(take.durationSec);
    await output.finalize();
    const buffer = target instanceof BufferTarget ? target.buffer : null;
    post({ type: 'done', buffer, codec, fellBack: codec !== wanted, audio: !!sound, frames: take.frameCount }, buffer ? [buffer] : []);
  } catch (err) {
    await output?.cancel().catch(() => {});
    await writable?.abort().catch(() => {});
    if (err instanceof Error && err.name === 'ConversionCanceledError') post({ type: 'canceled' });
    else post({ type: 'error', message: err instanceof Error ? err.message : String(err) });
  } finally {
    canceled = false;
  }
};
