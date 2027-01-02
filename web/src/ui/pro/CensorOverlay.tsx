import { useRef, useState } from 'react';
import { CENSOR_CORNER, CENSOR_FADE_MAX, INK_LOOKS, PRESSURE_MIN_RADIUS, bendTowards, lengthTo, newCensorShape, shapeAt, shapeOutline, type CensorLayer, type CensorShape, type CensorStroke } from '../../engine/develop/Censor';
import { newId } from '../../engine/develop/Masks';
import { ZoomMath } from '../../engine/gl/Zoom';
import type { LensTransform } from '../../engine/lens/LensTransform';

type Pt = [number, number];

/** What a press on the photo does. */
export type CensorTool = 'paint' | 'erase' | 'ellipse' | 'rect' | 'stripe' | 'pick';

/** What new strokes start with (the panel's brush settings; never changes strokes already painted). */
export interface CensorBrush {
  /** Fraction of the long side. */
  radius: number;
  hardness: number;
  /** 0..100: how far the drawn line trails the pointer (a steadier line for a mouse or a shaky hand). */
  smoothing: number;
  /** Display sRGB "#rrggbb", or null: the area's own colours. */
  colour: string | null;
  colourMix: number;
}

/** A press this close (CSS pixels) to a handle grabs it. */
const GRAB = 12;
/** Fewest CSS pixels a brush ring is drawn with. */
const MIN_DRAW = 4;
/** A second finger this soon after a stroke started turns it into a pinch: the stroke is dropped. */
const PINCH_GRACE_MS = 150;
/** A new point once the (smoothed) pointer moved this fraction of the brush radius: the spline fills between. */
const POINT_STEP = 0.15;
/** A shape's smallest radius, and what a tap without a drag makes (fractions of the long side). */
const MIN_SHAPE = 0.003;
const TAP_SHAPE = 0.05;
/** Handles of a shape; a stripe also has one to bend it, halfway to its end. */
type Handle = 'move' | 'rx' | 'ry' | 'turn' | 'bend';

interface Props {
  lens: LensTransform;
  layer: CensorLayer | null;
  /** The shape with the handles, or null. */
  shapeId: string | null;
  tool: CensorTool;
  brush: CensorBrush;
  frame: number;
  zoomFrame: number;
  zoomCenter: [number, number] | null;
  zoomScale: number;
  /** Space held: presses go to the preview (pan). */
  passThrough: boolean;
  /** Starts [stroke] on the selected layer; false when it can't take more. */
  onBegin: (stroke: CensorStroke) => boolean;
  /** More points (image fractions, flat) and, for a pen stroke, one width each. */
  onExtend: (strokeId: string, points: number[], widths: number[]) => void;
  onEnd: () => void;
  /** Drops the stroke just begun (a pinch), no redo step. */
  onCancel: () => void;
  onSelectShape: (id: string) => void;
  /** Starts [shape] on the selected layer; false when it can't take more. */
  onAddShape: (shape: CensorShape) => boolean;
  /** A shape moved, grew or turned. */
  onShape: (shape: CensorShape) => void;
  /** The eyedropper picked image fractions (x, y). */
  onPick: (x: number, y: number) => void;
}

/**
 * The censor brush over the preview (fit or 100% view). Paint drags lay a stroke on the selected layer, which the
 * censor pass draws live underneath; Erase (or Alt, or a pen's eraser end) takes coverage away. Built for smooth lines:
 * every coalesced pointer sample is used (a fast mouse or pen sends several per frame), a stabiliser ([brush.smoothing])
 * lets the line trail the pointer and drops the jitter, and the stroke is a spline through its points, so even a few
 * points give a round curve. A pen's pressure changes the radius only (PRESSURE_MIN_RADIUS..1), never the cover.
 * The shape tools drag out a new ellipse, rectangle or stripe each time; the selected one has handles to move, size, turn
 * and (a stripe) bend it, the others a dot to select them by. Presses outside the photo, with Space or with a second finger are the preview's own
 * (pan, pinch).
 */
