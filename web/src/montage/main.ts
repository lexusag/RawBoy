import { FilmStocks } from '../engine/film/FilmStocks';
import { LutRepository, loadLutCached } from '../engine/lut/LutRepository';
import { RAW_ACCEPT } from '../ui/common/files';
import { createLeaveGuard } from '../ui/common/leaveGuard';
import { CODECS, QUALITY_PRESETS, codecLabel, type ExportCodec, type QualityPreset } from '../video/exportOptions';
import { VideoRenderer, type VideoGrade } from '../video/render';
import { detectBeats, steadyGrid, type BeatGrid } from './beats';
import { TITLE_SECONDS, drawFrame, drawTitle, type Picture } from './compose';
import type { MontageExportMessage, MontageExportRequest } from './exportWorker';
import { byDate, dropPairs, isAudioName, isMediaName, loadPhoto, probe, type MediaItem } from './media';
import { musicGain } from './timing';
import { planMontage, type MontagePlan, type Pace, type Segment, type Style } from './plan';

/**
 * RawBoy Montage: photos and clips in, a montage cut to the music out. Everything is automatic (order by capture
 * date, shot lengths from the tempo, cuts on the beat, Ken Burns moves, transitions by style); the controls only
 * steer it. Preview on a canvas with the same composer the export uses; the export runs in a worker.
 */
const app = document.getElementById('app')!;
app.innerHTML = `
  <h1>RawBoy Montage</h1>
  <div class="layout">
    <div>
      <div class="stage"><canvas id="cv"></canvas><div class="empty" id="empty">Tap to add photos and clips<br>(or drop them here)</div></div>
      <div class="bar"><button id="play" disabled style="width:auto">Play</button><input id="seek" type="range" min="0" max="1000" value="0" disabled /><span id="time">0:00</span></div>
      <div class="beats" id="beats"></div>
      <div class="strip" id="strip"><span class="empty-strip">No photos or clips yet.</span></div>
    </div>
    <div class="panel">
      <div class="row"><button id="add">Add photos and clips…</button><button id="addFolder" style="flex:0 0 auto;width:auto">Folder…</button></div>
      <input id="files" type="file" multiple accept="image/*,video/*,${RAW_ACCEPT}" hidden />
      <input id="folder" type="file" webkitdirectory hidden />
      <button id="music">Choose music…</button>
      <input id="musicFile" type="file" accept="audio/*" hidden />
      <div class="note" id="musicNote">No music: shots change at a steady 100 BPM.</div>
      <label>Title <input id="title" type="text" placeholder="Shown over the first shot (optional)" /></label>
      <label>Shape
        <select id="shape"><option value="16:9">Landscape 16:9</option><option value="9:16">Vertical 9:16 (stories, reels)</option><option value="1:1">Square 1:1</option><option value="4:5">Portrait 4:5</option></select>
      </label>
      <div class="row">
        <label>Pace <select id="pace"><option value="fast">Fast</option><option value="medium" selected>Medium</option><option value="slow">Slow</option></select></label>
        <label>Transitions <select id="style"><option value="mixed" selected>Mixed</option><option value="cuts">Cuts on the beat</option><option value="smooth">Crossfades</option></select></label>
      </div>
      <div class="row">
        <label>Order <select id="order"><option value="date" selected>When shot</option><option value="added">As added</option></select></label>
        <label>&nbsp;<button id="remix" title="Other Ken Burns moves and transitions">Remix</button></label>
      </div>
      <label>Look
        <select id="kind"><option value="0">Original</option><option value="2">Film stock</option><option value="1">Look</option></select>
      </label>
      <label>Choice <select id="choice" disabled></select></label>
      <label>Strength <input id="strength" type="range" min="0" max="100" value="80" /></label>
      <div class="row">
        <label>Size <select id="size"><option value="720">720p</option><option value="1080" selected>1080p</option><option value="2160">4K</option></select></label>
        <label>Frame rate <select id="fps"><option value="25">25</option><option value="30" selected>30</option></select></label>
      </div>
      <div class="row">
        <label>Quality <select id="quality">${QUALITY_PRESETS.map((q) => `<option value="${q.id}"${q.id === 'optimal' ? ' selected' : ''}>${q.label}</option>`).join('')}</select></label>
        <label>Format <select id="codec">${CODECS.map((c) => `<option value="${c.id}">${c.label}</option>`).join('')}</select></label>
      </div>
      <button id="export" class="primary" disabled>Export MP4</button>
      <button id="cancel" hidden>Cancel</button>
      <progress id="prog" max="100" value="0" hidden></progress>
      <div class="note" id="status">Runs in your browser; nothing is uploaded. Raws show the camera's own JPEG preview.</div>
    </div>
  </div>
`;

