/**
 * Ken Burns moves: the part of a photo the frame shows, moving slowly from [Motion.from] to [Motion.to] over the
 * shot. Rects are fractions of the photo (0..1), always of the output's aspect and always inside the photo, so the
 * frame never shows past its edges.
 */
export interface Rect { x: number; y: number; w: number; h: number }
export interface Motion { from: Rect; to: Rect }

/** How far a move zooms: the tight end shows 1 / ZOOM of the loose end's width. */
export const ZOOM = 1.15;

/** The largest rect of the output's aspect inside a [pw] x [ph] photo, centred, as fractions of the photo. */
export function coverRect(pw: number, ph: number, ow: number, oh: number): Rect {
  const photo = pw / ph, out = ow / oh;
  if (photo > out) {
    const w = out / photo;
    return { x: (1 - w) / 2, y: 0, w, h: 1 };
  }
  const h = photo / out;
  return { x: 0, y: (1 - h) / 2, w: 1, h };
}

/** [r] scaled by 1/[zoom] about the point (cx, cy) of the photo, kept inside it. */
function zoomed(r: Rect, zoom: number, cx: number, cy: number): Rect {
  const w = r.w / zoom, h = r.h / zoom;
  return { x: clamp(cx - w / 2, 0, 1 - w), y: clamp(cy - h / 2, 0, 1 - h), w, h };
}

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));

/**
 * A move for a [pw] x [ph] photo in a [ow] x [oh] frame. A photo much taller or wider than the frame pans along
 * its long side (a portrait in a landscape montage tilts from top to bottom or back); others zoom in or out
 * around a point near the thirds, where subjects usually are.
 */
export function kenBurns(pw: number, ph: number, ow: number, oh: number, random: () => number): Motion {
  const cover = coverRect(pw, ph, ow, oh);
  const spare = Math.max(1 - cover.w, 1 - cover.h);
  if (spare > 0.25) {
    // Pan the full cover rect along the spare room, slightly zoomed so the move shows less of the edges.
    const r = zoomed(cover, 1.05, 0.5, 0.5);
    const a = { ...r }, b = { ...r };
    if (1 - cover.w > 1 - cover.h) { a.x = 0.15 * (1 - r.w); b.x = 0.85 * (1 - r.w); }
    else { a.y = 0.1 * (1 - r.h); b.y = 0.75 * (1 - r.h); } // portraits: faces are near the top, end above the middle
    return random() < 0.5 ? { from: a, to: b } : { from: b, to: a };
  }
  const thirds = [1 / 3, 0.5, 2 / 3];
  const cx = thirds[Math.floor(random() * 3)];
  const cy = thirds[Math.floor(random() * 2)]; // upper third or middle
  const tight = zoomed(cover, ZOOM, cx, cy);
  return random() < 0.6 ? { from: cover, to: tight } : { from: tight, to: cover };
}

/**
 * A move for a smart edit: towards the subject at [focus] (fractions of the photo) for 'in', away from it for 'out',
 * a slight hold on it for 'still'. Photos much taller or wider than the frame pan along their long side and end
 * (or start) on the subject.
 */
export function kenBurnsOn(pw: number, ph: number, ow: number, oh: number, focus: { x: number; y: number }, move: 'in' | 'out' | 'still'): Motion {
  const cover = coverRect(pw, ph, ow, oh);
  const fx = clamp(focus.x, 0, 1), fy = clamp(focus.y, 0, 1);
  const spare = Math.max(1 - cover.w, 1 - cover.h);
  if (spare > 0.25) {
    const r = zoomed(cover, 1.05, 0.5, 0.5);
    const on = zoomed(cover, 1.05, fx, fy); // the cover rect slid onto the subject
    const away = { ...r };
    if (1 - cover.w > 1 - cover.h) away.x = on.x + r.w / 2 > 0.5 ? 0.1 * (1 - r.w) : 0.9 * (1 - r.w);
    else away.y = on.y + r.h / 2 > 0.5 ? 0.1 * (1 - r.h) : 0.9 * (1 - r.h);
    if (move === 'still') return { from: on, to: zoomed(cover, 1.08, fx, fy) };
    return move === 'in' ? { from: away, to: on } : { from: on, to: away };
  }
  if (move === 'still') return { from: zoomed(cover, 1.03, fx, fy), to: zoomed(cover, 1.06, fx, fy) };
  const tight = zoomed(cover, ZOOM, fx, fy);
  return move === 'in' ? { from: cover, to: tight } : { from: tight, to: cover };
}

/** The rect at [p] (0..1) along [m]: linear, as the classic move (an ease would make it seem to stop at the cuts). */
export function rectAt(m: Motion, p: number): Rect {
  const q = clamp(p, 0, 1);
  const lerp = (a: number, b: number) => a + (b - a) * q;
  return { x: lerp(m.from.x, m.to.x), y: lerp(m.from.y, m.to.y), w: lerp(m.from.w, m.to.w), h: lerp(m.from.h, m.to.h) };
}
