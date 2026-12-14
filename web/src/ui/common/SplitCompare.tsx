import { useEffect, useLayoutEffect, useRef } from 'react';
import { DevelopRenderer } from '../../engine/gl/DevelopRenderer';
import type { ShaderParams } from '../../engine/gl/ShaderParams';
import type { PreviewImage } from '../../engine/gl/PreviewImage';

/** The divider never reaches the picture's edges, so it can always be grabbed again (as RawBoy Desktop's SplitMath). */
export const SPLIT_MARGIN = 0.02;
/** One arrow-key step of the divider, as a fraction of the width. */
const KEY_STEP = 0.02;

export const clampSplit = (f: number) => Math.min(Math.max(f, SPLIT_MARGIN), 1 - SPLIT_MARGIN);

/** The divider's fraction for a pointer at [x] over a box spanning [left, left + width]. */
export function splitFractionAt(x: number, left: number, width: number): number {
  return width > 0 ? clampSplit((x - left) / width) : 0.5;
}

/**
 * Before/after slider (Pro's Compare split, port of RawBoy Desktop's `CompareSplit`): the as-shot render, with the
 * photo's own rotation, flips and crop, to the left of a draggable divider, the live edit to the right. It is a second
 * canvas over the preview, drawn once per photo and geometry (sliders never re-run it) and clipped with CSS, so
 * dragging is a style change. Child of `Preview`: it fills the same box, and its handle keeps its pointer events from
 * the preview's compare, pan and click gestures.
 */
export function SplitCompare({ image, params, frame, frameGrey, fraction, onFraction }: {
  /** The photo's unhealed preview, the one Compare shows. */
  image: PreviewImage;
  /** The as-shot shader parameters (geometry of the edit, everything else at the photo's defaults). */
  params: ShaderParams | null;
  frame: number;
  frameGrey: number;
  fraction: number;
  onFraction: (f: number) => void;
}) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const boxRef = useRef<HTMLDivElement>(null);
  const rendererRef = useRef<DevelopRenderer | null>(null);

  const mounted = useRef(false);
  useLayoutEffect(() => {
    const renderer = new DevelopRenderer(canvasRef.current!);
    rendererRef.current = renderer;
    mounted.current = true;
    const box = boxRef.current!;
    const observer = new ResizeObserver(() => {
      const dpr = window.devicePixelRatio || 1;
      const r = box.getBoundingClientRect();
      renderer.setViewSize(r.width * dpr, r.height * dpr);
      renderer.frameWidth = Math.round(frameRef.current * dpr);
    });
    observer.observe(box);
    return () => {
      observer.disconnect();
      renderer.release();
      rendererRef.current = null;
      mounted.current = false;
      // Free the context for good only if StrictMode's immediate re-mount did not reuse the canvas.
      setTimeout(() => { if (!mounted.current) renderer.loseContext(); }, 0);
    };
  }, []);
  const frameRef = useRef(frame);
  frameRef.current = frame;

  useEffect(() => {
    const r = rendererRef.current!;
    r.params = params;
    r.frameWidth = Math.round(frame * (window.devicePixelRatio || 1));
    r.frameGrey = frameGrey;
    r.setImage(image);
    r.invalidate();
  }, [params, image, frame, frameGrey]);

  const drag = useRef<number | null>(null);
  const move = (clientX: number) => {
    const r = boxRef.current!.getBoundingClientRect();
    onFraction(splitFractionAt(clientX, r.left, r.width));
  };
  const f = clampSplit(fraction);
  return (
    <div ref={boxRef} className="split-compare">
      <canvas ref={canvasRef} style={{ clipPath: `inset(0 ${(1 - f) * 100}% 0 0)` }} />
      {f >= 0.12 && <div className="split-label split-label-left">Original</div>}
      {f <= 0.88 && <div className="split-label split-label-right">Edited</div>}
      <div
        className="split-handle"
        style={{ left: `${f * 100}%` }}
        role="slider"
        aria-label="Before and after divider"
        aria-orientation="horizontal"
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={Math.round(f * 100)}
        tabIndex={0}
        title="Drag to move the before/after divider"
        onPointerDown={(e) => {
          e.stopPropagation();
          if (e.button !== 0) return;
          drag.current = e.pointerId;
          e.currentTarget.setPointerCapture(e.pointerId);
          move(e.clientX);
        }}
        onPointerMove={(e) => {
          e.stopPropagation();
          if (drag.current === e.pointerId) move(e.clientX);
        }}
        onPointerUp={(e) => {
          e.stopPropagation();
          if (drag.current === e.pointerId) drag.current = null;
        }}
        onPointerCancel={() => { drag.current = null; }}
        onLostPointerCapture={() => { drag.current = null; }}
        onDoubleClick={(e) => e.stopPropagation()}
        onKeyDown={(e) => {
          if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
          e.preventDefault();
          e.stopPropagation();
          onFraction(clampSplit(f + (e.key === 'ArrowRight' ? KEY_STEP : -KEY_STEP)));
        }}
      >
        <span className="split-knob" aria-hidden="true">⇄</span>
      </div>
    </div>
  );
}
