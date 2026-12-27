# Android porting notes: what the iOS Camera has that Android Camera should get

Written 2026-12-19 against branch `claude/camera-all-in-one` (iOS Camera work of 14-19 December 2026). This is a work
list for an engineer or a coding agent. Nothing here was built or run: the notes come from reading the Android and iOS
sources, the changelog fragments of that branch and `docs/features-camera.md`. Effort sizes are rough: **S** up to a
day, **M** two to five days, **L** one to three weeks.

## How to use this file (for an agent)

1. Read `CLAUDE.md` first. The rules that matter here: GPL code is never copied (darktable, spektrafilm are inspiration
   only); shared code (`engine/`, `shaders/`) changes need the same change in Kotlin, Swift and TypeScript where a port
   exists; the Pixel 9 Pro must not move (`app-camera/src/test/.../platform/TensorLayerTest.kt` pins every Tensor field,
   so a new field is added with a neutral default and left alone in the Tensor layer); every new user-visible Android
   camera string goes through `tr("...")` and gets its Ukrainian line in
   `app-camera/src/main/java/app/rawboy/camera/i18n/StringsUk.kt` (`StringsTest` must pass); every camera feature change
   updates `docs/features-camera.md` and `docs/camera.md`; every user-visible change adds a new
   `changelog/YYYY-MM-DD-<slug>.md` fragment (never edit `CHANGELOG.md`); run only the tests of the changed area.
2. Work item by item, in the order of "Recommended order" at the end. Each item is self-contained and lists: priority,
   effort, the iOS source to read, the Android files to change, the steps, and risks. One item = one branch = one PR.
   Never push to `main`.
3. Use the iOS file as a specification, not as code to translate line by line: the Swift is written against
   AVFoundation, Metal and Vision, the Android side is Camera2, OpenGL ES, MediaPipe and the shared C++ engine.
   Pure-logic files (planners, policies, curves) port almost 1:1 to Kotlin with their tests
   (`ios/EngineTests/*Tests.swift` show the expected numbers).
4. Items marked **needs phone check** are unverified even on the iPhone (the branch says "not yet run on the phone").
   Port their structure, keep their numbers behind named constants, and say in the PR that the numbers are unmeasured.
5. Tools in this repo: the codebase-memory MCP index is the way to navigate; symbol names below are real as of this
   branch. Android builds need JDK 21 and the NDK (see `CLAUDE.md` › Build). No Android build was run for these notes.

## Where Android stands today

- Already at parity with the new iOS work: mirror front camera (Android 2026-12-07), exposure in thirds and swipe on the
  viewfinder, manual ISO / shutter / WB panel, info readout, AE and WB lock, double-tap subject tracking with a lost-subject
  search, idle power saving with the Tripod switch (`IdlePolicy.kt`), heat policy, Settings as short pages, six-topic Help,
  Ukrainian UI, burst merge (Off / Auto / On) with an optional highlight bracket, 5-60 s long exposure (average and
  lighten only), 10-bit video, RAW video, stabilization, Street mode.
- The `claude/camera-all-in-one` branch changes only three Android-visible files, all in the shared C++ decoder:
  `engine/src/main/cpp/clip_plateau.h` (new), `decoder_libraw.cpp`, `rawboy.h`. The new behaviour is off by default
  (`BlackFix.clipPlateau = false`; `pedestal < 0` is a new value Android never passes), so Android renders as before.
- One correction to `docs/features-camera.md`: its "Keep screen on" row says Android has no such setting, but
  `CameraActivity.onCreate` already sets `FLAG_KEEP_SCREEN_ON`.

## Item 1. Long exposure: use the scenarios the C++ already has

- Priority: high. Effort: S-M. Risk: low. Needs phone check: no for the stack, yes for alignment on a handheld shot.
- Why: `engine/src/main/cpp/long_exposure.h` (485 lines) already implements `LongExposureMode` Average, Lighten,
  SigmaClip ("Remove people" and tripod night stacking, about 168 MB at 12 MP), Triple (mean + max + difference),
  `alignMicroShake` (global Bayer-safe translation, 4-level pyramid) and `extendHighlights` (-2 EV tail frames into a
  16-bit linear range, `outputLevels()`). The Android bridge exposes none of it: `LongExposureNative.create(width,
  height, lighten)` calls the legacy two-mode constructor.
