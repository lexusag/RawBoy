# RawBoy Desktop and RawBoy Viewer on Windows: the plan

Written 2026-12-21 (native engine made part of the core the same day, at the owner's request) against RawBoy `main` at fb9737f and RawBoy Viewer `main` at 0d1386e. Phase 0 exists to prove
the stack before anything else is built.

**Where it stands (2026-12-23):** Phases 0 to 6 and N are done, except for signing (D4) and the acceptance pass at W6.3. The first public
versions are RawBoy 1.32.0 and RawBoy Viewer 0.7.6. Phase 7 (Video) and videos in the Viewer wait until video is finished on the Mac.

This plan is written to be carried out **one step at a time by an implementing agent, with every step reviewed by a
second agent** before it merges. Part A says what is being built and why, Part B is how each step is worked and
reviewed, Part C is the phases and steps, Part D the decisions the owner has to make.

---

## Part A: what and how

### A1. Goal

1. **RawBoy Desktop for Windows**: the Mac app's modes (Pro, Auto, Browse, Pack; Video last and optional) in one Windows
   app, reading and writing the same sidecars, presets and files as the Mac, web and phones.
2. **RawBoy Viewer for Windows**: the standalone, mouse-first viewer and culling tool (MIT), with touch and pen, and the
   same code serving as Desktop's Browse mode, as the Swift Viewer does on the Mac.

Windows 11 (23H2 and later) on **x64 and ARM64**. Windows 10 is out of support and not a target (it may work; not tested).

### A2. The stack: Tauri 2 around RawBoy Web, not a fifth engine port

RawBoy already has four engines kept in step (Kotlin, TypeScript, Swift, C++ core). A Windows-native UI (WinUI 3 / C#,
Qt / C++, or Swift on Windows) would need a fifth UI and either a fifth engine or a new binding to the C++ core, plus
Metal → Direct3D for all shaders. Instead:

- **RawBoy Web already is a desktop-class editor**: Pro, Auto, Browser, Packer, Video and Montage, on the TypeScript
  engine (file-for-file port of Kotlin), the C++ decoders compiled to WASM with pthreads, WebGL2 shaders built from the
  same `shaders/`, ONNX WebGPU for AI denoise. `docs/features.md` shows the web *ahead* of the Mac on most rows.
- **WebView2 is Chromium (Edge)**, preinstalled and kept up to date on Windows 11: WebGL2 through ANGLE on Direct3D 11,
  WebGPU on Direct3D 12, WASM threads, WebCodecs. It runs RawBoy Web as Chrome does.
- **Tauri 2** is the shell: a small Rust host (≈ 5-15 MB installer, no bundled Chromium), native menus, dialogs, file
  associations, single instance, updater, MSI/NSIS installers, and it can send the cross-origin isolation headers the
  WASM threads need (Tauri's `app.security.headers` config: <https://v2.tauri.app/security/http-headers/>).
- **The Rust host does what a browser can't**: path-based file access (open with, command line, drops), atomic sidecar
  writes, the Recycle Bin, folder watching, cloud placeholder detection, Explorer integration, the clipboard's file list,
  window placement over several displays.
- **The heavy work is native, not WebAssembly** (owner's call, 2026-12-21: "avoid the limitations of web"). The
  same C++ engine the Mac links (`rawboy_native` / `rawboy_jpeg`, C API `ios/native/rawboy_native.h`) is built as Windows
  DLLs and runs in the host: raw decoding, noise measurement, healing, JPEG XL, export encoding (jpegli, TIFF) and the
  Packer, on every core and with no 4 GB ceiling. Decoded images reach the webview **without a copy** through WebView2's
  shared buffers; AI models run in native ONNX Runtime on DirectML. The Viewer decodes thumbnails and previews with
  Windows' own codecs (WIC: hardware JPEG decoding, scaled decode) in the host. Phase N.
- **What stays in the webview**: the UI (React) and the develop itself (the same GLSL shaders through WebGL2, which
  Chromium runs on Direct3D 11: GPU-bound, so close to native), plus MediaPipe skin detection (GPU) until a native
  replacement is worth it. WASM remains only as the website's path and a fallback when a DLL fails to load.

So Windows gets: *RawBoy Web's engine and editors + a desktop shell + the Mac Desktop's desktop conventions ported to
React + RawBoy Viewer's UI ported to React*. Every improvement to the shared web code reaches the website too.

**Fallback.** If Phase 0 finds a must-have that WebView2 can't do (§ W0.3's list), the same front end moves to
**Electron** (bundled Chromium, Node host instead of Rust; ≈ 100 MB). Everything in Phases 1, 3, 4 and 5 that lives in
TypeScript is unchanged by that switch; only the host (`windows/src-tauri`) would be rewritten. Keep host code behind the
`FileHost` / `ShellHost` interfaces (W1.1) so that stays true.

**Not chosen, and why:** WinUI 3 / C# (fifth engine or a C++ binding + a D3D port of every shader; no shared UI with
anything); Qt (same, plus licensing); Swift on Windows (no SwiftUI, AppKit or Metal there, so the Mac UI wouldn't come
along anyway); Compose Multiplatform (the Kotlin engine is tied to Android GLES and MediaPipe).

### A3. Where the code lives (and the licence line)

RawBoy is PolyForm Shield; RawBoy Viewer is MIT. The Mac arrangement is kept: **the Viewer's code lives in the Viewer
repository under MIT, and RawBoy depends on a tagged version of it.**

| What | Repository | Path | Licence |
|---|---|---|---|
| Viewer for the web stack: Kit port, viewer UI, `FileHost` / `ShellHost` interfaces | RawBoyImageViewer | `web/` (npm package `@rawboy/viewer`, workspaces inside) | MIT |
| Rust host crate for files and shell (scan, ranges, atomic writes, Recycle Bin, watching, placeholders, clipboard, displays) | RawBoyImageViewer | `windows/crates/rawboy-host` | MIT |
| Standalone RawBoy Viewer for Windows (Tauri app) | RawBoyImageViewer | `windows/app` | MIT |
| RawBoy Desktop for Windows (Tauri app) | RawBoy | `windows/` (`src-tauri/` + `desktop.html` entry in `web/`) | PolyForm Shield |
| Desktop-only React UI (one-row bar, inspector, filmstrip, Pack extras, Video) | RawBoy | `web/src/desktop/` | PolyForm Shield |

RawBoy pulls `@rawboy/viewer` as a git dependency pinned to a tag (`"@rawboy/viewer": "github:lexusag/RawBoyImageViewer#v0.7.2"`
with a `prepare` build, or a tarball attached to the release: decided in W1.2) and `rawboy-host` as a Cargo git
dependency pinned to the same tag. A `local` switch for development mirrors `ios/viewer-source.sh` (W1.2).

Rule for both agents: **MIT code never imports from RawBoy.** The Viewer gets RawBoy's engine only through host
interfaces (real preview, JPEG XL previews, hand-off), exactly as `ViewerHost` does on the Mac. Owner's decision D2
confirms this split.

### A4. What is reused, what is ported, what is new

| Piece | Source of truth | On Windows |
|---|---|---|
| Develop engine, shaders, Pro, Auto, Packer, Video page | `web/src/**` | reused as is (Pro/Auto get a desktop layout in Phase 3) |
| C++ decoders, packer, jpegli, DNG SDK | `engine/src/main/cpp`, `ios/native` (C API) | **native DLLs in the host** (Phase N); WASM only as a fallback |
| Mac Desktop behaviour (sidecars always on, filmstrip, inspector, keys, batch export, quit guard, interface size) | `ios/Desktop`, `ios/Pro`, `docs/desktop.md` | **ported to React** in `web/src/desktop/` |
| RawBoyBrowseKit (pure Swift) | Viewer `Packages/Sources/RawBoyBrowseKit` + its tests | **ported to TypeScript** with its tests (the Android port did the same in Kotlin: `android/core`) |
| ViewerFiles | Viewer `Packages/Sources/ViewerFiles` | **Rust** in `rawboy-host` |
| ViewerImaging (ImageIO, Core Image) | Viewer `Packages/Sources/ViewerImaging` | **TypeScript + WebGL2** (decode with `createImageBitmap` in workers, Lanczos fit in a shader); WIC through Rust only for formats Chromium can't decode (HEIC) |
| ViewerUI (SwiftUI + AppKit) | Viewer `Packages/Sources/ViewerUI`, `PLAN.md`, `README.md` | **ported to React** |
| Web Browser tab (`web/src/ui/browser`) | RawBoy | stays for the website; Windows Browse uses the Viewer package. Merging the two is a later decision, not part of this plan |

### A5. Key Windows differences to design for (read before any step)

- **Keys:** ⌘ → Ctrl, ⌥ → Alt, ⌫ (delete back) stays Backspace, ⌦ → Delete, ⌘⌫ (Trash) → **Delete** (Explorer's
  key; Shift+Delete = delete permanently is *not* offered). Keys are matched by physical position (`e.code`, as
  `shortcutKey.ts` already does). F1 opens Help, as well as Ctrl+/ and ?.
- **Menus:** a native menu bar via Tauri's menu API, with Alt-letter access keys (`&File`), in the window (Windows has no
  global menu bar). The Mac's app menu items go to File (Settings… = Ctrl+,) and Help (About, Check for Updates).
- **Full screen:** the viewer's screen-filling window is a borderless full-screen window on the current monitor; it
  covers the taskbar. Nothing to restore on exit (no Dock or menu bar hiding).
- **Trash:** Recycle Bin through `IFileOperation` with `FOFX_RECYCLEONDELETE` (undo restores from the bin, as on the
  Mac). Network drives have no Recycle Bin: ask before deleting permanently, as Explorer does.
- **Cloud folders:** OneDrive, iCloud for Windows, Dropbox and Google Drive use Cloud Files placeholders. A file is
  online-only when `FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS` (or `RECALL_ON_OPEN` / `OFFLINE`) is set. The Viewer rule
  stays: **scanning reads directory entries only, never contents; only opening a photo (and prefetching its direct
  neighbours) may read an online-only file.**
