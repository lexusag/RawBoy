# RawBoy Desktop for Windows

How it is built. For installing and using it see [RawBoy Desktop for Windows](../docs/windows.md), for releases
[docs/windows-release.md](../docs/windows-release.md), for the decisions behind it [docs/windows-port.md](../docs/windows-port.md).

A Tauri 2 shell around RawBoy Web's code, with the C++ engine as DLLs. Loads `web/dist`'s `desktop.html` from bundled assets with
cross-origin isolation (`COOP: same-origin`, `COEP: require-corp`) and a strict CSP.

## Prerequisites (Windows 11)

- Node.js 22+
- Rust (stable, 1.90+) with the MSVC toolchain (`x86_64-pc-windows-msvc` or `aarch64-pc-windows-msvc`)
- Visual Studio Build Tools (Desktop development with C++)
- WebView2 Runtime (preinstalled on Windows 11)
- Optional: Tauri CLI (`cargo install tauri-cli --version "^2"`) for `cargo tauri dev`

## Build and run

1. Build the web frontend (from the repository root):

   ```sh
   cd web
   npm ci
   npm run build:desktop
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

Without the engine's DLLs beside the exe (below) the app decodes with WebAssembly.

## Installers

Every release builds and attaches them for x64 and ARM64 (`.github/workflows/windows-installer.yml`). For a branch that isn't merged yet, run
**Windows test installer** in Actions; pull requests don't build any.

## The command line

```text
rawboy-desktop.exe [photo or folder] [--open photo] [--browse folder] [--auto photos and folders [--import-as looks|film|plain]]
```

As on the Mac; the installer registers `--link` for `rawboy-desktop://` links. A second start hands its arguments to the running app. Files and everything around the page come from RawBoy
Viewer's crates `rawboy-host` and `rawboy-shell`, pinned in `src-tauri/Cargo.toml` to the release `web/viewer-source.sh` pins:
change both together.

## Checks

```sh
cd windows/src-tauri
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
# On Windows, with the app built and the engine's DLLs beside it: opens a photo, starts it again with a folder, closes it.
# SMOKE_PHOTOS=<folder of raws, JPEGs, TIFFs or JPEG XLs>: compares the native engine with WebAssembly on them.
node ../tools/smoke.mjs target/debug/rawboy-desktop.exe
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

## Native engine DLLs (WN.1)

`windows/native/CMakeLists.txt` builds the shared C++ engine as two DLLs using `clang-cl` (`-O3`, x64 baseline
SSE4.2 with AVX2 runtime-dispatched only inside Highway, uncapped logical core threads via `RAWBOY_MAX_THREADS=0`,
exporting only `rb_*`, with the Visual C++ runtime inside: a new Windows has none):

- `rawboy_native.dll` — LibRaw 0.21.3 (unmodified), display sources, lens opcodes, noise, blemish/heal, and (when
  `third_party/dng_sdk` is present) Adobe DNG SDK (`qWinOS=1`) + libjxl + Packer.
- `rawboy_jpeg.dll` — jpegli (separate DLL because libjxl and jpegli bundle different Highway versions) + band ops.

Build from a Visual Studio Developer Prompt (`vcvarsall.bat amd64` for x64, `vcvarsall.bat amd64_arm64` for ARM64)
with LLVM (`clang-cl`) and Ninja on `PATH`:

```sh
# Optional: fetch Adobe DNG SDK 1.7.1
bash tools/ci/fetch-dng-sdk.sh

# x64
cmake -S windows/native -B windows/native/build/x64 -G Ninja \
  -DCMAKE_C_COMPILER=clang-cl -DCMAKE_CXX_COMPILER=clang-cl -DCMAKE_BUILD_TYPE=Release
cmake --build windows/native/build/x64

# Verify exports and bit-identical fixture hashes
python windows/native/check_exports.py windows/native/build/x64/rawboy_native.dll windows/native/build/x64/rawboy_jpeg.dll
python windows/native/harness/check_hashes.py windows/native/build/x64/rawboy_harness.exe

# Run on real sample raws (prints per-file dims, decoder, SHA-256, decode ms, peak working set)
windows/native/build/x64/rawboy_harness.exe /path/to/.raw
```

To generate **reference hashes on macOS** for the same sample folder and compare bit-for-bit against Windows:

```sh
bash tools/ci/fetch-dng-sdk.sh
cmake -S windows/native -B windows/native/build/mac -DCMAKE_BUILD_TYPE=Release
cmake --build windows/native/build/mac
windows/native/build/mac/rawboy_harness /path/to/.raw
```

Recommended sample coverage for manual verification (exercising paths beyond the synthetic CI fixtures):
- Fujifilm RAF (X-Trans, compressed)
- Canon CR3
- Sony ARW
- JPEG XL DNG (e.g. `.raw/DSC0227*-compressed.dng`)
- Apple iPhone ProRAW DNG

### Rust binding (WN.2)

`windows/crates/rawboy-native` wraps the two DLLs for the host: bindings generated from `ios/native/rawboy_native.h` and
`rawboy_jpeg.h` at build time (needs libclang: set `LIBCLANG_PATH` to LLVM's `bin`), the DLLs loaded at run time, and safe
types on top (`Engine`, `RawImage`, `JpegWriter`, `Engine::pack_to_file`). Its calls block: run them on a blocking pool.
It never overwrites a file; to replace one, write beside it and rename. The app uses it in
`src-tauri/src/photos.rs` (Help shows "native" after the decoder's name when it does), and needs libclang to build because of it.

```sh
cd windows/crates/rawboy-native
cargo test                                                                    # without the DLLs
RAWBOY_NATIVE_DIR=../../native/build/x64 cargo test -- --include-ignored      # against the built DLLs
```

### Neural networks (WN.6)

`windows/crates/rawboy-ai` runs AI denoise and the depth estimate in ONNX Runtime: on the graphics card with DirectML, else on the
processor. The app looks for its DLLs beside itself, as for the engine's; without them the page runs the networks.

```sh
python windows/native/fetch_ai_runtime.py x64 windows/native/build/x64        # ONNX Runtime, DirectML, Visual C++ libraries
cd windows/crates/rawboy-ai
cargo test                                                                    # without them
RAWBOY_AI_DIR=../../native/build/x64 cargo test --release --features warp -- --include-ignored --nocapture
```
