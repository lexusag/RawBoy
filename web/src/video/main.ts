import { FilmStocks } from '../engine/film/FilmStocks';
import { LutRepository, loadLutCached } from '../engine/lut/LutRepository';
import { VideoRenderer, type VideoGrade } from './render';
import { CODECS, QUALITY_PRESETS, codecLabel, encodableCodecs, recorderBitrate, resolutionSuffix, type ExportCodec, type QualityPreset } from './exportOptions';
import { createLeaveGuard } from '../ui/common/leaveGuard';
import type { ExportMessage, ExportRequest } from './exportWorker';
import { RbrawFile } from './rbraw';
import { rawOutputSize } from './render';
import type { RawExportMessage, RawExportRequest } from './rawExportWorker';
import { TINT_RANGE, WARMTH_RANGE } from './wb';
import { VIDEO_DENOISE_LEVELS, type VideoDenoiseLevel } from './denoise';
import { clampRange, formatTime, frameRange, isWhole } from './range';

const app = document.getElementById('app')!;
app.innerHTML = `
  <h1>RawBoy Video</h1>
  <div class="layout">
    <div>
      <div class="stage"><canvas id="cv"></canvas><div class="empty" id="empty">Tap to choose a video clip<br>(or drop one here)</div></div>
      <div class="bar"><button id="play" disabled style="width:auto">Play</button><button id="full" disabled style="width:auto" title="Show this frame at full resolution">Full size</button><input id="seek" type="range" min="0" max="1000" value="0" disabled /><span id="time">0:00</span></div>
    </div>
    <div class="panel">
      <button id="open">Open clip…</button>
      <input id="file" type="file" accept="video/*" hidden />
      <button id="openRaw" title="A take recorded by the RawBoy Video app: its VID_… folder, or the folder (on the SSD) that holds them">Open RAW take…</button>
      <input id="rawFiles" type="file" accept=".rbraw,.wav" multiple hidden />
      <label id="takeRow" hidden>Take <select id="takes"></select></label>
      <label id="rawSizeRow" hidden>Size <select id="rawSize"></select></label>
      <label id="denoiseRow" hidden>Denoise (export)
        <select id="denoise">${VIDEO_DENOISE_LEVELS.map((d) => `<option value="${d.id}">${d.label}</option>`).join('')}</select>
      </label>
      <div class="note" id="denoiseNote" hidden>Evens out the sensor's noise from frame to frame where the picture holds still, and its colour blotches everywhere. Measured from each frame's noise, so clean low-ISO takes stay as they are. Export only; the preview shows the take as recorded.</div>
      <label id="inputRow">Clip is recorded as
        <select id="input">
          <option value="1" selected>Flat clip from RawBoy Camera (Apple Log)</option>
          <option value="0">Normal video (Rec.709)</option>
          <option value="2">HLG (HDR phone video)</option>
        </select>
      </label>
      <label>Type
        <select id="kind"><option value="2">Film stock</option><option value="1">Look</option><option value="0">Original</option></select>
      </label>
      <label>Choice <select id="choice"></select></label>
      <label>Strength <input id="strength" type="range" min="0" max="100" value="100" /></label>
      <label id="offsetRow">Exposure raise in the clip (undone) <span id="offsetVal"></span><input id="offset" type="range" min="0" max="40" value="0" /></label>
      <label>Exposure <input id="ev" type="range" min="-30" max="30" value="0" /></label>
      <label id="warmthRow" hidden>Warmth <span id="warmthVal"></span><input id="warmth" type="range" min="-${WARMTH_RANGE}" max="${WARMTH_RANGE}" value="0" /></label>
      <label id="tintRow" hidden>Tint <span id="tintVal"></span><input id="tint" type="range" min="-${TINT_RANGE}" max="${TINT_RANGE}" value="0" /></label>
      <label>Contrast <input id="contrast" type="range" min="60" max="160" value="100" /></label>
      <label>Grain <input id="grain" type="range" min="0" max="100" value="30" /></label>
      <div class="range" id="rangeBox">
        <div class="rangeHead"><span>Export range</span><span id="rangeText">whole clip</span></div>
        <label>From <input id="rangeStart" type="range" min="0" max="0" value="0" disabled /></label>
        <label>To <input id="rangeEnd" type="range" min="0" max="0" value="0" disabled /></label>
        <div class="row">
          <button id="setStart" disabled title="Start the export at the frame shown">Start here</button>
          <button id="setEnd" disabled title="End the export at the frame shown">End here</button>
          <button id="resetRange" disabled title="Export the whole clip">Whole</button>
        </div>
      </div>
      <label class="check"><input id="stab" type="checkbox" /> Stabilise (fast export)</label>
      <div class="note" id="stabNote">Steadies hand shake by following the picture itself (a browser has no gyro data), so it crops about 9 % of the frame, does not fix rolling shutter or tilt, and adds a first pass over the range.</div>
      <label>Quality
        <select id="quality">${QUALITY_PRESETS.map((q) => `<option value="${q.id}"${q.id === 'optimal' ? ' selected' : ''}>${q.label}</option>`).join('')}</select>
      </label>
      <label>Format
        <select id="codec">${CODECS.map((c) => `<option value="${c.id}">${c.label}</option>`).join('')}</select>
      </label>
      <div class="note" id="codecNote"></div>
      <button id="fast" class="primary" disabled>Export graded clip (fast, background)</button>
      <progress id="prog" max="100" value="0" hidden style="width:100%"></progress>
      <button id="cancel" hidden>Cancel export</button>
      <button id="batch" hidden title="Export every take in the folder with the look, white balance, size, quality and format set here (the export range is not used)">Export all takes…</button>
      <button id="export" disabled>Export in real time (records the preview)</button>
      <div class="note" id="status">Runs in your browser; the clip is not uploaded. Fast export runs in the background; the real-time one records the preview, with sound.</div>
    </div>
  </div>
  <div id="viewer" class="viewer" hidden>
    <div class="viewerBar"><button id="vfit" style="width:auto">Fit to screen</button><button id="v1" style="width:auto">1:1</button><span id="vsize"></span><button id="vclose" style="width:auto;margin-left:auto">Close</button></div>
    <div class="viewerBody" id="vbody"><canvas id="vcv"></canvas></div>
  </div>`;

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const canvas = $<HTMLCanvasElement>('cv');
let renderer: VideoRenderer;
try {
  renderer = new VideoRenderer(canvas);
} catch (e) {
  app.innerHTML = `<h1>RawBoy Video</h1><p>${(e as Error).message}</p>`;
  throw e;
}

