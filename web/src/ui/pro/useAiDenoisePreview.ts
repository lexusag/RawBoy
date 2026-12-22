import { useEffect, useMemo, useRef, useState } from 'react';
import { effectiveColorDenoise, type DevelopParams } from '../../engine/develop/DevelopParams';
import { waveletDenoiseHalfRgb } from '../../engine/gl/WaveletDenoise';
import type { DetailTile } from '../../engine/gl/Zoom';
import { aiDenoiseFast, blendHalfRgb, runAiDenoise, type AiProvider } from '../../engine/retouch/AiDenoiser';
import type { SessionState } from '../../engine/session/PhotoSession';

export type AiDenoiseStatus =
  | { kind: 'idle' }
  | { kind: 'running'; done: number; total: number; provider: AiProvider | 'loading' }
  | { kind: 'ready'; elapsedMs: number; provider: AiProvider; tiles: number }
  | { kind: 'error'; message: string };

export interface AiDenoiseState {
  status: AiDenoiseStatus;
  /** The session with the 100% view's detail tile replaced by its AI-denoised blend, once that is ready. */
  displaySession: SessionState;
  /** AI denoise is on but shows only at 100% (and in exports): the fit view is drawn from the preview without it. */
  fitViewOnly: boolean;
}

/**
 * AI denoise in the preview (RawBoy Pro and Auto), as an export tile gets it: the 100% view's detail tile (its source
 * region carries the wavelet and AI margins, PhotoSession's zoom margin) goes through the wavelet (Luma/Colour) denoise,
 * the network runs on that, and Strength blends the two; the renderer then skips its own wavelet pass for the tile
 * (`preDenoised`) but keeps the shader's chroma stages, so Strength 0 is the render without AI. The fit view is left
 * alone: AI on a downscaled preview would differ from the full-resolution export. One result is kept (tile + Luma +
 * Colour), so Strength blends instantly; Luma/Colour changes re-run the network after a short pause.
 */
export function useAiDenoisePreview(session: SessionState, params: DevelopParams | null | undefined): AiDenoiseState {
  const [status, setStatus] = useState<AiDenoiseStatus>({ kind: 'idle' });
  const strength = params?.aiDenoise ?? 0;
  const enabled = strength > 0;
  const detail = session.detail;
  const luma = params ? Math.round(params.denoise) : 0;
  const color = params ? Math.round(effectiveColorDenoise(params)) : 0;
  const [denoiseKey, setDenoiseKey] = useState(`${luma}|${color}`);
  useEffect(() => {
    const t = window.setTimeout(() => setDenoiseKey(`${luma}|${color}`), 250);
    return () => clearTimeout(t);
  }, [luma, color]);
  const done = useRef<{ tile: DetailTile; key: string; base: Uint16Array; ai: Uint16Array; pre: boolean } | null>(null);
  const [, setVersion] = useState(0);

  useEffect(() => {
    if (!enabled || !detail) {
      done.current = null;
      setStatus((s) => (s.kind === 'idle' ? s : { kind: 'idle' }));
      return;
    }
    if (done.current?.tile === detail && done.current.key === denoiseKey) return;
    done.current = null;
    const [l, c] = denoiseKey.split('|').map(Number);
    const base = waveletDenoiseHalfRgb(detail.pixels, detail.rect.width, detail.rect.height, 1, l / 100, c / 100);
    const pre = base !== detail.pixels;
    let active = true;
    setStatus({ kind: 'running', done: 0, total: 1, provider: 'loading' });
    const handle = runAiDenoise(base, detail.rect.width, detail.rect.height, (p) => {
      if (active) setStatus({ kind: 'running', done: p.done, total: p.total, provider: p.provider });
    });
    handle.promise.then(
      (res) => {
        if (!active) return;
        done.current = { tile: detail, key: denoiseKey, base, ai: res.pixels, pre };
        setStatus({ kind: 'ready', elapsedMs: res.elapsedMs, provider: res.provider, tiles: res.tiles });
        setVersion((v) => v + 1);
      },
      (err: unknown) => {
        if (!active) return;
        const msg = err instanceof Error ? err.message : String(err);
        if (msg !== 'cancelled') setStatus({ kind: 'error', message: msg });
      },
    );
    return () => {
      active = false;
      handle.cancel();
    };
  }, [enabled, detail, denoiseKey]);

  const hit = enabled && detail && done.current?.tile === detail && done.current.key === denoiseKey ? done.current : null;
  const blended = useMemo<DetailTile | null>(
    () => (hit && detail ? { ...detail, pixels: blendHalfRgb(hit.base, hit.ai, strength), preDenoised: hit.pre } : detail),
    [hit, detail, strength],
  );
  const displaySession = useMemo<SessionState>(
    () => (blended === session.detail ? session : { ...session, detail: blended }),
    [session, blended],
  );
  return { status, displaySession, fitViewOnly: enabled && !detail };
}

/** Whether to offer the AI denoise slider: with a graphics card to run it (WASM takes minutes per photo). */
export function useAiDenoiseOffered(): boolean {
  const [fast, setFast] = useState(false);
  useEffect(() => {
    let alive = true;
    void aiDenoiseFast().then((f) => {
      if (alive) setFast(f);
    });
    return () => {
      alive = false;
    };
  }, []);
  return fast;
}