- iOS source to read: `ios/Camera/capture/LongExposurePreset.swift` (presets, durations, what each preset turns on),
  `ios/Camera/ui/LongExposureControls.swift`, `ios/Camera/ui/LongExposureResultSheet.swift`,
  `ios/Camera/capture/StabilityAdvisor.swift` (hand-held, braced or tripod from gyro and accelerometer),
  changelog `2026-12-16-ios-camera-long-exposure.md`, `2026-12-16-long-exposure-controls.md`.
- Android files: `engine/src/main/cpp/jni_bridge.cpp` (`Java_app_rawboy_raw_LongExposureNative_create`, line ~605),
  `engine/src/main/java/app/rawboy/raw/LongExposureNative.kt`,
  `app-camera/.../capture/CameraController.kt` (`class LongExposure(seconds, lighten, key)` near line 94 and its
  capture loop), `app-camera/.../ShotSaver.kt`, `CameraViewModel.kt`, `ui/CameraScreen.kt` (the long exposure UI),
  `ui/Help.kt`, `i18n/StringsUk.kt`.
- Steps:
  1. Add a JNI `create(width, height, mode, black4, white, noiseScale, noiseOffset, alignMicroShake, extendHighlights)`
     that forwards to the extended constructor; keep the old `create` working. Add a way to read `outputLevels()` when
     `extendHighlights` is on (the result must go through `MaxResDngWriter.LevelsOverride`, as the highlight bracket does).
  2. Replace `lighten: Boolean` in `LongExposure` with a preset enum: Water (Average), Trails (Lighten), Sky
     (Triple or Lighten with alignment), Remove people (SigmaClip), Night steady (SigmaClip + alignment).
  3. Fix exposure and white balance for the whole take (iOS did the same for video long exposures,
     `2026-12-19-long-exposure-video-hold.md`): AE and AWB off after the first metering, so headlights do not make the
     picture pump.
  4. Gate SigmaClip and extended highlights on `DeviceMemory.heavyFeatures`; fall back to Average on small phones.
  5. UI: a preset capsule beside the stock name as on iOS; a short hand-held note when the gyro says the phone is in the
     hand (reuse `engine/.../motion/MotionSensors.kt`, already used by `CameraViewModel`).
  6. Strings, docs, changelog, `docs/features-camera.md` row "Long exposure".
- The iOS video route (Water and Night trails from 30 fps video into a linear DNG) is not needed: Android stacks RAW
  frames directly, which is the better quality path.
- Tests: `tools/burst_merge` style host test for the new constructor arguments; Kotlin unit test for the preset table.
- License: own code. Stacking is plain statistics; no GPL code involved.

## Item 2. Decoder flags: blown lamps stay white, deep shadows keep their noise

- Priority: high. Effort: S. Risk: low if the Pixel is left alone. Needs phone check: yes (Pixel must not change).
- iOS source: `engine/src/main/cpp/clip_plateau.h` (already shared), the diff of `decoder_libraw.cpp` and `rawboy.h`
  in this branch, changelog `2026-12-19-ios-camera-neutral-blown-white.md`, `2026-12-19-ios-camera-deep-shadow-black.md`,
  host test `tools/clip_plateau/run.sh`.
- What it does: merged or bracketed shots clip every channel at one lower raw level, which white balance turns magenta;
  the decoder now finds each channel's real clip from the pixels (a pile of equal values with nothing above it) on CFA
  raws and blends blown pixels to neutral. `BlackFix.pedestal < 0` sizes the below-black pedestal from the file's range
  (0.25 %, 2..64 DN) instead of a per-model number, so deep noise is kept rather than clipped and then tinted.
- Android files: `engine/src/main/java/app/rawboy/raw/BlackFix.kt` (a Kotlin mirror of the C++ struct: add
  `clipPlateau`, and relax `require(pedestal >= 0f)` to allow `-1`), the JNI that builds the C++ `BlackFix`,
  `app-camera/.../platform/CameraPlatform.kt` (`StillProfile`: add `clipPlateau` and use `blackPedestal = -1` as new
  fields with the neutral default), `app-camera/.../ShotDevelop.kt` (`blackFix(still, cameraId, iso)`: also return a
  non-`LIBRAW` value when `clipPlateau` is set), `ShotSaver.kt` (`decodeBlackFix`).
