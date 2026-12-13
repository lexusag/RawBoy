import { useEffect, useMemo, useRef, useState } from 'react';
import { effectiveColorDenoise, type DevelopParams } from '../../engine/develop/DevelopParams';
import { waveletDenoiseHalfRgb } from '../../engine/gl/WaveletDenoise';
import type { PreviewImage } from '../../engine/gl/PreviewImage';
import type { DetailTile } from '../../engine/gl/Zoom';
import {
  AI_MODELS,
  blendHalfRgb,
  runAiDenoise,
  type AiDenoiseModel,
  type AiDenoiseResult,
  type AiModelId,
} from '../../engine/retouch/AiDenoiser';
import type { SessionState } from '../../engine/session/PhotoSession';

/**
 * How AI denoise composes with RawBoy's Wavelet/Auto denoise:
 * - 'after': run RawBoy's WaveletDenoise (with Luma/Color/Auto sliders) first, then run AI on top.
 * - 'before': run AI on the raw decoded pixels first, then let RawBoy's Wavelet + shader denoise run on top.
 * - 'only': run AI alone and bypass Wavelet/shader denoise.
 */
export type AiDenoiseStack = 'after' | 'before' | 'only';

export type AiDenoiseStatus =
  | { kind: 'idle' }
  | { kind: 'running'; target: 'preview' | 'detail'; done: number; total: number; provider: 'webgpu' | 'wasm' | 'loading' }
  | { kind: 'ready'; target: 'preview' | 'detail'; elapsedMs: number; provider: 'webgpu' | 'wasm'; tiles: number; cached: boolean }
  | { kind: 'error'; message: string };

export interface AiDenoiseController {
  model: AiDenoiseModel;
  setModel: (m: AiDenoiseModel) => void;
  stack: AiDenoiseStack;
  setStack: (s: AiDenoiseStack) => void;
  strength: number;
  setStrength: (v: number) => void;
  sigma: number;
  setSigma: (v: number) => void;
  status: AiDenoiseStatus;
  /** Session with denoised preview/detail substituted when an AI model is active and ready. */
  displaySession: SessionState;
  /** True when the develop shader should bypass its own wavelet/shader denoise (true for 'after' and 'only' once ready). */
  bypassShaderDenoise: boolean;
}

interface CachedEntry {
  /** Input pixels that were fed to the AI model (raw pixels, or wavelet-denoised pixels for stack === 'after'). */
  basePixels: Uint16Array;
  result: AiDenoiseResult;
}

/**
 * Prototype AI denoise state and worker orchestrator for RawBoy Web Pro:
 * - Supports stacking AI on top of RawBoy's Auto/Wavelet denoise ('after', default), running Auto on top of AI ('before'),
 *   or standalone ('only').
 * - Caches 100%-AI buffers per (source object, model, stack, wavelet params, exposure, sigma) so switching models and
 *   dragging AI Strength is instant once computed.
 * - Prioritises the 100% zoom detail tile when zoomed in, otherwise the 2048 px fit preview.
 */
export function useAiDenoisePreview(session: SessionState, params: DevelopParams): AiDenoiseController {
  const [model, setModel] = useState<AiDenoiseModel>('normal');
  const [stack, setStack] = useState<AiDenoiseStack>('after');
  const [strength, setStrength] = useState(100);
  const [sigma, setSigma] = useState(15);
  const [status, setStatus] = useState<AiDenoiseStatus>({ kind: 'idle' });
  const [cacheVersion, setCacheVersion] = useState(0);

  const lumaD = Math.round(params.denoise);
  const colorD = Math.round(effectiveColorDenoise(params));
  const expQ = Math.round(params.exposure * 4) / 4; // 0.25 EV steps so minor exposure tweaks don't re-run AI

  const [debounced, setDebounced] = useState({ sigma, lumaD, colorD, expQ });
  useEffect(() => {
    const t = window.setTimeout(() => setDebounced({ sigma, lumaD, colorD, expQ }), 220);
    return () => clearTimeout(t);
  }, [sigma, lumaD, colorD, expQ]);

  const cacheRef = useRef(new WeakMap<object, Map<string, CachedEntry>>());

  const cacheKey = (m: AiModelId, st: AiDenoiseStack, d: typeof debounced) => {
    const spec = AI_MODELS[m];
    const sigPart = spec.hasSigma ? `s${d.sigma}` : '';
    const expPart = spec.domain === 'srgb-gamma' ? `e${d.expQ}` : '';
    const wavPart = st === 'after' ? `w${d.lumaD}_${d.colorD}` : st;
    return [m, wavPart, sigPart, expPart].join('|');
  };

  const getCached = (src: object | null, m: AiModelId, st: AiDenoiseStack, d: typeof debounced): CachedEntry | undefined => {
    if (!src) return undefined;
    return cacheRef.current.get(src)?.get(cacheKey(m, st, d));
  };

  const setCached = (src: object, m: AiModelId, st: AiDenoiseStack, d: typeof debounced, entry: CachedEntry) => {
    let map = cacheRef.current.get(src);
    if (!map) {
      map = new Map();
      cacheRef.current.set(src, map);
    }
    map.set(cacheKey(m, st, d), entry);
  };

  useEffect(() => {
    if (model === 'normal') {
      setStatus({ kind: 'idle' });
      return;
    }
    const target: 'detail' | 'preview' | null = session.detail ? 'detail' : session.preview ? 'preview' : null;
    const src = target === 'detail' ? session.detail : target === 'preview' ? session.preview : null;
    if (!target || !src) {
      setStatus({ kind: 'idle' });
      return;
    }

    const hit = getCached(src, model, stack, debounced);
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

    // When stacking AI on top of Auto/Wavelet ('after'), pre-run RawBoy's GPU WaveletDenoise first.
    const basePixels =
      stack === 'after' && (debounced.lumaD > 0 || debounced.colorD > 0)
        ? waveletDenoiseHalfRgb(src.pixels, width, height, pixelScale, debounced.lumaD / 100, debounced.colorD / 100)
        : src.pixels;

    let active = true;
    setStatus({ kind: 'running', target, done: 0, total: 1, provider: 'loading' });
    const handle = runAiDenoise(
      basePixels,
      width,
      height,
      model,
      debounced.sigma,
      (p) => {
        if (active) setStatus({ kind: 'running', target, done: p.done, total: p.total, provider: p.provider });
      },
      debounced.expQ,
    );

    handle.promise.then(
      (res) => {
        if (!active) return;
        setCached(src, model, stack, debounced, { basePixels, result: res });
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
  }, [model, stack, debounced, session.preview, session.detail]);

  const previewHit = model !== 'normal' ? getCached(session.preview, model, stack, debounced) : undefined;
  const detailHit = model !== 'normal' ? getCached(session.detail, model, stack, debounced) : undefined;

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

  const activeHit = model !== 'normal' && (session.detail ? detailHit != null : previewHit != null);
  const bypassShaderDenoise = activeHit && stack !== 'before';

  const displaySession = useMemo<SessionState>(() => {
    if (blendedPreview === session.preview && blendedDetail === session.detail) return session;
    return { ...session, preview: blendedPreview, detail: blendedDetail };
  }, [session, blendedPreview, blendedDetail]);

  return { model, setModel, stack, setStack, strength, setStrength, sigma, setSigma, status, displaySession, bypassShaderDenoise };
}
