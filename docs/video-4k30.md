# RawBoy Camera: 4K30 video on Android (plan)

> **Status (2026-11-29):** plan only, no code yet. Written from reading the current video code
> (`capture/VideoRecorder.kt`, `capture/VideoProbe.kt`, `gl/VideoOutput.kt`, `gl/ViewfinderRenderer.kt`,
> `capture/CameraController.kt`, `CameraViewModel.kt`). **Nothing here was run on a phone**: frame times, heat and
> bitrates are estimates to be measured on the Pixel 9 Pro in the spike (step 0) before the rest is built.

Scope: a **4K (3840 × 2160) 30 fps** choice for RawBoy Camera's video mode on Android, with the look baked in exactly
as 1080p does today. Primary phone: Pixel 9 Pro. The choice is **hidden on phones (and lenses) that can't record it**.
iOS is out of scope (its video runs on a 1080p `activeFormat`; a later port would pick a 4K format the same way).

## Recommendation in one paragraph

Keep today's architecture ("record what the viewfinder shows": the develop pass drawn into the encoder's input
surface), and add a **separate 4K video session**: a 3840 × 2160 PRIV stream for the viewfinder, **no RAW stream**,
[30, 30] fps, HEVC Main at ~45 Mbit/s. Decide whether the phone can do it from four checks that need no recording
(camera stream sizes and frame durations, a hardware HEVC encoder whose performance points cover 4K30, the
manufacturer's own 2160p camcorder profile, and the camera's answer to the session query), then confirm it on the
first real recording (frame rate held). The hard part is not the camera or the encoder (the Pixel's own camera records
4K60) but **our GPU develop at 8.3 MP per frame** (4× today's 1080p) and the heat that comes with it, so the plan starts
with a 2-3 day spike that measures exactly that. 1080p stays the default; 4K is an opt-in in Settings › Video
resolution. Planning figure: **~3.5 weeks** after the spike, if the spike says yes.

## What the pipeline does today (relevant facts)

- **One session for photo and video.** Video mode keeps the photo session: a `SurfaceTexture` preview at the raw's
  aspect, capped at `MAX_PREVIEW_WIDTH` = 1920 (1920 × 1440 on the Pixel's back lenses), plus the RAW `ImageReader`
  (and the raw viewfinder's frames on Tensor). Video mode only changes requests (OIS, AE/WB lock, slower live
  exposure), not streams.
- **The 1080p file is cut out of a 1920 × 1440 stream**: `VideoSink` covers 16:9 (1920 × 1080) from the 4:3 frame, so
  the viewfinder shows darkened bands. Motion data records the whole 1920 × 1440 frame.
- **Render path while recording** (`ViewfinderRenderer.onDrawFrame`): pass 1 linearizes the camera frame into an
  RGBA16F target (mipmapped) at stream size → 512 px base, bloom halo and 64 px tail copies every frame → the develop
  pass runs **once** at encoder size into `videoTurned` (RGBA8) → that texture is turned onto the screen and onto the
  encoder's EGL surface. So the develop already runs at 1:1 encoder pixels; at 4K it runs on 8.3 MP instead of 2.1 MP.
- Known GPU sensitivity: a non-Film look once ran at 12 fps in 1080p video because of the colour-denoise floor's
  coarse taps (video mode now develops with colour denoise 0). Film grain (3 octaves × 4×4 cells) and halation are the
  remaining heavy per-pixel parts.
- **Encoder** (`VideoRecorder.videoCodecOf`): HEVC Main (H.264 High fallback), surface input, VBR, 1 s I-frames, no
  B-frames, `KEY_PRIORITY` 0, bitrate clamped to the codec's range. Portrait files are encoded portrait (1080 × 1920);
  no orientation hint. `VideoQuality` = Low 8 / Optimal 16 / High 24 Mbit/s (Flat 14 / 28 / 38).
- **Encoder surface probe** (`VideoProbe`, `VideoVariant`): STANDARD → OWN_CONTEXT → RECORDABLE_VIEWFINDER →
  SOFTWARE_AVC, remembered per build. The Pixel only uses STANDARD.
- Storage: `MediaStore` `Movies/RawBoy Camera/`, `IS_PENDING` until finished, `MediaMuxer` MP4. **No free-space check
  and no thermal handling** in the video path today (thermal status is only logged by the Qualcomm develop-priority
  note).
- The device report (`report/DeviceReportCollector`) already lists each camera's stream sizes and every H.264/HEVC
  encoder with a "takes 1080p30" line; 4K lines fit there.

## Capture pipeline at 4K

### Camera session (`CameraController`)

| | 1080p (today) | 4K (new) |
|---|---|---|
| Viewfinder stream | PRIV 1920 × 1440 (4:3) | PRIV **3840 × 2160** (16:9) |
| RAW `ImageReader` | yes | **no** |
| Depth / dual pixel, raw viewfinder, ZSL ring | as photo mode | **off** |
| Template | `TEMPLATE_PREVIEW` | `TEMPLATE_RECORD` (`CONTROL_CAPTURE_INTENT_VIDEO_RECORD`) |
| AE target fps | [30, 30] | [30, 30] (else [24, 30]; no range ending in 30 = no 4K) |
| Stabilization | OIS switch only, EIS off | same |

- **Why a 16:9 stream, not 4:3:** a 4:3 stream big enough for a 3840-wide 16:9 cut is ~4000 × 3000 (12 MP): 45% more
  pass-1 pixels for nothing, and PRIV sizes that large are rarely offered at 30 fps. 3840 × 2160 gives encoder pixels
  1:1 with camera pixels (sharpest result, no resampling). Consequence: in 4K mode the viewfinder is 16:9 (no darkened
  bands), as iOS video mode is already.
- **Why no RAW stream:** the mandatory stream combinations guarantee RAW only next to PREVIEW-sized (≤ 1080p) PRIV
  outputs, not a RECORD-sized one; RAW at 30 fps alongside 4K also costs bandwidth and heat for nothing (no stills
  during recording in v1). What depends on the raw in video mode today has to cope: the raw viewfinder (off in 4K),
  `RawMeter` for an uncalibrated lens (use the lens's photo-mode calibration; a lens never calibrated meters as now in
  photo mode before switching), and `previewScales3` (see risk 5).
- **New session per mode.** Switching PHOTO ↔ VIDEO with 4K selected, or 1080p ↔ 4K, restarts the session (~0.5-1 s,
  viewfinder frozen meanwhile, as lens switches do). Photo mode never sees the 4K session.
- **Lenses.** Each `Info` gets `video4kSize: Size?` from the stream map of the camera actually streamed (the physical
  lens's map when a physical lens streams from the logical camera). Pixel 9 Pro: UW, W, 5× T and the selfie should all
  offer it (Google's camera records 4K on all four); to be confirmed from the device report. A lens without it records
  1080p with a one-line note ("4K isn't available on this lens: recording 1080p").
- `FastLensCache` stores lens infos: add the field and bump its version.
- Fallback: if `createCaptureSession` fails for the 4K outputs, restart in the 1080p session, mark the lens
  `4K refused` (same per-build memory as the video probe) and tell the user once.

### Rendering (`ViewfinderRenderer`, `VideoSink`)

- Pass 1 at 3840 × 2160 RGBA16F + mipmaps: ~66 MB written per frame plus the mip chain. Needed: the develop samples
  it 1:1. Not mipmapping is not an option (the 512 px copies are built from the mips).
- Develop pass once at 4K into `videoTurned`, then turned onto the encoder (1:1) and onto the screen. The screen
  draw downsamples 8.3 MP to ~1.3 MP **without mipmaps** (`videoTurned` is not mipmapped): it will shimmer on fine
  detail and grain. Either mipmap `videoTurned` while it is larger than 2× the view, or draw the screen from a
  half-size copy. Small change, measure both.
- **Frame budget:** 33 ms per frame for everything. The spike adds GPU timer queries
  (`GL_EXT_disjoint_timer_query`, where offered) around pass 1, copies, develop and the two blits, logged with the
  existing `RawBoyViewfinder` line, because `DropLog`'s stage times are CPU submission times, not GPU time.
- **If 4K doesn't hold 30 fps with Film on** (the most likely failure), in order of preference:
  1. a cheaper video grain: 2 octaves instead of 3 at 4K (the third octave's cells are under ~1 px at 4K anyway and
     the encoder removes them), or a tiled precomputed grain texture with a per-frame offset;
  2. halation on fewer taps in video (it reads a 512 px copy, so fewer taps barely change the look);
  3. as a last resort, refuse Film looks in 4K on that phone (not wanted: the look is the product).
  Each of these changes the picture, so the owner judges 1080p vs 4K side by side before any lands.
- Frame drops become visible as repeated frames (variable frame rate in the MP4 is fine for players). A **watchdog**
  in the recorder counts frames per second sent to the encoder: under 27 fps over the first 5 s on a phone that
  passed the static checks, it notes "4K slow on this phone/look" in the device report and logcat (not shown to users
  in v1; the spike decides whether it should switch them to 1080p next time).

### Encoder (`VideoRecorder`)

- HEVC Main, 3840 × 2160 @ 30, surface input, VBR, I-frame every 1 s, no B-frames, `KEY_PRIORITY` 0,
  `KEY_OPERATING_RATE` 30. Level left to the codec (3840 × 2160 @ 30 fits HEVC Level 5.0). H.264 fallback only if
  the device has a **hardware** AVC encoder that covers 4K30 (High, Level 5.1); never the software encoder at 4K
  (`SOFTWARE_AVC` variant = 1080p only).
- **Portrait files:** today a portrait file is encoded portrait. Many encoders cap width and height separately
  (e.g. 4096 × 2304), so 2160 × 3840 may be refused where 3840 × 2160 is accepted. At 4K, **always encode landscape
  and set `MediaMuxer.setOrientationHint(90/270)`** when the phone is upright, unless the encoder accepts the portrait
  size (`areSizeAndRateSupported(2160, 3840, 30)`). Players and galleries honour the hint; the 1080p path stays as is.
- **Bitrates** (starting points, to be checked against Google Camera's own 4K30 files with `ffprobe` in the spike):

  | Video quality | 1080p (today) | 4K look | 4K Flat |
  |---|---|---|---|
  | Low | 8 | 25 | 40 |
  | Optimal (default) | 16 | 45 | 70 |
  | High | 24 | 70 | 100 |

  Baked film grain is expensive to encode; that is why the 4K figures sit above the usual 4K30 phone bitrates. All
  clamped to the codec's `bitrateRange`, as today.
- **Encoder surface probe:** unchanged, but the remembered variant is per resolution (`STANDARD@2160`), because a
  driver that takes a 1080p recordable surface may refuse a 4K one. A 4K probe failure doesn't touch the 1080p
  memory.
- Audio unchanged (stereo AAC 48 kHz, 192 kbit/s).

### Storage

- 45 Mbit/s ≈ **340 MB per minute, ~20 GB per hour**; High (70) ≈ 525 MB per minute.
- Before recording: `StorageManager.getAllocatableBytes(UUID_DEFAULT)`; below ~2 GB, 4K doesn't start ("Not enough
  space for 4K: about N min free"), and 1080p is offered instead.
- While recording: check every 5 s; under 500 MB left, stop and finish the file ("Storage full: recording stopped").
  The timer pill shows "≈ N min left" once under 10 minutes.
- **4 GB per file:** at 45 Mbit/s a 4 GB MP4 is ~12 minutes. Whether `MediaMuxer`'s MP4 writer switches to 64-bit
  chunk offsets by itself past 4 GB is **unverified** (it has been a limit on some Android versions). The spike records
  a 15-minute High take (~7.9 GB) and checks it with `ffprobe`. If it breaks: split at ~3.9 GB into `VID_…-2.mp4`
  (new muxer, same encoder, cut at an I-frame) or move to the Media3 muxer.

### Heat and battery

- 4K raises every part of the heat: sensor readout, ISP at 8 MP, 4× GPU work, encoder at 4× pixels, storage writes.
  No number can be given without measuring; Google's camera holds 4K30 for long takes on the Pixel 9 Pro, but it
  doesn't run a film shader per pixel.
- New `ThermalWatch` (shared by 1080p and 4K): `PowerManager.addThermalStatusListener` plus
  `getThermalHeadroom(10)` (API 30+) every 5 s while recording:

  | Status | 4K recording | Starting a new 4K recording |
  |---|---|---|
  | NONE / LIGHT | as is | allowed |
  | MODERATE | screen drawn at half rate or half size; the file untouched | allowed |
  | SEVERE (or headroom ≥ 0.95) | warning pill "Phone is hot" | 1080p instead, with a note |
  | CRITICAL and above (or headroom ≥ 1.0) | stop and finish the file, message | refused |

  The recorded picture never changes mid-clip (a look that loses grain halfway through is worse than a stopped clip).
- Battery: under 5% and not charging, stop and finish the file.
- Logcat `RawBoyVideo`: thermal status, headroom, fps and bitrate every 10 s while recording, so long takes can be
  read back afterwards.

### Interplay with existing video features

| Feature | In 4K v1 |
|---|---|
| Look, Film, B&W, Strength, Exposure, Warmth, stock swipe | yes (that is the point) |
| Flat video | yes, at the 4K Flat bitrates (Apple Log, same tags) |
| Optical stabilization switch | yes |
| AE/WB lock, tap focus, subject tracking | yes (tracking's 320 px copy is resolution independent) |
| Motion data + stabilized copy | **1080p only.** A 4:3 4K frame (3840 × 2880, 11 MP) is over HEVC Level 5's picture size, and the stabilizer renders at source size (4× slower). With motion data on, the resolution row says "1080p with motion data". |
| Raw viewfinder | off (no raw stream) |
| Lens switching while recording | not allowed (as now) |
| Selfie | 4K where its stream map and the checks allow; files mirrored as now |

## Capability detection: hiding 4K where it can't work

One pure function, `capture/VideoCapability.kt`, decides per lens from facts gathered once per process (and cached
with the video probe's per-build key); JVM tests feed it recorded facts from the Pixel 9 Pro and OnePlus 11 device
reports. 4K is offered for a lens only if **all** of these hold:

1. **Camera stream.** The streamed camera's `SCALER_STREAM_CONFIGURATION_MAP` lists 3840 × 2160 for
   `SurfaceTexture`, with `getOutputMinFrameDuration(SurfaceTexture, 3840×2160)` ≤ 33.4 ms, and
   `CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES` has a range ending at 30.
2. **Hardware encoder.** A non-software HEVC encoder (`isHardwareAccelerated`, API 29) whose
   `videoCapabilities.areSizeAndRateSupported(3840, 2160, 30.0)` and, when it lists any,
   `getSupportedPerformancePoints()` covers `PerformancePoint(3840, 2160, 30)`. Performance points are the
   manufacturer's measured claim; `areSizeAndRateSupported` alone is a theoretical limit that many encoders pass and
   then can't sustain. (H.264 hardware encoder with the same checks = the fallback.)
3. **Manufacturer's camcorder profile.** `CamcorderProfile.hasProfile(id, QUALITY_2160P)` for the opened (logical)
   camera id, read through `CamcorderProfile.getAll(id, QUALITY_2160P)` (API 31) for its frame rate and bitrate. This
   says the phone maker validated 4K recording (thermals, bandwidth) on that camera; its bitrate is logged as the
   reference for our table. Ids that aren't numeric or not in the profile table (some physical lenses) inherit their
   logical camera's answer.
4. **Session query.** On Android 15+ where `CameraManager.isCameraDeviceSetupSupported(id)`:
   `getCameraDeviceSetup(id).isSessionConfigurationSupported(…)` for the 4K outputs (with the physical camera id
   set), **without opening the camera**, so Settings can hide the row on first launch. Older systems: the same query
   on the opened `CameraDevice` the first time video mode opens a lens (we already call
   `isSessionConfigurationSupported` there); until then the row is shown only if checks 1-3 pass.
5. **Not a small phone.** `ActivityManager.isLowRamDevice()` false and total memory ≥ 6 GB (the 4K path holds ~200 MB
   of GPU targets and encoder buffers next to the camera).
6. **Phone profile override.** A new `VideoProfile.allow4k: Boolean?` in `platform/` (neutral = `null` = decide from
   the checks, which is today's behaviour since there is no 4K yet). It exists only so a phone that passes the checks
   but fails in practice can be switched off in its maker or model layer without code in shared files. The Tensor layer
   leaves it `null`; `TensorLayerTest` pins that.

Then, at run time: the first 4K recording's encoder-surface probe and fps watchdog (above). A lens that fails either
twice in a row is marked and its row shows "4K: not on this lens".

**Hardware level is deliberately not a gate.** `INFO_SUPPORTED_HARDWARE_LEVEL` says nothing about 4K: LIMITED
devices can stream 4K PRIV and some FULL ones only guarantee it in combinations we don't use. Checks 1 and 4 ask the
camera directly. LEGACY is already excluded (the app needs the RAW capability).

**Where it shows:** Settings › Video gets a **Video resolution** row (1080p / 4K) only when at least one lens passes;
otherwise the row doesn't exist and nothing changes. The video mode pill shows "4K" beside the timer when recording in
4K. The device report gets a "4K video" section: per lens the stream size and min frame duration, the encoder's
performance points, the camcorder profile, the session query's answer, the remembered run-time result.

## UI and docs

- Settings › Video: **Video resolution** 1080p | 4K (default 1080p). Video quality keeps its three names; the
  Mbit/s shown follow the resolution.
- Viewfinder in 4K video mode: 16:9 with no bands; a small "4K" next to the status; notes as listed above.
- Ukrainian lines in `StringsUk.kt` for every new string; `ui/Help.kt`; `docs/camera.md` (Video section);
  `docs/features-camera.md` (row, Android mark, "What iOS lacks"); `docs/camera-platforms.md` (the new profile field
  and report lines); a `changelog/` fragment when it ships.

## Running the spike (step 0)

The spike's code is in debug builds only and changes nothing without its switch.

1. Build and install a debug Camera: `./gradlew -Prawboy.debugIdSuffix=.dev :app-camera:installDebug` (installs next to
   the Play version as `app.rawboy.camera.dev`; drop the suffix to replace the debug build you have).
2. Switch it on: `echo video4k=1 > video-debug.txt && adb push video-debug.txt /sdcard/Android/data/app.rawboy.camera.dev/files/`
   (other `video-debug.txt` keys still work beside it; delete the file to go back to 1080p).
3. Stream the log to a file before recording: `adb logcat -v time -s RawBoyVideo RawBoyViewfinder RawBoy4K RawBoyCamera > 4k.log`.
4. Switch to VIDEO: the camera restarts on a 3840 × 2160 stream with no RAW (`4K: starting the 4K video session`), and
   `RawBoy4K` lists every camera's 4K stream, the 2160p camcorder profiles and each encoder's 4K30 support once.
   Motion data on = the usual 1080p session.
5. Record. While recording, every 5 s `RawBoyViewfinder` logs `GPU ms/frame: linear+copies …, develop …, screen …,
   encoder …` (or `no GL_EXT_disjoint_timer_query`) next to its fps line, and every 10 s `RawBoyVideo` logs
   `vitals t=…: drawn … fps, encoded … fps, … Mbit/s, thermal … headroom(10s) …, battery …`.
6. The runs: 10 min each with a Film stock, a LUT look, B&W and Flat, phone upright and sideways; one 15 min take at
   High (~7.9 GB) for the 4 GB question (`ffprobe` the file); the same scene at 1080p and 4K for framing and brightness;
   and a Google Camera 4K30 file for its bitrate (`ffprobe`).

What the spike leaves out: the screen downsample is not mipmapped (it may shimmer), no free-space or thermal ladder,
no Settings row. A portrait recording the encoder refuses is stored landscape with a 90° rotation (logged).

## Steps and effort

| Step | What | Effort |
|---|---|---|
| 0. Spike (Pixel 9 Pro) | Debug-only `video4k=1` in `video-debug.txt`: 4K session without RAW, 4K encoder, GPU timer queries. Record 10 min with Film (a grainy stock), a LUT look, B&W, Flat; log fps, GPU ms per stage, thermal status/headroom every 10 s; one 15 min High take for the 4 GB question; `ffprobe` Google Camera's 4K30 file for bitrate. **Go / no-go and bitrate table decided here.** | 2-3 d |
| 1. Capability detection | `VideoCapability.kt` + JVM tests, device report section, profile field | 3 d |
| 2. Session | `Info.video4kSize`, 4K session without RAW, mode restarts, fallback to 1080p, `FastLensCache` | 3 d |
| 3. Encoder and file | sizes, landscape + orientation hint, bitrate table, per-resolution probe memory, storage checks, 4 GB handling | 3 d |
| 4. Renderer | 1:1 4K develop, screen downsample without shimmer, fps watchdog, video grain fallback if the spike needs it | 2-4 d |
| 5. Heat | `ThermalWatch` ladder for both resolutions, battery stop | 2 d |
| 6. UI, translations, docs | Settings row, pill, notes, Help, docs, changelog | 2 d |
| 7. Phone testing | every Pixel lens, portrait/landscape, each look family, Flat, OIS on/off, 30 min take, low storage, hot phone (sun), lock-screen camera, call interrupting, OnePlus 11 as the second phone | 3 d |
| **Total** | | **~20-23 d after the spike (≈ 4 weeks with buffer)** |

## Risks

1. **GPU time at 4K with Film on (highest).** 4× today's pixels through the develop. If grain and halation don't fit
   in the 33 ms budget, the video path needs a cheaper grain, which the owner has to accept by eye.
2. **Heat on long takes.** A 4K film-shader recording may hit SEVERE in minutes, especially in sun. The ladder stops
   cleanly, but if takes end after 5 minutes the feature disappoints. Measured in the spike.
3. **4 GB file limit** in `MediaMuxer` (unverified). Splitting files is ~1 day more.
4. **Sensor mode and field of view.** The 3840 × 2160 stream may use another sensor mode than the photo preview
   (crop vs binning): framing may differ from photo mode and from 1080p. Check by framing a chart in both.
5. **Viewfinder calibration.** `previewScales3` (preview gain vs raw) was learned on the photo preview stream; a 4K
   stream from another sensor mode may differ in brightness. Without a raw stream in 4K it can't be relearned there;
   check by recording the same tripod scene at 1080p and 4K (base means within ~0.1 EV).
6. **Portrait encoding** refused on some encoders: covered by the orientation-hint path, but untested.
7. **Other phones' encoders** that pass the static checks but can't sustain 4K30 from a GL surface: covered by the
   run-time watchdog and the profile override.

## Open questions for Oleksii

1. 1080p stays the **default**, 4K opt-in in Settings? (Recommendation: yes.)
2. Is the **16:9 viewfinder** in 4K mode fine (photo-mode framing with darkened bands goes away in 4K)?
3. **Bitrate**: 45 Mbit/s Optimal (~340 MB/min) acceptable, or closer to Google Camera's?
4. If Film at 4K needs a **lighter video grain**, is that acceptable, or should 4K wait for full grain?
5. **Motion data / stabilized copies stay 1080p** in v1?
6. **Selfie 4K** wanted, or back lenses only?
7. Longest take you'd expect to hold (decides how hard to push on heat), and split vs stop at 4 GB?
8. iOS 4K later, or Android only for now?
