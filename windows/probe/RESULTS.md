# Phase 0 capability probe results (W0.2)

Numbers for the Phase 0 go/no-go decision (W0.3). Run the probe in both **Tauri WebView2** and **desktop Chrome** on
the same Windows 11 machine (see `windows/README.md` › Capability probe).

## Machines

| Column | Machine / OS | Windows build | WebView2 / Chrome | GPU | `rawboy-desktop.exe` size |
|---|---|---|---|---|---|
| **CI x64** | GitHub `windows-latest` (x64, pass/fail only) | _pending CI_ | _pending CI_ | WARP / SwiftShader | _pending CI_ |
| **PC WebView2** (👤) | _owner to fill_ | _owner to fill_ | _owner to fill_ | _owner to fill_ | _owner to fill_ |
| **PC Chrome** (👤) | _same machine_ | _same machine_ | _owner to fill_ | _same machine_ | n/a |

## Must-haves (W0.3 go/no-go)

Any failure here triggers the Electron fallback (plan § A2).

| Check | Target | CI x64 (WebView2) | PC WebView2 (👤) | PC Chrome (👤) |
|---|---|---|---|---|
| `crossOriginIsolated` | `true` | _pending_ | _pending_ | _pending_ |
| WebGL2 `EXT_color_buffer_float` + `OES_texture_float_linear` | both `true` | _pending_ | _pending_ | _pending_ |
| WebGL2 100 MP half-float upload (`RGBA16F`) | `GL_NO_ERROR` | _pending_ | _pending_ | _pending_ |
| WebView2 300 MB shared buffer handover (`CreateSharedBuffer` + `PostSharedBufferToScript`) | post < 10 ms (record `create`, `post`, `invoke→script`), no-JS-copy WebGL2 upload ok | _pending_ | _pending_ | n/a |
| Host SSD sequential read (64 MB) | ≥ 100 MB/s | _pending_ | _pending_ | n/a |

## Capabilities & nice-to-haves

| Check | CI x64 (WebView2) | PC WebView2 (👤) | PC Chrome (👤) |
|---|---|---|---|
| `navigator.hardwareConcurrency` | _pending_ | _pending_ | _pending_ |
| WASM threads (`SharedArrayBuffer`, `Atomics`, shared `WebAssembly.Memory`) | _pending_ | _pending_ | _pending_ |
| WebGPU adapter + `shader-f16` | _pending_ | _pending_ | _pending_ |
| ONNX Runtime Web AI denoise (1 tile, 512×512) | _pending_ | **PASS (RTX 3080 Ti, Edg/159):** WebGPU 1t in worker: create **579 ms**, run **198 ms**, total **1.14 s**; WebGPU on page: create 1007 ms, run 322 ms, total 1.71 s; WASM 4t on page: run 0.52 s; WASM 1t in worker: run 2.0 s; 4t in worker hangs in `session.create` | _pending_ |
| MediaPipe skin worker (`skin.worker.ts`) | _pending_ | **PASS (1.4 s)** — worker response has no CSP header from `tauri.localhost` | _pending_ |
| `createImageBitmap` with `resizeWidth: 1920` (6000×4000 JPEG) | _pending_ | _pending_ | _pending_ |
| WebCodecs H.264 / HEVC encode (`isConfigSupported`) | _pending_ | _pending_ | _pending_ |
| `showDirectoryPicker` presence | _pending_ | _pending_ | _pending_ |

## Benchmarks

Note: the CI-built `rawboy-probe.exe` does not include `web/public/wasm/` (the Windows CI job does not run
`npm run wasm`), so the RAW decode / export / Auto rows below are not measured in the CI exe and require a local
`npm run wasm` build.

