import { useId, useRef, useState } from 'react';
import type { HealSpot } from '../../engine/develop/HealSpots';
import { ZoomMath } from '../../engine/gl/Zoom';
import type { LensTransform } from '../../engine/lens/LensTransform';
import type { HealPinVisibility } from './HealPanel';

type Pt = [number, number];

/** A press this close (CSS pixels) to a pin or source handle grabs it. */
const GRAB = 12;
/** Fewest CSS pixels a stroke is drawn with, so a tiny one stays visible. */
const MIN_DRAW = 5;
/** A second finger this soon after a stroke was started makes it the start of a pinch: the stroke is dropped. */
const PINCH_GRACE_MS = 150;
/** A new stroke point after the pointer moved this fraction of the brush radius. */
const POINT_STEP = 0.25;

interface Props {
  /** Geometry of the view the preview shows (with the crop). */
  lens: LensTransform;
  spots: readonly HealSpot[];
  selectedId: string | null;
  resolvedSources: ReadonlyMap<string, readonly [number, number]>;
  /** The brush for new strokes: radius (fraction of the long side), shown as the cursor. */
  radius: number;
  /** New strokes start with a draggable source (otherwise the engine picks the texture donor). */
  chooseSource: boolean;
  /** Where a new stroke's source lies relative to its start (image fractions), when [chooseSource]. */
  sourceOffset: readonly [number, number];
  /** Absolute source point picked via Alt/Option+click, applied on the next stroke start. */
  pickedSource: readonly [number, number] | null;
  /** Pin overlay visibility mode: 'auto' shows on hover/selection, 'always' shows all, 'hidden' hides pins. */
  pinVisibility: HealPinVisibility;
  /** Frame (plus margin) around the photo in the fit view, CSS pixels. */
  frame: number;
  /** Frame alone, CSS pixels: the zoomed view keeps it around the photo. */
  zoomFrame: number;
  zoomCenter: [number, number] | null;
  zoomScale: number;
  /** Space held: presses go to the preview (pan). */
  passThrough: boolean;
  /** Alt/Option held: click picks a source point on the photo. */
  altHeld: boolean;
  onSelect: (id: string | null) => void;
  onPickSource: (x: number, y: number) => void;
  /** A press on the photo starts a stroke at image fractions (x, y) with [source]; returns its id, or null when full. */
  onAdd: (x: number, y: number, source: [number, number] | null) => string | null;
  /** The stroke grows by a point (image fractions) as the pointer moves. */
  onExtend: (id: string, x: number, y: number) => void;
  /** The pointer lifted: the stroke is complete. */
  onEnd: () => void;
  /** The stroke just started is dropped (a second finger came down to pinch), with no redo step. */
  onCancelAdd: () => void;
  /** A stroke's source is dragged to image fractions (x, y): it is the new offset for the whole stroke. */
  onSource: (id: string, x: number, y: number) => void;
  /** A stroke's destination is dragged by image fraction delta (dx, dy). */
  onMove: (id: string, dx: number, dy: number) => void;
}

/**
 * Pro Healing & Clone canvas overlay:
 * - Click or drag on empty space to heal/clone a continuous stroke;
 * - Alt/Option+click anywhere on the photo to sample a source point;
 * - Click an existing spot pin to select it, drag it to reposition, or drag its dashed source handle to adjust donor;
 * - Synchronized live source reticle when hovering in Manual Source / Clone mode;
 * - Pin visibility modes ('auto' / 'always' / 'hidden', shortcut H) so white outlines never obscure repaired pixels.
 */
