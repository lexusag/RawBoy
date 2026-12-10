import type { TransitionKind } from '../plan';
import type { Bar } from './analyse';
import type { ShotNote } from './notes';

/**
 * The smart edit: which shots, in what order, how many beats each, the transition into it and the direction of its
 * move. Claude writes it from text (the shot notes, the music's loudness per bar and the person's brief); without an
 * API key [localEdit] writes one by rules on this computer. Either way it goes through [repairEdit] and then the
 * ordinary planner. Pure, so it is tested without a browser or a network.
 */
export type Move = 'in' | 'out' | 'still';

export interface EditShot {
  /** 1-based shot number, as in the notes sent. */
  id: number;
  /** Musical length: 1, 2, 4 or 8 beats. */
  beats: number;
  transition: TransitionKind;
  move: Move;
}

export interface EditDecision {
  /** Shown over the first shot; may be empty. */
  title: string;
  shots: EditShot[];
  /** One or two sentences on the idea of the cut, shown to the person. */
  notes: string;
}

/** A shot as the editor sees it: its note and what is known about the file, never its name or pixels. */
export interface ShotInfo {
  kind: 'photo' | 'clip';
  /** Capture time as EXIF writes it ("2026:12:10 14:02:33"), or null. */
  date: string | null;
  width: number;
  height: number;
  /** Clips: seconds. */
  duration?: number;
  note: ShotNote;
}

export interface MusicInfo {
  bpm: number;
  /** Seconds. */
  duration: number;
  bars: Bar[];
}

export const BEATS = [1, 2, 4, 8] as const;
const TRANSITIONS: TransitionKind[] = ['cut', 'fade', 'dip', 'push'];
const MOVES: Move[] = ['in', 'out', 'still'];

/** JSON schema of [EditDecision] for Claude's structured outputs. */
export const EDIT_SCHEMA = {
  type: 'object',
  properties: {
    title: { type: 'string' },
    notes: { type: 'string' },
    shots: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          id: { type: 'integer' },
          beats: { type: 'integer', enum: [...BEATS] },
          transition: { type: 'string', enum: TRANSITIONS },
          move: { type: 'string', enum: MOVES },
        },
        required: ['id', 'beats', 'transition', 'move'],
        additionalProperties: false,
      },
    },
  },
  required: ['title', 'notes', 'shots'],
  additionalProperties: false,
} as const;

/** The nearest of [BEATS] to [n]. */
const nearestBeats = (n: number) => BEATS.reduce((b, c) => (Math.abs(Math.log2(c / n)) < Math.abs(Math.log2(b / n)) ? c : b), 4 as number);

/**
 * [raw] (Claude's answer, or anything) as a usable edit of [count] shots: unknown and repeated ids dropped, beats
 * rounded to 1/2/4/8, unknown transitions and moves replaced, text trimmed. Throws if no shot is left.
 */
export function repairEdit(raw: unknown, count: number): EditDecision {
  const r = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const seen = new Set<number>();
  const shots: EditShot[] = [];
  for (const s of Array.isArray(r.shots) ? r.shots : []) {
    const o = (s && typeof s === 'object' ? s : {}) as Record<string, unknown>;
    const id = Math.round(Number(o.id));
    if (!(id >= 1 && id <= count) || seen.has(id)) continue;
    seen.add(id);
    const beats = Number(o.beats);
    shots.push({
      id,
      beats: Number.isFinite(beats) && beats > 0 ? nearestBeats(beats) : 4,
      transition: TRANSITIONS.includes(o.transition as TransitionKind) ? (o.transition as TransitionKind) : 'cut',
      move: MOVES.includes(o.move as Move) ? (o.move as Move) : 'in',
    });
  }
  if (!shots.length) throw new Error('The edit used none of the shots.');
  shots[0].transition = 'cut'; // the opening fades in from black anyway
  const text = (v: unknown, n: number) => (typeof v === 'string' ? v.replace(/\s+/g, ' ').trim().slice(0, n) : '');
  return { title: text(r.title, 60), notes: text(r.notes, 400), shots };
}

/** Median of [v] (0 for none). */
function median(v: number[]): number {
  if (!v.length) return 0;
  const s = [...v].sort((a, b) => a - b);
  return s[Math.floor(s.length / 2)];
}

/** A shot this much less sharp than the batch's median reads as soft. */
export const SOFT = 0.3;

/** "soft" or "sharp" for each shot, against the batch's median sharpness (clips are never called soft). */
export function sharpnessLabels(shots: ShotInfo[]): ('soft' | 'sharp')[] {
  const m = median(shots.filter((s) => s.kind === 'photo').map((s) => s.note.sharpness));
  return shots.map((s) => (s.kind === 'photo' && m > 0 && s.note.sharpness < SOFT * m ? 'soft' : 'sharp'));
}

/** The time part of an EXIF date, "14:02". */
const clock = (d: string | null) => (d && /\d\d:\d\d:\d\d$/.test(d) ? d.slice(-8, -3) : null);
/** Seconds since 2000 of an EXIF date, for gaps between shots. */
function seconds(d: string | null): number | null {
  const m = d?.match(/^(\d{4}):(\d\d):(\d\d) (\d\d):(\d\d):(\d\d)/);
  return m ? Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]) / 1000 : null;
}

/**
 * Edits by rules, on this computer: leaves out misses (quality 1) and soft photos unless strong, keeps the best of
 * each run of near-duplicates, keeps the shooting order, gives keepers twice the beats and details half, fades
 * where the shoot moved on (20 minutes or more between shots), moves towards the subject of wide and medium shots
 * and away from close-ups, and drops the weakest shots until it fits the music.
 */