const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const canvas = $<HTMLCanvasElement>('cv');
const out = canvas.getContext('2d')!;
const comp = document.createElement('canvas');
const ctx = comp.getContext('2d')!;
// The look runs on a canvas of its own: the shown canvas stays 2D, so the title goes on after the look.
const gradeCanvas = document.createElement('canvas');
let renderer: VideoRenderer | null = null;
const titleText = () => ($<HTMLInputElement>('title')?.value ?? '').trim();
const status = (s: string) => ($('status').textContent = s);
const fmt = (t: number) => `${Math.floor(t / 60)}:${String(Math.floor(t % 60)).padStart(2, '0')}`;

/** Long side of the photos kept for the preview. */
const PREVIEW_SIDE = 1600;
const PREVIEW_WIDTH = 960;
const THUMB_WIDTH = 192;

interface Entry extends MediaItem {
  added: number;
  video?: HTMLVideoElement;
  /** Object URL of the strip's small picture, made once when the file is read. */
  thumb?: string;
}
let entries: Entry[] = [];
let addedCount = 0;
let music: { buffer: AudioBuffer; grid: BeatGrid; name: string } | null = null;
let plan: MontagePlan | null = null;
let order: Entry[] = [];
let seed = 1;
let playing = false;
let position = 0; // seconds
let audioCtx: AudioContext | null = null;
let audioNode: AudioBufferSourceNode | null = null;
let clockStart = 0; // audioCtx time (or performance.now()/1000) at position 0
let exporting = false;
const leave = createLeaveGuard(() => exporting || entries.length > 0);

const grade: VideoGrade = { mode: 0, input: 0, exposureEv: 0, contrast: 1, strength: 0.8, grain: 0.2, look: null, film: null, print: null, densityMin: [0, 0, 0], densityMax: [1, 1, 1] };

// ---- adding media ----

async function addFiles(list: FileList | File[]) {
  const files = dropPairs([...list].filter((f) => isMediaName(f.name)));
  if (!files.length) return status('Nothing to add: choose photos (JPEG, HEIC, PNG or raws) or clips (MP4, MOV).');
  let done = 0, failed = 0;
  for (const f of files) {
    status(`Reading ${++done} of ${files.length}…`);
    try {
      const it = (await probe(f, THUMB_WIDTH)) as Entry;
      it.added = addedCount++;
      if (it.thumbnail) it.thumb = URL.createObjectURL(it.thumbnail);
      if (it.kind === 'clip') {
        const v = document.createElement('video');
        v.src = URL.createObjectURL(f);
        v.muted = true;
        v.playsInline = true;
        v.preload = 'auto';
        v.onseeked = () => !playing && redraw();
        it.video = v;
      }
      entries.push(it);
    } catch (e) {
      failed++;
      console.warn(e);
    }
  }
  status(`${entries.length} photos and clips.${failed ? ` ${failed} could not be read.` : ''}`);
  rebuild();
}

/** Leaves [e] out: frees its picture, its clip element and its thumbnail. */
function remove(e: Entry) {
  entries = entries.filter((o) => o !== e);
  ready.get(e)?.close();
  ready.delete(e);
  if (e.video) {
    e.video.pause();
    URL.revokeObjectURL(e.video.src);
    e.video.removeAttribute('src');
    e.video.load();
  }
  if (e.thumb) URL.revokeObjectURL(e.thumb);
  rebuild();
}