const video = document.createElement('video');
video.playsInline = true;
video.preload = 'auto';
video.crossOrigin = 'anonymous';

const grade: VideoGrade = { mode: 2, input: 1, exposureEv: 0, contrast: 1, strength: 1, grain: 0.3, look: null, film: null, print: null, densityMin: [0, 0, 0], densityMax: [1, 1, 1] };
let frame = 0;
let loadToken = 0;

/** Exposure the Camera raised a flat clip by (EV), taken from its name: VID_<date>_<time>-flat+1.0ev.mp4. Older -flat.mp4 clips: 0. */
export function offsetFromName(name: string): number {
  const m = /-flat([+-]\d+(?:\.\d+)?)ev/i.exec(name);
  return m ? Number(m[1]) : 0;
}
/** The graded file keeps the clip's own name plus suffixes: VID_x-flat+1.0ev.mp4 -> VID_x-flat+1.0ev-rawboyvideo-hd.mp4. */
function outputName(ext: string): string {
  const base = raw ? raw.name : (source?.name ?? 'video').replace(/\.[^./\\]+$/, '');
  const [w, h] = raw ? rawOutputSize(raw.take.header, rawHalf()) : [video.videoWidth, video.videoHeight];
  const res = resolutionSuffix(w, h);
  return `${base}-rawboyvideo${res ? `-${res}` : ''}.${ext}`;
}
let offsetEv = 0;
/** Light is brought back down by the recorded raise (linear light, before the look), then the user's own exposure. */
function applyExposure() {
  grade.exposureEv = Number($<HTMLInputElement>('ev').value) / 10 - (grade.input === 1 ? offsetEv : 0);
  $('offsetVal').textContent = `${offsetEv > 0 ? '+' : ''}${offsetEv.toFixed(1)} EV`;
  $('offsetRow').style.display = grade.input === 1 ? '' : 'none';
}
function setOffset(ev: number) {
  offsetEv = ev;
  $<HTMLInputElement>('offset').value = String(Math.round(ev * 10));
  applyExposure();
}

// Export range: where the export starts and ends, in seconds. Set with the two sliders or from the frame shown.
let rangeStart = 0;
let rangeEnd = 0;
const clipDuration = () => (raw ? raw.take.durationSec : Number.isFinite(video.duration) ? video.duration : 0);
const playhead = () => (raw ? raw.take.timeOf(raw.index) : video.currentTime);
const STEP = 100; // slider units per second
/** The range to export, or undefined start/end for the whole clip. */
function exportRange(): { start?: number; end?: number } {
  const d = clipDuration();
  if (!d || isWhole(rangeStart, rangeEnd, d)) return {};
  return { start: rangeStart, end: rangeEnd };
}
function syncRange() {
  const d = clipDuration();
  const on = d > 0;
  const max = String(Math.round(d * STEP));
  for (const id of ['rangeStart', 'rangeEnd']) {
    const el = $<HTMLInputElement>(id);
    el.max = max;
    el.disabled = !on;
  }
  for (const id of ['setStart', 'setEnd', 'resetRange']) $<HTMLButtonElement>(id).disabled = !on;
  $<HTMLInputElement>('rangeStart').value = String(Math.round(rangeStart * STEP));
  $<HTMLInputElement>('rangeEnd').value = String(Math.round(rangeEnd * STEP));
  const whole = !on || isWhole(rangeStart, rangeEnd, d);
  $('rangeText').textContent = whole ? 'whole clip' : `${formatTime(rangeStart)} to ${formatTime(rangeEnd)} (${formatTime(rangeEnd - rangeStart)})`;
}
function resetRange() {
  rangeStart = 0;
  rangeEnd = clipDuration();
  syncRange();
}
function setRange(start: number, end: number) {
  const r = clampRange(start, end, clipDuration());
  rangeStart = r.start;
  rangeEnd = r.end;
  syncRange();
}
/** Shows the frame at [t] seconds. */
function seekTo(t: number) {
  if (raw) {
    stopRaw();
    raw.index = frameRange(raw.take.frameCount, (i) => raw!.take.timeOf(i), t, null)[0];
    redraw();
  } else video.currentTime = Math.min(t, clipDuration());
}
$('rangeStart').oninput = () => {
  setRange(Number($<HTMLInputElement>('rangeStart').value) / STEP, rangeEnd);
  seekTo(rangeStart);
};
$('rangeEnd').oninput = () => {
  setRange(rangeStart, Number($<HTMLInputElement>('rangeEnd').value) / STEP);
  seekTo(rangeEnd);
};
$('setStart').onclick = () => setRange(playhead(), Math.max(rangeEnd, playhead()));
$('setEnd').onclick = () => setRange(Math.min(rangeStart, playhead()), playhead());
$('resetRange').onclick = resetRange;
/** Phase-aware progress: with stabilisation the motion pass is the first 30 % and the export the rest. */
const overallProgress = (m: { progress: number; phase?: 'analysing' | 'exporting' }, stabilise: boolean) =>
  !stabilise ? m.progress : m.phase === 'analysing' ? m.progress * 0.3 : 0.3 + m.progress * 0.7;
