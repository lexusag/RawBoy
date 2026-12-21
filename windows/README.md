# RawBoy Desktop for Windows

Tauri 2 shell around RawBoy Web. Currently the Phase 0 spike (W0.1): loads `web/dist` from bundled assets with
cross-origin isolation (`COOP: same-origin`, `COEP: require-corp`) and a strict CSP.

## Prerequisites (Windows 11)

- Node.js 22+
- Rust (stable, 1.77.2+) with the MSVC toolchain (`x86_64-pc-windows-msvc` or `aarch64-pc-windows-msvc`)
- Visual Studio Build Tools (Desktop development with C++)
- WebView2 Runtime (preinstalled on Windows 11)
- Optional: Tauri CLI (`cargo install tauri-cli --version "^2"`) for `cargo tauri dev`

## Build and run

1. Build the web frontend (from the repository root):

   ```sh
   cd web
   npm ci
   npm run build
   ```

   To include the WebAssembly decoder (`public/wasm/`), run `npm run wasm` first (see `web/README.md`).

2. Build the Tauri host against `web/dist`:

   ```sh
   cd windows/src-tauri
   cargo build --features custom-protocol
   ```

   Run the built binary (`windows/src-tauri/target/debug/rawboy-desktop.exe`). In debug builds it prints the
   webview's `crossOriginIsolated` state to stderr and the DevTools console on load:

   ```text
   [rawboy-desktop] startup: origin=http://tauri.localhost crossOriginIsolated=true
   ```

3. For live reload during frontend development:

   ```sh
   # Terminal 1
   cd web && npm run dev

   # Terminal 2
   cd windows/src-tauri && cargo tauri dev
   ```

## Checks

```sh
cd windows/src-tauri
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
```

## Capability probe (W0.2, debug-only)

The Phase 0 capability probe lives in `windows/probe/` and is never included in shipping builds. It tests WebGL2,
WebGPU, WASM threads, ONNX AI denoise, MediaPipe skin segmentation, WebCodecs, raw decode/export timings,
`rbprobe://` `Range` vs IPC binary reads, local SSD throughput, and the WebView2 300 MB shared-buffer prototype.

Build `web` at least once first (`cd web && npm ci && npm run build`, plus `npm run wasm` for RAW decode benchmarks)
so Vite's `copyModels()` populates `web/public/models/` and `web/public/mediapipe/`.

1. Run in **desktop Chrome**:

   ```sh
   cd web
   npx vite --config ../windows/probe/vite.config.ts
   ```

   Open `http://localhost:5174/` in Chrome, run the checks, and copy the Markdown table into `windows/probe/RESULTS.md`.

2. Run in **Tauri WebView2** (dev server):

   ```sh
   # Terminal 1
   cd web && npx vite --config ../windows/probe/vite.config.ts

   # Terminal 2
   cd windows/src-tauri
   cargo tauri dev --features probe --config ../probe/tauri.probe.conf.json
   ```

   Or build a standalone debug probe binary against `windows/probe/dist`:

   ```sh
   cd web && npx vite build --config ../windows/probe/vite.config.ts
   cd ../windows/src-tauri
   cargo build --features "custom-protocol,probe"
   ```