// Preview pictures: only the photos around the playhead are kept decoded, so a batch of hundreds stays a few
// bitmaps in memory.
const ready = new Map<Entry, ImageBitmap>();
const loading = new Set<Entry>();

function want(e: Entry) {
  if (ready.has(e) || loading.has(e)) return;
  loading.add(e);
  loadPhoto(e.file, PREVIEW_SIDE).then(
    (b) => {
      loading.delete(e);
      if (!entries.includes(e)) return b.close(); // left out while it loaded
      ready.set(e, b);
      if (!playing) redraw();
    },
    () => loading.delete(e),
  );
}

/** Loads the photos showing from [t] - 2 s to [t] + 5 s and drops the others. */
function keepAround(p: MontagePlan, t: number) {
  const keep = new Set<Entry>();
  for (const s of p.segments) {
    const e = order[s.item];
    if (e?.kind === 'photo' && s.start - 5 <= t && t < s.end + 2) keep.add(e);
  }
  for (const e of keep) want(e);
  for (const [e, b] of ready) if (!keep.has(e)) { b.close(); ready.delete(e); }
}

// ---- music ----

async function setMusic(file: File) {
  status('Finding the beat…');
  try {
    // 48 kHz: what AAC and Opus encoders take everywhere.
    const ac = new AudioContext({ sampleRate: 48000 });
    const buffer = await ac.decodeAudioData(await file.arrayBuffer());
    void ac.close();
    const channels = Array.from({ length: buffer.numberOfChannels }, (_, i) => buffer.getChannelData(i));
    const t0 = performance.now();
    const grid = detectBeats(channels, buffer.sampleRate);
    music = { buffer, grid, name: file.name };
    $('musicNote').textContent = `${file.name}: ${Math.round(grid.bpm)} BPM, ${fmt(buffer.duration)} (beats found in ${((performance.now() - t0) / 1000).toFixed(1)} s).`;
    status('Music set. Shots now change on its beats.');
    rebuild();
  } catch (e) {
    status(`Could not read that music: ${(e as Error).message}`);
  }
}

// ---- planning ----

function outputSize(): [number, number] {
  const p = Number($<HTMLSelectElement>('size').value);
  const [a, b] = $<HTMLSelectElement>('shape').value.split(':').map(Number);
  // p is the short side; sizes even for the encoders.
  const even = (v: number) => Math.round(v / 2) * 2;
  return a >= b ? [even((p * a) / b), p] : [p, even((p * b) / a)];
}

function rebuild() {
  stop();
  order = $<HTMLSelectElement>('order').value === 'date' ? (byDate(entries) as Entry[]) : [...entries].sort((a, b) => a.added - b.added);
  if (!order.length) {
    plan = null;
    renderStrip();
    $('empty').hidden = false;
    for (const id of ['play', 'seek', 'export']) $<HTMLButtonElement>(id).disabled = true;
    leave.refresh();
    return;
  }
  const [w, h] = outputSize();
  const grid = music?.grid ?? steadyGrid(100, 3600);
  const minFirst = titleText() ? TITLE_SECONDS : 0;
  plan = planMontage(order, grid, { pace: $<HTMLSelectElement>('pace').value as Pace, style: $<HTMLSelectElement>('style').value as Style, width: w, height: h, seed, minFirst });
  $('empty').hidden = true;
  for (const id of ['play', 'seek', 'export']) $<HTMLButtonElement>(id).disabled = false;
  const long = music && plan.duration > music.buffer.duration + 0.5 ? ` The music is shorter (${fmt(music.buffer.duration)}): it loops.` : '';
  status(`${order.length} shots, ${fmt(plan.duration)}, ${w} × ${h}.${long}`);
  renderStrip();
  renderBeats();
  position = Math.min(position, plan.duration);
  redraw();
  leave.refresh();
}