- Steps: 1) plumb `clipPlateau` through Kotlin and JNI; 2) turn it on for merged bursts and highlight-bracket shots
  only, in the neutral and unknown-chip layers; 3) turn `pedestal = -1` on for unknown chips; 4) leave
  `platform/tensor/` untouched and run `TensorLayerTest`; 5) compare a Pixel 9 Pro shot before and after (must be
  identical) and an OnePlus 11 night burst with a lamp.
- License: own code.

## Item 3. Settings that explain themselves, and one "How to use" page

- Priority: medium. Effort: S-M. Risk: low. Needs phone check: no.
- iOS source: `ios/Camera/ui/SettingsSheet.swift` (`captioned`), `ios/Camera/ui/Help.swift` (`HowToUsePage`), changelog
  `2026-12-19-ios-camera-settings-captions.md`, design page
  `design/ios-camera/screens/16-settings.png`.
- Android files: `app-camera/.../ui/CameraScreen.kt` (`SettingsPage` ~line 3128, `SettingsPageHeader`),
  `ui/Help.kt` (`CameraHelpTopics` ~line 202), `i18n/StringsUk.kt`.
- Steps: a grey caption row under each setting (one short sentence); collapse the six Help topics into a single "How to
  use" page of gestures inside Settings; keep version, licences and Ko-fi in About; Ukrainian lines for every caption.
- License: own text.

## Item 4. Tiered notices

- Priority: medium. Effort: S-M. Risk: low. Needs phone check: no.
- iOS source: `ios/Engine/app/rawboy/view/Notices.swift` (shared by Pro, Auto and Camera), `RecordingGuard.swift`.
- Rule (Alex's design-system decision): one notification zone at the top, three levels. Info disappears by itself; a
  warning stays while its cause lasts; a critical card stays until the user taps the cross or Retry; a repeat shows an
  indicator icon.
- Android today: separate pieces (`LowRamNotice` in `ui/CameraScreen.kt` ~line 4330, the "N unsaved, Retry" chip, heat
  pill, short notes). Steps: one `Notice` model (level, text key, action) in the view model and one composable that
  renders the top zone; move the existing messages onto it one by one.

## Item 5. Small interface items

- Priority: low. Effort: S each. Needs phone check: no.
- Free-space widget on the viewfinder in video: iOS `ios/Camera/ui/FreeSpaceWidget.swift`; Android already measures free
  space in `capture/RecordingVitals.kt` and `ThermalLadder`.
- Swipe down on the manual panel closes it: iOS `CameraScreen.swift` (`closePanel`); Android `ui/ManualPanel.kt`.
- Active format line under Video settings ("1080p · 30 fps · HEVC 10-bit"): iOS `SettingsSheet.swift`; Android
  `ui/CameraScreen.kt` video settings page, data from `capture/VideoPolicy.kt` and `VideoProbe.kt`.
- FX quick panel (light leak on/off and frequency, short-side sprockets, frame): iOS `ios/Camera/ui/FxPanel.swift`;
  Android has these only in Settings and the top bar.
- Disk and memory bound for the saved-shot queue (iOS `capture/UnsavedStore.swift`, `PhotoSaver.swift`): Android
  `UnsavedShots.kt` retries and recovers but does not bound the queue by count or free space.

## Item 6. DR: highlight protection (Off / Auto / +1 / +2 EV)

- Priority: medium. Effort: M (plus M for local tone, see item 10). Needs phone check: yes, the Auto thresholds are
  "tuned on paper" on iOS. Port after the owner confirms the iOS behaviour on the iPhone.
- iOS source: `ios/Camera/capture/DrAuto.swift` (pure: share of near-white pixels, scene range, hysteresis, 4-frame
  dwell, Off in low light, small very bright spot rule), `DrCurve.swift` (Highlights -20, Shadows -5, Contrast +2 per
  EV applied), `DrBurstPlan.swift` (base frames normal, two tail frames at -DR EV), `ExposureProgram.swift`
  (`HighlightProtection`), `ios/Camera/ui/ManualPanel.swift` (DR column and the quick pill), tests
  `ios/EngineTests/DrAutoTests.swift`, `DrCurveTests.swift`, changelog `2026-12-19-ios-camera-dr-*.md`.
- Android has the machinery: `capture/ExposureProgram.kt` (manual program), `Still.compensationEv` (what reached the
  raw, taken out by the develop), `captureHighlightBracketFrames` and `MaxResDngWriter.LevelsOverride` (a merged DNG with
  extended `BaselineExposure`), `engine/.../gl/ViewfinderBase.kt` (the 512 px readback for scene stats).
- Steps: 1) port the three pure files to Kotlin with tests; 2) a DR setting and the manual panel column; 3) single shots:
  underexpose by the applied level through the manual program, patch the DNG's `BaselineExposure`, lift the develop back
  and apply the curve; 4) bursts: enable the highlight bracket at the DR level instead of a separate path; 5) strings,
  docs, changelog.
