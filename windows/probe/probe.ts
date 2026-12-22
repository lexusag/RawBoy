import { analyzeFile } from '../../web/src/engine/auto/AutoAnalysis';
import { DEFAULT_EXPORT, type ExportSettings } from '../../web/src/engine/export/ExportSettings';
import { exportImage } from '../../web/src/engine/export/Exporter';
import { blobImage } from '../../web/src/engine/export/ImageFile';
import { DevelopRenderer } from '../../web/src/engine/gl/DevelopRenderer';
import type { PreviewImage } from '../../web/src/engine/gl/PreviewImage';
import { ShaderParams } from '../../web/src/engine/gl/ShaderParams';
import { LensTransform } from '../../web/src/engine/lens/LensTransform';
import { RawImage } from '../../web/src/engine/raw/RawImage';
import { rawWorker } from '../../web/src/engine/raw/RawWorker';
import { AI_DENOISE_MODEL_FILE, AI_DENOISE_TILE } from '../../web/src/engine/retouch/AiDenoiser';
import { segmentSkin } from '../../web/src/engine/retouch/SkinSegmenter';
import { asShotDefaults, PREVIEW_MAX_DIMENSION } from '../../web/src/engine/session/PhotoSession';
import ortWasmMjsUrl from '../../web/node_modules/onnxruntime-web/dist/ort-wasm-simd-threaded.mjs?url';
import ortWasmBinUrl from '../../web/node_modules/onnxruntime-web/dist/ort-wasm-simd-threaded.wasm?url';
import ortJspiMjsUrl from '../../web/node_modules/onnxruntime-web/dist/ort-wasm-simd-threaded.jspi.mjs?url';
import ortJspiBinUrl from '../../web/node_modules/onnxruntime-web/dist/ort-wasm-simd-threaded.jspi.wasm?url';
import probeWorkerUrl from './ort.probe.worker.ts?worker&url';
import type { OrtProbeMode } from './ort.probe.worker';

type Status = 'pass' | 'warn' | 'fail';

interface ProbeRow {
  id: string;
  label: string;
  status: Status;
  detail: string;
}

interface CspViolation {
  directive: string;
  blockedURI: string;
  sourceFile: string;
  lineNumber: number;
}

interface TauriInternals {
  invoke<T = unknown>(cmd: string, args?: Record<string, unknown>): Promise<T>;
}

interface WebView2Chrome {
  webview?: {
    addEventListener(
      type: 'sharedbufferreceived',
      listener: (ev: { getBuffer(): ArrayBuffer; additionalData?: unknown }) => void,
    ): void;
    removeEventListener(
      type: 'sharedbufferreceived',
      listener: (ev: { getBuffer(): ArrayBuffer; additionalData?: unknown }) => void,
    ): void;
    releaseBuffer(buffer: ArrayBuffer): void;
  };
}

declare global {
  interface Window {
    __TAURI_INTERNALS__?: TauriInternals;
    __PROBE_DONE__?: boolean;
    __PROBE_RESULTS__?: {
      rows: ProbeRow[];
      cspViolations: CspViolation[];
      markdown: string;
    };
    chrome?: WebView2Chrome;
    showDirectoryPicker?: () => Promise<unknown>;
  }
}

const rows = new Map<string, ProbeRow>();
const cspViolations: CspViolation[] = [];

const rowsEl = document.getElementById('rows')!;
const statusEl = document.getElementById('status')!;
const cspCountEl = document.getElementById('csp-count')!;
const cspLogEl = document.getElementById('csp-log')!;
const mdOutEl = document.getElementById('md-out')!;

document.addEventListener('securitypolicyviolation', (ev) => {
  cspViolations.push({
    directive: ev.violatedDirective,
    blockedURI: ev.blockedURI,
    sourceFile: ev.sourceFile,
    lineNumber: ev.lineNumber,
  });
  renderCsp();
  renderMarkdown();
});

function hasTauri(): boolean {
  return Boolean(window.__TAURI_INTERNALS__ && typeof window.__TAURI_INTERNALS__.invoke === 'function');
}

async function tauriInvoke<T>(cmd: string, args?: Record<string, unknown>): Promise<T> {
  if (!window.__TAURI_INTERNALS__) throw new Error('Tauri IPC not available');
  return window.__TAURI_INTERNALS__.invoke<T>(cmd, args);
}

function fmtMs(ms: number): string {
  return `${ms.toFixed(ms < 10 ? 2 : 1)} ms`;
}