| Benchmark | CI x64 (WebView2) | PC WebView2 (👤) | PC Chrome (👤) |
|---|---|---|---|
| 200 × 64 KB previews via `rbprobe://` (`Range` 206) | _pending_ | _pending_ | n/a |
| 200 × 64 KB previews via Tauri IPC binary | _pending_ | _pending_ | n/a |
| WASM max memory (largest `.raw` file) | n/a | _not measured (worker heap; Phase N moves decoding native)_ | _not measured_ |
| GFX RAF: full decode / draft decode | n/a | _not measured in CI exe (needs local `npm run wasm`)_ | _pending_ |
| A7 III ARW: full decode / draft decode | n/a | _not measured in CI exe (needs local `npm run wasm`)_ | _pending_ |
| Pixel DNG: full decode / draft decode | n/a | _not measured in CI exe (needs local `npm run wasm`)_ | _pending_ |
| Pro open → first render | n/a | _not measured in CI exe (needs local `npm run wasm`)_ | _pending_ |
| 24 MP JPEG export (jpegli 4:4:4) | n/a | _not measured in CI exe (needs local `npm run wasm`)_ | _pending_ |
| Auto analysis (10 photos) | n/a | _not measured in CI exe (needs local `npm run wasm`)_ | _pending_ |

## Findings for Phase 3 & W0.3

- **ORT nested pthread workers in WebView2 (carry to Phase 3):** ORT with `numThreads > 1` in a dedicated worker hangs
  in WebView2 (Edg/159) during `InferenceSession.create`; on the page or with `numThreads = 1` it works. Protocol MIME
  types (`text/javascript`, `application/wasm`) are correct.
  - **Measured on RTX 3080 Ti (WebView2 Edg/159):**
    - WebGPU, on the page (`onnxruntime-web/webgpu`, `proxy = false`): create 1007 ms, run 322 ms, total 1.71 s.
    - **WebGPU, 1 thread, in a worker** (`onnxruntime-web/jspi`, `numThreads = 1`): create **579 ms**, run **198 ms**, total **1.14 s** (fastest row measured, off the main thread).
  - **Conclusion for Phase 3:** keep `AiDenoiser` in its worker and set `ort.env.wasm.numThreads = 1` there under Tauri
    so WebGPU runs off the main thread without nested pthread workers, until WN.6 replaces it with native DirectML (done: `windows/crates/rawboy-ai`).
- **CSP & app console check (from W0.1 review):**
  - Note: the probe page's `securitypolicyviolation` listener observes the main document only; violations raised inside
    workers do not bubble to `document` and are reported via worker errors / DevTools console.
  - [ ] Probe page CSP violations (main document): _pending_
  - [x] `skin.worker.ts` (`(0, eval)` shim): passes in the Tauri exe (1.4 s) because `tauri.localhost` serves worker
    scripts without a `Content-Security-Policy` header; blocked in strict-CSP Chromium (`'unsafe-eval'`). Fix planned
    for Phase 3 (load MediaPipe's glue as a classic worker script or module shim instead of loosening `script-src`).
  - [ ] Main app (`web/dist`) DevTools pass across Pro, Auto, Browser and Packer (checking Tauri's CSP hashes vs `'unsafe-inline'` styles): _pending_

## W0.3 Go / no-go verdict

**Go: Tauri 2 with WebView2** (reviewer: Claude, 2026-12-21; signed off by the owner on 2026-12-22). It rests on the owner's
probe runs on one PC: RTX 3080 Ti, 20 cores, WebView2 Edg/159. No must-have was reported failing, so the Electron fallback
isn't needed.

- The 300 MB shared buffer reached script in 7.4 ms (target < 10 ms).
- The host read the 64 MB file at 6.3-6.6 GB/s (target >= 100 MB/s).
- WebGPU AI denoise and MediaPipe skin work, with the ONNX Runtime limit described above.
- The owner reported the remaining checks as passing; their single values weren't copied into the tables above.

Not measured, and not blocking: Chrome on the same PC, raw decode and export through WebAssembly (Phase N replaces them),
and the DevTools pass over the whole app.
