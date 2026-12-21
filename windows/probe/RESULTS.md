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
| ONNX Runtime Web AI denoise (1 tile, 512×512) | _pending_ | _pending_ | _pending_ |
| MediaPipe skin worker (`skin.worker.ts`) | _pending_ | _pending_ | _pending_ |
| `createImageBitmap` with `resizeWidth: 1920` (6000×4000 JPEG) | _pending_ | _pending_ | _pending_ |
| WebCodecs H.264 / HEVC encode (`isConfigSupported`) | _pending_ | _pending_ | _pending_ |
| `showDirectoryPicker` presence | _pending_ | _pending_ | _pending_ |

## Benchmarks

| Benchmark | CI x64 (WebView2) | PC WebView2 (👤) | PC Chrome (👤) |
|---|---|---|---|
| 200 × 64 KB previews via `rbprobe://` (`Range` 206) | _pending_ | _pending_ | n/a |
| 200 × 64 KB previews via Tauri IPC binary | _pending_ | _pending_ | n/a |
| WASM max memory (largest `.raw` file) | n/a | _not measured (worker heap; Phase N moves decoding native)_ | _not measured_ |
| GFX RAF: full decode / draft decode | n/a | _pending_ | _pending_ |
| A7 III ARW: full decode / draft decode | n/a | _pending_ | _pending_ |
| Pixel DNG: full decode / draft decode | n/a | _pending_ | _pending_ |
| Pro open → first render | n/a | _pending_ | _pending_ |
| 24 MP JPEG export (jpegli 4:4:4) | n/a | _pending_ | _pending_ |
| Auto analysis (10 photos) | n/a | _pending_ | _pending_ |

## CSP & app console check (from W0.1 review)

Note: the probe page's `securitypolicyviolation` listener observes the main document only; violations raised inside
workers do not bubble to `document` and are reported via worker errors / DevTools console.

- [ ] Probe page CSP violations (main document): _pending_
- [x] `skin.worker.ts` (`(0, eval)` shim) under Tauri CSP: **W0.3 finding** — blocked immediately by CSP (`'unsafe-eval'` disallowed inside `skin.worker.ts` when evaluating MediaPipe's glue). Fix planned for Phase 3 (load MediaPipe's glue as a classic worker script or module shim instead of loosening `script-src`).
- [ ] Main app (`web/dist`) DevTools pass across Pro, Auto, Browser and Packer (checking Tauri's CSP hashes vs `'unsafe-inline'` styles): _pending_

## W0.3 Go / no-go verdict

_To be completed by the reviewer (Opus) once real-machine measurements are filled in._
