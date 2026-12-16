# RawBoy Camera (iOS) — Computational Capture Plan & Task Backlog

Unified, dependency-ordered backlog for **RawBoy Camera (iOS)** combining three Dec 13, 2026 research tracks:
1. **Deeper RAW** — Highlight protection (`DR`), `BaselineExposure` DNG patching, Bayer burst merge + highlight bracket.
2. **Dark / Night Photography** — Manual Bayer burst merge, CoreMotion stability/tripod advisor, steady sigma-clip stacking, future neural/astro experiments.
3. **ND-Free Long Exposure** — Unified Long Exposure mode with scene presets (Sky, Water, Remove People, Night Trails, Daytime Traffic), Bayer + Apple Log 30 fps Metal paths, 16-bit Linear RGB DNG.

---

## How Agents Update This File

When working on a task or wave from this plan:
1. **Before coding:** Read the **Status Tracker** below so you build on already-merged work and avoid duplicating completed tasks.
2. **During/at the end of your PR:** Update this file in the same PR:
   - Change the task status in the **Status Tracker** (`pending` → `done` with PR number, e.g. `done (#710)`), and check its box (`[ ]` → `[x]`).
   - Add a brief line under **Implementation Notes** if you changed any file paths, API signatures, or discovered constraints that downstream tasks should know.
3. **Workflow & testing reality:** There is no dedicated personal iPhone for lab profiling. The owner deploys builds one by one and runs quick 1–2 minute casual sanity checks on a borrowed iPhone. Therefore:
   - **CI / macOS carries verification:** Verify pure-Swift logic, Metal kernels, C++ algorithms, and DNG write→decode round-trips with `tools/burst_merge/run.sh` (ASan/UBSan + TSan) and `xcodebuild test -scheme RawBoyEngineTestsMac -destination 'platform=macOS'`.
   - **Defensive runtime adaptation:** Query `maxBracketedCapturePhotoCount`, `exposureRanges`, `thermalState`, and `#available` APIs dynamically at runtime with safe fallbacks rather than hardcoding per-model assumptions.
   - **Safe everyday defaults:** Keep every new capture mode opt-in (off by default or explicit mode selection) so everyday ProRAW shooting never regresses.

---

## Global Rules (Apply to Every Task)

Follow [`CLAUDE.md`](../CLAUDE.md) plus these plan-specific rules:
- **Clean-room & licensing:** NEVER read, copy, or port GPL/AGPL/non-commercial repos (`hdr-plus-swift`, `hdrplus-python`, `MotionCam`, `HDRMerge`, `LED`, `BracketIRE`, `Magic Lantern cr2hdr`). Never bundle third-party neural weights without an explicit commercial weight licence.
- **Naming:** Never use camera/film makers' trademarks in UI, code, or strings (no "Fujifilm", "DR200/DR400", "Night Sight", etc.). Use plain labels (`DR`, `Off / +1 / +2`, `Burst merge`, `Long exposure`).
- **Localization & Help:** Add every user-facing string to both `ios/Camera/i18n/Strings.swift` and `ios/Camera/i18n/StringsUk.swift`, document user-visible controls in `ios/Camera/ui/Help.swift`, and keep `StringsTests` passing.
- **Unit tests in `ios/project.yml`:** Register any new pure-Swift camera files under both `RawBoyEngineTests` and `RawBoyEngineTestsMac` so macOS CI compiles and tests them.
- **User stays in control:** Stability/tripod helpers advise shutter/frame counts and never silently override the user's manual settings.
- **Commercial release note (non-blocking for private builds):** Review patent `US9077913B2` (HDR+ / burst merge) before releasing multi-frame Bayer burst merge publicly on the App Store.

---

## Status Tracker