export function CensorOverlay(props: Props) {
  const { lens, layer, shapeId, tool, brush, frame, zoomFrame, zoomCenter, zoomScale, passThrough } = props;
  const [box, setBox] = useState<{ w: number; h: number } | null>(null);
  const [cursorAt, setCursorAt] = useState<Pt | null>(null);
  const [eraseHeld, setEraseHeld] = useState(false);
  const painting = useRef<{
    id: string;
    at: number;
    /** Stabilised position (image px) and the last point added. */
    s: Pt;
    last: Pt;
    raw: Pt;
    pen: boolean;
    pressure: number;
    stepPx: number;
  } | null>(null);
  const dragging = useRef<{ kind: 'new' | Handle; from: Pt; start: CensorShape; now: CensorShape } | null>(null);
  const down = useRef(new Set<number>());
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

  const toScreen = (x: number, y: number): Pt => {
    const o = lens.output(x, y);
    return [r![0] + (o[0] / lens.outputWidth) * r![2], r![1] + (o[1] / lens.outputHeight) * r![3]];
  };
  const toImage = (sx: number, sy: number): Pt => {
    const s = lens.source(((sx - r![0]) / r![2]) * lens.outputWidth, ((sy - r![1]) / r![3]) * lens.outputHeight);
    return [s[0], s[1]];
  };
  const localOf = (el: Element, clientX: number, clientY: number): Pt => {
    const b = el.getBoundingClientRect();
    return [clientX - b.left, clientY - b.top];
  };
  const onPhoto = (p: Pt) => {
    const ix = (p[0] - r![0]) / r![2];
    const iy = (p[1] - r![1]) / r![3];
    return ix >= 0 && ix <= 1 && iy >= 0 && iy <= 1;
  };
  /** Image px per CSS px around the view's middle (the brush ring's scale). */
  const pxScale = () => {
    const a = toImage(r![0] + r![2] / 2, r![1] + r![3] / 2);
    const b = toImage(r![0] + r![2] / 2 + 10, r![1] + r![3] / 2);
    return Math.max(1e-6, Math.hypot(b[0] - a[0], b[1] - a[1]) / 10);
  };

  /** The view's own turn (degrees, within a quarter turn): new shapes lie straight on the screen whatever the photo's rotation. */
  const viewAngle = () => {
    const [x, y] = [r![0] + r![2] / 2, r![1] + r![3] / 2];
    const a = toImage(x, y);
    const b = toImage(x + 10, y);
    const deg = (Math.atan2(b[1] - a[1], b[0] - a[0]) * 180) / Math.PI;
    return Math.round((deg - 90 * Math.round(deg / 90)) * 10) / 10;
  };

  /** The point (u, v) of [e]'s own, unturned frame (fractions of the long side), image px. */
  const shapePoint = (e: CensorShape, u: number, v: number): Pt => {
    const a = (e.angle * Math.PI) / 180;
    return [e.cx * W + (Math.cos(a) * u - Math.sin(a) * v) * long, e.cy * H + (Math.sin(a) * u + Math.cos(a) * v) * long];
  };
  /** Where the knob that turns [e] sits in its own frame: past its end, along its middle line. */
  const knobOf = (e: CensorShape) => shapeAt(e, e.rx + (18 * pxScale()) / long);
  const handles = (e: CensorShape): Partial<Record<Handle, Pt>> => {
    const on = (along: number) => toScreen(...shapePoint(e, ...shapeAt(e, along)));
    return {
      move: on(0),
      rx: on(e.rx),
      ry: toScreen(...shapePoint(e, 0, e.ry)),
      turn: toScreen(...shapePoint(e, ...knobOf(e))),
      ...(e.kind === 'stripe' ? { bend: on(e.rx / 2) } : {}),
    };
  };

  const widthOf = (pressure: number) => PRESSURE_MIN_RADIUS + (1 - PRESSURE_MIN_RADIUS) * Math.min(1, Math.max(0, pressure));
  const frac = (p: Pt): [number, number] => [p[0] / W, p[1] / H];

  /** Feeds raw pointer samples (image px, pressure) through the stabiliser; returns the points to add. */
  const advance = (samples: { p: Pt; pressure: number }[]) => {
    const pt = painting.current!;
    // Pull towards the pointer per sample: 1 = no smoothing, 0.12 at Smoothing 100 (a long, steady trail).
    const k = 1 - 0.88 * (brush.smoothing / 100);
    const pts: number[] = [];
    const ws: number[] = [];
    for (const { p, pressure } of samples) {
      pt.raw = p;
      pt.pressure = pressure;
      pt.s = [pt.s[0] + (p[0] - pt.s[0]) * k, pt.s[1] + (p[1] - pt.s[1]) * k];
      if (Math.hypot(pt.s[0] - pt.last[0], pt.s[1] - pt.last[1]) < pt.stepPx) continue;
      pt.last = pt.s;
      pts.push(...frac(pt.s));
      if (pt.pen) ws.push(widthOf(pressure));
    }
    if (pts.length) props.onExtend(pt.id, pts, ws);
  };

  const finish = () => {
    const pt = painting.current;
    if (!pt) return;
    // The stabilised line catches up with where the pointer lifted.
    if (Math.hypot(pt.raw[0] - pt.last[0], pt.raw[1] - pt.last[1]) > 0.5) props.onExtend(pt.id, [...frac(pt.raw)], pt.pen ? [widthOf(pt.pressure)] : []);
    painting.current = null;
    props.onEnd();
  };

  const erasing = (e: React.PointerEvent) => tool === 'erase' || e.altKey || (e.pointerType === 'pen' && (e.button === 5 || (e.buttons & 32) !== 0));

  const shapes = layer?.shapes ?? [];
  const shape = shapes.find((s) => s.id === shapeId) ?? null;
  const outline = (e: CensorShape, grow = 0): string => {
    const pts: Pt[] = [];
    const uv = shapeOutline(e, grow, layer && INK_LOOKS.includes(layer.effect) ? 0 : CENSOR_CORNER);
    for (let i = 0; i < uv.length; i += 2) pts.push(toScreen(...shapePoint(e, uv[i], uv[i + 1])));
    return `M${pts.map((p) => `${p[0]},${p[1]}`).join(' L')} Z`;
  };

  let body: React.ReactNode = null;
  if (r) {
    const ringR = Math.max(MIN_DRAW, (brush.radius * long) / pxScale());
    const showRing = cursorAt && !painting.current && !dragging.current && !passThrough && (tool === 'paint' || tool === 'erase') && onPhoto(cursorAt);
    const h = shape ? handles(shape) : null;
    body = (
      <g pointerEvents="none">
        {shapes.map((e) => {
          const d = outline(e);
          const on = e.id === shapeId;
          const at = on ? null : toScreen(e.cx * W, e.cy * H);
          // Where the selected stripe's soft edge ends: how far its gradient reaches.
          const fade = on && e.kind === 'stripe' && layer && !INK_LOOKS.includes(layer.effect) ? ((CENSOR_FADE_MAX * layer.softness) / 100) * Math.min(e.rx, e.ry) : 0;
          return (
            <g key={e.id} opacity={on ? 1 : 0.6}>
              {fade > 0 && <path d={outline(e, fade)} fill="none" stroke="rgba(255,255,255,0.45)" strokeWidth={1} />}
              <path d={d} fill="none" stroke="rgba(0,0,0,0.55)" strokeWidth={on ? 3.5 : 2.5} />
              <path d={d} fill="none" stroke="#fff" strokeWidth={on ? 1.5 : 1} strokeDasharray="6 5" />
              {at && <circle cx={at[0]} cy={at[1]} r={4} fill="#fff" stroke="rgba(0,0,0,0.6)" strokeWidth={1.5} />}
            </g>
          );
        })}
        {h &&
          (Object.entries(h) as [Handle, Pt][]).map(([k, at]) =>
            k === 'bend' ? (
              <rect key={k} x={at[0] - 5} y={at[1] - 5} width={10} height={10} fill="#fff" stroke="rgba(0,0,0,0.6)" strokeWidth={1.5} />
            ) : (
              <circle key={k} cx={at[0]} cy={at[1]} r={k === 'move' ? 6 : 5} fill={k === 'turn' ? 'rgba(0,0,0,0.6)' : '#fff'} stroke={k === 'turn' ? '#fff' : 'rgba(0,0,0,0.6)'} strokeWidth={1.5} />
            ),
          )}
        {showRing && (
          <>
            <circle cx={cursorAt[0]} cy={cursorAt[1]} r={ringR} fill="none" stroke="rgba(0,0,0,0.5)" strokeWidth={3.5} />
            <circle cx={cursorAt[0]} cy={cursorAt[1]} r={ringR} fill="none" stroke="#fff" strokeWidth={1.5} strokeDasharray={tool === 'erase' || eraseHeld ? '4 4' : undefined} />
            {brush.hardness < 100 && <circle cx={cursorAt[0]} cy={cursorAt[1]} r={ringR * (0.5 + brush.hardness / 200)} fill="none" stroke="rgba(255,255,255,0.45)" strokeWidth={1} />}
          </>
        )}
        {cursorAt && !painting.current && tool === 'pick' && !passThrough && onPhoto(cursorAt) && (
          <circle cx={cursorAt[0]} cy={cursorAt[1]} r={6} fill="none" stroke="#fff" strokeWidth={1.5} />
        )}
      </g>
    );
  }

  return (
    <svg
      className="overlay mask-overlay"
      style={{ cursor: tool !== 'paint' && tool !== 'erase' ? 'crosshair' : 'none', pointerEvents: passThrough ? 'none' : undefined, touchAction: 'none' }}
      ref={(el) => {
        if (!el) return;
        const b = el.getBoundingClientRect();
        if (!box || box.w !== b.width || box.h !== b.height) setBox({ w: b.width, h: b.height });
      }}
      onPointerDown={(ev) => {
        if (ev.isPrimary) down.current.clear();
        down.current.add(ev.pointerId);
        if (down.current.size > 1) {
          const pt = painting.current;
          const d = dragging.current;
          if (pt) {
            painting.current = null;
            props.onEnd();
            if (ev.timeStamp - pt.at < PINCH_GRACE_MS) props.onCancel();
          }
          if (d) {
            dragging.current = null;
            if (d.kind === 'new') props.onCancel();
            else props.onShape(d.start);
          }
          return;
        }
        const penEraser = ev.pointerType === 'pen' && ev.button === 5;
        if ((ev.button !== 0 && !penEraser) || !r) return;
        const p = localOf(ev.currentTarget, ev.clientX, ev.clientY);
        const img = toImage(p[0], p[1]);
        // The shapes' handles and dots, whatever the tool.
        const near = (at: Pt) => Math.hypot(p[0] - at[0], p[1] - at[1]) < GRAB;
        let grabbed: { kind: Handle; shape: CensorShape } | null = null;
        if (shape) {
          const h = handles(shape);
          const kind = (['turn', 'rx', 'ry', 'bend', 'move'] as const).find((k) => h[k] && near(h[k]!));
          if (kind) grabbed = { kind, shape };
        }
        if (!grabbed) {
          const other = [...shapes].reverse().find((s) => s.id !== shapeId && near(toScreen(s.cx * W, s.cy * H)));
          if (other) {
            props.onSelectShape(other.id);
            grabbed = { kind: 'move', shape: other };
          }
        }
        if (grabbed) {
          ev.stopPropagation();
          ev.currentTarget.setPointerCapture(ev.pointerId);
          dragging.current = { kind: grabbed.kind, from: img, start: grabbed.shape, now: grabbed.shape };
          return;
        }
        if (!onPhoto(p)) return;
        ev.stopPropagation();
        ev.currentTarget.setPointerCapture(ev.pointerId);
        setCursorAt(null);
        if (tool === 'pick') {
          props.onPick(img[0] / W, img[1] / H);
          return;
        }
        if (tool === 'ellipse' || tool === 'rect' || tool === 'stripe') {
          const made = newCensorShape(tool, img[0] / W, img[1] / H);
          const start: CensorShape = { ...made, rx: MIN_SHAPE, ry: tool === 'stripe' ? made.ry : MIN_SHAPE, angle: viewAngle() };
          if (props.onAddShape(start)) dragging.current = { kind: 'new', from: img, start, now: start };
          return;
        }
        const pen = ev.pointerType === 'pen';
        const stroke: CensorStroke = {
          id: newId(),
          erase: erasing(ev),
          radius: brush.radius,
          hardness: brush.hardness,
          points: [...frac(img)],
          ...(pen ? { widths: [widthOf(ev.pressure || 0.5)] } : {}),
          ...(brush.colour ? { colour: brush.colour, colourMix: brush.colourMix } : {}),
        };
        if (!props.onBegin(stroke)) return;
        painting.current = { id: stroke.id, at: ev.timeStamp, s: img, last: img, raw: img, pen, pressure: ev.pressure || 0.5, stepPx: Math.max(0.75, brush.radius * long * POINT_STEP) };
      }}
      onPointerMove={(ev) => {
        if (!r) return;
        const p = localOf(ev.currentTarget, ev.clientX, ev.clientY);
        setCursorAt(p);
        setEraseHeld(ev.altKey);
        const d = dragging.current;
        if (d) {
          ev.stopPropagation();
          const img = toImage(p[0], p[1]);
          const s = d.start;
          const c: Pt = [s.cx * W, s.cy * H];
          const a = (s.angle * Math.PI) / 180;
          // The pointer in the shape's own (unturned) frame, image px.
          const dx = img[0] - c[0];
          const dy = img[1] - c[1];
          const u = Math.cos(a) * dx + Math.sin(a) * dy;
          const v = -Math.sin(a) * dx + Math.cos(a) * dy;
          let next: CensorShape;
          if (d.kind === 'move') next = { ...s, cx: s.cx + (img[0] - d.from[0]) / W, cy: s.cy + (img[1] - d.from[1]) / H };
          else if (d.kind === 'rx') next = { ...s, rx: Math.max(MIN_SHAPE, lengthTo(s, u / long, v / long)) };
          else if (d.kind === 'ry') next = { ...s, ry: Math.max(MIN_SHAPE, Math.abs(v) / long) };
          else if (d.kind === 'bend') next = { ...s, bend: bendTowards(s, u / long, v / long) ?? d.now.bend };
          else if (d.kind === 'turn') {
            // The knob of a bent stripe doesn't lie straight ahead of its middle.
            const [ku, kv] = knobOf(s);
            const deg = ((Math.atan2(dy, dx) - Math.atan2(kv, ku)) * 180) / Math.PI;
            next = { ...s, angle: ev.shiftKey ? Math.round(deg / 15) * 15 : deg };
          } else if (s.kind === 'stripe') {
            // A new stripe runs from the point pressed to the pointer; Shift turns it in steps of 15 degrees.
            const l = Math.hypot(dx, dy);
            const deg = l > 2 * MIN_SHAPE * long ? (Math.atan2(dy, dx) * 180) / Math.PI : s.angle;
            const angle = ev.shiftKey ? Math.round(deg / 15) * 15 : deg;
            const t = (angle * Math.PI) / 180;
            next = { ...s, angle, cx: (c[0] + (Math.cos(t) * l) / 2) / W, cy: (c[1] + (Math.sin(t) * l) / 2) / H, rx: Math.max(MIN_SHAPE, l / 2 / long) };
          } else {
            // A new ellipse grows from its middle, a rectangle from the corner pressed; Shift keeps them round or square.
            const grow = s.kind === 'rect' ? 0.5 : 1;
            const m = Math.max(Math.abs(u), Math.abs(v));
            const [uu, vv] = ev.shiftKey ? [Math.sign(u || 1) * m, Math.sign(v || 1) * m] : [u, v];
            const [mx, my] = s.kind === 'rect' ? [uu / 2, vv / 2] : [0, 0];
            next = {
              ...s,
              cx: (c[0] + Math.cos(a) * mx - Math.sin(a) * my) / W,
              cy: (c[1] + Math.sin(a) * mx + Math.cos(a) * my) / H,
              rx: Math.max(MIN_SHAPE, (grow * Math.abs(uu)) / long),
              ry: Math.max(MIN_SHAPE, (grow * Math.abs(vv)) / long),
            };
          }
          d.now = next;
          props.onShape(next);
          return;
        }
        if (!painting.current) return;
        ev.stopPropagation();
        // Every sample the browser coalesced into this event: a quick stroke keeps its curve.
        const native = ev.nativeEvent;
        const events = typeof native.getCoalescedEvents === 'function' ? native.getCoalescedEvents() : [];
        const list = events.length ? events : [native];
        advance(
          list.map((ce) => {
            const lp = localOf(ev.currentTarget, ce.clientX, ce.clientY);
            return { p: toImage(lp[0], lp[1]), pressure: ce.pressure || 0.5 };
          }),
        );
      }}
      onPointerUp={(ev) => {
        down.current.delete(ev.pointerId);
        if (painting.current) {
          ev.stopPropagation();
          finish();
        } else if (dragging.current) {
          ev.stopPropagation();
          const d = dragging.current;
          dragging.current = null;
          // A tap: a shape of a useful size there, to be pulled into place.
          const stripe = d.now.kind === 'stripe';
          if (d.kind === 'new' && (stripe ? d.now.rx : Math.max(d.now.rx, d.now.ry)) < 2 * MIN_SHAPE) {
            props.onShape({ ...d.start, rx: stripe ? newCensorShape('stripe').rx : TAP_SHAPE, ry: stripe ? d.start.ry : TAP_SHAPE });
          }
        }
      }}
      onPointerCancel={(ev) => {
        down.current.delete(ev.pointerId);
        if (painting.current) finish();
        dragging.current = null;
      }}
      onPointerLeave={() => setCursorAt(null)}
      onDoubleClick={(ev) => ev.stopPropagation()}
    >
      {body}
    </svg>
  );
}
