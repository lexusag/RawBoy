/**
 * Beat tracking for the montage's music, so cuts land on the beat. Runs on decoded PCM, no libraries:
 *
 * 1. Onset strength: log energy in hops of [HOP] samples, in two bands (the whole signal and a high-passed copy, which
 *    hears hi-hats and snares that a bass line hides), half-wave rectified frame-to-frame rise, mean removed.
 * 2. Tempo: autocorrelation of that envelope over 60-180 BPM, weighed by a log-normal prior around 120 BPM (a song
 *    autocorrelates at half and double its tempo too; the prior picks the danceable one).
 * 3. Beats: dynamic programming (Ellis 2007): each frame's score is its onset plus the best earlier beat's score
 *    minus a penalty for straying from the tempo, then the best path is traced back. It follows small tempo drift.
 * 4. Bars: 4/4 assumed; the downbeat is the beat phase (of 4) with the most onset energy.
 */
export interface BeatGrid {
  /** Beats per minute. */
  bpm: number;
  /** Beat times in seconds, ascending. */
  beats: number[];
  /** Index into [beats] of the first downbeat (0..3). */
  downbeat: number;
}

/** Samples per onset frame at 44.1/48 kHz: ~11 ms. */
export const HOP = 512;

/** Mono mix of [channels]. */
export function mono(channels: Float32Array[]): Float32Array {
  if (channels.length === 1) return channels[0];
  const n = channels[0].length;
  const out = new Float32Array(n);
  for (const c of channels) for (let i = 0; i < n; i++) out[i] += c[i] / channels.length;
  return out;
}

/** Onset strength per hop of [HOP] samples. */
export function onsetEnvelope(x: Float32Array): Float32Array {
  const frames = Math.floor(x.length / HOP);
  const full = new Float32Array(frames);
  const high = new Float32Array(frames);
  let prev = 0;
  for (let f = 0; f < frames; f++) {
    let e = 0, h = 0;
    for (let i = f * HOP, end = i + HOP; i < end; i++) {
      const v = x[i];
      const d = v - prev; // first difference: a gentle high-pass
      prev = v;
      e += v * v;
      h += d * d;
    }
    full[f] = e / HOP;
    high[f] = h / HOP;
  }
  // Log energy above a floor at a fraction of the band's mean: without it a quiet band's every tick (a hi-hat over
  // near silence) rose by as much as a kick drum and the beats landed between the real ones.
  const logged = (band: Float32Array) => {
    let mean = 0;
    for (const v of band) mean += v;
    const floor = (0.05 * mean) / Math.max(1, band.length) + 1e-9;
    return band.map((v) => Math.log(floor + v));
  };
  const lf = logged(full), lh = logged(high);
  const env = new Float32Array(frames);
  // The high band counts half: hi-hats tick between the beats, kicks and snares sit on them.
  for (let f = 1; f < frames; f++) env[f] = Math.max(0, lf[f] - lf[f - 1]) + 0.5 * Math.max(0, lh[f] - lh[f - 1]);
  // Remove a slow local mean so loud passages don't dominate, then normalise.
  const w = 16;
  const out = new Float32Array(frames);
  let sum = 0;
  for (let f = 0; f < frames; f++) {
    sum += env[f];
    if (f >= 2 * w + 1) sum -= env[f - 2 * w - 1];
    const c = f - w;
    if (c >= 0) out[c] = Math.max(0, env[c] - sum / Math.min(f + 1, 2 * w + 1));
  }
  let sd = 0;
  for (let f = 0; f < frames; f++) sd += out[f] * out[f];
  sd = Math.sqrt(sd / Math.max(1, frames)) || 1;
  for (let f = 0; f < frames; f++) out[f] /= sd;
  return out;
}