function fmtMb(bytes: number): string {
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function setRow(id: string, label: string, status: Status, detail: string) {
  rows.set(id, { id, label, status, detail });
  renderRows();
  renderMarkdown();
}

function renderRows() {
  rowsEl.innerHTML = '';
  for (const row of rows.values()) {
    const tr = document.createElement('tr');
    const tdLabel = document.createElement('td');
    tdLabel.textContent = row.label;
    const tdStatus = document.createElement('td');
    tdStatus.className = row.status;
    tdStatus.textContent = row.status.toUpperCase();
    const tdDetail = document.createElement('td');
    tdDetail.className = 'mono';
    tdDetail.textContent = row.detail;
    tr.append(tdLabel, tdStatus, tdDetail);
    rowsEl.appendChild(tr);
  }
}

function renderCsp() {
  cspCountEl.textContent = String(cspViolations.length);
  if (cspViolations.length === 0) {
    cspLogEl.textContent = 'None recorded.';
  } else {
    cspLogEl.textContent = cspViolations
      .map((v) => `${v.directive} | blocked=${v.blockedURI || '(inline)'} | ${v.sourceFile}:${v.lineNumber}`)
      .join('\n');
  }
}

function renderMarkdown() {
  const lines = [
    `Host: ${hasTauri() ? 'Tauri WebView2' : 'Browser'} | UA: ${navigator.userAgent}`,
    '',
    '| Check | Status | Value / timing |',
    '|---|---|---|',
    ...Array.from(rows.values()).map((r) => `| ${r.label} | ${r.status.toUpperCase()} | ${r.detail.replaceAll('|', '\\|')} |`),
    '',
    `CSP violations: ${cspViolations.length}`,
  ];
  const md = lines.join('\n');
  mdOutEl.textContent = md;
  window.__PROBE_RESULTS__ = {
    rows: Array.from(rows.values()),
    cspViolations: [...cspViolations],
    markdown: md,
  };
}

function setStatus(text: string) {
  statusEl.textContent = text;
}

function checkWebGL2And100MpUpload() {
  const canvas = document.createElement('canvas');
  canvas.width = 64;
  canvas.height = 64;
  const gl = canvas.getContext('webgl2', { antialias: false });
  if (!gl) {
    setRow('webgl2', 'WebGL2 extensions', 'fail', 'WebGL2 context unavailable');
    setRow('webgl2-100mp', 'WebGL2 100 MP half-float upload', 'fail', 'WebGL2 unavailable');
    return;
  }

  const extFloat = gl.getExtension('EXT_color_buffer_float');
  const extLinear = gl.getExtension('OES_texture_float_linear');
  const dbg = gl.getExtension('WEBGL_debug_renderer_info');
  const renderer = dbg ? String(gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL)) : String(gl.getParameter(gl.RENDERER));
  const maxTex = gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;

  const ok = Boolean(extFloat && extLinear);
  setRow(
    'webgl2',
    'WebGL2 extensions',
    ok ? 'pass' : 'fail',
    `EXT_color_buffer_float=${Boolean(extFloat)}, OES_texture_float_linear=${Boolean(extLinear)}, MAX_TEXTURE_SIZE=${maxTex}, renderer=${renderer}`,
  );

  // W0.3 must-have: upload 100 MP of RGBA16F pixels (25 tiles of 2048x2048 = 104.9 MP, 800 MB of RGBA16F).
  const tileW = Math.min(2048, maxTex);
  const tileH = Math.min(2048, maxTex);
  const tiles = Math.ceil(100_000_000 / (tileW * tileH));
  const tileData = new Uint16Array(tileW * tileH * 4);
  tileData.fill(0x3c00); // half-float 1.0
  const tex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 2);

  const t0 = performance.now();
  let glErr: number = gl.NO_ERROR;
  for (let i = 0; i < tiles; i++) {
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, tileW, tileH, 0, gl.RGBA, gl.HALF_FLOAT, tileData);
    const err = gl.getError();
    if (err !== gl.NO_ERROR) {
      glErr = err;
      break;
    }
  }
  gl.finish();
  const elapsed = performance.now() - t0;
  gl.deleteTexture(tex);
  gl.getExtension('WEBGL_lose_context')?.loseContext();

  const totalMp = ((tiles * tileW * tileH) / 1e6).toFixed(1);
  setRow(
    'webgl2-100mp',
    'WebGL2 100 MP half-float upload',
    glErr === gl.NO_ERROR ? 'pass' : 'fail',
    glErr === gl.NO_ERROR
      ? `${totalMp} MP (${tiles}× ${tileW}×${tileH} RGBA16F) in ${fmtMs(elapsed)}`
      : `GL error 0x${glErr.toString(16)}`,
  );
}

async function checkWebGPU() {
  const navGpu = (navigator as Navigator & { gpu?: { requestAdapter(): Promise<{ features: Set<string>; info?: { vendor?: string; architecture?: string; description?: string } } | null> } }).gpu;
  if (!navGpu) {
    setRow('webgpu', 'WebGPU adapter + shader-f16', 'warn', 'navigator.gpu unavailable');
    return;
  }
  try {
    const adapter = await navGpu.requestAdapter();
    if (!adapter) {
      setRow('webgpu', 'WebGPU adapter + shader-f16', 'warn', 'requestAdapter() returned null');
      return;
    }
    const f16 = adapter.features.has('shader-f16');
    const info = adapter.info ? [adapter.info.vendor, adapter.info.architecture, adapter.info.description].filter(Boolean).join(' / ') : 'adapter ok';
    setRow('webgpu', 'WebGPU adapter + shader-f16', f16 ? 'pass' : 'warn', `${info}; shader-f16=${f16}`);
  } catch (e) {
    setRow('webgpu', 'WebGPU adapter + shader-f16', 'warn', `error: ${e instanceof Error ? e.message : String(e)}`);
  }
}