- **Paths:** case-insensitive, `\` separators, drive letters and UNC paths, paths over 260 characters (use `\\?\`
  prefixes in Rust), reserved names (`CON`, `NUL`…) and trailing dots/spaces in rename and export names.
- **Displays:** per-monitor DPI (WebView2 handles CSS pixels; canvases must use `devicePixelRatio` and listen for its
  change when a window moves between monitors). Colour: WebView2 draws in sRGB and Windows' colour management /
  Auto Colour Management handles wide-gamut displays; no HDR output (same as the Mac).
- **Input:** precision touchpad pinch arrives as `wheel` with `ctrlKey` (WebView2), touch and pen as Pointer Events.
  The Viewer's PLAN.md §2 table (swipe, pinch, double-tap, long-press, swipe in from an edge) is the spec; `pointer:
  coarse` makes targets ≥ 44 px.
- **Files in use:** Windows locks open files. Write sidecars to a temporary file in the same folder and swap with
  `ReplaceFileW` (or `MoveFileExW(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)`); retry briefly on sharing
  violations (another app, an antivirus scan, a sync client).

---

## Part B: how each step is worked

### B1. Roles

- **Implementer** (Gemini): takes exactly one step, opens one PR for it, fills in the PR template below, fixes review
  findings in the same PR.
- **Reviewer** (Opus): reviews every PR against the step's acceptance list and the checklist in B4, gives a verdict,
  re-reviews after fixes. A step merges only after the reviewer approves **and CI passes**.
- **Owner** (Oleksii): makes the decisions in Part D, does the human checks marked 👤 (on a Windows machine or VM),
  merges.

### B2. Rules for the implementer

1. **One step = one PR** on its own branch (`win/<step id>-<slug>`, e.g. `win/W1.3-kit-xmp`). If a step turns out bigger
   than ~1,500 changed lines (tests and fixtures not counted), stop and propose a split in the PR description instead
   of pushing on.
2. **Read first**: the repository's `CLAUDE.md` (both repos when a step touches both), this file, and every file in the
   step's *Read* list. Follow `CLAUDE.md`'s conventions: British English, plain short wording, no other viewer or editor
   products named in code, comments or UI, design tokens only (no new colours, fonts or gradients), no GPL code, LibRaw
   unmodified, changelog fragments in `changelog/` (never edit `CHANGELOG.md`), `docs/features.md` rows updated.
3. **Ports keep behaviour and tests.** When porting Swift, Kotlin or TypeScript logic, port its unit tests and test
   fixtures too, keep names, and keep the numbers. Where a port must differ (a Windows API), say so in a comment that
   explains *why*.
4. **Don't break the website.** Every change under `web/` must keep `npm test`, `npm run build` and the site's
   behaviour unchanged unless the step says otherwise. Desktop-only code goes behind the host check (W1.1) or in
   `web/src/desktop/`.
5. **No new dependencies without a line in the PR saying why** (licence, size, maintenance). Rust crates must be MIT,
   Apache-2.0, BSD or Zlib; npm packages the same. Never GPL/LGPL/AGPL.
6. **Tauri security**: capabilities are least-privilege (no blanket `fs:` scope, no `shell:allow-execute`); the front
   end reaches files only through our own commands, which validate paths. CSP set; no remote content in the app
   window.
7. **Measure, don't eyeball.** Where a step names a time or a size, print it in the PR (how it was measured, on what).
8. If something in this plan is wrong or impossible, **say so in the PR** and propose the change; don't silently
   deviate. The reviewer decides whether the plan changes (and updates this file in the same PR if it does).

### B3. PR template (the implementer fills it in)

```
Step: W?.? <title>
What changed: <3-8 lines>
Not done / deviations from the plan: <list or "none">
Tests: <new and ported tests; how to run them; CI jobs that ran them>
Measurements: <if the step asks>
Windows checks for the owner (👤): <what to click and what to expect, or "none">
Docs: <files updated>
```

### B4. Review checklist (the reviewer)

The reviewer reads the step in this file, the diff, the tests and the CI results, then checks:

1. **Scope**: does what the step says, nothing it says not to; no unrelated refactors.
2. **Correctness**: logic matches the source of truth it ports (open the Swift/Kotlin/TS original side by side); edge
   cases in the step's list are handled; errors are surfaced, not swallowed.
3. **Tests**: the step's tests exist, were ported (not rewritten weaker), run in CI, and fail without the change where
   that makes sense. Shared fixtures (e.g. `Fixtures/Xmp/expected.json`) are used, not copied with edits.
4. **Website unchanged** (for `web/` changes): tests and build pass; no desktop-only code runs in a browser.
5. **Licence line**: nothing under RawBoyImageViewer imports RawBoy code; no GPL; new dependencies justified.
6. **Windows specifics** (A5): paths, locks, placeholders, Recycle Bin, keys, DPI, as relevant to the step.
7. **Security** (host steps): commands validate paths, capabilities are narrow, no arbitrary process launch, CSP intact.
8. **Conventions**: British English, tokens, no product names, docs/changelog/features rows, `CLAUDE.md` updated when the
   layout or a trap changes.
9. **Performance**: no main-thread work that the source of truth keeps off it (decodes, hashing, directory scans);
   measurements present where asked.

Verdict, posted as a PR review: **Approve**, or **Changes required** with each finding marked *blocking* or
*non-blocking*, a file:line, and what would fix it. Non-blocking findings may be left for a follow-up only if the
reviewer lists them in the PR. After three rounds on the same step without approval, the reviewer stops and asks the
owner.

### B5. CI

- RawBoy `ci.yml` gets a `windows` job (`windows-latest`, x64) once W0.2 lands: `npm ci && npm test && npm run build`
  for the desktop entry, `cargo fmt --check`, `cargo clippy -D warnings`, `cargo test`, `tauri build --debug`; an
  `aarch64-pc-windows-msvc` cross build in release jobs. Add it to `pr-check`'s needs, path-filtered on `windows/`,
  `web/`, `shaders/`.
- RawBoyImageViewer `ci.yml` gets `web` (vitest + type check + lint) and `windows-host` (cargo on `windows-latest`) jobs,
  added to `ci-passed`'s needs.
- **The app as a download**: the `windows` job uploads the built `rawboy-desktop.exe` as a workflow artifact on every
  run (14 days), for the whole port, so 👤 checks need no toolchain. Once Phase N lands, the artifact includes the
  engine DLLs and the WASM fallback; once W2.6 lands, the release jobs add the installers. The standalone Viewer's
  `windows-host` job does the same for its app (W4.11).
- **End-to-end on CI**: debug builds open WebView2's debugging port with `RAWBOY_DEVTOOLS_PORT` (WebView2's own
  `WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS` is ignored in elevated apps, as CI's are), so a debug build can be driven with `playwright-core`'s `connectOverCDP` on the Windows runner (the same approach the repo
  uses for Chrome on Android). Smoke scripts (W2.6, W4.11) open test folders, step through photos and print timings, as
  `tools/smoke.sh` does on the Mac. CI runners have no GPU: WebGL runs on WARP/SwiftShader, so timings from CI are not
  numbers to quote, only pass/fail.
- **Speed targets** (checked on 👤 the reference PC from D5 against RawBoy Desktop on the owner's Mac, same files,
  printed by the smoke scripts): opening a raw to first render, Auto analysis per photo, a 24 MP export and a Viewer
  page-to-next-photo each within **1.2× of the Mac** when the PC has at least as many performance cores; a raw decode
  within **1.1× of the same C++ in a host harness** on the same PC (the app adds no overhead). A step that misses a
  target says so in its PR with the numbers; the reviewer decides whether it blocks.
- Test files: small generated fixtures in the repos (the web's Browser tests already generate TIFF/CR3/RAF); real raws
  stay in git-ignored `.raw/`.

---

## Part C: the phases

Each step: **Goal**, **Read**, **Do**, **Tests**, **Done when** (the acceptance list the reviewer checks), 👤 owner checks.
Steps inside a phase are in order unless marked *parallel*. Rough sizes: S (< 300 lines), M (300-1,000), L (1,000-1,500).

```
Phase 0  Prove the stack (spike, go/no-go)
Phase 1  Shared foundations (host interfaces, Viewer web package, Kit port to TS)
Phase 2  Windows host and shell (Rust crate, Tauri app, files, menus, packaging, updates)
Phase N  Native engine on Windows (C++ DLLs, zero-copy to the webview, native AI) — required before Phase 3
Phase 3  RawBoy Desktop for Windows: Pro, Auto, modes
Phase 4  RawBoy Viewer for Windows (browser, viewer, culling, tools) + Browse mode
Phase 5  Pack mode extras
Phase 6  Release 1.0 on Windows (signing, docs, hardening)
Phase 7  Video mode (optional, last)
```

Phase N comes after Phase 2 and before Phase 3; it can run alongside Phase 1 once W0.3 has passed.

The first public Windows build (a pre-release) can ship after Phase 3 with Pro + Auto + Pack on the native engine, and Browse
following in Phase 4; or after Phase 4 with everything. Owner's decision D6.

---

### Phase 0: prove the stack

#### W0.1 Spike repository layout and a bare Tauri app (S) — RawBoy
- **Goal**: a Tauri 2 app in `windows/` that loads RawBoy Web's production build from its own assets, cross-origin
  isolated.
- **Read**: `web/vite.config.ts` (isolation headers, `seo` plugin, `config()` hook copying assets), `web/README.md`,
  Tauri 2 docs (project layout, `app.security.headers`, custom protocol, capabilities).
- **Do**: `windows/src-tauri` (Rust, Tauri 2 latest stable), `tauri.conf.json` with identifier `app.rawboy.desktop`,
  product name "RawBoy Desktop", the web build (`web/dist`) as `frontendDist`, `Cross-Origin-Opener-Policy:
  same-origin` and `Cross-Origin-Embedder-Policy: require-corp` headers, a strict CSP that allows `wasm-unsafe-eval`,
  workers and blob URLs as the site needs. No features yet. `windows/README.md` with build steps.
- **Tests**: `cargo build`; a CI job on `windows-latest` building it (may be the start of B5's job).
- **Done when**: the app opens on Windows and shows RawBoy Web's Pro tab; `self.crossOriginIsolated === true` in the
  webview (printed to the log at start in debug builds).

#### W0.2 Capability probe page and measurements (M) — RawBoy
- **Goal**: numbers for the go/no-go, from a debug-only probe that runs inside the Tauri webview and in desktop Chrome
  on the same machine.
- **Do**: `windows/probe/` (not shipped): a page that reports `crossOriginIsolated`, `navigator.hardwareConcurrency`,
  WASM threads, WASM max memory reached by decoding the largest `.raw` file, WebGL2 with `EXT_color_buffer_float` and
  `OES_texture_float_linear`, WebGPU adapter + `shader-f16`, ONNX Runtime Web WebGPU running the AI denoise model on one
  tile, MediaPipe skin model loading in its worker, `createImageBitmap` with `resizeWidth` on a 6000 px JPEG, WebCodecs
  H.264 and HEVC encoders (`isConfigSupported`), `showDirectoryPicker` presence; and times: full decode and draft decode
  of a GFX RAF, an A7 III ARW and a Pixel DNG; Pro open-to-first-render; a 24 MP JPEG export; Auto analysis of 10
  photos; reading 200 embedded previews over (a) a Tauri custom protocol with `Range` and (b) Tauri IPC binary
  responses.
- **Tests**: none beyond the probe itself; results go in `windows/probe/RESULTS.md` (machine, Windows build, WebView2
  version, GPU).
- **Done when**: the probe runs under `tauri dev` and in Chrome; RESULTS.md has both columns for at least one x64
  machine (CI runner numbers only for pass/fail), and 👤 one real machine (ARM64 VM or PC).

#### W0.3 Go / no-go (S, review-only) — RawBoy
- **Must-haves** (any failure → Electron fallback, A2): cross-origin isolation; WebGL2 float render targets and
  half-float uploads of a 100 MP image; **a WebView2 shared buffer posted from the Rust host reaches script as an
  `ArrayBuffer` and uploads to WebGL without a copy** (prototype `CoreWebView2Environment12::CreateSharedBuffer` +
  `PostSharedBufferToScript` through Tauri's `with_webview`; 300 MB handed over in < 10 ms); reading files by path from
  the host at ≥ 100 MB/s on a local SSD.
- **Nice-to-haves** (failure → note it, plan around it): WebGPU for AI denoise; WebCodecs HEVC; MediaPipe in a worker.
- **Do**: the reviewer writes the verdict into RESULTS.md and, if the plan changes, edits this file. The owner signs off
  (D1).

---

### Phase 1: shared foundations

#### W1.1 Host interfaces in the Viewer repo (M) — RawBoyImageViewer
- **Goal**: the TypeScript contracts every later step codes against, so the front end never calls Tauri (or a browser
  API) directly for files and shell work.
- **Read**: Viewer `ViewerHost.swift`, `ViewerOptions.swift`, `ViewerSettingsStore.swift`, `ViewerFiles/*.swift`,
  `ViewerImaging/ThumbnailStore.swift`; RawBoy `web/src/engine/util/Handles.ts`, `web/src/ui/common/files.ts`,
  `web/src/ui/browser/BrowserStore.ts`.
- **Do**: create `web/` in RawBoyImageViewer: an npm workspace root, package `@rawboy/viewer` (TypeScript strict, ESM,
  React 19 as a peer dependency, Vitest), with `src/host/`:
  - `FileHost`: `listFolder(path)` → entries with name, kind, size, mtime, `onlineOnly`, hidden; `readRange(path, start,
    length)`; `readFile(path)`; `fileUrl(path)` (a URL the webview can fetch with Range, for `<img>`/`fetch`);
    `writeFileAtomic(path, bytes)`; `move(from, to, {noClobber})`; `copy(...)`; `recycle(paths)` → restore tokens;
    `restore(token)`; `mkdir`; `stat`; `watch(folder, callback)` → structural vs modified names (as `FolderWatcher`);
    `places()` (home, Pictures, Desktop, Downloads, drives, cloud folders, network locations); `reveal(path)`;
    `cacheDir(kind)`.
  - `ShellHost`: `pickFolder`, `pickFiles(filter)`, `pickSaveFolder`, `openExternal(url)` (https only),
    `copyFilesToClipboard(paths)`, `share(paths)` (optional), `setProgress(fraction|null)` (taskbar), `notify(title,
    body)`, `windows` (enter/leave screen-filling mode on the current display, display list and changes),
    `onOpenPaths(callback)` (command line, second instance, drops), `confirmQuit(reasonProvider)`.
  - `SettingsStore` with a key prefix (the TS twin of `ViewerSettingsStore`; default backed by `localStorage`).
  - `BrowserFileHost`: an implementation over File System Access handles, enough for the website's needs (no watch,
    no recycle: `undefined` capabilities, checked by callers through `host.can.recycle` etc.).
  - `MemoryFileHost` for tests.
- **Tests**: contract tests that run against `MemoryFileHost` (and later the Tauri one in W2.6) so every
  implementation passes the same suite.
- **Done when**: package builds, types exported from `@rawboy/viewer/host`, contract suite green, CI `web` job added.

#### W1.2 Wire the package into RawBoy, with a local switch (S) — both
- **Goal**: RawBoy `web/` can import `@rawboy/viewer` from a tag, or from a sibling checkout while developing.
- **Read**: RawBoy `ios/viewer-source.sh`, `docs/desktop.md` "Where the Viewer's libraries come from".
- **Do**: choose and document the delivery (recommendation: a built tarball attached to each Viewer release,
  `npm install https://github.com/lexusag/RawBoyImageViewer/releases/download/vX/rawboy-viewer-X.tgz`, so RawBoy's
  build doesn't build the Viewer; or `github:` with `prepare` if tarballs prove awkward); `web/viewer-source.sh
  git|local` mirroring the iOS script; tag the Viewer `v0.7.0`. Add a Viewer release job that packs the tarball.
- **Decided (2026-12-22)**: a built tarball, attached to each Viewer release by its `release.yml`; `v0.7.0` is the first.
- **Done when**: RawBoy `npm ci && npm run build` works with the tag and with `local`; documented in both `CLAUDE.md`
  files.

#### W1.3 – W1.8 Port RawBoyBrowseKit to TypeScript (parallel, each M) — RawBoyImageViewer
Port into `web/packages/viewer/src/kit/`, **with each module's Swift tests** (Swift Testing → Vitest, same cases, same
expected numbers), sharing fixtures from `Packages/Tests/**/Fixtures` by relative path (never copied). Where RawBoy Web
already has a TS version (PhotoGroups, XmpSidecar, EmbeddedPreview, CaptureDate, PhotoOrder), compare both and port the
**Swift Kit's** behaviour (it is the Viewer's truth); list differences found in the PR so RawBoy Web can be fixed later.
No DOM, no React, no host calls in `kit/` (pure, as the Swift Kit has no AppKit).

| Step | Modules |
|---|---|
| W1.3 | `PhotoFileType`, `FileLimits`, `PhotoGroups`, `PhotoOrder`, `Rating` / `FlagFilter`, `SelectionSummary`, `RecentFolders` |
| W1.4 | `XmpSidecar` (incl. `tiff:Orientation`, `rawboy:Develop` geometry via `DevelopEdits`), `Orientation`, `DevelopEdits` |
| W1.5 | `ByteSource` (over `FileHost.readRange`, block-cached), `EmbeddedPreview`, `CaptureDate`, `ExifFormat` |
| W1.6 | `ZoomMath`, `SharedZoom`, `Geometry` (`Point2D`/`Size2D`/`Rect2D`), `CropMath`, `PrefetchPlan`, `LRUCache` (O(1)) |
| W1.7 | `EdgeZones`, `BottomBand`, `ViewerCommand`, `SlideshowOrder` |
| W1.8 | `Histogram` + `ClipWarning`, `CollageLayout`, `RenameTemplate`, `DesignTokens` (+ extend `tools/check-design-tokens.sh` to compare the TS tokens with RawBoy's) |

- **Done when** (each): every Swift test case has a Vitest twin passing; shared fixtures used in place; the module's
  public names match the Swift ones (camelCase as Swift); no imports outside `kit/`.

#### W1.9 Move the website's file access onto `FileHost` (M) — RawBoy
- **Goal**: RawBoy Web's Browser, Pro/Auto file opening, LUT folder, Packer and Auto's preview cache go through
  `FileHost`/`ShellHost` (with `BrowserFileHost` on the website), so Phase 3 can swap in the Tauri host.
- **Read**: every file in `grep -rl "showDirectoryPicker\|FileSystemDirectoryHandle\|showOpenFilePicker" web/src`
  (App.tsx, BrowserApp/BrowserStore, Controls.tsx, files.ts, PreviewCache.ts, PackerApp/PackerStore, LutRepository.ts,
  video/main.ts).
- **Done as**: `web/src/platform/platform.ts` (`platform()`; `Platform` = a `FileHost` plus what it lacks: pickers, dropped and
  remembered folders, `File`s for the engine, streamed video output, a cache that deletes). W3.1 adds the Tauri one.
- **Do**: a `web/src/platform/host.ts` that returns the active host (browser by default; the Tauri one when
  `window.__TAURI_INTERNALS__` exists, filled in W3.1); replace direct handle use with host calls; keep Safari/Firefox
  fallbacks (file input, ZIP downloads) as `BrowserFileHost` capabilities.
- **Tests**: existing tests pass; new tests for the adapter over `MemoryFileHost`; Playwright run of the Browser tab
  against OPFS as the repo already does.
- **Done when**: no direct `showDirectoryPicker` / handle walking outside `platform/` and `BrowserFileHost`; the website
  behaves the same (👤 a quick click-through on app.rawboy.link's preview deploy).

---

### Phase 2: Windows host and shell

#### W2.1 `rawboy-host` crate: folders and reads (M) — RawBoyImageViewer
- **Goal**: the Rust twin of `FolderScanner` + `CloudStatus` + ranged reads.
- **Read**: `ViewerFiles/FolderScanner.swift`, `CLAUDE.md` (cloud rule), A5.
- **Do**: crate `windows/crates/rawboy-host` (Rust 2021+, `windows` crate for Win32), `scan(folder)` using
  `FindFirstFileExW` with `FindExInfoBasic` + `FIND_FIRST_EX_LARGE_FETCH` (attributes, size, mtime in one pass, never
  opening files), photo vs sidecar vs subfolder (subfolders without packages or `_bin`), hidden/system skipped,
  `online_only` from `FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS | RECALL_ON_OPEN | OFFLINE`; `read_range(path, start, len)`
  with `FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE`; long-path handling; `places()` (Known Folders,
  logical drives with labels, OneDrive/cloud sync roots via `StorageProviderSyncRootManager` or the registry's sync
  roots, network locations).
- **Tests**: Rust unit tests on a temp folder (names, sidecars, `_bin`, hidden, long paths, Unicode names); a test that
  `scan` never opens a file (counts handles or uses a file locked with no sharing, which must still be listed).
- **Done as**: `list_folder`, `stat`, `read_file`, `read_range`, `places`. The listing returns everything; what is a photo stays
  the Kit's decision.
- **Done when**: tests pass on `windows-latest`; 10,000-file folder scanned in < 300 ms on CI (printed).

#### W2.2 `rawboy-host`: writes, moves, Recycle Bin (M) — RawBoyImageViewer
- **Read**: `ViewerFiles/FileMoves.swift`, `FilePaste.swift`, `ViewerUI/Culling/CullingStore.swift` (own-change
  tracking), `SidecarFiles` in `CLAUDE.md`.
- **Do**: `write_atomic` (temp in the same folder, flush, `ReplaceFileW` or `MoveFileExW` with write-through; retry
  sharing violations 5× over 500 ms; keep the original's attributes); `move`/`copy` with no-clobber and the Viewer's
  numbering rule; `_bin` moves with one suffix per photo; `recycle(paths)` via `IFileOperation` +
  `FOFX_RECYCLEONDELETE | FOF_NOCONFIRMATION | FOF_SILENT | FOFX_EARLYFAILURE`, returning what is needed to restore
  (`IFileOperation` post-callbacks give the new item in the bin; restore through the Recycle Bin shell folder's
  "undelete" verb or by moving it back); report "no Recycle Bin here" for network drives instead of deleting.
- **Tests**: temp-folder tests for every path, including a file held open by another handle while writing a sidecar.
- **Done when**: tests pass; restore-from-bin covered by a test (or, if the bin can't be driven on CI, a 👤 check with
  steps).

- **Done as**: names for copies and `_bin` come from the Kit; Rust only refuses to overwrite.

#### W2.3 `rawboy-host`: folder watching (S) — RawBoyImageViewer
- **Read**: `ViewerFiles/FolderWatcher.swift`; `CLAUDE.md` traps on watching (own changes, `isBusy`, temporary names).
- **Do**: `ReadDirectoryChangesW` on the open folder only (the `notify` crate is fine if it exposes enough; else direct),
  coalesced 200 ms, classified structural (added/removed/renamed) vs modified, hidden and temporary names (`*.tmp`, our
  own temp names) left out.
- **Done when**: tests for add/remove/rename/modify and burst coalescing pass.

#### W2.4 Tauri app skeleton shared by both apps (M) — RawBoyImageViewer + RawBoy
- **Goal**: one Rust "host plugin" (a Tauri plugin crate in `rawboy-host`, feature `tauri`) that exposes W2.1-W2.3 as
  commands and the ranged-file custom protocol, used by both the Viewer app and RawBoy Desktop.
- **Do**: plugin `rawboy-host` registering commands with path validation (absolute, normalised, no device paths); a
  custom protocol `rbfile://localhost/<url-encoded path>` that answers `Range` requests with `206` and sends
  `Cross-Origin-Resource-Policy: same-origin` (so COEP pages can load it); the TS side: `TauriFileHost` in
  `@rawboy/viewer/host-tauri` implementing `FileHost` over the commands; run W1.1's contract suite against it in a
  Windows CI job (a small Tauri test harness or the commands called directly).