function renderStrip() {
  const strip = $('strip');
  strip.innerHTML = '';
  if (!order.length) return void (strip.innerHTML = '<span class="empty-strip">No photos or clips yet.</span>');
  order.forEach((e, i) => {
    const seg = plan?.segments[i];
    const tile = document.createElement('div');
    tile.className = 'tile';
    tile.title = `${e.name}${seg ? `, ${(seg.end - seg.start).toFixed(1)} s` : ''}`;
    const img = document.createElement('img');
    if (e.thumb) img.src = e.thumb;
    img.alt = '';
    tile.append(img);
    const badge = document.createElement('span');
    badge.className = 'badge';
    badge.textContent = `${i + 1}${e.kind === 'clip' ? ' ▶' : ''}`;
    const x = document.createElement('button');
    x.className = 'x';
    x.textContent = '×';
    x.title = 'Leave out';
    x.onclick = (ev) => {
      ev.stopPropagation();
      remove(e);
    };
    tile.onclick = () => seg && seekTo(seg.start + (seg.transition.duration || 0) / 2 + 0.01);
    tile.append(badge, x);
    strip.append(tile);
  });
}

function renderBeats() {
  const el = $('beats');
  el.innerHTML = '';
  if (!plan) return;
  const D = plan.duration;
  const marks: string[] = [];
  if (music) for (const b of music.grid.beats) if (b < D) marks.push(`<i style="left:${(b / D) * 100}%"></i>`);
  plan.segments.slice(1).forEach((s) => marks.push(`<i class="cut" style="left:${((s.start + s.transition.duration / 2) / D) * 100}%"></i>`));
  el.innerHTML = marks.join('') + '<b id="head"></b>';
}

// ---- preview ----

function previewPlan(): MontagePlan | null {
  if (!plan) return null;
  const w = Math.min(PREVIEW_WIDTH, plan.width);
  return { ...plan, width: w, height: Math.round((w * plan.height) / plan.width) };
}

function pictureOf(s: Segment): Picture | null {
  const e = order[s.item];
  if (!e) return null;
  if (e.kind === 'photo') {
    const b = ready.get(e);
    if (b) return { image: b, width: b.width, height: b.height };
    want(e);
    return null;
  }
  const v = e.video!;
  if (v.readyState < 2) return null;
  return { image: v, width: v.videoWidth, height: v.videoHeight };
}

/** Puts every clip where the montage says it should be at [t]: playing (or seeked) if showing, paused if not. */
function syncClips(p: MontagePlan, t: number) {
  const showing = new Set<HTMLVideoElement>();
  for (const s of p.segments) {
    const e = order[s.item];
    if (e?.kind !== 'clip' || !e.video) continue;
    if (t < s.start - 0.5 || t >= s.end) continue;
    const v = e.video;
    showing.add(v);
    const want = Math.max(0, (s.clipFrom ?? 0) + t - s.start);
    if (!playing) {
      if (Math.abs(v.currentTime - want) > 0.02) v.currentTime = want;
      if (!v.paused) v.pause();
    } else {
      if (Math.abs(v.currentTime - want) > 0.25) v.currentTime = want;
      if (v.paused && t >= s.start) void v.play().catch(() => {});
    }
  }
  for (const e of order) if (e.video && !showing.has(e.video) && !e.video.paused) e.video.pause();
}

function redraw() {
  const p = previewPlan();
  if (!p) return;
  for (const c of [comp, canvas]) if (c.width !== p.width || c.height !== p.height) { c.width = p.width; c.height = p.height; }
  keepAround(p, position);
  syncClips(p, position);
  drawFrame(ctx, p, position, pictureOf);
  if (grade.mode !== 0) {
    renderer ??= new VideoRenderer(gradeCanvas);
    renderer.draw(comp, p.width, p.height, grade, Math.round(position * 30));
    out.drawImage(gradeCanvas, 0, 0);
  } else out.drawImage(comp, 0, 0);
  drawTitle(out, p, position, titleText());
  const D = p.duration;
  $<HTMLInputElement>('seek').value = String(Math.round((position / D) * 1000));
  $('time').textContent = `${fmt(position)} / ${fmt(D)}`;
  const head = document.getElementById('head');
  if (head) head.style.left = `${(position / D) * 100}%`;
}

