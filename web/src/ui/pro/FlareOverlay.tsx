import { useRef, useState } from 'react';
import { FLARE_SIZE_MAX, FLARE_SIZE_MIN, type LensFlare } from '../../engine/develop/LensFlares';
import { ZoomMath } from '../../engine/gl/Zoom';
import type { LensTransform } from '../../engine/lens/LensTransform';

type Pt = [number, number];

/** A press this close (CSS pixels) to a handle grabs it. */
const GRAB = 14;
/** The knob lies this share of the flare's size from its light. */
const KNOB = 0.3;

interface Props {
  lens: LensTransform;
  flares: readonly LensFlare[];
  selectedId: string | null;
  frame: number;
  zoomFrame: number;
  zoomCenter: [number, number] | null;
  zoomScale: number;
  /** Space held: presses go to the preview (pan). */
  passThrough: boolean;
  onSelect: (id: string) => void;
  onChange: (id: string, change: Partial<LensFlare>) => void;
}

/**
 * Lens flares over the preview (fit or 100% view): each flare's light is a dot to drag, the selected one has a line to a
 * knob that sets where its ghosts, streak or rays go and how large it is (Shift: steps of 15°, the size stays). Other
 * presses are the preview's own (pan, zoom).
 */
export function FlareOverlay({ lens, flares, selectedId, frame, zoomFrame, zoomCenter, zoomScale, passThrough, onSelect, onChange }: Props) {
  const [box, setBox] = useState<{ w: number; h: number } | null>(null);
  const dragging = useRef<{ kind: 'light' | 'knob'; from: Pt; start: LensFlare } | null>(null);
  const down = useRef(new Set<number>());
  const dpr = window.devicePixelRatio || 1;
  let r: number[] | null = null;
  if (box) {
    r = zoomCenter
      ? ZoomMath.zoomedRect(zoomCenter[0], zoomCenter[1], box.w * dpr, box.h * dpr, lens.outputWidth, lens.outputHeight, zoomScale, Math.round(zoomFrame * dpr)).map((v) => v / dpr)
      : ZoomMath.fitRect(box.w, box.h, lens.outputWidth, lens.outputHeight, frame);
  }
  const W = lens.width;
  const H = lens.height;
  const long = Math.max(W, H);
  const toScreen = (x: number, y: number): Pt => {
    const o = lens.output(x, y);
    return [r![0] + (o[0] / lens.outputWidth) * r![2], r![1] + (o[1] / lens.outputHeight) * r![3]];
  };
  const toImage = (p: Pt): Pt => {
    const s = lens.source(((p[0] - r![0]) / r![2]) * lens.outputWidth, ((p[1] - r![1]) / r![3]) * lens.outputHeight);
    return [s[0], s[1]];
  };
  const localOf = (el: Element, x: number, y: number): Pt => {
    const b = el.getBoundingClientRect();
    return [x - b.left, y - b.top];
  };
  const light = (f: LensFlare): Pt => toScreen(f.x * W, f.y * H);
  const knob = (f: LensFlare): Pt => {
    const a = (f.angle * Math.PI) / 180;
    return toScreen(f.x * W + Math.cos(a) * KNOB * f.size * long, f.y * H + Math.sin(a) * KNOB * f.size * long);
  };
  const selected = flares.find((f) => f.id === selectedId) ?? null;

  return (
    <svg
      className="overlay mask-overlay"
      style={{ pointerEvents: passThrough ? 'none' : undefined, touchAction: 'none' }}
      ref={(el) => {
        if (!el) return;
        const b = el.getBoundingClientRect();
        if (!box || box.w !== b.width || box.h !== b.height) setBox({ w: b.width, h: b.height });
      }}
      onPointerDown={(ev) => {
        if (ev.isPrimary) down.current.clear();
        down.current.add(ev.pointerId);
        if (down.current.size > 1) {
          // A pinch: the flare goes back to where it was.
          const d = dragging.current;
          dragging.current = null;
          if (d) onChange(d.start.id, d.start);
          return;
        }
        if (ev.button !== 0 || !r) return;
        const p = localOf(ev.currentTarget, ev.clientX, ev.clientY);
        const near = (at: Pt) => Math.hypot(p[0] - at[0], p[1] - at[1]) < GRAB;
        const hit = selected && near(knob(selected)) ? { kind: 'knob' as const, flare: selected } : null;
        const at = hit ?? [...(selected ? [selected] : []), ...flares].filter((f) => near(light(f))).map((flare) => ({ kind: 'light' as const, flare }))[0];
        if (!at) return;
        ev.stopPropagation();
        ev.currentTarget.setPointerCapture(ev.pointerId);
        if (at.flare.id !== selectedId) onSelect(at.flare.id);
        dragging.current = { kind: at.kind, from: toImage(p), start: at.flare };
      }}
      onPointerMove={(ev) => {
        const d = dragging.current;
        if (!d || !r) return;
        ev.stopPropagation();
        const at = toImage(localOf(ev.currentTarget, ev.clientX, ev.clientY));
        const s = d.start;
        if (d.kind === 'light') {
          onChange(s.id, { x: Math.min(3, Math.max(-2, s.x + (at[0] - d.from[0]) / W)), y: Math.min(3, Math.max(-2, s.y + (at[1] - d.from[1]) / H)) });
          return;
        }
        const [dx, dy] = [at[0] - s.x * W, at[1] - s.y * H];
        const deg = (Math.atan2(dy, dx) * 180) / Math.PI;
        if (ev.shiftKey) onChange(s.id, { angle: Math.round(deg / 15) * 15, size: s.size });
        else onChange(s.id, { angle: deg, size: Math.min(FLARE_SIZE_MAX, Math.max(FLARE_SIZE_MIN, Math.hypot(dx, dy) / long / KNOB)) });
      }}
      onPointerUp={(ev) => {
        down.current.delete(ev.pointerId);
        if (dragging.current) ev.stopPropagation();
        dragging.current = null;
      }}
      onPointerCancel={(ev) => {
        down.current.delete(ev.pointerId);
        dragging.current = null;
      }}
    >
      {r && (
        <g pointerEvents="none">
          {selected &&
            ([['rgba(0,0,0,0.55)', 3.5], ['#fff', 1.5]] as const).map(([stroke, width]) => {
              const [a, b] = [light(selected), knob(selected)];
              return <path key={stroke} d={`M${a} L${b}`} fill="none" stroke={stroke} strokeWidth={width} strokeDasharray={width < 2 ? '6 5' : undefined} />;
            })}
          {flares.map((f) => {
            const c = light(f);
            const on = f.id === selectedId;
            return (
              <g key={f.id} opacity={on ? 1 : 0.6}>
                <circle cx={c[0]} cy={c[1]} r={on ? 7 : 5} fill="#fff" stroke="rgba(0,0,0,0.6)" strokeWidth={1.5} />
              </g>
            );
          })}
          {selected && <circle cx={knob(selected)[0]} cy={knob(selected)[1]} r={6} fill="rgba(0,0,0,0.6)" stroke="#fff" strokeWidth={1.5} />}
        </g>
      )}
    </svg>
  );
}
