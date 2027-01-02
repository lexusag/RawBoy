# CLAUDE.md

Guidance for working on RawBoy. Features and slider semantics live in `docs/` (linked from
`Readme.md`), the changelog in `changelog/` (per-change entries, rolled into `CHANGELOG.md`); this file covers how the code fits together, how
to test, and the traps already found.

## What it is

Android raw developer (Kotlin + Jetpack Compose, minSdk 29) with an AgX tone mapper (Pro also has filmic and sigmoid).
Native C++ decodes the raw into linear Rec.2020 half floats; a single GLES 3.0 fragment
shader does all development, both for the live preview and for tiled full-resolution export.
Four apps share one engine: **RawBoy** (`app-pro`, package `app.rawboy`, full controls),
**RawBoy Auto** (`app-auto`, `app.rawboy.auto`: automatic develop + film looks, batch export) and
**RawBoy Camera** (`app-camera`, `app.rawboy.camera`: live film-look viewfinder with Film and B&W modes, raw capture,
jpegli JPEG) and **RawBoy Video** (`app-video`, `app.rawboy.video`, prototype: 24/30 fps RAW video + synced audio into `.rbraw`
takes on the phone or a USB-C SSD, on-phone player, graded MP4 / CinemaDNG export; `docs/raw-video.md`). RawBoy Film (`app.rawboy.camera.film`) was merged into RawBoy Camera's Film mode on 2026-10-31; its
Play listing is no longer updated.
The owner tests on a Pixel 9 Pro.

## Layout

Gradle modules: `:engine` (Android library, namespace `app.rawboy.engine`; Kotlin packages stay
`app.rawboy.*`), `:app-pro`, `:app-auto`, `:app-camera`, `:app-video`. Anything two apps need goes in the engine.

- `shaders/` — the develop GLSL (`develop.vert`, `develop.glsl`, `main_body.glsl`): **source of truth**,
  also meant for the future web build. `engine`'s `generateShaderSources` task turns them into
  `ShaderSources.kt` (build/generated); `gl/Shaders.kt` assembles the fragment shader from them.