const now = () => (audioCtx ? audioCtx.currentTime : performance.now() / 1000);

function play() {
  if (!plan) return;
  if (position >= plan.duration - 0.05) position = 0;
  playing = true;
  $('play').textContent = 'Pause';
  if (music) {
    audioCtx ??= new AudioContext({ sampleRate: 48000 });
    void audioCtx.resume();
    audioNode = audioCtx.createBufferSource();
    audioNode.buffer = music.buffer;
    audioNode.loop = true;
    const gain = audioCtx.createGain();
    // The same fade-out as the export ([musicGain]), from wherever playing starts.
    const D = plan.duration, fade = plan.fadeOut;
    const from = Math.max(position, D - fade);
    gain.gain.setValueAtTime(musicGain(position, D, fade), audioCtx.currentTime);
    if (D - from > 0.01) {
      const curve = Float32Array.from({ length: 64 }, (_, i) => musicGain(from + ((D - from) * i) / 63, D, fade));
      gain.gain.setValueCurveAtTime(curve, audioCtx.currentTime + (from - position), D - from);
    }
    audioNode.connect(gain).connect(audioCtx.destination);
    audioNode.start(0, position % music.buffer.duration);
  }
  clockStart = now() - position;
  const tick = () => {
    if (!playing || !plan) return;
    position = now() - clockStart;
    if (position >= plan.duration) {
      position = plan.duration;
      stop();
      redraw();
      return;
    }
    redraw();
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
}

function stop() {
  playing = false;
  $('play').textContent = 'Play';
  try { audioNode?.stop(); } catch { /* not started */ }
  audioNode = null;
  for (const e of order) e.video?.pause();
}

function seekTo(t: number) {
  const wasPlaying = playing;
  stop();
  position = Math.max(0, Math.min(plan?.duration ?? 0, t));
  redraw();
  if (wasPlaying) play();
}

// ---- look ----

let loadToken = 0;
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
      const d = await FilmStocks.load(id);
      if (token !== loadToken) return;
      Object.assign(grade, { film: d.film, print: d.print, densityMin: d.stock.densityMin, densityMax: d.stock.densityMax });
    } else if (kind === 1 && id) {
      const l = await loadLutCached(id);
      if (token !== loadToken) return;
      grade.look = l;
    }
    grade.mode = kind;
    redraw();
  } catch (e) {
    status(`Could not load: ${(e as Error).message}`);
  }
}

// ---- export ----

$('export').onclick = () => {
  if (!plan) return;
  stop();
  const wanted = $<HTMLSelectElement>('codec').value as ExportCodec;
  const worker = new Worker(new URL('./exportWorker.ts', import.meta.url), { type: 'module' });
  const prog = $<HTMLProgressElement>('prog');
  const btn = $<HTMLButtonElement>('export');
  const cancel = $<HTMLButtonElement>('cancel');
  exporting = true;
  leave.refresh();
  btn.disabled = true;
  cancel.hidden = prog.hidden = false;
  prog.value = 0;
  status('Exporting in the background…');
  const finish = (msg: string) => {
    exporting = false;
    leave.refresh();
    btn.disabled = false;
    cancel.hidden = prog.hidden = true;
    worker.terminate();
    status(msg);
  };
  worker.onmessage = (e: MessageEvent<MontageExportMessage>) => {
    const m = e.data;
    if (m.type === 'progress') {
      prog.value = Math.round(m.progress * 100);
      status(`Exporting… ${prog.value} %`);
    } else if (m.type === 'done') {
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([m.buffer], { type: 'video/mp4' }));
      const name = ($<HTMLInputElement>('title').value.trim() || 'montage').replace(/[^\p{L}\p{N} _-]+/gu, '').trim() || 'montage';
      a.download = `${name}.mp4`;
      a.click();
      // The download has its own copy by then; the URL would otherwise hold the whole MP4 until the tab closes.
      setTimeout(() => URL.revokeObjectURL(a.href), 60_000);
      const fell = m.fellBack ? ` ${codecLabel(wanted)} is not available here, so it used ${codecLabel(m.codec)}.` : '';
      finish(`Saved ${a.download}: ${(m.buffer.byteLength / 1e6).toFixed(1)} MB, ${codecLabel(m.codec)}, made in ${m.seconds.toFixed(1)} s.${fell}`);
    } else if (m.type === 'canceled') finish('Export canceled.');
    else finish(`Export failed: ${m.message}`);
  };
  worker.onerror = (e) => finish(`Export failed: ${e.message}`);
  cancel.onclick = () => worker.postMessage({ cancel: true });
  const audio = music ? { channels: Array.from({ length: Math.min(2, music.buffer.numberOfChannels) }, (_, i) => music!.buffer.getChannelData(i).slice()), sampleRate: music.buffer.sampleRate } : null;
  const req: MontageExportRequest = {
    files: order.map((e) => e.file),
    kinds: order.map((e) => e.kind),
    plan,
    title: $<HTMLInputElement>('title').value.trim(),
    grade: grade.mode === 0 ? null : { ...grade },
    codec: wanted,
    quality: $<HTMLSelectElement>('quality').value as QualityPreset,
    fps: Number($<HTMLSelectElement>('fps').value),
    audio,
  };
  worker.postMessage(req, audio ? audio.channels.map((c) => c.buffer) : []);
};