- **Done as**: the plugin, `TauriFileHost`, and the harness app `windows/contract` in the Viewer repository. `rbfile` answers
  `Cross-Origin-Resource-Policy: cross-origin`: the pages are another origin (`tauri.localhost`).
- **Done when**: contract suite green against the real host on `windows-latest`; capabilities file grants only these
  commands.

#### W2.5 Shell: window, menus, single instance, open-with, drops, quit guard (M) — RawBoy (then reused by the Viewer)
- **Read**: Mac `App/AppDelegate.swift` (Viewer), `ios/Desktop/DesktopApp.swift`, `WindowSetup.swift`, `QuitWork`.
- **Do**: one main window; window state saved and restored with `tauri-plugin-window-state`, then corrected if mostly
  off every monitor (port `WindowPlacement.corrected` with its tests to Rust or TS); single instance
  (`tauri-plugin-single-instance`) forwarding paths; command-line paths and `--auto`/`--import-as` (as the Mac); file
  drops with paths (Tauri drag-drop event) → `ShellHost.onOpenPaths`; native menu bar (File, Edit, View, Mode, Photo,
  Help) with Alt access keys, built from a TS description so menus and key handling stay one table; close request →
  `confirmQuit` (pending sidecar writes are flushed synchronously first; running exports/packs ask Cancel / Quit
  Anyway, as `QuitWork`); taskbar progress (`ITaskbarList3`); notifications.