- Caveat: the Pixel's AE already protects highlights (`CLAUDE.md`, exposure section), so the gain is smaller there; the
  value is on phones whose AE blows highlights (OnePlus, Samsung).
- License: own numbers; do not copy another camera's curve.

## Item 7. Burst merge that follows hand shake

- Priority: medium. Effort: M. Needs phone check: yes.
- iOS source: `ios/Camera/capture/BurstMotion.swift` (`BurstMotionMeter`, `BurstFrameFilter`: smear = rate x exposure x
  focal length in raw pixels; shorter and more frames at the same light when the hand shakes; the steadiest of the first
  frames is the reference; a late frame smeared far more than the reference is dropped), `BurstCapturePlan.swift`,
  changelog `2026-12-19-ios-burst-motion-inputs.md`.
- Android files: `capture/CameraController.kt` (`burstDng` ~line 2901, `zslBurstDng` ~2748), `engine/src/main/cpp/
  burst_merge.*` (`BurstMerger` streams frames in arrival order and needs the reference first), `engine/.../raw/
  BurstNative.kt`, `engine/.../motion/MotionSensors.kt` (gyro already read at 100+ Hz for video motion data).
- Steps: 1) log gyro rate during the burst; 2) choose frame count and exposure per frame from the smear estimate through
  `ExposureProgram`; 3) hold back 2-3 frames to pick the reference (about 50-75 MB more native memory at 12 MP: check
  `DeviceMemory` and `CameraViewModel.merging`); 4) skip a badly smeared frame; 5) host test in `tools/burst_merge`.

## Item 8. Night photo

- Priority: medium. Effort: L. Needs phone check: yes (not checked on an iPhone either). Depends on item 7's gyro plan.
- iOS source: `ios/Camera/capture/NightPlan.swift` (modes Off / Auto / 2 s / 4 s / 8 s; frames, frame duration and ISO
  from the hold: hand-held 1/15 s x 6, braced 1/8 s x 8, tripod 1 s x 8; hand-held in the dark may shorten a frame by one
  stop with up to 16 frames and shows "Dark: prop the phone"), `StabilityAdvisor.swift`, `ios/Camera/ui/NightControls.swift`,
  changelog `2026-12-19-camera-night-photo.md`, `2026-12-19-night-dark-handheld.md`.
- Android today: Auto merge in low light, frames at the exposure AE chose (still request AE range 15-30 fps, so about
  1/15 s at most). Longer frames at a lower ISO with the metered light kept are the missing piece.
- Android files: `capture/ExposureProgram.kt` (time up to `maxStillExposureNs`), `CameraController.burstDng(program =
  ...)`, `ui/CameraScreen.kt` (capsule beside the stock name), `CameraSettings.kt`, `StringsUk.kt`.
- Steps: port `NightPlan` and the hold classifier as pure Kotlin with tests; capture N identical manual frames with the
  planned time and ISO; verify the merge aligns longer, more blurred frames; add the capsule, the info message and docs.
  The result is the third-party-app route to a night mode, since Camera2 apps do not get the phone's own Night Sight.

## Item 9. Quick timelapse

- Priority: low-medium. Effort: M for a minimal version, L with effects. Needs phone check: yes.
- iOS source: `ios/Camera/timelapse/` (`TimelapsePackage`, `TimelapseRender`, `TimelapseEditorModel`,
  `TimelapseEditorView`, `TimelapseFrames`, `TimelapseFilm`, `TimelapseStabilizer`, `TimelapseGalleryGrid`),
  `ios/Camera/ui/FreeSpaceWidget.swift`, changelog `2026-12-19-ios-camera-quick-timelapse.md`,
  `2026-12-19-ios-camera-timelapse-effects.md`, design `design/ios-camera/screens/22-timelapse.png`.
