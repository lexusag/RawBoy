import { useEffect, useMemo, useRef, useState } from 'react';
import { effectiveColorDenoise, type DevelopParams } from '../../engine/develop/DevelopParams';
import { waveletDenoiseHalfRgb } from '../../engine/gl/WaveletDenoise';
import type { PreviewImage } from '../../engine/gl/PreviewImage';
import type { DetailTile } from '../../engine/gl/Zoom';
import { blendHalfRgb, runAiDenoise, type AiDenoiseResult } from '../../engine/retouch/AiDenoiser';
import type { SessionState } from '../../engine/session/PhotoSession';

export type AiDenoiseStatus =
  | { kind: 'idle' }
  | { kind: 'running'; target: 'preview' | 'detail'; done: number; total: number; provider: 'webgpu' | 'wasm' | 'loading' }
  | { kind: 'ready'; target: 'preview' | 'detail'; elapsedMs: number; provider: 'webgpu' | 'wasm'; tiles: number; cached: boolean }
  | { kind: 'error'; message: string };

export interface AiDenoiseState {
  status: AiDenoiseStatus;
  /** Session with AI-denoised preview/detail substituted when AI denoise is active and ready. */
  displaySession: SessionState;
  /** True when the develop shader should bypass its own wavelet/shader denoise (AI already ran on top of wavelet). */
  bypassShaderDenoise: boolean;
}

interface CachedEntry {
  basePixels: Uint16Array;
  result: AiDenoiseResult;
}

/**
 * Runs RawNIND Linear Rec.2020 AI denoise stacked on top of RawBoy's GPU WaveletDenoise whenever `params.aiDenoise > 0`.
 * - Shared by both RawBoy Pro (`ProApp.tsx`) and RawBoy Auto (`AutoApp.tsx`).
 * - Prioritises the 100% zoom detail tile when zoomed in, otherwise the 2048 px fit preview.
 * - Caches `(waveletBase, aiPixels)` per `(source, luma, color)` so dragging the AI denoise slider (0..100) blends instantly.
 */
export function useAiDenoisePreview(session: SessionState, params: DevelopParams | null | undefined): AiDenoiseState {
  const [status, setStatus] = useState<AiDenoiseStatus>({ kind: 'idle' });
  const [cacheVersion, setCacheVersion] = useState(0);

  const strength = params?.aiDenoise ?? 0;
  const lumaD = params ? Math.round(params.denoise) : 0;
  const colorD = params ? Math.round(effectiveColorDenoise(params)) : 0;
  const enabled = strength > 0;

  const [debounced, setDebounced] = useState({ lumaD, colorD });
  useEffect(() => {
    const t = window.setTimeout(() => setDebounced({ lumaD, colorD }), 180);
    return () => clearTimeout(t);
  }, [lumaD, colorD]);

  const cacheRef = useRef(new WeakMap<object, Map<string, CachedEntry>>());
  const cacheKey = (d: typeof debounced) => `w${d.lumaD}_${d.colorD}`;

  const getCached = (src: object | null, d: typeof debounced): CachedEntry | undefined =>
    src ? cacheRef.current.get(src)?.get(cacheKey(d)) : undefined;

  const setCached = (src: object, d: typeof debounced, entry: CachedEntry) => {
    let map = cacheRef.current.get(src);
    if (!map) {
      map = new Map();
      cacheRef.current.set(src, map);
    }
    map.set(cacheKey(d), entry);
  };

  useEffect(() => {
    if (!enabled) {
      setStatus({ kind: 'idle' });
      return;
    }
    const target: 'detail' | 'preview' | null = session.detail ? 'detail' : session.preview ? 'preview' : null;
    const src = target === 'detail' ? session.detail : target === 'preview' ? session.preview : null;
    if (!target || !src) {
      setStatus({ kind: 'idle' });
      return;
    }

    const hit = getCached(src, debounced);
    if (hit) {
      setStatus({
        kind: 'ready',
        target,
        elapsedMs: hit.result.elapsedMs,
        provider: hit.result.provider,
        tiles: hit.result.tiles,
        cached: true,
      });
      return;
    }

    const width = target === 'detail' ? (src as DetailTile).rect.width : (src as PreviewImage).width;
    const height = target === 'detail' ? (src as DetailTile).rect.height : (src as PreviewImage).height;
    const pixelScale = target === 'detail' ? 1 : (src as PreviewImage).width / (src as PreviewImage).fullWidth;

    const basePixels =
      debounced.lumaD > 0 || debounced.colorD > 0
        ? waveletDenoiseHalfRgb(src.pixels, width, height, pixelScale, debounced.lumaD / 100, debounced.colorD / 100)
        : src.pixels;

    let active = true;
    setStatus({ kind: 'running', target, done: 0, total: 1, provider: 'loading' });
    const handle = runAiDenoise(basePixels, width, height, (p) => {
      if (active) setStatus({ kind: 'running', target, done: p.done, total: p.total, provider: p.provider });
    });

    handle.promise.then(
      (res) => {
        if (!active) return;
        setCached(src, debounced, { basePixels, result: res });
        setStatus({ kind: 'ready', target, elapsedMs: res.elapsedMs, provider: res.provider, tiles: res.tiles, cached: false });
        setCacheVersion((v) => v + 1);
      },
      (err: unknown) => {
        if (!active) return;
        const msg = err instanceof Error ? err.message : String(err);
        if (msg === 'cancelled') return;
        setStatus({ kind: 'error', message: msg });
      },
    );

    return () => {
      active = false;
      handle.cancel();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [enabled, debounced, session.preview, session.detail]);

  const previewHit = enabled ? getCached(session.preview, debounced) : undefined;
  const detailHit = enabled ? getCached(session.detail, debounced) : undefined;

  const blendedPreview = useMemo<PreviewImage | null>(() => {
    if (!session.preview || !previewHit) return session.preview;
    return { ...session.preview, pixels: blendHalfRgb(previewHit.basePixels, previewHit.result.pixels, strength) };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session.preview, previewHit, strength, cacheVersion]);

  const blendedDetail = useMemo<DetailTile | null>(() => {
    if (!session.detail || !detailHit) return session.detail;
    return { ...session.detail, pixels: blendHalfRgb(detailHit.basePixels, detailHit.result.pixels, strength) };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session.detail, detailHit, strength, cacheVersion]);

  const bypassShaderDenoise = enabled && (session.detail ? detailHit != null : previewHit != null);

  const displaySession = useMemo<SessionState>(() => {
    if (blendedPreview === session.preview && blendedDetail === session.detail) return session;
    return { ...session, preview: blendedPreview, detail: blendedDetail };
  }, [session, blendedPreview, blendedDetail]);

  return { status, displaySession, bypassShaderDenoise };
}
