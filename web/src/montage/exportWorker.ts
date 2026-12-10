/// <reference lib="webworker" />
import { ALL_FORMATS, AudioSample, AudioSampleSource, BlobSource, BufferTarget, CanvasSink, CanvasSource, Input, Mp4OutputFormat, Output, getFirstEncodableAudioCodec, type WrappedCanvas } from 'mediabunny';
import { pickCodec, qualityOf, type ExportCodec, type QualityPreset } from '../video/exportOptions';
import { VideoRenderer, type VideoGrade } from '../video/render';
import { drawFrame, drawTitle, type Picture } from './compose';
import { loadPhoto } from './media';
import type { MontagePlan, Segment } from './plan';
import { frameSpan, musicGain, photoLoadSide } from './timing';

/**
 * Renders the montage frame by frame off screen and encodes it to MP4 with the music: photos are loaded shortly
 * before their shot and dropped after it, clips are decoded only for the frames shown, so memory stays at a few
 * pictures whatever the montage's length.
 */
export interface MontageExportRequest {
  files: File[];
  kinds: ('photo' | 'clip')[];
  plan: MontagePlan;
  title: string;
  /** null: no grade (the pictures as they are). */
  grade: VideoGrade | null;
  codec: ExportCodec;
  quality: QualityPreset;
  fps: number;
  /** The music, planar PCM. */
  audio: { channels: Float32Array[]; sampleRate: number } | null;
}
export type MontageExportMessage =
  | { type: 'progress'; progress: number }
  | { type: 'done'; buffer: ArrayBuffer; codec: ExportCodec; fellBack: boolean; seconds: number }
  | { type: 'error'; message: string }
  | { type: 'canceled' };