- iOS behaviour: a fourth mode TIMELAPSE; records the viewfinder as video without sound, up to 5 minutes, stops under
  1 GB free, on critical heat or low battery; a take is one package in the app (never the gallery); an editor with speed
  2x-30x, trim, loop, crop 9:16 / 1:1 / 4:5, export MP4 to the gallery, GIF (up to 30 s, about 8 MB), share, original;
  effects Boomerang, Film, Stabilize, Blur.
- Android parts to reuse: `capture/VideoRecorder.kt` and `MediaCodec` / `MediaMuxer`, `engine/.../stab/*` and
  `Stabilizer` (Stabilize), the viewfinder's film look baked into video (Film), `capture/RecordingVitals.kt` and
  `ThermalPolicy` (stop rules), `export/TiffWriter.kt` has an LZW coder to start a GIF encoder from.
- Steps (minimal): mode strip entry; record video without audio; a package folder with a manifest; an editor with speed,
  trim, loop and crop; MP4 export to `MediaStore`; the free-space widget. Effects and GIF second. A long RAW interval
  timelapse is on both platforms now.
- Done 2026-12-27: the TIMELAPSE mode with the long series (RAW or JPEG), its editor, exports (MP4, GIF, originals) and the Timelapses page
  (`app-camera/.../timelapse/`, unchecked on a phone). Not ported: the Quick timelapse above with its effects.

## Item 10. ISO and shutter by hand in ISP video

- Priority: low. Effort: S-M. Needs phone check: yes.
- iOS source: `ios/Camera/capture/VideoExposure.swift` (`ShutterAngle`, `AutoIso`), `CameraViewModel.setByHand`.
- Android today: RAW video takes ISO and shutter (`CameraViewModel.manualExposureRange`, `DialMath.VIDEO_ANGLE_PRESETS`);
  ISP video does not. Steps: allow manual `CONTROL_AE_MODE_OFF` in the `TEMPLATE_RECORD` session where the phone allows
  it, flicker-safe shutter angles, auto ISO under a held shutter.

## Item 11. Local tone (defer)

- Priority: low, defer. Effort: L. Needs phone check: yes, and experimental on iOS.
- iOS source: `ios/Engine/app/rawboy/metal/LocalTone.swift` (96-cell edge-aware gain map from the 512 px copy, lift up to
  +1 EV in dark regions, cut up to -0.5 EV in bright ones, scaled by DR/2, shots only), `Helpers.metal` (15 lines),
  `ios/EngineTests/LocalToneTests.swift`.
- Trap on Android: all 16 texture units are in use (`CLAUDE.md`, texture units). It needs its own pre-pass before the
  develop, the way the wavelet denoise runs, not a new sampler in `develop.glsl`. Do it only after item 6 and after the
  iOS result is confirmed.

## Item 12. Shadow desaturation (optional)

- Priority: low. Effort: S. Needs phone check: yes.
- iOS source: `rb_shadow_desaturate` in `ios/native/rawboy_native.cpp` (colour fades to grey within about 8x the
  measured noise of the darkest part), `RawImage.desaturateShadows`, changelog `2026-12-19-ios-camera-shadow-desat.md`.
  It is iOS-only C++ today; to use it on Android move it to `engine/src/main/cpp` and call it from the shot develop.
  Port only if Android night shots show blue or green shadows after item 2.

## Item 13. Photo editor in the gallery (iOS, December 2026)