async function checkCreateImageBitmapResize() {
  try {
    const srcW = 6000;
    const srcH = 4000;
    const canvas = document.createElement('canvas');
    canvas.width = srcW;
    canvas.height = srcH;
    const ctx = canvas.getContext('2d');
    if (!ctx) throw new Error('2D canvas unavailable');
    const grad = ctx.createLinearGradient(0, 0, srcW, srcH);
    grad.addColorStop(0, '#224466');
    grad.addColorStop(0.5, '#cc8844');
    grad.addColorStop(1, '#112211');
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, srcW, srcH);

    const blob = await new Promise<Blob>((resolve, reject) => {
      canvas.toBlob((b) => (b ? resolve(b) : reject(new Error('toBlob returned null'))), 'image/jpeg', 0.85);
    });
    const t0 = performance.now();
    const bmp = await createImageBitmap(blob, { resizeWidth: 1920, resizeQuality: 'high' });
    const elapsed = performance.now() - t0;
    const outW = bmp.width;
    const outH = bmp.height;
    bmp.close();
    setRow(
      'imagebitmap',
      'createImageBitmap resizeWidth (6000 px JPEG)',
      outW === 1920 ? 'pass' : 'warn',
      `${srcW}×${srcH} (${(blob.size / 1024).toFixed(0)} KB JPEG) → ${outW}×${outH} in ${fmtMs(elapsed)}`,
    );
  } catch (e) {
    setRow('imagebitmap', 'createImageBitmap resizeWidth (6000 px JPEG)', 'fail', String(e));
  }
}

async function checkWebCodecs() {
  const VE = (window as unknown as { VideoEncoder?: { isConfigSupported(cfg: Record<string, unknown>): Promise<{ supported?: boolean }> } }).VideoEncoder;
  if (!VE || typeof VE.isConfigSupported !== 'function') {
    setRow('webcodecs', 'WebCodecs H.264 / HEVC encode', 'warn', 'VideoEncoder unavailable');
    return;
  }
  const configs: Array<[string, Record<string, unknown>]> = [
    ['H.264 1080p', { codec: 'avc1.640028', width: 1920, height: 1080, bitrate: 12_000_000, framerate: 30 }],
    ['H.264 4K', { codec: 'avc1.640033', width: 3840, height: 2160, bitrate: 35_000_000, framerate: 30 }],
    ['HEVC 1080p', { codec: 'hvc1.1.6.L120.90', width: 1920, height: 1080, bitrate: 12_000_000, framerate: 30 }],
    ['HEVC 4K', { codec: 'hvc1.1.6.L150.90', width: 3840, height: 2160, bitrate: 35_000_000, framerate: 30 }],
  ];
  const parts: string[] = [];
  let h264Ok = false;
  for (const [name, cfg] of configs) {
    try {
      const r = await VE.isConfigSupported(cfg);
      parts.push(`${name}=${Boolean(r.supported)}`);
      if (name.startsWith('H.264') && r.supported) h264Ok = true;
    } catch {
      parts.push(`${name}=err`);
    }
  }
  setRow('webcodecs', 'WebCodecs H.264 / HEVC encode', h264Ok ? 'pass' : 'warn', parts.join(', '));
}

async function checkProtocolAssets() {
  const targets: Array<{ name: string; url: string; expectMime: string }> = [
    { name: 'ort-wasm.mjs', url: ortWasmMjsUrl, expectMime: 'javascript' },
    { name: 'ort-wasm.wasm', url: ortWasmBinUrl, expectMime: 'application/wasm' },
    { name: 'ort-jspi.mjs', url: ortJspiMjsUrl, expectMime: 'javascript' },
    { name: 'ort-jspi.wasm', url: ortJspiBinUrl, expectMime: 'application/wasm' },
  ];
  const parts: string[] = [];
  let allOk = true;
  for (const t of targets) {
    try {
      const res = await fetch(new URL(t.url, document.baseURI).href);
      const ct = res.headers.get('content-type') ?? '(none)';
      await res.body?.cancel();
      const ok = res.ok && ct.toLowerCase().includes(t.expectMime);
      if (!ok) allOk = false;
      parts.push(`${t.name}: ${res.status} ${ct}`);
    } catch (e) {
      allOk = false;
      parts.push(`${t.name}: err(${e instanceof Error ? e.message : String(e)})`);
    }
  }
  setRow('protocol-ort-mime', 'Protocol ORT asset MIME types', allOk ? 'pass' : 'fail', parts.join(' | '));

  // Record the exact CSP / COEP / CORP / Content-Type headers served on a compiled worker script response.
  try {
    const res = await fetch(new URL(probeWorkerUrl, document.baseURI).href);
    const ct = res.headers.get('content-type') ?? '(none)';
    const csp = res.headers.get('content-security-policy') ?? '(none)';
    const coep = res.headers.get('cross-origin-embedder-policy') ?? '(none)';
    const corp = res.headers.get('cross-origin-resource-policy') ?? '(none)';
    await res.body?.cancel();
    setRow(
      'worker-headers',
      'Worker script response headers (CSP / COEP / MIME)',
      res.ok && ct.toLowerCase().includes('javascript') ? 'pass' : 'warn',
      `status=${res.status}, content-type=${ct}, COEP=${coep}, CORP=${corp}, CSP=${csp}`,
    );
  } catch (e) {
    setRow('worker-headers', 'Worker script response headers (CSP / COEP / MIME)', 'fail', String(e));
  }
}

