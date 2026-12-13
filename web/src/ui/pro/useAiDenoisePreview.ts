import { useEffect, useMemo, useRef, useState } from 'react';
import type { DetailTile } from '../../engine/gl/Zoom';
import type { PreviewImage } from '../../engine/gl/PreviewImage';
import {
  AI_MODELS,
  blendHalfRgb,
  runAiDenoise,
  type AiDenoiseModel,
  type AiDenoiseResult,
  type AiModelId,
} from '../../engine/retouch/AiDenoiser';
import type { SessionState } from '../../engine/session/PhotoSession';

export type AiDenoiseStatus =
  | { kind: 'idle' }
  | { kind: 'running'; target: 'preview' | 'detail'; done: number; total: number; provider: 'webgpu' | 'wasm' | 'loading' }
  | { kind: 'ready'; target: 'preview' | 'detail'; elapsedMs: number; provider: 'webgpu' | 'wasm'; tiles: number; cached: boolean }
  | { kind: 'error'; message: string };

export interface AiDenoiseController {
  model: AiDenoiseModel;
  setModel: (m: AiDenoiseModel) => void;
  strength: number;
  setStrength: (v: number) => void;
  sigma: number;
  setSigma: (v: number) => void;
  status: AiDenoiseStatus;
  /** Session with denoised preview/detail substituted when an AI model is active and ready. */
  displaySession: SessionState;
  /** True when the currently visible view (detail if zoomed, else preview) is showing AI denoised pixels. */
  aiActive: boolean;
}

/**
 * Prototype AI denoise state and worker orchestrator for RawBoy Web Pro:
 * - Caches 100%-AI buffers per (source object, model, sigma) so switching between Normal / RawNIND / NAFNet / DRUNet
 *   and dragging Strength is instant once a model has run on the current preview or 100% zoom tile.
 * - Prioritises the 100% zoom detail tile when zoomed in, otherwise the 2048 px fit preview.
 * - Cancels any in-flight worker run immediately when the model, sigma, zoom tile, or photo changes.
 */
export function useAiDenoisePreview(session: SessionState): AiDenoiseController {
  const [model, setModel] = useState<AiDenoiseModel>('normal');
  const [strength, setStrength] = useState(100);
  const [sigma, setSigma] = useState(20);
  const [debouncedSigma, setDebouncedSigma] = useState(20);
  const [status, setStatus] = useState<AiDenoiseStatus>({ kind: 'idle' });
  const [cacheVersion, setCacheVersion] = useState(0);

  // Per-source WeakMap -> Map<cacheKey, AiDenoiseResult> so old photos/tiles are garbage-collected automatically.
  const cacheRef = useRef(new WeakMap<object, Map<string, AiDenoiseResult>>());

  // Debounce DRUNet sigma drags so we don't fire a new ONNX pass on every pixel of slider movement.
  useEffect(() => {
    const t = window.setTimeout(() => setDebouncedSigma(sigma), 220);
    return () => clearTimeout(t);
  }, [sigma]);

  const cacheKey = (m: AiModelId, sig: number) => (AI_MODELS[m].hasSigma ? `${m}@${sig}` : m);

  const getCached = (src: object | null, m: AiModelId, sig: number): AiDenoiseResult | undefined => {
    if (!src) return undefined;
    return cacheRef.current.get(src)?.get(cacheKey(m, sig));
  };

  const setCached = (src: object, m: AiModelId, sig: number, res: AiDenoiseResult) => {
    let map = cacheRef.current.get(src);
    if (!map) {
      map = new Map();
      cacheRef.current.set(src, map);
    }
    map.set(cacheKey(m, sig), res);
  };

  // Run AI denoise on whichever buffer is currently displayed (100% detail tile if zoomed, else fit preview).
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

    const hit = getCached(src, model, debouncedSigma);
    if (hit) {
      setStatus({ kind: 'ready', target, elapsedMs: hit.elapsedMs, provider: hit.provider, tiles: hit.tiles, cached: true });
      return;
    }

    const width = target === 'detail' ? (src as DetailTile).rect.width : (src as PreviewImage).width;
    const height = target === 'detail' ? (src as DetailTile).rect.height : (src as PreviewImage).height;

    let active = true;
    setStatus({ kind: 'running', target, done: 0, total: 1, provider: 'loading' });
    const handle = runAiDenoise(src.pixels, width, height, model, debouncedSigma, (p) => {
      if (active) setStatus({ kind: 'running', target, done: p.done, total: p.total, provider: p.provider });
    });

    handle.promise.then(
      (res) => {
        if (!active) return;
        setCached(src, model, debouncedSigma, res);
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
  }, [model, debouncedSigma, session.preview, session.detail]);

  // Memoize blended preview & detail buffers so Strength drags and other sliders stay fast and stable.
  const previewHit = model !== 'normal' ? getCached(session.preview, model, debouncedSigma) : undefined;
  const detailHit = model !== 'normal' ? getCached(session.detail, model, debouncedSigma) : undefined;

  const blendedPreview = useMemo<PreviewImage | null>(() => {
    if (!session.preview || !previewHit) return session.preview;
    return { ...session.preview, pixels: blendHalfRgb(session.preview.pixels, previewHit.pixels, strength) };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session.preview, previewHit, strength, cacheVersion]);

  const blendedDetail = useMemo<DetailTile | null>(() => {
    if (!session.detail || !detailHit) return session.detail;
    return { ...session.detail, pixels: blendHalfRgb(session.detail.pixels, detailHit.pixels, strength) };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [session.detail, detailHit, strength, cacheVersion]);

  const aiActive = model !== 'normal' && (session.detail ? detailHit != null : previewHit != null);

  const displaySession = useMemo<SessionState>(() => {
    if (blendedPreview === session.preview && blendedDetail === session.detail) return session;
    return { ...session, preview: blendedPreview, detail: blendedDetail };
  }, [session, blendedPreview, blendedDetail]);

  return { model, setModel, strength, setStrength, sigma, setSigma, status, displaySession, aiActive };
}