const phaseLabel = (m: { phase?: 'analysing' | 'exporting' }, what: string) => (m.phase === 'analysing' ? 'Measuring camera shake…' : what);
const wantStab = () => $<HTMLInputElement>('stab').checked;

const status = (s: string) => ($('status').textContent = s);
const IDLE_NOTE = 'Runs in your browser; the clip is not uploaded. Fast export runs in the background; the real-time one records the preview, with sound.';
const fmt = (t: number) => `${Math.floor(t / 60)}:${String(Math.floor(t % 60)).padStart(2, '0')}`;

function fillChoices() {
  const kind = Number($<HTMLSelectElement>('kind').value);
  const sel = $<HTMLSelectElement>('choice');
  sel.innerHTML = '';
  sel.disabled = kind === 0;
  if (kind === 2) for (const s of FilmStocks.all()) sel.add(new Option(s.name, s.id));
  if (kind === 1) for (const l of LutRepository.library().bundled) sel.add(new Option(l.name, l.id));
  void applyChoice();
}

async function applyChoice() {
  const token = ++loadToken;
  const kind = Number($<HTMLSelectElement>('kind').value) as 0 | 1 | 2;
  const id = $<HTMLSelectElement>('choice').value;
  try {
    if (kind === 2 && id) {
      status('Loading film stock…');
      const d = await FilmStocks.load(id);
      if (token !== loadToken) return;
      Object.assign(grade, { film: d.film, print: d.print, densityMin: d.stock.densityMin, densityMax: d.stock.densityMax });
    } else if (kind === 1 && id) {
      status('Loading look…');
      const l = await loadLutCached(id);
      if (token !== loadToken) return;
      grade.look = l;
    }
    grade.mode = kind;
    status(raw ? rawNote() : IDLE_NOTE);
    redraw();
  } catch (e) {
    status(`Could not load: ${(e as Error).message}`);
  }
}

function redraw() {
  if (raw) void drawRawFrame();
  else if (video.readyState >= 2) renderer.draw(video, video.videoWidth, video.videoHeight, grade, frame);
}

function loop() {
  frame++;
  redraw();
  $('time').textContent = `${fmt(video.currentTime)} / ${fmt(video.duration || 0)}`;
  if (!seeking && video.duration) $<HTMLInputElement>('seek').value = String((video.currentTime / video.duration) * 1000);
  schedule();
}
function schedule() {
  if (video.paused || video.ended) return;
  if ('requestVideoFrameCallback' in video) (video as HTMLVideoElement).requestVideoFrameCallback(loop);
  else requestAnimationFrame(loop);
}

let seeking = false;
async function openFile(file: File) {
  leaveRaw();
  source = file;
  setOffset(offsetFromName(file.name));
  video.pause();
  video.src = URL.createObjectURL(file);
  video.load();
  await new Promise<void>((res, rej) => {
    video.onloadeddata = () => res();
    video.onerror = () => rej(new Error('This browser cannot play that clip.'));
  }).catch((e: Error) => status(e.message));
  $('empty').style.display = 'none';
  for (const id of ['play', 'seek', 'export', 'fast', 'full']) $<HTMLButtonElement>(id).disabled = false;
  video.currentTime = 0;
  resetRange();
  redraw();
  void refreshCodecs();
}

// Export format: only what this browser can encode at the clip's size is enabled; the other is the fallback.
async function refreshCodecs(w = video.videoWidth || 1920, h = video.videoHeight || 1080) {
  const ok = await encodableCodecs(w, h);
  const sel = $<HTMLSelectElement>('codec');
  for (const o of Array.from(sel.options)) {
    const label = CODECS.find((c) => c.id === o.value)!.label;
    o.disabled = !ok.includes(o.value as ExportCodec);
    o.textContent = o.disabled ? `${label} (not supported here)` : label;
  }
  if (sel.selectedOptions[0]?.disabled && ok[0]) sel.value = ok[0];
  $('codecNote').textContent = ok.length === 0
    ? 'This browser cannot encode H.264 or HEVC; use the real-time export.'
    : ok.length === 1 ? `This browser can only encode ${codecLabel(ok[0])}.` : 'H.264 plays everywhere; HEVC is about 40 % smaller at the same quality.';
}
const wantedCodec = () => $<HTMLSelectElement>('codec').value as ExportCodec;
const wantedQuality = () => $<HTMLSelectElement>('quality').value as QualityPreset;
const wantedDenoise = () => $<HTMLSelectElement>('denoise').value as VideoDenoiseLevel;
// Denoise is opt-in (Off the first time) and remembered.
{
  const sel = $<HTMLSelectElement>('denoise');
  const saved = localStorage.getItem('video.exportDenoise');
  if (saved && VIDEO_DENOISE_LEVELS.some((d) => d.id === saved)) sel.value = saved;
  sel.addEventListener('change', () => localStorage.setItem('video.exportDenoise', sel.value));
}