async function runCoreChecks() {
  setStatus('Running core checks…');

  setRow(
    'coi',
    'crossOriginIsolated',
    self.crossOriginIsolated ? 'pass' : 'fail',
    `${self.crossOriginIsolated} (origin=${self.location.origin})`,
  );

  const memGb = (navigator as Navigator & { deviceMemory?: number }).deviceMemory;
  setRow(
    'cpu',
    'hardwareConcurrency',
    navigator.hardwareConcurrency >= 2 ? 'pass' : 'warn',
    `${navigator.hardwareConcurrency} logical cores${memGb ? `, deviceMemory≈${memGb} GB` : ''}, dpr=${window.devicePixelRatio}`,
  );

  let sharedWasmMem = false;
  try {
    const m = new WebAssembly.Memory({ initial: 1, maximum: 2, shared: true });
    sharedWasmMem = m.buffer instanceof SharedArrayBuffer;
  } catch {
    sharedWasmMem = false;
  }
  setRow(
    'wasm-threads',
    'WASM threads (SharedArrayBuffer)',
    sharedWasmMem ? 'pass' : 'fail',
    `SharedArrayBuffer=${typeof SharedArrayBuffer !== 'undefined'}, Atomics=${typeof Atomics !== 'undefined'}, shared WebAssembly.Memory=${sharedWasmMem}`,
  );

  checkWebGL2And100MpUpload();
  await checkWebGPU();
  await checkCreateImageBitmapResize();
  await checkWebCodecs();
  await checkProtocolAssets();

  const hasPicker = typeof window.showDirectoryPicker === 'function';
  setRow('dir-picker', 'showDirectoryPicker', hasPicker ? 'pass' : 'warn', String(hasPicker));

  if (hasTauri()) {
    try {
      const info = await tauriInvoke<{ os: string; arch: string; exeSizeBytes: number }>('probe_host_info');
      setRow(
        'host-info',
        'Tauri host & exe size',
        'pass',
        `os=${info.os}, arch=${info.arch}, exe=${fmtMb(info.exeSizeBytes)}`,
      );
    } catch (e) {
      setRow('host-info', 'Tauri host & exe size', 'warn', `probe feature not enabled (${String(e)})`);
    }
  } else {
    setRow('host-info', 'Tauri host & exe size', 'warn', 'Running in browser (no Tauri host)');
  }

  setStatus('Core checks done.');
}

async function runHostChecks() {
  if (!hasTauri()) {
    setRow('host-range', '200 previews: custom protocol vs IPC', 'warn', 'Tauri host required');
    setRow('host-ssd', 'Host SSD sequential read', 'warn', 'Tauri host required');
    setRow('host-shared-buf', 'WebView2 shared buffer (300 MB)', 'warn', 'Tauri host required');
    return;
  }

  setStatus('Running host I/O & shared buffer checks…');
  try {
    const fixtures = await tauriInvoke<{ previewCount: number; previewSize: number; ssdBytes: number }>('probe_prepare_fixtures');

    // (a) 200 embedded previews via rbprobe:// with Range requests.
    const isWin = navigator.userAgent.includes('Windows');
    const protoUrl = isWin ? 'http://rbprobe.localhost/previews.bin' : 'rbprobe://localhost/previews.bin';
    let protoBytes = 0;
    const tProto0 = performance.now();
    for (let i = 0; i < fixtures.previewCount; i++) {
      const start = i * fixtures.previewSize;
      const end = start + fixtures.previewSize - 1;
      const res = await fetch(protoUrl, { headers: { Range: `bytes=${start}-${end}` } });
      if (res.status !== 206) throw new Error(`rbprobe status ${res.status}`);
      const buf = await res.arrayBuffer();
      protoBytes += buf.byteLength;
    }
    const protoMs = performance.now() - tProto0;

    // (b) 200 embedded previews via Tauri IPC binary responses.
    let ipcBytes = 0;
    const tIpc0 = performance.now();
    for (let i = 0; i < fixtures.previewCount; i++) {
      const start = i * fixtures.previewSize;
      const buf = await tauriInvoke<ArrayBuffer>('probe_read_range', { start, length: fixtures.previewSize });
      ipcBytes += buf.byteLength;
    }
    const ipcMs = performance.now() - tIpc0;

    setRow(
      'host-range',
      '200 previews: custom protocol vs IPC',
      protoBytes === ipcBytes && protoBytes === fixtures.previewCount * fixtures.previewSize ? 'pass' : 'fail',
      `rbprobe Range: ${fmtMs(protoMs)} (${fmtMb(protoBytes)}), IPC binary: ${fmtMs(ipcMs)} (${fmtMb(ipcBytes)})`,
    );

    // Local SSD read throughput (target >= 100 MB/s).
    const ssd = await tauriInvoke<{ bytes: number; elapsedMs: number; mbPerSec: number }>('probe_read_throughput');
    setRow(
      'host-ssd',
      'Host SSD sequential read (64 MB)',
      ssd.mbPerSec >= 100 ? 'pass' : 'warn',
      `${ssd.mbPerSec.toFixed(0)} MB/s (${fmtMb(ssd.bytes)} in ${fmtMs(ssd.elapsedMs)})`,
    );

    // WebView2 Shared Buffer prototype: 300 MB handover (< 10 ms target) + zero-copy WebGL2 upload.
    await testSharedBuffer(300 * 1024 * 1024);

    await tauriInvoke('probe_cleanup_fixtures');
  } catch (e) {
    setRow('host-range', 'Host I/O & shared buffer', 'fail', String(e));
  }
  setStatus('Host checks done.');
}