- `engine/src/main/cpp/` — JNI library `librawboy.so`
  - `decoder_libraw.cpp` — main decoder (LibRaw 0.21.3, fetched by CMake). Outputs camera RGB
    unrotated, applies DNG gain maps per camera channel, converts to Rec.2020, then rotates.
  - `decoder_dng.cpp` — Adobe DNG SDK fallback (DNG 1.7 / JPEG XL). Converts colour with the profile's ColorMatrix,
    never its ForwardMatrix: Adobe's ForwardMatrix is paired with HueSatMap/LookTable tables we don't apply, and alone
    it rendered a Sony Small raw at about half LibRaw's saturation. Only compiled when
    `third_party/dng_sdk` exists (see `third_party/README.md`); Android builds, release and debug, fail
    without it (`checkDngSdk`, on `preReleaseBuild`): `-DCMAKE_BUILD_TYPE=Release` makes AGP run the Release
    CMake tasks for debug variants too (`mergeDebugNativeLibs` → `buildCMakeRelease`), which hang off that
    task. Every app has it.
  - `lens_opcodes.cpp` — our own DNG OpcodeList2/3 parser (GainMap, WarpRectilinear, FixVignetteRadial).
  - `blemish.cpp` — blemish detection + spot healing on the full-res image (undoable via backups).
  - `jni_bridge.cpp` — decoder order (JPEG by magic, else LibRaw first, SDK fallback for TIFF-magic files), JNI API.
  - **Display sources** (JPEG/HEIC/PNG/TIFF, Auto's and Pro's intake: `PHOTO_ACCEPT` / `photoFileTypes`, Pro's manifest): `decoder_display.cpp` parses JPEG markers (EXIF via
    `exif_reader.cpp`, ICC via `display_profile.cpp`, MPF → Ultra HDR gain map, XMP `hdrgm` / ISO 21496-1; the gain is
    applied per channel only within 0.5 EV of scene white, so the default render stays the SDR picture) and decodes
    with jpegli through `rb_jpeg_decode` (`jpeg_decode.cpp`, built into the **JPEG** library: librawboy links librawboyjpeg,
    RawBoyNative links RawBoyJpeg, the web has one module). `display_inverse.cpp` takes display pixels back through
    the inverse of `develop()` at defaults, so no edits = the file; `DecodedImage::displayReferred` →
    `DevelopParams.displaySource` (set on the as-shot defaults only) → `uDisplaySource`: AgX **per channel** (no
    inset/outset) and no soft gamut compression, because with them saturated sRGB colours need negative light (yellow
    1,1,0 came back as 0.97,0.99,0.81). Keep its constants in step with `develop.glsl` (AgX range, sigmoid,
    `BASE_EXPOSURE_EV`). Its white inverts to ~10 (6.5 EV over grey): bloom, halation and flare count a display source's
    light only up to `kDisplayScatterWhite` / `DISPLAY_SCATTER_WHITE` (2.5, a raw's clip), or a white sky glows. HEIC: platform decoders (Android ImageDecoder → RGBA_F16 linear extended sRGB bitmap via
    `openBitmap`/jnigraphics; iOS ImageIO → half-float context, orientation from ImageIO; Safari canvas, sRGB or P3
    bytes) → `decodeDisplayPixels`; EXIF from the HEIF Exif item (`findHeifExif`). PNG takes the same platform path
    (EXIF from `eXIf`, `findPngExif`); TIFF has our own reader (`decodeTiff`), tried by `decodeAny` only after LibRaw
    and the DNG SDK refuse the file (raws are TIFFs too). AutoTone gives display sources only the base grain; each
    Auto shows a "lower quality than RAW" note on importing them (`nonRawNote`, by extension). Test files:
    `.raw/display/` (DisplaySourceTests), `tools/display_roundtrip/check.mjs` (web; `--browser webkit` for HEIC:
    Playwright's WebKit decodes it through ImageIO like Safari. Its installer once hung after downloading; unzipping
    the zip from the temp folder into `~/Library/Caches/ms-playwright/webkit-<rev>` + an `INSTALLATION_COMPLETE` file
    worked. In it, a page *reload* blocked the decoder worker by COEP: set localStorage with `addInitScript`).
  - `jpeg_jpegli.cpp` + `jpegli.cmake` — separate library `librawboyjpeg.so`: jpegli (google/jpegli, fetched at
    pinned commits with its own Highway and libjpeg-turbo headers), 16-bit RGB in, 4:4:4. Separate .so with
    `--exclude-libs,ALL` because libjxl (DNG SDK path) bundles an older Highway. The DNG SDK's own
    `libjxl/lib/jpegli` is an unbuildable snapshot; don't try to use it.
  - `ultrahdr.h` — Ultra HDR JPEG writing (Camera's **HDR gain map** setting, Android): `GainMapBuilder` makes a 1/4-size luma gain map from the
    final 16-bit RGB rows (normalized by `Exporter.lookWhiteLuma` so dimmed film/LUT whites reach full boost; quadratic ease-in from `kKnee` 0.72 to `kWhite` 0.98, `kHeadroomEv` 2 EV), `assemble` puts the XMP `hdrgm` + ISO 21496-1 + MPF segments around the SDR JPEG
    and appends the gain map JPEG. `jpeg_jpegli.cpp`'s `beginGainMap` encodes the SDR picture into an `open_memstream` buffer and does that in `finish`
    (any failure falls back to the plain JPEG). Host test: `tools/ultrahdr/run.sh` (the layouts mirror `decoder_display.cpp`'s reader).
- `engine/src/main/java/app/rawboy/`
  - `gl/Shaders.kt` — assembles the develop shader (GLSL ES 3.00) from `shaders/`; `shaders/main_body.glsl` shows the stage order.
    Edit the `.glsl` files, never the generated `ShaderSources.kt`.
  - `gl/LiveShader.kt` — the live renderers' smaller versions of that shader (`docs/raw-video.md` 6n): uniforms of what a picture doesn't use become constants, by the
    name in their declaration (one `uniform` per line, or the tests fail). A new effect stays in every version until it has an entry in `NEVER_LIVE` **and** `needsWhole` (or a field of its own);
    an entry in the first alone silently drops it. Get programs from `LivePrograms` (`drawable`, then `of`), never `DevelopProgram(...)`, in a live renderer.
  - `gl/ShaderParams.kt` — slider values → uniforms; WB and RGB-primaries matrices are combined here.
  - `gl/GlCommon.kt` — program/uniform binding, texture slots (units 0–6, see below), `SampleGeometry`.
  - `gl/DevelopRenderer.kt` (preview, fit + 100% view, exposure frame), `gl/OffscreenDeveloper.kt` (export tiles).
    Web's `DevelopRenderer.ts` adds live drawing (`LiveRender`): a fence per frame, and the next frame waits (≤ 250 ms)
    until the GPU finished the last, else Chrome queued many frames and the photo trailed a slider by seconds on a
    Tab S11 Ultra; while edits stream (`edited()`, from `Preview` when only the params or only the zoomed view's centre/scale change: sliders, pan, pinch) a GPU that falls behind
    draws into a smaller FBO blitted onto the canvas (budget learnt per session, ≥ 0.8 MP), full size once they rest.
    Scissor boxes go through `scissor()` and passes that bind other framebuffers must be followed by `bindTarget()`.
    Detail tiles upload in bands (`LiveRender.TILE_UPLOAD_PIXELS`, 0.5 MP a frame) into a staging texture swapped in
    when complete: one texImage2D of a ~6 MP RGB16F tile held the Tab S11 Ultra's GPU (Mali-G925 via ANGLE) 200-320 ms.
    Profiled over adb (`connectOverCDP`, trace + rAF monitor); the drag itself ran at 120 fps.
  - `lens/LensTransform.kt` — output→source geometry: user crop → straighten → perspective (Crop & rotate's Vertical/Horizontal:
    a homography `perspectiveMatrix`, so `outToImage` is **projective** when set: use `project()`, the shader divides by z;
    auto crop `perspectiveFit` bisects on the frame corners; `CropMath.flip`/`rotatePerspective` mirror and turn it) → quarter turns → flips (a mirror in `outToImage`, so masks, which sit on the
    image, follow with no shader change) → auto-scale → manual
    distortion → DNG warp. **Mirrors the shader math**; Kotlin uses it for tile bounds and auto crop.
    `frameWidth/Height` = rotated frame, `outputWidth/Height` = the crop; the crop is only a translation in
    `outToImage`, everything lens-related stays full-frame (`knownZoom` reuses the auto scale when only the crop changes).
  - `develop/CropMath.kt` — crop rect (fractions of the rotated + straightened frame), aspect ratios, handle drags,
    quarter-turn rotation. `develop/Presets.kt` — preset groups, capture/apply, the `.rawboy.json` format (org.json).
    Lens presets = Lens group only (`isLensPreset`, `lens` = the photo's lens name): Auto matches them by lens
    (`lensPresetFor`, non-blank names only) or the user picks one per batch/selection (`chosenLensPreset`: null = by
    lens, `NO_LENS_PRESET`, or a preset id; `AutoPhoto.lensChoice`), and applies them after the look/preset in
    `LookApplier.develop` (all ports). Manual lenses (no lens name) have named presets, kept by name (`putLensPreset`).
  - `session/PhotoSession.kt` — one open photo: decode, previews, skin mask, blemish scheduling,
    zoom tiles, LUT loading, export. Both apps' ViewModels delegate to it.
  - `gl/ThumbnailRenderer.kt` — develops a 512 px whole-image copy off screen (Auto's thumbnails),
    via `OffscreenDeveloper.renderPreview`.
  - `view/DevelopPreview.kt` (the GLSurfaceView composable), `view/SliderTapTracker.kt`, `view/CompactSlider.kt` (the
    one-row slider behind Pro's `ParamSlider`, Auto's and Camera's sliders), `view/LookDropdown.kt` (Pro's grouped stock menu with character notes; Camera uses a non-blocking bottom-docked `StockTray` and orientation-aware viewfinder swipe with neighbour LUT preloading on Android and iOS).
  - `view/PhotoWithControls.kt` (iOS `view/PhotoWithControls.swift`) — Pro's editor and Auto's photo view: controls under the
    photo when the window is taller than wide, a side panel (≤ 360 dp, ≤ 45% of the width) on the right when wider. The web
    does the same with `@media (orientation: portrait)` / `STACKED` (`useMediaQuery.ts`); toolbar rules stay width-based.
    iOS Pro and Auto allow landscape (`project.yml`). Camera has its own landscape layout (below).
  - `view/Help.kt` — the top bars' "?" button and sheet. Each app's content is its `ui/Help.kt`, mirrored in iOS
    `ui/Help.swift` and web `ui/pro/help.ts` / `ui/auto/help.ts` (web: also Ctrl/⌘+/, `ui/common/HelpDialog.tsx`).
    Update them with user-visible controls and gestures.
    Web keyboard shortcuts match on `shortcutKey(e)` (`ui/common/shortcutKey.ts`), never `e.key` for letters or
    [ ] \\ /: on a Ukrainian (any non-Latin) layout `e.key` is the Cyrillic letter, so it falls back to `e.code`.
  - `retouch/SkinSegmenter.kt` — MediaPipe skin segmentation + Face Landmarker feature exclusion.
- `app-pro/src/main/java/app/rawboy/ui/` — `EditorViewModel.kt` (Pro state, carry-over, presets), `Controls.kt`
  (tabs Light, Color, Detail, LUTs, Lens, `ParamSlider`, Crop & rotate panel), `EditorScreen.kt`,
  `CropOverlay.kt` (crop frame + gestures; the preview shows `params.withoutCrop()` while the tool is open),
  `PresetsPanel.kt` (top-bar mode like Crop & rotate, replaces the tabs while open), `PresetStore.kt`
  (`filesDir/presets.json`). Web mirrors these in `src/ui/pro/` (presets in localStorage).
- `engine/src/main/java/app/rawboy/auto/` (shared by Auto and Camera) — `AutoAnalysis` (decode → 512 px copies →
  skin → stats → auto develop; `Analysis`), `analysis/` (`SceneAnalyzer`: stats from the 512 px copy including
  `blueSky`; `AutoTone`: exposure/tone/noise as ordinary `DevelopParams`; `SceneRecognition`: extensible Camera
  scene-recognition map `CameraScene` → `SceneAdjustment`, starting with `SUNNY_BLUE_SKY` +0.45 EV highlight-safe lift,
  applied on Camera's live viewfinder and phone-AE shots on Android and iOS), `looks/` (`Looks` catalogue on the bundled
  LUTs, `LookApplier` = auto base + look × Strength + the user's `Adjustments`, `LookSuggester`).
- `app-auto/src/main/java/app/rawboy/auto/` — `AutoViewModel.kt` (batch queue, export all), `ui/` (grid, detail).
  Memory per batch (2026-12-04): an `Analysis`'s whole-image copies (`AnalysisCopies`: 512 px base, bloom halo + tail, skin mask, 3-4 MB) are spilled to `cacheDir/auto-copies` by `CopiesStore` (~48 MB resident, LRU) and read back on use, off the main thread (`AutoViewModel.readCopies`); 259 photos held in memory ran the app out of its 512 MB heap. Anything new that keeps a buffer per photo must stay bounded the same way.
  RawBoy edits in Auto (Android, web and RawBoy Desktop: `AutoPhoto.edits`, `LookApplier.applyEdits`/`applyEditsDevelop`; Desktop: Edit in Pro opens with `AutoPhoto.params`, To Auto calls `AutoViewModel.receiveEdits`, edited photos export through `PhotoSession` (`healNow`)): one photo's whole
  develop in place of its look. Android: Pro's Export › Send to Auto → `Edits.ACTION_SEND_TO_AUTO` with the photo and an
  `Edits.kt` JSON file (same format as web's `Edits.ts`; strokes and leaks kept) as extras, read grants via ClipData;
  Auto decodes it against the analysis's as-shot defaults (`pendingEdits` until then). Batch export builds the brush
  rasters and the bokeh source itself (`editTexturesOf` in `PhotoSession.kt/.ts`); thumbnails and the cached preview
  rasterise strokes on the 512 px base (`brushLookup`) and blur from the bloom halo copy. Apply to all, Copy previous
  and full presets replace edits (they hold one photo's crop, strokes and leaks).
  A waiting photo tapped in the grid (`openFromGrid` → `opening`) is analysed next (`nextQueued`) and opened when done
  (`openIfWaiting`, only while the grid shows; all ports).
  Batch order (all ports, and the web's Browser): `auto/PhotoOrder.kt/.swift/.ts` (`PhotoSort` DATE default / NAME,
  remembered; EXIF date strings sort as text, undated photos last by name) and `CaptureDate` (Android ExifInterface +
  its own CR3 box reader, iOS ImageIO, web `engine/browse/CaptureDate.ts` with `Blob.slice`; fallback the file's
  modified date). Android/iOS read dates before photos join the batch; the web adds them at once (`add` is sync) and
  reorders once when the dates are in.
  Web analysis (2026-10-26): `decodeForAnalysis` opens raws as **drafts** (`RawImage.open(file, 0, true)` → wasm
  `open(bytes, extraBlack, draft)` → `decodeWithLibRaw(draft)`: LibRaw `half_size`, no demosaic, 2-4x faster;
  `DecodedImage::fullWidth/Height` = the photo's size, `sensorWidth/Height` stay full resolution for LensInfo, so
  `RawImage.width/height` are the full size; tiles and blemish healing refuse a draft). Lens gain maps are matched to
  CFA colours *before* `dcraw_process()` (half size clears `filters`). `estimateNoise` scales a draft by fitted factors
  (`kDraftChroma` 0.64, `kDraftLuma` 1.38, 1.0 for phone DNGs, whose burst-merged noise is already correlated): refit
  them if the estimator changes. `finishAnalysis` (skin, stats, auto develop) runs while the next photo decodes
  (`AutoStore.processQueue`, at most one behind). Skin segmentation runs in `worker/skin.worker.ts` for all web callers
  (MediaPipe's `importScripts` is shimmed with a synchronous fetch + global eval in the module worker; main-thread
  fallback when the worker can't start). Android/iOS analysis still decodes in full.
  Desktop Auto speed (2026-11-15, Release, 10 cores): `AutoViewModel.lanes` = min(3, cores/3, GB/6) on the Mac (1 on iOS; lane 0 still goes
  through `decodeLock`, the others don't, so a detail decode or export can overlap them); `AnalysisCache` (`auto/AnalysisCache.swift`, Library/Caches/<bundle>/analysis,
  1 GB LRU, key = path + size + mtime + `AnalysisCache.version`, `RAWBOY_NO_ANALYSIS_CACHE=1` off) keeps an `AnalysisSnapshot` (512 px base, bloom copies, lens, ISO, noise,
  as-shot white scalars, skin mask from Vision): `AutoAnalysis.restore` rebuilds the `Analysis` and works the develop out again, so tuning AutoTone needs no bump;
  bump `version` when the decode, copies, noise estimate or Vision segmentation change. A hit has no detail preview (the grid thumbnail stands in until decoded).
  Draft (half-size) decode was tried and NOT used on the Mac: RAF 3.8 → 0.5 s but the noise-based `denoise` suggestion moves (X-E5 RAF 1 → 4 and 2 → 6, CR2 0 → 3: the web's
  `kDraftChroma/Luma` factors are fitted to GFX/A7 III), CR3/ARW gain 0.3 s and DNGs have no draft, and `base.fullWidth` comes back halved (the web fixes that in `RawImage`).
  `TiffWriter` compresses strips in parallel batches (identical bytes). Profile of a full decode (RAWBOY_DECODE_TIMING=1 prints LibRaw's stages): iPhone 48 MP DNG is
  1.5 of 1.9 s in single-threaded `unpack`; X-E5 RAF 3.8 of 5.0 s in X-Trans demosaic; not changed (bit-identical rule).
  Lanes (web): `processQueue` runs `analysisLanes()` lanes (`RawWorker.ts`: cores / 3, max 3; 1 on phones, under 8 GB
  `deviceMemory`, or without Worker), each with its own decoder worker (`analysisWorker`; one lane = the page worker and
  `decodeLock`, as before). A `RawImage` keeps the worker that decoded it. `ui/auto/AnalysisCache.ts` (IndexedDB
  `rawboy-auto-analysis`, ~1 GB LRU) keeps each photo's `DecodedForAnalysis` + skin mask by `fileKey` + plain/auto; the
  as-shot defaults and the auto develop are worked out again on load (`finishAnalysis(d, label, knownSkin)`), so only
  changes to the decode, copies, noise or segmentation need its `VERSION` bumped.
  `PreviewCache.kt` (ports: `ios/Auto/PreviewCache.swift`, `web/src/ui/auto/PreviewCache.ts`, OPFS or a few in memory):
  the analysis hands it the session-size preview (`AutoAnalysis.analyze(onPreview)`), stored on disk (cap 1.5 GB,
  emptied on launch); `openDetail` publishes it as `cachedPreview` while the session decodes, and the detail page
  develops it with the analysis's base/bloom/skin/lens (`cachedShaderParams`) through the same preview view, so the
  GL/Metal view stays when the decoded preview replaces it. Zoom, taps and Export wait for the session (it still holds
  the previous photo's image). Decodes of photos swiped past are skipped (selection checked inside `decodeLock`).
- Viewfinder (engine): `gl/ViewfinderRenderer.kt` — camera SurfaceTexture (OES) → pass 1 inverse sRGB/gamma,
  sRGB→Rec.2020, × scale, rotated upright into an RGBA16F texture (row 0 = top) → pass 2 the normal
  `DevelopProgram`. Base (512), bloom halo (512, boosted) and tail (64, scattered by `BloomTail`'s kernel in `BloomPrepass`) are rendered on the GPU **every frame**
  (`makeCopies`, box-averaged by `gl/BoxDown.kt`: nearer the exact average than mipmaps were; bound via `DevelopProgram.bindLiveCopies`): built from the readback they lagged and bright lights
  left trails. Every ~300 ms the 512 px base is read back → `gl/ViewfinderBase.kt` (analysis only).
  Raw viewfinder (2026-11-22, Settings › Viewfinder, `CameraSettings.rawViewfinder`, offered where `PreviewProfile.rawViewfinder`:
  Tensor): the repeating request also feeds the raw reader; `CameraController` tells streamed frames from stills by
  their `onCaptureStarted` timestamps (`streamStamps`) and copies them into `gl/RawViewfinder.kt`'s `RawPreviewFrames`
  pool; `ViewfinderRenderer.drawRaw` uploads the newest (R16UI) and `RawLinearizeProgram` replaces pass 1 (2×2 bin,
  levels, shading map, WB, raw decoder's matrix; `Frame.raw`, scale = `stillGain` only, no preview calibration).
  Owner on the Pixel 9 Pro: "pretty great"; moved out of Experimental the same day.
- `app-camera/src/main/java/app/rawboy/camera/` — `capture/CameraController.kt` (Camera2: back camera with RAW,
  preview with `TONEMAP_PRESET_CURVE_SRGB`, `DngCreator` with lens shading map on, tap-to-focus, as-shot white from
  `SENSOR_NEUTRAL_COLOR_POINT` + D65 ColorMatrix; `lenses()` (`lens/LensChoice.kt`): W = the logical camera if a side has exactly one, else the only camera
  that opens on its own, else the lens nearest 26 mm; the others with RAW = UW/T by 35 mm-equivalent focal (a
  stand-alone camera wins over a logical camera's lens of the same focal only under the profile's
  `standaloneOverLogical`: OnePlus); a physical lens is streamed via `OutputConfiguration.setPhysicalCameraId`,
  with per-lens keys (`setPhysicalCameraKey`) and per-lens results/characteristics for DngCreator; fallback: open the
  physical id directly), `CameraViewModel.kt` (live auto develop, capture → DNG), `ShotSaver.kt` (application-scoped
  two-stage queue → jpegli JPEG: `prepare` (decode + analysis, `RawBoy-decode`) overlaps the previous shot's `finish`
  (GPU develop + JPEG, `RawBoy-develop`), handed over by a rendezvous channel so at most two shots are open; no
  overlap while a burst merges (`beginMerge`/`endMerge`) or `MemoryInfo.lowMemory`; the lossy JPEG XL DNG re-save on
  its own background thread (`RawBoy-dng`, counted in `pending`), `previewScale` / `flashGuides` calibration, plus `SaveService` `shortService`
  FGS + partial wake lock so locking immediately after shooting from the lock screen camera never cancels or
  freezes a save; `CameraActivity` waits for `capturing == 0` before `finishAndRemoveTask()` on screen-off; the
  manifest allows show-when-locked, `onLaunch` turns it on only for the secure action and `onStop` off for any other
  camera. Charging with the screensaver on sleep, power makes the phone **dream**: `isInteractive` stays true, so the
  lock screen camera also closes on `ACTION_DREAMING_STARTED`, but only if it left the screen as the lock screen camera:
  a frozen background process gets that broadcast late, after a new secure launch (a late SCREEN_OFF did the same in #116)),
  `CameraSettings.kt`, `ui/`. Exposure (`AutoTone.develop(phoneAe = true)`; manual flash shots, AE off, are re-metered as
  Auto; `CAMERA_AE` flash shots keep the phone's exposure): the phone's AE is kept, but lifted to `PHONE_KEY` (0.06) when it put the metered key below it (the Pixel's AE
  protects highlights: a white pigeon or a window in the box took the frame 1-2 EV down), never darker, max +2 EV.
  Re-metering to `AutoTone.TARGET_KEY` put rooms 1-2 EV under the Pixel's camera; plain AE (#87) still went dark on highlights.
  **Exposure** (Android, 2026-11-28; replaced Brightness): `CameraSettings.exposureEv` (−3..+3 in thirds, `snapExposure`;
  pref `exposureEv`, migrated from `brightness`), developed as the look's Brightness (`Adjustments.brightness` = EV / 3 × 100).
  AE meters at 0 (`exposureBias` is only the flat-video raise), so the viewfinder adds it in the develop at once. Stills and
  bursts at ≠ 0 (no flash, not the ring buffer, not Street) are manual (`CameraController.programFor` → pure
  `capture/ExposureProgram`: time to 1/30 s, ISO to max, time to `maxStillExposureNs`; −EV ISO then time; flicker-safe
  rounding; metered gain = preview t × ISO × `stillGain`, or × boost under `AE_GAIN_IN_RAW`), `Still.compensationEv` =
  what reached the raw (`Program.capturedEv` from the result), so AutoTone's captureEv takes it out and the develop adds
  the Exposure. Those shots skip viewfinder calibration. Readout: `CameraSettings.showExposureInfo` (off by default) /
  Street → `CameraController.stillExposure`. iOS (2026-11-28) the same: `capture/ExposureProgram.swift` (port, same tests in
  `EngineTests/ExposureProgramTests`, also `snap`), `CameraController.captureDng(exposureEv:)` → `beginManualExposure`
  (`setExposureModeCustom`, waits for its completion, ≤ 1 s; back-to-back shots share the metering, `endManualExposure`
  restores AE or the lock's exposure when the last is done; `FrameState.compensationEv` = the manual EV meanwhile, so the
  live develop takes it out), flash shots keep the flash AE (develop only), a locked AE shot develops at
  `lockedExposureEv − compensationEv`; any old target bias is cleared. ProRAW's fusion under a custom exposure is unchecked
  on the phone.
  **Manual ISO/shutter/WB** (Android, 2026-12-13, port of iOS `ManualPanel`): `capture/ManualExposure.kt` (takeover keeps
  the picture: the develop holds `developEv`, passed as `lockedExposureEv` to the live develop and the shot),
  `CameraController.setManualExposure` (AE off on the repeating request in `setCommon`, a time over 1/15 s streamed shorter
  with more ISO, the rest × `manualPreviewShortfall` in the viewfinder gain; stills/bursts via `captureDng(manual)`),
  `ManualWhite` = the develop's temperature/tint (AWB keeps running; `ShotDevelop.withWhite`), `ui/ManualPanel.kt` (panel,
  `InfoReadoutBar`, `LockChip`). AE LOCK no longer sets `CONTROL_AWB_LOCK`. Before that (history):
  Brightness (2026-10-31) also goes into the capture as AE compensation (`CameraController.setExposureBias`: Camera2
  `CONTROL_AE_EXPOSURE_COMPENSATION` in `setCommon`, rounded to the step and range; iOS `setExposureTargetBias`), and
  `AutoTone.exposure(captureEv)` meters as if uncompensated, then subtracts it, so the picture equals the old
  develop-only Brightness. The shot carries the bias in force at the shutter (`Still`/`CaptureResult.compensationEv`;
  0 for Android's manual flash stills); a slider drag restarts the preview only when the step changes.
  Android takes out only the compensation that reached the raw (`CameraController.appliedCompensationEv`,
  `capture/AppliedCompensation.kt`): in low light the Pixel's AE is at 1/30 s and puts extra compensation into the
  post-raw boost, so removing all of it undid Brightness (viewfinder brightened, then sank back). Measured as the
  still's residual digital gain (boost / `stillGain`) against the last zero-compensation preview frame's
  (`StillProfile.compensation = BOOST_STAYS_DIGITAL`; OnePlus `AE_GAIN_IN_RAW`, see the phone profiles below).
  Under `BOOST_STAYS_DIGITAL` that rule is only the fallback (2026-11-22): `capture/CompensationTracker` measures it
  per frame from AE's gain against the frame before each step change, until AE converges (the Pixel's AE often gives a
  fraction of a brighter step, sometimes the rest seconds later), and the live develop takes the value of the frame
  its copy came from (`ViewfinderRenderer.onBase` frameNs → `CameraController.frameAt`).
  iOS: the same (`AutoTone.exposure(phoneAe:)`, viewfinder and shots), flash shots included (the iPhone's flash is
  exposed by its own AE, no flash guide). Shutter sound: iOS 18's `isShutterSoundSuppressionEnabled` where
  `isShutterSoundSuppressionSupported` (not in Japan/Korea; before iOS 18 the click always plays).
  Geotag (off by default; location permission asked only when switched on):
  `capture/LocationTracker.kt` (platform LocationManager, fused else GPS + network; iOS `capture/LocationTracker.swift`,
  Core Location) → `DngCreator.setLocation` (no altitude) → `export/DngGps.kt` appends a full GPS IFD to the DNG and
  repoints IFD0's GPSInfo; the JPEG copies it via `Exporter.EXIF_TAGS`. iOS: `replacementMetadata` adds ImageIO's GPS
  dictionary to the DNG. GPS time/date stamps: `PhotoMetadata.gpsTimeStamp`/`gpsDateStamp` (`readGpsStamps` after LibRaw, which keeps no date).
- `luts/` — bundled LUTs, copied into the engine's assets by the `copyLuts` Gradle task.
  User-visible look/stock names and bundled LUT file names are RawBoy's own (Yellow/Green families, 2026-10-18): no
  film makers' brand or product names; old LUT file ids map to the new ones in `RetiredLooks` (all ports).
- `licenses/THIRD_PARTY_NOTICES.txt` — every third-party licence plus the DNG patent notice (the same file for every
  app); packaged by the engine's
  `copyNotices` task (shown by `view/Licenses.kt`: at the end of Pro's/Auto's "?" help sheet, Camera's Settings) and copied
  into the web build (`ui/common/LicensesDialog.tsx`). Update it when adding or upgrading a dependency.
- **Phone profiles** (Android Camera, 2026-11-15..18; `docs/camera-platforms.md` has the field table, the rules and how
  to add a phone): `app-camera/.../camera/platform/`. `PlatformDetector` reads `Build` into a `PhoneDescription` (chip
  from `SOC_MANUFACTURER`, only without it from `HARDWARE`; unrecognised = UNKNOWN, the phone maker never decides the
  chip) → `PlatformRegistry.layers` (one file per layer: `tensor/`, `qualcomm/`, `oem/samsung/`, `oem/oneplus/` +
  model `Cph2447.kt`; shared pieces in `traits/`) applied to `generic/Neutral.kt` by `LayerLevel` (chip vendor → SoC →
  maker → model) → `CameraPlatform` (`lenses`, `preview`, `still`, `noise`, `flash`; data + a few strategies:
  `PreviewColor`, enums). `ActivePlatform.get` resolves it once per process (logcat `RawBoyPlatform`); only
  `CameraViewModel` reads it and hands it to `CameraController` (constructor), each `Shot` (`Shot.platform`) and
  `CameraSettings.develop()` (noise floors). **Shared camera code holds no phone names and no numbers measured on one
  phone**; the engine takes values as parameters (`BlackFix`, `Frame.linearToe`, `EncoderConfig`) and never imports
  `platform/`. Rules: GPU driver/encoder findings → chip vendor layer (safe for most phones with that chip), camera HAL
  and preview behaviour → maker layer, sensor numbers → model layer; a field is added only with neutral = today's
  behaviour and never changes meaning; the Tensor layer repeats the neutral values the Pixel was tuned with and
  `TensorLayerTest` pins every field to the pre-profile constants (**the Pixel 9 Pro must not move**); `oem/samsung` pins what Samsung had before
  profiles (Pixel extra black + preview colour + low develop priority + the +25 look), unmeasured since; no empty
  layers. Calibration keys: `PreviewLevel.scalesKey` (`previewScales3` / `previewScalesWb`) per brightness model, and
  `…@<layers>` (`calibrationSlot`) under a debug build's hand-picked chip (Settings › *Take the phone for*, from the next
  start). Settings shows *Phone profile: …*; **Share device report** (`camera/report/`: `DeviceReportCollector` →
  `DeviceReport.render`, a text file via the `${applicationId}.reports` FileProvider, `cache/reports`; fixed line order,
  `Locale.ROOT` numbers, `format: 1`). Debug builds also have `debug/DebugProbe.kt` (tag `RawBoyProbe`: Build/EGL/encoder
  lines, request templates, the preview result at the shutter, and the viewfinder's and the shot's 512 px linear copies
  in `files/debug/<id>-vf.f16` / `-raw.f16` for viewfinder/photo fits). Acceptance threshold used: viewfinder within
  0.2 EV of the JPEG, R/G and B/G within 8% once a lens is calibrated. OnePlus 11 findings (all in the layers' KDoc):
  HAL reads TONEMAP_CURVE points as evenly spaced (`curveAtEvenPoints`), identity CCM in the result, preview as bright as
  the raw with the ISP's WB (`STILL_WHITE_BALANCED`), fractional DNG black that LibRaw truncates + clipped noise
  (`exactBlack`, `blackPedestal`, `blackOffsets`), manual flash stills get no flash light (`CAMERA_AE`), exposure starts
  0.36 s after the request (`screenFlashUntilExposed`), boost written as BaselineExposure (`AE_GAIN_IN_RAW`), RAW via the
  logical camera 0 freezes (`standaloneOverLogical`), telephoto is `SYSTEM_CAMERA`, no max-res RAW.
- **RAW video core** (engine `rawvideo/`, 2026-12-13; RawBoy Video's live Log takes and RawBoy Camera's RAW video):
  `RawVideoFormat` (Bayer-safe crops, `Framing` 1080p / 4K 16:9 from the full width or 4:3 open gate, fps ranges,
  shutter angles), `RecorderRules` (warm-up, encoder order HEVC 10-bit → HEVC 8-bit → H.264, sound cut; JVM tests),
  `LiveRawVideoRecorder` (RAW frames → its own EGL context's `RawVideoFrameRenderer`, graded look or Apple Log → hardware
  encoder + AAC → MediaStore or a local file; the file starts at a key frame after the warm-up, `onRecordingLive`,
  `onPresented` gives each frame's file time for the motion data). `RawVideoFrameRenderer.renderFrame` takes a centred
  crop (`uvRect`) and a gain; `prepareGraded` compiles the develop before the first frame. Bloom in the live renderers goes through `gl/BloomPrepass.kt` (its halo and tail gathered once a frame on the 512 px copy, bound on the tail's unit, `uBloomPre`; keep it in step with `bloomScatter` and `BloomTail`), a still grain through `gl/GrainField.kt` (`ShaderParams.stillGrain`, `uGrainHeld`, on the skin mask's unit: drawn once by the shader's own `grainField`). Film halation in the live renderers (RAW video, viewfinder) goes through `gl/HalationPrepass.kt`: `filmOptics`' 9x9 sum evaluated once a frame on a 2x copy grid, read with one bilinear tap (`uHaloPre`; with or without bloom): per pixel it cost ~10 ms of a 1440x1920 frame on the Pixel 9 Pro and made graded RAW video drop 3-6% of frames. Keep its sum in step with `filmOptics`. app-video's
  `LiveHwVideoRecorder` and `RbrawFormat`'s fps/shutter/crop snapping delegate to it.
  Sound: every recorder of both apps opens the microphone through `rawvideo/Microphone.kt` (`CAMCORDER` first). Never put `UNPROCESSED` first again: 24 dB quieter on the Pixel 9 Pro.
  No drops on a hot phone (2026-12-25, `docs/raw-video.md` 6k): uploads on their own thread and shared context (`gl/RawUploads.kt`), the encoder drained and the file written on another (`VideoDrain`: never on the drawing thread), `RecorderRules.DetailLadder` lowers the develop's size past 80% of the frame time, grain is one `gaussPx` a pixel in video when a cell is under an output pixel. Test at thermal status SEVERE: a cool Pixel hides every problem. While a take records, the recorder's context is in the viewfinder's share group (`gl/ViewfinderShare.kt`, `docs/raw-video.md` 6m): graded takes are developed once (`PictureRing`; the viewfinder only turns the picture), other takes share the raw texture (`offerUploaded`). GL objects there outlive the recorder's context: release every one by hand, and never delete by number outside the group. Without a group the viewfinder uploads the recorder's copy of the raw (`RawPreviewFrames.offerLent`, pinned for the upload), never one of its own; frames it won't draw are refused before the copy (`admit`); new `frame`/`params` go through `requestUpdate()`, not `requestRender()` (`docs/raw-video.md` 6l). The viewfinder's `onFrameAvailable` must stay off the main thread (`frameHandler`): there it lost ISP video's frames whenever the UI was busy. `.rbraw`: `RawVideoWriter::steerPackLimit`, late rows coded as L10 (`ROW_FLAG_LOSSLESS10`, W10 strip mode 2); a format change there needs the Desktop's native library rebuilt (`rawboy_rbraw.cpp` compiles the same reader).
- **Osmo Mobile gimbal** (engine `gimbal/`, 2026-12-23; RawBoy Camera and RawBoy Video): `Gimbal` (Bluetooth, buttons as `GimbalEvent`, `see()` turns it after a subject), `GimbalFollow` (control), `ExposureGlide` (the slider: exposure only, no zoom, owner's choice). Each app owns its instance, setting and tracking: Camera in `CameraViewModel`, Video in `SubjectFollower` + `VideoViewModel`. Tracking itself is the engine's `track/SubjectTracker` (both apps, under its owner's lock): `PatternTracker` in every copy, `SubjectFinder` (EfficientDet-Lite0 + pose, models in `engine/src/camera/assets`, packaged by Camera and Video only) a few times a second puts it back on the head; `Sight.changed` tells the gimbal to glide, `sureX`/`sureY` which way the picture tells the place: never turn after the other (the patch slides along an edge and the gimbal carries it on, up to 60°/s). Only speeds are ever sent. Never connect by the remembered address alone: the OM 7's is random, and `getRemoteDevice` takes it for public until Android has heard it (`GimbalLink` listens first). `docs/camera.md` › Osmo Mobile gimbal.
- **Video** (Android Camera; user side in `docs/camera.md` › Video, the pre-code exploration in `docs/video.md`):
  Dedicated `TEMPLATE_RECORD` / `STREAM_USE_CASE_VIDEO_RECORD` 16:9 video session (`CameraController.videoSession`, no RAW/depth/face-detect streams; 4:3 only when motion data is on), optional 10-bit `DynamicRangeProfiles.HLG10` (`hlg10Session`, decoded in `LinearizeProgram` via ITU-R BT.2100 inverse HLG OETF + `VideoTransferMath.HLG_RAW_SCALE` + `PreviewColor.rec2020ToRec2020` to undo the ISP's vivid CCM, shaded into `GL_RGB10_A2`) → 10-bit HEVC Main10 (`EncoderConfig.TEN_BIT_ORDER`, 1-time 8-bit fallback in `attemptRecording`), 24 or 30 fps (`VideoFps`), bumped bitrates (`12/22/35` Mbit/s 1080p, `30/50/80` 4K; Flat `18/34/50` / `45/75/110`), `VideoDevelopPolicy` (`HLG_EXPOSURE_OFFSET_EV = -1.0` on HLG10 to match photo mode's key; fixed `contrast 15` / `saturation 30` base on SDR and HLG10 LUT/Natural looks, 0 on HLG10 Film; hardware AE compensation from Exposure slider; `GRAIN_SIZE_SCALE = 1.0`; no AutoTone pumping), and 3-way `VideoStabilizationMode` (`OFF`, `OPTICAL`, `STANDARD` using `PREVIEW_STABILIZATION` EIS+OIS on API 33+).
  Long-take stability: `ViewfinderRenderer.pauseAnalysis` stops 512 px readbacks/AutoTone/histogram while recording, duplicate `SurfaceTexture` ticks short-circuit straight to screen blit, exact encoder-size shading submits to the encoder surface before screen blit (with mipmapped trilinear downscaling for 4K preview), `VideoRecorder` pools muxer `ByteBuffer`s (`SamplePool`) and sets `KEY_OPERATING_RATE = fps`, `RecordingVitals` writes off-main with `VideoDropStats`, and `ThermalLadder` dims OLED brightness (`CameraActivity`) / skips 4K mipmaps / warns / cleanly stops on `CRITICAL`, unplugged battery ≤ 5%, or free space < 500 MB.
  **The encoder's surface is found by a probe**, not the profile (`capture/VideoProbe.kt`): `VideoVariant` `STANDARD` (EGL window surface in the viewfinder's context, recordable RGBA8888 then the context's config: the Pixel's) → `OWN_CONTEXT` (`EncoderConfig.RECORDABLE_OWN_CONTEXT`: its own context sharing the viewfinder's textures; the OnePlus 11's Adreno refused the recordable surface in the viewfinder's context with EGL_BAD_MATCH, then Qualcomm's HEVC encoder refused RGBX buffers) → `RECORDABLE_VIEWFINDER` (`Viewfinder(eglConfig)`, the view made again) → `SOFTWARE_AVC`. Success = the first encoded frame; definite failures (EGL refused, encoder error) vs one-off (no output in 3 s, no encoder); remembered per `Build.DISPLAY` + SDK + the app's `lastUpdateTime` (`video` prefs); the remembered variant yields only after two failing recordings in a row, and a non-STANDARD one is stored only after STANDARD failed definitely (so the Pixel never leaves STANDARD on a hiccup). An encoder failing mid-recording stops it at once and keeps the file. Debug: `video-debug.txt` in the app's external files dir (`DebugProbe.videoDebug`: forced variants, hardware H.264, landscape, injected failures). Flat video (Apple Log, Rec.2020, 0 EV on HLG10 / +1.0 EV on 8-bit SDR), stabilization settings and AE lock: `docs/camera.md`.
- **RAW video in Camera** (Android, 2026-12-13; `docs/camera.md` › Video from RAW): `capture/VideoCaptureEngine.kt` picks RAW or
  the ISP per lens (`VideoCaptureEngines.choose`: RAW_SENSOR at 24/30 fps, a hardware encoder, ≥ 3.4 GB; failures remembered
  per build + lens in `RawVideoFallbacks`, debug `engine=raw|isp`); `CameraController`'s RAW video session streams the raw
  (Tensor alone, OnePlus with a small preview stream: `PreviewProfile.rawVideoStream`) to `rawFrames` (viewfinder,
  `Frame.rawBoost`) and `RawVideoTake` (engine `LiveRawVideoRecorder`); while recording, the viewfinder shows the recorder's own picture
  (`ViewfinderShare`, RAW video core above); where it draws itself (Flat, loupe) it is drawn at 75% (`VideoCaptureEngines.screenScale`: at full size the file lost detail) and sheds frames (`sheddingLevel`, ≥ 12 fps). Digital zoom is cut in the recorder's first pass (`RawVideoZoom`, asked per frame) and written into the motion data (`MotionFormat.ZOOM`) for `StabPlan`. Enhanced stabilization (`VideoStabilizationMode.ENHANCED`) =
  `videoMotionData` (derived, no stored switch); Saved files Stabilized only deletes the original only after
  `Stabilizer.render` saved the copy. RAW video takes ISO/shutter by hand (`CameraViewModel.manualExposureRange` caps the
  shutter at a frame; `metered` counts the frame's boost).
  Exposure there: AE compensation only for darker, brighter = `CameraViewModel.videoDigitalEv` (develop; Flat: `RawVideoTake.Request.flatGainEv`), because in low light the
  Pixel's AE ignores a brighter compensation; the frames carry the boost, so `appliedCompensationEv` counts all of the compensation in RAW video.
- **High-ISO video denoise** (Android Camera, 2026-12-14; `docs/high-iso-denoise.md`): `auto/analysis/LiveNoise.kt` gates on each
  frame's `SENSOR_NOISE_PROFILE` (`FrameState.noiseS/noiseO`, `CameraViewModel.videoNoise`, logcat `RawBoyNoise`): ISP video
  → `NOISE_REDUCTION_MODE_HIGH_QUALITY` (`setIspNoiseReductionHq`); graded RAW video → `ShaderParams.liveChroma` × `CameraSettings.videoDenoise` level (Off/Light/Optimal/High: threshold, strength, footprint) (`uLiveChroma`,
  `liveChroma()` in main_body.glsl: a 3x3 tent of the 512 px `uBase` copy (not a `textureLod` of `uImage`: the develop pass's min filter is plain GL_LINEAR, so it read level 0 only); put new shader code outside develop.glsl, which is
  ~63 KB of the 64 KB a generated Kotlin string allows). Experimental binned Flat 4K: `Config.binnedDemosaic`.
- **Motion data** (Android Camera, experimental, 2026-11-21; phase 0 of the software video stabilization plan in the
  project files' `video-stabilization/plan.md`): `CameraSettings.videoMotionData` (independent toggle under
  Settings › Experimental) → `VideoRecorder.create(fullFrame = true)` (1920×1440, no 16:9 crop, no `VideoFrameMask`) +
  engine `motion/MotionRecording.kt` (gyro uncalibrated + accel at 2.5 ms, `HIGH_SAMPLING_RATE_SENSORS`; camera frames via
  `CameraController.motionListener`, OIS samples via `setMotionData` → `STATISTICS_OIS_DATA_MODE` where offered;
  encoded frames via `VideoRecorder.onPresented`) → engine `motion/MotionFormat.kt` (binary `.motion`, JSON header with recording `fps`/`bitrate`/`flat`/`horizonLock`, async writer thread `async = true` so the GL thread never blocks on disk flushes, streaming `MotionData.read(InputStream)`, JVM tests `MotionFormatTest`; reader `tools/motion/dump.py`, keep both in step) in `getExternalFilesDir("motion")`.
  Post-recording stabilizer (engine `stab/StabPlan.kt`, `StabRenderer.kt`, `Stabilizer.kt`; Camera's `VideoStabilizer.kt` queues it; RawBoy Video's `StabilizedMp4Exporter` uses it too, its takes record `take.motion` through the same `MotionRecording`): 4:3 → 16:9 crop (`CROP_16_9 = 0.88`, 88% horizontal sharpness + 34% vertical margin), 9-tap Catmull-Rom bicubic resampling, full intrinsics (`fx, fy, cx, cy`) + Brown-Conrady `LENS_DISTORTION`, gyro drift subtraction, pan-aware adaptive smoothing, optional accelerometer Horizon lock (`videoHorizonLock`), and preserved bitrate/fps/Flat colour tagging.
  Pixel 9 Pro (probed): timestamps REALTIME, gyro 400 Hz, OIS samples only on the tele (physical 6).
- **Depth map** (Android Camera, experimental; user side in `docs/camera.md`): `CameraSettings.saveDepth` + `depthSource`
  (`DepthSource` SENSOR / DUAL_PIXEL / AI, `usable()` falls back per lens) → `CameraController.setCaptureDepth` adds one
  depth `ImageReader` to the session (stills only; a burst only on its reference frame) → `Still.depth` (DEPTH16 via
  `HardwareDepth`) or `Still.dualPixel` → `ShotSaver.depthOf` (AI fallback) → `RBDP` trailer + portrait blur.
  Dual pixel: `capture/DualPixel.kt` finds `RAW_DEPTH10`/`RAW_DEPTH` (hidden format ints 0x1003/0x1002) among a lens's or
  its physical cameras' depth configs; the output needs `setPhysicalCameraId`; which physical camera the phone accepts
  next to RAW is found by `isSessionConfigurationSupported` (Pixel 9 Pro: W on physical 2; the selfie refuses 7 and 8,
  remembered in `dualPixelRefused`). `retouch/DualPixelDepth.kt` (even columns = left halves; positive shift = farther;
  map 0.5 = focus plane). AI: `camera/depth/AiDepth.kt`, ONNX Runtime (`ai.onnxruntime` keep rule in
  `app-camera/proguard-rules.pro`) + Depth Anything V2 Small q4f16 (`noCompress onnx`). Time Kotlin on the phone with a
  non-debuggable build: the debuggable one ran `DualPixelDepth` ~3× slower.
  Millimetres: `depth/DepthCalibrationActivity.kt` (ARCore shared camera + the dual-pixel app surface; ARCore replaces the
  app's repeating request, so focus distances come through `SharedCamera.setCaptureCallback`; ARCore's depth timestamps
  are on its own clock, convert with `frame.timestamp - frame.androidCameraTimestamp`) → `DualPixelCalibrations` (own
  prefs, by camera id) → `ShotSaver.depthOf`: `DualPixelMetric.millimetres` (the AI map focused on the AI's person, else the
  confident cells at the in-focus shift: never just the most confident ones, which follow texture (1.20.9 selfie); mm anchored at the focus distance there, only the scale fitted, from physically possible shifts; a free fit
  collapsed on portraits in 1.20.8 and blurred the subject; per-pixel dual pixel alone was worse than the focus distance) → `RBDP` v2 (8-bit + `uint16` mm; v1 without mm).
  The shader reads the map through `depthBokehRadius(p, guide)` (`shaders/lens_blur.glsl`, assembled after film_form.glsl in
  Shaders.kt/.ts and gen.sh; split out because a generated Kotlin string constant must stay under 64 KB): a colour guided filter (`GuidedDepth.kt/.ts/.swift`, 3-channel He et al.: depth ≈ a·sqrt(guide) + b over a 9×9 window of the depth map against the 512 px base copy, Edge softness sets eps) computed on the CPU whenever the map, base or edge changes and uploaded as RGBA16F (a.rgb, b) to `uDepthMap`; the shader evaluates it per pixel with one bilinear fetch (`depthAt`). Without a base it is (0,0,0,d). The per-pixel bilateral quantile lookup it replaced notched edges in texel stairs, then haloed and veiled them when widened. Only the guided `bokehRadius(lm, p, guide)` exists: `uDepthMap`'s alpha alone is not the depth.
  Swift (Desktop, iOS Pro; 2026-11-23): `RawImage.depth` (`rb_depth_*`) → `ShaderParams.from(depthMap:)` (`depthBlurPx` = `depthBlur` × `Masks.maxLensBlur` × long side) → `DevelopTextures.bindDepth` (`uDepthMap`, RGBA16F guided coefficients) and `BokehTexture` (also gets `uBase`, the edge guide); sliders in `ControlsPanel.portraitBlur` only when the photo has a map. No estimate, pick tool or Camera capture on Swift yet.
  Web Pro (no Camera depth in the file): `PhotoSession.ensureDepthMap` (on Portrait blur > 0, after the skin mask for
  `SkinMask.person`) → `retouch/DepthEstimator.ts` in `worker/depth.worker.ts` (ONNX Runtime Web WASM bundled by Vite; `optimizeDeps.exclude` it, or in dev its WASM URL serves index.html,
  model from Camera's assets via `vite.config.ts`, both same-origin for COEP); `state.depth` says file/ai.
- **`Edition`** (`app-camera/src/main/.../Edition.kt`, iOS `Camera/Edition.swift`; one app, no flavours since
  2026-10-31): looks, default looks, Pictures folder / albums, Settings credits. Film mode's looks are `FilmLooks.ALL`
  rendered by `film_form.glsl`, exactly as Auto's Film mode. **B&W mode** (`Edition.monoLooks` = the mono looks; the colour `looks` leave them out, and a remembered mono `lookId` moves into B&W mode on load): `CameraSettings.mono`/
  `monoLookId`/`filter`, `CameraSettings.develop` (both platforms) = the mono stock (AgX + mono LUT, Auto's looks) +
  Saturation -100 + `DevelopParams.bwFilter` (`BwFilter`: luminance-normalised channel gains folded into the WB matrix in
  `ShaderParams.from`, all ports; identity by default). Saturation -100 makes the scene grey before the LUT, so the
  filter alone sets the spectral response and Strength < 100 stays grey (`applyLut`'s keep). The DNG stays colour. B&W grain is ×3 (`MONO_GRAIN`/`monoGrain` in `grainStrength`, owner's choice). Tasks:
  `:app-camera:assembleDebug`, engine tests `:engine:testDebugUnitTest`.
  **Film mode** (2026-10-31, what RawBoy Film was): `Edition.filmLooks`
  (= `FilmLooks.ALL`), `CameraSettings.film` (default **on**, owner's
  choice) / `filmLookId` (its own pick: LUT look and stock ids collide, `portra400` is both), `filmMode` = film && !mono (B&W lists only the mono looks, owner's choice; `film` stays set, so the toggle stays lit). Film + B&W (`filmMono`): the mono looks with Contrast +20 (`FILM_MONO_CONTRAST`, an `Adjustments.contrast` in `develop`) and grain × 1.5 on top of `MONO_GRAIN` (`FILM_MONO_GRAIN`; iOS `filmMonoContrast`/`filmMonoGrain`), owner's choice.
  UI: `FilmToggle` (Material "theaters" path; iOS SF Symbol `film`) next to `MonoToggle` (B&W, moved up from the shutter row) in the Look row's label slot; each toggles by itself (both can be lit; B&W wins). RawBoy Camera wears RawBoy Film's icon (`tools/icons/gen.mjs`).
  One output folder for both modes (owner's choice). spektrafilm credit in `Edition.credits`.
  History: RawBoy Film was the `film` flavour of `:app-camera` (`app.rawboy.camera.film`, iOS target `RawBoyFilm`) until
  it merged into Film mode (2026-10-31); before that it lived in its own GPLv3 repository (`lexusag/RawBoyFilm`, kept for the source
  of those releases) with a GPL port of spektrafilm's grain/halation (`shaders/film/film.glsl`), an engine `film`
  edition without the DNG SDK, and a "Sync RawBoy Film" workflow. All of that is gone: never bring GPL code back.
- **Auto's Film mode and Camera's Film mode** (Android/iOS/web, GPL-free): `shaders/film_form.glsl` is RawBoy's own film
  formation (`filmOptics`, `applyFilm`), assembled after `develop.glsl` in every build; `develop.glsl`/`main_body.glsl` call them unconditionally behind `uFilmAmount > 0`. Formation:
  contrast as a log-exposure slope around 0.18 → Apple Log (Apple's published curve) → film LUT → density wire →
  grain → print LUT. Grain: Selwyn's law from an RMS granularity at 48 um, density dependence D(1 − D/Dsat), per-pixel
  Gaussian with half-weight neighbours, footprint-scaled. Halation: a Gaussian of half the base-reflection disc radius
  from the **highlight-boosted bloom copy** (`uBloomHalo`; `uBase` without one; light sources sit far above clip and
  only they halate visibly), weighed by `bloomKnee` at `uExposure` like bloom: the highlights give up `uFormHalation`
  of their light and it returns around them (midtones untouched). The disc is ~1.6 copy texels (σ), so it sums the copy's
  texels within 3.5 texels, each weighed by a Gaussian × round rim of its exact distance: bilinear (and B-spline) taps
  spaced over a texel apart drew checkered squares around small lights. Slider: `ShaderParams.halationGain` (linear to 1 at
  100, then doubling every 25: 16 at 200; all ports). Scatter: 4 diagonal taps. Parameters: `luts/spektrafilm/
  formation.json` (`FilmStock.formation`; uniforms `uForm*`), fitted on output statistics to the old GPL film shader's renders (with
  `tools/film_eval/compare.mjs`, which stayed in the RawBoyFilm repository). **Clean-room rule:** never read or copy
  spektrafilm's code into `film_form.glsl`; tune on output statistics only. Results (2026-10-13, IMG_0805/IMG_4239): formation dE
  median 0, grain within ~10% (slides' R/B within ~20%), halation red group (Gold, X-Tra,
  Kodachrome) vs neutral group. Auto keeps one pick per mode (`AutoPhoto.mode`, `filmLook`, `suggestedFilm`;
  `LookSuggester.suggestFilm`); removed looks/stocks/LUTs map to kept ones via `RetiredLooks` (all ports: `byId`,
  preset apply, LUT open). Film-look thumbnails are keyed `film:<id>` (stock ids equal LUT look ids). Grain
  ±50 scales `filmGrain` 0..200. `PhotoSession.selectFilm`/`filmData` (filmLoader) like `selectLut`. Web: cubes are
  URL assets fetched per stock (`film/FilmStocks.ts`). **Pro's Film tone mapper** (all platforms; right after AgX on web, Desktop and iOS, 4th on Android): its chip/segment
  is selected iff `params.film != null`; `toneMapper` keeps its value (what Film strength < 100 blends with).
  While `film` is set, `ShaderParams.from` drops the user LUT (all ports; Pro hides its LUTs tab, `params.lut` is kept). `setToneMapper` clears `film`, `useFilm`/`selectFilm` set it (last stock remembered per session, `filmAmount` 100 on
  turning on) and load it through `PhotoSession.selectFilm` (Pro VMs pass a `filmLoader`; also on open, preset apply,
  Reset). Android's preview passes `film = filmData` to `ShaderParams.from` (EditorScreen). Film fields are in the
  Light preset group (`Presets.kt/.ts/.swift`; tests `PresetsTest.kt`, `engine.test.ts`). Vite doesn't
  watch `<repo>/shaders`: restart the dev server after editing them. Not tuned yet: Auto's exposure targets were set for AgX; the film
  print renders darker shadows (owner to judge).
- spektrafilm LUTs (`luts/spektrafilm/`, Camera's and Auto's Film modes): each stock baked with
  spektrafilm's own LUT creator (pinned at 500bc42), 2-LUT topology, Apple Log in → normalised film CMY density →
  sRGB, plus `stocks.json` (density wire; its grain/halation blocks are no longer read). Slides use `io.scan_film`.
  The bundle's input gain is 1, i.e. linear 0.18 = middle grey, which is RawBoy's grey after `uExposure`. The
  generator (`tools/spektrafilm_luts/generate.py`, which runs spektrafilm, GPLv3) stayed in the RawBoyFilm
  repository: regenerating means running it there and copying the folder here. LUTs on units 8/9 (`FilmTextures`),
  stock data `film/FilmStocks.kt`, looks `auto/looks/FilmLooks.kt`, `DevelopParams.film*`. Paper white is ~0.85
  sRGB (spektrafilm's print), not 1.0.
- `tools/film_luts/generate.py` — regenerates the film `.cube` LUTs with spectral_film_lut (`uv run …`). It contains
  the inverse of AgX from `shaders/develop.glsl`: a change to AgX's constants or curve needs the same change there and
  a regeneration. Colour negatives are scan-inverted (an RA-4 print was too contrasty on top of AgX); Aerochrome was
  tried for infrared and doesn't work from RGB (no IR signal). Per-stock contrast (scan gamma / push) and saturation in `STOCKS` were
  fitted (one-off script, not in the repo) to the old HaldCLUT looks' Oklab L std and mean chroma in Auto (Strength
  80 + their old deltas), never below the datasheet-neutral values; the owner found the neutral versions bland.
- `engine/src/main/assets/models/` — MediaPipe models (stored uncompressed: `noCompress` tflite/task).
- `web/` — RawBoy Web (Vite + TypeScript + React; see `web/README.md`). The Viewer's `@rawboy/viewer` package (MIT; `FileHost`, `ShellHost`)
  comes from a pinned Viewer release or a sibling checkout: `web/viewer-source.sh git|local` (commit only `git`). `web/native/` builds the engine's C++ to
  WASM with Emscripten, using `engine/src/main/cpp` in place (`wasm_bridge.cpp` = embind counterpart of
  `jni_bridge.cpp`/`band_ops.cpp`/`jpeg_jpegli.cpp`); `rawboy-full` adds the DNG SDK when `third_party/dng_sdk` exists (loaded first; `build:public` requires it).
  `web/src/engine/` is a file-for-file TS port of the Kotlin engine (same names; keep both in step: a change to
  ShaderParams, LensTransform, WhiteBalance, AutoTone, Looks… needs the same change in the `.ts`). `src/worker/` hosts
  the WASM; `src/ui/pro` and `src/ui/auto` port the two apps' view models (`ProStore`, `AutoStore`) and screens.
  SEO: `index.html` (meta, JSON-LD, static text in `#root` that React replaces) + the `seo` plugin in `vite.config.ts`
  (`SITE_URL` → canonical/OG URLs, `robots.txt`, `sitemap.xml`); hosting and Search Console in `docs/cloudflare.md`.
  `src/platform/` is the only place that touches File System Access, pickers and OPFS (`platformBoundary.test.ts` checks it): `platform()`
  = `BrowserPlatform` on the website (over the Viewer's `BrowserFileHost`), `DesktopPlatform` (`src/desktop`) in the Windows app. Pages hold a
  `Folder` (path + name), never a handle; what `FileHost` lacks (a `File` for the engine, remembered folders, streamed video
  output, a cache that deletes) is on `Platform`. Tests: `MemoryPlatform`; in Chrome `node tools/browser_files/check.mjs`.
  `src/ui/browser` is web-only (no Kotlin/Swift counterpart): RawBoy Browser, culling a folder. Previews come from
  `engine/browse/EmbeddedPreview.ts` (the cameras' embedded JPEGs found by walking TIFF IFDs/SubIFDs, CR3 boxes and
  the RAF header with `Blob.slice`, never the raw decoder; a scan for JPEG streams is the fallback, and lossless JPEG
  = sensor data is rejected by its SOF). DNG 1.7 JPEG XL previews (compression 52546; Adobe DNG Converter's lossy DNGs
  keep only a 256 px JPEG beside them): `findJxlPreview` → wasm `decodeJxl` (libjxl from the DNG SDK build; lite build
  has none and falls back to the JPEG) → `Previews.jxlViewImageOf`; the grid decodes the smallest JXL ≥ 400 px
  (`BrowserStore.thumbnailSource`, not cached), the viewer the smallest ≥ 2560. Test files: `.raw/DSC0227*-compressed.dng`
  (Sony A7 III, 1024 + 6000 px JXL previews). Real previews (opt-in, Browser's `realPreviews`, off by default, key R or button):
  viewer develops raws as shot at 2560 px via `developAsShot` instead of the camera's embedded JPEG. Ratings: `engine/browse/XmpSidecar.ts` edits only `xmp:Rating` and
  `rawboy:Pick` in place, so other apps' sidecars survive. Pro edits (opt-in, Browser's `editsInSidecars`, off by default): `rawboy:Develop` = escaped
  JSON from `develop/Edits.ts` (fields differing from the photo's as-shot defaults, strokes kept via
  `parseLayers(v, true)`); `BrowserStore.editsSidecar` hands an `EditsSidecar` to `ProStore.open` (writes queued on the
  Browser's rating chain; Pro debounces 800 ms, flushes on open and when the page hides). Auto: `rawboy:Auto` =
  `ui/auto/AutoSidecar.ts` JSON (look ids, strength, adjust, the preset as preset JSON, edits as edits JSON vs global
  defaults; `paramsOf` puts the analysis's `displaySource` back). `AutoStore.add(files, sidecars)` restores before
  analysis (`restoring`), `changeDevelop` saves (800 ms). The Browser keeps the last folder's handle in IndexedDB
  (`platform/handles.ts`, shared with the LUT folder); opening a folder hands photos with `rawboy:Auto` to Auto
  (`onAutoEdited`). Bin = `_bin` subfolder via `FileSystemHandle.move` (copy +
  size check + remove where move is missing). Browser-tested with OPFS standing in for `showDirectoryPicker` and
  generated TIFF/CR3/RAF files (no real raws needed).
  Shared native pieces: `decode.cpp` (decoder order), `image_ops.cpp` (downsample, copyTile), `band_ops.h`,
  `jpegli_settings.h`, `dng_sdk.cmake` (platform define is a parameter: `qAndroid=1` / `qWeb=1`).
- **Lensfun** (web Pro, 2026-11-11; Lens tab, `ui/pro/LensfunPanel.tsx`/`LensfunStore.ts`, `engine/lens/Lensfun.ts`/`LensfunData.ts`): the lens database
  (CC BY-SA 3.0; the library is LGPL and **not used**: never copy its code) converted by `tools/lensfun/convert.mjs` into
  `web/public/lensfun/` (`index.json` + `calib-<xml file>.json`, fetched lazily, nothing at start-up; licence and upstream commit in its
  `README.txt`, the notices have it too). `lensfunCorrection` puts ptlens/poly3/poly5 distortion, linear/poly3 TCA and "pa"
  vignetting (rescaled to the photo's sensor and real focal length like Lensfun's `rescale_polynomial_coefficients`, calibration
  set by its crop rule, linear interpolation over focal length, IDW over focal/aperture/distance for vignetting) into a
  `Warp` (3 planes with TCA; u² weighted even-polynomial fit, error ≤ ~1 px at a 24 MP corner) and `RadialVignette`, which
  `PhotoSession.setLensfun` swaps into `LensInfo` (`withLensfun`, keeps the shading and the fisheye circle): no shader change.
  Generic lenses are the same data for one focal length; fisheye types only drive the existing Fisheye slider (equidistant).
  Not in presets/edits. Swift port (2026-11-15, RawBoy Desktop and iOS Pro): `lens/Lensfun.swift`/`LensfunData.swift` (an actor reading the same folder, bundled as the engine's `lensfun/` resource), `Pro/LensfunStore.swift`, `Pro/ui/LensfunPanel.swift`, tests `LensfunTests` (the web's cases); Android not ported. Update the data by re-running the converter on a newer Lensfun checkout.
- **RawBoy Desktop** (macOS, 2026-11-15; `docs/desktop.md`): target `RawBoyDesktop` in `ios/project.yml` = `ios/Pro/` (minus `ProApp.swift`; shared with iOS, UIKit parts fenced
  with `#if canImport(UIKit)` and macOS replacements: `MaskTouchView`/`CurveTouchView` as mouse NSViews, `DevelopPreview` as NSViewRepresentable) + `ios/Desktop/` (`DesktopApp` app/menus,
  `DesktopModel`, `SidecarEdits` = `EditsPersistence` writing `rawboy:Develop` 800 ms debounced, `KeyboardShortcuts` = NSEvent monitor on physical `keyCode`s, `DesktopRoot`).
  Hooks in the shared Pro code: `EditorViewModel.persistence`/`currentURL`/`export(_:to:)`, `EditorCommands` + `EditorAction`
  (`Pro/ui/DesktopInput.swift`); the macOS-only `PointerSurface` (wheel zoom, middle-button pan) and `SliderWheel` live in the engine (`view/MacPointer.swift`), used by Pro and Auto. The engine builds for macOS as `RawBoyEngineMac` (same sources, module `RawBoyEngine`, arm64 only: `Float16` is unavailable on Intel; no MediaPipe, `SkinSegmenter` is a
  stub that throws). Native: `ios/native/build.sh` adds a universal macOS slice (DNG SDK built with `qiPhone=1`). Needs the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).
  CI's `desktop` job (ci.yml, macos-26, native libs cached by source hash) builds the app and runs these tests on every PR touching `ios/`, `shaders/` or the C++: the only check that compiles Swift.
  Film scan (2026-11-15; also iOS): `ScanScale` + `metal/ScanUpscaler.swift` (scan.frag passes), `ExportSettings.filmScan` (UserDefaults `export.filmScan` / `auto.exportFilmScan`), `Exporter.renderBands(scale:)`, `OffscreenDeveloper.render(scale:)`; `ScanTests` (set `RAWBOY_SCAN_IN`/`RAWBOY_SCAN_WEB` to compare the pre-pass with the web's WebGL output: the harness is a Chrome page running scan.frag, see CHANGELOG).
  Packer (2026-11-15; Window `packer`, ⇧⌘P): `ios/native/rawboy_pack.cpp` (`rb_pack_inspect`/`rb_pack`/`rb_pack_free`, macOS slice only, with `dng_pack.cpp` and `camera_lens_data.cpp` from the engine), `pack/Packer.swift` (macOS wrapper: memory-mapped input, `RawImage.onLargeStack`, ImageIO preview encoder), `pack/PackSettings.swift` (port of web's packer/settings.ts: presets, summary, apps table, names), `Desktop/PackerModel.swift` + `PackerView.swift`; `PackerTests` run the formats over real files (`RAWBOY_PACK_FILES`, `RAWBOY_PACK_REF` = web.json from the WASM packer in Node, `RAWBOY_PACK_WEBOUT`), debug `RAWBOY_PACK_PROBE`.
  Auto mode (2026-11-15): `Auto/` is in the Desktop target (minus `AutoApp.swift`; `Auto/ui/PlatformBars.swift` maps toolbar sides), `DesktopModel.mode`/`auto` + `DesktopRoot` switch (⌘1/⌘2), `Desktop/AutoDesktopRoot.swift`, `SidecarAuto` (`AutoPersistence`) writing `rawboy:Auto` (`auto/AutoSidecar.swift`, port of web's AutoSidecar.ts; `XmpSidecar.readAuto/writeAuto`), `AutoViewModel.saveExported` moves exports into the chosen folder, keyboard in `KeyboardShortcuts.handleAuto`, `--auto` launch files (`--import-as`; RawBoy Viewer sends `rawboy-desktop://auto?as=looks|film|plain&path=…`, `DesktopModel.handle(link:)`), debug `AutoBatchProbe` (`RAWBOY_AUTO_PROBE=<files/folders> "RawBoy Desktop"` prints analysis/sidecar/export timings).
  Skin on the Mac (2026-11-15): `retouch/SkinSegmenterVision.swift` builds the `SkinMask` from Apple's Vision (face contour + forehead cap minus eyes/brows/lips/nostrils, a face-sampled skin-colour model for the cap and for body skin inside the person mask; tries several exposures; `SkinSegmenter.preferredDimension` = 1280 copy); `SkinMask.face`/`.faces` (`FaceShape`: lower lids, line-area centres, width; `FaceShape(mesh:)` from MediaPipe's 478 points as web indexes it).
  Portrait retouch: `retouch/PortraitRetouch.swift` (port of web's PortraitRetouch.ts, same numbers and tests), `DevelopParams.portraitRetouch` + 6 modular sliders (retouch preset group), `LayerAdjust.retouch` per layer, `ShaderParams.retouchMap`/`skinFix`, the map replaces the skin texture (RGBA16F) while in use (`DevelopTextures.bindMask`), `PhotoSession.scheduleRetouch`/`retouchMapFor` (export). Enabled on both Mac (Vision `faces`) and iOS (MediaPipe `meshes`/`faces`).
  Healing brush (2026-11-15): `develop/HealSpots.swift` (port of web's HealSpots.ts), `DevelopParams.healSpots` + `Edits` (`healSpots`, same JSON), `RawImage.syncHeal` → `rb_sync_heal` in `rawboy_native` (spots + polyline strokes into `blemish.cpp`'s incremental `syncHealing`),
  `PhotoSession.scheduleBlemishes` heals strokes and Blemish removal together (`healedKey`), UI `Pro/ui/HealPanel.swift` + `HealOverlay.swift` (macOS top-bar button and B outside Masks; iOS Pro top bar scrolls horizontally to include Heal, with touch **Pick source**). Android (2026-12-02): `RawNative.syncHeal` → `RawImage.syncHeal`, `app-pro/.../ui/HealPanel.kt` + `HealOverlay.kt`; `PhotoSession.healAndPatch` runs under `NonCancellable` (a cancelled run would drop the patched preview of a change `syncHealing` already made).
  Sliders (2026-11-16): `view/MacSlider.swift` is the Mac's develop slider for `ParamSlider` and `ValueSlider`: an NSSlider with its own NSSliderCell drawing (hairline, tick at the default, amber only from the default to the value; gradient tracks for the primaries), so mouse, wheel, keyboard and VoiceOver stay native. SwiftUI-drawn tracks didn't take the mouse and a near-transparent system slider couldn't be dragged by its thumb: don't go back to either. `neutralSegments()` gives segmented pickers graphite on the Mac (the window's tint is amber).
  Bar and inspector (2026-11-16): on the Mac `EditorTopBar.rows` is one row and `ControlsPanel.inspector` replaces the tabs with collapsible sections (`section(_:reset:)`: a section is edited when resetting its fields to the photo's defaults would change the params; closed ones in `pro.closedSections`); the slider groups are split into `lightSliders`/`curves`/`whiteBalance`/`primariesSliders`/`sharpness`/`portrait`/`effects`, which the phones' tabs still stack. Photo only (Tab unless Full Keyboard Access is on, F): `EditorAction.togglePhotoOnly`, `PhotoWithControls(hidden:)` keeps the photo's place so its Metal view survives.
  Auto grid (2026-11-16): on the Mac `GridScreen` is `sidebar` (batch settings, DESIGN.md surface, 220 pt) | `macGrid` (LazyVGrid of even columns ≥ `macCellMin`, `vm.rowStarts` = every `columns`th index for the arrows) and `PhotoCell.macBody` (fitted 3:2 tile, name and look under it); the phones keep the settings line and `justifiedGrid`.
  Auto photo view (2026-11-16): on the Mac `DetailScreen.macBody` = `macBar` (Pro's one-row bar) + `PhotoPage` alone, 12 pt margin (no pager: it drew a scroll bar) | `macPanel` (`InspectorSection`s Look/Light/Colour/Detail, closed ones in `auto.closedSections`; `LookGrid` wraps the chips so the wheel scrolls them). `view/MacBar.swift` (engine, macOS): `BarTool`/`BarToolLabel`/`BarButtonStyle`, `InspectorSection` + `InspectorSections`, also behind Pro's `ControlsPanel.section`.
  Look selector (2026-11-16): `Pro/ui/LookSelector.swift` (port of web's `LookSelector.tsx`; bar button `EditorTopBar.onLooks`, armed state in `EditorScreen`, ← → via `EditorCommands.looksOpen` / `.looksPage`): each look of the page is developed over the whole preview by a shared `ThumbnailRenderer` at the picture's size and drawn clipped per stripe in a Canvas.
  Browse mode (2026-11-16): third `AppMode` (⌘3, `Mode`/`Browse` menus, `DesktopRoot.BrowseDesktopRoot`) hosting RawBoy Viewer's `ViewerUI` (`RawBoyViewerPackages` in `ios/project.yml`, between the `viewer-package` markers, switched by `ios/viewer-source.sh git|local`: `git` (committed) = `exactVersion:` the tag in `VIEWER_FROM` of github.com/lexusag/RawBoyImageViewer (its root `Package.swift`; v0.2.0 has none), Debug builds of a git checkout are unoptimised; `local` = `../../RawBoyImageViewer/Packages` for development (do not commit); CI/release cache SourcePackages while `git` and clone the Viewer's `VIEWER_REF` only while `local`; see docs/desktop.md); products RawBoyBrowseKit (engine, Auto, tests, Desktop), ViewerFiles, ViewerImaging, ViewerUI (Desktop only); the package declares macOS 15 and iOS 17, the Kit stays universal, Desktop arm64). `DesktopModel.browse` = `AppModel(options:)` with `hidesDockAndMenuBar` off and `viewerInHostWindow` on, settings under `desktop.browse.` (`ViewerSettings.store`, set before the model is made); the keys are ViewerUI's own monitor (only while Browse shows; `KeyboardShortcuts.handleBrowse` takes ⌘1/⌘2 only); `Desktop/DesktopHandOff.swift` = `PhotoHandOff` in-process (E opens in Pro via `DesktopModel.open`, which switches to Pro and keeps Auto's batch; Send to Auto = `addToAuto(as:)`). Real preview (R, Compare) = `Desktop/EngineRealPreview.swift`: a `RealPreviewProvider` on `RawImage.open` + as-shot `DevelopParams` + `Exporter.renderCGImage` (new: the system-JPEG export's pixels as a CGImage), one at a time under a lock with the `ExportGpu` dropped after 20 s idle, sidecar orientation applied once by `ImageLoader.oriented`, Core Image fallback; set in `DesktopModel.browse` before the `AppModel`; compiled into `RawBoyEngineTestsMac` (`EngineRealPreviewTests`: size, pixel-match with a `PhotoSession` export, orientation once, fallback, `testTimings`); debug `RAWBOY_BROWSE_PROBE=preview`. The Kit's `XmpSidecar`/`PhotoSidecar`/`ExifOrientation`/`PhotoOrder` replaced the engine's copies (selective `import enum RawBoyBrowseKit.X`: a whole-module import clashes with the engine's `CropRect`, `Histogram`...); `CaptureDate` is `auto/CaptureDate.swift`. The iOS targets use the Kit too but could not be built here (no iOS slice of the native frameworks); `EngineTests/Fixtures/Xmp` is shared with the Viewer's tests. Debug `RAWBOY_BROWSE_PROBE=1 "RawBoy Desktop" --browse <copies>`.
  Browse full-screen viewer (2026-11-16): `DesktopModel.immersiveViewer` (Mode menu toggle, `desktop.browse.viewer.immersive`) flips `browse.options.viewerInHostWindow` (the options are read per opening: `AppModel.options` is settable, `openSelectedInViewer(inHostWindow:)` overrides one opening, ⌥⌘↩); `hidesDockAndMenuBar` is on for Browse's own windows only, `opensOnHostScreen` on; `mode.didSet` calls `AppModel.closeOwnWindows()` when leaving Browse; E in a window of its own = `PhotoHandOff.openInEditor` then the viewer closes (`ViewerSession.openInEditor`); `BrowseDesktopRoot` also places `CompareView`. Viewer side: `ViewerOptionsBox`, `ScreenWatch` (display changes, resign active, quit), `CompareWindowController` embedded mode. Debug `RAWBOY_BROWSE_PROBE=immersive`. Needs a human on real displays (second display, unplugging, separate Spaces).
  Pro filmstrip (2026-11-16): `Desktop/ProFilmstrip.swift` (`Filmstrip` lists the open photo's folder with the Viewer Kit's `FolderScanner` + `PhotoGroups` (names only, RAW+JPEG once) and shows `ThumbnailStore` thumbnails (embedded previews, disk-cached), skipping `isOnlineOnly` placeholders; `WheelScrollsSideways` turns a wheel's vertical turn sideways), shown through `EditorCommands.filmstrip` under `previewArea`; ← → in `KeyboardShortcuts` (`DesktopModel.openNeighbour`) unless an `NSControl` has focus.
  Displays and accessibility (2026-11-15): `view/DevelopPreview.swift`'s `PreviewView` (an MTKView subclass) tags its CAMetalLayer sRGB (the shader writes display-encoded sRGB; untagged, a wide-gamut screen shows it over-saturated and the window never gets converted per display) and redraws on `didChangeScreen/BackingProperties/ScreenProfile`; SDR only, no EDR. `Desktop/WindowSetup.swift` (also on the Packer window) moves a window that is mostly off every screen (restored onto a gone display, display unplugged) to the main screen via `WindowPlacement.corrected` (pure, tested); SwiftUI autosaves `NSWindow Frame main`. Accessibility: `view/Accessibility.swift` (`Motion.animate/easeOut` for Reduce Motion, `chipStyle` for Increase Contrast, `tapButton` = a plain `Button` so chips/LUT rows/value readouts get button + selected traits, keyboard focus and a ring where `onTapGesture` had none), sliders (`ParamSlider`, `ValueSlider`) have label/value/hint/Reset action, `Toast` posts a VoiceOver announcement, grid cells (`GridScreen.activate`/`spokenState`), `SectionLabel` headers, tone-mapper picker label, NSView overlays described as groups. Debug `RAWBOY_PROBE_SCREEN=1|offscreen` prints window/screen/colour space and tests the off-screen fallback. SwiftUI builds no accessibility tree without a real assistive client, so the wording is unverified by ear.
  Interface size (2026-11-17): the Viewer's Settings › Interface size (`app.uiScale` under `desktop.browse.`) → `DesktopModel.interfaceScale` (UserDefaults change notice, live) → `EnvironmentValues.interfaceScale` on both windows → `view/InterfaceScale.swift`'s `interfaceScaled()` (lay out at size / scale, `scaleEffect` from the top-left; a no-op off macOS) on Pro's bar and filmstrip, `PhotoWithControls`' panel (width × scale, ≤ 45%), Auto's grid screen and photo bar, the Packer. Browse scales itself (`BrowserRoot`); never wrap it or the photo's Metal view.
  Auto names, reset, panel width (2026-11-15): `DetailScreen.LookNameLine` (name above the strip, strip `.scrollIndicators(.never)`), grid cell `.help` + caption font on the Mac; `AutoReset` (engine, pure) + `AutoViewModel.resetAll`/`requestReset` + `ResetAllSheet` (GridScreen.swift) shown by `AutoDesktopRoot`, toolbar `onResetAll`, menu "Reset All Photos…"; each photo one undo step via `changeDevelop(force:)`, lens choice and `kept` untouched. Pro side panel: `PhotoWithControls` hides vertical scroll bars on the Mac and clips; `ControlsPanel.light`'s tone-mapper row is a `ViewThatFits` (label beside, else above) with a small-size segmented control: a row whose minimum is wider than the panel makes the VStack (and every flexible slider track) that wide, centred = shifted left + overflowing right. A segmented Picker gives every segment the widest one's width: from five words on use `FittedSegments` (`view/FittedSegments.swift`). `reportsWidth`/`SliderWidthLog` (DEBUG) + `RAWBOY_PROBE_SLIDERS` measure it; `RAWBOY_PROBE_RESET` drives the reset. `AutoParityTests` pins web's numbers (no face mask) for Pixel DNGs.
  Video mode (2026-12-19, reworked 2026-12-24; `docs/video-editor.md` has the file map): `ios/Desktop/Video/` (`AppMode.video`, ⌘4), all of it also compiled into `RawBoyEngineTestsMac`; `Desktop/Speech` (captions, WhisperKit) and `Desktop/Music` (Generate Music: Stable Audio 3 Small ported to mlx-swift, pinned to 0.31.4; weights downloaded on request, never bundled; check changes with `MusicProbe`'s parity run) only into the app; its second model, ACE-Step (`Desktop/Video/VideoAceStep.swift`), runs as acestep.cpp's two programs in Contents/Helpers (`ios/native/acestep.sh`, pinned commit; `release.yml` signs them; keep `use_cot_caption` off). Pure files (`VideoProject`, `VideoTime`, `VideoFraming`, `VideoCovers`, `VideoBody`, `VideoWords`, `VideoVersions`, `VideoLogCurve`, `VideoLoudness`, `VideoExportSettings`, `Montage`: Foundation only, for Windows later) hold every rule; `.rbvideo` JSON v3, unknown versions refused, older ones read. **Two projects in the model:** `project` is the edit, `shown` = `project.applied(versionID)` is what the screen and the player use; clip indices are the same in both (a hidden clip stays in the list and takes no time), times aren't (`editTime`). `overlap(i)` ≤ half of either clip, so ≤ 2 clips show at once. Tracks and instructions share `VideoTimeline.spans`' CMTime rounding (keep it so, or frames fall between instructions). A change that only affects drawing makes a new video composition, not a new composition (`Structure`): a new drawn-only field goes into its `plain()`. `VideoGradeRenderer`'s MSL is compiled at run time: `VideoPipelineTests` is what catches a mistake in it; the grade stays in step with the web Video page's `render.ts` (Mac-only controls at rest = the same pixels). Exports are 10-bit through a 16-bit float compositor. Covers have Censor's looks: `VGGround` averages or blurs a mipmapped copy under them (never less than a good part of the cover's radius: no look may let the original through, `testCoversLetNothingThrough`), then `CoverLight` (engine; `shaders/cover_light.glsl`, built by gen.sh) screens the leaks and flares over the graded picture. `bareOnly` leaves dressed parts out: `VideoFabricFinder` (MediaPipe's segmenter as Core ML, made by `tools/clothes_parsing`) → `VideoFound.bare`, where unknown means covered. It needs all six looks (three crop sizes, each also with levelled light): close up the model takes white clothes before a white wall for background, and at half the light bare skin too; so "background" never counts as dressed where the body pose saw somebody, only where a tracker was followed (`VideoFabric.share`). Raise `VideoCoverSearch.way` when that changes, so that projects are looked through again. A clip has any number of covers, 16 (`VideoCover.most`) are drawn at once: `VideoCoverTidy.swift` merges the ones that hide the same thing, and an export or saved frame with more at once fails (`crowdedCovers`). Never leave a find out quietly. Changes by hand are `VideoCover.changes` (exact at their moment, fading in 1.5 s); `track` stays as found: draw from `at` / `path`. Skin retouch (`VideoClip.retouch`): `VideoFaceFinder` (Vision, 15 looks a second, kept in Caches as `faces-v1`: raise it when the finding changes) → `VideoFaces` (pure: tracks, poses in the stored frame's coordinates, so turns and mirrors don't matter) → `vgRetouch`, before covers and grade. Auto Cover (`VideoAutoCovering`): `VideoProject.unsearched` says what is still to be looked through, exports go through `withCovers` and fail rather than go out uncovered; private parts come from Vision's body pose (`VideoBody`), because the ready-made nudity detectors are GPL/AGPL. The timeline follows Interface size by its scroll view's magnification, never `interfaceScaled()` (AppKit's clicks don't follow a scale effect). Long jobs take turns (`takeTurn` / `perform` / `inQueue` in VideoStudio.swift), one at a time: a new heavy job goes through one of them, and a job never asks for a second turn while it holds one. `selected` is what the panel shows, `also` what is selected beside it: a change to clips goes through `editSelected`/`alike`. Steadying (`VideoSteady.swift`, `VideoMotionData.swift`): shifts are fractions of the picture (pixels once threw the frame from edge to edge); raise the cache kind `steady-v2` when the finding changes. Read a file's sound only through `VideoSoundReader` (many waiting reads used up Swift's threads and the app stood still). The side panel stacks its rows in `VideoColumn`, never a bare VStack (which grows with its widest row, and every slider with it); buttons go in a `VideoRow`, and `VideoColumn.tooWide` tells the tests of a row that doesn't fit. The timeline is one AppKit canvas driven by `press` / `drag(to:)` / `release` (tests use them). ffmpeg is found and run as a separate program: never link or bundle it. `web/src/montage/` and `Montage.swift` stay in step. RAW takes: engine `pack/RawTakeConverter.swift` + `ios/native/rawboy_rbraw.cpp` (macOS slice only, wraps `app-video/src/main/cpp/raw_video_reader.cpp`, hence that path in the desktop-native cache keys). Keys in `KeyboardShortcuts.handleVideo` (a new one also goes into the "?" sheet, `Desktop/Video/VideoHelp.swift`), quit guard via `QuitWork.videoExporting`/`unsavedVideoProject`. The microphone needs `ios/Desktop.entitlements` in the signed build (release.yml). The web Video page stays for grading flat clips on a phone; the web Montage page stays until the Mac montage has been tried.
  Tests: `xcodebuild test -scheme RawBoyEngineTestsMac -destination 'platform=macOS'`; `DesktopBenchTests` prints decode / frame / export timings. `Edits.swift` is checked against the web's
  JSON (`tools/edits_fixtures/generate.ts` writes `EngineTests/EditsFixtures.swift`); `XmpSidecar.swift` mirrors web's `XmpSidecar.ts` and RawBoy Viewer's `RawBoyBrowseKit` port.
- **RawBoy Packer** (2026-11-01, web only; `docs/packer.md`): `web/packer.html` + `src/packer/` (`PackerApp`, `PackerStore`:
  one `worker/packer.worker.ts` per file at once, each its own rawboy-full instance; `settings.ts`: presets, the live
  summary and the "Opens in" table, numbers measured on the owner's files) → wasm `packInspect`/`pack` →
  `engine/src/main/cpp/dng_pack.cpp` (DNG SDK builds only, not in the Android/iOS libraries). The file list's raw line
  (`rawDetails`) comes from `PackInfo.bits/compression/dngVersion`, set in `inspectForPacking` (`compressionOf`: Sony/Nikon
  maker notes, Fuji `fuji_lossless`, else LibRaw's decoder name; DNGs: `fCompression` + `fJXLDistance`). Raws: LibRaw's visible
  area (`fixLibRawGeometry`: LibRaw 0.21 frames 40 MP X-Trans, raw width 7872, 60 px off; 0.22's margins), CFA phase, per-position blacks, D65 ColorMatrix, inset crop (Fujifilm: the RAF header's own, `readFujiCrop`), EXIF (`readLibRawMetadata`) into a `dng_negative`;
  DNGs: the SDK's own parse. Formats: Small raw = `LossyCompressMosaicJXL` (non-Bayer → `ConvertToProxy` at full size),
  Micro = `ConvertToProxy(maxSize)`, lossless JPEG / `LosslessCompressJXL`. Stage 3 is built only for a rendered preview
  (jpegli, `PreviewEncoder`) or a linear output (300 MB at 50 MP). `PackHost` runs area tasks in bands on
  `options.threads` (a task started inside one stays on its thread: libjxl's runner would multiply threads past the
  web's fixed pool). `camera_lens_data.cpp`: Sony (SubIFD 0x7032/7035/7037) and Fujifilm (FujiIFD 0xF00B/F00F/F010)
  curves → WarpRectilinear (fitted at the knots, r² weighted, scaled to fill the frame: Adobe's k0 1.044 on the
  GF20-35) + FixVignetteRadial in OpcodeList2 (lossy raw data bakes it in). Adobe's BaselineSharpness/Exposure per camera
  in `kAdobeHints` (read from Adobe's DNGs; Lightroom opened ours softer without them). Checked by the owner in
  Lightroom (all formats open as raws), Apple Photos (lossless JPEG XL CFA renders black), XnView/darktable (lossy JXL
  purple: they skip the MapPolynomial). Keep LibRaw objects on the heap (`make_unique`): on the stack they overflowed
  the WASM 2 MB stack. Host harness: compile dng_pack.cpp with LibRaw + the SDK and a small `main()` (not in the repo).
  Deployed as Pages project `rawboy-packer` by release.yml (dist copy, packer.html → index.html).
- `windows/` — RawBoy Desktop for Windows (Tauri 2 shell in `windows/src-tauri`, identifier `app.rawboy.desktop`,
  plan in `docs/windows-port.md`). Embeds `web/dist` (`frontendDist`, built with `--features custom-protocol`), so
  `web/` must be built first (`npm run build`, and `npm run wasm` for the decoder). Sends COOP/COEP headers via
  `app.security.headers` and enforces a strict CSP with least-privilege capabilities. Native engine in `windows/native/`
  (`rawboy_native.dll` + `rawboy_jpeg.dll`, clang-cl x64 SSE4.2 & ARM64, `RAWBOY_MAX_THREADS=0`, exporting `rb_*` only;
  host hash harness `windows/native/harness/`), wrapped for the host by the crate `windows/crates/rawboy-native`
  (bindgen over the two headers, DLLs loaded at run time, never overwrites a file; paths into the C API are UTF-8).
  The app's page is `web/desktop.html` → `web/src/desktop/` (`install.ts` sets `DesktopPlatform` before App's stores are made; only in
  `npm run build:desktop`). `DesktopShell` adds the menu bar (`commands.ts`: menu, keys and what they do in one table; a line without
  `run` presses its keys on the page, one with a tool bar button clicks its `data-command`), files opened from outside
  (`openRequest.ts`; HTML drops never fire in the app, Tauri takes them) and the quit question. What only the app shows goes into `App` as
  `DesktopParts` (Pack tab, Help, tabs), Settings beside it; `help.ts` corrects the website's help lines by name (`OTHERWISE`): a new line that is only
  true in a browser needs one there. Pro's edits are always saved beside the photo there: `ProStore.findSidecar` (→ `BrowserStore.sidecarBeside`), which also turns carry-over off;
  `Filmstrip.ts` is the strip and what ← / → open; `ProBatchExport.ts` exports the photos picked in it, each in a `PhotoSession` of its own. Wide windows have Pro's desktop layout (`ProApp`'s `desktop`: `.desktop-bar`, `ui/pro/Inspector.tsx`); keys only the app has in Pro go in `ui/pro/desktopKeys.ts`.
  Auto has the same (`AutoApp`'s `desktop`: `.batch-page`, `InspectorSection.tsx`), and its sidecars from `AutoStore.findSidecars`. A photo of the batch opens in Pro as Auto has it (`ProStore.startingEdits`) unless Pro saved edits; Edit in Pro replaces those, and Undo brings them back. Photos are `PathFile`s, read only when asked:
  to `createImageBitmap`, object URLs and `postMessage` they are empty, so give those `inMemory(file)`. Rust: `rawboy-host` and
  `rawboy-shell` of the Viewer repository, pinned in `src-tauri/Cargo.toml` to the same release as `web/viewer-source.sh`.
  Browse there is RawBoy Viewer's TypeScript UI, not `ui/browser` (which is the website's alone): `browse.tsx` makes its `AppModel` (settings under `desktop.browse.`, hand-offs to Pro and
  Auto in-process) and `BrowsePage`; the app starts in it, and Explorer's files open there. Leaving the page closes a screen-filling viewer, frees its pictures, pauses developing and writes what is pending. `RawPictures.ts`
  decodes and develops raws for it (one at a time, orientation applied once). What Browse does or shows is changed in the Viewer's repository, then released and pinned here.
  Native engine: `src/photos.rs` (an inline plugin, `photos:default`; commands in `build.rs` too) keeps decoded photos and hands previews and
  tiles over in shared memory; `web/src/desktop/NativeDecoder.ts` answers the worker protocol with it (negative handles). WASM, started when first
  needed, does HEIC and PNG, and everything without the DLLs beside the exe or with
  `localStorage['rawboy.desktop.nativeEngine'] = 'off'`. Auto's lanes all share it (`Decoder.lanes`).
  Neural networks (WN.6): crate `windows/crates/rawboy-ai` (ONNX Runtime + DirectML, else the processor; `denoise.rs` is a port of `denoiseTiled` in `AiDenoiser.ts`: keep in
  step) → `src/ai.rs` → `web/src/desktop/NativeAi.ts`, which the engine knows as `AiHost`. DLLs: `windows/native/fetch_ai_runtime.py` (versions pinned; the crate `ort` is only
  the interface). Never link DirectML.dll: Windows would load its own old one first. CI has no graphics card: tests use WARP (feature `warp`), smoke the processor.
  Exports: `exportImage` writes through an `ImageWriter` (`engine/export/ImageFile.ts`): `blobImage` (website) or, where `Platform.newImage` is set, `desktop/NativeImages.ts` →
  `src/exports.rs` (same `photos` plugin): rows as raw IPC bodies, a `.rawboy-….tmp` file in the folder, `keep_file` gives it the first free name. `TiffWriter.ts` and the crate's
  `tiff.rs` have to write the same bytes (one picture and hash in both tests). `Exporter` develops one photo at a time (`developing`), Auto's Export all runs `lanes` photos.
  `desktop/NativePacker.ts` is the Packer's `PackerEngine` there (shown by `PackTab.tsx`), inside `PlacedPacker.ts`, which decides folders, sidecars and the Recycle Bin. `PackerStore`'s `asApp` is the app's queue; what only its list has goes through `PackerHost`. `rawboyCompareDecoders(path)` in the
  app's console compares it with WASM (bit by bit; healing and blemishes within the last bit of `log`/`exp`), `rawboyCompareExports(path, folder)` and `rawboyComparePacked(path, folder)` the written files, as `windows/tools/smoke.mjs` does in CI.
  Users' page: `docs/windows.md` (keep it in step). Rust crates' licences come from `windows/tools/rust-notices.mjs` in the installer's build, not from `licenses/`.
  Installers: `windows-installer.yml` (called by every release, and by hand for a branch through `windows-test-installer.yml`; `docs/windows-release.md`). What Windows knows
  about the app is in `src-tauri/installer/hooks.nsh`, whose types a test compares with `PHOTO_ACCEPT`; not `fileAssociations`, which
  makes the app the default. `Updates.tsx` offers new versions; the updater plugin is only there when the build has its key.
  CI jobs: `Desktop (Windows) build & tests` (`windows`) and `Desktop (Windows) native DLLs` (`windows-native`, `windows-native.yml`, which the release calls too) in `.github/workflows/ci.yml`, both gated by `pr-check`.
  Lost WebGL contexts (driver reset, a frame that takes seconds; `Browser.crashGpuProcess` over CDP does it on purpose): a dead context answers
  `checkFramebufferStatus` with 0x8CDD, for a while before `isContextLost()` is true. Draw off screen only through `withDeveloper` /
  `withDeveloperWhenBack` (`ThumbnailRenderer.ts`), which make a new one; `DevelopRenderer.start()` makes everything of the canvas's again. Right after a
  second loss there is no new context for a second, and none at all without `--disable-domain-blocking-for-3d-apis` (`tauri.conf.json`); after the third
  Chrome gives up until the app restarts. The shell (`onGraphicsStopped`) tells the page WebView2's reason and exit code, `desktop/graphics.ts` the user.
  Crash reports, the page loaded again after a crash, staying awake while `setProgress` has a fraction, and `onLowMemory` are the Viewer's `rawboy-shell` too. Native
  work on a photo starts with `photos::note` (the last steps are all that is left of a crash in a DLL); `engine/util/lowMemory.ts` rests Auto's extra lanes.
  Workers in WebView2: a worker inside a worker never gets its script from `tauri.localhost` and hangs without an error, so
  the WASM engine's threads start from a blob (`web/src/worker/loadEngine.ts`) and ONNX Runtime uses `onnxThreads()`. A
  missing file is answered with the start page and status 200: check with `assetExists` (both in `engine/util/windowsApp.ts`).
- **The user's own keys** (2027-01-02; Pro everywhere, Video on the Mac): the key handlers know only the keys from the start; a layer before them turns the user's into those.
  `web/src/hotkeys/` (`commands.ts` list, `KeyMap.ts` rules, `Hotkeys.ts` the window's first key listener) and `ios/Desktop/Hotkeys/` (the same in Swift;
  `KeyboardShortcuts.dispatch`, and `perform` for what only the menu does). A new shortcut: the handler as before **and** a line in both lists (else it can't be changed);
  without a default key: web `button` (the `data-command` to click) or `setActions`, Mac a case in `perform`. Show keys with `hotkeys.hint('id')` / `hotkey("id")`, never written out
  (`hotkeys.test.ts` checks the ids and that both lists agree). Ids are saved (`rawboy.hotkeys`, UserDefaults `hotkeys`, only differences) and are meant for scripts later: never rename or reuse one;
  unknown ids in a saved map are kept.
- `.raw/` (git-ignored) — test files: `retouch.RAF` (GFX 50R portrait, orientation 8 after decode), `DSCF3079.RAF`
  (same body, ISO 6400, ~7 stops under: hot/warm pixels),
  `P4270088-compressed.dng` (Olympus, DNG 1.7 JPEG XL, Linear Raw), `IMG_4239/4259/4260.DNG` (iPhone 17 Pro Max
  ProRAW: Linear Raw, 10-bit lossless JPEG tiles, BaselineExposure up to +4.9 EV, WB in AnalogBalance).

## Build

- `./gradlew :app-pro:assembleDebug` / `:app-auto:assembleDebug` / `:app-camera:assembleDebug`
  (`install…` likewise). Gradle daemon is pinned to JDK 21
  (`gradle/gradle-daemon-jvm.properties`): Gradle 8.11 can't run on Android Studio's bundled Java 25.
- NDK 27.2, CMake 3.22.1 (avoid CMake ≥3.24-only options such as `DOWNLOAD_EXTRACT_TIMESTAMP`).
- ABIs come from `rawboy.abis` (`gradle.properties`, read by the engine and all apps): arm64-v8a + x86_64 locally;
  the release workflow passes `-Prawboy.abis=arm64-v8a`. It runs on main (a release only dispatches it) so its
  ccache/Gradle/Emscripten caches carry over between releases.
- `-Prawboy.debugIdSuffix=.dev` (optional, off by default; `app-camera/build.gradle.kts`) gives Camera's debug build its
  own package (`app.rawboy.camera.dev`, own data and calibration) so it installs next to the Play version.
- Native libs must stay 16 KB page-aligned (`-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON`). Check with
  `llvm-readelf -lW librawboy.so` (LOAD align 0x4000).
- Release: signing from `keystore.properties` (git-ignored). R8 + resource shrinking; keep rules for
  MediaPipe, protobuf and Flogger are required (`engine/consumer-rules.pro`, applied to both apps). **Test release builds on the
  emulator** (sign a copy with the debug key) — R8 has broken things that debug builds didn't show.
- CI (`.github/workflows/ci.yml`, one required check `pr-check`): jobs run by path (`changes`); C++ changes also get an
  NDK build of `:engine` and of RawBoy Video's `librawboyvideo.so` (+ `tools/rbraw/run_tests.sh`) with the 16 KB alignment check (`android-native`) and the WASM lite build (`wasm`), workflow
  changes get actionlint. Actions are pinned to commit SHAs (Dependabot updates them): pin new ones the same way. CI
  gets the DNG SDK only through `tools/ci/fetch-dng-sdk.sh` (SHA-256 checked; the `DNG_SDK_URL` repo variable names
  a mirror tried before Adobe).
  On main only the quick jobs run; the Mac, Windows and C++ ones only when a cache of theirs has to be made anew (pull requests take caches from main).
  Caches: 10 GB for the whole repository, so the Windows job's crates (gigabytes) are saved on main only and the installers' not at all.
  A release builds an APK, RawBoy Desktop's DMG or its Windows installers only when something they are made from changed, else it attaches the last ones under
  their old names (`apk-changes`, `desktop-changes` in `release.yml`). Those jobs list what is left out: when a build starts to read a folder from that list, take it off.
  `rerun-lost-jobs.yml` starts jobs of `CI` and `Release RawBoy` again that GitHub had no runner for (cancelled without a step): twice at once, then after 30, 60 and 120 minutes.
  GitHub tells it only of `CI`: `Release RawBoy` is started with GitHub's token, so its last job (`lost`) dispatches it.
- Incremental builds that finish in 1–4 s may not have recompiled; when in doubt use `--rerun-tasks`
  or check the APK (sizes, `strings` on the .so).

## Testing approach (what has worked)

- **Emulator:** `Medium_Phone_API_37.0` (arm64). It renders GLES in software, so frames are slow:
  wait 5–15 s after an input before screenshots, and expect `uiautomator dump` readouts to lag a step.
- **adb input:** `input tap` sends a zero-length press that Compose sliders sometimes ignore. Use
  `input swipe x y x y 80` for taps; double tap = two 60 ms swipes 0.2 s apart. Don't start swipes at
  the screen's left edge (back gesture).
- **Opening files:** push to `/sdcard/Pictures`, broadcast `MEDIA_SCANNER_SCAN_FILE`, look up the `_id`
  in `content://media/external/images/media`, then
  `am start -W -a VIEW -d content://media/external/images/media/<id> -t <mime> --grant-read-uri-permission -n app.rawboy/.MainActivity`.
  After reinstalling, `am force-stop` first or the intent races the restart. The emulator may restore an
  old snapshot, so uninstall + reinstall before testing a new build.
- **Measure, don't eyeball:** crop screenshots with Python/PIL and compare means, channel spreads,
  diffs between states. Exports: check tile-edge steps against nearby JPEG 8×8 block edges for seams.
- **Native code on the Mac:** compile LibRaw + the decoders with host clang and a small `main()` to
  test decoding/healing quickly (a scratch harness was used; it isn't in the repo).
- **Shaders:** validate with the NDK's `glslc` by swapping `#version 300 es` → `310 es`. Note glslc
  uses 32-bit ints regardless, so it can't catch mediump problems.
- No device is connected by default; the owner tests on the phone.
- **Camera on the emulator:** the emulated back camera has RAW but no `CONTROL_POST_RAW_SENSITIVITY_BOOST`, so
  `DngCreator` throws ("Missing metadata fields for tag BaselineExposure"). The front camera (logical, physical
  lenses 4 and 5) has it: for an end-to-end emulator test, including lens switching, temporarily select
  `LENS_FACING_FRONT` in `CameraController.lenses()`. The emulator is
  slow (first live analysis ~5 s, a shot ~15 s); on the phone it's much faster.
- **jpegli on the Mac:** compile the fetched sources (`engine/.cxx/.../_deps/jpegli-src`, `jpegli_hwy-src`,
  `jpegli_include`) with host clang and a small `main()`; check 4:4:4 with PIL `JpegImagePlugin.get_sampling` (0).

## Web build (what has worked)

- `cd web && npm run wasm && npm run dev`. Always run Vite through the npm scripts or `web/node_modules/.bin/vite`:
  a bare `npx vite` from another cwd fetched a different Vite and served the parent folder.
- Browser tests: `playwright-core` driving the installed Chrome headless (`channel: 'chrome'`), kept outside the repo;
  open files through the file chooser, then measure screenshots/exports with PIL as on Android. Exports were checked
  for size, 4:4:4 (`get_sampling` 0), preview-vs-export means (±0.2 levels) and tile seams (16-bit TIFF, edge rows vs
  neighbours).
- Traps: Vite indexes `public/` when the dev server starts, so generated assets (models, MediaPipe WASM, coi script)
  are copied in the plugin's `config()` hook, not `buildStart()`. MediaPipe's WASM and models must be same-origin
  (COEP). Homebrew's CMake 4 refuses libjxl's bundled deps without `-DCMAKE_POLICY_VERSION_MINIMUM=3.5`. The pthread
  pool is fixed at 8 (`parallelRows`' maximum) with `PTHREAD_POOL_SIZE_STRICT=2`: a worker blocked in C++ can't grow
  the pool, so more threads would deadlock. `getExceptionMessage` needs `-sEXPORT_EXCEPTION_HANDLING_HELPERS`. The
  DNG SDK needs `qWeb=1 qDNGLittleEndian=1` (its endian detection doesn't know wasm32). LibRaw is built without
  OpenMP for the web (no `_OPENMP` anywhere, so its headers agree). Without OpenMP, LibRaw runs everything on one
  thread, so `libraw_parallel.cpp` (`RawBoyLibRaw`, web and iOS) shares its slow steps out over threads, only through
  LibRaw's own extension points (LibRaw stays unmodified): Bayer AHD (`interpolate_bayer_cb` → its tile steps, declared
  only under `LIBRAW_LIBRARY_BUILD`, which that one file defines; tiles read only each pixel's own CFA colour, so their
  order doesn't matter; neighbouring tiles run in different rounds), X-Trans (`interpolate_xtrans_cb` → `xtrans_interpolate` on overlapping bands,
  `parallelXTrans`), Fuji compressed strips (virtual `fuji_decode_loop`, one LibRaw instance per thread because its
  allocator bookkeeping isn't thread safe without OpenMP) and CR3 planes (`crxLoadDecodeLoop`); both read through
  `LockedBufferStream` (LibRaw's buffer stream has no-op `lock()`). On all platforms: `scale_colors_loop` in row bands,
  `convert_to_rgb_loop` skipped for camera RGB (only a histogram for auto brightness), and `decodeWithLibRaw` reads
  `imgdata.image` in place instead of `dcraw_make_mem_image`'s 16-bit copy. Output is bit-identical to LibRaw's
  single-thread decode (check full and draft decodes when changing any of it). GFX 50R warm, 4-core x86 Node: full
  decode 9.2 → 3.1 s, draft 4.6 → 1.9 s; TSan clean on a host build. Fresh WASM memory is slow to touch the first time in the cloud VM (~5 µs a
  page, a first decode 11 s), not on desktops. LibRaw needs `LIBRAW_OWN_SWAB` on the web: it
  byte-swaps big-endian data in place (`swab(p, p, n)`), which musl's `swab` corrupts (iPhone ProRAW is `MM`: garbage
  LinearizationTable, white posterised image). macOS libc and bionic happen to cope. When web and native decodes
  differ, compile a harness with `em++` (same flags, `-sNODERAWFS=1`) and run it in Node next to the clang one.
- Google Drive (`src/drive/`, `drive.html`, docs/google-drive.md): Google's Picker iframes don't load under COEP
  `require-corp`, and COOP `same-origin` cuts `window.opener`, so sign-in and the Picker run in `drive.html`, served
  **without** the isolation headers (vite.config.ts' `isolationHeaders`, `_headers` with `! Name`, nginx), and talk to
  the app over a `BroadcastChannel`. A blocked pop-up can't be seen through COOP, so the app waits for the window's
  `hello`. Downloads and uploads are plain CORS `fetch` from the app page. Scope `drive.file` only; the Picker needs
  `setAppId` (the project number) for picked files to be readable. Tested with Playwright routes faking
  accounts.google.com, apis.google.com/js/api.js and googleapis.com.
- Web EXIF: `DecodedImage::metadata` (filled by both decoders, unused on Android) → `ExifWriter.ts`. LibRaw quirks:
  for Canon `other.artist` is the makernote owner name (left out); ApertureValue 0 becomes f/1.0 (dropped when the
  focal length is unknown too); no exposure compensation, OffsetTime or original make/model strings. Checked with
  `exiftool` source vs export on the `.raw/` files.
- Web on Chrome Android (Pixel 9 Pro, Mali-G715 via ANGLE): `IMPLEMENTATION_COLOR_READ_TYPE` says UNSIGNED_SHORT for
  the RGBA16UI target, but that `readPixels` fails with INVALID_OPERATION ("not handled by RGBA16 readPixels
  workaround"), and on Chrome 155 that error **loses the WebGL context** (photo blinks black, then "WebGL2 is not
  available"): `OffscreenDeveloper` reads back UNSIGNED_INT only, never tries UNSIGNED_SHORT. Debug the phone's Chrome over adb:
  `adb forward tcp:9333 localabstract:chrome_devtools_remote`, then playwright-core `connectOverCDP`.

## iOS build (in progress; see ios/)

- Native Swift port: `ios/project.yml` (XcodeGen; `RawBoy.xcodeproj` is generated, git-ignored). Targets `RawBoyEngine`
  (framework), `RawBoyAuto`, `RawBoyPro`, `RawBoyCamera` (apps), `RawBoyEngineTests`. `ios/Engine/app/rawboy/` is a file-for-file
  Swift port of the Kotlin engine (same names, `gl/` → `metal/`): a 4th copy to keep in step with Kotlin and TS.
- Steps: `ios/native/build.sh` (C++ → `RawBoyNative.xcframework` + `RawBoyJpeg.xcframework`, engine sources in place,
  C APIs `rawboy_native.h` / `rawboy_jpeg.h`, including multi-frame `rb_burst_*` / `rb_long_exposure_*` and CFA clone
  `rb_dng_extract_stage1` / `rb_dng_write_merged_cfa`), then `cd ios && xcodegen`, then
  `xcodebuild test -scheme RawBoyEngineTests -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max'`.
  `xcode-select` points at the Command Line Tools here: export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Shaders: `ios/shaders/gen.sh` assembles the fragment shader as `Shaders.kt` does, glslang `-V -R` (relaxed rules pack the
  loose uniforms into one block) → spirv-cross `--msl --msl-decoration-binding` → `ios/build/generated/*.metal` plus
  `DevelopLayout.swift` (std140 offsets from the reflection; `UniformBlock` writes uniforms by name). Runs before every
  engine build. The reflection's `block_size` is the std140 size, but SPIRV-Cross pads the MSL struct to 16 bytes:
  gen.sh rounds up, or Metal API validation (on when run from Xcode, off in xctest) aborts every draw with
  "has space for 1384 bytes, but argument has a length(1392)". Test with `SIMCTL_CHILD_MTL_DEBUG_LAYER=1`.
  Metal render targets have row 0 at the top: export draws with `flipY` on (Android: off); on-screen both on.
  The viewfinder and video draw with smaller versions of `developFragment` (`metal/LiveShader.swift`, Android's `LiveShader.kt`): function constants
  that gen.sh's table puts in, all on by default (= the whole shader). A new effect stays in every version until it has a line in that table **and** a
  reason in `LiveShader.needsWhole` (or a switch of its own); a line alone silently drops it. `LivePipelines` makes them off the drawing threads and draws the whole
  shader meanwhile. `metal/HalationPrepass.swift` ports `HalationPrepass.kt`; the bloom tail is made only for bloom. `LiveShaderTests` (runs on the Mac) compares the pictures.
- **Film on iOS** (Camera's Film mode, Auto's Film mode): Film textures are reflected by name (`uFilmLut`/`uPrintLut` in `DevelopTextures`),
  uniforms by `bindFilm` (`UniformBlock.vec3`). Film formation tests: `EngineTests/FilmFormationTests`.
  Build for a named simulator (`platform=iOS Simulator,name=…`): `generic/platform=iOS Simulator` also links x86_64,
  which the arm64-only native frameworks can't. A free Personal Team
  allows 3 sideloaded apps per device: Pro, Auto and Camera fit.
- Two frameworks, as Android's two .so: jpegli and libjxl (DNG SDK) bundle different Highway versions. Each exports only
  `_rb_*` (`-exported_symbol`). LibRaw without OpenMP (Apple clang), so decodes are slower than on Android.
- Verified on the Simulator: decodes of every `.raw/` file identical to `web/scripts/decode-check.mjs`; a defaults export
  of IMG_0805.CR2 matches the web export (mean diff 0, 99.99% of pixels within 0.004 levels); no tile seams; EXIF via
  `ExifWriter.swift` (port of `ExifWriter.ts`: ImageIO's lossless metadata copy moved tags to XMP and truncated rationals).
- Simulator testing: the Simulator reads the Mac's files, so tests use `.raw/` directly and write to `ios/build/test-output`.
  Debug apps import `RAWBOY_IMPORT` paths at launch: `SIMCTL_CHILD_RAWBOY_IMPORT=a.CR2:b.DNG xcrun simctl launch …`.
  Imports are copied into Application Support/Imports (iOS lends picked files only briefly). Exports go to Photos albums.
- UI on the phone: `Color.accentColor` follows the asset catalogue's AccentColor (set per app), not `.tint`. Her phone has
  Accessibility › Button Shapes on (capsules behind and underlines under plain buttons; the Simulator doesn't): Pro's
  top bar uses its own `BarButtonStyle`, or the capsules push the row off both edges. Screenshot the phone with
  `xcrun devicectl device capture screenshot --device … --destination x.png`.
- Pro (`ios/Pro`): mask touches are a UIKit view (`MaskTouchView`) that claims only handle hits in Move mode, so other
  touches fall through to the SwiftUI preview gestures. User LUTs: Documents/LUTs (Files app).
- Skin: MediaPipe Tasks for iOS 0.10.33 without CocoaPods: `ios/mediapipe/fetch.sh` downloads the pods' tarballs and
  rebuilds their xcframeworks (the shipped Info.plist claims a `.a` + Headers but holds `.framework`s). Static, linked
  into RawBoyEngine with `-ObjC` (else "-[NSString cppString]: unrecognized selector") and `-force_load` of the
  Common graph library, as the podspec does. Same models as Android (`engine/src/main/assets/models`).
- Camera (`ios/Camera`, tested on an iPhone 17 Pro Max, iOS 26): AVFoundation, one physical lens at a time (Bayer RAW
  isn't offered on the virtual multi-camera devices). Default raw is **ProRAW at 12 MP** (`RawFormat.proRaw`): far less
  grain than a single Bayer frame in low light (ISO 2500-8000 on UW/T); Bayer stays a setting. Shots save in ~3-4 s.
- Camera viewfinder: frames are BGRA sRGB (`activeColorSpace = .sRGB`, video HDR off); the connection stays at angle 0,
  unmirrored (AVFoundation ignored the selfie connection's rotation after a switch). `linearizeFragment` rotates and
  mirrors, adapting to the buffer: back lenses deliver landscape buffers (one clockwise quarter turn), the front camera
  delivers **portrait** ones (no turn, mirror only). Held sideways, photos come out landscape and upright (back and front checked); the
  debug viewfinder PNG stays in screen orientation, so it looks turned. Then the sRGB curve + primaries × `previewScale` (per lens key, "P"
  prefix for ProRAW, "F" for front; learned per shot, flash shots skipped). In dim light ProRAW's raw is ~8x brighter
  than the video frame (scales 3-6 vs 0.35 default), so the viewfinder only matches after a lens's first shot.
  The video frames are rendered by Apple (more saturated, highlights squeezed into the last ~1.5 stops): pass 1
  undoes it towards the raw with a measured luminance curve (`kCameraCurve` in Helpers.metal, `Frame.toneCurve`) and
  chroma power 0.58 (`Frame.saturation`), fitted on the debug pairs (viewfinder copy at the shutter vs
  `DeviceDngTests`' `.f32` raw copy). A plain 0.8 contrast slope fitted the mid-tones but left whites 0.7 stops grey.
  Backlight: iOS lifts the video's dark areas locally (can't be undone globally), and the owner preferred that, so
  both Camera ports raise shots' shadows with the scene range (`backlightShadows`: (p98 - p5 - 5) × 37.5, max 80,
  fading out ISO 800-3200; 75 matched the viewfinder on a room-against-window shot). Shots only, not the viewfinder.
  **Open: iPhone photos don't match the Pixel's looks** (owner: "need to find a way to match looks"). Tried and
  rejected: flat +15 contrast/saturation (iOS only). Tried, not adopted (2026-10-13): ProRAW's ProfileGainTableMap
  (DNG 1.6; Apple's: 12x16 grid x 257 gains, weights ~0.07R+0.25G+0.03B+0.35max over linear ProPhoto after
  BaselineExposure; maths in the DNG SDK's RefBaselineProfileGainTableMap). It is mostly one global tone compression
  (gain ~12x deep shadows, ~2x at grey, 0.7x top; output tops out at 0.7) with only +-20% local variation. Applied in
  the decoder before AgX it flattened everything and pinned auto exposure at -2 (double tone mapping); its local
  part alone (each cell over the median cell) only added slight local contrast. The DNGs also carry a
  ProfileToneCurve and SemanticName mattes (unused). Next: the same 3-4 scenes (backlit, indoor, a face) on the Pixel
  and the iPhone, same look, then measure where the developed outputs differ (contrast, colour, saturation,
  shadows) and correct that on iOS. Phone DNGs: `ios/build/device-debug-new`; renders `ios/build/test-output/pgtm-compare-*.jpg`.
  Grain: ProRAW ×3 (no sensor noise left after the merge; the look's grain alone was < 1 level std).
  `startRunning` only after `commitConfiguration` (else an exception). As-shot white from `deviceWhiteBalanceGains` →
  `chromaticityValues`. None of the Pixel workarounds (YUV matrix, tone curve, EXTRA_BLACK, manual flash) is ported;
  the camera's own flash exposure works on the iPhone.
- Camera on iPhones nobody here has (2026-11-29): `Camera/report/TuningData.swift` (Settings › Tuning › Collect tuning
  data, port of Android's: `<n>-vf/-raw.f16` copies for `tools/camera_fit/fit.py`, plus `<n>-crop.f16` (256 px full-res
  middle, for noise; testers take 2 dark + 2 grey frames) and `<n>-shot.txt` (noise, denoise, timings); `log.txt` from
  `OSLogStore(scope: .currentProcessIdentifier)`, so tuning log lines need `privacy: .public` on strings; zipped by
  `NSFileCoordinator` `.forUploading`) + `report/DeviceReport.swift` (model identifier, formats' ISO/shutter ranges,
  `CameraController.outputReport`). `metal/ViewfinderQuality.swift` (engine, pure): GPU time per frame from the command
  buffer → colour denoise off, then `contentScaleFactor` 75% / 50% (iPhone 11-class GPUs); photos untouched.
  `Camera/capture/NoiseSelfTuning.swift`: Bayer RAW on models outside `tunedModels` (iPhone18,2) learns the noise ISO
  scale per lens (`camera.noiseScales`) from `measureNoise` via the inverted ISO table; ProRAW keeps 4 / 8. Models fitted
  from a zip start from `NoiseSelfTuning.fitted` (`fit.py --noise` prints the per-lens numbers; the iPhone's zip has one
  folder inside, which fit.py finds). First phone (2026-11-29): iPhone12,3 = **iPhone 11 Pro** (the zip's name says
  "iPhone12", the identifier, not the iPhone 12): W 16, T 24; its ultra-wide and selfie cameras have no RAW (`CameraController.lensesWithoutRaw`,
  learned on the phone, then left out of the lens list; a selfie camera without RAW hides the flip button and falls back to the back W). What its zip showed: the governor stepped down during each shot's
  develop (the photo shares the GPU; `ViewfinderRenderer.holdQuality` while `pending > 0` now) and never came back (only
  the screen pass scales: it is timed in its own command buffer, `ViewfinderQuality.frame(scalableMs:)`); `appendLog`'s
  OSLogStore read took 10-20 s and held the lock `claim()` needs, so a shutter press froze the viewfinder (own queue and
  lock now); the viewfinder's own log lines were `<private>`. Not changed: its viewfinder's highlights 2+ EV over the key
  read 30-50% darker than the raw's and blue under warm light 14-28% low (`fit.py`); 10 shots of two scenes weren't
  enough to refit `kCameraCurve`, which the iPhone 17 Pro Max shares.
- Camera QR codes (`CameraSettings.scanQr`, on by default): Android `ViewfinderRenderer.onLuma` (set only while on) draws a
  ≤1280 px grey copy (`LumaProgram`: y/(y+0.06) of raw units, 4 pixels per RGBA8 texel, textureLod at the copy's
  scale) and reads it back asynchronously like the base, every 300 ms → `qr/QrReader` (ZXing core, TRY_HARDER: needed
  under ~3 px/module) on a background-priority thread → `QrTracker` (1.5 s hold, ✕ until out of view) →
  `QrPayload` → the chip; `CameraActivity.openQr` acts (behind `whenUnlocked`; Wi-Fi via `ACTION_WIFI_ADD_NETWORKS`).
  iOS: `.qr` on the existing `AVCaptureMetadataOutput` (`setScanQr`), `capture/QrPayload.swift` (port, keep in step);
  the viewfinder base ticks the tracker, since the detector reports only codes it sees. JVM tests:
  `app-camera/src/test` (QR decoding from synthetic grey frames, payload parsing).
- Camera hardware shutter: volume up/down and the Camera Control click take a photo (`HardwareShutter`,
  `onCameraCaptureEvent`, iOS 18+), as Android's volume keys. Launching RawBoy Camera from Camera Control would need a
  LockedCameraCapture extension (not done).
- iPhone DNG traps (shared C++, so Android/web too): OpcodeList3 GainMaps for a 3-plane (demosaiced/ProRAW or
  rearranged) image apply per plane (`GainMap::list`, `MapPlane`), not to red only (tele had red edges). The selfie
  camera's portrait **CFA** DNG is mis-assembled by LibRaw (shifted bands, red cast): `decoder_libraw.cpp` hands
  portrait Apple CFA DNGs to the DNG SDK. `DeviceDngTests` decodes phone DNGs from `ios/build/device-debug`.
- On the phone: `native/build.sh` re-signs each framework binary with identifier `app.rawboy.native.<name>` (the linker's
  ad-hoc "<name>-<hash>" fails install: MismatchedBundleIDSigningIdentifier). Logs: `xcrun devicectl device process
  launch --console --environment-variables '{"OS_ACTIVITY_DT_MODE": "enable"}' app.rawboy.camera` (log at `.notice`;
  debug lines don't show). Debug builds keep each shot's JPEG, viewfinder PNG and DNG in Documents/debug
  (`DebugSnapshots`): `xcrun devicectl device copy from --domain-type appDataContainer --domain-identifier
  app.rawboy.camera --source Documents/debug --destination …`. Icons: `node tools/icons/gen.mjs` from the logos in
  `branding/` (also Android's adaptive icons and the web's). Signing: owner's free Personal Team (apps expire after 7 days: rebuild and reinstall).

## Coordinate spaces and pipeline

- Decoded image: full-res, **display orientation**, linear Rec.2020 D65, as-shot WB, ~1.0 = sensor clip (exactly:
  `DecodedImage::clipLevel`, the neutral value blown highlights are blended to; it includes BaselineExposure and, for
  LibRaw, its normalisation to the largest multiplier, e.g. 0.71 for an infrared NEX-3 DNG, 1.27 for its JXL copy).
- **Blown highlights and white balance:** both decoders blend clipped pixels to neutral at the as-shot white
  (`blendClipped`, dcraw's blend within 10% of a channel's real clip; LibRaw runs with `highlight = 1`).
  dcraw's own blend (`highlight = 2`) and the old per-channel clip at the DNG SDK's camera white acted wherever a
  white balanced channel passed the *lowest* clip: with infrared multipliers (blue x3.7) that desaturated or cut
  light ~2 stops below clipping. Saturated coloured light (e.g. red gels, stage lighting) has only one or two channels
  near clip while the others are dark; blending to neutral is gated on `rMin = min(c) / lowest` (smoothstep 0.5..0.8),
  so red light keeps its colour while white highlights where one channel clipped first (near-white highlights where green
  clips at `lowest`) blend to neutral without magenta casts. The shader's re-balance (`uWhiteBalance`, layer WB) would
  tint neutral highlights with the opposite of the change (yellow-green when an IR photo is neutralised), so `balanceWhite`
  divides that tint back out as all channels near `uClipLevel` (as-shot `DevelopParams.clipLevel`, like `displaySource`
  never an edit; 0 = off, e.g. the viewfinder). Test file: `.raw/DSC00140*.dng` (IR NEX-3, filament).
  `sensorWidth/Height` + TIFF `orientation` map back to sensor space for DNG opcodes.
- Shader per output pixel: `outPx` (cropped, rotated/straightened output) → `uOutToImage` → lens pre (auto-scale,
  manual distortion) → sensor space → DNG warp (per plane for lateral CA) → back to image space → sample.
- Spatial effects use neighbourhoods, so export tiles and the 100% view fetch a source region from
  `LensTransform.sourceBounds(out, ShaderParams.spatialMargin)`. Anything that widens a filter must
  widen `spatialMargin`.
- Large-radius effects (high-pass contrast, bloom, skin mask) sample small **whole-image textures**
  (512/64 px) so preview, 100% and export match without seams. Bloom's 64 px tail is scattered once when it is made
  (`gl/BloomTail.kt/.ts/.swift`; the viewfinders' `TAIL_SCATTER` / `tailScatterFragment` pass, same kernel) and
  sampled once per pixel as a cubic B-spline (`bloomTailBand`): summing its taps per pixel from the bilinear copy
  showed the coarse texels as bands and squares. Bloom scatters highlights only: `bloomKnee` (smoothstep 0.36..1.44
  on the brightest channel x `uExposure`) weighs every core/halo tap and what `bloom()` takes from the pixel. The
  knee follows exposure, so the tail is scattered for 6 exposures (2^0..2^5), stacked as bands in one texture, and
  the shader blends the two either side of `uExposure`. The boosted halo copy itself is unchanged (Film's halation knees
  its taps the same way); keep the knee's constants in step in all those places.
- Texture units: 0 image, 1 LUT (3D), 2 lens shading, 3 base (512), 4 bloom halo, 5 bloom tail, 6 skin mask, 7 brush atlas,
  8 film LUT, 9 print LUT (film looks: Camera's and Auto's Film modes, all platforms), 10–11 the wavelet denoise
  passes, 12 the lens blur result (`uBokeh`; its passes borrow 12 while they run and `bind` puts the result back), 13 the portrait depth map (`uDepthMap`, Camera DNG trailer), 14 flare, 15 effects. All 16 are used.
- Pinch and wheel zoom (`PhotoSession.zoomBy`, all platforms): the web's mouse wheel on desktop
  and its two-finger pinch (`Preview`'s `onZoomBy`, pointer events; `MaskOverlay` lets a second finger through),
  Android's pinch (`view/PanAndPinch.kt`: `rememberPanAndPinch` in the preview's gesture layer between the tap
  detector and the mask gestures, which pinch themselves while painting), iOS's `MagnifyGesture` in the Pro and Auto
  preview gestures (zooms around where the pinch started; the drag doesn't pan meanwhile) and `MaskTouchView`'s
  two-finger pan, which pinches too (`MaskActions.onZoom`). `zoomScale` (device px per full-res px;
  1 = 100%, double tap's scale) goes through `ZoomMath`'s `scale` parameters (fractional view rects when ≠ 1; Kotlin:
  `viewRectF`, `SampleGeometry.outputF`; `DevelopRenderer.zoom` sets centre and scale together; Swift: `zoomCenter` and
  `zoomScale`, main thread only). Up to `ZoomMath.previewSuffices` the zoomed view draws from the preview texture
  (also while a tile for a new region or scale loads); above it from a full-res tile (linear filtering below 100%).
- Lens blur (mask layers' `lensBlur`, Android, web and RawBoy Desktop/iOS Metal; `gl/BokehTexture.kt/.ts`, `metal/BokehTexture.swift`): bloom-style, a small whole-image
  texture, so preview, 100% and export match with no `spatialMargin`. From a highlight-boosted 1536 px copy
  (`ShaderParams.bokehSource`, made by `PhotoSession` the first time a layer blurs), two GPU passes re-run only when the
  masks or source change: `shaders/bokeh_prep.glsl` (appended after develop.glsl in place of main_body, so it uses the
  same `layerMask`; writes rgb premultiplied by the fade-in and the radius) and `bokeh_gather.frag` (exact disc gather,
  a sample's radius capped by the centre's, so the sharp subject never smears). The texture is sized so the largest
  radius is `BOKEH_RADIUS` (16) texels; main_body mixes it in by the radius at each pixel. Off without
  EXT_color_buffer_float. Metal (2026-11-15): `gen.sh` also builds `bokeh_prep.glsl` into `bokeh_prep.metal` (own uniform block and textures: `DevelopLayout.bokehUniforms`/`bokehTextures`), the gather is hand-written in `Helpers.metal` (`bokehGatherFragment`), `BokehTexture.swift` runs both passes synchronously into `DevelopTextures.bokeh` (`uBokeh`), `LayerUniforms.blur` = `uLayerBlur`, `ShaderParams.bokehSource` made by `PhotoSession.ensureBokehSource` (also awaited by export; reset on a new photo and after healing). Slider in the Masks panel; `BokehTests`.
- Mask layers (`develop/Masks.ts`, web only so far): `DevelopParams.masks`, positions in fractions of the decoded image,
  evaluated in the shader at `srcG` (the sampled image pixel), so they stay on the content through crop/lens. Analytic
  gradients only (no texture, no neighbourhood, so no `spatialMargin`); packed by `ShaderParams.packLayers` into
  `MAX_LAYERS` (4) uniform arrays. Layer adjustments blend the *parameters* (EV, contrast slope, shadows/highlights,
  saturation, clarity amount, a WB matrix) by the mask weight in `develop()`. Every mask uniform is "off" at 0
  (`uMaskView` = layer + 1), so Android, which doesn't bind them yet, renders as before. `LensTransform.output` (Newton
  inverse of `source`) draws the handles. Masks don't carry over to the next photo; presets have a `masks` group.
- Stripe masks (`MaskShape` `stripe`, Android, iOS, web): a light leak streak's band as a mask, with a
  radial's fields plus bend and taper (leaks' `bendCurvature`/`taperWidth`). `uMaskShape.x` = 3, the extra form in
  `uMaskForm` (bend 1/px, taper, end feather in half lengths); the ends fade over the same pixels as the sides. The
  overlays draw, hit and drag a stripe as a radial shape with a streak `LeakForm` (`formOf` on web, `asRadial` on
  Android), whose inner (dashed) outline also pulls the ends in; the bend square sets `bend` on the shape itself.
- Masks on Android mirror the web files: `develop/Masks.kt`, `develop/BrushRaster.kt` (sync on the UI thread,
  `@Synchronized` upload from the GL/export threads), `ShaderParams.packLayers`, `BrushTexture` (unit 7) in
  `DevelopRenderer` and `OffscreenDeveloper` (the viewfinder needs none), `LensTransform.output`, `ZoomMath.zoomedRect`.
  UI: `app-pro/.../ui/MasksPanel.kt`, `MaskOverlay.kt` (drawing + `rememberMaskGestures`, applied **last** on the
  preview's gesture layer: Compose siblings don't share touches, so the mask gestures live on that layer and consume
  only handles/strokes). `EditorTopBar.kt` holds the top bar and `EditorMode`.
- Light leaks (Pro, Android, iOS, web; `develop/LightLeaks.kt/.ts/.swift`, `shaders/light_leak.glsl`): `DevelopParams.leaks`, up to
  `MAX_LEAKS` (4) per photo, in image fractions. Built like the owner's Photoshop action (`light leak.atn`: white
  ellipse, Gaussian blur 78 px, outer glows (255, 156, 0) then (255, 5, 5) at 58%, layer in Screen) and Affinity macro
  (same idea, HSL hues ~34° / ~30° / ~358°): a white core blurred over the softness, an inner glow in the chosen hue and
  an outer one 37° redder reaching twice as far, all **screen** blended, no cover term: the white core alone covers at
  100. Kinds: glow (ellipse), streak (|q.y|, fades over 0.6 rx past its ends), triangle (exact SDF outside, scaled by
  the inradius inside; a max-of-half-planes metric spiked the glow past the corners). Bend (v −= k u², k = bend/100/rx),
  taper (width × 1 + taper·q.x) and warp apply to all; `uLeakForm` = kind, k, warp, taper; seed in `uLeakOuter.w`.
  Organic leaks (2026-11-09; the owner found the clean shapes "too perfect", their Affinity workflow warps a leak by
  hand): warp = fbm domain warp + outward lumps, **unioned** with the clean shape (`min(e, ew)`) so it never uncovers
  anything; `uLeakLook` = texture, cover: texture mixes the screen layers towards a per-channel exposure burn
  `1 - (1 - c) e^-E` (red fills first: white → yellow → orange → red) with value-noise mottling, rays along the leak's
  length and hue drift (`leakFbm`, Hoskins hash, no sine); cover mixes the picture towards a whitish cream wash *before*
  the light, solid in the middle only (`eShape` < -0.5, gone by -0.2, before texture frays it; owner: cover "closer
  to the centre, far from borders, more whitish", so the edge stays light over the photo), and moves the burn's core
  light towards white (`coreTint`), for censoring. Glows reshape by 8
  radii (`uLeakRadii`, 2 vec4 per leak, stored minus 1 so unbound = ellipse) at 22.5° + k 45° through a closed
  Catmull-Rom (`leakRadius`, the same in TS); edge `(|q| - r) / sqrt(r)`. Web overlay: hollow `outline` dots, size
  dots sit on the reshaped outline (`dragShape` divides by r). Android: model, JSON, packing, binding and the
  Texture/Cover sliders; no outline dots yet. iOS and Desktop (2026-11-15; `LightLeaks.radius/radiusAngle/reshaped/edge(radii:)`,
  `MaskGeometry.reshape/toQ`, `MaskHandle.outline(i)`, `LeakForm.radii`, `MaskInputs.onReshape`, `LeaksPanel`'s Round outline): the
  same outline dots and drag as the web (`AutoBatchProbe` `RAWBOY_PROBE_LEAK=glow` + `RAWBOY_PROBE_MOUSE` drives it). Old edits parse with texture/cover 0 and round radii (the old look).
  - **Generated film leaks (web, Desktop, iOS, Android, 2026-11-18; `web/src/engine/develop/FilmLeaks.ts`, `ios/Engine/app/rawboy/develop/FilmLeaks.swift`, `engine/src/main/java/app/rawboy/develop/FilmLeaks.kt`, `shaders/film_leak.glsl`):** `DevelopParams.filmLeaks`, up to `MAX_FILM_LEAKS` (4, sharing the `MAX_LEAKS` budget in `ProStore` / `EditorViewModel` and `LeaksPanel`). 13 procedural types (`edge`, `blob`, `streak`, `sprocket`, `fog`, `rebate`, `flare`, `start`, `end`, `tear`, `dust`, `stain`, `scratches`), seeded by `mulberry32`, each in a box (`cx`, `cy`, `w`, `h` in image fractions, turned by `angle` degrees clockwise about its centre; `turn` 0..3 selects the source edge or horizontal/vertical scratch axis, `mirror` flips along it; overlay `BoxForm` / `FilmLeakOverlay` in `MaskOverlay` drags inside to move, stretches along the box's own sides via 8 handles (`boxStretched`: the opposite side stays) and turns by a round knob; no mesh warp). `hide` averages the photo away under the bright parts (`CensorPass`; Android only keeps the field). Applied in `Shaders.ts`, `ios/shaders/gen.sh`, and `Shaders.kt` (`applyFilmLeaks(c, srcG, outPx)`) after `applyLeaks` and before `applyLightFx`. Saved in edits sidecars (`Edits.ts/.swift/.kt`), Auto sidecars (`AutoSidecar.ts/.swift`), and the opt-in `leaks` preset group (`Presets.ts/.swift/.kt`, off by default, `replacesLook` false). Auto's detail view has a minimal **🎲 Leak** button (`AutoApp.tsx` / `DetailScreen.swift/.kt`, `AutoStore` / `AutoViewModel.rollFilmLeak`/`clearFilmLeaks`) that rolls or clears a generated film leak on top of the photo's look, preset or RawBoy edits. Android Camera has a **Random light leak** setting (`CameraSettings.randomLightLeak`, off by default) that adds one completely random leak per shot from `CAMERA_TYPES` (`edge`, `blob`, `sprocket`, `rebate`, `flare`, `start`).
  Tuned with a standalone WebGL page that includes `light_leak.glsl` with a stub `grainNoise` (not in the repo). Applied by each shader assembly **after** the curves line (`applyLeaks(c, srcG, outPx)`; iOS
  binds them by name in `MetalCommon.bindLeaks`). The grain lives in `develop()` (log domain), so the
  leak would flatten it: `applyLeaks` adds `grainNoise` back × how much the leaks replaced (display units, ~mid-tone
  strength). UI reuses the mask overlay (`leak` form on web's `OverlayLayer`, `leaks` map on Android and iOS, `LeaksPanel.swift`; iOS's Reset
  all moved next to Undo/Redo, as Android's): outlines bent and
  tapered like the shader, `grabInside`, a bend square at q = (0.5, 0). Older edits without kind/bend/… parse as plain
  glows. Not in presets (edits sidecars keep them).
- Lens flares (Pro on web, Desktop and Windows; iOS draws them without a tool, Android not at all; `develop/LensFlares.ts/.swift`, `shaders/lens_flare.glsl`, `FlaresPanel`/`FlareOverlay`, 2026-12-24):
  `DevelopParams.flares`, up to `MAX_FLARES` (4, Censor's included), 12 kinds, `FLARE_TYPES` in the order of the shader's `LF_*`. Placed by their light (`x`, `y`, may lie outside the photo), `angle`, `size`;
  everything else follows from `seed` in the shader, no texture. Exposed per channel after the leaks and before the effects (`applyFlares`). Not in presets, not carried over.
- Censor (Pro on web, Desktop and Windows; iOS draws without a tool, Android ignores it; `develop/Censor.ts/.swift`, `CensorRaster`, `gl/CensorPass.ts` = `metal/CensorPass.swift`, `CensorScatter`, `shaders/censor.frag`; rewritten 2026-12-24):
  `DevelopParams.censor`, up to 4 layers of one look over up to 8 shapes and strokes. A pass over the decoded image before everything else, and over the whole-image copies, so nothing later finds the original.
  **Every look starts from the photo averaged over `max(Size, a good part of the cover's own radius)`** (`gFloor`, `coverRadius`): the old looks kept outlines because they averaged over Size alone. Keep that for new looks (the one exception is asked for: a Lens blur below `CENSOR_SIZE_MIN`, down to `CENSOR_BLUR_MIN`, is a light blur; over another layer the shader widens it again), and check them on
  synthetic charts at full export size. What bloom's wide tail and the anamorphic flare scatter is worked out on the CPU, so `CensorScatter` takes the covered light out there. The Light leak and Lens flare looks are a `FilmLeak`/`LensFlare` in the layer (`light`, `flare`), added to the
  photo's own in `ShaderParams` and counted against the photo's leaks and flares (`filmLeakRoom`, `censorRoom`); a free-standing streak (`flFree`: only Censor's) is drawn as `FL_BEAM`, whose shape `fitLeak`'s `STREAK_LEAD`/`STREAK_SOLID` follow; `censor.frag` includes their shader code (at `//@lights`) to average under them, which is also what `hide` does.
  Comic stripes and Sticky tape (`INK_LOOKS` / `isInk`) skip `coverage()`: hard edges, one colour per layer (`ink`), which goes through `inkToScene` (AgX's matrices undone, `uAgxMatrices`) after `InkColour.ts/.swift` took it to the nearest one AgX can show; the eyedropper has the same switch. Keep those matrices in step with `develop.glsl`.
  Lens blur's disc grows with the coverage (never mix sharp and blurred: outlines ghost; over another layer its thin edge is nearly the original, so there it keeps the full disc, `hidden`; Video mode takes the largest disc of all blurs) and is 2.8-8% of the long side over a large cover (`blurRadius`): at 1.8% a small detail kept half its contrast. A stripe is a rounded rectangle laid along an arc (`alongArc` in film_leak.glsl, its CPU twins in `CensorScatter` and `shapeAt`); its layer starts at softness 80 so that it reads as a gradient at the photo's side, and a Streak over a lone stripe is drawn as `FL_BAND` along it (`bandLeak`). Edge softness (`softness`, `uCensorEdge`) only adds fade outside the outline; edits without it read as 0.
  Metal: the develop block is 3920 bytes, and `setFragmentBytes` takes 4096: more uniforms need a buffer. The Censor pass has a block of its own.
- Light effects (Pro; Android `develop/LightEffects.kt` + `FxPanel.kt`, iOS `develop/LightEffects.swift` + `Pro/ui/FxPanel.swift`, web `develop/LightEffects.ts`; the three generators draw the same random numbers in the same order, `LightEffectsTest.kt`/`LightEffectsTests.swift` hold web's printed checksums; the seed is a Double; Android/iOS reach the tool through the Light button's switch; texture unit 15 / Metal `uFx`; `develop/LightEffects.ts`, `shaders/light_fx.glsl`, `ui/pro/FxPanel.tsx`, 2026-11-09): `DevelopParams.fx`,
  up to `MAX_EFFECTS` (4) lomo effects (lightning, sparks, trails, swirl) after the leaks (`applyLightFx`, in every shader assembly: `Shaders.ts`, `Shaders.kt`, `ios/shaders/gen.sh`). Placement is a radial shape's (overlay: plain
  radial, `grabInside`); the pattern is generated from `seed` + `amount` (mulberry32, cached) as segments in the effect's
  own -1..1 frame, widths in its mean radius. `packEffects` lays them into an RGBA32F texture (unit 15, `FxTexture`),
  rows of `FX_CHUNK` (16) segments after a bounding-box texel; the same object is reused while only placement/colour
  change, so drags don't re-upload. Shader: core = max of Gaussians (≥ ~1 px, dimmer when thinner), glow and halo =
  Gaussian line integrals (erf via tanh; **clamp its argument**: tanh of a large value was NaN on SwiftShader and blacked
  out tiles), exposed in per channel (`1 - (1 - c) e^-L`), grain added back like the leaks. `uFxRange.w` (wobble, `FX_WOBBLE`)
  bends the core and glow with two octaves of value noise laid over the plane in the effect's own scale (the halo uses the
  unwarped point), so lightning stays crackly at any zoom instead of showing the straight facets of its generated points
  (they were visible as blocks on a 50 MP photo; an in-segment zigzag was tried first). Segments beyond `reach` skip their
  erf work, and the light is dithered ±1 level (hashed from the full-res pixel): a wide glow on a dark picture banded.
  New effects start `FX_START_SCALE` (1.75) times the photo (`fxCoverSize(aspect)`), most of the pattern out of frame, so the generators are dense (`MAX_SEGMENTS` 1280: only the middle ~57% shows). Not in presets; kept in edits sidecars.
- **Crash reports without a cable** (Android Pro and Auto, 2026-12-02): `diagnostics/CrashLog.kt` (installed first in each
  activity's `onCreate`) writes uncaught exceptions to `files/crash/` (last 5, heap numbers, the `CrashLog.note` steps
  before it) and `report()` adds `ActivityManager.getHistoricalProcessExitReasons` (native crashes, low-memory kills,
  ANRs). `view/CrashReport.kt`: `CrashReportPrompt` asks once after a crash on the next start, `ShareCrashReportButton`
  sits in the "?" help sheet; shared as plain text. `CrashLog.nonFatal` records failures the app survives (Portrait
  retouch, healing). Camera doesn't install it yet (its Settings strings need Ukrainian lines).
- Android Java heap: `allocateDirect` counts against it and Pro/Auto run with `largeHeap`. Portrait retouch's analysis
  holds ~40 float planes of its work area, so `PortraitRetouch.MAX_WORK_PIXELS` (0.7 MP) steps the work scale down past
  it (a close portrait at 1000 px per face needed > 512 MB and crashed on the first slider move); the map is RGBA half
  floats (`RetouchMap.halves`, `GL_HALF_FLOAT`), composed off the main thread one at a time (`PhotoSession.scheduleRetouch`).
- Engine JVM tests: `./gradlew :engine:testDebugUnitTest` (`engine/src/test`, junit + org.json; `retouch/Filters.kt`
  keeps `box` out of `SkinSegmenter`, which loads MediaPipe).
- Portrait retouch (web, 2026-11-09; `engine/retouch/PortraitRetouch.ts`, `worker/retouch.worker.ts`): Reblum-Natural-like
  skin retouch, tuned on the owner's Reblum 40 pairs (40 = Reblum Natural 40; the Python prototype and the pairs are in
  the project's retouch folder, not in the repo). CPU map of log2 gains per linear Rec.2020 channel from the session
  preview, scales relative to face width (landmarks, `SkinMask.faces`); packed with the skin mask into the skin texture
  (unit 6, RGBA16F) and applied by `uSkinFix` in main_body before `retouchSkin`. Ports (2026-12-02): `retouch/PortraitRetouch.kt` (Android) and `.swift` (iOS/Desktop);
  Android and iOS both keep MediaPipe's 478-point meshes (`SkinMask.meshes`) and build the regions from them exactly as the web does
  (`PortraitRetouchParityTest.kt` and `PortraitRetouchParityTests.swift` pin the numbers `web/src/engine/__tests__/portraitRetouchParity.test.ts` prints; keep all three in
  step), falling back to `FaceShape` without them (Desktop Vision). Retuned 2026-12-25 on six face crops against Reblum: it took too little of the
  finest bands (0.25-1.2% of the face) and too much of the wide colour. `structure` (structure tensor) keeps Blemishes off lines and Skin even off
  hard edges. Blemishes works on whole spots (`findSpots` → `fillFromAround` → `chooseSpots`: moles and spots at the skin's edge are left out):
  Reblum leaves about a third of a face's dark spots alone, mostly large or very dark ones, and heals the rest by about 40% at 40, so don't heal more there; `MASTER` is the one slider's mix. Under-eyes measures against the cheek 0.15-0.25 face widths below the lids (`cheek`, `BAG_*`), takes back half of the colour that lifting adds (without it creases turned orange, with all of it moles green), lifts by the smaller of two scales (`smallerStep`: by the wide one alone skin beside moles and lashes glowed), and has a small `MASTER` share because Reblum hardly touches bags. What is finer than 0.25% of the face (pores, grain) is never touched; blurs of 3 px and more, and all skin weights, are made at half size (`HALF_SIZE_SIGMA`), and the web's blurs share `scratch` buffers: a new blur goes through `Blur`/`gauss`, or the analysis gets slow again. The shader scales
  the last map while the slider moves (`skinFixOf`); `PhotoSession.scheduleRetouch` redoes it. Auto: `Adjustments.retouch`
  (0..100, adds to `portraitRetouch`), batch export builds the map in `exportOne`. A `SkinMask` change needs
  AnalysisCache's `VERSION` bumped.
- Brush masks (`develop/BrushRaster.ts`): strokes are vectors in `MaskLayer.strokes` (image fractions), rasterised on
  the CPU at the session preview's size into paint/erase channels (stroke order matters; `sync` only adds new dabs
  while a stroke grows, else redraws). `PhotoSession.brushRaster` caches one per layer. GPU: texture unit 7, one RG8
  **2x2 atlas** (`BrushTexture`, partial uploads from `pendingRect`), not a `sampler2DArray`: an unbound sampler sits on
  unit 0 with `uImage`, and two sampler types on one unit is a draw error (Android doesn't bind it yet). Auto mask gates
  each dab by luminance/chroma likeness to the centre, from a blurred guide (`makeGuide`; noise floor tuned on the
  ISO-high night shot `IMG_4914.CR2`). Presets drop strokes (`forPreset`).
- Grain and denoise are sized in full-res pixels; fit-view strength is scaled by footprint.
  Grain (`grainNoise(fullPx, tone)` in develop.glsl, 2026-11-11): three octaves (cell 1.4 × `uGrainSize`, ½, ¼, the small
  ones faded out below ~1 px), each one jittered Gaussian grain per cell summed over the **4x4** nearest cells (3x3 cut
  grains 1 cell away: seams along the lattice). `tone` (display 0..1) skews it (exp of the field, re-normalised): light
  specks in shadows, dark in highlights. Strength per tone is unchanged from the single-octave version. A Poisson count
  per cell (no lattice in the statistics) was tried: ~2.3× slower in SwiftShader for a ±10% gradient modulation the
  old grain had too and nobody saw. Leaks/effects pass their display value as `tone`.
- Tone mappers (`DevelopParams.toneMapper` → `uToneMapper`: 0 AgX, 1 filmic, 2 sigmoid; web and Swift also 3 ACES, 4 Neutral, 5 GT, 6 OpenDRT, not Android). Filmic and sigmoid reuse AgX's
  log range, grey (display 0.4967 at `AGX_PIVOT`) and slope there (2.057), so slider meanings and `BASE_EXPOSURE_EV`
  hold for all three; they skip AgX's inset/outset and output the same 2.2 display encoding. Their constants were
  fitted to `agxSigmoid` (a change to AgX's curve or range needs a refit). Only Pro sets it: Auto/Camera stay AgX
  because the film LUTs are built on the AgX inverse (`generate.py`) and AutoTone uses AgX's white point.
- Curves (`DevelopParams.curves`, `develop/ToneCurve.kt/.ts/.swift`): point curves on the final sRGB value, applied by
  each platform's shader assembly **after** the LUT line (`Shaders.kt`, `Shaders.ts`, `ios/shaders/gen.sh` x2). The CPU
  composes RGB then each channel into `ToneCurves.table()` (33 rgb triples, `uCurve`, linear interpolation in
  `applyCurves`; identity = null = `uCurveOn` 0). UI: `CurvesPanel` in each Pro's Light tab; a touch grabs only near a
  point or the curve (web 28 px, apps 24 dp/pt; a new point lands on the curve), elsewhere the panel scrolls. Web:
  `touch-action: pan-y` + non-passive touchstart/touchmove cancelled while dragging. Android: the down stays unconsumed.
  iOS: `CurveTouchLayer` (UIKit) hit-tests only near the curve and claims with a zero-duration long press. Presets: own `curves` group, `[[x, y], ...]` per channel.

## Traps already hit (don't reintroduce)

- LibRaw `dng_levels.baseline_exposure` is **−999** when absent → guard it (black images otherwise).
- LibRaw overwrites `sizes.flip` with `user_flip` in `dcraw_process()`: read orientation **before** processing.
- LibRaw ignores DNG opcodes; Pixel DNGs need our gain-map handling (up to 4× corner gain).
- LibRaw sources: exclude `src/*/*_ph.cpp` placeholder files.
- Edge-aware (bilateral) filters in log space: a near-zero channel (blue in saturated yellows) makes every range
  weight underflow; seed the sum with the centre pixel at weight 1, never divide by a sum that can be 0 (skin retouch
  rendered black dots that way).
- Fragment shaders need `precision highp int;` — mediump ints are 16-bit on some phone GPUs.
- Don't name a GLSL variable `texture`.
- Compose slider double-tap: detected from the Slider's own callbacks (`SliderTapTracker`); a pointer
  detector on the slider delayed its taps.
- HaldCLUTs up to 256³: resample from native memory (a float array is ~200 MB of heap).
- MediaPipe failures can be `Error`s (e.g. `ExceptionInInitializerError`), not `Exception`s — catch
  `Throwable` around segmentation and fail softly.
- Blemish removal must exclude facial features (eyes, brows, lips, nostrils via Face Landmarker) and
  very dark spots; nostrils/tear ducts are "skin" to the segmentation model.
- LUT loading: a HaldCLUT parse needs 12–64 MB of **Java heap** (`allocateDirect` is heap on ART), so
  `LutLoader.load` is synchronized and callers must not request a LUT per slider step (dedupe in-flight
  loads; Auto shares one cache with its `PhotoSession`). Heap limit on the emulator is 192 MB.
- Auto exposure targets are in decoded units (1.0 = sensor clip): cameras meter a normal scene's key to
  ~0.06, not 0.18; Auto aims at 0.043 (owner prefers darker, punchier film renders). Phone DNGs (`AutoTone.cameraMetered`:
  Google/Apple/Samsung with BaselineExposure) skip that and keep the phone's exposure (Camera: `phoneAe`, see the camera section).
  Face area counts face-skin confidence > 0.5 only (summing raw confidences gave every photo a ~2% "face"); faces steer
  exposure on a 0.3%→2% ramp. The segmenter still finds "skin" on cats (cat faces measure 1–11%), and the Face
  Landmarker is no filter: it missed most small human faces and found one on a cat. `AutoViewModel` logs each photo's
  stats under tag `RawBoyAuto` for recalibrating; `tools/auto-eval/` measures Auto against darktable edits.
- **Tint direction** follows Lightroom: + Tint = more magenta image, and green light gives a positive
  as-shot tint (`WhiteBalance`: tint is the assumed illuminant's Duv offset, + = above the locus).
  Before 2026-10-10 it was reversed; keep source and target white going through the same conversion.
- Export: `OffscreenDeveloper` takes the **source** image size (`image.width/height`), not the rotated
  output size; the shader samples the 512 px base, bloom and skin mask in source pixels.
- App modules must set `ndkVersion` (or the engine's `.so` ships unstripped, ~9× larger), the same
  `abiFilters`, and `noCompress tflite/task` (packaging happens in the app, not the library).
- Generated shader Kotlin is registered as a **java** source dir: KGP 2.1 ignores AGP's generated kotlin dirs.
- `am start --eu android.intent.extra.STREAM …` neither grants read access nor makes a `SEND_MULTIPLE`
  list; test Auto intake with `VIEW -d … --grant-read-uri-permission` (one intent per file).
- **Camera landscape** (2026-10-31, Android + iOS): the UI turns with the window (Android: no `screenOrientation`,
  `configChanges` keep the activity, so the camera and GL view survive a turn; iOS: all orientations but upside down).
  `CameraLayout` (`ui/CameraLandscape.kt`, a `Layout` in `CameraScreen.swift`) keeps the viewfinder in one slot so its
  GL/Metal view isn't recreated: portrait stacked as before; landscape = bar buttons column | viewfinder | controls
  (look row, S/B/W chips, one `VerticalSlider`; F + filter column in B&W) | shutter column. The camera turns with the
  phone, so the **picture must stay put on the glass**: everything about the viewfinder stays in the upright portrait
  coordinates it had (taps, focus/AE regions, faces, `Spot.turned`, the loupe) and is only turned for display by
  `viewfinderTurns` ((4 − displayRotation) % 4 clockwise quarter turns, selfie too: turning the mirrored selfie
  picture the other way showed it upside down on the Pixel 9 Pro). Android: `ViewfinderRenderer.turns` draws pass 2 + loupe into an RGBA8
  target at the turned-back size and `TurnProgram` turns it onto the window (a SurfaceView ignores view transforms);
  the overlays sit in `Modifier.turned` boxes. iOS: `Turned` (rotationEffect) wraps the MTKView and gesture layer.
  Interface orientation: Android `rememberDisplayRotation` (a DisplayListener: 90 ↔ 270 is no configuration change),
  iOS the scene's `effectiveGeometry` (KVO). Saved photos use the device's rotation as before.
- Viewfinder orientation: Camera2 puts the sensor rotation into the SurfaceTexture transform matrix on the Pixel and
  on the emulator, so rotating by `SENSOR_ORIENTATION` as well turned it sideways and stretched it. The shader
  rotates only when the matrix doesn't (`ViewfinderRenderer`, off-diagonal check). Focus regions and face rects
  still map through the sensor orientation (they're in sensor coordinates).
- **Measured auto denoise** (Pro's Auto button, Auto; Camera only for colour, see below): `noise.cpp` `estimateNoise` (JNI
  `RawNative.noiseLevel`, `rb_noise_level`, wasm `noiseLevel`) → `NoiseLevel` (luma, chroma std in the shader's sqrt
  domain) → `AutoTone.measuredNoiseSettings`: slider = 2000 (luma) / 2600 (colour) × std × 2^((exposure + 0.7) / 2),
  sharpening 15 → 5 as that luma value grows, then luma × 0.8 (`LUMA_DENOISE_SCALE`, 2026-10-18: the full fit read too smooth) − 10, min 0 (`LUMA_DENOISE_OFFSET`, 2026-10-25: what Auto's Denoise −5 gave), then × 0.5 (`LUMA_DENOISE_SHARE`, 2026-10-25: about 1 luma to 2 colour); sets `colorDenoise` explicitly (ISO fallback leaves it null). ~400 patches
  of 84 px, 16 px blocks: luma minus Gaussian σ 1.5, chroma minus σ 6; per 1 EV band the 10th percentile, weighted by
  band area (deep-shadow read noise counts). Checks: a 3×3 residual underestimated coarse (correlated) noise of the
  old Canon G9; a 2×2-binned one read texture on iPhone ProRAW as noise. Calibrated on `.raw/` with 100% crops through
  the web export (`PhotoSession.export` with a crop): 1× right, 1.6× softens fur. Auto's Denoise adjustment shifts
  `colorDenoise` too when set (`LookApplier`).
- Camera colour denoise (2026-10-31): luma stays on the ISO table below, but `colorDenoise` = the measured chroma
  through `AutoTone.measuredNoiseSettings` at the look's exposure, at least `denoise` (`ShotSaver.measuredColorDenoise`,
  iOS `CameraViewModel.measuredColorDenoise`; null if unmeasured). Pixel 9 Pro night test: merged bursts at ISO 22-156
  got colour 0 and speckled shadows; measured 18-38. Luma noise was the owner's "good now": ask before changing it.
  Removing colour noise makes the remaining luma grain read a little stronger in Y (raw noise is anti-correlated across
  channels after the colour matrix), with the luma setting unchanged.
  2026-11-07: non-Film colour looks get a colour floor of 70 (Android: the phone profile's `NoiseProfile.lutColorFloor` etc., iOS `lutColorDenoise`; luma floor 12,
  experimental looks 22/70) and Contrast +6 / Saturation +8 (`LOOK_CONTRAST`/`LOOK_SATURATION`, not Film, B&W or experimental). Redscale's
  blocky shadow noise is luma noise times the LUT's red ramp (gain ~2.5-3.5), not colour noise: colour 100 gave 5.06 → 4.33 chroma std,
  luma floor 70 about -20%; accepted as is. Harness: web develop in headless Chrome (`analyzeFile` + `developAuto` + the camera's
  phone-AE lift and floors), shadow crops measured as σ10 high-pass std.
- Colour denoise follows the lens shading (`colorNoiseScale` in develop.glsl): sigmaC × max(gain, 1)^0.75, gain = the
  decoder-applied DNG gain map (`uShading`, sensor coords, 1 without a map; luma not scaled). The Pixel's ISP shades
  low-ISO frames up to 3.4× in the corners but only 1.2-1.7× at high ISO, so low-ISO night corners had ~2× the centre's
  colour noise. Exponent 0.75: between sqrt(g) (shot noise) and g (read noise); fine colour noise corner/centre was
  1.8-2.5× without it, 1.1-1.8× with it (1.0 barely differed).
  The wavelet pre-pass's coarse chroma bands stay global (their corner excess was small once the fine stage scaled).
- Camera denoise: `AutoTone.develop(noiseIsoScale)`; Camera passes the profile's `NoiseProfile.backIsoScale` /
  `frontIsoScale` (4 / 8 neutral and Tensor: phone sensors ≈ 2 stops noisier than the camera raws the ISO table was
  tuned on; the OnePlus 11's selfie camera 10) and the capture result's ISO as fallback (DNGs may lack it).
- Performance (camera): the viewfinder's 512 px readback is asynchronous (PBO + fence, collected on a later
  frame); a blocking `glReadPixels` there dropped frames. Shots develop on one thread (`RawBoy-develop`, nice 5)
  that keeps an `ExportGpu` (export EGL context + compiled shader, low GPU priority via
  `EGL_IMG_context_priority` where `StillProfile.lowPriorityDevelop`; the Qualcomm layer turns it off: on a hot Adreno
  the viewfinder starved a low-priority develop for minutes); normal CPU priority (see shot speed below). **Don't use `THREAD_PRIORITY_BACKGROUND`** for it: nice ≥ 10 moves a thread to
  the background cgroup (little cores only). LibRaw is built with OpenMP (`-fopenmp` PUBLIC: `libraw_types.h`
  changes LibRaw's memory-manager layout under `_OPENMP`, so every includer must agree; libomp static).
  `SkinSegmenter` keeps both MediaPipe models loaded (synchronized); close each result's masks (`MPImage`)
  or native memory leaks. Timing logs: `RawBoyCamera` (decode / analysis / develop + JPEG per shot),
  `RawBoyAuto` (small copies, skin detection), `RawBoy` (export develop vs encode, skin sub-steps),
  `RawBoyViewfinder` (fps, GL-thread ms per frame, readback latency every 5 s).
- Camera flash (`FlashMode`, `CameraController.captureDng(flash, flashGuide)`): **the camera's flash AE is useless for
  the raw** (Pixel 9 Pro): the AE precapture with AE_MODE_ON_ALWAYS_FLASH fires no pre-flash for third-party apps
  (FLASH_REQUIRED after 2 frames, ambient values unchanged) and the still keeps the ambient exposure, only the post-raw
  boost drops: 19% of the raw clipped at 0.4 m. So flash stills are manual under `FlashProfile.metering = MANUAL_GUIDE` (neutral, Tensor) (AE_MODE_OFF, boost 100, FLASH_MODE_SINGLE,
  1/30 s): gain (s x ISO) = guide x `flashFalloff`(distance) (distance², x max(1, d)^0.3 beyond 1 m) from `LENS_FOCUS_DISTANCE` (`flashExposure`); an unlearned guide defaults to the 16/4 defaults x (lens f-number / 1.7)², capped at the ambient gain;
  the guide is learned per lens (`CameraSettings.flashGuides`, `CameraViewModel.calibrateFlash`) from the auto
  develop's exposure, aiming +0.5 EV (dark raws recover, clipped ones don't). **Pixel 9 Pro UW reports LENS_FOCUS_DISTANCE 0 on
  every frame** (lens and logical result, even AF-locked at ~1 m; it claims APPROXIMATE calibration): exactly 0 = unknown,
  not infinity, and then a separate per-lens gain `"<lens>?"` (`FlashGuides.noDistance`, default 4) is used and learned
  (UW converged towards ~18-20 on a room shot). Pixel W: guide ≈ 18 (desk at 0.3 m:
  ISO ~50, 0.01% clipped). Focus-flash is the only flash mode (plain Flash was removed; a saved `"FLASH"` loads as
  `FOCUS_FLASH`): `torchFocus`: AE_MODE_ON + FLASH_MODE_TORCH, 300 ms, then an AF trigger,
  waiting for AF locked on frames **after** the trigger's frame number (`triggerAndWait` logs every AE/AF/flash state
  change). `aeMode`/`flashMode` go through `setCommon`; `endFlashSequence` restores them and cancels AF. Flash stills:
  ZSL off, no viewfinder calibration (the viewfinder never saw the flash).
- Pro's Auto button: `AutoAnalysis.autoBase` (SceneAnalyzer + AutoTone on the session's 512 px base and skin mask,
  `PhotoSession.skinMask()` forces segmentation) → `AutoTone.applyTo` takes only light/colour/detail fields and keeps
  `lut`/`lutAmount`. Same in `ProStore.applyAuto` / `applyAuto` (TS).
- **Camera burst merge** (`CameraSettings.mergeBurst`, `CameraController.burstDng`, `engine/src/main/cpp/burst_merge.*`,
  `raw/BurstNative.kt`): `captureBurst` of N identical still requests (ZSL off, no flash); the raw reader's listener
  hands each image to `burstSink`, which copies it into native memory at once (the reader keeps maxImages 2), and
  results are paired with images by `SENSOR_TIMESTAMP` on the camera thread; each pair calls `setGain` (t × ISO), the
  reference's pair also `setLevels` (dynamic black, `SENSOR_NOISE_PROFILE` averaged over channels; 0 = estimate from
  the frames). **Streaming:** `BurstMerger`'s worker thread merges frames in order as soon as a frame's gain and the
  levels are known, then frees it; `finish()` merges the rest (missing gains = the reference's) and writes the result
  over the reference's samples. Sums: `num_` per raw pixel (window × weight × (sample − black)), `denom_` per 2×2
  block; the window is evaluated per block (sin² at block centres still sums to 1) and the weights are per block, so one
  denominator per block suffices. A clipped or out-of-frame alternate sample adds the reference's value. The merge is
  our own simplified HDR+ (paper only, no GPL code): align on the 2×2 grey copy (pyramid 1/2/4/4, 8 px tiles, last
  level = the merge tiles of 16 grey px at stride 8), integer grey shifts = even raw shifts (CFA phase kept); spatial
  merge of 32 px raw tiles with sin² windows (sum to 1 at half stride; even/odd tile rows in two passes so threads
  never write the same pixel), tile weight from the excess mean squared grey difference over 2σ², pixel weight from the
  3x3 mean difference. **Edges** (2026-10-31): a block an alternate frame doesn't have (shifted past its edge) adds
  nothing (it used to add the reference's own sample, which left a ~20 px strip along the edges with one frame's noise,
  1.5-2x luma and 2-3x colour noise after the develop); alignment SSD and tile weights count only pixels inside both
  frames. `denom_` is then a frame-count map, and `denoiseUnderMerged` (in `finish`) gives blocks below the full count
  (90th percentile; ratio ≥ 1.25) an edge-aware 5x5 same-colour average blended in by the missing frames, so the strip
  (and moving things kept from the reference) end up near the interior's noise. Host test 6 (flat wall, ±14/±30 px
  shake): edge rmse 1.86x → 1.17x the interior's. Output keeps the raw's integer levels (rounding ≈ 0.3 DN; scaling + patching WhiteLevel would
  keep more). The develop treats it as `effectiveFrames` (1 + Σ mean tile weights) times the light: noise ISO scale
  ÷ that. Host test: `tools/burst_merge/run.sh`. Pixel 9 Pro (selfie, ISO 1212): noise ~3.2× lower (a little over √8:
  the pixel weights smooth slightly), all 8 frames weight ~1.0, shutter to DNG 2–3.5 s (single 0.3 s), JPEG sooner
  than a single frame (denoise 51 → 16). The first, non-streaming version peaked at ~400 MB native (all 8 raw copies,
  7 grey planes, an accumulator) and Android killed ~20 background apps; streaming peaks at ~210 MB on the host
  (reference 25 + num 50 + denom 12 + grey pyramids + the frame being merged + ~2 waiting), with the wait after the
  last frame 2.0 → 0.4 s. TSan/ASan clean on the host test. Phone (streaming): no apps
  killed, but 6–7 frames still wait (a frame every 33 ms, a merge step 0.3–0.4 s); peak ~590 MB native came from two
  bursts overlapping a develop (a single develop alone ~445 MB), so `CameraViewModel.merging` blocks the shutter until
  a burst's DNG is written (not the develop after it; merge off isn't blocked). With it: merged shots back to back
  peak at 511 MB native (a burst merging while the previous JPEG develops), single shots 455 MB, a merged shot alone
  ~320 MB; no apps killed, 2.1–3.1 s to DNG. Next if needed: request the burst in groups of 2–3 frames to cap the queue.
  **Highlight bracket** (experimental, `CameraSettings.burstHighlightBracket`, off by default, gated under `DeviceMemory.heavyFeatures`):
  adds 2 manual `−2 EV` frames (`ExposureProgram.compute`) at the tail of `burstDng` or right after draining the ZSL ring in
  `zslBurstDng` (`captureHighlightBracketFrames`). `CameraController` passes the 2×2 CFA pattern and `SENSOR_NEUTRAL_COLOR_POINT`
  via `BurstNative.setColor` so `BurstMerger(..., extendHighlights = true)` can run a **two-bucket, 2×2-block-coupled merge**:
  normal `0 EV` frames accumulate per 2×2 block into `num_`/`denom_` using `varRef`, while darker bracket frames (`gain > 1.15`,
  using one-sided saturation residual in `align`/`mergeFrame` with fine-level median shift propagation for 100%-clipped tiles and
  `altGreyVar`) accumulate per 2×2 block into `hlNum_`/`hlDenom_`. In `finish()`, each 2×2 block gets a single coupled fade `uBase`
  below saturation, `motionConf = smoothstep(0.15, 0.55, hd)`, and per-channel physical consistency `consistConf` against
  `altGreyVar` so Bayer channels never split across `0 EV` and `−2 EV` or drop double-clipped cores to `1.0`, while `0 EV` fallbacks
  run `desaturateClippedBlock` (soft chroma-preserving neutral blend matching `color_math::blendClipped`) before packing into
  16-bit `[256..65535]` via `MaxResDngWriter.LevelsOverride` (`WhiteLevel = 65535`, `BaselineExposure += log2(headroom)`, scaled
  `NoiseProfile`). `ShotSaver` scales `extraBlack` by `1/headroom` and uses `BlackFix.LIBRAW` when `Shot.highlightHeadroomEv > 0`.
  Host tests 9–12 in `tools/burst_merge/test.cpp` (ASan/UBSan + TSan clean).
- Camera focus lock: `CameraController.focusPoint`; `setCommon` puts AF_MODE_AUTO + regions on **every** request
  while locked, including the still capture (with CONTINUOUS_PICTURE there, the camera refocused at the shutter).
  AF and AE regions differ: AF a `FOCUS_SIZE` (5% of the short side) square, AE the 16% `MeterArea.Spot`; on
  NOT_FOCUSED_LOCKED `watchFocus` retries once with the 16% box (the ring only turns red after that). iOS: the same 5%
  as `focusRectOfInterest` (iOS 26, never under `minFocusRectOfInterestSize`; device coordinates are landscape, so the
  square is `size / aspect` wide), else `focusPointOfInterest`; face-driven AF off while locked. Dragging the ring
  (`dragFocus`/`endDragFocus`) shows a loupe: `ViewfinderRenderer.loupe` re-runs the develop into a square viewport
  with `uvRect` set to the region around the point (main_body's `outPx` follows `vUv`, so grain and lens effects stay
  put). Untested on the phones when added (2026-10-26): tune `FOCUS_SIZE` per lens if a HAL widens small regions.
  Subject tracking (`CameraSettings.trackFocus`, off by default; 2026-10-31): `track/PatternTracker.kt/.swift`
  (zero-mean NCC of a 24 px template; each frame the region around the predicted spot is resampled at the patch's
  last scale and ×1.08 / ÷1.08 (walking up to a subject grew it out of a fixed-size template), searched at half
  resolution (2x2 averages: point steps of 2 px missed fine textures) then ±2 px at full; ~1.2 ms on the JVM; template
  learns at score ≥ 0.85, lost after 400 ms below 0.6; a match must also score ≥ 0.45 against the template as first
  tapped (`ANCHOR_SCORE`: the learning drifted onto the next thing in view on the phone), the search ranks matches
  by score − 0.2 × (distance / reach)² (`PRIOR`: a striped door made it hop between stripes), and a patch predicted
  past the frame edge isn't searched for (it latched onto what was left at the edge). While the subject is held
  (`Result.found` false) AE and the live develop meter the centre box, and the live develop's exposure moves at most
  0.3 EV per update (`MAX_EV_STEP`, all metering changes): metering a dark held spot blew out the frame, then snapped
  back on release. Release's AF cancel request carries `setCommon` (a bare one flashed the ISP's own tone curve); host tests `PatternTrackerTest`/`PatternTrackerTests`, ~0.2 ms
  per 320 px frame). Android: `ViewfinderRenderer.onTrackLuma` (a second `LumaProgram` copy, 320 px, every frame its
  async readback finished; set only while a lock may be tracked) → `CameraViewModel.onTrackLuma` on `RawBoy-track`
  (skipped while a burst merges) → `_focusPoint` + `CameraController.trackFocus`/`moveFocus` (≤ 10 Hz):
  `tracking` makes `setCommon` use CONTINUOUS_PICTURE with the moving regions. iOS: `capture/SubjectTracker.swift`
  makes the upright grey copy from the BGRA video frame on the CPU (linearizeFragment's turn/mirror rule, ~15 fps) →
  `focusAt(follow: true)` (continuous AF at the new rect/point). A tap/release bumps a generation so stale results
  are dropped. Untested on the phones when added.
- Selfie camera: front lenses with RAW only. Viewfinder mirrored (`Frame.mirror`; the shader mirrors only when the
  SurfaceTexture matrix doesn't already: its 2×2 determinant is < 0 without a mirror). Tap regions and face rects map
  through `uprightToBuffer`/`bufferToUpright(mirrored = true)`. Saved as the true image by default (2026-12-07: mirrored selfies showed signs and text flipped; `CameraSettings.mirrorSelfie` restores the old look): the DNG's EXIF orientation
  is rotation r = (sensor − device + 360) % 360 → 0:1, 90:6, 180:3, 270:8 (`exifOrientationOf`, tested); mirrored adds the flip → 0:2, 90:5 (transpose), 180:4, 270:7 (transverse); the old mirrored look was checked
  on the emulator's front camera (JPEG matches the viewfinder) and on the Pixel 9 Pro, upright and landscape. Calibration keys are per side (`F` + label).
- Pixel 9 Pro selfie camera: RAW 3440×2448 / 3840×2736 (1.40:1), but no preview size with that aspect (all 4:3,
  16:9, 1:1). Lens discovery once required an exact-aspect preview and silently dropped the front camera. Now the
  closest aspect is used; the ISP shows its centre crop, so `Info.previewCropX/Y` map tap regions and faces between
  preview and sensor, and the viewfinder's full size is the raw cropped to the preview aspect (`viewfinderWidth/Height`).
  `infoFor` logs why a camera is rejected. Pixel lenses: back logical 0 (UW 0/3, T 0/5, T2 0/4, T3 0/6), front
  logical 1 (physicals 1/7, 1/8). Check a phone's cameras with `adb shell dumpsys media.camera`.
- Smaller export: `ExportSettings.maxLongSide` → `export/BandDownscaler.kt` (exact area average, streamed per band;
  native in `cpp/band_ops.cpp` with the tile repack, in librawboyjpeg; host-tested against a whole-image resize:
  ±0.51 of a 16-bit level). The grain gets `minGrainPx` = full/out
  long side, so a grain cell is at least one output pixel. `ExportSettings.downscaleSharpen` (Camera only:
  `CameraSettings.SMALL_SHARPEN` 0.5, small photos; Android/iOS, the web has no camera) runs a luma unsharp mask in the
  same `Downscaler` after the area average: 3x3 binomial blur of (R+2G+B)/4, detail capped at ±4% so lights don't halo,
  added to all three channels; one output row is held back (`finish` flushes it, `maxOutputRows` +1). 0 = byte-identical
  to before. Host-tested: same output for any push size, matches a numpy reference within 1 of 65535. The `export WxH` log line shows the full render size.
- TIFF export: `TiffWriter` (Kotlin/Swift/TS, byte-identical output) writes LZW + Predictor 2 strips after a gap and
  the header last, so it needs a seekable output (Android: the MediaStore entry opened `"rw"` as a `FileChannel`; iOS:
  `FileHandle.seek`; web: Blob parts). LZW code widths follow libtiff's "early change" (a code is one bit wider once
  the next free code reaches 2^n; the EOI accounts for the entry the decoder adds on the last code). Its IFD0 is laid
  out by `ExifWriter.tiffIfds` (Kotlin/Swift/TS), which adds the photo's EXIF (Exif and GPS IFDs) after it, the same
  tags JPEGs get; Android reads them from the source with ExifInterface (`ExifMetadata.from`), which can't write
  TIFFs. DngCreator's DNGs (RawBoy Camera) keep ExposureTime, FNumber, ISO, DateTimeOriginal and FocalLength in
  IFD0 (TIFF/EP), where ExifInterface skips them (it only reads those tags from an Exif IFD): `TiffEpTags` reads them and
  `Exporter` fills the gaps, for JPEG (`copyExif`) and TIFF (`readExif`). Auto's **Export as** (format, quality, bit depth, size) lives in each Auto's view model/store, not in the
  shared `ExportSettingsStore`.
- **Preview tone curve (Pixel):** `TONEMAP_AVAILABLE_TONE_MAP_MODES` = CONTRAST_CURVE, FAST, HIGH_QUALITY only (no
  preset/gamma); asking for nothing left the Pixel's own scene-dependent tone mapping on the preview (result
  `TONEMAP_MODE` 1), which no gain can undo. Now an explicit 65-point sRGB `TONEMAP_CURVE` (result mode 0); the
  `shutter` log line shows the applied mode.
- **Viewfinder framing (Pixel):** the request templates default `CONTROL_VIDEO_STABILIZATION_MODE` to ON, which crops
  the preview ~20% (the raw isn't stabilized); `setCommon` sets it OFF. `DISTORTION_CORRECTION_MODE` FAST stays: the DNG
  carries the same correction as an OpcodeList3 warp, which the develop applies. Check the live request with
  `dumpsys media.camera` ("Last request sent").
- **Viewfinder colour (Pixel 9 Pro):** two errors, found by fitting the viewfinder's 512 px linear copy against the raw's
  (same shot, centre cells, 3x3 least squares). (1) The preview buffer is labelled sRGB (data space 0x8810000), so the
  Mali driver decodes its Y'CbCr as BT.709, but the ISP encodes BT.601: reds ~20% too saturated. The viewfinder samples
  the raw Y'CbCr (`GL_EXT_YUV_target`, Mali-G715 has it) and converts BT.601 itself (`LinearizeProgram.yuvToRgb`);
  don't trust the data space's standard. (2) The ISP's own colour matrix (result `COLOR_CORRECTION_TRANSFORM`, after
  `COLOR_CORRECTION_GAINS` = 1/neutral) is more saturated than the DNG's: `UndoIspPreviewColor` (`platform/traits/`, the
  Tensor and Samsung layers' `PreviewProfile.color`; the neutral profile takes the preview as sRGB, since the OnePlus 11
  reports an identity matrix while its ISP applies its own) undoes both per frame and applies the raw decoder's matrix (LibRaw rgb_cam: D65 ColorMatrix x CameraCalibration, rows
  normalised, inverted) → `Frame.color`. Both are needed (either alone leaves large cross-channel terms). Afterwards
  per-channel gains match within a few %.
- **Camera black:** the ISP renders black ~1.4 DN (of 959) deeper than the DNG's BlackLevel, which is the frame's own
  `SENSOR_DYNAMIC_BLACK_LEVEL` (63.96; the still log prints both). Without matching it the photo's deepest shadows
  were lifted and, after the WB's ~2x blue gain, bluish. Camera decodes with `RawImage.open(extraBlack =
  StillProfile.extraBlack)` (1.46e-3 in the Tensor and Samsung layers, 0 neutral) (fraction of the white range, subtracted in float in `decodeWithLibRaw`); Pro/Auto pass 0. Not
  LibRaw's clipping of noise below black (a pedestal before black subtraction changed nothing) nor black rounding.
  Measured at ISO 170-250 only; if high-ISO shadows differ, check whether it scales with ISO.
- **As-shot white of DNGs from cameras LibRaw doesn't list (phones):** `color.cam_xyz` only comes from LibRaw's
  table, so it was zero and the as-shot white fell back to D65 (a 2850 K tungsten Pixel shot read as 6500 K; the auto
  WB then went elsewhere than the viewfinder's). `estimateAsShotWhite` uses the DNG's D65 ColorMatrix x
  CameraCalibration (`dngCamFromXyz`), the matrix LibRaw's colour conversion picks, times **AnalogBalance**: Apple
  ProRAW (Linear Raw, already white balanced) writes AsShotNeutral 1 1 1 and keeps the as-shot white only in
  AnalogBalance; without it iPhone shots read xy (0.36, 0.24), far below the locus. ProRAW's ProfileGainTableMap
  (Apple's local tone map) and semantic masks are not used.
- **Viewfinder gamut:** the Pixel's preview is clipped to sRGB in the ISP (no `COLOR_SPACE_PROFILES`, no negative
  Y'CbCr values), so colours beyond sRGB (deep orange under tungsten) show less saturated and pinker than in the
  photo. Undoing that needs `COLOR_CORRECTION_MODE_TRANSFORM_MATRIX` with a wide-gamut matrix, which needs AWB off
  (our own white balance). The preview also runs Google's HDRnet (`dumpsys media.camera` use case), not switchable.
- **Viewfinder calibration** (`previewScales3`, per side + lens): each lens's preview has its own gain vs the raw
  (Pixel 9 Pro: selfie ≈ 0.5, W ≈ 0.5–0.8, T3 ≈ 3.8). The first shot on a lens takes the full correction, later ones
  move halfway (in stops), estimated against the gain in use at that shot's shutter (back-to-back shots). A lens with no
  calibration is metered from one silent raw frame of the still request ~0.3 s after its first analysed viewfinder frame (off the main thread)
  (`CameraViewModel.meterRawIfUncalibrated` → `CameraController.meterRaw` → `capture/RawMeter.kt`: centre box, 8 px
  cells, LibRaw's normalisation; not for max-res lenses). Galaxy Tab S11 Ultra (SM-X936B) W: preview ~4.4 stops above
  the raw (boost range fixed at 100, so it isn't reported), scale ≈ 0.045; the per-shot correction is clamped to ×64. Checked on the
  phone: second shot within 1% (FW 0.995, T3 1.007). Same-scene shots vary ±0.3 stop (scene, AE).
- **Low light:** preview AE target fps [30, 30] (viewfinder 31 fps indoors instead of 18); the still request uses
  AE with [15, 30] and the camera itself moves its post-raw boost into exposure time (preview 1/30 s ISO 1410 boost
  2.39 → still 1/15 s ISO 1410 boost 1.2): raws as clean as before. The viewfinder predicts that with
  `CameraController.stillGain` (min(1/15 s ÷ preview time, boost) when the preview sits at the cap). A manual-exposure
  still keeping t×ISO was tried first and came out a stop dark (boost isn't in the raw) — don't.
- **Shot speed (Pixel 9 Pro, W, warm, debug build):** 4.4 s → 2.8–3.0 s; selfie ≈ 2.1 s. Per stage now: capture +
  DNG write 0.35, LibRaw unpack 0.07 + AHD demosaic 0.7–0.9 (OpenMP), convert + orient 0.33 (orientation fused into the
  conversion; ARM64 hardware float→half, bit-identical), small copies 0.2, skin detection 0 when the camera saw no face
  (else ~0.45 warm), GPU develop 0.5 (16-bit readback: the Pixel's preferred RGBA_INTEGER/UNSIGNED_SHORT), native
  downscale 0.2, jpegli 0.2. Back-to-back shots overlap (decode of the next during the GPU develop + JPEG, see
  ShotSaver); jpegli writes the EXIF APP1 itself (`JpegNative.writeExif`, `ExifWriter.jpegApp1Payload`) instead of
  ExifInterface rewriting the finished JPEG. Develop thread at normal priority (nice 5 gained nothing for the viewfinder: its GL
  thread needs ~1.7 ms/frame).
- Camera grain: `ShaderParams.from(grainSizeScale = 0.5, grainStrength = …)` (defaults 1 elsewhere). Half-size
  grain is mostly averaged away by the 3000 px area downscale (simulated with the shader's grain: std 0.83 -> 0.62), so
  Camera raises it ×1.34 for small photos, ×1 at full size (point-sampled, no loss). `uGrainSize` = geometry grain size
  × scale, so the 1-output-pixel floor halves too.
- Camera metering: `SceneAnalyzer.analyze(meter = MeterArea.Centre(0.5))` takes `key` and `p98` (what sets exposure)
  from the centre box only; other stats stay whole-frame (null = Auto's centre-weighted whole frame). Camera2 AE gets
  the same box as `CONTROL_AE_REGIONS`. While focus is locked by a tap both meter `MeterArea.Spot` (16% of the short
  side, shifted inside the frame): the live develop at the viewfinder point, the shot at that point turned by the
  device rotation (`Spot.turned`; iOS uses `DeviceOrientationTracker` / CoreMotion gravity, shared with still capture and video), since the photo is level and the viewfinder is
  portrait. The front camera's preview crop isn't applied to the shot's spot (a few % off). Ports: `MeterArea.kt/.swift/.ts`.
- Denoise coarse stage: `uDenoiseWide` = (denoise − 65) / 35 (`ShaderParams.wideDenoise`); luma 5×5 at stride 3,
  chroma 7×7 at stride 6 (18 px), range weights against the fine result. The sparse stages' taps are **jittered** per
  pixel (`jitteredTap`: a random point of each cell, hashed from the full-res pixel, centre tap fixed, cells shrunk to
  keep the old radius): on a fixed lattice the leftover chroma repeated every 6 px (blocky high-ISO colour noise).
  After the 18 px chroma stage, a 7×7 stage on `uBase` (512 px, ~16 px/texel on 50 MP; stride 1: stride 2 drew a grid) takes the coarsest colour
  blotches (skipped when `uBaseTexel` is 1, i.e. no base bound); chroma only.
  Both coarse colour stages are **gated**: each moves the colour only while its change is under ~0.35 × the slider's
  sigma (flat-topped `exp(-g²)`); without it they averaged irises into the skin (blue-grey eyes turned brown).
  Luma and chroma are separate
  (`uDenoise`/`uDenoiseWide` vs `uColorDenoise`/`uColorDenoiseWide`): `DevelopParams.colorDenoise` is nullable, null =
  follows `denoise` (`effectiveColorDenoise`), so Auto, Camera, AutoTone and pre-split edits/presets need no change; only
  Pro's Color denoise slider sets it (moving Luma pins it). A Detail preset without `colorDenoise` decodes it as null.
  With both equal the shader output is the old single denoise. Needs `WIDE_DENOISE_MARGIN` (20) source
  pixels: `ShaderParams.spatialMargin` and PhotoSession's zoom margin include it. Camera's high-ISO curve
  (`highIsoDenoise`, by ISO × noise scale) pushes up to 100.
- **Wavelet denoise pre-pass** (2026-10-24, all platforms; `gl/WaveletDenoise.kt/.ts`, `metal/WaveletDenoise.swift`,
  passes `shaders/denoise_*.frag` + `denoise.vert`, hand-ported to Metal at the end of `Helpers.metal`: keep in step):
  renders a denoised copy of the input texture before the develop shader, which then runs with `uDenoisePre` 1 (luma
  stages skipped, chroma stages only). sqrt(x + c) domain, luma = mean, **ratio chroma** (c − L)/(L + 0.02); B3 à
  trous, 5 levels at full res (strides 1..16, `MARGIN` 64 added to `spatialMargin` and PhotoSession's zoom margin
  whenever denoise > 0); per band a garrote on the **local energy** (3×3 at about the band's spacing; per-coefficient
  thresholds left salt-and-pepper dots), thresholds = slider σ (0.03 × slider) × measured band-noise profile × k,
  then a fixed fraction of each band added back (`LUMA_KEEP`, ~0.35–0.5: the owner's pick, "Grain kept 1.75" in the
  web comparison); chroma kept ≥ luma's factor (luma guard). Full-res bands 0–1 of chroma are left to the shader's
  ratio-chroma bilateral (`FINE_CHROMA_BANDS`): shrunk in the wavelet, the dim channels under coloured light (what a
  mono LUT shows) were wiped. On a downscaled texture band j = full-res band j + log2(1/pixelScale), fewer levels.
  Needs float render targets (`GL_EXT_color_buffer_float`; logged as "wavelet denoise off" without, then the shader
  denoises alone); Metal always. Cached by source texture + strength, so other sliders don't re-run it. Not in the
  viewfinders (shots get it via OffscreenDeveloper). Findings behind it (DSCF2244 GFX ISO 1000 wall, DSCF1705 ISO
  6400 blue light + mono LUT, A7 III / Pixel crops): the old bilateral kept 39% of the finest band but 83–88% of
  bands 2–4 → blotchy mottle; camera noise is correlated (coarse bands 1.5× luma, 2–4× chroma of white noise:
  `LUMA_PROFILE`/`CHROMA_PROFILE`); near black read noise dominates (std equal across channels on the wall), sqrt(x)
  turned it into dark dots → c = (12σ)², thresholds scaled by the transform's slope there (min ½). A per-image
  variance = a·x + b fit for c was tried and dropped (underestimated b on demosaiced data, unstable across files).
  Plain difference chroma made a mono LUT under blue light blotchy even with chroma-only denoise: chroma is ratio
  everywhere now (`chromaOf` in develop.glsl). Auto's measured slider constants (2000/2600, ×0.8) were tuned on the
  old filter: retune from the owner's batches if needed. Comparison harness used: playwright export crops through
  `PhotoSession.export` + contrast-stretched montages (scratch, not in the repo); Vite needed a restart after every
  shader or module edit (stale `?t=` copies, see the web traps).
- `ViewfinderRenderer`: pass 1 and the readback must run even before the first params arrive (the first params
  come from the first readback); only pass 2 waits for params.
- Compose text on a plain black `Box` is black (no `Surface` → default content colour): Camera wraps its screen in a `Surface`.
- **Hot pixels** (`removeHotPixels` in `decoder_libraw.cpp`, between `unpack()` and `dcraw_process()`, on
  `rawdata.raw_image`; DNG SDK path and linear raws untouched). Traps found tuning it on `DSCF3079.RAF` (GFX 50R, ISO
  6400) and the Canon G9 CR2s: LibRaw numbers the second green 3 — merge it with 1 or diagonal hair detail looks hot;
  compare spill into adjacent photosites white balanced (raw R/B ≈ half of G) with the noise margin scaled too; the
  spill background must be the ring's lower median (a 2–3 px specular lights the ring); allow exactly one raised
  neighbour (GFX warm pixels are mostly vertical pairs) — a lower-median spill rule ate asymmetric earring highlights.
  Check: fixes repeat at the same sensor positions across shots from one body (109 shared between the two GFX files).
  The log line `LibRaw decode: … hot pixels N in M ms` (tag `RawBoy`) shows the count.
- **Column defects** (`removeColumnDefects`, `decoder_libraw.cpp`, before `removeHotPixels`): Bayer only. Pentax 645D
  (`.raw/pentax/`, in-camera DNG 1.1, no opcodes, so the DNG SDK wouldn't fix them either) has two red half-columns,
  visible x 2347 from row 715 and x 4195 from row ~1881, +17–19 DN to the bottom edge. Its masked margins (raw x < 48,
  > 7376) are full of "defective" columns; they're outside the visible area. Columns two away read ≈ −offset/2 (their
  reference includes the bad one): the ghost check drops them. The run's ends are refined to the row (a block-level
  start missed ~150 rows).
- DNG SDK build: XMP toolkit is omitted; `dng_jxl.cpp` is patched at configure time to guard two XMP uses.
- **DNG embedded preview orientation** (2026-11-27): IFD0's `Orientation` tag (274) applies to both the raw SubIFD and every embedded preview IFD. Embedding an already-upright JPEG preview makes viewers (Google Photos, Android Gallery, etc.) apply IFD0 `Orientation` a second time, turning portrait RAWs sideways and reverse-landscape RAWs upside down. Inverse-orient the preview pixels back into sensor orientation (`PreviewOrientation.inverse(image.lens.orientation)` in `Exporter.exportJpegBytes`/`exportJpegData` and `ShotSaver`/`CameraViewModel.makePreviewJpeg`), and re-apply `image.lens.orientation` when building the viewfinder shutter thumbnail from the preview bytes.

## Conventions

- Match surrounding code: KDoc on public types, short comments explaining *why*. No new dependencies
  without a reason; prefer extending existing modules.
- Slider values live in `DevelopParams` in user units (−100..100 etc.); conversion to shader units is in
  `ShaderParams.from`. Every new slider needs: default, Controls entry, ShaderParams mapping, and a decision
  on carry-over (edits carry to the next photo; rotation/straighten/crop don't; WB only if changed), and on
  presets (add it to a `PresetGroup` in `Presets.kt` and `Presets.ts`, plus the field mapping in `Presets.kt`).
- Defaults must leave the image untouched (identity), and resets via double-tap must work.
- GPL projects (darktable, spektrafilm) are inspiration only, for every app: reimplement the
  method, never copy or port code, and never add GPL code to this repository. All apps are under RawBoy's PolyForm
  Shield licence (`LICENSE.md`).
- LibRaw is used under the CDDL 1.0, unmodified: never patch its sources (a
  modified LibRaw file would have to be published); work around it in our own files, as `decoder_libraw.cpp` does.
- spektrafilm LUTs are CC BY-SA 4.0: keep `luts/spektrafilm/SPEKTRAFILM_LICENSE.txt` unmodified and the LUT creator's
  `.cube` headers intact, record RawBoy's changes in `CHANGELOG.txt` (written by the generator), and don't use the
  name "spektrafilm" in app branding (factual credit only, as RawBoy Camera's Settings does).
- **Low-RAM gate** (Android, 2026-12-03, `docs/low-ram.md`): `engine/.../device/DeviceMemory.kt`; a new memory-heavy feature (hundreds of MB beyond the photo) checks `DeviceMemory.heavyFeatures` in its UI, and Camera's `effectiveFor` forces it off.
- **Camera features doc:** whenever a camera feature is added, changed, removed or ported between Android and iOS, update `docs/features-camera.md` in the same change (the feature row, the Android/iOS marks, and the "What iOS lacks" list), as well as `docs/camera.md`.
- **Camera translations:** whenever user-visible text is added or changed in the Android camera (anything passed through `tr("...")`), add or update its Ukrainian line in `StringsUk.kt` in the same change, and keep `StringsTest` passing. iOS isn't translated yet; a future iOS String Catalog needs the same treatment.
- **iOS Camera look: FigCraft first.** A change to how RawBoy Camera on iOS (`ios/Camera`) looks (new screen, new component, changed visuals) goes into `design/ios-camera/RawBoy PhotoCam.figcraft` first, then into the code; update the PNG exports and the README there too (`design/ios-camera/README.md`, setup in `FIGCRAFT_SETUP.md`). Not needed for bug fixes, crashes, heat, texts or anything that doesn't change the look, nor for Android and the other apps. Ask before editing the `.figcraft`: git can't merge it.
  Design-system rules: a new or changed control is first a component (or variant) on page 00 Design System, and screens use instances of it (no one-off copies or loose layers); fills, strokes and radii are bound to the RB Tokens variables, text to the RB text styles; values match the code; the touch target is at least 44 × 44 pt (a component may draw a smaller visible part). Layout, colour and gesture rules are on page 08 UX principles (locks and a chosen value yellow, manual white, auto grey; as little on the picture as possible). No photos of people; delete rejected variants. After editing run `design.audit` on the changed layers and fix what the change added.
- **Features doc:** whenever a feature of Pro, Auto, Browse, Packer or Desktop is added, changed, removed or ported between platforms, update `docs/features.md` (the feature row and the platform marks) in the same change.
- **Changelog:** for each user-visible change, add a new file `changelog/YYYY-MM-DD-<short-slug>.md` (lowercase kebab-case slug, same entry format as `CHANGELOG.md`: bold heading `**Title (platforms, YYYY-MM-DD)**`, blank line, `- ` bullets; see `changelog/README.md`) — **never prepend to `CHANGELOG.md` in a PR**, so parallel PRs do not conflict. Run `node tools/changelog/rollup.mjs --check` to validate, and `node tools/changelog/rollup.mjs` to fold pending fragments into `CHANGELOG.md` periodically.
- Update the docs with each user-visible change: the app's page in `docs/` (RawBoy's controls table is `docs/rawboy.md`) and a new fragment in `changelog/`. The owner commits.
- `UI.md` is the backlog of UI proposals not done yet (from the 2026-10-17 review); remove an item when it lands.