// Full-size frame: the current graded frame at the clip's own resolution, fit to the screen or 1:1 (scroll to pan).
const viewer = $('viewer');
const vcv = $<HTMLCanvasElement>('vcv');
function setViewerFit(fit: boolean) {
  viewer.classList.toggle('fit', fit);
  $('vfit').classList.toggle('on', fit);
  $('v1').classList.toggle('on', !fit);
}
async function openViewer() {
  if (raw) {
    stopRaw();
    await drawRawFrame(false);
  } else {
    if (video.readyState < 2) return;
    video.pause();
    renderer.draw(video, video.videoWidth, video.videoHeight, grade, frame);
  }
  vcv.width = canvas.width;
  vcv.height = canvas.height;
  vcv.getContext('2d')!.drawImage(canvas, 0, 0);
  $('vsize').textContent = `${vcv.width} × ${vcv.height} px · ${fmt(raw ? raw.take.timeOf(raw.index) : video.currentTime)}`;
  viewer.hidden = false;
  setViewerFit(true);
  $<HTMLButtonElement>('vclose').focus();
}
const closeViewer = () => { viewer.hidden = true; };
$('full').onclick = () => void openViewer();
$('vclose').onclick = closeViewer;
$('vfit').onclick = () => setViewerFit(true);
$('v1').onclick = () => setViewerFit(false);
$('vbody').onclick = (e) => { if (e.target === $('vbody')) closeViewer(); };
document.addEventListener('keydown', (e) => {
  if (viewer.hidden) return;
  if (e.key === 'Escape') closeViewer();
  else if (e.key === '1') setViewerFit(false);
  else if (e.key === 'f' || e.key === 'F') setViewerFit(true);
});

$('open').onclick = () => $<HTMLInputElement>('file').click();
$('empty').onclick = () => $<HTMLInputElement>('file').click();
$<HTMLInputElement>('file').onchange = (e) => {
  const f = (e.target as HTMLInputElement).files?.[0];
  if (f) void openFile(f);
};
document.addEventListener('dragover', (e) => e.preventDefault());
document.addEventListener('drop', (e) => {
  e.preventDefault();
  const files = Array.from(e.dataTransfer?.files ?? []);
  if (files.some((f) => /\.rbraw$/i.test(f.name))) void openRawFiles(files);
  else if (files[0]) void openFile(files[0]);
});

$('play').onclick = () => {
  if (raw) toggleRawPlay();
  else if (video.paused) void video.play();
  else video.pause();
};
video.onplay = () => { $('play').textContent = 'Pause'; schedule(); };
video.onpause = () => { $('play').textContent = 'Play'; redraw(); };
video.onseeked = redraw;
$('seek').oninput = () => {
  if (raw) {
    stopRaw();
    raw.index = Math.round((Number($<HTMLInputElement>('seek').value) / 1000) * (raw.take.frameCount - 1));
    redraw();
    return;
  }
  seeking = true; video.currentTime = (Number($<HTMLInputElement>('seek').value) / 1000) * video.duration; };
$('seek').onchange = () => (seeking = false);

$('kind').onchange = fillChoices;
$('choice').onchange = () => void applyChoice();
$('input').onchange = () => {
  if (raw) return; grade.input = Number($<HTMLSelectElement>('input').value) as 0 | 1 | 2; applyExposure(); redraw(); };
$('offset').oninput = () => { offsetEv = Number($<HTMLInputElement>('offset').value) / 10; applyExposure(); redraw(); };
$('strength').oninput = () => { grade.strength = Number($<HTMLInputElement>('strength').value) / 100; redraw(); };
$('ev').oninput = () => { applyExposure(); redraw(); };
function applyWb() {
  const w = Number($<HTMLInputElement>('warmth').value), t = Number($<HTMLInputElement>('tint').value);
  grade.warmth = w;
  grade.tint = t;
  $('warmthVal').textContent = w > 0 ? `+${w}` : String(w);
  $('tintVal').textContent = t > 0 ? `+${t}` : String(t);
}
for (const id of ['warmth', 'tint']) {
  $(id).oninput = () => { applyWb(); redraw(); };
  $(id).ondblclick = () => { $<HTMLInputElement>(id).value = '0'; applyWb(); redraw(); };
}
applyWb();
$('contrast').oninput = () => { grade.contrast = Number($<HTMLInputElement>('contrast').value) / 100; redraw(); };
$('grain').oninput = () => { grade.grain = Number($<HTMLInputElement>('grain').value) / 100; redraw(); };

// The browser asks before the tab goes away while a clip is being exported.
let exporting = 0;
const leaveGuard = createLeaveGuard(() => exporting > 0);
const exportRunning = (on: boolean) => {
  exporting = Math.max(0, exporting + (on ? 1 : -1));
  leaveGuard.refresh();
};

// Fast export: a worker decodes, grades and encodes the clip faster than real time, without drawing a preview.
let source: File | null = null;
const fastOk = typeof Worker !== 'undefined' && 'VideoDecoder' in window && 'VideoEncoder' in window && typeof OffscreenCanvas !== 'undefined';
if (!fastOk) $('fast').style.display = 'none';
$('fast').onclick = () => {
  if (raw) return void exportRaw();
  if (!source) return;
  const wanted = wantedCodec();
  const worker = new Worker(new URL('./exportWorker.ts', import.meta.url), { type: 'module' });
  const t0 = performance.now();
  const stabilise = wantStab();
  const range = exportRange();
  const prog = $<HTMLProgressElement>('prog');
  const cancel = $<HTMLButtonElement>('cancel');
  const busy = (on: boolean) => {
    for (const id of ['fast', 'export', 'open']) $<HTMLButtonElement>(id).disabled = on;
    prog.hidden = cancel.hidden = !on;
    prog.value = 0;
  };
  video.pause();
  busy(true);
  exportRunning(true);
  status('Exporting in the background…');
  const finish = (msg: string) => { exportRunning(false); busy(false); worker.terminate(); status(msg); };
  worker.onmessage = (e: MessageEvent<ExportMessage>) => {
    const m = e.data;
    if (m.type === 'progress') {
      prog.value = Math.round(overallProgress(m, stabilise) * 100);
      status(`${phaseLabel(m, 'Exporting in the background…')} ${prog.value} %`);
    } else if (m.type === 'done') {
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([m.buffer], { type: 'video/mp4' }));
      a.download = outputName('mp4');
      a.click();
      const fell = m.fellBack ? ` ${codecLabel(wanted)} is not available here, so it used ${codecLabel(m.codec)}.` : '';
      finish(`Saved ${a.download} (${codecLabel(m.codec)}, ${((performance.now() - t0) / 1000).toFixed(1)} s).${fell}`);
    } else if (m.type === 'canceled') finish('Export canceled.');
    else finish(`Export failed: ${m.message}. Try the real-time export.`);
  };
  worker.onerror = (e) => finish(`Export failed: ${e.message}. Try the real-time export.`);
  cancel.onclick = () => worker.postMessage({ cancel: true });
  const request: ExportRequest = { file: source, grade: { ...grade }, codec: wanted, quality: wantedQuality(), ...range, stabilize: stabilise };
  worker.postMessage(request);
};