async function testSharedBuffer(sizeBytes: number) {
  const wv = window.chrome?.webview;
  if (!wv) {
    setRow('host-shared-buf', 'WebView2 shared buffer (300 MB)', 'warn', 'chrome.webview unavailable (non-Windows or browser)');
    return;
  }

  let receivedBuf: ArrayBuffer | null = null;
  let recvTime = 0;
  let resolveRecv!: () => void;
  const recvPromise = new Promise<void>((r) => {
    resolveRecv = r;
  });

  const onShared = (ev: { getBuffer(): ArrayBuffer }) => {
    recvTime = performance.now();
    receivedBuf = ev.getBuffer();
    resolveRecv();
  };
  wv.addEventListener('sharedbufferreceived', onShared);

  try {
    const tInvoke = performance.now();
    const res = await tauriInvoke<{
      supported: boolean;
      sizeBytes: number;
      createMs: number;
      writeSampleMs: number;
      postMs: number;
      note: string;
    }>('probe_shared_buffer', { sizeBytes });

    if (!res.supported) {
      setRow('host-shared-buf', 'WebView2 shared buffer (300 MB)', 'warn', res.note);
      return;
    }

    await Promise.race([
      recvPromise,
      new Promise<void>((_r, reject) => setTimeout(() => reject(new Error('sharedbufferreceived timed out')), 5000)),
    ]);

    const buf = receivedBuf as ArrayBuffer | null;
    if (!buf || buf.byteLength !== sizeBytes) {
      throw new Error(`unexpected shared buffer length ${buf?.byteLength ?? 0} != ${sizeBytes}`);
    }

    const handoverMs = recvTime - tInvoke;
    const view = new Uint8Array(buf);
    const headOk = view[0] === 0x52 && view[1] === 0x42 && view[2] === 0x57 && view[3] === 0x30;
    const tailOk =
      view[sizeBytes - 4] === 0x30 &&
      view[sizeBytes - 3] === 0x57 &&
      view[sizeBytes - 2] === 0x42 &&
      view[sizeBytes - 1] === 0x52;

    // Upload the 256x256 RGBA16F sample tile directly from the shared ArrayBuffer into WebGL2 without copying.
    const canvas = document.createElement('canvas');
    canvas.width = 256;
    canvas.height = 256;
    const gl = canvas.getContext('webgl2');
    let glUploadMs = 0;
    let glOk = false;
    if (gl) {
      const tex = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, tex);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      const tile = new Uint16Array(buf, 8, 256 * 256 * 4);
      const tGl0 = performance.now();
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, 256, 256, 0, gl.RGBA, gl.HALF_FLOAT, tile);
      gl.finish();
      glUploadMs = performance.now() - tGl0;
      glOk = gl.getError() === gl.NO_ERROR;
      gl.deleteTexture(tex);
      gl.getExtension('WEBGL_lose_context')?.loseContext();
    }

    wv.releaseBuffer(buf);
    await tauriInvoke('probe_release_shared_buffer');

    const passed = headOk && tailOk && glOk && res.postMs < 10;
    setRow(
      'host-shared-buf',
      'WebView2 shared buffer (300 MB)',
      passed ? 'pass' : headOk && tailOk && glOk ? 'warn' : 'fail',
      `${fmtMb(sizeBytes)}: create=${fmtMs(res.createMs)}, post=${fmtMs(res.postMs)}, invoke→script=${fmtMs(handoverMs)}, WebGL2 no-JS-copy upload=${fmtMs(glUploadMs)}, sentinels=${headOk && tailOk}`,
    );
  } finally {
    wv.removeEventListener('sharedbufferreceived', onShared);
  }
}

const STAGE_TIMEOUT_MS = 60_000;

interface OrtStageEvent {
  type: 'stage' | 'log' | 'done' | 'error';
  stage?: string;
  elapsedMs?: number;
  detail?: string;
  text?: string;
  stages?: Array<{ stage: string; ms: number }>;
  totalMs?: number;
  provider?: string;
  sampleOut?: number;
  error?: string;
}

function fmtStages(stages: Array<{ stage: string; ms: number }>): string {
  return stages.map((s) => `${s.stage}=${fmtMs(s.ms)}`).join(', ');
}

