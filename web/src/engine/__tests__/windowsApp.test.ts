import { afterEach, describe, expect, it, vi } from 'vitest';
import { assetExists, onnxThreads } from '../util/windowsApp';

afterEach(() => vi.unstubAllGlobals());

const host = (hostname: string) => vi.stubGlobal('self', { location: { hostname } });
const answer = (status: number, headers: Record<string, string>) => vi.stubGlobal('fetch', async () => new Response(null, { status, headers }));

describe('windowsApp', () => {
  it('takes the start page Tauri sends for a missing file as missing', async () => {
    host('tauri.localhost');
    answer(200, { 'content-type': 'text/javascript', 'content-security-policy': "default-src 'self'" });
    expect(await assetExists('wasm/rawboy-full.mjs')).toBe(false);
    // Tauri doesn't know .onnx and calls it HTML.
    answer(200, { 'content-type': 'text/html' });
    expect(await assetExists('models/rawnind_linear_fp16.onnx')).toBe(true);
  });

  it('goes by the status on a website, which may send a CSP with every file', async () => {
    host('rawboy.app');
    answer(404, {});
    expect(await assetExists('models/face_parsing.onnx')).toBe(false);
    answer(200, { 'content-security-policy': "default-src 'self'" });
    expect(await assetExists('models/face_parsing.onnx')).toBe(true);
  });

  it('runs ONNX Runtime on one thread in the Windows app only', () => {
    vi.stubGlobal('navigator', { hardwareConcurrency: 20 });
    host('tauri.localhost');
    expect(onnxThreads()).toBe(1);
    host('rawboy.app');
    expect(onnxThreads()).toBe(4);
  });
});