export function HealOverlay(props: Props) {
  const {
    lens,
    spots,
    selectedId,
    resolvedSources,
    radius,
    chooseSource,
    sourceOffset,
    pickedSource,
    pinVisibility,
    frame,
    zoomFrame,
    zoomCenter,
    zoomScale,
    passThrough,
    altHeld,
  } = props;
  const [box, setBox] = useState<{ w: number; h: number } | null>(null);
  const [cursorAt, setCursorAt] = useState<Pt | null>(null);
  const painting = useRef<{ id: string; last: Pt; at: number; radiusPx: number } | null>(null);
  const draggingSource = useRef<{ id: string; from: Pt; start: readonly [number, number] } | null>(null);
  const draggingSpot = useRef<{ id: string; last: Pt } | null>(null);
  const down = useRef(new Set<number>());
  const dpr = window.devicePixelRatio || 1;
  const uid = useId().replace(/[^\w-]/g, '');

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
  /** A disk radius [rad] (fraction of the long side) in overlay pixels, measured at image fractions (x, y). */
  const radiusPx = (x: number, y: number, rad: number) => {
    const c = toScreen(x * W, y * H);
    const e = toScreen(x * W + rad * long, y * H);
    return Math.max(MIN_DRAW, Math.hypot(e[0] - c[0], e[1] - c[1]));
  };
  /** Whether [p] lies on the photo (strokes start only there; the frame and margin belong to the preview). */
  const onPhoto = (p: Pt) => {
    const ix = (p[0] - r![0]) / r![2];
    const iy = (p[1] - r![1]) / r![3];
    return ix >= 0 && ix <= 1 && iy >= 0 && iy <= 1;
  };
  const clamp01 = (v: number) => Math.min(1, Math.max(0, v));

  /** A stroke's points as overlay pixels, shifted by [shift] (image fractions). */
  const points = (s: HealSpot, shift: readonly [number, number] = [0, 0]): Pt[] => {
    const out: Pt[] = [toScreen((s.x + shift[0]) * W, (s.y + shift[1]) * H)];
    for (let i = 0; i + 1 < s.path.length; i += 2) out.push(toScreen((s.path[i] + shift[0]) * W, (s.path[i + 1] + shift[1]) * H));
    return out;
  };
  const pathOf = (pts: Pt[]) => (pts.length === 1 ? `M${pts[0][0]},${pts[0][1]} l0.01,0` : `M${pts.map((p) => `${p[0]},${p[1]}`).join(' L')}`);

  const selected = spots.find((s) => s.id === selectedId) ?? null;
  const effectiveSource = (s: HealSpot): readonly [number, number] | null => s.source ?? resolvedSources.get(s.id) ?? null;
  const sourceCircle = (s: HealSpot): { c: Pt; rad: number; src: readonly [number, number] } | null => {
    const src = effectiveSource(s);
    return src ? { c: toScreen(src[0] * W, src[1] * H), rad: radiusPx(src[0], src[1], s.radius), src } : null;
  };

  /** Finds an existing spot whose pin center is within GRAB pixels of pointer [p]. */
  const hitSpot = (p: Pt): HealSpot | null => {
    if (pinVisibility === 'hidden') return null;
    let best: HealSpot | null = null;
    let bestDist = GRAB;
    for (let i = spots.length - 1; i >= 0; i--) {
      const s = spots[i];
      const c = toScreen(s.x * W, s.y * H);
      const d = Math.hypot(p[0] - c[0], p[1] - c[1]);
      if (d <= bestDist) {
        bestDist = d;
        best = s;
      }
    }
    return best;
  };

  const newSource = (x: number, y: number): [number, number] => {
    if (pickedSource) return [clamp01(pickedSource[0]), clamp01(pickedSource[1])];
    return [clamp01(x + sourceOffset[0]), clamp01(y + sourceOffset[1])];
  };

  /** A stroke's outline: a thick round-capped path with its inside cut out, so only a ring of it shows. */
  const outline = (key: string, pts: Pt[], rad: number, sel: boolean, dashed: boolean, faint = false) => {
    const id = `heal-${uid}-${key}`;
    const w = 2 * rad;
    const dash = dashed ? '7 6' : undefined;
    // The stroke being painted is shown as a red see-through band (one path, so overlaps don't darken) until the pointer lifts.
    const live = painting.current?.id === key;
    const strokeAlpha = faint ? 0.45 : sel ? 1 : 0.72;
    return (
      <g key={key}>
        <defs>
          <mask id={id} maskUnits="userSpaceOnUse" x={-10000} y={-10000} width={20000} height={20000}>
            <rect x={-10000} y={-10000} width={20000} height={20000} fill="#fff" />
            <path d={pathOf(pts)} fill="none" stroke="#000" strokeWidth={Math.max(0, w - 2)} strokeLinecap="round" strokeLinejoin="round" />
          </mask>
        </defs>
        <path
          d={pathOf(pts)}
          fill="none"
          stroke={live ? 'rgba(255,48,48,0.45)' : sel ? 'rgba(255,255,255,0.10)' : 'rgba(255,255,255,0.04)'}
          strokeWidth={w}
          strokeLinecap="round"
          strokeLinejoin="round"
        />
        <g mask={`url(#${id})`}>
          <path d={pathOf(pts)} fill="none" stroke={`rgba(0,0,0,${0.55 * strokeAlpha})`} strokeWidth={w + 3.5} strokeLinecap="round" strokeLinejoin="round" strokeDasharray={dash} />
          <path d={pathOf(pts)} fill="none" stroke={`rgba(255,255,255,${strokeAlpha})`} strokeWidth={w + 1.5} strokeLinecap="round" strokeLinejoin="round" strokeDasharray={dash} />
        </g>
      </g>
    );
  };

  const showPins = pinVisibility === 'always' || (pinVisibility === 'auto' && cursorAt != null);

  let body: React.ReactNode = null;
  if (r) {
    const cursorImg = cursorAt && onPhoto(cursorAt) ? toImage(cursorAt[0], cursorAt[1]) : null;
    const cursorRad = radiusPx(0.5, 0.5, radius);
    const previewSrcPt: Pt | null =
      cursorImg && chooseSource && !altHeld && !painting.current && !draggingSource.current && !draggingSpot.current
        ? (() => {
            const sx = pickedSource ? pickedSource[0] : clamp01(cursorImg[0] / W + sourceOffset[0]);
            const sy = pickedSource ? pickedSource[1] : clamp01(cursorImg[1] / H + sourceOffset[1]);
            return toScreen(sx * W, sy * H);
          })()
        : null;

    body = (
      <g pointerEvents="none">
        {spots.map((s) => {
          const sel = s.id === selectedId;
          const live = painting.current?.id === s.id;
          if (!live && pinVisibility === 'hidden') return null;
          if (!live && !showPins && !sel) return null;
          const rad = radiusPx(s.x, s.y, s.radius);
          const anchor = toScreen(s.x * W, s.y * H);
          const showFullOutline = live || sel || pinVisibility === 'always';
          const srcAnchor = sel ? effectiveSource(s) : s.source;
          const srcPts = srcAnchor && (sel || pinVisibility === 'always') ? points(s, [srcAnchor[0] - s.x, srcAnchor[1] - s.y]) : null;
          const autoSrc = sel && s.source == null && srcAnchor != null;
          return (
            <g key={s.id}>
              {srcPts && (
                <>
                  <line x1={anchor[0]} y1={anchor[1]} x2={srcPts[0][0]} y2={srcPts[0][1]} stroke="rgba(0,0,0,0.55)" strokeWidth={sel ? 3 : 2} />
                  <line
                    x1={anchor[0]}
                    y1={anchor[1]}
                    x2={srcPts[0][0]}
                    y2={srcPts[0][1]}
                    stroke={autoSrc ? 'rgba(130,210,255,0.85)' : sel ? '#fff' : 'rgba(255,255,255,0.65)'}
                    strokeWidth={sel ? 1.5 : 1}
                    strokeDasharray={autoSrc ? '4 4' : undefined}
                  />
                  {outline(`${s.id}-src`, srcPts, rad, sel, true, autoSrc)}
                </>
              )}
              {showFullOutline ? (
                outline(s.id, points(s), rad, sel, false)
              ) : (
                // Compact pin dot in Auto visibility so healed pixels remain completely unobstructed.
                <g>
                  <circle cx={anchor[0]} cy={anchor[1]} r={4.5} fill="rgba(0,0,0,0.55)" stroke="#fff" strokeWidth={1.3} />
                </g>
              )}
              {showPins && !live && (
                <circle
                  cx={anchor[0]}
                  cy={anchor[1]}
                  r={sel ? 4.5 : 3.2}
                  fill={sel ? '#fff' : 'rgba(255,255,255,0.85)'}
                  stroke="rgba(0,0,0,0.75)"
                  strokeWidth={1.3}
                />
              )}
            </g>
          );
        })}

        {/* Synchronized live source reticle while hovering in Manual Source / Clone mode */}
        {previewSrcPt && cursorAt && (
          <g>
            <line x1={cursorAt[0]} y1={cursorAt[1]} x2={previewSrcPt[0]} y2={previewSrcPt[1]} stroke="rgba(255,255,255,0.35)" strokeWidth={1} strokeDasharray="3 4" />
            <circle cx={previewSrcPt[0]} cy={previewSrcPt[1]} r={cursorRad} fill="none" stroke="rgba(0,0,0,0.45)" strokeWidth={2.5} strokeDasharray="5 4" />
            <circle cx={previewSrcPt[0]} cy={previewSrcPt[1]} r={cursorRad} fill="none" stroke="rgba(255,255,255,0.75)" strokeWidth={1.2} strokeDasharray="5 4" />
            <path d={`M${previewSrcPt[0] - 4},${previewSrcPt[1]} h8 M${previewSrcPt[0]},${previewSrcPt[1] - 4} v8`} stroke="#fff" strokeWidth={1.2} />
          </g>
        )}

        {/* Brush cursor (or Alt+click source sampler crosshair) */}
        {cursorAt && !painting.current && !draggingSource.current && !draggingSpot.current && !passThrough && onPhoto(cursorAt) && (
          altHeld ? (
            <g>
              <circle cx={cursorAt[0]} cy={cursorAt[1]} r={Math.max(8, cursorRad)} fill="none" stroke="rgba(0,0,0,0.65)" strokeWidth={3.5} />
              <circle cx={cursorAt[0]} cy={cursorAt[1]} r={Math.max(8, cursorRad)} fill="none" stroke="#6ee7ff" strokeWidth={1.6} />
              <path
                d={`M${cursorAt[0] - 9},${cursorAt[1]} h18 M${cursorAt[0]},${cursorAt[1] - 9} v18`}
                stroke="rgba(0,0,0,0.7)"
                strokeWidth={3}
              />
              <path d={`M${cursorAt[0] - 8},${cursorAt[1]} h16 M${cursorAt[0]},${cursorAt[1] - 8} v16`} stroke="#6ee7ff" strokeWidth={1.5} />
            </g>
          ) : (
            <g>
              <circle cx={cursorAt[0]} cy={cursorAt[1]} r={cursorRad} fill="none" stroke="rgba(0,0,0,0.5)" strokeWidth={3.5} />
              <circle cx={cursorAt[0]} cy={cursorAt[1]} r={cursorRad} fill="none" stroke="#fff" strokeWidth={1.5} />
            </g>
          )
        )}
      </g>
    );
  }

  return (
    <svg
      className="overlay mask-overlay"
      style={{ cursor: 'none', pointerEvents: passThrough ? 'none' : undefined }}
      ref={(el) => {
        if (!el) return;
        const b = el.getBoundingClientRect();
        if (!box || box.w !== b.width || box.h !== b.height) setBox({ w: b.width, h: b.height });
      }}
      onPointerDown={(e) => {
        if (e.isPrimary) down.current.clear();
        down.current.add(e.pointerId);
        if (down.current.size > 1) {
          // A second finger is a pinch for the preview: give up what the first one started. A stroke just begun is
          // dropped (the pinch's first finger), a longer one kept; a source drag goes back.
          const p = painting.current;
          const d = draggingSource.current;
          painting.current = null;
          draggingSource.current = null;
          draggingSpot.current = null;
          if (p) {
            props.onEnd();
            if (e.timeStamp - p.at < PINCH_GRACE_MS) props.onCancelAdd();
          }
          if (d) props.onSource(d.id, d.start[0], d.start[1]);
          return;
        }
        if (e.button !== 0 || !r) return;
        const p = local(e);
        if (!onPhoto(p)) return;

        // Alt/Option + click samples a source anchor directly on the photo.
        if (e.altKey || altHeld) {
          e.stopPropagation();
          const img = toImage(p[0], p[1]);
          props.onPickSource(clamp01(img[0] / W), clamp01(img[1] / H));
          return;
        }

        // 1. Selected stroke's source circle (manual or resolved auto-source) is draggable.
        const sc = selected && pinVisibility !== 'hidden' ? sourceCircle(selected) : null;
        if (selected && sc && Math.hypot(p[0] - sc.c[0], p[1] - sc.c[1]) < Math.max(sc.rad, GRAB)) {
          e.stopPropagation();
          e.currentTarget.setPointerCapture(e.pointerId);
          setCursorAt(null);
          draggingSource.current = { id: selected.id, from: toImage(p[0], p[1]), start: sc.src };
          return;
        }

        // 2. Clicking an existing spot's pin selects it and allows dragging it on canvas.
        const hit = hitSpot(p);
        if (hit) {
          e.stopPropagation();
          e.currentTarget.setPointerCapture(e.pointerId);
          props.onSelect(hit.id);
          draggingSpot.current = { id: hit.id, last: toImage(p[0], p[1]) };
          return;
        }

        // 3. Otherwise start a brand new stroke.
        e.stopPropagation();
        e.currentTarget.setPointerCapture(e.pointerId);
        setCursorAt(null);
        const img = toImage(p[0], p[1]);
        const x = clamp01(img[0] / W);
        const y = clamp01(img[1] / H);
        const id = props.onAdd(x, y, chooseSource ? newSource(x, y) : null);
        if (id) painting.current = { id, last: img, at: e.timeStamp, radiusPx: radius * long };
      }}
      onPointerMove={(e) => {
        const p = local(e);
        setCursorAt(p);
        if (!r) return;
        const ds = draggingSource.current;
        if (ds) {
          e.stopPropagation();
          const img = toImage(p[0], p[1]);
          props.onSource(ds.id, clamp01(ds.start[0] + (img[0] - ds.from[0]) / W), clamp01(ds.start[1] + (img[1] - ds.from[1]) / H));
          return;
        }
        const dm = draggingSpot.current;
        if (dm) {
          e.stopPropagation();
          const img = toImage(p[0], p[1]);
          const dx = (img[0] - dm.last[0]) / W;
          const dy = (img[1] - dm.last[1]) / H;
          if (Math.abs(dx) > 1e-5 || Math.abs(dy) > 1e-5) {
            dm.last = img;
            props.onMove(dm.id, dx, dy);
          }
          return;
        }
        const pt = painting.current;
        if (!pt) return;
        e.stopPropagation();
        const img = toImage(p[0], p[1]);
        if (Math.hypot(img[0] - pt.last[0], img[1] - pt.last[1]) < Math.max(1, pt.radiusPx * POINT_STEP)) return;
        pt.last = img;
        props.onExtend(pt.id, clamp01(img[0] / W), clamp01(img[1] / H));
      }}
      onPointerUp={(e) => {
        down.current.delete(e.pointerId);
        if (painting.current) {
          e.stopPropagation();
          painting.current = null;
          props.onEnd();
        } else if (draggingSource.current) {
          e.stopPropagation();
          draggingSource.current = null;
        } else if (draggingSpot.current) {
          e.stopPropagation();
          draggingSpot.current = null;
        }
      }}
      onPointerCancel={(e) => {
        down.current.delete(e.pointerId);
        if (painting.current) props.onEnd();
        painting.current = null;
        draggingSource.current = null;
        draggingSpot.current = null;
      }}
      onPointerLeave={() => setCursorAt(null)}
      onDoubleClick={(e) => e.stopPropagation()} // Z zooms instead
    >
      {body}
    </svg>
  );
}