async function runOrtStageProbe(mode: OrtProbeMode) {
  const rowId = `ai-denoise-${mode}`;
  const label =
    mode === 'jspi-webgpu'
      ? 'ONNX AI denoise (JSPI WebGPU, 512×512)'
      : mode === 'webgpu'
        ? 'ONNX AI denoise (non-JSPI WebGPU, 512×512)'
        : mode === 'webgpu-1t'
          ? 'ONNX AI denoise (WebGPU, 1 thread, worker, 512×512)'
          : mode === 'wasm-1t'
            ? 'ONNX AI denoise (WASM, 1 thread, 512×512)'
            : 'ONNX AI denoise (WASM threads, worker, 512×512)';

  setStatus(`Running ${label}…`);
  setRow(rowId, label, 'warn', 'starting worker…');

  const worker = new Worker(new URL('./ort.probe.worker.ts', import.meta.url), { type: 'module' });
  let lastStage = 'worker-start';
  const completed: Array<{ stage: string; ms: number }> = [];
  const logs: string[] = [];
  let timer: ReturnType<typeof setTimeout> | null = null;

  const logSuffix = () => (logs.length ? ` | events: ${logs.slice(-3).join('; ')}` : '');

  try {
    const result = await Promise.race([
      new Promise<OrtStageEvent>((resolve, reject) => {
        worker.onmessage = (ev: MessageEvent<OrtStageEvent>) => {
          const msg = ev.data;
          if (msg.type === 'log' && msg.text) {
            logs.push(msg.text);
            console.warn(`[probe:ort:${mode}] ${msg.text}`);
            setRow(rowId, label, 'warn', `at ${lastStage}${logSuffix()}`);
            return;
          }
          if (msg.type === 'stage' && msg.stage) {
            lastStage = msg.stage;
            if (msg.stages) {
              completed.length = 0;
              completed.push(...msg.stages);
            }
            const detail = msg.detail ? ` (${msg.detail})` : '';
            const donePrefix = completed.length ? `${fmtStages(completed)}; ` : '';
            setRow(rowId, label, 'warn', `${donePrefix}running ${msg.stage}${detail} at ${fmtMs(msg.elapsedMs ?? 0)}…${logSuffix()}`);
            return;
          }
          resolve(msg);
        };
        worker.onerror = (ev) => {
          const text = `worker.onerror: ${ev.message || 'unknown'} (${ev.filename}:${ev.lineno})`;
          logs.push(text);
          reject(new Error(text));
        };
        worker.onmessageerror = () => {
          const text = 'worker.onmessageerror';
          logs.push(text);
          reject(new Error(text));
        };
        worker.postMessage({ mode, baseUrl: document.baseURI });
      }),
      new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => {
          reject(new Error(`TIMEOUT after ${STAGE_TIMEOUT_MS / 1000} s at stage: ${lastStage}`));
        }, STAGE_TIMEOUT_MS);
      }),
    ]);

    if (result.type === 'done') {
      const stagesText = result.stages ? fmtStages(result.stages) : '';
      const status: Status = mode === 'wasm' || mode === 'wasm-1t' || result.provider === 'webgpu' ? 'pass' : 'warn';
      setRow(
        rowId,
        label,
        status,
        `total=${fmtMs(result.totalMs ?? 0)} (${stagesText})${logSuffix()}`,
      );
    } else {
      const stagesText = result.stages?.length ? ` [reached after ${fmtStages(result.stages)}]` : '';
      setRow(rowId, label, 'fail', `failed at ${result.stage ?? lastStage}: ${result.error ?? 'unknown'}${stagesText}${logSuffix()}`);
    }
  } catch (e) {
    const prefix = completed.length ? ` [${fmtStages(completed)}]` : '';
    setRow(rowId, label, 'fail', `${e instanceof Error ? e.message : String(e)}${prefix}${logSuffix()}`);
  } finally {
    if (timer != null) clearTimeout(timer);
    worker.terminate();
  }
}

async function runOrtOnPageProbe(provider: 'wasm' | 'webgpu') {
  const rowId = `ai-denoise-${provider}-page`;
  const label =
    provider === 'webgpu'
      ? 'ONNX AI denoise (WebGPU, on page, 512×512)'
      : 'ONNX AI denoise (WASM threads, on page, 512×512)';
  setStatus(`Running ${label}…`);

  const tStart = performance.now();
  const stages: Array<{ stage: string; ms: number }> = [];
  let currentStage = 'init';
  let timer: ReturnType<typeof setTimeout> | null = null;

  const begin = (stage: string, detail?: string) => {
    currentStage = stage;
    const elapsed = performance.now() - tStart;
    console.info(`[probe:ort:${provider}-page] -> ${stage}${detail ? ` (${detail})` : ''} at ${elapsed.toFixed(1)} ms`);
    const donePrefix = stages.length ? `${fmtStages(stages)}; ` : '';
    setRow(rowId, label, 'warn', `${donePrefix}running ${stage}${detail ? ` (${detail})` : ''} at ${fmtMs(elapsed)}…`);
  };
  const finish = (stage: string, t0: number) => {
    const ms = performance.now() - t0;
    stages.push({ stage, ms });
    console.info(`[probe:ort:${provider}-page] <- ${stage}: ${ms.toFixed(1)} ms`);
  };

  try {
    await Promise.race([
      (async () => {
        const tImp = performance.now();
        begin('ort-import', provider);
        const ort =
          provider === 'webgpu' ? await import('onnxruntime-web/webgpu') : await import('onnxruntime-web/wasm');
        const threads = Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1));
        ort.env.debug = true;
        ort.env.logLevel = 'verbose';
        ort.env.wasm.numThreads = threads;
        ort.env.wasm.proxy = false;
        finish('ort-import', tImp);

        const modelUrl = new URL(AI_DENOISE_MODEL_FILE, document.baseURI).href;
        const tFetch = performance.now();
        begin('fetch-model', AI_DENOISE_MODEL_FILE);
        const resp = await fetch(modelUrl);
        if (!resp.ok) throw new Error(`HTTP ${resp.status} fetching ${modelUrl}`);
        const modelBytes = new Uint8Array(await resp.arrayBuffer());
        finish('fetch-model', tFetch);

        const tCreate = performance.now();
        begin(`session.create(${provider}, threads=${threads})`, `${(modelBytes.byteLength / (1024 * 1024)).toFixed(1)} MB`);
        const session = await ort.InferenceSession.create(modelBytes, {
          executionProviders: [provider],
          graphOptimizationLevel: 'all',
        });
        finish(`session.create(${provider})`, tCreate);

        const input = new Float32Array(3 * AI_DENOISE_TILE * AI_DENOISE_TILE);
        input.fill(0.1);
        const tensor = new ort.Tensor('float32', input, [1, 3, AI_DENOISE_TILE, AI_DENOISE_TILE]);
        const tRun = performance.now();
        begin('session.run', `1x3x${AI_DENOISE_TILE}x${AI_DENOISE_TILE}`);
        const outputs = await session.run({ [session.inputNames[0]]: tensor });
        finish('session.run', tRun);

        const tRead = performance.now();
        begin('tensor.getData');
        const outTensor = outputs[session.outputNames[0]];
        await outTensor.getData();
        tensor.dispose();
        outTensor.dispose();
        await session.release();
        finish('tensor.getData', tRead);
      })(),
      new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => {
          reject(new Error(`TIMEOUT after ${STAGE_TIMEOUT_MS / 1000} s at stage: ${currentStage}`));
        }, STAGE_TIMEOUT_MS);
      }),
    ]);

    setRow(rowId, label, 'pass', `total=${fmtMs(performance.now() - tStart)} (${fmtStages(stages)})`);
  } catch (e) {
    const prefix = stages.length ? ` [${fmtStages(stages)}]` : '';
    setRow(rowId, label, 'fail', `${e instanceof Error ? e.message : String(e)}${prefix}`);
  } finally {
    if (timer != null) clearTimeout(timer);
  }
}