let canceled = false;
const post = (m: MontageExportMessage, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(m, transfer);

/** How far ahead of a shot its photo starts loading, seconds. */
const LOOKAHEAD = 3;

interface ClipState {
  input: Input;
  frames: AsyncGenerator<WrappedCanvas | null, void, unknown>;
  last: Picture | null;
}

self.onmessage = async (e: MessageEvent<MontageExportRequest | { cancel: true }>) => {
  if ('cancel' in e.data) {
    canceled = true;
    return;
  }
  const req = e.data;
  const { plan, fps } = req;
  const t0 = performance.now();
  const photos = new Map<number, Promise<ImageBitmap>>();
  const clips = new Map<Segment, ClipState>();
  try {
    const codec = await pickCodec(req.codec, plan.width, plan.height);
    if (!codec) throw new Error('This browser cannot encode H.264 or HEVC video.');
    const comp = new OffscreenCanvas(plan.width, plan.height);
    const ctx = comp.getContext('2d')!;
    const graded = req.grade && req.grade.mode !== 0 ? new OffscreenCanvas(plan.width, plan.height) : null;
    const renderer = graded ? new VideoRenderer(graded) : null;
    // With a look and a title, the title goes over the graded frame on a third canvas.
    const titled = graded && req.title ? new OffscreenCanvas(plan.width, plan.height) : null;
    const titledCtx = titled?.getContext('2d') ?? null;
    const output = new Output({ format: new Mp4OutputFormat({ fastStart: 'in-memory' }), target: new BufferTarget() });
    const video = new CanvasSource(titled ?? graded ?? comp, { codec, bitrate: qualityOf(req.quality), keyFrameInterval: 2 });
    output.addVideoTrack(video, { frameRate: fps });

    let audio: AudioSampleSource | null = null;
    const pcm = req.audio;
    if (pcm && pcm.channels.length && pcm.channels[0].length) {
      const channels = Math.min(2, pcm.channels.length);
      const ac = await getFirstEncodableAudioCodec(['aac', 'opus'], { numberOfChannels: channels, sampleRate: pcm.sampleRate });
      if (ac) {
        audio = new AudioSampleSource({ codec: ac, bitrate: 192_000 });
        output.addAudioTrack(audio);
      }
    }
    await output.start();

    const totalFrames = Math.max(1, Math.round(plan.duration * fps));
    let audioDone = 0; // seconds of music written
    const pictureCache = new Map<Segment, Picture | null>();

    const photoFor = (s: Segment) => {
      let p = photos.get(s.item);
      if (!p) {
        p = loadPhoto(req.files[s.item], photoLoadSide(s, plan));
        photos.set(s.item, p);
      }
      return p;
    };

    for (let k = 0; k < totalFrames; k++) {
      if (canceled) throw Object.assign(new Error('canceled'), { name: 'Canceled' });
      const t = k / fps;
      pictureCache.clear();
      // Start loading photos coming up soon; drop those whose shots are over.
      for (const s of plan.segments) {
        if (req.kinds[s.item] === 'photo' && s.start - LOOKAHEAD <= t && t < s.end) photoFor(s);
        if (s.end <= t && photos.has(s.item)) {
          const p = photos.get(s.item)!;
          photos.delete(s.item);
          p.then((b) => b.close(), () => {});
        }
        if (s.end <= t && clips.has(s)) {
          closeClip(clips.get(s)!);
          clips.delete(s);
        }
      }
      for (const s of plan.segments) {
        const [first, last] = frameSpan(s, fps);
        if (k < first || k >= last) continue;
        if (req.kinds[s.item] === 'photo') {
          const b = await photoFor(s);
          pictureCache.set(s, { image: b, width: b.width, height: b.height });
        } else pictureCache.set(s, await clipFrame(s, req.files[s.item], plan, fps, clips));
      }
      drawFrame(ctx, plan, t, (s) => pictureCache.get(s) ?? null);
      if (renderer && req.grade) renderer.draw(comp, plan.width, plan.height, req.grade, k);
      if (titledCtx && graded) {
        titledCtx.drawImage(graded, 0, 0);
        drawTitle(titledCtx, plan, t, req.title);
      } else if (!graded) drawTitle(ctx, plan, t, req.title);
      await video.add(t, 1 / fps);

      // Music in one-second pieces, kept just ahead of the picture.
      if (audio && pcm) {
        while (audioDone < Math.min(plan.duration, t + 1)) {
          const len = Math.min(1, plan.duration - audioDone);
          if (Math.round(len * pcm.sampleRate) <= 0) break;
          await addMusic(audio, musicPiece(pcm, audioDone, len, plan));
          audioDone += len;
        }
      }
      if (k % 10 === 0) post({ type: 'progress', progress: k / totalFrames });
    }
    if (audio && pcm) {
      while (audioDone < plan.duration - 1e-6) {
        const len = Math.min(1, plan.duration - audioDone);
        if (Math.round(len * pcm.sampleRate) <= 0) break;
        await addMusic(audio, musicPiece(pcm, audioDone, len, plan));
        audioDone += len;
      }
    }
    await output.finalize();
    const buffer = (output.target as BufferTarget).buffer!;
    post({ type: 'done', buffer, codec, fellBack: codec !== req.codec, seconds: (performance.now() - t0) / 1000 }, [buffer]);
  } catch (err) {
    if (err instanceof Error && err.name === 'Canceled') post({ type: 'canceled' });
    else post({ type: 'error', message: err instanceof Error ? err.message : String(err) });
  } finally {
    for (const c of clips.values()) closeClip(c);
    for (const p of photos.values()) p.then((b) => b.close(), () => {});
    canceled = false;
  }
};

/** Ends the clip's frame generator first, so Mediabunny hands back its pooled frames, then the input. */
function closeClip(c: ClipState) {
  void c.frames.return(undefined).catch(() => {});
  c.input.dispose();
}

/** The clip's frame for the next output frame of [s] (frames are asked for in order, one per output frame). */
async function clipFrame(s: Segment, file: File, plan: MontagePlan, fps: number, clips: Map<Segment, ClipState>): Promise<Picture | null> {
  let st = clips.get(s);
  if (!st) {
    const input = new Input({ source: new BlobSource(file), formats: ALL_FORMATS });
    const track = await input.getPrimaryVideoTrack();
    if (!track) throw new Error(`${file.name}: no video track`);
    // Decode at the size the frame needs (cover), never larger than the clip.
    const scale = Math.min(1, Math.max(plan.width / track.displayWidth, plan.height / track.displayHeight));
    const sink = new CanvasSink(track, { width: Math.round(track.displayWidth * scale), height: Math.round(track.displayHeight * scale), fit: 'fill', poolSize: 2 });
    // One timestamp per output frame this segment is shown in, in the same order the loop asks.
    const times: number[] = [];
    const [first, last] = frameSpan(s, fps);
    for (let k = first; k < last; k++) times.push((s.clipFrom ?? 0) + k / fps - s.start);
    st = { input, frames: sink.canvasesAtTimestamps(times), last: null };
    clips.set(s, st);
  }
  const r = await st.frames.next();
  if (!r.done && r.value) {
    const c = r.value.canvas;
    st.last = { image: c, width: c.width, height: c.height };
  }
  return st.last; // past the clip's end: hold its last frame
}

async function addMusic(source: AudioSampleSource, sample: AudioSample) {
  try {
    await source.add(sample);
  } finally {
    sample.close();
  }
}

/** [len] seconds of the music from [from], looped if it is shorter than the montage, faded out at the end. */
function musicPiece(pcm: { channels: Float32Array[]; sampleRate: number }, from: number, len: number, plan: MontagePlan): AudioSample {
  const sr = pcm.sampleRate;
  const ch = pcm.channels.slice(0, 2);
  const n = Math.round(len * sr);
  const start = Math.round(from * sr);
  const src = ch[0].length;
  const data = new Float32Array(n * ch.length);
  for (let c = 0; c < ch.length; c++) {
    const s = ch[c], o = c * n;
    for (let i = 0; i < n; i++) data[o + i] = s[(start + i) % src] * musicGain((start + i) / sr, plan.duration, plan.fadeOut);
  }
  return new AudioSample({ data, format: 'f32-planar', numberOfChannels: ch.length, sampleRate: sr, timestamp: from });
}
