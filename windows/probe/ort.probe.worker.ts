/// <reference lib="webworker" />
// Isolated probe worker for ONNX Runtime Web (W0.2): reports each stage with timings so a WebView2 hang
// pinpoints the exact call (ORT import, model fetch, InferenceSession.create, run, getData) and can be terminated.
import { AI_DENOISE_MODEL_FILE, AI_DENOISE_TILE } from '../../web/src/engine/retouch/AiDenoiser';

export type OrtProbeMode = 'jspi-webgpu' | 'webgpu' | 'webgpu-1t' | 'wasm' | 'wasm-1t';

interface ProbeReq {
  mode: OrtProbeMode;
  baseUrl: string;
}

type StageMsg =
  | { type: 'stage'; stage: string; elapsedMs: number; detail?: string; stages: Array<{ stage: string; ms: number }> }
  | { type: 'log'; text: string }
  | { type: 'done'; stages: Array<{ stage: string; ms: number }>; totalMs: number; provider: string; sampleOut: number }
  | { type: 'error'; stage: string; error: string; stages: Array<{ stage: string; ms: number }> };

const emit = (msg: StageMsg) => self.postMessage(msg);

self.addEventListener('error', (ev) => {
  emit({ type: 'log', text: `worker error: ${ev.message || String(ev.error || 'unknown')} (${ev.filename}:${ev.lineno})` });
});

self.addEventListener('unhandledrejection', (ev) => {
  emit({ type: 'log', text: `worker unhandledrejection: ${ev.reason instanceof Error ? ev.reason.message : String(ev.reason)}` });
});

self.addEventListener('messageerror', () => {
  emit({ type: 'log', text: 'worker messageerror' });
});

self.onmessage = async (ev: MessageEvent<ProbeReq>) => {
  const { mode, baseUrl } = ev.data;
  const tStart = performance.now();
  const stages: Array<{ stage: string; ms: number }> = [];
  let currentStage = 'init';

  const begin = (stage: string, detail?: string) => {
    currentStage = stage;
    const elapsedMs = performance.now() - tStart;
    console.info(`[probe:ort:${mode}] -> ${stage}${detail ? ` (${detail})` : ''} at ${elapsedMs.toFixed(1)} ms`);
    emit({ type: 'stage', stage, elapsedMs, detail, stages: [...stages] });
  };
  const finish = (stage: string, t0: number) => {
    const ms = performance.now() - t0;
    stages.push({ stage, ms });
    console.info(`[probe:ort:${mode}] <- ${stage}: ${ms.toFixed(1)} ms`);
  };

  try {
    // 1. Import the selected ONNX Runtime Web bundle.
    const tImp = performance.now();
    begin('ort-import', mode);
    const ort =
      mode === 'jspi-webgpu' || mode === 'webgpu-1t'
        ? await import('onnxruntime-web/jspi')
        : mode === 'webgpu'
          ? await import('onnxruntime-web/webgpu')
          : await import('onnxruntime-web/wasm');
    const threads =
      mode === 'wasm-1t' || mode === 'webgpu-1t'
        ? 1
        : Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1));
    ort.env.debug = true;
    ort.env.logLevel = 'verbose';
    ort.env.wasm.numThreads = threads;
    ort.env.wasm.proxy = false;
    finish('ort-import', tImp);

    // 2. Fetch model bytes explicitly so network/protocol time is separate from session compilation.
    const modelUrl = new URL(AI_DENOISE_MODEL_FILE, baseUrl).href;
    const tFetch = performance.now();
    begin('fetch-model', AI_DENOISE_MODEL_FILE);
    const resp = await fetch(modelUrl);
    if (!resp.ok) throw new Error(`HTTP ${resp.status} fetching ${modelUrl}`);
    const modelBytes = new Uint8Array(await resp.arrayBuffer());
    finish('fetch-model', tFetch);

    // 3. Create InferenceSession with the requested execution provider.
    const provider = mode === 'wasm' || mode === 'wasm-1t' ? 'wasm' : 'webgpu';
    const tCreate = performance.now();
    begin(`session.create(${provider}, threads=${threads})`, `${(modelBytes.byteLength / (1024 * 1024)).toFixed(1)} MB`);
    const session = await ort.InferenceSession.create(modelBytes, {
      executionProviders: [provider],
      graphOptimizationLevel: 'all',
    });
    finish(`session.create(${provider})`, tCreate);

    // 4. Run one 512x512 tile.
    const input = new Float32Array(3 * AI_DENOISE_TILE * AI_DENOISE_TILE);
    input.fill(0.1);
    const tensor = new ort.Tensor('float32', input, [1, 3, AI_DENOISE_TILE, AI_DENOISE_TILE]);
    const inputName = session.inputNames[0];
    const outputName = session.outputNames[0];

    const tRun = performance.now();
    begin('session.run', `1x3x${AI_DENOISE_TILE}x${AI_DENOISE_TILE}`);
    const outputs = await session.run({ [inputName]: tensor });
    finish('session.run', tRun);

    // 5. Read back output tensor.
    const tRead = performance.now();
    begin('tensor.getData');
    const outTensor = outputs[outputName];
    const data = (await outTensor.getData()) as Float32Array;
    const sampleOut = data[0] ?? 0;
    tensor.dispose();
    outTensor.dispose();
    await session.release();
    finish('tensor.getData', tRead);

    emit({ type: 'done', stages, totalMs: performance.now() - tStart, provider, sampleOut });
  } catch (e) {
    emit({
      type: 'error',
      stage: currentStage,
      error: e instanceof Error ? e.message : String(e),
      stages,
    });
  }
};
