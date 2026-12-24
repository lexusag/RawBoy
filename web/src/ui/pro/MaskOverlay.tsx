import { useId, useRef, useState } from 'react';
import { CURVE_SCALE, curveOffset, newId, type BrushStroke, type MaskLayer, type MaskShape } from '../../engine/develop/Masks';
import { boxLocal, boxPoint, boxStretched, type LeakBox } from '../../engine/develop/FilmLeaks';
import { ZoomMath } from '../../engine/gl/Zoom';
import type { LensTransform } from '../../engine/lens/LensTransform';
import { LEAK_RADIUS_MAX, LEAK_RADIUS_MIN, ROUND_RADII, bendCurvature, leakEdge, leakRadius, radiusAngle, taperWidth, type LeakKind } from '../../engine/develop/LightLeaks';

/** Grab distance around lines and handles, CSS pixels. */
const GRAB = 14;
/** Points per drawn line or ellipse (they bend with the lens correction, as in the shader). */
const STEPS = 48;
/** Rotation knob distance beyond the ellipse, as a fraction of its vertical radius. */
const KNOB = 1.3;
/** Curvature handle on a linear mask's centre line: this fraction of the long side from the middle. */
const CURVE_HANDLE = 0.22;
/** A new stroke point after the pointer moved this fraction of the brush radius. */
const POINT_STEP = 0.15;

type Handle =
  | 'move' // linear centre line, radial centre, box interior
  | 'start' // linear full-effect line
  | 'end' // linear no-effect line
  | 'rx'
  | 'ry'
  | 'rotate'
  | 'bend' // light leak's bend square
  | 'outline' // a glow leak's outline point (drag.index: which)
  | 'box' // a generated film leak's 8 stretch handles (drag.index: which)
  | 'curve'; // linear centre line's bend

/** Distance of a box's turn knob from its middle, CSS pixels. */
const BOX_KNOB = 48;

const BOX_HANDLES: readonly [number, number][] = [
  [-1, -1], [0, -1], [1, -1], [1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0],
];

export type MaskTool = 'move' | 'brush' | 'erase';

/** Brush settings for new strokes (radius: fraction of the long side). */
export interface BrushSettings {
  radius: number;
  hardness: number;
  flow: number;
  auto: boolean;
}

/** A light leak's form, for a radial shape that is one (rx, ry = its length and width radii). */
export interface LeakForm {
  kind: LeakKind;
  bend: number;
  taper: number;
  /** A glow's 8 outline radii (LightLeaks' radii); absent or all 1: an ellipse, but still with its outline points. */
  radii?: readonly number[];
}

/** A generated film leak's box: stretched along its own sides and turned, with its source side (0..3) marked. */
export type BoxForm = LeakBox & { turn: number };

/**
 * What the overlay draws of a layer: also light leaks, as radial shapes (LeaksPanel) with [leak] set: drawn and
 * hit-tested as that leak's outline (glow, streak or triangle, bent and tapered like the shader), with a bend handle;
 * or generated film leaks with [box] set (a box with 8 stretch handles and a turn knob near its middle).
 */
export type OverlayLayer = Pick<MaskLayer, 'id' | 'enabled' | 'shape' | 'strokes'> & { leak?: LeakForm; box?: BoxForm };

/** The leak form a layer is drawn with: a leak's own, a stripe mask's streak, else none (an ellipse). */
const formOf = (l: OverlayLayer): LeakForm | undefined =>
  l.leak ?? (l.shape.kind === 'stripe' ? { kind: 'streak', bend: l.shape.bend, taper: l.shape.taper } : undefined);

interface Props {
  /** Geometry of the view the preview shows (with the crop). */
  lens: LensTransform;
  layers: readonly OverlayLayer[];
  selectedId: string | null;
  /** Frame (plus margin) around the photo in the fit view, CSS pixels. */
  frame: number;
  /** Frame alone, CSS pixels: the zoomed view keeps it around the photo (ZoomMath's frame). */
  zoomFrame: number;
  /** Centre of the 100% view (output pixels), or null for the fit view. */
  zoomCenter: [number, number] | null;
  /** Device pixels per image pixel while zoomed. */
  zoomScale: number;
  tool: MaskTool;
  brush: BrushSettings;
  /** Space held: presses go to the preview (pan). */
  passThrough: boolean;
  /** A press anywhere inside a radial shape grabs it (light leaks), not only its centre pin. */
  grabInside?: boolean;
  onSelect: (id: string) => void;
  onChange: (id: string, shape: MaskShape) => void;
  /** A light leak's bend handle was dragged (bend -100..100). */
  onBend?: (id: string, bend: number) => void;
  /** A glow leak's outline point was dragged: its new 8 radii. */
  onReshape?: (id: string, radii: number[]) => void;
  /** A generated film leak's box was moved, stretched or turned. */
  onBoxChange?: (id: string, box: LeakBox) => void;
  onStrokeBegin: (layerId: string, stroke: BrushStroke) => void;
  onStrokeExtend: (layerId: string, strokeId: string, points: number[]) => void;
  onStrokeEnd: () => void;
  /** The stroke being painted is dropped: a second finger came down to pinch-zoom. */
  onStrokeCancel?: (layerId: string) => void;
}