| Wave | Task | Title | Size | Depends On | Verify | Status |
| --- | --- | --- | --- | --- | --- | --- |
| Wave 1 | `T0.1` | Extend `DeviceReport` + Debug multi-frame capability probe | S | — | CI / Debug | `done` (#710) |
| Wave 1 | `T0.2` | Debug A/B helper for ProRAW `setExposureTargetBias` vs custom | S | — | CI / Debug | `done` (#710) |
| Wave 1 | `T0.3` | Linear 16-bit DNG decode test + offline water script | S | — | CI | `done` (#710) |
| Wave 1 | `T1.1` | Native `BaselineExposure` delta patching in DNG rewriter | S | — | CI | `done` (#710) |
| Wave 2 | `T1.2` | Highlight Protection (`DR`: Off / +1 / +2 EV) capture & develop | M | `T1.1` | CI | `done` (#711) |
| Wave 2 | `T1.3` | Add `DR` control to `ManualPanel`, localization & Help | S | `T1.2` | **Phone 60s** | `done` (#711, phone ok) |
| Wave 3 | `T2.1` | Port `burst_merge` & `long_exposure` to iOS `RawBoyNative` + entitlement | S | — | CI | `done` (#712) |
| Wave 3 | `T2.2` | Native merged/stacked 16-bit CFA DNG writer (reference-DNG clone) | M | `T2.1` | CI | `done` (#712) |
| Wave 3 | `T2.3` | Defensive Bayer bracket capture & streaming merge in `CameraController` | M | `T2.1`, `T2.2` | CI | `done` (#712) |
| Wave 4 | `T3.1` | Wire Bayer burst merge into `CameraViewModel`, `PhotoSaver` & Settings | M | `T2.2`, `T2.3` | **Phone 2m** | `done` (#715, phone ok) |
| Wave 4 | `T3.2` | Add Highlight Bracket (`-2 EV` tail frames) to iOS burst merge | M | `T3.1` | **Phone 60s** | `done` (#715 + hl fix) |
| Wave 4 | `T3.3` | CoreMotion stability detector & exposure/frame advisor | S | — | CI | `done` (#715) |
| Wave 4 | `T3.4` | Multi-frame capture progress HUD & early-stop-keeping-result | S | — | **Phone 60s** | `done` (#715, phone ok) |
| Wave 5 | `T4.1` | Upgrade `long_exposure.h` with sigma-clip & triple accumulator | M | `T2.1` | CI (C++ host) | `done` |
| Wave 5 | `T4.2` | Unified Long Exposure preset model & Bayer tripod capture loop | M | `T2.2`, `T3.4`, `T4.1` | CI | `done` |
| Wave 5 | `T4.3` | Micro-shake alignment & static `-2 EV` highlights for Bayer Long Exposure | M | `T4.2` | **Phone 60s** | `done` (phone check pending) |
| Wave 5 | `T4.4` | Unified Long Exposure UI, preset picker & localization | S | `T4.2`, `T3.3` | **Phone 2m** | `done` (phone check pending) |
| Wave 6 | `T5.1` | Native 16-bit Linear RGB DNG writer (Adobe DNG SDK) | M | `T0.3`, `T2.2` | CI | `done` |
| Wave 6 | `T5.2` | Metal live video accumulator (Apple Log 30 fps → Mean, Max, Diff + preview) | M | — | CI (Metal) | `done` |
| Wave 6 | `T5.3` | Wire 30 fps Video Water & Night Trails presets + post-capture look picker | M | `T5.1`, `T5.2`, `T4.4` | **Phone 2m** | `done` (phone check pending) |
| Wave 7 | `T6.1` | Experimental: Daytime Traffic motion blur (`VTFrameProcessor`, iOS 26+) | L | `T5.2` | Phone 60s (opt) | `pending` |
| Wave 7 | `T6.2` | Experimental: `CIRAWFilter` v9 on merged DNGs (iOS 27+) | S | `T3.1` | Optional | `pending` |
| Wave 7 | `T6.3` | Optional: Clean-room local shadow lift for high-DR shots | M | `T1.2` / `T3.2` | Optional | `pending` |
| Wave 7 | `T6.4` | Future spikes: Astro sky/ground split, own PMRID denoiser, ProRes RAW 60 fps | L | Wave 4–6 | Optional | `pending` |

---

## Dependency Overview

```mermaid
flowchart TD
    W1["Wave 1: T0.1, T0.2, T0.3, T1.1 (Done #710)"] --> T12["T1.2: DR Highlight Protection"]
    T12 --> T13["T1.3: DR in ManualPanel (Phone 60s)"]

    T21["T2.1: Port burst_merge + long_exposure"] --> T22["T2.2: Merged CFA DNG Writer"]
    T21 --> T23["T2.3: Bayer Bracket Capture"]
    T22 --> T31["T3.1: Bayer Burst Merge + Settings (Phone 2m)"]
    T23 --> T31
    T31 --> T32["T3.2: -2 EV Highlight Bracket (Phone 60s)"]
    T33["T3.3: CoreMotion Stability Advisor"] --> T44
    T34["T3.4: Progress HUD & Early-Stop (Phone 60s)"] --> T42

    T21 --> T41["T4.1: Sigma-Clip & Triple Accumulator C++"]
    T41 --> T42["T4.2: Bayer Long Exposure Pipeline"]
    T22 --> T42
    T42 --> T43["T4.3: Micro-Shake Align + -2 EV (Phone 60s)"]
    T42 --> T44["T4.4: Long Exposure Presets UI (Phone 2m)"]

    W1 --> T51["T5.1: 16-bit Linear RGB DNG Writer"]
    T22 --> T51
    T52["T5.2: Metal 30 fps Apple Log Accumulator"] --> T53["T5.3: Video Water + Night Trails + Post-Pick (Phone 2m)"]
    T51 --> T53
    T44 --> T53

    T53 --> W7["Wave 7: Experimental (T6.1 - T6.4)"]
```

---

## Wave 1 — Diagnostics & DNG Rewrite Foundation (`done`, #710)

- [x] **T0.1 · Extend `DeviceReport` + Debug Multi-Frame Capability Probe** *(#710)*
  - Files: `ios/Camera/report/DeviceReport.swift`, `ios/Camera/capture/CameraController.swift`, `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/SettingsSheet.swift` (`#if DEBUG`)
  - Scope: Report per-lens `maxBracketedCapturePhotoCount` (Bayer & ProRAW), available raw pixel formats, highest `CIRAWFilter.decoderVersion`, and `#available(iOS 26, *)` `VTFrameProcessor` motion blur availability (`VTMotionBlurConfiguration.isSupported`); add `#if DEBUG` 3×8 Bayer burst benchmark probe logging timings, `phys_footprint` / `os_proc_available_memory`, and `thermalState`.
- [x] **T0.2 · Debug A/B Helper for ProRAW `setExposureTargetBias` vs `setExposureModeCustom`** *(#710)*
  - Files: `ios/Camera/capture/CameraController.swift`, `ios/Camera/CameraSettings.swift`, `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/SettingsSheet.swift` (`#if DEBUG`)
  - Scope: `#if DEBUG` toggle (`ProRawExposureMode`) to test ProRAW AE target bias (`.balanced`) vs custom exposure (`.speed`), logging `isAppleProRAWEnabled`, `photoQualityPrioritization`, `exposureTargetBias`, `iso`, `duration`, and decoded `BaselineExposure`. Release builds untouched.
- [x] **T0.3 · Linear 16-bit DNG Decode Round-Trip Test + Offline Water Script** *(#710)*
  - Files: `ios/EngineTests/LinearDngDecodeTests.swift`, `tools/long_exposure/eval_video_avg.py`
  - Scope: Unit test decoding a synthetic 16-bit `LinearRaw` RGB DNG through `RawImage.open` (verifying dimensions, D65 white point, 4 color quadrants, and `+1 EV` `BaselineExposure` scaling); offline script comparing full-rate vs stride-subsampled (`--sub-fps 5`) Apple Log averaging (with `--self-test`).
- [x] **T1.1 · Native `BaselineExposure` Delta Patching in DNG Rewriter** *(#710)*
  - Files: `engine/src/main/cpp/rawboy.h`, `engine/src/main/cpp/dng_transcode.cpp`, `ios/native/rawboy_native.h`, `ios/native/rawboy_native.cpp`, `ios/Engine/app/rawboy/export/DngPreview.swift`, `ios/EngineTests/DngRewriteTests.swift`
  - Scope: Add `baselineExposureDelta` to `rewriteDng` / `rb_dng_rewrite` / `DngPreview.rewrite` (works with or without preview/lossy JXL, preserves `Orientation` and `"RBDP"` depth trailer); verified by `DngRewriteTests` on macOS CI with Adobe DNG SDK.

---

## Wave 2 — Deeper RAW: Highlight Protection (`DR` Mode)

- [x] **T1.2 · Implement Highlight Protection (`DR`: Off / +1 / +2 EV) Capture & Develop Pipeline** *(#711)*
  - **Size:** M · **Depends on:** `T1.1` · **Verify:** CI / macOS tests
  - **Files:** `ios/Camera/capture/ExposureProgram.swift`, `ios/Camera/CameraSettings.swift`, `ios/Camera/capture/CameraController.swift`, `ios/Camera/capture/PhotoSaver.swift`, `ios/Camera/CameraViewModel.swift`, `ios/EngineTests/ExposureProgramTests.swift`
  - **Scope:**
    - Add `HighlightProtection` (`.off`, `.ev1`, `.ev2`, default `.off`) to `CameraSettings`.
    - On **ProRAW**, apply `-drEv` via `setExposureTargetBias` keeping `.balanced` quality prioritization so Apple's multi-frame fusion stays active; on **Bayer**, apply `-drEv` via `ExposureProgram` manual exposure. Reset bias cleanly on release/lens switch.
    - Track `drEv` separately from user `exposureEv` in `CaptureResult`: develop lifts brightness back by `+drEv` (leaving user `exposureEv` untouched), and saved DNGs get `baselineExposureDelta: +drEv` via `DngPreview.rewrite` (in one pass with embedded preview if enabled).
    - Auto-bypass `DR` when flash is on, lens is JPEG-only, or manual ISO/shutter is held; skip viewfinder scale calibration when `DR != .off`.
    - Passively log `proRaw`, `prioritization`, `targetBias`, `iso`, `duration`, and decoded `BaselineExposure` in `OSLog`.
  - **Done when:** Unit tests cover `exposureEv` + `drEv` math for develop and DNG `BaselineExposure`, and `RawBoyEngineTestsMac` passes.

- [x] **T1.3 · Add `DR` Control to `ManualPanel`, Localization & Help** *(#711; verified on iPhone 17 Pro Max, 2026-12-16)*
  - **Size:** S · **Depends on:** `T1.2` · **Verify:** **Quick phone check (~60s)**
  - **Files:** `ios/Camera/capture/DialMath.swift`, `ios/Camera/ui/ManualPanel.swift`, `ios/Camera/ui/CameraScreen.swift`, `ios/Camera/i18n/Strings.swift`, `ios/Camera/i18n/StringsUk.swift`, `ios/Camera/ui/Help.swift`, `ios/EngineTests/DialMathTests.swift`, `ios/EngineTests/StringsTests.swift`
  - **Scope:**
    - Add `.dr` to `ManualControl` (photo mode only; dimmed/disabled when flash or manual ISO/shutter is active). Plain label **`DR`**, values **`Off` / `+1` / `+2`** (no brand names), second tap returns to `Off`, VoiceOver labels, Help text (en + uk).
  - **Quick 60s check on borrowed iPhone:** Point indoors at a bright window/lamp → snap `DR Off` vs `DR +2` → confirm viewfinder & JPEG brightness match while highlights hold more detail and DNG opens at normal brightness in Photos.

---

## Wave 3 — Shared Multi-Frame RAW Foundation (`done`, #712)

- [x] **T2.1 · Port `burst_merge` & `long_exposure` to iOS `RawBoyNative` + Memory Entitlement** *(#712)*
  - **Size:** S · **Depends on:** None · **Verify:** CI / macOS tests
  - **Files:** `ios/native/CMakeLists.txt`, `ios/native/rawboy_native.h`, `ios/native/rawboy_native.cpp`, `ios/Engine/app/rawboy/raw/BurstMerger.swift`, `ios/Engine/app/rawboy/raw/LongExposureStacker.swift`, `ios/project.yml`, `ios/EngineTests/BurstMergeTests.swift`
  - **Scope:**
    - Compile `engine/src/main/cpp/burst_merge.cpp` into `rawboy_native`.
    - Expose C APIs `rb_burst_*` (`create/add_frame/set_gain/set_levels/set_color/finish/output_levels/frame_weights/destroy`) and `rb_long_exposure_*` (`create/add_frame/finish/destroy`), exported as `_rb_*`.
    - Add Swift wrappers (`deinit` destroys native handles) and add `com.apple.developer.kernel.increased-memory-limit: true` entitlement for `RawBoyCamera` in `ios/project.yml`.
  - **Done when:** `BurstMergeTests` passes on macOS verifying ~√N noise reduction and highlight-extend `outputLevels`.

- [x] **T2.2 · Build Native Merged/Stacked 16-bit CFA DNG Writer (Reference-DNG Clone)** *(#712)*
  - **Size:** M · **Depends on:** `T2.1` · **Verify:** CI / macOS tests
  - **Files:** `engine/src/main/cpp/dng_cfa_write.cpp` (new), `engine/src/main/cpp/rawboy.h`, `ios/native/CMakeLists.txt`, `ios/native/rawboy_native.h`, `ios/native/rawboy_native.cpp`, `ios/Engine/app/rawboy/export/MergedDngWriter.swift` (new), `ios/EngineTests/MergedDngWriterTests.swift` (new)
  - **Scope:**
    - Add `rb_dng_extract_stage1(...)` to reliably extract 16-bit Bayer pixels, dimensions, `black[4]`, `white`, `cfa[4]`, and `asShotNeutral[3]` from an iOS Bayer DNG.
    - Add `rb_dng_write_merged_cfa(...)`: clones reference frame's DNG via Adobe DNG SDK, swaps stage-1 image with merged `uint16_t` pixels (`dng_simple_image`), updates `BlackLevel`, `WhiteLevel`, `BaselineExposure += extraBaselineEv`, scales `NoiseProfile`, embeds optional JPEG preview, and writes lossless DNG preserving ColorMatrix, Calibration, OpcodeLists/GainMaps, EXIF, GPS, and Orientation.
  - **Done when:** `MergedDngWriterTests` round-trips a fixture Bayer DNG with modified pixels + `+1.5 EV` `extraBaselineEv`, re-decodes with `RawImage.open`, and asserts dimensions, WB, orientation, `baselineExposure`, and pixel brightness.

- [x] **T2.3 · Defensive Bayer Bracket Capture & Streaming Merge in `CameraController`** *(#712)*
  - **Size:** M · **Depends on:** `T2.1`, `T2.2` · **Verify:** CI / macOS tests
  - **Files:** `ios/Camera/capture/BurstCapturePlan.swift` (new pure-Swift), `ios/Camera/capture/CameraController.swift`, `ios/EngineTests/BurstCapturePlanTests.swift` (new)
  - **Scope:**
    - `BurstCapturePlan` dynamically reads `photoOutput.maxBracketedCapturePhotoCount` (chunks into ≤ max bracket size; gracefully falls back to single shot if `< 2`), clamps ISO/duration to `exposureRanges`, and supports optional tail EV offsets.
    - `CameraController.captureBayerBurst(...)` uses `AVCapturePhotoBracketSettings` + `AVCaptureManualExposureBracketedStillImageSettings`, keeps frame 0's full DNG as reference template, extracts each frame's 16-bit Bayer pixels, streams into `BurstMerger.addFrame` + `setGain` immediately, and releases each `AVCapturePhoto` buffer right away.
    - Supports clean early cancellation returning frames captured so far and always restores AE/lens state on interruption.
  - **Done when:** `BurstCapturePlanTests` covers chunking, clamping, fallback `< 2`, and tail EV offsets; `RawBoyEngineTestsMac` passes.

---

## Wave 4 — Night & High-DR Bayer Burst Merge

- [x] **T3.1 · Wire Bayer Burst Merge into `CameraViewModel`, `PhotoSaver` & Settings** *(#715 Bayer path verified on iPhone 17 Pro Max, 2026-12-16; Auto/On/Off + ProRAW-base follow-up unit/build-verified, awaiting quick phone check)*
  - **Size:** M · **Depends on:** `T2.2`, `T2.3` · **Verify:** **Quick phone check (~2 min)**
  - **Files:** `ios/Camera/CameraSettings.swift`, `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/SettingsSheet.swift`, `ios/Camera/i18n/Strings.swift`, `ios/Camera/i18n/StringsUk.swift`, `ios/Camera/ui/Help.swift`
  - **Scope:**
    - Add `mergeBurst` (default off) and frame count (`4` / `8`) settings for Bayer RAW.
    - Route Bayer + `mergeBurst` + flash-off shots through `captureBayerBurst` → `MergedDngWriter` → normal develop with `noiseIsoScale / effectiveFrames`.
    - Lock shutter while merging (`isMerging`) to avoid back-to-back OOM kills; log timing, weights, and `os_proc_available_memory` in `OSLog`.
  - **Quick 2-min check on borrowed iPhone:** Switch to **Bayer RAW**, enable **Burst merge**, snap 1 dim-room shot vs 1 single Bayer shot → confirm cleaner shadows, no crash, valid DNG/JPEG, then switch back to ProRAW.

- [x] **T3.2 · Add Highlight Bracket (`−2 EV` Tail Frames) to iOS Burst Merge** *(#715 + highlight edge/transition fix, 2026-12-16)*
  - **Size:** M · **Depends on:** `T3.1` · **Verify:** **Quick phone check (~60s)**
  - **Files:** `ios/Camera/CameraSettings.swift`, `ios/Camera/capture/BurstCapturePlan.swift`, `ios/Camera/capture/CameraController.swift`, `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/SettingsSheet.swift`, strings
  - **Scope:**
    - Experimental toggle `burstHighlightBracket` (off by default): appends 2 `−2 EV` frames within the bracket plan, enables `BurstMerger(..., extendHighlights: true)` + `setColor(cfa:neutral:)`, and writes 16-bit extended range + `extraBaselineEv` via `MergedDngWriter`.
  - **Quick 60s check on borrowed iPhone:** Bayer + Burst merge + Highlight bracket facing a bright window/lamp → verify bright highlights recover cleanly without pink/clipped artifacts.

- [x] **T3.3 · CoreMotion Stability Detector & Exposure/Frame Advisor**
  - **Size:** S · **Depends on:** None · **Verify:** CI / macOS tests (tested on phone with `T3.4`)
  - **Files:** `ios/Camera/capture/StabilityAdvisor.swift` (new pure-Swift), `ios/Camera/CameraViewModel.swift` (extend existing `MotionFeed` — reuse `CMMotionManager`, no second instance), `ios/Camera/ui/CameraScreen.swift`, `ios/EngineTests/StabilityAdvisorTests.swift`, strings
  - **Scope:**
    - Classify sliding 1–2 s gyro + userAcceleration window with hysteresis into `.handheld`, `.braced`, `.tripod`.
    - Suggest per-frame shutter ceiling and frame count in a subtle HUD hint — never silently overrides manual exposure.
  - **Done when:** `StabilityAdvisorTests` covers jitter, braced, steady, and hysteresis edge cases.

- [x] **T3.4 · Multi-Frame Capture Progress HUD & Early-Stop-Keeping-Result** *(#715; verified on iPhone 17 Pro Max, 2026-12-16)*
  - **Size:** S · **Depends on:** None · **Verify:** **Quick phone check (~60s)**
  - **Files:** `ios/Camera/capture/StackProgress.swift` (new pure-Swift), `ios/Camera/ui/CameraScreen.swift`, `ios/Camera/CameraViewModel.swift`, `ios/EngineTests/StackProgressTests.swift`, strings
  - **Scope:**
    - Radial shutter progress ring + compact frame/time counter during multi-frame captures.
    - Tapping shutter again (or `.critical` thermal state) stops cleanly and saves all frames captured so far (≥ 1), with VoiceOver announcements.
  - **Quick 60s check on borrowed iPhone:** Hold in hand vs rest on a table (check stability hint from `T3.3`); tap shutter mid-burst to confirm clean early stop + save.

---

## Wave 5 — Unified Long Exposure Mode: Bayer Path

- [x] **T4.1 · Upgrade `long_exposure.h` with Sigma-Clip Outlier Rejection & Triple Accumulator**
  - **Size:** M · **Depends on:** `T2.1` · **Verify:** CI / C++ host tests (`tools/burst_merge/run.sh`)
  - **Files:** `engine/src/main/cpp/long_exposure.h`, `tools/burst_merge/long_exposure_test.cpp`, `ios/native/rawboy_native.h`, `ios/native/rawboy_native.cpp`, `ios/Engine/app/rawboy/raw/LongExposureStacker.swift`
  - **Scope:**
    - Keep existing Android `Average` and `Lighten` byte-identical.
    - Add bounded-RAM **sigma-clip / outlier-rejecting mean** (for Remove People & tripod night stacking) and **triple-buffer mode** (`mean`, `max`, `diff`).
  - **Done when:** `tools/burst_merge/run.sh` (ASan/UBSan + TSan) verifies synthetic mover crossing 20% of frames is erased, static noise drops by ~√N, and RAM stays bounded.

- [x] **T4.2 · Unified Long Exposure Preset Model & Bayer Tripod Capture Loop**
  - **Size:** M · **Depends on:** `T2.2`, `T3.4`, `T4.1` · **Verify:** CI / macOS tests
  - **Files:** `ios/Camera/capture/LongExposurePreset.swift` (new pure-Swift), `ios/Camera/capture/CameraController.swift`, `ios/Camera/CameraViewModel.swift`, `ios/EngineTests/LongExposurePresetTests.swift`
  - **Scope:**
    - Presets: `.water`, `.sky`, `.removePeople`, `.nightTrails`, `.traffic` (source, default duration, accumulation mode, exposure-below-clip policy).
    - Chain Bayer captures at base ISO slightly below highlight clip (or up to 1 s/frame in dark scenes), streaming into `LongExposureStacker` with `StackProgress`, `ThermalPolicy` auto-stop, `IdlePolicy.tripod` keep-awake, and CFA DNG output via `MergedDngWriter`.

- [ ] **T4.3 · Micro-Shake Alignment & Static Highlight Protection (`−2 EV`) for Bayer Long Exposure** *(implemented; awaiting 60s phone check)*
  - **Size:** M · **Depends on:** `T4.2` · **Verify:** CI (C++ host) + **Quick phone check (~60s)**
  - **Files:** `engine/src/main/cpp/burst_merge.h`, `burst_merge.cpp`, `long_exposure.h`, `tools/burst_merge/long_exposure_test.cpp`, `ios/Camera/capture/CameraController.swift`
  - **Scope:**
    - Add optional global/low-frequency Bayer-safe alignment (reusing 4-level grey pyramid) so static background aligns without rejecting moving water/clouds, plus optional 2 `−2 EV` tail frames for stationary sun/lamp highlights.
  - **Quick 60s check on borrowed iPhone:** Braced handheld 5 s **Sky** shot near a bright lamp/window → check static edges stay crisp while clouds blur smoothly.

- [ ] **T4.4 · Unified Long Exposure UI, Preset Picker & Localization** *(implemented; awaiting 2m phone check)*
  - **Size:** S · **Depends on:** `T4.2`, `T3.3` · **Verify:** **Quick phone check (~2 min)**
  - **Files:** `ios/Camera/ui/LongExposureBar.swift` (new), `ios/Camera/ui/CameraScreen.swift`, `ios/Camera/CameraSettings.swift`, `Strings.swift`, `StringsUk.swift`, `Help.swift`
  - **Scope:**
    - Compact Long Exposure mode switcher showing Bayer-backed presets (Sky, Remove People, Night Steady), duration selector, and `StabilityAdvisor` hint; portrait + landscape layouts.
  - **Quick 2-min check on borrowed iPhone:** Prop phone against a mug/book → run 10 s **Remove People** (wave hand across frame) + early stop test.

---

## Wave 6 — Long Exposure Mode: 30 fps Apple Log Video Path & Night Trails

- [x] **T5.1 · Build 16-bit Linear RGB DNG Writer (Native C++ via Adobe DNG SDK)**
  - **Size:** M · **Depends on:** `T0.3`, `T2.2` · **Verify:** CI / macOS tests
  - **Files:** `engine/src/main/cpp/dng_linear_write.cpp` (new), `rawboy.h`, `ios/native/CMakeLists.txt`, `rawboy_native.h`, `rawboy_native.cpp`, `ios/Engine/app/rawboy/export/LinearDngWriter.swift` (new), `ios/EngineTests/LinearDngWriterTests.swift` (new)
  - **Scope:**
    - Write `piLinearRaw` 3-channel 16-bit linear Rec.2020 DNG with exact XYZ D65 ↔ Rec.2020 `ColorMatrix1/2`, `AsShotNeutral = (1, 1, 1)`, `BaselineExposure`, EXIF/GPS, Orientation, and optional embedded JPEG preview.
  - **Done when:** `LinearDngWriterTests` round-trips through `RawImage.open` with < 0.5% channel error.

- [x] **T5.2 · Build Metal Live Video Accumulator (Apple Log 30 fps → Mean, Max, Diff + Live Preview)**
  - **Size:** M · **Depends on:** None (parallel with `T5.1`) · **Verify:** CI / macOS Metal tests
  - **Files:** `ios/Engine/app/rawboy/metal/LongExposureAccumulator.swift` (new), `Helpers.metal` / `LongExposure.metal`, `ViewfinderRenderer.swift`, `ios/EngineTests/LongExposureMetalTests.swift` (new)
  - **Scope:**
    - Decode Apple Log → linear Rec.2020 on GPU into 3 running textures (`meanTex`, `maxTex`, `diffTex` motion mask), show evolving preview live in `ViewfinderRenderer`, and read back `uint16_t` linear Rec.2020 RGB on finish.

- [ ] **T5.3 · Wire 30 fps Video Water & Night Trails Presets + Post-Capture Look Picker** *(implemented; awaiting 2m phone check)*
  - **Size:** M · **Depends on:** `T5.1`, `T5.2`, `T4.4` · **Verify:** **Quick phone check (~2 min)**
  - **Files:** `ios/Camera/capture/LongExposurePreset.swift`, `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/LongExposureBar.swift`, `ios/Camera/ui/LongExposureResultSheet.swift` (new), `StringsUk.swift`, `Help.swift`
  - **Scope:**
    - Wire `.water` (30 fps Apple Log, graceful SDR/HLG fallback, ~1080p video resolution) and `.nightTrails` (motion-masked max + mean) with a lightweight post-capture toggle (**Smooth / Trails / Hybrid**) before saving Linear DNG + JPEG and immediately freeing GPU textures.
  - **Quick 2-min check on borrowed iPhone:** 5 s kitchen faucet (**Water 30 fps** live preview) + 5 s dim room waving a phone light (**Night Trails** + post-capture toggle); verify Linear DNG opens in RawBoy & Photos.

---

## Wave 7 — Optional / Experimental (Assign Only If Needed Later)

- [ ] **T6.1 · Experimental: Daytime Traffic Synthetic Motion Blur (`VTFrameProcessor`, iOS 26+)** (`L`, depends on `T5.2`; guarded by `#available(iOS 26, *)` + Experimental flag, hidden if unsupported).
- [ ] **T6.2 · Experimental: `CIRAWFilter` Version 9 Neural Demosaic/Denoise on Merged DNGs (iOS 27+)** (`S`, depends on `T3.1`, `#available(iOS 27, *)` `#if DEBUG` compare harness).
- [ ] **T6.3 · Optional: Clean-Room Local Shadow Lift for High-DR Shots** (`M`, depends on `T1.2`/`T3.2`, guided/bilateral detail decomposition on 512 px base copy, zero GPL code).
- [ ] **T6.4 · Future Spikes: Astro Sky/Ground Split, Own PMRID-Class RAW Denoiser & ProRes RAW 60 fps** (`L`, only if stacking falls short; never ship unlicensed weights).

---

## Implementation Notes

*(Agents: append concise handoff notes here when closing a wave — e.g. actual file paths, C API signatures, or gotchas for the next wave.)*

- **2026-12-15:** Plan initialized. Wave 1 (`T0.1`, `T0.2`, `T0.3`, `T1.1`) assigned in a separate session.
- **2026-12-15 (`#710`, Wave 1 done):**
  - **DNG rewrite API (`T1.1`, ready for `T1.2`):** `rawboy::rewriteDng(..., float baselineExposureDelta = 0.0f)`, C ABI `rb_dng_rewrite(dng, dngSize, previewJpeg, previewSize, baselineExposureDelta, out, outSize, error, errorSize)` (`rb_dng_embed_preview` forwards to it), and Swift `DngPreview.rewrite(dng:previewJpeg:baselineExposureDelta:)`. Preserves `Orientation` and `"RBDP"` depth trailer; returns `nil` for no-op or no DNG SDK.
    - *Gotcha for `T1.2`:* Adobe DNG SDK's `SetBaselineExposure` quantises to `0.01 EV` (max rounding 0.005 EV), and `WriteDNG` drops existing previews unless `previewJpeg` is passed in the same call — always pass the fresh preview JPEG alongside `baselineExposureDelta` in one rewrite.
  - **Synthetic Linear DNG helper (`T0.3`, reusable for `T5.1`):** `SyntheticLinearDng` in `ios/EngineTests/LinearDngDecodeTests.swift` builds self-contained 16-bit `PhotometricInterpretation = 34892` Rec.2020 DNGs (`ColorMatrix1 = kXyzToRec2020`, `CalibrationIlluminant1 = 21`, `AsShotNeutral = (1, 1, 1)`) plus `"RBDP"` depth trailers so macOS CI tests run without `.raw/` fixtures.
  - **iOS/Swift notes for downstream waves (`T1.2`, `T2.3`, `T3.1`):**
    - `CameraController` has `#if DEBUG` `beginTargetBiasExposure(ev:ready:)` / `endTargetBiasExposure(epoch:)` with epoch-guarded bias restoration and `CaptureResult.usedTargetBias` as single source of truth (`T1.2` can promote this pattern to Release for `DR` on ProRAW).
    - Per-lens `probeLensRawCapabilities()` is `#if DEBUG`-only so Release *Collect tuning data* never reconfigures the live session; Release `device.txt` still reports non-reconfiguring `currentMaxBracket`, `currentBracketOis`, `ciRawMaxDecoderVersion`, and `vtMotionBlurSupported`.
    - `os_proc_available_memory()` is callable directly on iOS 13+ after `import os` (no `dlsym` needed).
    - Do not concatenate `OSLogMessage` literals with `+`; pre-format into a `String` and log `"\(msg, privacy: .public)"`.
- **2026-12-15 (`#711`, Wave 2 implemented; `T1.3` awaiting 60s phone check):**
  - **`HighlightProtection` (`T1.2`):** Lives in `ios/Camera/capture/ExposureProgram.swift` (compiled in `RawBoyCamera`, `RawBoyEngineTests`, and `RawBoyEngineTestsMac`), with pure helpers `effectiveEv`, `captureTargetEv`, and `appliedDrEv`. Stored on `CameraSettings.highlightProtection` (`"camera.highlightProtection"` under `rememberLast`, default `.off`).
  - **Capture & DNG rewrite (`T1.2`):** `CameraController`'s `beginTargetBiasExposure`/`endTargetBiasExposure`, `CaptureResult.drEv`, `usedTargetBias`, `usedSpeedPrioritization`, and passive shoot/decode `OSLog` lines are active in Release too. ProRAW DR uses `setExposureTargetBias` + `.balanced` (or plain AE `.balanced` when `exposureEv - drEv == 0`), waiting up to 0.75 s for AE's `t × ISO` to converge and reporting the measured EV drop (while updating `stillMeteredGain` so live viewfinder frames track actual exposure smoothly). Bayer DR (and AE-locked ProRAW) uses `ExposureProgram` manual exposure. Developed DNGs patch `BaselineExposure` via `DngPreview.rewrite(dng:previewJpeg:baselineExposureDelta:)` in one pass; Pure RAW and crash-recovered queued raws keep the untouched captured DNG without rewriting.
  - **UI (`T1.3`):** `ManualControl.dr` is shown only in photo mode (`ManualControl.available(videoMode:)`), rendered as a 3-pill `Off` / `+1` / `+2` selector matching `DialScale.height` in `ManualPanel.swift`, dimmed/disabled when flash, manual ISO/shutter, or JPEG-only is active. Needs 60s phone check (DR Off vs +2 on ProRAW + Bayer, record `shoot:` / `decode` logs and Photos/Lightroom rendering of patched ProRAW).
- **2026-12-15 (`#712`, Wave 3 done):**
  - **Native multi-frame C API & Swift wrappers (`T2.1`):** `burst_merge.cpp` is compiled into `RawBoyNative`; C APIs `rb_burst_*` (`create`, `add_frame`, `set_gain`, `set_levels`, `set_color`, `finish`, `output_levels`, `frame_weights`, `frames`, `max_queued`, `destroy`) and `rb_long_exposure_*` (`create`, `add_frame`, `finish`, `frames`, `destroy`) are wrapped in `BurstMerger.swift` and `LongExposureStacker.swift` (both offer zero-copy `finishPointer()` and owned `finish()`). `RawBoyCamera` in `ios/project.yml` now generates `build/info/Camera.entitlements` with `com.apple.developer.kernel.increased-memory-limit: true`.
  - **Merged 16-bit CFA DNG writer (`T2.2`):** `engine/src/main/cpp/dng_cfa_write.cpp` implements `extractDngStage1` (16-bit Bayer pixels, `black[4]`, `white`, `cfa[4]`, `asShotNeutral[3]`, mean `noiseScale`/`noiseOffset`) and `writeMergedCfaDng` (clones reference DNG, swaps stage-1 via `host.Make_dng_image`, clears stale `RawImageDigest` / `RawLossyCompressedImage` / `RawLossyCompressedImageDigest`, updates quad blacks / `WhiteLevel` / `BaselineExposure += extraBaselineEv`, scales `NoiseProfile` by `headroom * effectiveFrames` / `headroom^2 * effectiveFrames`, embeds optional native-orientation JPEG preview, preserves `"RBDP"` depth trailer). Rejects odd `ActiveArea`, `LinearizationTable`, and `BlackLevelDeltaH/V` so callers fall back cleanly. Exposed via `rb_dng_extract_stage1` / `rb_dng_write_merged_cfa` and `MergedDngWriter.swift`. `SyntheticBayerDng` in `MergedDngWriterTests.swift` is reusable for future Bayer DNG tests.
  - **Bayer bracket capture (`T2.3`, ready for `T3.1`/`T3.2`/`T3.4`):** Pure-Swift `BurstCapturePlan` (`ios/Camera/capture/BurstCapturePlan.swift`, in both `RawBoyEngineTests` and `RawBoyEngineTestsMac`) chunks frames to `maxBracketedCapturePhotoCount`, falls back to single shot when `< 2`, clamps ISO/duration, and supports `tailEvOffsets` (gated on `extendHighlights` in `captureBayerBurst`). `CameraController.captureBayerBurst(...)` streams frames into `BurstMerger` inside `autoreleasepool` with per-frame gain read from EXIF `ExposureTime × ISO` (falling back to `photo.bracketSettings` then plan), uses zero-copy `CVPixelBuffer` when frame 0 spot-checks bit-identical to stage-1 (else `MergedDngWriter.extractStage1` fallback), supports early stop via `shouldStop` / `Task.isCancelled` / session interruption, and always restores ProRAW and exposure mode. `CameraController.procAvailableMemoryMB()` is available in Release builds for `T3.1` memory logging.
    - *Follow-ups for `T3.1` / phone check:* block lens/mode switches while `activeBayerBurst` runs, confirm Personal Team provisioning accepts `increased-memory-limit`, and check locked-AE viewfinder exposure after a `-2 EV` tail burst.
- **2026-12-15 (`#715`, Wave 4 implemented; `T3.3` done, `T3.1`/`T3.2`/`T3.4` awaiting phone check):**
  - **Bayer burst merge & highlight bracket (`T3.1`, `T3.2`):** Added `CameraSettings.mergeBurst` (default `false`), `burstFrameCount` (`4` / `8`, default `8`), and `burstHighlightBracket` (default `false`) persisted in `CameraSettingsStore` and shown under Settings › Saving › RAW when `rawFormat == .bayer`. `CameraViewModel.shutter()` routes Bayer + `mergeBurst` + flash-off shots through `CameraController.captureBayerBurst(...)` (passing `BurstCapturePlan.highlightBracketTailOffsets = [-2, -2]` and `extendHighlights: true` when `burstHighlightBracket` is on), logs start/end `procAvailableMemoryMB()`, timing, weights, `drEv`, and `extraEv`, and develops with `lumaScale / effectiveFrames` (skipping single-frame `NoiseSelfTuning.learn` when `effectiveFrames > 1.01`). `BayerBurstResult.drEv` uses `BurstCapturePlan.appliedDrEv` so DNG `BaselineExposure` patching reflects the actual underexposure achieved (0 when locked/manual or clamped). Lens, facing, RAW format, video mode, and settings reset switches are blocked while `isMerging`, and `restoreState` reads live `hand`/`exposureLocked` on `queue` (`applyManualExposure()` for manual, clamped `prevDuration`/`prevIso` for locked AE, auto mode otherwise).
  - **Stability advisor (`T3.3`, reusable for `T4.4`):** Pure-Swift `StabilityAdvisor` (`ios/Camera/capture/StabilityAdvisor.swift`, in `RawBoyEngineTests` and `RawBoyEngineTestsMac`) classifies a 1.5 s sliding window of `rotationRate` + `userAcceleration` with hysteresis and fast spike drop into `.handheld` (`1/30s`, 4f), `.braced` (`1/8s`, 8f), `.tripod` (`1s`, 8f). Wired into the existing `MotionFeed` in `CameraViewModel` (reusing the single `CMMotionManager`) and displayed as an advisory HUD pill when `bayerBurstActive && stabilityAvailable` (hidden when flash is on or on accelerometer fallback).
  - **Progress HUD & early-stop (`T3.4`, reusable for `T4.2`):** Pure-Swift `StackProgress` (`ios/Camera/capture/StackProgress.swift`, in `RawBoyEngineTests` and `RawBoyEngineTestsMac`) drives the radial shutter progress ring, top-bar frame/time counter, and early-stop state machine (`.capturing` → `.stopping` → `.merging`). Tapping shutter mid-burst (or reaching `.critical` thermal state) stops cleanly after the current bracket chunk finishes (typically 3–4 frames) and saves all frames captured so far with VoiceOver announcements; shutter stays locked during `.stopping`/`.merging`.
- **2026-12-16 (Phone check on iPhone 17 Pro Max `iPhone18,2`, iOS 27.2.1; Waves 2 & 4 verified + follow-up fixes):**
  - **Device capabilities (`rawboy-camera-tuning-iPhone18-2.zip`):** All 5 lenses (`back W/UW/T`, `front W/UW`) report `bayerMaxBracket=8` and `proRawMaxBracket=8` (OIS on `back W`/`T`); `vtMotionBlurSupported=true`; `videoCapabilities: appleLog=false, hlg=true` on the default photo-mode probe (important for `T5.2`/`T5.3`: keep HLG/SDR fallback first-class); `ciRawMaxDecoderVersion: None`. `fit.py` across 10 Bayer highlight-bracket shots on W/UW/T/FW confirmed `vf/raw` channel balance within 1–5% (`0.95–1.02`).
  - **DR (`T1.3`), Burst merge (`T3.1`), Progress HUD (`T3.4`):** UI and files verified on device. ProRAW `DR +1`/`+2` applied `targetBias` (`-0.96`/`-1.95 EV`) with `.balanced` prioritization and dropped decoded `baselineExposure` (`0.902` → `0.031`/`0.065 EV`), confirming Apple ProRAW fusion stayed active. 8-frame Bayer bursts ran in `1.21–1.38 s` (`eff=7.34–7.99`, `~290 MB` memory delta from `5755` → `5461 MB`), 10-frame highlight brackets (`8+2`) in `1.71–1.93 s` (`eff=6.84–8.36`, `extraEv=1.77–2.17 EV`), zero crashes, `increased-memory-limit` accepted.
  - **Highlight bracket glitch fix (`T3.2`, `IMG_20261216_083838.DNG`):** Phone shot showed periodic 16-px purple dots along a dark lamp shade against a double-clipped wall and a grey-blue dip on warm highlight textures. Fixed in `engine/src/main/cpp/burst_merge.cpp` (with regression test in `tools/burst_merge/test.cpp`): (1) capped `av` at `1.0` in `residual()` and switched `downsample()` `clipped` from OR to majority (`clipCount * 2 >= f * f`) so dark silhouettes next to clipped walls don't bias block alignment; (2) added local 4-neighbor jump variance in `darkerFrame` weighting so ±0.5 grey-px sub-pixel shift doesn't collapse `tileW`/`pixW`; (3) desaturated clipped `hl` (`capToRange=true`) when blended below `WhiteLevel` and crossfaded `uBase * base + wHl * hlUse + wFallback * baseSafe` so valid static highlights don't dip through desaturated `baseSafe`.
  - **Highlight bracket holes, second fix (`T3.2`, `IMG_20261216_142033.DNG`):** The dots came back after the fix above. Blocks clipped in the reference whose `−2 EV` samples were rejected (the darker frame saw the shade there) fell back to the 0 EV clip, 2 EV below their neighbours. `finish()` now fills them from trusted clipped blocks nearby (coarse 16 px grid, spread up to 8 cells); regression test "bggr displaced shade" in `tools/burst_merge/test.cpp`.
  - **Auto / On / Off Burst merge + base RAW format (`T3.1` follow-up; unit/build-verified, awaiting quick phone check of ProRAW→Bayer switch):** Added `BurstMode` (`.off` / `.auto` / `.on`, default `.auto` paired with `ProRAW` base, migrating legacy `camera.mergeBurst == true` to `.on` only when `rawFormat == .bayer`) and `LowLight` hysteresis (`enter 6.0`, `exit 4.0` on `ISO × exposureSeconds`, mirroring Android) in `BurstCapturePlan.swift`. Burst merge is now available regardless of whether the base RAW format is `ProRAW` or `Bayer RAW`: when merging, `CameraController.captureBayerBurst` temporarily switches to 12 MP Bayer and `CapturedShot` records `rawFormat: .bayer` (skipping ProRAW viewfinder scale calibration); in good light (`.auto`) or `.off`, shots use the chosen base format.
- **2026-12-16 (Wave 5 implemented; C++ host + ASan/UBSan + TSan verified; `T4.3`/`T4.4` awaiting quick phone check):**
  - **Native `LongExposure` & global Bayer-safe alignment (`T4.1`, `T4.3`):** `engine/src/main/cpp/long_exposure.h` keeps legacy `LongExposure(w, h, lighten)` byte-identical for Android while adding `LongExposureMode` (`Average`, `Lighten`, `SigmaClip`, `Triple`), fixed per-pixel RAM independent of frame count (~48 MB `Average`, ~168 MB `SigmaClip`, +~72 MB lazily during `−2 EV` tail at 12 MP), 2-cluster majority sigma-clip (erases 20% movers at start/middle/end and lowers static noise by ~√N), `Triple` (`finish()`, `finishMax()`, `finishDiff()`), optional global 4-level grey pyramid alignment (`buildGreyPyramid` / `alignGlobalPyramid` in `burst_merge.h/.cpp` using fixed-window truncated L1 so edge motion cannot bias shifts), and optional `-2 EV` static highlight tail frames (`addHighlightFrame` + 2×2-block-coupled 16-bit extended packing + `outputLevels()`). Exposed via `rb_long_exposure_create_ex`, `rb_long_exposure_add_highlight_frame`, `rb_long_exposure_finish_max`, `rb_long_exposure_finish_diff`, `rb_long_exposure_output_levels`, `rb_long_exposure_highlight_frames` in `rawboy_native.h/.cpp` and `LongExposureStacker.swift`. `tools/burst_merge/run.sh` now runs both `test.cpp` and `long_exposure_test.cpp` (ASan/UBSan + TSan clean).
  - **Preset model, Bayer capture loop & UI (`T4.2`, `T4.4`):** Pure-Swift `LongExposurePreset` & `LongExposurePlan` (`ios/Camera/capture/LongExposurePreset.swift`, registered in `RawBoyEngineTests` and `RawBoyEngineTestsMac` with `LongExposurePresetTests.swift`) declare `.water`, `.sky`, `.removePeople`, `.nightSteady` (Wave 5 Bayer presets) plus `.nightTrails` and `.traffic` (ready for Wave 6/7). `CameraController.captureBayerLongExposure(...)` chains manual Bayer brackets at base ISO (up to 1 s/frame in dark scenes) with optional `-2 EV` highlight tail frames, gates `SigmaClip`/highlight tail on `procAvailableMemoryMB()` (falling back to `Average` on tight RAM) and logs `minAvail`, streams zero-copy into `LongExposureStacker`, and writes 16-bit CFA DNGs via `MergedDngWriter`. `CameraViewModel.longExposureMode` (off by default on launch) keeps `IdlePolicy.tripod` and screen-awake active, reuses `StackProgress` + early-stop + thermal stop, shows a notice on single-frame fallback, and `CameraScreen` adds `LONG` to the `PHOTO / LONG / VIDEO` mode switch with `LongExposureBar` (presets, 3–30 s duration, `−2 EV` toggle, and `StabilityAdvisor` hint in portrait & landscape) + Ukrainian localization and `Help.swift`.
- **2026-12-16 (Wave 6 implemented; `T5.1`/`T5.2` CI-verified, `T5.3` awaiting quick 2-min phone check):**
  - **16-bit Linear RGB DNG writer (`T5.1`):** `engine/src/main/cpp/dng_linear_write.cpp` implements `rawboy::writeLinearRgbDng` (`PhotometricInterpretation = piLinearRaw`, 3-channel 16-bit linear Rec.2020, `ColorMatrix1/2 = kXyzToRec2020` for `lsStandardLightA` + `lsD65`, `AsShotNeutral = (1, 1, 1)`, `BaselineExposure`, TIFF `Orientation` 1..8, full EXIF/GPS, and optional native-orientation JPEG preview). Exposed via `rb_dng_write_linear_rgb` in `rawboy_native.h/.cpp` and `LinearDngWriter.swift`, verified in `LinearDngWriterTests.swift` (< 0.5% channel error, `+1.5 EV` headroom, orientation swap, EXIF/GPS round-trip).
  - **Metal live video accumulator (`T5.2`):** `ios/Engine/app/rawboy/metal/LongExposure.metal` & `LongExposureAccumulator.swift` accumulate linearized Rec.2020 frames into `meanTex` (`rgba32Float`), `maxTex` (`rgba16Float`), and `diffTex` (`r16Float`, positive luma motion excess) using Tier-2 in-place `read_write` textures (~54 MB at 1080p) with a portable ping-pong fallback, compose **Smooth / Trails / Hybrid** live into `ViewfinderRenderer`'s `linear` texture so the evolving long exposure renders with the active film look, and pack 16-bit Linear RGB with automatic HDR `baselineExposure = log2(headroom)` via `leFindPeakKernel` + `lePackLinear16Kernel` (tested in `LongExposureMetalTests.swift`).
  - **30 fps Water & Night Trails + post-capture look picker (`T5.3`):** `.water` and `.nightTrails` route through the 30 fps video pipeline (`CameraViewModel.usesVideoPipeline`, Apple Log → 10-bit HLG → SDR fallback, no mic/EIS), while `.sky`, `.removePeople`, and `.nightSteady` remain on the 12 MP Bayer RAW stacker. Finishing (or tapping shutter early / thermal stop) presents `LongExposureResultSheet` (**Smooth / Trails / Hybrid** toggle with live film-developed preview), writes the 16-bit Linear RGB DNG via `LinearDngWriter` (with `LinearDngOrientation.exif`), immediately calls `accumulator.release()` to free GPU textures, and hands off to `PhotoSaver` for JPEG + Photos export.