/** Tempo in frames per beat (fractional) from [env], by autocorrelation with a prior around 120 BPM. */
export function tempoPeriod(raw: Float32Array, frameRate: number): number {
  // Onsets are one-frame spikes and a beat is rarely a whole number of frames: smoothed, a beat 37.5 frames long
  // still lines up with itself at lag 37 or 38.
  const env = new Float32Array(raw.length);
  const k = [1, 2, 3, 2, 1];
  for (let i = 0; i < raw.length; i++) {
    let s = 0;
    for (let j = -2; j <= 2; j++) s += (raw[i + j] ?? 0) * k[j + 2];
    env[i] = s / 9;
  }
  const minLag = Math.floor((frameRate * 60) / 180);
  const maxLag = Math.ceil((frameRate * 60) / 60);
  const ac = new Float32Array(4 * maxLag + 2);
  for (let lag = Math.max(1, minLag - 1); lag < ac.length && lag < env.length; lag++) {
    let s = 0;
    for (let i = lag; i < env.length; i++) s += env[i] * env[i - lag];
    ac[lag] = s / Math.max(1, env.length - lag);
  }
  // Lags in quarter frames: a beat is rarely a whole number of frames, and an integer lag's error grows with each
  // multiple the comb looks at (37 frames for a 37.5-frame beat is 2 frames off by the 4th beat).
  const acAt = (l: number) => {
    const i = Math.floor(l), f = l - i;
    return (ac[i] ?? 0) * (1 - f) + (ac[i + 1] ?? 0) * f;
  };
  // A beat period also correlates at its multiples (and a wrong one, like 1.5 beats, only at some): a comb over them.
  const comb = (lag: number) => {
    let c = 0;
    for (let m = 1; m <= 4; m++) c += acAt(m * lag) / m;
    return c;
  };
  // The finest strong period first (hi-hats on the eighths make it half a beat), then the beat is it times a power
  // of two (4/4), the one nearest 120 BPM that still correlates well. Without this step a song with loud hi-hats
  // came out at 1.5 beats (150 BPM read as 100), where kick and hat line up as well as kick and kick.
  const fineMin = Math.max(1, Math.floor((frameRate * 60) / 320));
  let max = 0;
  const scores: [number, number][] = [];
  for (let lag = fineMin; lag <= maxLag; lag += 0.25) {
    const c = comb(lag);
    scores.push([lag, c]);
    max = Math.max(max, c);
  }
  // Silence (or a clip too short to correlate): no tempo to find, so a plain 120 BPM.
  if (!(max > 0)) return (60 * frameRate) / 120;
  let fine = maxLag;
  for (let i = 0; i < scores.length; i++) {
    const [lag, c] = scores[i];
    const isPeak = c >= (scores[i - 1]?.[1] ?? 0) && c >= (scores[i + 1]?.[1] ?? 0);
    if (isPeak && c >= 0.8 * max) { fine = lag; break; }
  }
  let best = fine, bestScore = -Infinity;
  for (let lag = fine; lag <= maxLag * 1.01; lag *= 2) {
    if (lag < minLag) continue;
    // Settle on the comb's peak near this multiple.
    let peak = lag, pc = comb(lag);
    for (let d = -1; d <= 1; d += 0.25) if (comb(lag + d) > pc) { pc = comb(lag + d); peak = lag + d; }
    const bpm = (60 * frameRate) / peak;
    const prior = Math.exp(-0.5 * Math.pow(Math.log2(bpm / 120) / 0.7, 2));
    if (pc * prior > bestScore) { bestScore = pc * prior; best = peak; }
  }
  return best;
}

/** Beat frames by dynamic programming over [env] at [period] frames per beat. */
export function trackBeats(env: Float32Array, period: number, tightness = 100): number[] {
  const n = env.length;
  if (n === 0) return [];
  const score = new Float32Array(n);
  const back = new Int32Array(n).fill(-1);
  const lo = Math.round(period / 2), hi = Math.round(period * 2);
  for (let t = 0; t < n; t++) {
    let best = 0, from = -1;
    for (let tau = t - hi; tau <= t - lo; tau++) {
      if (tau < 0) continue;
      const l = Math.log((t - tau) / period);
      const s = score[tau] - tightness * l * l;
      if (from < 0 || s > best) { best = s; from = tau; }
    }
    score[t] = env[t] + (from >= 0 ? Math.max(0, best) : 0);
    back[t] = from >= 0 && best > 0 ? from : -1;
  }
  // Best end within the last period, then trace back.
  let end = n - 1;
  for (let t = Math.max(0, n - Math.ceil(period)); t < n; t++) if (score[t] > score[end]) end = t;
  const beats: number[] = [];
  for (let t = end; t >= 0; t = back[t]) {
    beats.push(t);
    if (back[t] < 0) break;
  }
  return beats.reverse();
}

/** Fills gaps the tracker left (quiet intro or outro) with beats at [period], within [0, frames). */
export function fillGrid(beats: number[], period: number, frames: number): number[] {
  if (beats.length === 0) {
    const out: number[] = [];
    for (let t = 0; t < frames; t += period) out.push(t);
    return out;
  }
  const out: number[] = [];
  for (let t = beats[0] - period; t >= 0; t -= period) out.unshift(t);
  for (let i = 0; i < beats.length; i++) {
    out.push(beats[i]);
    const next = i + 1 < beats.length ? beats[i + 1] : frames;
    // A gap of 1.5 periods or more lost beats in a quiet stretch.
    for (let t = beats[i] + period; next - t > period * 0.5 && t < frames; t += period) out.push(t);
  }
  return out;
}

/** Which of the 4 beat phases starts the bar: the one with the most onset energy. */
export function downbeatPhase(env: Float32Array, beatFrames: number[]): number {
  const sums = [0, 0, 0, 0];
  beatFrames.forEach((f, i) => {
    const k = Math.round(f);
    let m = 0;
    for (let d = -2; d <= 2; d++) m = Math.max(m, env[k + d] ?? 0);
    sums[i % 4] += m;
  });
  let best = 0;
  for (let p = 1; p < 4; p++) if (sums[p] > sums[best]) best = p;
  return best;
}

/** Tracks the beats of [channels] (PCM at [sampleRate]). */
export function detectBeats(channels: Float32Array[], sampleRate: number): BeatGrid {
  const x = mono(channels);
  const env = onsetEnvelope(x);
  const frameRate = sampleRate / HOP;
  const period = tempoPeriod(env, frameRate);
  const frames = fillGrid(trackBeats(env, period), period, env.length);
  return {
    bpm: (60 * frameRate) / period,
    beats: frames.map((f) => (f * HOP + HOP / 2) / sampleRate),
    downbeat: downbeatPhase(env, frames),
  };
}

/** A steady grid at [bpm] from [offset] seconds to [duration], for montages without music or past its end. */
export function steadyGrid(bpm: number, duration: number, offset = 0): BeatGrid {
  const beats: number[] = [];
  for (let t = offset; t < duration; t += 60 / bpm) beats.push(t);
  return { bpm, beats, downbeat: 0 };
}