- Priority: high. Effort: L, best done in the stages below. Needs phone check: yes.
- Added 2026-12-25. As above, nothing here was built or run on Android.
- Done 2026-12-27: all of it, with Export, Only in RawBoy, Keep and Reject (`app-camera/.../edit/`, `gallery/`; unchecked on a phone). Left out:
  Display P3 (`wideColor`, `wideFilm`), more than 4 local edits, an export queue that outlives the app.
  Also left out: `retouch/FaceSkin.swift` (the iPhone camera's Skin even, Redness, Lines and Shine). Android runs `PortraitRetouch` on each face
  for these (`retouch/FaceWork.kt`), so the four can look different at the same value. Port it if the retouch looks weaker on a phone. The table below says what the other apps
  on Android and the web do with the shared parts.
- What it is: **Edit** in the iOS gallery, with Look, Adjust, Retouch and Crop. User side: `docs/camera.md`; feature rows:
  `docs/features-camera.md`; screens and rules: `design/ios-camera/40-editor-simpler-spec.md`.
- iOS source: `ios/Camera/edit/` (screens, store, export, presets), `ios/Camera/gallery/`, engine `session/WorkingCopy.swift`
  (a small copy of the photo the screen is drawn from) and the files named below.

What is new in the shared parts, and what Android and the web do with it today (RawBoy Camera on Android renders all of them but the first three):

| Part | Where | Android and web today, outside RawBoy Camera |
|---|---|---|
| Recipe marks `wideColor`, `wideFilm`, `labSaturation` | `DevelopParams.swift`, `shaders/wide_color.glsl` | Not read, sRGB as before. A photo without the marks must look as it always did, so a port has to keep them off for old photos |
| Display P3 film tables | `ios/luts/spektrafilm_p3/` | Not used. They go with `wideFilm` only |
| Up to 16 mask layers | `Masks.maxLayers`, `MAX_LAYERS` (set to 16 by `ios/shaders/gen.sh`) | 4, the default in `develop.glsl`. An XMP from the iPhone can hold more; check what is dropped |
| Levels and curves, RGB, luma and Lab | `Tone.swift`, `shaders/tone.glsl` | Not rendered |
| Last step over film and effects | `Finish.swift`, `shaders/finish.glsl` | Not rendered |
| Halation of its own (`filmHalo`) | `metal/FilmHalo.swift`, `shaders/film_halo.glsl` | Not rendered. Film's own small halation is unchanged |
| Retouch of each face, eyes and teeth (`faces`) | `FaceRetouch.swift`, `retouch/FaceRetouchMap.swift` | Not rendered. The portrait sliders are unchanged |
| Film frame and date over an edited RAW (`imprint`) | `Imprint.swift`, `metal/ImprintPass.swift` | Not in edits files, only in the camera's own record |
| Capture record in the DNG, private tag 55221 | `CaptureRecipe.swift`, `DngTags` in `session/RenderContext.swift` | Not read or written. Other apps skip the tag. The raw data is not touched |
| Denoise blur taken across, then down | `Helpers.metal`, `WaveletDenoise.swift` | Still 25 reads per level; the same split should work there |

Suggested stages: a read-only port of the record and marks first, then light and colour with autosave and revert, then
films and effects, masks, retouch, and export last.

## Not worth porting

- Everything that rests on Apple frameworks or iOS 26-27 APIs: finding and naming the object under a double tap
  (`ObjectFinder.swift`, `SubjectPick.swift`, `VisionSubjects.swift`), the lens smudge warning, Camera Control, ProRAW
  and Display P3 HEIF for cameras without RAW.
- Sharp subject in burst merge and in long exposure (`BurstSubjectMask.swift`, `LongExposurePersonMask.swift`,
  `LongExposureSubject.swift`): they need a person instance mask from Vision. Android could use MediaPipe segmentation
  (already in the project), but it is large and still unverified on the iPhone.
- The iOS video route for long exposure (Metal accumulator over video frames) and Instant capture (Android has
  Street mode and the ZSL ring).

## Recommended order

1. Item 2 (decoder flags) and item 1 (long exposure): a week together, most of the gain, low risk.
2. Items 3, 4, 5: interface work, can run in parallel with anything.
3. After the iOS behaviour is confirmed on the iPhone: item 6 (DR), item 7 (burst with gyro), item 8 (Night).
4. The rest of item 9 (Quick timelapse) and item 10 (video exposure) when video is next on the list.
5. Items 11 and 12 only if photos show the need.

## Checklist for each port

- Neutral default for every new field; the Tensor layer unchanged; `TensorLayerTest` and `StringsTest` pass.
- `docs/features-camera.md` row and the "What iOS lacks that Android has" list updated; `docs/camera.md` section updated.
- `changelog/` fragment added; `node tools/changelog/rollup.mjs --check` passes.
- No GPL code, no photos of people in the repository, no debug-only files.
- The PR says which numbers are unmeasured and which phones it was tried on.