// Real-time export: plays the clip once from the start while recording the canvas (and the clip's sound).
$('export').onclick = async () => {
  const btn = $<HTMLButtonElement>('export');
  btn.disabled = true;
  exportRunning(true);
  video.pause();
  const range = exportRange();
  const from = range.start ?? 0, to = range.end ?? video.duration;
  video.currentTime = from;
  await new Promise((r) => (video.onseeked = () => r(null)));
  video.onseeked = redraw;
  const stream = canvas.captureStream(30);
  const v = video as HTMLVideoElement & { captureStream?: () => MediaStream };
  v.captureStream?.().getAudioTracks().forEach((t) => stream.addTrack(t));
  // The chosen format if MediaRecorder supports it, else the other MP4 codec, else whatever the browser records.
  const wanted = wantedCodec();
  const order = [...CODECS].sort((a, b) => Number(b.id === wanted) - Number(a.id === wanted));
  const pick = order.find((c) => MediaRecorder.isTypeSupported(c.mime));
  const type = pick?.mime ?? ['video/mp4', 'video/webm;codecs=vp9', 'video/webm'].find((t) => MediaRecorder.isTypeSupported(t)) ?? '';
  const rec = new MediaRecorder(stream, { mimeType: type || undefined, videoBitsPerSecond: recorderBitrate(wantedQuality(), pick?.id ?? 'avc', canvas.width, canvas.height) });
  const chunks: Blob[] = [];
  rec.ondataavailable = (e) => e.data.size && chunks.push(e.data);
  const done = new Promise<void>((r) => (rec.onstop = () => r()));
  rec.start(1000);
  const tick = setInterval(() => status(`Exporting… ${Math.round(((video.currentTime - from) / Math.max(0.01, to - from)) * 100)} %`), 300);
  await video.play();
  // Plays to the end of the range (or the clip), checking often so the cut lands within a frame or two.
  await new Promise<void>((r) => {
    const stop = setInterval(() => { if (video.currentTime >= to) { clearInterval(stop); r(); } }, 20);
    video.addEventListener('ended', () => { clearInterval(stop); r(); }, { once: true });
  });
  video.pause();
  clearInterval(tick);
  rec.stop();
  await done;
  const ext = rec.mimeType.includes('mp4') ? 'mp4' : 'webm';
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob(chunks, { type: rec.mimeType }));
  a.download = outputName(ext);
  a.click();
  exportRunning(false);
  status(`Saved ${a.download}${pick && pick.id !== wanted ? ` (${codecLabel(wanted)} is not available for recording here, used ${codecLabel(pick.id)})` : ''}.`);
  btn.disabled = false;
};

// RAW takes from the RawBoy Video app (take.rbraw + take.wav in a VID_… folder, on the phone or on the SSD they were
// recorded to): read a frame at a time straight from the drive, developed as on the phone, then graded as clips are.
interface RawTake { take: RbrawFile; rbraw: File; wav: File | null; name: string; dir: FileSystemDirectoryHandle | null; index: number }
let raw: RawTake | null = null;
let rawBusy: Promise<void> | null = null;
let rawPending: boolean | null = null; // half size of a draw asked for while one runs
let rawPlaying = false;
const rawHalf = () => $<HTMLSelectElement>('rawSize').value !== 'full';
type DirPicker = (o?: { id?: string; mode?: 'read' | 'readwrite' }) => Promise<FileSystemDirectoryHandle>;
type SavePicker = (o?: object) => Promise<FileSystemFileHandle>;
const dirPicker = () => (window as unknown as { showDirectoryPicker?: DirPicker }).showDirectoryPicker;
const savePicker = () => (window as unknown as { showSaveFilePicker?: SavePicker }).showSaveFilePicker;

function rawNote() {
  if (!raw) return IDLE_NOTE;
  const h = raw.take.header;
  const mb = raw.rbraw.size / 1e6;
  return `${raw.name}: ${h.cameraModel || 'phone'} ${h.lensLabel}, ${raw.take.frameCount} frames at ${raw.take.fps.toFixed(0)} fps (${fmt(raw.take.durationSec)}), ${mb >= 1000 ? `${(mb / 1000).toFixed(1)} GB` : `${mb.toFixed(0)} MB`}${raw.wav ? ', with sound' : ', no sound'}${h.droppedFrames ? `, ${h.droppedFrames} frames dropped while recording` : ''}. Read from the drive as it plays and exports; nothing is uploaded.`;
}

/** Draws the take's current frame (half size while browsing; [half] false = full size, for the full-size view). */
function drawRawFrame(half = rawHalf()): Promise<void> {
  if (!raw) return Promise.resolve();
  if (rawBusy) {
    rawPending = half;
    return rawBusy.then(() => (rawBusy ? rawBusy : undefined));
  }
  const r = raw;
  rawBusy = (async () => {
    try {
      const f = await r.take.readFrame(r.index);
      if (raw !== r) return;
      renderer.drawRaw(f, r.take.header, half, grade, frame);
      $('time').textContent = `${fmt(r.take.timeOf(r.index))} / ${fmt(r.take.durationSec)} · frame ${r.index + 1}`;
      $<HTMLInputElement>('seek').value = String(r.take.frameCount > 1 ? (r.index / (r.take.frameCount - 1)) * 1000 : 0);
    } catch (e) {
      stopRaw();
      status(`Could not read frame ${r.index + 1}: ${(e as Error).message}`);
    } finally {
      rawBusy = null;
    }
    if (rawPending !== null) {
      const next = rawPending;
      rawPending = null;
      await drawRawFrame(next);
    }
  })();
  return rawBusy;
}

