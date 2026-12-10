import type { MontagePlan, Segment } from './plan';

/** Music level at [t] of a montage [total] seconds long: full, then faded out over the last [fade] seconds. */
export function musicGain(t: number, total: number, fade = 2.5): number {
  const left = total - t;
  if (left >= fade) return 1;
  const p = Math.max(0, left / fade);
  return p * p; // ears hear a squared fade as even
}

/**
 * The output frames (k / fps) in which [s] shows: the first and one past the last, with exactly the comparisons
 * [activeAt] makes, so the export decodes a clip frame for every frame the composer draws it in.
 */
export function frameSpan(s: Pick<Segment, 'start' | 'end'>, fps: number): [number, number] {
  const first = (t: number) => {
    let k = Math.max(0, Math.ceil(t * fps));
    while (k / fps < t) k++;
    while (k > 0 && (k - 1) / fps >= t) k--;
    return k;
  };
  return [first(s.start), first(s.end)];
}

/** Long side to load a photo at so its tightest Ken Burns rect still has a photo pixel per frame pixel (max 4096). */
export function photoLoadSide(s: Segment, plan: MontagePlan): number {
  const m = s.motion;
  if (!m) return Math.max(plan.width, plan.height);
  // The rects are fractions of the photo: a w-wide rect spans plan.width px, so the photo needs plan.width / w.
  const w = Math.min(m.from.w, m.to.w), h = Math.min(m.from.h, m.to.h);
  const needW = plan.width / w, needH = plan.height / h;
  // needW and needH are the photo's width and height in pixels; its long side is the larger.
  return Math.min(4096, Math.ceil(Math.max(needW, needH)));
}