- **Done as**: the crate `rawboy-shell` + `TauriShellHost` in the Viewer repository, for both apps; here `web/desktop.html` +
  `web/src/desktop/` (menu table and keys `commands.ts`, what to open where `openRequest.ts`, `quitWork.ts`) and
  `DesktopPlatform`, which W3.1 was to add: a dropped folder needs files by path. The website's build leaves the page out
  (`npm run build:desktop` has it). Until Browse is here, a photo opens in Pro and a folder in Browser; with Auto open, both join
  its batch. `windows/tools/smoke.mjs` runs the app in CI.
- **Done when**: 👤 open a raw from Explorer's Open with, drop a folder, start a second instance with a path (goes to
  the first), unplug a monitor with the window on it (window comes back), quit during an export (asks).

#### W2.6 Packaging, file associations, protocol, updater, CI release (M) — RawBoy
- **Do**: NSIS installer per-user (no admin) and MSI, x64 and ARM64; file associations for the formats the Mac's
  `Desktop-Info.plist` lists, as non-default "Open with" entries (the Mac's rank Alternate); register
  `rawboy-desktop://` (the Viewer's hand-off link) with `tauri-plugin-deep-link`; WebView2 Evergreen bootstrapper;
  `tauri-plugin-updater` with an update manifest on GitHub Releases, signed with Tauri's update key (secret in the
  release job only); version from the tag (as `release.yml` does for the DMG); release workflow job `windows` that
  builds and attaches `RawBoy-Desktop-<tag>-x64-setup.exe`, `…-arm64-setup.exe`, MSIs and the update JSON; code signing
  step that runs only when D4's secrets exist (unsigned otherwise, as the Mac's ad hoc fallback); a CDP smoke script
  `windows/tools/smoke.mjs` (open a folder of test files, open a photo, export, quit; prints timings).
- **Done as**: `docs/windows-release.md`. NSIS only: an MSI would need all of the registration a second time, for company
  roll-outs nobody asked for. Links go through the installer's own keys (`--link`), without `tauri-plugin-deep-link`. The
  update manifest is on a release of its own, `windows-updates`: the newest RawBoy release doesn't always have a Windows build.
  Every release has Windows installers since 1.32.0 (D6); pull requests build none. Code signing stays with W6.1.
- **Done when**: a release dry run (workflow_dispatch) produces installers; 👤 install, update from an older build, and
  uninstall on a real machine.

---

### Phase 3: RawBoy Desktop for Windows (Pro, Auto, modes)

Everything here is React/TypeScript in RawBoy `web/src/desktop/` plus small host glue. Port the **behaviour** from
`ios/Desktop` and `docs/desktop.md`, not the SwiftUI code; reuse the web's stores (`ProStore`, `AutoStore`,
`PackerStore`) and components.

#### W3.1 Desktop entry and mode switcher (M)
- **There already** (W2.5): the page, the Tauri host as its platform, Ctrl+1..3, F1.
- **Do**: `web/desktop.html` + `src/desktop/main.tsx` (no SEO, Drive, service worker or update banner); install the
  Tauri host from W2.4 as the active host; mode tabs Pro | Auto | Browse | Pack (Ctrl+1..4; Video Ctrl+5 later),
  starting in Browse once Phase 4 lands (Pro until then); last folder reopened at launch; Help (F1, Ctrl+/) with the
  Desktop key table; Settings (Ctrl+,) with Interface size (85/100/115/130/150 %, WebView zoom: the photo is laid out,
  never magnified, because canvases render at device pixels); About line from the bundle version.
- **Done when**: the desktop build runs Pro and Auto with files opened by path; the website build is byte-for-byte
  unaffected except shared modules.
- **As built**: `App` takes what is the app's own as `DesktopParts` (tabs, Help, the Pack page), so nothing of it is in the website's build. Pack is
  the website's `PackerApp` over a `PackerHost` (`PackTab.tsx`) and the native packing of WN.5: files by path, folders with their subfolders,
  hidden and online-only files left out and counted. The app starts in Pro; the last folder is listed again when Browse is first shown, not
  before, as a drive may have to wake up for it. Help's first section is made from the menu table (`help.ts`), so the two can't differ.
  Settings has Interface size (`interfaceSize.ts`), set before the first drawing. At 150 % in the smallest window the page takes its phone layout.
  Left for later: Pack's extras (W5.1).

#### W3.2 Pro: open in place, sidecars always on, filmstrip, neighbours (M)
- **Read**: `docs/desktop.md` (Photos and sidecars, Window), `ios/Desktop/SidecarEdits.swift`, `ProFilmstrip.swift`,
  `web`'s `editsInSidecars` path in `BrowserStore`/`ProStore`.
