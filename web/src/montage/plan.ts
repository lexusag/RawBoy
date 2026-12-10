import type { BeatGrid } from './beats';
import { kenBurns, kenBurnsOn, type Motion } from './motion';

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
  /** Set by a smart edit; absent = the planner decides as before. Beats this shot lasts (clips: at most). */
  beats?: number;
  /** The transition into this shot. */
  transition?: TransitionKind;
  /** Photos: where the subject is (fractions of the photo) and whether the move goes towards it or away. */
  focus?: { x: number; y: number };
  move?: 'in' | 'out' | 'still';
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
  /** The first shot lasts at least this long, seconds (a title over it needs time to be read). */
  minFirst?: number;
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
  const fadeOut = Math.min(2, beat * 4);
  const segments: Segment[] = [];
  const cutLengths: number[] = []; // each shot's length from cut to cut
  let startBeat = 0; // index of the beat the current shot's cut falls on
  let time = 0;
  // Where shot [i] of [n] beats is cut: on a beat, a bar line for shots of 4 beats or more (and, as long as it
  // fits, at least [minFirst] seconds in for the first, so a title can be read).
  const endOf = (i: number, n: number, alignBars: boolean) => {
    if (i === 0) {
      // The first shot ends on the first beat after its length (the music may start before its first beat).
      let e = 0;
      while (beatAt(grid, e) < Math.max(n * beat * 0.75, opts.minFirst ?? 0)) e++;
      if (alignBars && n >= 4) while (((e - grid.downbeat) % 4 + 4) % 4 !== 0) e++;
      return e;
    }
    let e = startBeat + n;
    if (alignBars && n >= 4) {
      const off = (((e - grid.downbeat) % 4) + 4) % 4;
      if (off !== 0) e += 4 - off;
    }
    return e;
  };
  for (let i = 0; i < items.length; i++) {
    const it = items[i];
    let n = it.beats ?? perPhoto;
    let endBeat: number;
    if (it.kind === 'clip') {
      // A clip must last its whole visible span: cut to cut, plus up to half of that again in the transitions
      // either side (they are capped at half a shot), plus the closing fade if it is last. Past its end it would
      // freeze on its last frame.
      const dur = Math.min(MAX_CLIP_SECONDS, it.duration ?? MAX_CLIP_SECONDS);
      const room = (dur - (i === items.length - 1 ? fadeOut : 0)) / (opts.style === 'cuts' ? 1 : 1.5);
      n = it.beats ?? perPhoto * 2;
      const fits = (e: number) => beatAt(grid, e) - time <= room + 1e-9;
      endBeat = endOf(i, n, true);
      while (!fits(endBeat) && n > 1) {
        endBeat = endOf(i, n, false); // bar lines are a nicety: drop them before the length
        if (fits(endBeat)) break;
        n = Math.ceil(n / 2);
        endBeat = endOf(i, n, true);
      }
    } else endBeat = endOf(i, n, true);
    const cutIn = time;
    const cutOut = beatAt(grid, endBeat);
    cutLengths.push(cutOut - cutIn);
    let transition: Segment['transition'] = { kind: 'cut', duration: 0 };
    if (i > 0) {
      transition = it.transition ? transitionOf(it.transition, n, beat) : chooseTransition(opts.style, i, n, beat, random);
      // At most half the shorter of the two shots, so no more than two shots ever show at once.
      transition.duration = Math.min(transition.duration, 0.5 * Math.min(cutLengths[i - 1], cutLengths[i]));
    }
    // The transition is centred on the cut: this shot appears half of it before, the previous one leaves half after.
    const start = Math.max(0, cutIn - transition.duration / 2);
    if (i > 0) segments[i - 1].end = Math.max(segments[i - 1].end, cutIn + transition.duration / 2);
    const seg: Segment = { item: i, start, end: cutOut, transition };
    segments.push(seg);
    time = cutOut;
    startBeat = endBeat;
  }
  const last = segments[segments.length - 1];
  if (last) last.end += fadeOut;
  // Motion and clip ranges need each segment's final span.
  for (const s of segments) {
    const it = items[s.item];
    if (it.kind === 'photo')
      s.motion = it.focus || it.move
        ? kenBurnsOn(it.width, it.height, opts.width, opts.height, it.focus ?? { x: 0.5, y: 0.4 }, it.move ?? 'in')
        : kenBurns(it.width, it.height, opts.width, opts.height, random);
    else {
      const len = s.end - s.start;
      const dur = it.duration ?? len;
      // Phone clips often begin and end with the hand moving: take the middle.
      s.clipFrom = Math.max(0, (dur - len) / 2);
    }
  }
  return { segments, duration: last ? last.end : 0, fadeIn, fadeOut, width: opts.width, height: opts.height };
}

/** A fade's length for a shot of [beats] beats: up to 2 beats, at most 1.2 s. */
const fadeLength = (beats: number, beat: number) => Math.min(beat * Math.min(2, beats / 2), 1.2);

/** The transition a smart edit asked for, with the length the planner gives that kind. */
function transitionOf(kind: TransitionKind, beats: number, beat: number): Segment['transition'] {
  if (kind === 'cut') return { kind, duration: 0 };
  if (kind === 'push') return { kind, duration: Math.min(beat, 0.6) };
  return { kind, duration: fadeLength(beats, beat) };
}

function chooseTransition(style: Style, i: number, beats: number, beat: number, random: () => number): Segment['transition'] {
  const fade = fadeLength(beats, beat);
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