async function runMediaPipeSkinProbe() {
  const rowId = 'mediapipe-skin';
  const label = 'MediaPipe skin worker';
  setStatus('Running MediaPipe skin worker…');

  let stage = 'worker-start';
  const tStart = performance.now();
  const mark = (next: string) => {
    stage = next;
    const elapsed = performance.now() - tStart;
    console.info(`[probe:skin] -> ${next} at ${elapsed.toFixed(1)} ms`);
    setRow(rowId, label, 'warn', `running ${next} at ${fmtMs(elapsed)}…`);
  };

  let timer: ReturnType<typeof setTimeout> | null = null;
  try {
    mark('prepare-preview');
    const w = 512;
    const h = 384;
    const pixels = new Uint16Array(w * h * 3);
    pixels.fill(0x3200);
    const preview: PreviewImage = { width: w, height: h, fullWidth: w * 4, fullHeight: h * 4, pixels };
    const cspBefore = cspViolations.length;

    mark('worker-init-and-segment');
    const mask = await Promise.race([
      segmentSkin(preview, w * 4, h * 4),
      new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => {
          reject(new Error(`TIMEOUT after ${STAGE_TIMEOUT_MS / 1000} s at stage: ${stage}`));
        }, STAGE_TIMEOUT_MS);
      }),
    ]);

    const elapsed = performance.now() - tStart;
    const cspDelta = cspViolations.length - cspBefore;
    setRow(
      rowId,
      label,
      cspDelta === 0 ? 'pass' : 'warn',
      `${mask.width}×${mask.height} mask in ${fmtMs(elapsed)}, pageCspViolations=${cspDelta}`,
    );
  } catch (e) {
    const elapsed = performance.now() - tStart;
    const msg = e instanceof Error ? e.message : String(e);
    console.warn(`[probe:skin] failed at ${stage} (${elapsed.toFixed(1)} ms):`, e);
    setRow(rowId, label, 'fail', `failed at ${stage} (${fmtMs(elapsed)}): ${msg}`);
  } finally {
    if (timer != null) clearTimeout(timer);
  }
}

async function runAiAndSkinChecks() {
  await runOrtStageProbe('jspi-webgpu');
  // Always run MediaPipe skin even if AI denoise failed or timed out.
  await runMediaPipeSkinProbe();
  setStatus('AI & MediaPipe checks done.');
}

