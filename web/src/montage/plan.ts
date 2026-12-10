import type { BeatGrid } from './beats';
import { kenBurns, type Motion } from './motion';

/**
 * Lays the photos and clips out on the music: how long each shows, where its cut falls (on a beat, on a bar line for
 * longer shots), which transition leads into it, and the Ken Burns move of each photo. Pure, so it is tested without
 * a browser; [compose] draws a frame of the result and the export worker walks it frame by frame.
 */
export type Pace = 'fast' | 'medium' | 'slow';
export type Style = 'cuts' | 'smooth' | 'mixed';
export type TransitionKind = 'cut' | 'fade' | 'dip' | 'push';

export interface PlanItem {
  kind: 'photo' | 'clip';
  /** Pixel size of the photo or clip as shown (upright). */
  width: number;
  height: number;
  /** A clip's length in seconds. */
  duration?: number;
}

export interface Segment {
  /** Index into the items. */
  item: number;
  /** When it starts to show and when it is gone, seconds; overlaps its neighbours by their transitions. */
  start: number;
  end: number;
  /** The transition from the previous segment, ending at [start] + [transition.duration]. */
  transition: { kind: TransitionKind; duration: number };
  /** Photos: the move from the first to the last visible frame. */
  motion?: Motion;
  /** Clips: the second of the clip shown at [start]. */
  clipFrom?: number;
}

export interface MontagePlan {
  segments: Segment[];
  /** Total length in seconds, with the closing fade. */
  duration: number;
  /** Fade from and to black at the very start and end, seconds. */
  fadeIn: number;
  fadeOut: number;
  /** Output size. */
  width: number;
  height: number;
}

export interface PlanOptions {
  pace: Pace;
  style: Style;
  width: number;
  height: number;
  /** Seed for the Ken Burns moves and the mixed style's choices. */
  seed?: number;
}

/** How long a photo stays, roughly, at each pace; clips get twice that (as long as they last). */
export const PACE_SECONDS: Record<Pace, number> = { fast: 1.2, medium: 2.2, slow: 3.6 };
/** A clip shows for at most this long. */
export const MAX_CLIP_SECONDS = 8;

/** Beats per photo: the power of two nearest the pace's length at this tempo. */
export function beatsPerShot(bpm: number, pace: Pace): number {
  const beat = 60 / bpm;
  const want = PACE_SECONDS[pace] / beat;
  let best = 1;
  for (const n of [1, 2, 4, 8]) if (Math.abs(Math.log2(n / want)) < Math.abs(Math.log2(best / want))) best = n;
  return best;
}

/** Small seeded generator (mulberry32), so a montage comes out the same each time for the same seed. */
export function rng(seed: number) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** The beat at index [i], continuing the grid at its tempo past its end. */
export function beatAt(grid: BeatGrid, i: number): number {
  const b = grid.beats;
  if (i < b.length) return b[i];
  const period = 60 / grid.bpm;
  return (b.length ? b[b.length - 1] : 0) + (i - b.length + 1) * period;
}

/**
 * Plans the montage of [items], in the order given, on [grid]. The first cut falls on the first downbeat after the
 * first shot's length; every later cut on a beat, and shots of 4 beats or more start on a bar line.
 */
export function planMontage(items: PlanItem[], grid: BeatGrid, opts: PlanOptions): MontagePlan {
  const random = rng(opts.seed ?? 1);
  const beat = 60 / grid.bpm;
  const perPhoto = beatsPerShot(grid.bpm, opts.pace);
  const fadeIn = Math.min(1, beat * 2);
  const segments: Segment[] = [];
  let startBeat = 0; // index of the beat the current shot's cut falls on
  let time = 0;
  for (let i = 0; i < items.length; i++) {
    const it = items[i];
    let n = perPhoto;
    if (it.kind === 'clip') {
      n = perPhoto * 2;
      const max = Math.min(MAX_CLIP_SECONDS, it.duration ?? MAX_CLIP_SECONDS);
      while (n > 1 && n * beat > max) n = Math.ceil(n / 2);
    }
    // Long shots start on a bar line: move the cut forward to the next downbeat if it isn't on one.
    let endBeat = startBeat + n;
    if (n >= 4) {
      const off = (((endBeat - grid.downbeat) % 4) + 4) % 4;
      if (off !== 0) endBeat += 4 - off;
    }
    if (i === 0) {
      // The first shot ends on the first beat after its length (the music may start before its first beat).
      endBeat = 0;
      while (beatAt(grid, endBeat) < n * beat * 0.75) endBeat++;
      if (n >= 4) while (((endBeat - grid.downbeat) % 4 + 4) % 4 !== 0) endBeat++;
    }
    const cutIn = time;
    const cutOut = beatAt(grid, endBeat);
    const transition = i === 0 ? { kind: 'cut' as const, duration: 0 } : chooseTransition(opts.style, i, n, beat, random);
    // The transition is centred on the cut: this shot appears half of it before, the previous one leaves half after.
    const start = Math.max(0, cutIn - transition.duration / 2);
    if (i > 0) segments[i - 1].end = Math.max(segments[i - 1].end, cutIn + transition.duration / 2);
    const seg: Segment = { item: i, start, end: cutOut, transition };
    segments.push(seg);
    time = cutOut;
    startBeat = endBeat;
  }
  const fadeOut = Math.min(2, beat * 4);
  const last = segments[segments.length - 1];
  if (last) last.end += fadeOut;
  // Motion and clip ranges need each segment's final span.
  for (const s of segments) {
    const it = items[s.item];
    if (it.kind === 'photo') s.motion = kenBurns(it.width, it.height, opts.width, opts.height, random);
    else {
      const len = s.end - s.start;
      const dur = it.duration ?? len;
      // Phone clips often begin and end with the hand moving: take the middle.
      s.clipFrom = Math.max(0, (dur - len) / 2);
    }
  }
  return { segments, duration: last ? last.end : 0, fadeIn, fadeOut, width: opts.width, height: opts.height };
}

function chooseTransition(style: Style, i: number, beats: number, beat: number, random: () => number): Segment['transition'] {
  const fade = Math.min(beat * Math.min(2, beats / 2), 1.2);
  if (style === 'cuts') return { kind: 'cut', duration: 0 };
  if (style === 'smooth') return { kind: 'fade', duration: fade };
  // Mixed: mostly cuts on the beat, a fade every fourth shot, now and then a push or a dip through black.
  if (i % 4 !== 0) return { kind: 'cut', duration: 0 };
  const r = random();
  if (r < 0.5) return { kind: 'fade', duration: fade };
  if (r < 0.8) return { kind: 'push', duration: Math.min(beat, 0.6) };
  return { kind: 'dip', duration: fade };
}

/** The segments showing at [t] (at most two during a transition), oldest first. */
export function activeAt(plan: MontagePlan, t: number): Segment[] {
  const out: Segment[] = [];
  for (const s of plan.segments) if (t >= s.start && t < s.end) out.push(s);
  return out;
}