function stopRaw() {
  rawPlaying = false;
  $('play').textContent = 'Play';
}
/** Plays as fast as the drive and the decoder allow, never ahead of the take's own clock: frames are skipped when slow. */
function toggleRawPlay() {
  if (!raw) return;
  if (rawPlaying) return stopRaw();
  rawPlaying = true;
  $('play').textContent = 'Pause';
  const r = raw;
  if (r.index >= r.take.frameCount - 1) r.index = 0;
  const t0 = performance.now() / 1000 - r.take.timeOf(r.index);
  const step = async () => {
    if (!rawPlaying || raw !== r) return;
    frame++;
    await drawRawFrame();
    if (!rawPlaying || raw !== r) return;
    const now = performance.now() / 1000 - t0;
    let i = r.index;
    while (i + 1 < r.take.frameCount && r.take.timeOf(i + 1) <= now) i++;
    if (i === r.index && i + 1 < r.take.frameCount) {
      await new Promise((res) => setTimeout(res, Math.max(0, (r.take.timeOf(i + 1) - now) * 1000)));
      i++;
    }
    if (i === r.index) return stopRaw();
    r.index = i;
    requestAnimationFrame(() => void step());
  };
  void step();
}

function leaveRaw() {
  if (!raw) return;
  stopRaw();
  raw = null;
  grade.input = Number($<HTMLSelectElement>('input').value) as 0 | 1 | 2;
  for (const id of ['inputRow']) $(id).hidden = false;
  for (const id of ['takeRow', 'rawSizeRow', 'denoiseRow', 'denoiseNote']) $(id).hidden = true;
  $('export').hidden = false;
  for (const id of ['warmthRow', 'tintRow', 'batch']) $(id).hidden = true;
  takeList = [];
  grade.warmth = grade.tint = 0;
  applyExposure();
  status(IDLE_NOTE);
  rangeStart = rangeEnd = 0;
  syncRange();
}

async function useTake(rbraw: File, wav: File | null, name: string, dir: FileSystemDirectoryHandle | null) {
  status(`Opening ${name}…`);
  const take = await RbrawFile.open(rbraw);
  if (take.frameCount === 0) throw new Error('This take has no frames.');
  video.pause();
  video.removeAttribute('src');
  source = null;
  stopRaw();
  raw = { take, rbraw, wav, name, dir, index: 0 };
  grade.input = 3;
  $('inputRow').hidden = true;
  for (const id of ['rawSizeRow', 'denoiseRow', 'denoiseNote']) $(id).hidden = false;
  for (const id of ['warmthRow', 'tintRow']) $(id).hidden = false;
  applyWb();
  $('export').hidden = true; // the real-time export records a playing <video>
  const sizes = $<HTMLSelectElement>('rawSize');
  const keep = sizes.value || 'half';
  const [fw, fh] = rawOutputSize(take.header, false), [hw, hh] = rawOutputSize(take.header, true);
  sizes.innerHTML = '';
  sizes.add(new Option(`Half, 2×2 binned (${hw} × ${hh}): fast, clean`, 'half'));
  sizes.add(new Option(`Full (${fw} × ${fh}): demosaiced, sharpest`, 'full'));
  sizes.value = keep;
  applyExposure();
  $('empty').style.display = 'none';
  for (const id of ['play', 'seek', 'fast', 'full']) $<HTMLButtonElement>(id).disabled = false;
  status(rawNote());
  resetRange();
  await drawRawFrame();
  const [w, h] = rawOutputSize(take.header, rawHalf());
  await refreshCodecs(w, h);
}

/** A take's files: `take.rbraw` + `take.wav` in its VID_… folder, or `<name>.rbraw` + `<name>.wav` side by side (what the phone's
 * "Export to Downloads" writes, and what copying takes into one folder leaves). */
interface TakeEntry { name: string; dir: FileSystemDirectoryHandle; rbraw: string; wav: string }

/** The takes directly inside [dir]: its own take.rbraw, else every *.rbraw in it (paired with the .wav of the same name,
 * or the folder's only .wav). Case-insensitive, so a drive that shows `TAKE.RBRAW` works too. */
async function takesDirect(dir: FileSystemDirectoryHandle): Promise<TakeEntry[]> {
  const files: string[] = [];
  for await (const e of (dir as unknown as { values(): AsyncIterable<FileSystemHandle> }).values()) {
    if (e.kind === 'file' && !e.name.startsWith('.')) files.push(e.name);
  }
  const rbraws = files.filter((f) => /\.rbraw$/i.test(f));
  const wavs = files.filter((f) => /\.wav$/i.test(f));
  const stem = (f: string) => f.replace(/\.[^.]+$/, '').toLowerCase();
  const lone = rbraws.length === 1 && wavs.length === 1 ? wavs[0] : '';
  return rbraws.map((r) => ({
    name: r.toLowerCase() === 'take.rbraw' ? dir.name : r.replace(/\.rbraw$/i, ''),
    dir,
    rbraw: r,
    wav: wavs.find((w) => stem(w) === stem(r)) ?? lone,
  }));
}

