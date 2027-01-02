import { floatToHalf, halfToFloat } from '../util/half';
import { scatterBloomTail, BLOOM_TAIL_BANDS } from './BloomTail';
import { CENSOR_EFFECT_ID, INK_LOOKS } from '../develop/Censor';
import { imageKey, type CensorUniforms } from './CensorPass';
import { maskFlareSource } from './FlareSource';
import type { PreviewImage } from './PreviewImage';

/** The looks with a hard edge of their own, as the shader numbers them. */
const INK_IDS = new Set(INK_LOOKS.map((l) => CENSOR_EFFECT_ID[l]));

/**
 * How much of an image of [w] x [h] cells the censor layers cover (0..1 per cell, row 0 = top), the CPU's twin of
 * censor.frag's coverage(), or of its hard edges for stripes and tape: what the bloom's wide tail and the anamorphic flare, both made on the CPU, must not scatter.
 */
export function censorCover(c: CensorUniforms, w: number, h: number): Float32Array {
  const out = new Float32Array(w * h);
  const sx = c.source.fullWidth / w;
  const sy = c.source.fullHeight / h;
  const step = (e0: number, e1: number, v: number) => {
    const t = Math.min(1, Math.max(0, (v - e0) / (e1 - e0)));
    return t * t * (3 - 2 * t);
  };
  for (let i = 0; i < c.count; i++) {
    const strength = c.param[i * 4 + 1];
    const first = c.param[i * 4 + 2];
    const count = c.param[i * 4 + 3];
    const fade = c.edge[i];
    const hard = INK_IDS.has(c.kind[i * 4]);
    const r = c.rasters[i];
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const px = (x + 0.5) * sx;
        const py = (y + 0.5) * sy;
        let cov = 0;
        let erase = 0;
        if (r) {
          const o = (Math.min(r.height - 1, Math.floor(((y + 0.5) / h) * r.height)) * r.width + Math.min(r.width - 1, Math.floor(((x + 0.5) / w) * r.width))) * 4;
          cov = r.mask[o] / 255;
          erase = r.mask[o + 1] / 255;
          if (hard) {
            // hardPaint.
            cov = step(0.2, 0.26, cov);
            erase = step(0.45, 0.55, erase);
          }
        }
        for (let k = first; k < first + count; k++) {
          const o = k * 4;
          const dx = px - c.shape[o];
          const dy = py - c.shape[o + 1];
          let u = c.turn[o] * dx + c.turn[o + 1] * dy;
          let v = -c.turn[o + 1] * dx + c.turn[o] * dy;
          const [hx, hy] = [c.shape[o + 2], c.shape[o + 3]];
          let soft = c.turn[o + 2];
          if (c.turn[o + 3] > 1.5) {
            const k = soft;
            if (k) {
              // film_leak.glsl's alongArc.
              const [a, b] = [k * u, 1 - k * v];
              v = (2 * v - k * (u * u + v * v)) / (1 + Math.hypot(a, b));
              u = Math.atan2(a, b) / k;
            }
            soft = Math.min(0.9, Math.max(0.15, 2 / Math.min(hx, hy)));
          }
          let s: number;
          if (hard) s = (c.turn[o + 3] < 0.5 ? Math.hypot(u / hx, v / hy) <= 1 : Math.abs(u) <= hx && Math.abs(v) <= hy) ? 1 : 0;
          else if (c.turn[o + 3] < 0.5) s = 1 - step(1 - soft, 1 + fade, Math.hypot(u / hx, v / hy));
          else {
            const m = Math.min(hx, hy);
            const bx = Math.abs(u) - hx + 0.35 * m;
            const by = Math.abs(v) - hy + 0.35 * m;
            s = 1 - step(-soft * m, fade * m, Math.hypot(Math.max(bx, 0), Math.max(by, 0)) + Math.min(Math.max(bx, by), 0) - 0.35 * m);
          }
          cov = Math.max(cov, s * (1 - erase));
        }
        const at = y * w + x;
        out[at] = 1 - (1 - out[at]) * (1 - cov * strength);
      }
    }
  }
  return out;
}

/** [halo] (the boosted 512 px copy) averaged down to [w] x [h] without the light under the cover: the bloom tail's input. */
function uncoveredTail(halo: PreviewImage, c: CensorUniforms, w: number, h: number): PreviewImage {
  const cover = censorCover(c, halo.width, halo.height);
  const sum = new Float32Array(w * h * 3);
  const n = new Float32Array(w * h);
  for (let y = 0; y < halo.height; y++) {
    const ty = Math.min(h - 1, Math.floor((y * h) / halo.height));
    for (let x = 0; x < halo.width; x++) {
      const t = ty * w + Math.min(w - 1, Math.floor((x * w) / halo.width));
      const o = (y * halo.width + x) * 3;
      const k = 1 - cover[y * halo.width + x];
      n[t]++;
      if (k > 0) for (let ch = 0; ch < 3; ch++) sum[t * 3 + ch] += k * halfToFloat(halo.pixels[o + ch]);
    }
  }
  const pixels = new Uint16Array(w * h * 3);
  for (let i = 0; i < pixels.length; i++) pixels[i] = floatToHalf(sum[i] / Math.max(1, n[Math.floor(i / 3)]));
  return { width: w, height: h, pixels, fullWidth: halo.fullWidth, fullHeight: halo.fullHeight };
}

/**
 * Bloom's wide tail and the anamorphic flare's source without the light under the censor layers. Both are made from the
 * whole photo on the CPU, so a covered lamp would still throw its glow and its streak out from under the cover. Made
 * again only when the cover, or the photo, changes.
 */
export class CensorScatter {
  private readonly made = new Map<string, { key: string; image: PreviewImage }>();

  tail(c: CensorUniforms, halo: PreviewImage | null, tail: PreviewImage): PreviewImage {
    if (!c.count || !halo) return tail;
    return this.cached('tail', c, tail, () => scatterBloomTail(uncoveredTail(halo, c, tail.width, tail.height / BLOOM_TAIL_BANDS)));
  }

  flare(c: CensorUniforms, flare: PreviewImage): PreviewImage {
    if (!c.count) return flare;
    return this.cached('flare', c, flare, () => maskFlareSource(flare, (w, h) => censorCover(c, w, h)));
  }

  private cached(role: string, c: CensorUniforms, img: PreviewImage, make: () => PreviewImage): PreviewImage {
    const key = `${imageKey(img)}|${c.kind.filter((_, i) => i % 4 === 0).join()}|${c.shape.join()}|${c.turn.join()}|${c.param.join()}|${c.edge.join()}|${c.rasters.map((r) => (r ? `${imageKey(r)}@${r.version}` : '')).join()}`;
    let m = this.made.get(role);
    if (m?.key !== key) {
      m = { key, image: make() };
      this.made.set(role, m);
    }
    return m.image;
  }
}