- **Do**: open from path (Ctrl+O, drops, Explorer); `rawboy:Develop` written 800 ms after a change, on photo change, on
  window blur and on quit, via `writeFileAtomic` (NAME.xmp, else NAME.EXT.xmp, else new NAME.xmp: the Kit's
  `XmpSidecar` rules); a photo without a sidecar opens as shot (as the Mac;
  ⇧C copies the previous photo's edits); filmstrip under the
  photo (folder scan + `PhotoGroups`, thumbnails from W4.2's `ThumbnailStore` once it exists, embedded previews until
  then), ← / → open neighbours unless a control has focus; online-only files skipped in the filmstrip.
- **Tests**: unit tests for the write scheduling (debounce, flush on change/quit, failure → quit guard flag).
- **Done when**: 👤 edit, close, reopen: edits are back; the same sidecar opens identically on the Mac.
- **As built**: `ProStore.findSidecar`, set by the app, gives every photo with a path its sidecar however it was opened (`BrowserStore.sidecarBeside`,
  in one queue with the ratings), and with it nothing is carried over. Saved edits win over Auto's develop, and `tiff:Orientation` is the turn when
  RawBoy saved none, both as on the Mac (the website's Edits in sidecars has them too). Edits that can't be written are kept until quitting,
  which asks, and tried again with every later write. No sidecar is made where the photo no longer is.
  The strip is `Filmstrip.ts` + `FilmstripBar.tsx`: names only, thumbnails (as Browse's, not kept on disk before W4.2) for what is in view. Presses
  while a photo loads move the strip, and only the last one opens. A slider pressed with the mouse leaves ← / → to the photos; one reached with Tab keeps them.
  Asked for by the owner in the same build: Browse shows the folder's whole path (a click opens it in Explorer), and Show in Explorer for a photo
  (right-click, Ctrl+R, File menu). `BrowserState.folder.path` is only set where `files.can.reveal`, so the website has neither. W4.4's menus take
  this over (`ContextMenu.tsx`).

#### W3.3 Pro: desktop layout: one-row bar, sectioned inspector, photo only, before/after (L)
- **Read**: `docs/desktop.md` "Window" and "Keys and mouse", `ios/Pro/ui/ControlsPanel.swift` (`inspector`,
  `section(_:reset:)`), `ios/Engine/.../view/MacBar.swift`, `ios/Desktop/KeyboardShortcuts.swift`.
- **Do**: in wide windows (≥ 1100 px) the desktop layout: one bar (name + exposure; Crop, Masks, Light, Heal, Presets,
  Looks, Auto Dev, To Auto, Reset, Undo, Redo, Export), the panel as collapsible sections (Light, Curve, Colour,
  Primaries, Detail, Portrait, Effects, LUT, Lens) with an amber dot when edited and a per-section reset, closed state
  remembered; Tab/F photo only; Y before/after slider; the Mac key table with Ctrl for ⌘ (Z 100% at pointer, D, C, \, B,
  E, V, [ ], Delete, Esc/Return, Space pans, Ctrl+Z / Ctrl+Shift+Z and Ctrl+Y, Ctrl+O, Ctrl+E); wheel over a slider moves
  it (Shift big, Ctrl fine), double-click resets. The website keeps its layout (this is desktop-only, or offered to the
  site later as a separate decision).
- **Done when**: every key in `docs/desktop.md`'s table works or is listed as not applicable; 👤 a walk through each
  section.
- **As built**: `ProApp`'s `desktop` prop turns it on, in windows from 1100 px that are wider than tall; narrower ones, and the website, keep the tabs
  and the bar they had. The bar's buttons are made once (`bar` in `ProApp.tsx`) and laid out twice; they have their names from 1400 px, only icons below.
  Leaks, Effects and Censor stay buttons of their own instead of the Mac's Light menu, as the menu bar presses them. `ControlsPanel` makes each section's
  controls once (`sections`), for the tabs and for `Inspector.tsx`; closed ones are in `localStorage` (`rawboy.closedSections`). The keys the website doesn't
  have are in `desktopKeys.ts`; the before/after slider, wheel over sliders, Z, D, C, \, B, [ ], Delete and undo were the website's already. Tab shows the photo
  only unless a control was reached with the keyboard, which then keeps Tab (the Mac asks Full Keyboard Access). Not applicable: ⌥ with `=` / `-` (Alt opens
  the menu bar) and ⌥ + scroll (Ctrl and Shift do it).

#### W3.4 Pro: export to folders, batch export from the filmstrip (M)
- **Read**: `docs/desktop.md` Export, `ios/Desktop/ProBatchExport.swift`, `FilmstripSelection.swift` (+ tests).
- **Do**: export sheet writes next to the photo or a chosen folder through the host (no browser download); names
  `NAME-rawboy.jpg/.tif`; filmstrip selection (Ctrl-click, Shift-click, Ctrl+A; port `FilmstripSelection` with its
  tests) → batch export one after another with each photo's own sidecar edits, progress bar with time left and Stop,
  failures counted; taskbar progress.
- **Done when**: ported selection tests pass; 👤 a 20-photo batch export.
- **As built**: the export dialog has a Save to row where `Platform.folderOf` knows the photo's folder (`ExportPlace.tsx`): beside the photo, or another folder,
  both remembered. `FilmstripSelection.ts` is the Mac's with its tests; Ctrl+A and a Shift-click's run leave out photos that are only in the cloud.
  `ProBatchExport.ts` gives each photo a `PhotoSession` of its own (`settled()` waits for skin, healing and the depth estimate) and its edits from
  `ProStore.editsOf`; one whose skin detection, healing or depth estimate fails counts as failed instead of being saved without. As on the Mac, a Lensfun
  profile is left out. Unlike it, nothing keeps the computer awake meanwhile. Quitting asks, and the taskbar button and the notification at the end are Auto's.

#### W3.5 Auto: desktop grid, sidecars, export to folders, analysis cache on disk (L)
- **Read**: `docs/desktop.md` Auto mode; `ios/Desktop/AutoDesktopRoot.swift`, `SidecarAuto.swift`; web `AutoStore`,
  `ui/auto/AnalysisCache.ts`, `NameTemplate.ts`.
- **Do**: grid with the batch sidebar (New photos as, Order, Preset, Lens preset, Filter, Auto denoise all, count),
  photo view with the one-row bar and inspector sections (Look, Light, Colour, Detail, Retouch); `rawboy:Auto` always
  written (800 ms); add files/folders by path, `--auto` command line and `rawboy-desktop://auto?as=…&path=…`; Export
  all into folders with the name template and never overwriting (`-001`); Reset all photos; Clear batch; the Mac's Auto
  keys with Ctrl for ⌘; analysis cache moved from IndexedDB to `cacheDir('analysis')` on disk when running on the
  desktop host (same key and `VERSION`, 1 GB LRU).
- **Done when**: 👤 a 50-photo batch: add, edit, quit, re-add (settings restored), export all.
- **As built**: `AutoApp`'s `desktop` prop, in the same windows as Pro's layout: the grid of even cells beside the batch's settings, and the photo view with the
  one-row bar and Look, Light, Colour, Detail and Retouch as sections (`InspectorSection.tsx`, shared with Pro). `AutoStore.findSidecars` gives every photo
  added its sidecar, one listing per folder (`BrowserStore.sidecarsBeside`); what is in it comes back before the photo is developed, unless it was changed
  meanwhile. Browse's Edits in sidecars switch is gone in the app, as opening a folder there would have sent all its edited photos to Auto. Photos of the same
  name, size and date in two folders are two photos. Export has Pro's Save to row, and "beside each photo" goes by each photo's own folder. Folders are
  searched with their subfolders, without what is only in the cloud (the message counts it); cloud photos picked one by one are downloaded.
  Reset all photos and Clear batch ask first (`AutoReset.ts`, the Mac's rules), as does a look that would replace photos' RawBoy edits. The analysis cache
  stayed in IndexedDB: WebView2 keeps that in the app's folder on this disk already, with the same key, `VERSION` and 1 GB.

#### W3.6 Hand-offs between modes (S)
- **Do**: Auto → Pro (Edit in Pro, E, Ctrl+Enter) and Pro → Auto (To Auto, E outside Masks, Ctrl+Shift+A) as the Mac;
  Browse → Pro / Auto lands with Phase 4 (W4.12); copy/paste edits between Pro and Auto (Ctrl+C / Ctrl+V).
- **Done when**: the Mac's hand-off cases in `docs/desktop.md` Auto mode all work.
- **As built**: Edit in Pro (E in the photo view; Ctrl+Enter, the menu or the selection's bar for the only selected photo, else the focused one) opens the photo
  as Auto has it, in place of edits Pro had saved, as on the Mac. Unlike there, Undo brings those back, and a message says so. Any other way a photo of the
  batch is opened in Pro, its saved edits win, and without them it starts from Auto's develop (`ProStore.startingEdits`, set to `AutoStore.developOf`).
  To Auto and copy/paste were the website's already. What the website calls the RawBoy tab is called Pro here (`useProName`, and `help.ts` for the help).
  From Browse: W4.12.

#### W3.7 Docs and pre-release (S)
- **Do**: `docs/windows.md` (what works, keys, where files go: `%APPDATA%\RawBoy Desktop\` for LUTs and presets,
  `%LOCALAPPDATA%\RawBoy Desktop\` for caches), a Windows column in `docs/features.md`, changelog fragment, README
  link, `CLAUDE.md` section "RawBoy Desktop for Windows" (layout, how to build, traps found so far).
- **Done when**: owner can follow `docs/windows.md` from a clean machine.
- **As built**: presets, settings and caches are all in WebView2's storage, `%LOCALAPPDATA%\app.rawboy.desktop`, and LUTs stay in the folder the user chose,
  so the two folders planned above don't exist. The Windows column in `docs/features.md` says for every feature what the app has. The licences of the Rust
  crates are collected while the installer is built (`windows/tools/rust-notices.mjs`) and shown after the shared notices; a crate without a licence text
  fails the build. The pre-release itself is the owner's step: the update key, then "attach to the release" (`docs/windows-release.md`).

---

### Phase 4: RawBoy Viewer for Windows

All in RawBoyImageViewer `web/packages/viewer/src/` (MIT), as React components and stores. The Swift ViewerUI and
`PLAN.md` / `README.md` are the spec; keep the Viewer's `HelpContent` key table in step (a TS twin). The Android port
(`android/`) shows how the same features were mapped to touch; reuse its decisions for touch input.

#### W4.1 Imaging core: decode, `ImageStore`, previews (L)
- **Read**: `ViewerImaging/ImageLoader.swift`, `ImageStore.swift`, `Orienting.swift`, `FitScaler.swift`, `CLAUDE.md`
  traps (fit sharpness, orientation, sizing previews to the screen).
- **Do**: decoding in the host, not the webview: `rawboy-host` gets `decode_preview(path | byte range, target size)`
  using WIC (Windows' codecs: hardware-assisted JPEG with scaled decoding through `IWICBitmapSourceTransform`, so a
  6000 px JPEG decodes straight to screen size; HEIC/AVIF/JPEG XL where the Store extensions are installed), writing
  BGRA into a WebView2 shared buffer that the canvas uploads as a texture; parallel up to the core count. The embedded
  JPEG is found by the Kit's `EmbeddedPreview` (its byte range goes to the host). `createImageBitmap` is only the
  fallback. Our own `Orientation` is applied (as `Orienting`), never the codec's; preview sized to the screen's long edge
  in device pixels; `ImageStore`: LRU by bytes (1.5 GB default, lower on < 8 GB machines), shared in-flight decodes,
  sequential prefetch by `PrefetchPlan`, online-only neighbours only ±1; full resolution on zoom; formats Chromium can't
  decode (HEIC/HEIF, JPEG XL DNG previews) go to `ViewerHost.decodeExtra` (host: WIC in Rust for HEIC when the HEIF
  extension is installed; RawBoy's WASM `decodeJxl` in Desktop), else the next smaller preview.
- **Tests**: unit tests for the store (eviction, in-flight sharing, prefetch order) with a fake decoder.
- **Done when**: tests pass; a CDP smoke prints decode times for 50 photos.
- **As built**: `picture.rs` in `rawboy-host` decodes with WIC to sRGB RGBA in shared memory; `src/imaging/` has the stores and the rules. Raws never go to Windows' codecs whole
  (the TIFF one takes many of them for their tiny first picture): they show their embedded JPEG, or what the host's `RawDeveloper` gives. There is no
  `decodeExtra`; HEIC and AVIF go through WIC where the Store's extensions are installed.

#### W4.2 Thumbnails with a disk cache (M)
- **Read**: `ThumbnailStore.swift`, `Thumbnailer.swift` (`fits`), `CLAUDE.md` (EXIF thumbnails 160×120 letterboxed,
  cache key version).
- **Do**: thumbnails made by the host (WIC scaled decode of the embedded JPEG, 480 px, encoded once to the disk cache);
  memory LRU → disk cache in `cacheDir('thumbnails')` keyed `v2|path|size|mtime|pixels` (hashed file names),
  1 GB cap, oldest out; made from a raw's embedded JPEG when ≥ 400 px, else the decoded file; 480 px; `Thumbnailer.fits`
  rule ported with tests.
- **Done when**: second open of a 1,000-photo folder shows every visible thumbnail from disk (< 1 s for the first
  screen, printed).
- **As built**: the disk cache is the host's (`thumbnails.rs`, JPEGs, 1 GB, the oldest out). Cameras' EXIF thumbnails aren't used at all, as a small decode is fast enough,
  so there is no `Thumbnailer.fits`.

#### W4.3 Settings, theme, app model (M)
- **Do**: `AppModel` TS twin (host-owned, no singleton) with `ViewerOptions` (`viewerInHostWindow`,
  `screenFilling` in place of `hidesDockAndMenuBar`, `opensOnHostScreen`); `@ViewerSetting`-style hook over
  `SettingsStore`; theme from the Kit's `DesignTokens` as CSS variables (photo area `#121212`, opaque graphite panels,
  one amber accent); RawBoy button styles; `pointer: coarse` sizing; Interface size.
- **Done when**: a story page (dev only) shows panels, buttons and cells in the tokens; `check-design-tokens.sh` passes.
- **As built**: state is in classes that extend `Observable`; the styles are a constructed style sheet, as the package is built by `tsc` alone and the apps' CSPs refuse inline
  ones; interface size is CSS `zoom`.

#### W4.4 Browser: sidebar, toolbar, grid, list, selection (L)
- **Read**: `ViewerUI/Browser/*.swift`, `PLAN.md` §3A, RawBoy Browser's selection rules (`web/src/ui/browser`).
- **Do**: sidebar (Favourites, Recent, Places from `FileHost.places()`, lazy folder tree); toolbar (sort, filter, size,
  star a favourite); virtualised grid (only visible rows mounted; parent/folder tiles only with Show folders), list view,
  preview pane, marquee selection with auto-scroll, keyboard and mouse selection as the Viewer; capture dates read in the
  background then one reorder; drag out to Explorer (Tauri's drag plugin) and drop in.
- **Done when**: a 5,000-photo folder scrolls at 60 fps on 👤 a real machine; every key in the Viewer's browser table
  works.
- **As built**: as planned; the grid and the list make only the cells in view. Videos are left out until they are finished on the Mac.

#### W4.5 Viewer canvas: zoom, pan, peek, bottom band (L)
- **Read**: `ImageCanvasView.swift`, `ViewerKeys.swift`, `ViewerSession.swift`, `PLAN.md` §2, `CLAUDE.md` traps
  (`navigationPause`, peek, fit scaler).
- **Do**: one WebGL2 canvas per viewer: fit drawn from a copy made at exactly the fit size with Lanczos-3 + light
  sharpen (a shader port of `FitScaler`, one `sharpness` knob), snapped to device pixels, nearest filtering; zoomed views
  linear; zoom/pan via the Kit's `ZoomMath` inside `imageArea` (minus pinned panels); press-and-hold peek at 1:1;
  bottom band with chevrons and hold-repeat, counter pill; wheel/touchpad don't change photos for `navigationPause`
  after zooming; touch: swipe, pinch, double-tap, long-press; every input → `ViewerCommand`.
- **Done when**: 👤 fit looks as sharp as the Mac's on the same photo (side-by-side screenshot at 100 % display
  scaling); the input table of `PLAN.md` §2 passes (mouse, precision touchpad, touch).
- **As built**: WebGL 2 draws. Fit is a Lanczos-3 copy at exactly the pixels it takes, sharpened in linear light; the full photo goes up as 2048 px tiles, one a frame.
  Touchpads and touch screens have not been tried on real hardware.

#### W4.6 Screen-filling viewer window and edge panels (L)
- **Read**: `ViewerWindowController.swift`, `ViewerRootView.swift`, `Panels/*.swift`, Kit `EdgeZones`.
- **Do**: the viewer either in the host window (`viewerInHostWindow`) or a borderless full-screen window on the current
  monitor (a second Tauri window loading the viewer route; state shared through the store in the main window via
  events); edge panels (top: breadcrumb + filmstrip; left: actions; right: info + histogram) driven by `EdgeZones` with
  time passed in, pins saved, Tab toggles all; filmstrip wheel → horizontal; display changes refit the window
  (`screenIndex` rule).
- **Done when**: 👤 panels reveal/hide with dwell and grace as on the Mac; second monitor and unplugging behave.
- **As built**: there is no second window: the viewer lies over the browser and the window itself fills the display. A key opens one panel at a time, pins keep several open.

#### W4.7 Info panel: metadata and histogram (M)
- **Do**: EXIF in TS (TIFF IFD walk shared with `EmbeddedPreview`, CR3 CMT boxes, RAF's embedded JPEG EXIF, HEIC via the
  host), fields as `PhotoMetadata` + `ExifFormat`; histogram from a 512 px nearest-neighbour copy (Kit `Histogram`),
  click toggles the clip overlay (Kit `ClipWarning`, in the canvas shader).
- **Tests**: metadata read from the repo's generated fixtures and, with `RAWBOY_SAMPLES`, real raws, compared with values
  the Mac app prints.
- **Done when**: same fields and values as the Mac on the sample set.
- **As built**: the headers are read in TypeScript (`PhotoHeaders`), never the whole file; makers' notes are only named. The clipping warning is a shader over the photo's own
  pixels. The fields were not compared with the Mac's side by side.

#### W4.8 Culling: ratings, flags, orientation, undo, `_bin`, Recycle Bin, watching (L)
- **Read**: `Culling/CullingStore.swift`, `RatingControl.swift`, `CLAUDE.md` traps (sidecar read can predate a write,
  own changes, `isBusy`, temp names).
- **Do**: `CullingStore` TS twin: ratings by photo id, read from sidecars when a folder opens, written 0.4 s after a
  change through one serial chain; orientations with rotate and undo; undo stack of ratings and moves; `_bin` and
  Recycle Bin (Delete key) with restore; `autoAdvance`; folder watching with own-change filtering (2 s) and no reread
  over a pending write; `readSidecars` skips photos changed since it started.
- **Tests**: port every `CullingStore` test; a watch test with the Memory host.
- **Done when**: a TS twin of `CULL=1 smoke.sh` (rate three, check sidecars, bin the reject, undo) passes on Windows CI;
  sidecars match `Fixtures/Xmp/expected.json`.
- **As built**: as planned. Where a drive has no Recycle Bin (a network drive), the app says so and offers the folder's `_bin` instead.

#### W4.9 Tools: crop, compare, slideshow (L)
- **Do**: crop tool over the uncropped photo (Kit `CropMath`, written to `rawboy:Develop` as the Mac); Compare 2-4 panes
  with `SharedZoom` and the challenger rule; slideshow (order, interval, loop, crossfade, framing modes) keeping the
  display awake (host `preventSleep`).
- **Done when**: a crop made here opens identically in RawBoy on the Mac and the web; compare/slideshow keys match Help.
- **As built**: as planned.

#### W4.10 File actions: export, copy/move to, rename, collage, clipboard, send to (L)
- **Read**: `Culling/FileActions.swift`, `ExportJob.swift`, `Rename.swift`, `CollageSheet.swift`, `SendToApps.swift`,
  `ViewerImaging/Exporter.swift`, `CollageRenderer.swift`.
- **Do**: export JPEG (size, quality, sidecar rotation and crop, metadata kept with GPS optional, never overwrites):
  encode with `OffscreenCanvas.convertToBlob` and copy EXIF in TS (port RawBoy's `ExifWriter.ts` approach, MIT
  re-implementation in the Viewer repo); HEIC export only where the host offers it (WIC) else hidden; Copy/Move to with
  recent destinations; rename with templates (Kit `RenameTemplate`) moving RAW, JPEG and sidecars together, rejecting
  Windows-reserved names; collage (Kit `CollageLayout`, renderer in canvas); copy files to the clipboard (CF_HDROP via
  host); Windows share sheet via host where available; Send to RawBoy (hand-off) and to other apps by "Open with".
- **Done when**: each action's Mac tests ported where they are pure; 👤 each action once.
- **As built**: JPEG only, in sRGB, with the EXIF copied tag by tag (no IPTC or XMP). No share sheet. Unlike on the Mac, a collage shows a photo's crop. Folders don't move to another drive.

#### W4.11 Help, accessibility, standalone app (M)
- **Do**: Help sheet from the TS `HelpContent` (keys with Ctrl/Alt names on Windows); ARIA roles, focus rings,
  Reduce Motion (`prefers-reduced-motion`), High Contrast (`forced-colors`); the standalone **RawBoy Viewer** Tauri app
  in `windows/app` (identifier `app.rawboy.viewer`, icon from `branding/viewer.svg`, file associations, updater, release
  job attaching installers to Viewer releases); `E` opens RawBoy Desktop through `rawboy-desktop://` when installed
  (`PhotoHandOff`); real preview (R) hidden in the standalone app unless a provider exists (no ImageIO here); CDP smoke
  script like `tools/smoke.sh`.
- **Done when**: 👤 install the Viewer alone and cull a folder end to end; Narrator reads cells and buttons sensibly.
- **As built**: `windows/app` with its installers, updater and smoke test in the Viewer's CI. Nothing is released for Windows yet; the update key has to be set in that repository first.

#### W4.12 Browse mode in RawBoy Desktop (M) — RawBoy
- **Read**: `docs/desktop.md` Browse mode, `ios/Desktop/DesktopHandOff.swift`, `EngineRealPreview.swift`.
- **Do**: Desktop hosts the Viewer package with `viewerInHostWindow` (full-screen viewer as a Mode menu toggle,
  Ctrl+Alt+Enter for one opening), settings under the `desktop.browse.` prefix; `PhotoHandOff` in-process (E → Pro,
  Send to Auto as Looks / Film / As is with the Mac's As is rule); real preview (R, Compare) from RawBoy's WASM engine
  (as-shot develop, one at a time, sidecar orientation applied once); JPEG XL previews through the WASM `decodeJxl`;
  start in Browse; Explorer opens go to Browse.
- **Done when**: every Browse row in `docs/features.md` is ✓ or explained in the Windows column.
- **As built**: `web/src/desktop/browse.tsx` makes the Viewer's `AppModel` and shows it as the Browse page; the website keeps its own Browser. The app starts in Browse with the
  last folder; what Explorer or a second start hands over opens there, drops go to the mode on screen. `RawPictures.ts` is the Viewer's `RawDeveloper`: JPEG XL
  previews, thumbnails and Real preview from the engine the rest of the app uses (native, or WebAssembly), one photo at a time:
  the newest first, none that was passed (its signal is aborted), none while another mode is on screen. A half-size decode is used where it has the screen's pixels, and the
  develop runs in bands so that the page goes on. The app's process runs below normal priority (`photos.rs`), as decoding takes every core. As is from Browse, or through a
  `rawboy-desktop:` link, brings only what the sidecars hold, as on the Mac. Send to Packer came with W5.1; video is Phase 7.

---

### Phase 5: Pack mode extras (M) — RawBoy

#### W5.1 Packer on the desktop host
- **Read**: `docs/desktop.md` Packer, `docs/packer.md`, `ios/Desktop/PackerModel.swift`, web `PackerStore`.
- **Do**: the web Packer in the Pack tab, reading by path and writing through the host: output next to each file or into
  a folder keeping source folders; `-packed` names, never over an existing file; written to a hidden `.partial` and
  swapped in; XMP sidecars copied; source dates kept (host `set_times`); online-only files listed as failed without
  reading; Stop removes partial output; per-file progress, time left, taskbar progress, notification at the end;
  selection with context menu (Show in Explorer, Retry, Pack Again, Remove), Delete removes, Esc stops, jump to top.
- **Done when**: sizes on the same files within 1 % of the website's (same WASM), 👤 a 30-file run with Stop in the
  middle leaves no partial files.
- **As built**: `PackerStore` with `asApp` is the queue: files join a run, Stop aborts, finished files are packed again only when asked. The website
  keeps its own rules. `PlacedPacker.ts` wraps either engine and does the file work through `FileHost`: folder, sidecar, Recycle Bin, and no read
  of an online-only file. `NativePacker.ts` passes progress and Stop to `exports.rs` (`Packs`: a cancel token per file). The DNG is written
  as `.rawboy-….tmp`, gets the raw's dates, and then its name; quitting stops the packs first, so no temporary file is left.
  In the list: `rowSelection.ts` (Explorer's clicks and keys) and the Viewer's menus (`MenuHost` with `overPage`). Browse's Send to RawBoy Packer
  is `PhotoHandOff.sendToPacker`. Stop with the WebAssembly engine (an app without its DLLs) lets the files being packed finish.

---

### Phase 6: release 1.0 on Windows (M)

- **W6.1 Signing**: left out for now (D4). SmartScreen warns on every download, and `docs/windows.md` says what to click.
- **W6.2 Hardening**: crash reports to a local file with a Share action (as Android's `CrashLog`), WebView2 process
  failure handling (reload the view, keep sidecar writes), low-memory behaviour (`ImageStore` and Auto lanes scale to
  RAM), antivirus/sync-client sharing violations, very long paths, network drives, a folder of 20,000 photos.
  - **As built**: nearly all of it is in the Viewer's `rawboy-shell` (0.7.6), so both apps have it. `crash.rs` keeps reports in
    `%LOCALAPPDATA%\<app>\crash`: the page's crashes and uncaught errors, panics, the last steps, and Windows' own event log, which knows
    about crashes in the DLLs. The Share action is copying the text or showing the file in Explorer. `processes.rs` loads a crashed page
    again (twice in two minutes at most) and starts the app again when all of WebView2 is gone.
  - Taskbar progress also keeps the computer awake and makes signing out show a reason. `memory.rs` tells when little memory is left:
    `ImageStore` halves, and Auto's extra lanes rest for a minute.
  - Sharing violations: reads are tried again for half a second, as writes were. Long paths and network drives were handled in W1 already.
  - 20,000 photos open in 0.6 s in Chrome. Rating all of them took 80 s, as the screen was drawn after every sidecar; now 0.6 s.
  - Not done: memory dumps (they hold parts of photos), and ejecting a drive while its folder is watched.
- **W6.3 Docs**: `docs/windows.md` final, Viewer `README.md` Windows section, `PLAN.md` §8 row "Windows" updated,
  features matrix Windows column complete, changelog fragments.
- **Done when**: 👤 the owner's acceptance pass on a real Windows machine. The VM has covered the everyday work, so what is left is what
  only a real PC, or a second release, can show:
  - [ ] An installed 1.32.0 offers the next release, installs it, and keeps presets and settings.
  - [ ] AI denoise and Portrait blur's depth estimate run on the graphics card.
  - [ ] Auto analyses and exports a folder of 100 raws or more.
  - [ ] Touchpad and touch: pinch, pan and swipe in Browse's viewer and in Pro.
  - [ ] A second display with another scale: move the window there, open the viewer on it, unplug it.
  - [ ] The ARM64 installer on an ARM PC or VM.

---

### Phase N: native engine on Windows (required, before Phase 3) — RawBoy

The web's limits this removes: WebAssembly's speed (1.3-2× slower than native), its 8-thread pool, its 4 GB memory
ceiling, the copy of every decoded image out of WASM memory, ONNX on WebGPU instead of the GPU's own ML path, and file
writes through browser APIs. The C++ is the same code the Mac, iOS, Android and the web build, so there is nothing to
port: only to build, bind and wire in.

#### WN.1 Build the engine for Windows (L)
- **Read**: `ios/native/CMakeLists.txt`, `build.sh`, `rawboy_native.h/.cpp`, `rawboy_jpeg.h`, `rawboy_pack.cpp`,
  `web/native/CMakeLists.txt` (flags, `libraw_parallel.cpp`), `engine/src/main/cpp/dng_sdk.cmake`, `jpegli.cmake`,
  `CLAUDE.md` (LibRaw unmodified, DNG SDK patching, the two Highway versions, `LIBRAW_OWN_SWAB` lessons).
- **Do**: `windows/native/CMakeLists.txt` building `rawboy_native.dll` (LibRaw unmodified under CDDL, decoders, lens
  opcodes, noise, blemish/heal, display sources, `dng_pack.cpp`, `camera_lens_data.cpp`, DNG SDK with `qWinOS=1`) and
  `rawboy_jpeg.dll` (jpegli + its Highway), separate because libjxl bundles another Highway (as the iOS frameworks);
  clang-cl (LLVM) for x64 and ARM64, `-O3`, AVX2 off by default (x64 baseline SSE4.2, with a runtime-dispatched path
  only where Highway already does it); LibRaw's slow steps through `libraw_parallel.cpp` with the thread count = logical
  cores (not 8); export only `rb_*`. The DNG SDK comes from `tools/ci/fetch-dng-sdk.sh` in CI.
- **Tests**: a host harness (`windows/native/harness/`) that decodes every file in a test folder and prints hashes of
  the linear output; CI compares them with the Linux/WASM build's hashes for the generated fixtures (bit-identical
  rule); with `RAWBOY_SAMPLES` the same over real raws (👤).
- **Done when**: both DLLs build in CI for x64 and ARM64; hashes match; decode timings printed for the sample set.

#### WN.2 Rust binding (M)
- **Do**: crate `windows/crates/rawboy-native` (bindgen over the two headers at build time, `libloading` so a missing or
  broken DLL falls back to WASM instead of failing to start), a safe wrapper (`RawImage` owning `rb_close`, `Pack`,
  `JpegWriter`), every call on a blocking thread pool, never the UI thread; panics and C++ exceptions turned into errors.
- **Done when**: Rust tests decode, measure noise, heal one stroke and pack one file from the fixtures.

#### WN.3 Zero-copy hand-over to the webview (M)
- **Do**: the generic transport (allocate, post with a header, release, leak accounting) goes in `rawboy-host`
  (Viewer repo, MIT) so the Viewer's WIC previews use it too; RawBoy's part is the engine glue. Host side: allocate decoded images (linear Rec.2020 half floats, the WASM decoder's layout) directly in a
  WebView2 shared buffer (`CreateSharedBuffer`), so C++ writes into memory the page can see; post it with
  `PostSharedBufferToScript` (read-only where the page only reads) and a JSON header (size, orientation, clip level,
  metadata as the WASM `DecodedImage` has); release when the page says so (`ICoreWebView2SharedBuffer::Close` +
  script-side `chrome.webview.releaseBuffer`) and on page reload. TS side: `NativeImage` in `web/src/platform/` that
  turns the buffer into the same shape `PhotoSession` gets from `decoder.worker.ts`.
- **Tests**: a 300 MB buffer round trip timed (< 10 ms target), no leak after 200 opens (process private bytes flat).
- **Done when**: Pro can draw a natively decoded photo with the same pixels as the WASM path (readback diff 0).
- **As built**: the transport is `SharedBytes` (`rawboy-host`) and `SharedBuffers` (`@rawboy/viewer/host-tauri`). The decoded photo
  stays in the engine, as the WASM worker keeps it; the page gets the previews and tiles it asks for, each written straight into
  shared memory. Details travel in the command's own answer, not in a header. The host lets go as it posts, so nothing has to be
  released on a reload; memory the page only forgets was collected in time (60 x 64 MB: at most 141 MB more in use). 300 MB took 20 to
  45 ms on a CI runner, nearly all of it Windows making the memory. `src-tauri/src/photos.rs` and `web/src/desktop/NativeDecoder.ts`
  are the engine's part.

#### WN.4 Native decoder behind the worker protocol (L)
- **Read**: `web/src/worker/protocol.ts`, `decoder.worker.ts`, `engine/raw/RawImage.ts`, `session/PhotoSession.ts`,
  `ui/auto/AutoStore.ts` (`analysisLanes`, `decodeLock`).
- **Do**: a `NativeDecoderClient` that answers the same messages as the decoder worker (open full / draft, display
  sources, `noiseLevel`, `syncHeal` on the image the host keeps, `decodeJxl`, tiles for 100% and export, metadata), so
  `PhotoSession`, `AutoAnalysis` and the Packer don't change; chosen when the native engine loaded, WASM otherwise
  (one switch in `platform/host.ts`). Auto's lanes on the desktop host follow the Mac: min(3, cores / 3, GB / 6), each
  with its own native decode, no shared lock.
- **Tests**: the web's engine tests that decode run once against WASM and once against native on Windows CI; outputs
  equal.
- **Done when**: Pro and Auto run end to end on native decoding; timings against WASM printed (expect ≥ 1.5× faster).
- **As built**: `NativeDecoder.ts` answers for raws, JPEGs and TIFFs: open, draft, previews, tiles, noise, blemishes, healing (its lists
  travel as bytes, not JSON) and `decodeJxl`. Healing writes while tiles may be read, so each photo is behind a lock. It says how many
  lanes Auto gets (`Decoder.lanes`) and all of them use it. WebAssembly starts only when something needs it: HEIC and PNG, which the
  browser decodes (HEIC needs Windows' own codecs, W4.1), exports (WN.5) and the Packer (WN.5), and everything when the DLLs don't load or
  `localStorage['rawboy.desktop.nativeEngine']` is `off`. The DLLs are in the installers (`windows-native.yml` builds them) and bring the
  Visual C++ runtime with them. `rawboyCompareDecoders` compares both in CI (`windows/tools/smoke.mjs`), with a 24 MP raw for the times: equal to the
  last bit, except blemish scores and healed pixels, where Windows' `log` and `exp` round otherwise (one step of a half float at most).

#### WN.5 Native export, files written by the host (M)
- **Do**: export bands read back from WebGL into a shared buffer (`readPixels` into the buffer's `ArrayBuffer`), then
  `rb_jpeg_*` / the TIFF writer in the host write the file straight to its folder (no Blob, no download, no copy of the
  whole image in JS); Auto's Export all runs encodes in parallel up to the core count and memory; the Packer calls
  `rb_pack_to_file` per file on its own big-stack thread, files in parallel as on the Mac.
- **Done when**: exports byte-identical to the WASM path's for the same pixels (jpegli is deterministic); a 300-photo
  Export all timed against the Mac.
- **As built**: the page copies each developed band into memory it shares with the host (`RowMemory.ts`, `rows.rs`; up to 256 MB, used again for
  the next bands) and doesn't wait for it, so the GPU works on while the host encodes. As bodies of commands, 24 MP took 1.5 s to get there. The host
  (`windows/src-tauri/src/exports.rs`) writes a `.rawboy-….tmp` file in the target folder and `keep_file` gives it the first free name, so
  nothing is overwritten and nothing half written is left. TIFF strips are compressed in Rust on every core (`TiffWriter.ts`'s bytes), the page
  adds the header. Area downscaling is native too. Export all runs as many photos at once as Auto analyses (`Decoder.lanes`, up to 3), taking
  turns on the GPU. Pro's exports without a folder go to Downloads. The Packer's engine (`NativePacker.ts`) waits for its tab (W5.1).
  `rawboyCompareExports` and `rawboyComparePacked` compare the files in CI: the same bytes for TIFFs, smaller pictures and lossless JPEG packs.
  jpegli and libjxl round otherwise than in WebAssembly (they use what instructions the processor has), so JPEGs and JPEG XL packs have other
  bytes: there the pictures are compared, lossless ones have to be equal and lossy ones stay within `APART` in `smoke.mjs`.
  A developed 24 MP photo on GitHub's 4-core runner, native against WebAssembly: JPEG 0.6 / 0.8 s, 16-bit TIFF 1.5 / 3.3 s, 8-bit TIFF
  0.7 / 1.2 s; packed as lossless JPEG 0.9 / 2.7 s, small 3.6 / 5.6 s, micro 2.9 / 4.6 s, lossless JPEG XL 13.8 / 16.1 s.
  Export all of a real batch on the owner's PC (20 threads, RTX 3080 Ti): about 1.5 times the Mac's time, which they accept.

#### WN.6 Native AI on DirectML (M)
- **Do**: ONNX Runtime (MIT) with the DirectML execution provider in the host for AI denoise, depth and the face parser
  (the web's ONNX models, same pre/post-processing ported from the TS callers, tiles exchanged through shared buffers);
  CPU provider fallback; MediaPipe skin stays in the webview (GPU) for now.
- **Done when**: AI denoise tiles match the WebGPU path within its tolerance; per-tile time printed against WebGPU and
  the Mac's Core ML.
- **As built**: the crate `windows/crates/rawboy-ai` runs the web's two network files in ONNX Runtime 1.24.4 with DirectML 1.15.4, whose DLLs
  come with the app (`windows/native/fetch_ai_runtime.py`; Windows' own are older), with the four Visual C++ libraries Microsoft's build needs.
  It takes the fastest graphics card, or the processor when there is none or the card fails, and frees a network after 30 s without work.
  AI denoise's tiles are cut and blended in Rust (`denoise.rs`, a port of `denoiseTiled`; both have the same tests); depth's picture is still
  prepared by the page. `windows/src-tauri/src/ai.rs` has the commands, `web/src/desktop/NativeAi.ts` the page's side behind `AiHost`: when the app
  can't, the page runs the networks as before. ONNX Runtime's telemetry is off.
  The face parser stays in the page: its network isn't shipped anywhere (`tools/face_parsing`), so there is nothing to run yet.
  CI has no graphics card. The crate's tests compare DirectML on WARP (Windows' graphics card in software) with the processor, and
  `rawboyCompareAi` in `smoke.mjs` the app on the processor with the page. The time per tile on a real card is in the page's console (`[ai] denoise`).
  Measured by CI on its processor, native against the page's WebAssembly: AI denoise 287 ms a tile against 2595 ms, the same picture; depth 413 ms
  against 2254 ms, 0.4 % apart on average. Not measured yet: DirectML on a real card against WebGPU's 198 ms a tile (W0.2).

### Phase 7: Video mode (optional, last)

The Mac's Video mode is AVFoundation + Metal and doesn't come along. On Windows, build on the web's `web/src/video`
(WebCodecs + mediabunny) and `web/src/montage`, porting the Mac editor's pure model (`VideoProject` `.rbvideo` v2,
`VideoTimeline` spans, `Montage.swift`'s plan, which is itself a port of the web's) and its UI to React. Gate it on W0.2's
WebCodecs results (H.264 encode is expected; HEVC needs the HEVC Video Extensions and hardware support; ProRes isn't
available: export H.264/HEVC only). ffmpeg proxies follow the Mac's rule (found if installed, run as a separate program,
never bundled). Steps to be written when Phases 3-4 are done.

---

## Part D: decisions for the owner

| # | Decision | Recommendation |
|---|---|---|
| D1 | Stack | **Tauri 2 + RawBoy Web**, with Electron as the fallback if Phase 0 fails a must-have. |
| D2 | Where the Viewer's Windows code lives | **Viewer repo, MIT** (`web/` package + `rawboy-host` crate + standalone app); RawBoy depends on a tag. |
| D3 | Minimum Windows | **Windows 11 23H2+, x64 and ARM64**; Windows 10 untested. |
| D4 | Code signing | **Unsigned for now** (decided 2026-12-23). Azure Artifact Signing (about $10 a month) takes individuals from the USA and Canada only, and organisations from there, the EU, the UK and a few more (checked 2026-12-23). What is left for an individual elsewhere: the **Microsoft Store** (an MSIX package, free, Microsoft signs it, no SmartScreen warning), or a certificate for a person from a CA with cloud signing ($129 a year and a signing subscription at SSL.com; SmartScreen still warns until the app has a reputation). |
| D5 | A Windows machine for 👤 checks | A Windows 11 ARM64 VM on the Mac covers most checks; touch, pen, a second monitor and an x64 GPU need a real PC (or a Surface) for W4.5, W4.6 and W6. |
| D6 | First Windows release | **With everything but Video**: RawBoy 1.32.0 (2026-12-23), and RawBoy Viewer 0.7.6. |
| D7 | Video mode on Windows | **Later** (Phase 7), after 1.0. |
| D8 | Microsoft Store | Not now; GitHub Releases + the updater. MSIX/Store can come after 1.0. |

## Appendix: step list

| Step | Repo | Size | Depends on |
|---|---|---|---|
| W0.1 Tauri spike app | RawBoy | S | — |
| W0.2 Probe and measurements | RawBoy | M | W0.1 |
| W0.3 Go / no-go | RawBoy | S | W0.2 |
| W1.1 Host interfaces | Viewer | M | W0.3 |
| W1.2 Package wiring + local switch | both | S | W1.1 |
| W1.3-W1.8 Kit port to TS | Viewer | 6 × M | W1.1 (parallel) |
| W1.9 Website onto `FileHost` | RawBoy | M | W1.2 |
| W2.1 Host: scan, reads, places | Viewer | M | W0.3 |
| W2.2 Host: writes, moves, bin | Viewer | M | W2.1 |
| W2.3 Host: watching | Viewer | S | W2.1 |
| W2.4 Tauri plugin + `TauriFileHost` | Viewer | M | W1.1, W2.1-W2.3 |
| W2.5 Shell | RawBoy | M | W2.4 |
| W2.6 Packaging, updater, release | RawBoy | M | W2.5, D4 |
| WN.1 Engine DLLs for Windows | RawBoy | L | W0.3 |
| WN.2 Rust binding | RawBoy | M | WN.1 |
| WN.3 Zero-copy hand-over | both | M | WN.2, W2.4 |
| WN.4 Native decoder in the protocol | RawBoy | L | WN.3 |
| WN.5 Native export and Packer | RawBoy | M | WN.4 |
| WN.6 Native AI (DirectML) | RawBoy | M | WN.3 |
| W3.1 Desktop entry, modes | RawBoy | M | W1.9, W2.5, WN.4 |
| W3.2 Pro sidecars, filmstrip | RawBoy | M | W3.1 |
| W3.3 Pro desktop layout | RawBoy | L | W3.1 |
| W3.4 Pro export, batch | RawBoy | M | W3.2 |
| W3.5 Auto desktop | RawBoy | L | W3.1 |
| W3.6 Hand-offs | RawBoy | S | W3.2, W3.5 |
| W3.7 Docs, pre-release | RawBoy | S | W3.1-W3.6, W2.6 |
| W4.1 Imaging core | Viewer | L | W1.5, W1.6, W2.4, WN.3 (shared-buffer transport) |
| W4.2 Thumbnails | Viewer | M | W4.1 |
| W4.3 Settings, theme, model | Viewer | M | W1.8 |
| W4.4 Browser | Viewer | L | W4.2, W4.3 |
| W4.5 Canvas | Viewer | L | W4.1, W1.7 |
| W4.6 Viewer window, edge panels | Viewer | L | W4.5 |
| W4.7 Info panel | Viewer | M | W4.6 |
| W4.8 Culling | Viewer | L | W1.4, W2.3, W4.4 |
| W4.9 Crop, compare, slideshow | Viewer | L | W4.6, W4.8 |
| W4.10 File actions | Viewer | L | W4.8 |
| W4.11 Help, a11y, standalone app | Viewer | M | W4.4-W4.10 |
| W4.12 Browse mode in Desktop | RawBoy | M | W4.11, W3.6 |
| W5.1 Pack extras | RawBoy | M | W3.1, WN.5 |
| W6.1-W6.3 Release 1.0 | both | M | all above |
| W7.x Video | RawBoy | — | to be written |