/** A take folder, a folder of takes, or a folder of take folders (the SSD's folder): its takes, newest first. */
async function takesIn(dir: FileSystemDirectoryHandle): Promise<TakeEntry[]> {
  const out = await takesDirect(dir);
  for await (const entry of (dir as unknown as { values(): AsyncIterable<FileSystemHandle> }).values()) {
    if (entry.kind === 'directory' && !entry.name.startsWith('.') && entry.name !== '_bin') out.push(...(await takesDirect(entry as FileSystemDirectoryHandle).catch(() => [])));
  }
  return out.sort((a, b) => b.name.localeCompare(a.name));
}

async function openTakeEntry(t: TakeEntry) {
  const rbraw = await (await t.dir.getFileHandle(t.rbraw)).getFile();
  const wav = t.wav ? await t.dir.getFileHandle(t.wav).then((h) => h.getFile(), () => null) : null;
  await useTake(rbraw, wav, t.name, t.dir);
}

async function chooseRawFolder() {
  const pick = dirPicker();
  if (!pick) return $<HTMLInputElement>('rawFiles').click();
  let dir: FileSystemDirectoryHandle;
  try {
    dir = await pick({ id: 'rawboy-video-takes', mode: 'read' });
  } catch {
    return; // closed the picker
  }
  try {
    status('Looking for takes…');
    const takes = await takesIn(dir);
    if (takes.length === 0) return status(`No .rbraw files in ${dir.name} or its folders: choose a VID_… folder, or the folder that holds the takes.`);
    const sel = $<HTMLSelectElement>('takes');
    sel.innerHTML = '';
    // Takes of the same name in different folders are told apart by their folder (and, failing that, a number).
    const named = (n: string) => takes.filter((x) => x.name === n).length;
    takes.forEach((t, i) => {
      const label = named(t.name) < 2 ? t.name : t.dir.name === t.name ? `${t.name} (${i + 1})` : `${t.name} (${t.dir.name})`;
      sel.add(new Option(label, String(i)));
    });
    $('takeRow').hidden = takes.length < 2;
    takeList = takes;
    $('batch').hidden = !fastOk || takes.length < 2;
    $('batch').textContent = `Export all ${takes.length} takes…`;
    sel.onchange = () => {
      const t = takes[Number(sel.value)];
      if (t) openTakeEntry(t).catch((e: Error) => status(`Could not open ${t.name}: ${e.message}`));
    };
    await openTakeEntry(takes[0]);
  } catch (e) {
    status(`Could not open the take: ${(e as Error).message}`);
  }
}

/** Without folder access (Firefox, Safari): take.rbraw and take.wav chosen or dropped together. */
async function openRawFiles(files: File[]) {
  const rbraw = files.find((f) => /\.rbraw$/i.test(f.name));
  if (!rbraw) return status('Choose the take.rbraw file (and its take.wav for sound).');
  const wav = files.find((f) => /\.wav$/i.test(f.name)) ?? null;
  const rel = (rbraw as File & { webkitRelativePath?: string }).webkitRelativePath;
  const name = rel?.split('/').slice(-2, -1)[0] || rbraw.name.replace(/\.rbraw$/i, '');
  $('takeRow').hidden = true;
  $('batch').hidden = true;
  takeList = [];
  try {
    await useTake(rbraw, wav, name === 'take' ? 'take' : name, null);
    if (!wav) status(`${rawNote()} Add take.wav to the selection for sound.`);
  } catch (e) {
    status(`Could not open the take: ${(e as Error).message}`);
  }
}

$('openRaw').onclick = () => void chooseRawFolder();
$<HTMLInputElement>('rawFiles').onchange = (e) => {
  const files = Array.from((e.target as HTMLInputElement).files ?? []);
  if (files.length) void openRawFiles(files);
};
$('rawSize').onchange = () => {
  if (!raw) return;
  const [w, h] = rawOutputSize(raw.take.header, rawHalf());
  void refreshCodecs(w, h);
  redraw();
};

/** Background export of the take; written straight into a file chosen up front where the browser allows it. */
async function exportRaw() {
  if (!raw) return;
  const r = raw;
  stopRaw();
  const wanted = wantedCodec();
  const suggestedName = outputName('mp4');
  let out: FileSystemFileHandle | null = null;
  const save = savePicker();
  if (save) {
    try {
      out = await save({ suggestedName, id: 'rawboy-video-export', types: [{ description: 'MP4 video', accept: { 'video/mp4': ['.mp4'] } }] });
    } catch {
      return; // closed the picker
    }
  }
  const worker = new Worker(new URL('./rawExportWorker.ts', import.meta.url), { type: 'module' });
  const t0 = performance.now();
  const stabilise = wantStab();
  const range = exportRange();
  const prog = $<HTMLProgressElement>('prog');
  const cancel = $<HTMLButtonElement>('cancel');
  const busy = (on: boolean) => {
    for (const id of ['fast', 'open', 'openRaw', 'rawSize', 'denoise', 'takes', 'batch']) $<HTMLButtonElement>(id).disabled = on;
    prog.hidden = cancel.hidden = !on;
    prog.value = 0;
  };
  busy(true);
  exportRunning(true);
  status('Exporting the RAW take in the background…');
  const finish = (msg: string) => { exportRunning(false); busy(false); worker.terminate(); status(msg); };
  worker.onmessage = (e: MessageEvent<RawExportMessage>) => {
    const m = e.data;
    if (m.type === 'progress') {
      const p = overallProgress(m, stabilise);
      prog.value = Math.round(p * 100);
      const s = (performance.now() - t0) / 1000;
      const left = p > 0.02 ? ` · about ${fmt(s / p - s)} left` : '';
      status(`${phaseLabel(m, 'Exporting the RAW take in the background…')} ${prog.value} %${left}`);
    } else if (m.type === 'done') {
      let saved = out?.name ?? suggestedName;
      if (m.buffer) {
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob([m.buffer], { type: 'video/mp4' }));
        a.download = suggestedName;
        a.click();
        saved = a.download;
      }
      const fell = m.fellBack ? ` ${codecLabel(wanted)} is not available here, so it used ${codecLabel(m.codec)}.` : '';
      const sound = r.wav && !m.audio ? ' This browser could not encode the sound, so the file is silent.' : '';
      finish(`Saved ${saved} (${m.frames} frames, ${codecLabel(m.codec)}, ${((performance.now() - t0) / 1000).toFixed(1)} s).${fell}${sound}`);
    } else if (m.type === 'canceled') finish('Export canceled.');
    else finish(`Export failed: ${m.message}`);
  };
  worker.onerror = (e) => finish(`Export failed: ${e.message}`);
  cancel.onclick = () => worker.postMessage({ cancel: true });
  const request: RawExportRequest = { rbraw: r.rbraw, wav: r.wav, grade: { ...grade, input: 3 }, codec: wanted, quality: wantedQuality(), half: rawHalf(), denoise: wantedDenoise(), out, ...range, stabilize: stabilise };
  worker.postMessage(request);
}