// ---- wiring ----

const pick = () => $<HTMLInputElement>('files').click();
$('add').onclick = pick;
$('empty').onclick = pick;
$('addFolder').onclick = () => $<HTMLInputElement>('folder').click();
$<HTMLInputElement>('files').onchange = (e) => { const f = (e.target as HTMLInputElement).files; if (f) void addFiles(f); (e.target as HTMLInputElement).value = ''; };
$<HTMLInputElement>('folder').onchange = (e) => { const f = (e.target as HTMLInputElement).files; if (f) void addFiles(f); (e.target as HTMLInputElement).value = ''; };
$('music').onclick = () => $<HTMLInputElement>('musicFile').click();
$<HTMLInputElement>('musicFile').onchange = (e) => { const f = (e.target as HTMLInputElement).files?.[0]; if (f) void setMusic(f); (e.target as HTMLInputElement).value = ''; };
$('play').onclick = () => (playing ? stop() : play());
$<HTMLInputElement>('seek').oninput = (e) => plan && seekTo((Number((e.target as HTMLInputElement).value) / 1000) * plan.duration);
for (const id of ['shape', 'pace', 'style', 'order', 'size']) $(id).onchange = rebuild;
$('remix').onclick = () => { seed = (seed * 7919 + 13) % 100003; rebuild(); };
// A title needs a first shot long enough to read it: adding or clearing one re-plans, editing it only redraws.
let hadTitle = false;
$('title').oninput = () => {
  const has = titleText() !== '';
  if (has !== hadTitle) { hadTitle = has; rebuild(); } else if (!playing) redraw();
};
$('kind').onchange = fillChoices;
$('choice').onchange = () => void applyChoice();
$<HTMLInputElement>('strength').oninput = (e) => { grade.strength = Number((e.target as HTMLInputElement).value) / 100; if (!playing) redraw(); };
document.addEventListener('dragover', (e) => e.preventDefault());
document.addEventListener('drop', (e) => {
  e.preventDefault();
  const files = [...(e.dataTransfer?.files ?? [])];
  const audio = files.find((f) => f.type.startsWith('audio/') || isAudioName(f.name));
  if (audio) void setMusic(audio);
  const rest = files.filter((f) => f !== audio);
  if (rest.length) void addFiles(rest);
});
document.addEventListener('keydown', (e) => {
  if (e.target instanceof HTMLInputElement && e.target.type === 'text') return;
  if (e.code === 'Space' && plan) { e.preventDefault(); if (playing) stop(); else play(); }
});

// Debug/testing hook: lets a test page drive the montage without file pickers.
(window as unknown as { montage: object }).montage = { addFiles, setMusic, get plan() { return plan; }, seekTo, play, stop };