async function runRawBenchmarks(files: FileList) {
  if (!files.length) return;
  setStatus(`Benchmarking ${files.length} file(s)…`);

  try {
    const status = await rawWorker().ready;
    setRow('wasm-decoder', 'WASM decoder loaded', 'pass', `dngSdk=${status.dngSdk}, threads=${status.threads}`);
  } catch (e) {
    setRow('wasm-decoder', 'WASM decoder loaded', 'fail', `Missing web/public/wasm? ${String(e)}`);
    setStatus('WASM decoder failed to load.');
    return;
  }

  let peakHeap = 0;
  const sampleHeap = () => {
    const pm = (performance as Performance & { memory?: { usedJSHeapSize: number } }).memory;
    if (pm) peakHeap = Math.max(peakHeap, pm.usedJSHeapSize);
  };

  let firstFile: File | null = null;
  for (const file of Array.from(files)) {
    if (!firstFile) firstFile = file;
    // Full decode
    try {
      const tFull0 = performance.now();
      const img = await RawImage.open(file, 0, false);
      const fullMs = performance.now() - tFull0;
      const dims = `${img.width}×${img.height}`;
      sampleHeap();
      img.close();

      // Draft decode
      const tDraft0 = performance.now();
      const draft = await RawImage.open(file, 0, true);
      const draftMs = performance.now() - tDraft0;
      sampleHeap();
      draft.close();

      setRow(
        `raw-${file.name}`,
        `RAW decode: ${file.name}`,
        'pass',
        `${dims} (${fmtMb(file.size)}): full=${fmtMs(fullMs)}, draft=${fmtMs(draftMs)}`,
      );
    } catch (e) {
      setRow(`raw-${file.name}`, `RAW decode: ${file.name}`, 'fail', String(e));
    }
  }

  if (peakHeap > 0) {
    setRow(
      'wasm-mem',
      'Main-thread JS heap (WASM worker memory not measured)',
      'warn',
      `usedJSHeapSize=${fmtMb(peakHeap)} (decoder WebAssembly.Memory lives in decoder.worker.ts and is not counted here)`,
    );
  } else {
    setRow(
      'wasm-mem',
      'WASM worker memory',
      'warn',
      'Not measured (decoder WebAssembly.Memory lives in decoder.worker.ts; Phase N moves decoding to native DLLs)',
    );
  }

  // Pro open-to-first-render + 24 MP JPEG export on the first picked file.
  if (firstFile) {
    try {
      const canvas = document.createElement('canvas');
      canvas.width = 1280;
      canvas.height = 800;
      const renderer = new DevelopRenderer(canvas);
      const t0 = performance.now();
      const img = await RawImage.open(firstFile, 0, false);
      const preview = await img.createPreview(PREVIEW_MAX_DIMENSION);
      const defaults = asShotDefaults(img);
      const lens = new LensTransform(img.lens, defaults);
      const sp = ShaderParams.from(defaults, defaults, null, lens, null, null, null);
      renderer.setImage(preview);
      renderer.params = sp;
      renderer.setViewSize(1280, 800);
      await new Promise<void>((r) => requestAnimationFrame(() => requestAnimationFrame(() => r())));
      const firstRenderMs = performance.now() - t0;
      setRow('pro-first-render', `Pro open→first render (${firstFile.name})`, 'pass', fmtMs(firstRenderMs));

      const exportSettings: ExportSettings = { ...DEFAULT_EXPORT, format: 'jpeg', jpegQuality: 92, maxLongSide: 6000 };
      const tExp0 = performance.now();
      const blob = await exportImage(img, sp, exportSettings, () => {}, blobImage);
      const expMs = performance.now() - tExp0;
      setRow(
        'export-jpeg',
        `JPEG export ≤6000 px (${firstFile.name})`,
        'pass',
        `${fmtMs(expMs)} (${fmtMb(blob.size)})`,
      );
      img.close();
      renderer.release();
    } catch (e) {
      setRow('pro-first-render', 'Pro first render / export', 'fail', String(e));
    }
  }

  // Auto analysis of up to 10 picked photos.
  const batch = Array.from(files).slice(0, 10);
  if (batch.length > 0) {
    try {
      const t0 = performance.now();
      for (const f of batch) {
        await analyzeFile(f, f.name);
      }
      const totalMs = performance.now() - t0;
      setRow(
        'auto-batch',
        `Auto analysis (${batch.length} photo${batch.length === 1 ? '' : 's'})`,
        'pass',
        `${fmtMs(totalMs)} total (${fmtMs(totalMs / batch.length)} / photo)`,
      );
    } catch (e) {
      setRow('auto-batch', `Auto analysis (${batch.length})`, 'fail', String(e));
    }
  }

  setStatus('RAW benchmarks done.');
}

document.getElementById('btn-core')!.addEventListener('click', () => void runCoreChecks());
document.getElementById('btn-ai')!.addEventListener('click', () => void runAiAndSkinChecks());
document.getElementById('btn-ai-webgpu')!.addEventListener('click', async () => {
  await runOrtStageProbe('webgpu');
  setStatus('Non-JSPI WebGPU check done.');
});
document.getElementById('btn-ai-webgpu-1t')!.addEventListener('click', async () => {
  await runOrtStageProbe('webgpu-1t');
  setStatus('WebGPU 1-thread (worker) ORT check done.');
});
document.getElementById('btn-ai-webgpu-page')!.addEventListener('click', async () => {
  await runOrtOnPageProbe('webgpu');
  setStatus('WebGPU (on page) ORT check done.');
});
document.getElementById('btn-ai-wasm')!.addEventListener('click', async () => {
  await runOrtStageProbe('wasm');
  setStatus('WASM-only (worker) ORT check done.');
});
document.getElementById('btn-ai-wasm-1t')!.addEventListener('click', async () => {
  await runOrtStageProbe('wasm-1t');
  setStatus('WASM 1-thread ORT check done.');
});
document.getElementById('btn-ai-wasm-page')!.addEventListener('click', async () => {
  await runOrtOnPageProbe('wasm');
  setStatus('WASM threads (on page) ORT check done.');
});
document.getElementById('btn-host')!.addEventListener('click', () => void runHostChecks());
document.getElementById('file-raws')!.addEventListener('change', (ev) => {
  const input = ev.target as HTMLInputElement;
  if (input.files) void runRawBenchmarks(input.files);
});
document.getElementById('btn-copy')!.addEventListener('click', async () => {
  const text = mdOutEl.textContent ?? '';
  try {
    await navigator.clipboard.writeText(text);
    setStatus('Copied Markdown to clipboard.');
  } catch {
    setStatus('Select and copy from the Markdown box below.');
  }
});

// Auto-run core checks (and host checks when in Tauri) on load.
(async () => {
  await runCoreChecks();
  if (hasTauri()) await runHostChecks();
  if (new URLSearchParams(location.search).get('full') === '1') {
    await runAiAndSkinChecks();
  }
  window.__PROBE_DONE__ = true;
})();
