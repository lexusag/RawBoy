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
