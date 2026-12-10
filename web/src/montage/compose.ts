import { coverRect, rectAt } from './motion';
import { activeAt, type MontagePlan, type Segment } from './plan';

/** A picture to draw for a segment: a photo, or the clip's frame for this moment. */
export interface Picture {
  image: CanvasImageSource;
  width: number;
  height: number;
}

type Ctx = CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D;

/**
 * Draws the montage at [t] seconds into [ctx] ([plan]'s size): the one or two segments showing, the transition
 * between them and the fades at both ends. [pictureOf] gives each showing segment's picture (null: not loaded yet,
 * drawn black). Used by the preview and the export alike, so both show the same frame. The title is drawn apart
 * ([drawTitle]), after the look, so the look's grain and colour stay off the lettering.
 */
export function drawFrame(ctx: Ctx, plan: MontagePlan, t: number, pictureOf: (s: Segment) => Picture | null) {
  const { width: W, height: H } = plan;
  ctx.globalAlpha = 1;
  ctx.fillStyle = '#000';
  ctx.fillRect(0, 0, W, H);
  ctx.imageSmoothingEnabled = true;
  ctx.imageSmoothingQuality = 'high';
  const showing = activeAt(plan, t);
  if (showing.length === 1) drawSegment(ctx, plan, showing[0], t, pictureOf(showing[0]), 1, 0);
  else if (showing.length >= 2) {
    const [a, b] = showing.slice(-2);
    const d = Math.max(1e-6, b.transition.duration);
    const p = Math.min(1, Math.max(0, (t - b.start) / d));
    const pa = pictureOf(a), pb = pictureOf(b);
    switch (b.transition.kind) {
      case 'push': {
        const e = p * p * (3 - 2 * p);
        drawSegment(ctx, plan, a, t, pa, 1, -e * W);
        drawSegment(ctx, plan, b, t, pb, 1, (1 - e) * W);
        break;
      }
      case 'dip':
        if (p < 0.5) drawSegment(ctx, plan, a, t, pa, 1 - p * 2, 0);
        else drawSegment(ctx, plan, b, t, pb, p * 2 - 1, 0);
        break;
      case 'cut':
        drawSegment(ctx, plan, b, t, pb, 1, 0);
        break;
      default:
        drawSegment(ctx, plan, a, t, pa, 1, 0);
        drawSegment(ctx, plan, b, t, pb, p, 0);
    }
  }
  // Fades from and to black.
  const fade = Math.max(plan.fadeIn > 0 ? 1 - t / plan.fadeIn : 0, plan.fadeOut > 0 ? 1 - (plan.duration - t) / plan.fadeOut : 0);
  if (fade > 0) {
    ctx.globalAlpha = Math.min(1, fade);
    ctx.fillStyle = '#000';
    ctx.fillRect(0, 0, W, H);
  }
  ctx.globalAlpha = 1;
}

function drawSegment(ctx: Ctx, plan: MontagePlan, s: Segment, t: number, pic: Picture | null, alpha: number, dx: number) {
  if (!pic || alpha <= 0) return;
  const { width: W, height: H } = plan;
  const r = s.motion ? rectAt(s.motion, (t - s.start) / Math.max(1e-6, s.end - s.start)) : coverRect(pic.width, pic.height, W, H);
  ctx.globalAlpha = Math.min(1, alpha);
  ctx.drawImage(pic.image, r.x * pic.width, r.y * pic.height, r.w * pic.width, r.h * pic.height, dx, 0, W, H);
}

/** Shortest first shot when there is a title, seconds (the planner's [PlanOptions.minFirst]). */
export const TITLE_SECONDS = 2.5;

/** How opaque the title is at [t]: in after half the opening fade, out before the first shot gives way. */
export function titleAlpha(plan: MontagePlan, t: number): number {
  const first = plan.segments[0];
  if (!first) return 0;
  const from = plan.fadeIn * 0.5, to = (plan.segments[1]?.start ?? first.end) - 0.2;
  // Fades take at most a quarter of the time each, so a short first shot still shows the title fully.
  const fade = Math.max(0.05, Math.min(0.6, (to - from) / 4));
  return Math.max(0, Math.min(1, (t - from) / fade, (to - t) / fade));
}

/** The title over the first shot, on top of the (graded) frame. */
export function drawTitle(ctx: Ctx, plan: MontagePlan, t: number, title: string) {
  const a = titleAlpha(plan, t);
  if (!title || a <= 0) return;
  const { width: W, height: H } = plan;
  const size = Math.round(Math.min(W, H) * 0.075);
  ctx.globalAlpha = a;
  ctx.font = `600 ${size}px system-ui, -apple-system, "Segoe UI", sans-serif`;
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.shadowColor = 'rgba(0,0,0,0.6)';
  ctx.shadowBlur = size * 0.4;
  ctx.fillStyle = '#fff';
  ctx.fillText(title, W / 2, H * 0.82, W * 0.9);
  ctx.shadowBlur = 0;
  ctx.shadowColor = 'transparent';
  ctx.globalAlpha = 1;
}