type Pt = [number, number];

/** A second finger this soon after a stroke began makes it the start of a pinch, not paint. */
const PINCH_GRACE_MS = 150;

const dist2ToSegment = (p: Pt, a: Pt, b: Pt) => {
  const dx = b[0] - a[0];
  const dy = b[1] - a[1];
  const len2 = dx * dx + dy * dy;
  const t = len2 > 0 ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / len2)) : 0;
  const x = a[0] + t * dx - p[0];
  const y = a[1] + t * dy - p[1];
  return x * x + y * y;
};

const nearPolyline = (p: Pt, line: Pt[], d: number) => line.some((a, i) => i > 0 && dist2ToSegment(p, line[i - 1], a) < d * d);
/** Degrees (-180..180) that turn a shape's knob, above its middle ([cx], [cy]), towards [to]; [snap]: steps of 15. */
const angleAbout = (cx: number, cy: number, to: Pt, snap: boolean): number => {
  let deg = (Math.atan2(to[1] - cy, to[0] - cx) * 180) / Math.PI + 90;
  if (deg > 180) deg -= 360;
  return snap ? Math.round(deg / 15) * 15 : Math.round(deg * 10) / 10;
};
const near = (p: Pt, q: Pt, d: number) => (p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 < d * d;
const path = (pts: Pt[], close = false) => (pts.length ? `M${pts.map((p) => `${p[0]},${p[1]}`).join(' L')}${close ? ' Z' : ''}` : '');

/**
 * Mask tools over the preview (fit or 100% view), Capture One style.
 *
 * Move: gradient handles. Linear: the full-effect, centre and no-effect lines; drag the centre to move, an outer line
 * to change the width and angle, the square to bend them (curvature). Radial: the ellipse, its feather ring, a centre
 * pin, radius handles and a rotation knob. Stripe: the band (drawn like a light leak's streak), its feather outline, the
 * same handles and a bend square. Other layers show a pin that selects them.
 *
 * Brush / Erase: paint on the selected layer (Alt erases while brushing); a circle shows the brush and its hard core.
 *
 * Lines and ellipses are clipped to the photo; the handles are drawn over the whole preview, also beyond the photo, so
 * they stay reachable when a shape extends past its edges. Presses that hit nothing (Move) fall through to the preview: pan at 100%, press and hold compares.
 */
export function MaskOverlay(props: Props) {
  const { lens, layers, selectedId, frame, zoomFrame, zoomCenter, zoomScale, tool, brush, passThrough, onSelect, onChange } = props;
  const [box, setBox] = useState<{ w: number; h: number } | null>(null);
  const [hover, setHover] = useState<Handle | 'pin' | null>(null);
  const [cursorAt, setCursorAt] = useState<Pt | null>(null);
  const drag = useRef<{ id: string; handle: Handle; start: MaskShape; startBox?: BoxForm; from: Pt; index: number } | null>(null);
  const painting = useRef<{ layerId: string; strokeId: string; last: Pt; at: number } | null>(null);
  /** Pointers down over the overlay: a second one is a pinch for the preview, never a handle or a stroke. */
  const down = useRef(new Set<number>());
  const pointerUp = (id: number) => down.current.delete(id);
  const dpr = window.devicePixelRatio || 1;
  let r: number[] | null = null;
  if (box) {
    if (zoomCenter) {
      const z = ZoomMath.zoomedRect(zoomCenter[0], zoomCenter[1], box.w * dpr, box.h * dpr, lens.outputWidth, lens.outputHeight, zoomScale, Math.round(zoomFrame * dpr));
      r = z.map((v) => v / dpr);
    } else {
      r = ZoomMath.fitRect(box.w, box.h, lens.outputWidth, lens.outputHeight, frame);
    }
  }
  const W = lens.width;
  const H = lens.height;
  const long = Math.max(W, H);
  const painter = tool !== 'move';
  const clipId = `mask-clip${useId().replace(/[^\w-]/g, '')}`; // useId's colons don't survive url(#…)

  /** Image pixel -> overlay (CSS) pixel. */
  const toScreen = (x: number, y: number): Pt => {
    const o = lens.output(x, y);
    return [r![0] + (o[0] / lens.outputWidth) * r![2], r![1] + (o[1] / lens.outputHeight) * r![3]];
  };
  /** Overlay (CSS) pixel -> image pixel. */
  const toImage = (sx: number, sy: number): Pt => {
    const s = lens.source(((sx - r![0]) / r![2]) * lens.outputWidth, ((sy - r![1]) / r![3]) * lens.outputHeight);
    return [s[0], s[1]];
  };
  const local = (e: React.PointerEvent<SVGSVGElement>): Pt => {
    const b = e.currentTarget.getBoundingClientRect();
    return [e.clientX - b.left, e.clientY - b.top];
  };

  /** Unit vectors along a linear gradient (p0 -> p1) and across it, in image pixels. */
  const axes = (s: Extract<MaskShape, { kind: 'linear' }>) => {
    const dx = (s.x1 - s.x0) * W;
    const dy = (s.y1 - s.y0) * H;
    const len = Math.max(Math.hypot(dx, dy), 1e-6);
    return { p0: [s.x0 * W, s.y0 * H] as Pt, mid: [((s.x0 + s.x1) / 2) * W, ((s.y0 + s.y1) / 2) * H] as Pt, dir: [dx / len, dy / len] as Pt, perp: [-dy / len, dx / len] as Pt };
  };

  /** Image-pixel corners of the whole overlay (photo, frame and the space around), without lens distortion. */
  const viewCorners = (): Pt[] => {
    const m = lens.outToImage;
    return [[0, 0], [box!.w, 0], [0, box!.h], [box!.w, box!.h]].map(([sx, sy]) => {
      const ox = ((sx - r![0]) / r![2]) * lens.outputWidth;
      const oy = ((sy - r![1]) / r![3]) * lens.outputHeight;
      // Projective with a perspective correction; past its horizon (w <= 0) clamp w, which only widens the extent.
      const w = Math.max(m[6] * ox + m[7] * oy + m[8], 0.05);
      return [(m[0] * ox + m[1] * oy + m[2]) / w, (m[3] * ox + m[4] * oy + m[5]) / w];
    });
  };

  /**
   * Where a box's turn knob sits: a short arm up from its middle (a leak's box is often larger than the photo, so a
   * knob outside it would be out of reach), past its top when the box is so low that it would sit on that handle.
   */
  const boxKnob = (b: BoxForm): Pt => {
    const c = toScreen(b.cx * W, b.cy * H);
    const top = toScreen(...boxPoint(b, W, H, 0, -1));
    const reach = Math.max(Math.hypot(top[0] - c[0], top[1] - c[1]), 1e-3);
    const arm = reach > BOX_KNOB + 2 * GRAB ? BOX_KNOB : reach + 2 * GRAB;
    return toScreen(...boxPoint(b, W, H, 0, -arm / reach));
  };

  /** Lines (linear), ellipses (radial), boxes (generated film leaks) or just a pin (brush) of one layer, in overlay pixels. */
  const geometry = (l: OverlayLayer) => {
    if (l.box) {
      const b = l.box;
      const at = (u: number, v: number) => boxPoint(b, W, H, u, v);
      const corners: Pt[] = [at(-1, -1), at(1, -1), at(1, 1), at(-1, 1)];
      const edgeLine = (a: Pt, c: Pt): Pt[] =>
        Array.from({ length: STEPS + 1 }, (_, j) => toScreen(a[0] + ((c[0] - a[0]) * j) / STEPS, a[1] + ((c[1] - a[1]) * j) / STEPS));
      const edges = [
        edgeLine(corners[3], corners[0]), // 0: left
        edgeLine(corners[0], corners[1]), // 1: top
        edgeLine(corners[1], corners[2]), // 2: right
        edgeLine(corners[2], corners[3]), // 3: bottom
      ];
      const t = ((b.turn % 4) + 4) % 4;
      return {
        kind: 'box' as const,
        edges,
        sourceEdge: edges[t],
        pin: toScreen(b.cx * W, b.cy * H) as Pt | null,
        handles: BOX_HANDLES.map(([hx, hy]) => toScreen(...at(hx, hy))),
        knob: boxKnob(b),
      };
    }
    const s = l.shape;
    if (s.kind === 'brush') {
      const p = l.strokes[0]?.points;
      return { kind: 'brush' as const, pin: p && p.length >= 2 ? toScreen(p[0] * W, p[1] * H) : null };
    }
    if (s.kind === 'linear') {
      const { p0, mid, dir, perp } = axes(s);
      const at = (along: number, across: number): Pt => {
        const a = along - curveOffset(s.curve, across, long);
        return toScreen(p0[0] + dir[0] * a + perp[0] * across, p0[1] + dir[1] * a + perp[1] * across);
      };
      // Across the whole overlay: the perpendicular extent of its corners.
      const across = viewCorners().map((c) => (c[0] - p0[0]) * perp[0] + (c[1] - p0[1]) * perp[1]);
      const lo = Math.min(...across);
      const hi = Math.max(...across);
      const n = STEPS * 2;
      const line = (along: number): Pt[] => Array.from({ length: n + 1 }, (_, i) => at(along, lo + ((hi - lo) * i) / n));
      const len = Math.hypot((s.x1 - s.x0) * W, (s.y1 - s.y0) * H);
      return {
        kind: 'linear' as const,
        start: line(0),
        centre: line(len / 2),
        end: line(len),
        pin: toScreen(mid[0], mid[1]) as Pt | null,
        curve: at(len / 2, CURVE_HANDLE * long),
      };
    }
    const a = (s.angle * Math.PI) / 180;
    const c = Math.cos(a);
    const sn = Math.sin(a);
    const rx = s.rx * long;
    const ry = s.ry * long;
    const cx = s.cx * W;
    const cy = s.cy * H;
    const leak = formOf(l);
    const k = leak ? bendCurvature(leak.bend, rx) : 0;
    const radii = leak?.kind === 'glow' ? (leak.radii ?? ROUND_RADII) : null;
    /** A glow's outline radius at angle [t] of its own frame (1 for other shapes). */
    const radiusAt = (t: number) => (radii ? leakRadius(radii, t) : 1);
    const at = (u: number, v: number): Pt => toScreen(cx + c * u - sn * v, cy + sn * u + c * v);
    /** A point in the leak's own frame (q: 1 = its radii) through its taper and bend, like the shader. */
    const atQ = (qx: number, qy: number): Pt => {
      const u = qx * rx;
      return at(u, qy * ry * (leak ? taperWidth(leak.taper, qx) : 1) + k * u * u);
    };
    /** Polyline through [corners] (q), [n] points per edge. */
    const polygon = (corners: Pt[], n: number): Pt[] =>
      corners.flatMap((a, i) => {
        const b = corners[(i + 1) % corners.length];
        return Array.from({ length: n }, (_, j) => atQ(a[0] + ((b[0] - a[0]) * j) / n, a[1] + ((b[1] - a[1]) * j) / n));
      });
    const outline = (sc: number): Pt[] => {
      if (leak?.kind === 'streak') {
        // Edges at sc x the half width; a stripe mask's ends fade over the same distance as its sides.
        const ex = s.kind === 'stripe' ? Math.max(0, 1 - ((1 - sc) * ry) / rx) : 1;
        return polygon([[ex, sc], [-ex, sc], [-ex, -sc], [ex, -sc]], STEPS);
      }
      if (leak?.kind === 'triangle') return polygon([[sc, 0], [-sc, sc], [-sc, -sc]], STEPS);
      return Array.from({ length: STEPS * 2 }, (_, i) => {
        const t = (i / (STEPS * 2)) * 2 * Math.PI;
        const rr = radiusAt(t);
        // The shader's edge is (|q| - r) / sqrt(r): the inner line sits (1 - sc) sqrt(r) inside the outline.
        const len = radii ? Math.max(0.01, rr - (1 - sc) * Math.sqrt(rr)) : sc;
        return atQ(len * Math.cos(t), len * Math.sin(t));
      });
    };
    return {
      kind: 'radial' as const,
      outer: outline(1),
      inner: outline(1 - Math.max(0.01, Math.min(0.95, s.feather / 100))),
      pin: at(0, 0) as Pt | null,
      rx: [atQ(radiusAt(0), 0), atQ(-radiusAt(Math.PI), 0)],
      ry:
        leak?.kind === 'triangle'
          ? [atQ(-1, 1), atQ(-1, -1)] // a triangle's: its base corners
          : radii
            ? [atQ(0, radiusAt(Math.PI / 2)), atQ(0, -radiusAt(-Math.PI / 2))]
            : [at(0, ry), at(0, -ry)],
      /** A glow leak's outline points, between the size dots. */
      outlinePts: radii ? radii.map((rr, i) => atQ(rr * Math.cos(radiusAngle(i)), rr * Math.sin(radiusAngle(i)))) : [],
      // A thin leak's knob keeps clear of its width handles.
      knob: at(0, -(leak ? Math.max(ry * KNOB, ry + 0.06 * long) : ry * KNOB)),
      knobBase: at(0, -ry),
      bend: leak ? atQ(0.5, 0) : null,
    };
  };

  const selected = layers.find((l) => l.id === selectedId) ?? null;

  /** Overlay point [p] lies inside a radial shape's outer ellipse (a leak: its outline; a generated leak: its box). */
  const inside = (l: OverlayLayer, p: Pt): boolean => {
    if (l.box) {
      const [u, v] = boxLocal(l.box, W, H, ...toImage(p[0], p[1]));
      return Math.abs(u) <= 1 && Math.abs(v) <= 1;
    }
    const s = l.shape;
    if (s.kind !== 'radial' && s.kind !== 'stripe') return false;
    const [x, y] = toImage(p[0], p[1]);
    const a = (s.angle * Math.PI) / 180;
    const dx = x - s.cx * W;
    const dy = y - s.cy * H;
    const rx = s.rx * long;
    const pu = Math.cos(a) * dx + Math.sin(a) * dy;
    let pv = -Math.sin(a) * dx + Math.cos(a) * dy;
    const leak = formOf(l);
    if (!leak) return (pu / rx) ** 2 + (pv / (s.ry * long)) ** 2 < 1;
    pv -= bendCurvature(leak.bend, rx) * pu * pu;
    const qx = pu / rx;
    const qy = pv / (s.ry * long * taperWidth(leak.taper, qx));
    return leakEdge(leak.kind, qx, qy, leak.radii) < 0 && (leak.kind !== 'streak' || Math.abs(qx) < 1);
  };

  /** Image point [to] in a leak's own frame (q: 1 = its radii), through its bend and taper, like the shader. */
  const toQ = (s: MaskShape, leak: LeakForm, to: Pt): Pt => {
    if (s.kind !== 'radial' && s.kind !== 'stripe') return [0, 0];
    const a = (s.angle * Math.PI) / 180;
    const dx = to[0] - s.cx * W;
    const dy = to[1] - s.cy * H;
    const rx = s.rx * long;
    const pu = Math.cos(a) * dx + Math.sin(a) * dy;
    const pv = -Math.sin(a) * dx + Math.cos(a) * dy - bendCurvature(leak.bend, rx) * pu * pu;
    const qx = pu / rx;
    return [qx, pv / (s.ry * long * taperWidth(leak.taper, qx))];
  };

  const hit = (p: Pt): { id: string; handle: Handle | 'pin'; index?: number } | null => {
    if (!r) return null;
    if (selected) {
      const g = geometry(selected);
      if (g.kind === 'box') {
        if (near(p, g.knob, GRAB)) return { id: selected.id, handle: 'rotate' };
        const hi = g.handles.findIndex((q) => near(p, q, GRAB));
        if (hi >= 0) return { id: selected.id, handle: 'box', index: hi };
        if (near(p, g.pin!, GRAB * 1.5)) return { id: selected.id, handle: 'move' };
        if (props.grabInside && inside(selected, p)) return { id: selected.id, handle: 'move' };
      } else if (g.kind === 'radial') {
        if (near(p, g.knob, GRAB)) return { id: selected.id, handle: 'rotate' };
        if (g.bend && near(p, g.bend, GRAB)) return { id: selected.id, handle: 'bend' };
        const pt = g.outlinePts.findIndex((q) => near(p, q, GRAB));
        if (pt >= 0) return { id: selected.id, handle: 'outline', index: pt };
        if (g.rx.some((q) => near(p, q, GRAB))) return { id: selected.id, handle: 'rx' };
        if (g.ry.some((q) => near(p, q, GRAB))) return { id: selected.id, handle: 'ry' };
        if (near(p, g.pin!, GRAB * 1.5)) return { id: selected.id, handle: 'move' };
        if (props.grabInside && inside(selected, p)) return { id: selected.id, handle: 'move' };
      } else if (g.kind === 'linear') {
        if (near(p, g.curve, GRAB)) return { id: selected.id, handle: 'curve' };
        if (nearPolyline(p, g.start, GRAB)) return { id: selected.id, handle: 'start' };
        if (nearPolyline(p, g.end, GRAB)) return { id: selected.id, handle: 'end' };
        if (nearPolyline(p, g.centre, GRAB)) return { id: selected.id, handle: 'move' };
      }
    }
    for (const l of layers) {
      if (l.id === selectedId) continue;
      const pin = geometry(l).pin;
      if (pin && near(p, pin, GRAB)) return { id: l.id, handle: 'pin' };
    }
    if (props.grabInside) {
      // Topmost (last drawn in the shader) first; a press inside another shape selects it and starts moving it.
      for (const l of [...layers].reverse()) if (l.id !== selectedId && inside(l, p)) return { id: l.id, handle: 'move' };
    }
    return null;
  };

  /** The bend (-100..100) that puts a leak's axis through image point [to], or null too near its middle. */
  const bendAt = (s: MaskShape, to: Pt): number | null => {
    if (s.kind !== 'radial' && s.kind !== 'stripe') return null;
    const a = (s.angle * Math.PI) / 180;
    const dx = to[0] - s.cx * W;
    const dy = to[1] - s.cy * H;
    const rx = s.rx * long;
    const u = Math.cos(a) * dx + Math.sin(a) * dy;
    const v = -Math.sin(a) * dx + Math.cos(a) * dy;
    if (Math.abs(u) < rx * 0.15) return null;
    // v = k u², k = bend / 100 / rx.
    return Math.round(Math.min(100, Math.max(-100, (100 * v * rx) / (u * u))) * 10) / 10;
  };

  /** The shape after dragging [handle] from image point [from] to [to]. */
  const dragShape = (s: MaskShape, handle: Handle, from: Pt, to: Pt, radii?: readonly number[], snap = false): MaskShape => {
    const dx = (to[0] - from[0]) / W;
    const dy = (to[1] - from[1]) / H;
    if (s.kind === 'brush') return s;
    if (s.kind === 'linear') {
      if (handle === 'curve') {
        // The bend that puts the centre line through the pointer.
        const { mid, dir, perp } = axes(s);
        const vx = to[0] - mid[0];
        const vy = to[1] - mid[1];
        const across = vx * perp[0] + vy * perp[1];
        if (Math.abs(across) < long * 0.02) return s;
        const along = vx * dir[0] + vy * dir[1];
        const curve = (-along * long * 100) / (CURVE_SCALE * 4 * across * across);
        return { ...s, curve: Math.round(Math.min(100, Math.max(-100, curve)) * 10) / 10 };
      }
      if (handle === 'start') return { ...s, x0: s.x0 + dx, y0: s.y0 + dy };
      if (handle === 'end') return { ...s, x1: s.x1 + dx, y1: s.y1 + dy };
      return { ...s, x0: s.x0 + dx, y0: s.y0 + dy, x1: s.x1 + dx, y1: s.y1 + dy };
    }
    if (handle === 'move') return { ...s, cx: s.cx + dx, cy: s.cy + dy };
    const vx = to[0] - s.cx * W;
    const vy = to[1] - s.cy * H;
    const a = (s.angle * Math.PI) / 180;
    if (handle === 'rotate') return { ...s, angle: angleAbout(s.cx * W, s.cy * H, to, snap) };
    // Radius along the ellipse's own (rotated) axis; a reshaped glow's dot sits on its outline, [radii] times out.
    const su = Math.cos(a) * vx + Math.sin(a) * vy;
    const sv = -Math.sin(a) * vx + Math.cos(a) * vy;
    const r = radii ? (handle === 'rx' ? leakRadius(radii, su >= 0 ? 0 : Math.PI) : leakRadius(radii, sv >= 0 ? Math.PI / 2 : -Math.PI / 2)) : 1;
    return handle === 'rx' ? { ...s, rx: Math.max(0.01, Math.abs(su) / r / long) } : { ...s, ry: Math.max(0.01, Math.abs(sv) / r / long) };
  };

  let body = null;
  if (r) {
    const stroke = { fill: 'none', stroke: '#fff', vectorEffect: 'non-scaling-stroke' as const };
    const shadow = { fill: 'none', stroke: 'rgba(0,0,0,0.45)', strokeWidth: 3 };
    const line = (d: string, width: number, dash?: string) => (
      <>
        <path d={d} {...shadow} strokeDasharray={dash} />
        <path d={d} {...stroke} strokeWidth={width} strokeDasharray={dash} />
      </>
    );
    const dot = (p: Pt, radius: number, filled: boolean) => (
      <circle cx={p[0]} cy={p[1]} r={radius} fill={filled ? '#fff' : 'rgba(0,0,0,0.35)'} stroke="#fff" strokeWidth={1.5} />
    );
    let cursor = null;
    if (painter && cursorAt) {
      // Brush size on screen: one radius along x from the image point under the cursor.
      const c = toImage(cursorAt[0], cursorAt[1]);
      const e = toScreen(c[0] + brush.radius * long, c[1]);
      const rs = Math.max(2, Math.hypot(e[0] - cursorAt[0], e[1] - cursorAt[1]));
      const erase = tool === 'erase';
      cursor = (
        <g pointerEvents="none">
          <circle cx={cursorAt[0]} cy={cursorAt[1]} r={rs} fill="none" stroke="rgba(0,0,0,0.5)" strokeWidth={3} />
          <circle cx={cursorAt[0]} cy={cursorAt[1]} r={rs} fill="none" stroke="#fff" strokeWidth={1.2} />
          {brush.hardness > 0 && (
            <circle cx={cursorAt[0]} cy={cursorAt[1]} r={rs * (brush.hardness / 100) * 0.95} fill="none" stroke="#fff" strokeWidth={1} strokeDasharray="3 3" />
          )}
          {erase ? (
            <path d={`M${cursorAt[0] - 4},${cursorAt[1]} h8`} stroke="#fff" strokeWidth={1.5} />
          ) : (
            <path d={`M${cursorAt[0] - 4},${cursorAt[1]} h8 M${cursorAt[0]},${cursorAt[1] - 4} v8`} stroke="#fff" strokeWidth={1.5} />
          )}
        </g>
      );
    }
    body = (
      <>
        <defs>
          <clipPath id={clipId}>
            <rect x={r[0]} y={r[1]} width={r[2]} height={r[3]} />
          </clipPath>
        </defs>
        <g opacity={painter ? 0.4 : 1}>
          {layers.map((l) => {
            const g = geometry(l);
            if (l.id !== selectedId) return g.pin ? <g key={l.id} opacity={l.enabled ? 1 : 0.5}>{dot(g.pin, 6, false)}</g> : null;
            if (g.kind === 'brush') return null;
            if (g.kind === 'box') {
              return (
                <g key={l.id}>
                  <g clipPath={`url(#${clipId})`}>
                    {g.edges.map((e, i) => <g key={i}>{line(path(e), 1.5, '6 5')}</g>)}
                    {line(path(g.sourceEdge), 3)}
                  </g>
                  {line(`M${g.pin![0]},${g.pin![1]} L${g.knob[0]},${g.knob[1]}`, 1.2)}
                  {dot(g.knob, 6, false)}
                  {g.handles.map((p, i) => <g key={i}>{dot(p, 5, true)}</g>)}
                  {dot(g.pin!, 6.5, true)}
                </g>
              );
            }
            if (g.kind === 'linear') {
              return (
                <g key={l.id}>
                  <g clipPath={`url(#${clipId})`}>
                    {line(path(g.start), 1.5)}
                    {line(path(g.centre), 2.5)}
                    {line(path(g.end), 1.5, '6 5')}
                  </g>
                  {dot(g.pin!, 6, true)}
                  <rect x={g.curve[0] - 5} y={g.curve[1] - 5} width={10} height={10} fill="rgba(0,0,0,0.35)" stroke="#fff" strokeWidth={1.5} />
                </g>
              );
            }
            return (
              <g key={l.id}>
                <g clipPath={`url(#${clipId})`}>
                  {line(path(g.outer, true), 2)}
                  {line(path(g.inner, true), 1.2, '6 5')}
                </g>
                {line(`M${g.knobBase[0]},${g.knobBase[1]} L${g.knob[0]},${g.knob[1]}`, 1.2)}
                {dot(g.knob, 6, false)}
                {[...g.rx, ...g.ry].map((p, i) => <g key={i}>{dot(p, 5, true)}</g>)}
                {g.outlinePts.map((p, i) => <g key={`o${i}`}>{dot(p, 4.5, false)}</g>)}
                {g.bend && <rect x={g.bend[0] - 5} y={g.bend[1] - 5} width={10} height={10} fill="rgba(0,0,0,0.35)" stroke="#fff" strokeWidth={1.5} />}
                {dot(g.pin!, 7, true)}
              </g>
            );
          })}
        </g>
        {cursor}
      </>
    );
  }

  const cursorStyle = painter
    ? 'none'
    : hover === 'rotate' || hover === 'curve' || hover === 'bend' || hover === 'outline'
      ? 'grab'
      : hover === 'pin'
        ? 'pointer'
        : hover
          ? 'move'
          : undefined;

  /** Image point -> stroke point (image fractions, rounded: strokes stay small in memory). */
  const fraction = (p: Pt): number[] => [Math.round((p[0] / W) * 1e5) / 1e5, Math.round((p[1] / H) * 1e5) / 1e5];

  return (
    <svg
      className="overlay mask-overlay"
      style={{ cursor: cursorStyle, pointerEvents: passThrough ? 'none' : undefined }}
      ref={(el) => {
        if (!el) return;
        const b = el.getBoundingClientRect();
        if (!box || box.w !== b.width || box.h !== b.height) setBox({ w: b.width, h: b.height });
      }}
      onPointerDown={(e) => {
        if (e.isPrimary) down.current.clear();
        down.current.add(e.pointerId);
        if (down.current.size > 1) {
          // Pinch: give up the first finger's stroke or drag and let the preview have both fingers. A stroke just
          // begun is dropped (the first finger of the pinch), a longer one kept (MaskOverlay.kt's PAN_GRACE_MS).
          const pt = painting.current;
          const d = drag.current;
          painting.current = null;
          drag.current = null;
          if (pt) {
            props.onStrokeEnd();
            if (e.timeStamp - pt.at < PINCH_GRACE_MS) props.onStrokeCancel?.(pt.layerId);
          }
          if (d) {
            if (d.startBox) props.onBoxChange?.(d.id, d.startBox);
            else onChange(d.id, d.start);
          }
          return;
        }
        if (e.button !== 0 || !r) return;
        const p = local(e);
        if (painter) {
          if (!selected) return;
          e.stopPropagation();
          e.currentTarget.setPointerCapture(e.pointerId);
          const img = toImage(p[0], p[1]);
          const s: BrushStroke = {
            id: newId(),
            erase: tool === 'erase' || e.altKey,
            auto: brush.auto,
            radius: brush.radius,
            hardness: brush.hardness,
            flow: brush.flow,
            points: fraction(img),
          };
          painting.current = { layerId: selected.id, strokeId: s.id, last: img, at: e.timeStamp };
          props.onStrokeBegin(selected.id, s);
          return;
        }
        const h = hit(p);
        if (!h) return; // elsewhere: the preview's own gestures
        e.stopPropagation();
        if (h.handle === 'pin') {
          onSelect(h.id);
          return;
        }
        const layer = layers.find((l) => l.id === h.id);
        if (!layer) return;
        if (h.id !== selectedId) onSelect(h.id);
        e.currentTarget.setPointerCapture(e.pointerId);
        drag.current = { id: h.id, handle: h.handle, start: layer.shape, startBox: layer.box, from: toImage(p[0], p[1]), index: h.index ?? 0 };
      }}
      onPointerMove={(e) => {
        const p = local(e);
        if (painter) setCursorAt(p);
        if (!r) return;
        const pt = painting.current;
        if (pt) {
          e.stopPropagation();
          const img = toImage(p[0], p[1]);
          if (Math.hypot(img[0] - pt.last[0], img[1] - pt.last[1]) < Math.max(0.5, brush.radius * long * POINT_STEP)) return;
          pt.last = img;
          props.onStrokeExtend(pt.layerId, pt.strokeId, fraction(img));
          return;
        }
        const d = drag.current;
        if (!d) {
          if (!painter) setHover(hit(p)?.handle ?? null);
          return;
        }
        e.stopPropagation();
        if (d.startBox) {
          const to = toImage(p[0], p[1]);
          const dx = to[0] - d.from[0];
          const dy = to[1] - d.from[1];
          const { turn: _turn, ...b0 } = d.startBox;
          if (d.handle === 'move') props.onBoxChange?.(d.id, { ...b0, cx: b0.cx + dx / W, cy: b0.cy + dy / H });
          else if (d.handle === 'rotate') props.onBoxChange?.(d.id, { ...b0, angle: angleAbout(b0.cx * W, b0.cy * H, to, e.shiftKey) });
          else props.onBoxChange?.(d.id, boxStretched(b0, W, H, ...(BOX_HANDLES[d.index] ?? [0, 0]), dx, dy));
          return;
        }
        if (d.handle === 'outline') {
          // The point follows the pointer along its own direction from the centre.
          const layer = layers.find((x) => x.id === d.id);
          const leak = layer && formOf(layer);
          if (!leak) return;
          const q = toQ(d.start, leak, toImage(p[0], p[1]));
          const t = radiusAngle(d.index);
          const rr = Math.min(LEAK_RADIUS_MAX, Math.max(LEAK_RADIUS_MIN, q[0] * Math.cos(t) + q[1] * Math.sin(t)));
          const radii = [...(leak.radii ?? ROUND_RADII)];
          radii[d.index] = Math.round(rr * 1000) / 1000;
          props.onReshape?.(d.id, radii);
          return;
        }
        if (d.handle === 'bend') {
          const b = bendAt(d.start, toImage(p[0], p[1]));
          if (b == null) return;
          if (d.start.kind === 'stripe') onChange(d.id, { ...d.start, bend: b });
          else props.onBend?.(d.id, b);
          return;
        }
        const dl = layers.find((x) => x.id === d.id);
        const form = dl && formOf(dl);
        onChange(d.id, dragShape(d.start, d.handle, d.from, toImage(p[0], p[1]), form?.kind === 'glow' ? form.radii : undefined, e.shiftKey));
      }}
      onPointerUp={(e) => {
        pointerUp(e.pointerId);
        if (painting.current) {
          e.stopPropagation();
          painting.current = null;
          props.onStrokeEnd();
          return;
        }
        if (!drag.current) return;
        e.stopPropagation();
        drag.current = null;
      }}
      onPointerCancel={(e) => {
        pointerUp(e.pointerId);
        if (painting.current) props.onStrokeEnd();
        painting.current = null;
        drag.current = null;
      }}
      onPointerLeave={() => setCursorAt(null)}
      onDoubleClick={(e) => {
        if (painter) e.stopPropagation(); // painting: Z zooms instead
      }}
    >
      {body}
    </svg>
  );
}