export function localEdit(shots: ShotInfo[], groups: number[], baseBeats: number, music: MusicInfo | null): EditDecision {
  const soft = sharpnessLabels(shots);
  const score = (i: number) => shots[i].note.quality * 1000 + Math.min(999, shots[i].note.sharpness);
  const best = new Map<number, number>();
  shots.forEach((s, i) => {
    if (s.note.quality <= 1 || (soft[i] === 'soft' && s.note.quality < 4)) return;
    const b = best.get(groups[i]);
    if (b === undefined || score(i) > score(b)) best.set(groups[i], i);
  });
  let keep = [...best.values()].sort((a, b) => a - b);
  if (!keep.length) keep = shots.map((_, i) => i);
  const beatsOf = (i: number) => {
    const n = shots[i].note;
    if (n.quality >= 5) return Math.min(8, baseBeats * 2);
    if (n.shot === 'detail') return Math.max(1, baseBeats / 2);
    return baseBeats;
  };
  if (music) {
    // Fit within the music: leave out the weakest until the beats add up to its length.
    const beat = 60 / music.bpm;
    const total = () => keep.reduce((t, i) => t + beatsOf(i), 0) * beat;
    while (keep.length > 1 && total() > music.duration - 2) {
      const worst = keep.reduce((w, i) => (score(i) < score(w) ? i : w), keep[0]);
      keep = keep.filter((i) => i !== worst);
    }
  }
  const out: EditShot[] = keep.map((i, k) => {
    const prev = k > 0 ? seconds(shots[keep[k - 1]].date) : null, now = seconds(shots[i].date);
    const moved = prev !== null && now !== null && now - prev >= 20 * 60;
    const n = shots[i].note;
    return {
      id: i + 1,
      beats: nearestBeats(beatsOf(i)),
      transition: k > 0 && moved ? 'fade' : 'cut',
      move: n.shot === 'close' ? 'out' : n.shot === 'detail' ? 'still' : 'in',
    };
  });
  const left = shots.length - out.length;
  return { title: '', notes: `Edited on this computer by rules: ${out.length} shots in shooting order${left ? `, ${left} left out (misses, soft or near-duplicates)` : ''}.`, shots: out };
}

/** How the edit should feel, for Claude; the person's brief comes after it. */
export const EDITOR_SYSTEM = `You are a film editor cutting a short montage of stills and clips to music.
You get one line per shot (written by a vision model that saw the pictures; you don't see them) and the music's
loudness per bar. Choose the shots and their order and answer in the JSON format given.
- Order tells a story: an establishing wide shot early, then people and details, the strongest pictures on the
  loud bars, a calm, strong shot to end on. Keep the shooting order where the brief asks for it or where it reads as
  a sequence.
- Leave out misses (quality 1-2, soft) and keep one of each near-duplicate group unless several make a quick sequence.
- beats: the shot's length in beats (1, 2, 4 or 8). The pace's base length is given; vary around it: longer for
  strong or busy pictures and quiet bars, short runs of 1-2 beats for sequences and loud bars.
- transition: into this shot. Mostly cuts; a fade or dip where the scene or the music changes; push sparingly.
- move: 'in' moves towards the subject, 'out' reveals the scene from it, 'still' holds.
- The montage should end before the music ends unless the brief says otherwise; add up beats x beat length.
- title: a short title from the brief, or empty if the brief gives none. Never name or describe people's bodies.
- notes: one or two sentences on the idea of the cut, for the person.`;

/** The user message: the brief, the pace, the music and one line per shot. */
export function editRequest(shots: ShotInfo[], groups: number[], baseBeats: number, music: MusicInfo | null, brief: string): string {
  const soft = sharpnessLabels(shots);
  const lines = shots.map((s, i) => {
    const n = s.note;
    const shape = s.width > s.height * 1.1 ? 'landscape' : s.height > s.width * 1.1 ? 'portrait' : 'square';
    const kind = s.kind === 'clip' ? `clip ${s.duration?.toFixed(1) ?? '?'} s` : 'photo';
    const dup = groups.filter((g) => g === groups[i]).length > 1 ? ` | duplicate group ${groups[i] + 1}` : '';
    return `#${i + 1} ${kind}, ${shape}${clock(s.date) ? `, ${clock(s.date)}` : ''} | ${n.shot}, ${n.people} ${n.people === 1 ? 'person' : 'people'}, ${n.mood || 'neutral'}, quality ${n.quality}, ${soft[i]}${dup} | ${n.summary}`;
  });
  const beat = music ? 60 / music.bpm : 0.6;
  const musicText = music
    ? `Music: ${Math.round(music.bpm)} BPM (a beat is ${beat.toFixed(3)} s), ${music.duration.toFixed(0)} s long. Loudness per bar (start s: 0-9):\n` +
      music.bars.map((b) => `${b.start.toFixed(1)}:${Math.round(b.energy * 9)}`).join(' ')
    : `No music: a steady 100 BPM (a beat is 0.6 s); aim for about 30-60 s.`;
  return [
    `Brief: ${brief.trim() || '(none: make a lively, natural edit)'}`,
    `Pace: base length ${baseBeats} beats per photo; clips may run longer if their length allows.`,
    musicText,
    `Shots (${shots.length}):`,
    ...lines,
  ].join('\n');
}

/** Opus 5.5 prices per million tokens, USD (Anthropic's pricing page, 2026-11). */
export const PRICE = { input: 4, output: 20 };

/** Rough cost of one edit, USD: ~3.5 characters a token in, the answer and its thinking out. */
export function estimateCost(request: string, shots: number): number {
  const input = (EDITOR_SYSTEM.length + request.length) / 3.5 + 200;
  const output = 4000 + 30 * shots;
  return (input * PRICE.input + output * PRICE.output) / 1e6;
}