/** The takes found in the folder that was opened last (batch export works through them). */
let takeList: TakeEntry[] = [];

/** A file name in [dir] that does not exist yet: name.mp4, then name-2.mp4, name-3.mp4… */
async function freeName(dir: FileSystemDirectoryHandle, base: string): Promise<string> {
  const exists = (n: string) => dir.getFileHandle(n).then(() => true, () => false);
  let name = `${base}.mp4`;
  for (let i = 2; await exists(name); i++) name = `${base}-${i}.mp4`;
  return name;
}

/** Exports every take of the opened folder, one after another, with the grade and settings now on screen, into a folder chosen once. */
async function exportAllTakes() {
  const pick = dirPicker();
  if (!pick || takeList.length < 2) return;
  let outDir: FileSystemDirectoryHandle;
  try {
    outDir = await pick({ id: 'rawboy-video-export-folder', mode: 'readwrite' });
  } catch {
    return; // closed the picker
  }
  stopRaw();
  const wanted = wantedCodec();
  const quality = wantedQuality();
  const denoise = wantedDenoise();
  const half = rawHalf();
  const stabilise = wantStab();
  const gradeNow: VideoGrade = { ...grade, input: 3 };
  const prog = $<HTMLProgressElement>('prog');
  const cancel = $<HTMLButtonElement>('cancel');
  const ids = ['fast', 'open', 'openRaw', 'rawSize', 'denoise', 'takes', 'batch'];
  for (const id of ids) $<HTMLButtonElement>(id).disabled = true;
  prog.hidden = cancel.hidden = false;
  prog.value = 0;
  exportRunning(true);
  let worker: Worker | null = null;
  let stopped = false;
  cancel.onclick = () => { stopped = true; worker?.postMessage({ cancel: true }); };
  const t0 = performance.now();
  const saved: string[] = [];
  const failed: string[] = [];
  try {
    for (let n = 0; n < takeList.length && !stopped; n++) {
      const t = takeList[n];
      const label = `Take ${n + 1} of ${takeList.length} (${t.name})`;
      status(`${label}: opening…`);
      let fileName = '';
      let finished = false;
      try {
        const rbraw = await (await t.dir.getFileHandle(t.rbraw)).getFile();
        const wav = t.wav ? await t.dir.getFileHandle(t.wav).then((h) => h.getFile(), () => null) : null;
        const header = (await RbrawFile.open(rbraw)).header;
        const [w, h] = rawOutputSize(header, half);
        const res = resolutionSuffix(w, h);
        fileName = await freeName(outDir, `${t.name}-rawboyvideo${res ? `-${res}` : ''}`);
        if (stopped) break;
        const out = await outDir.getFileHandle(fileName, { create: true });
        await new Promise<void>((resolve, reject) => {
          worker = new Worker(new URL('./rawExportWorker.ts', import.meta.url), { type: 'module' });
          const done = (fn: () => void) => { worker?.terminate(); worker = null; fn(); };
          worker.onmessage = (e: MessageEvent<RawExportMessage>) => {
            const m = e.data;
            if (m.type === 'progress') {
              const p = (n + overallProgress(m, stabilise)) / takeList.length;
              prog.value = Math.round(p * 100);
              status(`${label}: ${phaseLabel(m, 'exporting')} ${Math.round(overallProgress(m, stabilise) * 100)} %`);
            } else if (m.type === 'done') done(() => { saved.push(fileName); finished = true; resolve(); });
            else if (m.type === 'canceled') done(resolve);
            else done(() => reject(new Error(m.message)));
          };
          worker.onerror = (e) => done(() => reject(new Error(e.message)));
          const request: RawExportRequest = { rbraw, wav, grade: gradeNow, codec: wanted, quality, half, denoise, out, stabilize: stabilise };
          if (stopped) return done(resolve);
          worker.postMessage(request);
        });
      } catch (e) {
        failed.push(`${t.name}: ${(e as Error).message}`);
      }
      // A canceled or failed take leaves an empty file behind: take it away.
      if (fileName && !finished) await outDir.removeEntry(fileName).catch(() => {});
    }
  } finally {
    exportRunning(false);
    for (const id of ids) $<HTMLButtonElement>(id).disabled = false;
    prog.hidden = cancel.hidden = true;
    const secs = ((performance.now() - t0) / 1000).toFixed(0);
    status(`${stopped ? 'Stopped. ' : ''}Saved ${saved.length} of ${takeList.length} takes into ${outDir.name} (${secs} s).${failed.length ? ` Failed: ${failed.join('; ')}.` : ''}`);
  }
}
$('batch').onclick = () => void exportAllTakes();

applyExposure();
fillChoices();
