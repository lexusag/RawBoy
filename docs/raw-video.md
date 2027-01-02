# RawBoy Video (`:app-video`): 24 fps RAW Video + Synced Audio Plan

**Target device:** Google Pixel 9 Pro (Tensor G4, 16 GB RAM, UFS 3.1, 10-bit binned 12 MP Bayer sensors on UW / W / T).  
**Status:** Prototype (`:app-video`, package `app.rawboy.video`), built as a standalone app sharing `:engine`'s GPU develop pipeline (`RawLinearizeProgram` + `DevelopProgram` + Film stocks / AgX) and its own native C++ capture/playback library (`librawboyvideo.so`).

---

## 1. Product Goal

Build a cinema-first RAW video camera for Android phones — tuned first for the **Pixel 9 Pro** — that captures **24 untouched linear Bayer RAW frames per second** alongside **sample-accurate 48 kHz uncompressed stereo PCM audio**, monitored live through RawBoy's real Film stocks and AgX tone mapper, and playable/inspectable directly on the phone (as well as exportable to CinemaDNG + WAV for DaVinci Resolve or RawBoy Pro/Desktop).

Why a separate `:app-video` module first:
- Keeps `:app-camera` focused and risk-free while iterating aggressively on high-throughput RAW streaming, native ring-buffered I/O, cinema controls, and `.rbraw` playback.
- Isolates the native recorder (`app-video/src/main/cpp/librawboyvideo.so`) from `:engine/src/main/cpp` so `:app-pro`, `:app-auto`, `:app-camera`, web WASM, iOS, and Desktop are unaffected during prototyping.
- Installs side-by-side with RawBoy Camera (`app.rawboy.video`) via signed CI release APKs.

---

## 2. Pixel 9 Pro Hardware Budget & Constraints

Facts already verified on the Pixel 9 Pro in RawBoy Camera (`Tensor.kt`):
- **RAW streaming:** `RAW_SENSOR` streams at **30 fps with 0 dropped frames**, including **RAW-only repeating requests** (`rawViewfinderAlone = true`, no ISP preview surface required).
- **Sensors:** 10-bit linear ADC (`black ≈ 64`, `white = 1023`), ~12 MP binned back lenses (`4080 × 3072` on W; `4000 × 3000` on UW and T), logical camera `0` exposing physical lenses (`UW`, `W`, `T`).
- **Timestamps:** `SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME` (`CLOCK_BOOTTIME` / `SystemClock.elapsedRealtimeNanos()`).
- **RAM:** 16 GB total — a 200–300 MB off-heap native ring buffer absorbs UFS write jitter with zero Java GC pauses.
- **Storage:** UFS 3.1 internal flash. Short SLC bursts exceed 700 MB/s, but **sustained sequential writes settle around 250–400 MB/s** once the SLC cache fills or the device warms.

### Bandwidth Table at 24 fps

| Framing Mode | Crop Size (even Bayer) | 16-bit `RAW_SENSOR` | 10-bit Packed (`PACKED10`, v1) | Fast Lossless (~1.9×, Phase 2) |
|---|---|---|---|---|
| **UHD 4K 16:9** *(default)* | `3840 × 2160` (8.29 MP) | 398 MB/s (23.9 GB/min) | **248.8 MB/s** (14.9 GB/min) | ~131 MB/s (7.9 GB/min) |
| **2.39:1 Scope** | `4080 × 1708` (6.97 MP) | 334 MB/s (20.1 GB/min) | **209.1 MB/s** (12.5 GB/min) | ~110 MB/s (6.6 GB/min) |
| **Open Gate 4:3** | `4080 × 3072` (12.53 MP) | 602 MB/s (36.1 GB/min) | 376.0 MB/s (22.6 GB/min) | ~198 MB/s (11.9 GB/min) |
| **2K 2× Center Crop** | `2048 × 1152` (2.36 MP) | 113 MB/s (6.8 GB/min) | **70.8 MB/s** (4.2 GB/min) | ~37 MB/s (2.2 GB/min) |

**Design consequences:**
1. **Never write 24 individual DNG files/sec through `DngCreator` / `MediaStore`.** Per-file FUSE syscalls and Java allocations stall the writer and drop frames.
2. **Crop before packing** (always even `cropX`, `cropY`, `cropWidth`, `cropHeight` to preserve CFA phase) and **bit-pack 10-bit sensor samples into 5 bytes per 4 pixels** in native C++ (ARM64 NEON / 64-bit word packing) before writing sequentially to one container file. Packing runs on a writer-owned packer thread (the camera's image thread only copies the cropped rows into a staging buffer), so a slow pack drops frames in the writer, shown in the HUD, instead of silently stalling the camera. The pack threads report their time to the performance-hint API (`RawBoyPack` log) so the big cores clock up; WAVELET10 at 4080×3072 packs in about 30 ms on the Pixel 9 Pro.
3. **Zero encoder GPU load during recording:** unlike 4K HEVC recording, RAW capture runs no `MediaCodec` video encoder and no second 4K develop pass. The GPU only renders the live viewfinder.

---

## 3. Container Specification: `.rbraw` v1 + Sidecar `.wav`

Each recorded take is stored in its own folder under **`context.filesDir/takes/VID_YYYYMMDD_HHMMSS/`** (direct `/data` F2FS/ext4 on UFS 3.1, bypassing Android's userspace FUSE daemon on `getExternalFilesDir()` which caps Pixel 9 Pro sequential writes at ~126 MB/s):
- `take.rbraw` — sequential append-only RAW video stream with footer index.
- `take.wav` — standard 48 kHz, 16-bit, stereo (or mono fallback) PCM WAV.
- `take.json` — human-readable summary and sync manifest (also reconstructible from `take.rbraw`).

### 3.1 File Header (`4096` bytes, little-endian, 4 KB aligned)

| Offset | Type | Field | Notes |
|---|---|---|---|
| 0 | `char[8]` | `magic` | `"RBRAW001"` |
| 8 | `uint32` | `version` | `1` |
| 12 | `uint32` | `headerSize` | `4096` |
| 16 | `uint32[2]` | `sensorWidth`, `sensorHeight` | Full `RAW_SENSOR` buffer size |
| 24 | `uint32[4]` | `cropX`, `cropY`, `cropWidth`, `cropHeight` | Even Bayer crop recorded in payload |
| 40 | `uint32` | `cfaPattern` | Camera2 CFA: `0`=RGGB, `1`=GRBG, `2`=GBRG, `3`=BGGR |
| 44 | `uint32` | `pixelFormat` | `1`=`PACKED10` (4 px → 5 B), `2`=`RAW16`, `3`=`LOSSLESS10` (default: row-independent same-CFA DPCM + 16-px block bitpacking, bit-exact 10-bit), `4`=`LOSSLESS10_2D` (16-row strip 2D MED + Golomb-Rice, bit-exact 10-bit), `5`=`COMPAND8` (shot-noise-matched 10→8-bit companding LUT + DPCM, visually lossless), `6`=`WAVELET10` (16-row strip 2-level 5/3 integer wavelet + ISO-aware quant + Rice) |
| 48 | `uint32` | `whiteLevel` | Sensor white level (e.g. `1023`) |
| 52 | `uint32` | `sensorOrientation` | Clockwise degrees (`0`, `90`, `180`, `270`) |
| 56 | `uint32[2]` | `targetFpsNum`, `targetFpsDen` | `24`, `1` |
| 64 | `uint32[2]` | `illuminant1`, `illuminant2` | DNG `CalibrationIlluminant1/2` |
| 72 | `float[9] × 7` | Matrices | `colorMatrix1`, `colorMatrix2`, `calibration1`, `calibration2`, `forwardMatrix1`, `forwardMatrix2`, `cameraToSrgb` |
| 324 | `float[3]` | `focalLengthMm`, `apertureF`, `extraBlack` | Lens optical info + Tensor extra black (`1.46e-3`) |
| 336 | `char[64]` | `cameraModel` | UTF-8 null-terminated (`Build.MODEL`) |
| 400 | `char[16]` | `lensLabel` | `"UW"`, `"W"`, `"T"` |
| 416 | `uint32[4]` | `timestampSource`, `audioSampleRate`, `audioChannels`, `audioBitsPerSample` | `1`=`REALTIME`, `48000`, `2`, `16` |
| 432 | `int64` | `audioOffsetUs` | Patched on stop: `audioStartBoottimeUs - frame0MidpointBoottimeUs` |
| 440 | `uint64` | `indexOffset` | Byte offset of `"RBIX"` footer (`0` if interrupted → reader scans) |
| 448 | `uint32[2]` | `frameCount`, `droppedFrames` | Patched on stop |
| 456..4095 | `uint8[]` | Reserved zero padding | Keeps first frame header at offset `4096` |

### 3.2 Frame Record (sequential, padded to 4 KB boundaries)

- **`RbrawFrameHeader` (128 bytes):**
  - `magic` (`"RBFM"`), `frameIndex` (`uint32`), `timestampNs` (`int64`, `SENSOR_TIMESTAMP`), `exposureTimeNs` (`int64`), `frameDurationNs` (`int64`), `iso` (`uint32`), `postRawBoost` (`uint32`), `focusDistance` (`float`), `blackLevel[4]` (`float`), `asShotNeutral[3]` (`float`), `noiseProfile[2]` (`float`), `shadingCols` (`uint16`), `shadingRows` (`uint16`), `payloadSize` (`uint32`), `shadingBytes` (`uint32`), `flags` (`uint32`).
- **Optional Lens Shading Map:** `shadingCols × shadingRows × 4` `float32` gains `(R, G_avg, B, 1.0)` written whenever the map changes (0 bytes when identical to previous frame).
- **RAW Payload:**
  - `PACKED10`: rows of `cropWidth` pixels (multiple of 4). Every 4 consecutive 10-bit pixels `(p0, p1, p2, p3)` are packed into 5 little-endian bytes representing the 40-bit unsigned word `p0 | (p1 << 10) | (p2 << 20) | (p3 << 30)`.
  - Compressed formats start with a table of `uint32` row descriptors (`WAVELET10`: strip lengths), then the rows. A descriptor's low 30 bits are the row's length, bit 31 marks a row stored uncompressed (packed 10-bit; 8-bit in `COMPAND8`).
  - **Late rows (2026-12-25):** when the phone runs out of time for a frame, the rows left are coded the cheap way instead of losing the frame. In `LOSSLESS10_2D` and `COMPAND8` bit 30 of the descriptor (`ROW_FLAG_LOSSLESS10`) marks a row coded as `LOSSLESS10`'s; in `WAVELET10` a strip whose first byte is `2` holds a descriptor per row and `LOSSLESS10` rows; late `LOSSLESS10` rows are stored packed. All of these are bit-exact. Readers from before this date refuse such a frame ("Truncated compressed row") rather than show it wrong, so RawBoy Desktop needs an update to open takes that have them.
  - Zero-padded to the next 4096-byte boundary before the following `"RBFM"` header.

### 3.3 Footer Index (`"RBIX"`)

Written on clean stop for O(1) seeking in the on-phone player and frame grabber:
- `magic` (`"RBIX"`), `count` (`uint32`), followed by `count` × 24-byte entries `{ uint64 fileOffset; int64 timestampNs; uint32 payloadSize; uint32 flags; }`.
- If a recording is killed mid-take (`indexOffset == 0`), `RawVideoReader` walks `"RBFM"` chunk headers sequentially from offset `4096` to recover every complete frame.

---

## 4. Audio Recording & Sample-Accurate A/V Sync

1. **Capture:** `AudioRecord` at 48,000 Hz, 16-bit stereo PCM, from `MediaRecorder.AudioSource.CAMCORDER` (the level of the phone's own camera app), falling back to `MIC` → `UNPROCESSED` (engine `rawvideo/Microphone.kt`, shared by every recorder). Until 2026-12-27 `UNPROCESSED` came first: on the Pixel 9 Pro the same music was 24 dB quieter through it (-71 against -48 dBFS), and float samples held nothing finer, so gain afterwards would only have raised the noise.
2. **Clock alignment:**
   - Every RAW frame's `SENSOR_TIMESTAMP` is on `CLOCK_BOOTTIME` (exposure start of row 0). Frame 0's exposure midpoint is `tVideo0 = timestampNs + exposureTimeNs / 2`.
   - `AudioRecord.getTimestamp(ts, AudioTimestamp.TIMEBASE_BOOTTIME)` yields exact `(framePosition, nanoTime)` pairs on `CLOCK_BOOTTIME`.
   - Sample 0's exact start time is `tAudio0 = ts.nanoTime - round(ts.framePosition * 1e9 / sampleRate)`.
   - Taking the median of several anchored timestamps during the take rejects single-call jitter and exposes any audio-vs-sensor crystal drift.
3. **Sync offset:** `audioOffsetUs = (tAudio0 - tVideo0) / 1000`.
   - Negative `audioOffsetUs`: audio started before frame 0 → trim the first `|-audioOffsetUs|` µs of PCM on playback/export.
   - Positive `audioOffsetUs`: audio started after frame 0 → delay playback / prepend silence by `audioOffsetUs` µs.
4. **The end:** the camcorder microphone hands its sound over about 0.25 s late (Pixel 9 Pro), so a stopped recorder reads on until the sound reaches the end of the last frame, at most 1 s (`RecorderRules.audioKeepFrames`; RAW takes stop taking frames first, then the sound). Same in `LiveRawVideoRecorder` (Log takes, RawBoy Camera's RAW video).
5. **VFR / Drop compensation:** Because every frame stores its true `timestampNs`, the on-phone player paces frames against the audio clock (`AudioTrack.getPlaybackHeadPosition()`), and the CinemaDNG exporter (`tools/rbraw/unpack_cdng.py`) optionally inserts duplicate frames for any dropped slot so fixed-24 fps timelines in DaVinci Resolve stay locked to the WAV.

---

## 5. Camera2 Pipeline & Cinema Exposure Controls

- **Session:** `RAW_SENSOR` `ImageReader` (`maxImages = 10`) on the active back lens (`UW` / `W` / `T`), RAW-only repeating request (no ISP preview stream on Tensor; automatic fallback to adding a SurfaceTexture preview target if a device rejects RAW-only). **OnePlus** always adds the 1280×960 preview target (`needsPreviewStream`): on the OnePlus 11 a RAW-only session runs no 3A (AE frozen at its first values, `SENSOR_NEUTRAL_COLOR_POINT` 0/0, no shading map) and its raw frames stay at the black level, so viewfinder and takes were black. While the preview target is needed and the viewfinder's texture isn't there yet, the opened camera waits for it (no RAW-only session in between). Other non-Tensor phones switch to the preview target by themselves after 24 RAW-only frames without a usable as-shot neutral, and back to RAW-only (for the rest of the process) if they refuse that session; Tensor never switches. A neutral that is 0/0 (NaN) or missing keeps the last usable one.
- **24 fps pacing:**
  - **Auto / Shutter-Angle hybrid:** requests `CONTROL_AE_TARGET_FPS_RANGE = [24, 24]` when advertised by the lens; if AE is OFF (Manual or 180°/90° locked shutter), sets `SENSOR_FRAME_DURATION = 41_666_667L` (`1e9 / 24`) explicitly so the sensor hardware locks to exact 24.000 fps even if AE ignores `[24, 24]`.
  - **180° shutter reality:** At 24 fps, 180° = `1/48 s` (`20.83 ms`). Because the Pixel 9 Pro main lens is fixed at f/1.68, daylight shooting at 1/48 s requires an ND filter; without one, **Auto Shutter** lets exposure shorten below 1/48 s while keeping 24 fps cadence, and **Manual ISO + Shutter** (`180° 1/48`, `90° 1/96`, `45° 1/192`, `1/250`, `1/500`, `1/1000`) gives full manual control.
  - **Exposure point and lock** (2026-12-07): a tap on the picture focuses *and* exposes there (`CONTROL_AE_REGIONS`, a box of 16% of the frame around the spot; the whole frame before). A long press does the same, waits 0.7 s for auto exposure to settle, then locks: the HUD shows `AE/AF LOCK`. The **AE** chip locks or releases exposure; the lock holds white balance too (`CONTROL_AWB_LOCK`), since each frame's as-shot neutral is what the develop balances with (in manual exposure the chip reads **WB** and locks only white balance). The exposure tray's **Lock · On record** (remembered) locks when a take starts and releases when it stops, unless you had locked already. **EV** compensation follows the lens's own range in thirds of a stop (±2 EV on most phones); it still applies while locked.
  - **Focus:** `CONTROL_AF_MODE_CONTINUOUS_VIDEO` with tap-to-focus and AF lock.
  - **Osmo Mobile gimbal** (2026-12-23; Format tray › Gimbal, off by default, remembered; the engine's `gimbal/`, shared with
    RawBoy Camera, see `docs/camera.md` for the connection, the first wiggle and the protocol). Red button: record or stop (a
    volume key within 0.4 s of it counts as the same press). Zoom slider: exposure compensation, a push by a third of a stop,
    a hold gradually, in the lens's own steps, which auto exposure eases over; with the shutter set by
    hand it moves the ISO in steps of 2%. A pill at the right edge shows the value. Switch button: the next lens, not
    during a take. Trigger: track the main person or animal, else what is in the middle, or stop; with the gimbal connected
    a double-tap tracks what was tapped, a person by the face or the head, and a double-tap on somebody else glides over to them (`docs/camera.md`,
    Subject tracking). `SubjectFollower` runs the engine's `SubjectTracker` on 320 px grey copies of the viewfinder, which are made only
    while something is tracked. AF stays continuous on the subject, and auto exposure meters there, in at most five requests a
    second; a lock keeps its exposure. Lost for good: back to the whole picture. Logcat `RawBoyTrack`, `RawBoyGimbal`.
  - **OIS:** Toggleable (`LENS_OPTICAL_STABILIZATION_MODE_ON` / `OFF`). ISP EIS does not affect RAW streams.
  - **Lens shading:** `STATISTICS_LENS_SHADING_MAP_MODE_ON` on every request.

---

## 6. Live Monitoring & On-Phone Verification

Because testing often happens away from a PC, the prototype includes full on-phone verification:
1. **Live RAW Viewfinder:** Feeds every captured RAW frame through `:engine`'s `RawPreviewFrames` → `RawLinearizeProgram` → `DevelopProgram` with live selectable Film stocks (Natural, Yellow Cine 250D, Yellow Cine 500T, Yellow Portrait 400, Yellow Warm 200, Green Everyday 400), Exposure, and Warmth sliders.
2. **Cinema HUD:** Real-time measured FPS, frame count, dropped-frame counter, ring-buffer fill bar (`queued / capacity`), rolling disk throughput (`MB/s`), stereo audio VU meter, elapsed time (`mm:ss`), remaining disk minutes, thermal status badge, and live ISO / shutter readout.
3. **Clips Library + On-Phone 24 fps RAW Player:**
   - Plays back recorded `.rbraw` takes directly through `RawVideoReader` → `RawPreviewFrames` → `ViewfinderRenderer` synchronized to `take.wav` via `AudioTrack` (applying `audioOffsetUs`).
   - Play/Pause, instant scrub bar, `±1` frame stepping, live Film stock / Exposure / Warmth re-grading during playback.
   - **Grab Frame as DNG:** writes any frame as a standard 16-bit Bayer DNG 1.4 file (with ColorMatrix, dynamic black, AsShotNeutral, lens metadata) into `Pictures/RawBoy Video/` via `MediaStore` so it opens immediately in RawBoy Pro or Google Photos.
   - **Export CinemaDNG + Synced WAV:** writes a complete take's DNG sequence and time-aligned WAV to `Movies/RawBoy Video/<take>/` (or offload `take.rbraw` + `take.wav` and run `tools/rbraw/unpack_cdng.py` on PC).
4. **Phase 0 Hardware Diagnostics & Storage Benchmark:**
   - Built-in Diagnostics sheet showing every back lens's `RAW_SENSOR` / `RAW10` sizes, AE FPS ranges, ISO/shutter limits, timestamp source, and a 1-tap **256 MB sequential UFS write benchmark** + shareable text report.

---

**Blown highlights** (2026-12-11): the raw develop (`RawLinearizeProgram`, both the 2x2 bin and the full-size demosaic, and the web's `video/render.ts`) blends clipped pixels with `blendClipped`, the photo decoders' rule (`color_math.h`): neutral only within 10% of a channel's clip *and* where every channel has substantial light. Before, one channel near clip sent the whole pixel to its brightest channel, so a red sunrise (red at clip, green and blue far below) came out white-pink.

## 6b. MP4 export options and stabilization (2026-12-05)

The **MP4** button (Clips and the player) opens an export sheet:

- **Size:** 1080p (long edge 1920, fast 2×2 Bayer bin) or **4K** (3840, full-resolution 5×5 Malvar-He-Cutler GPU Bayer demosaic). A take is never upscaled: a 2K-crop take exports at its own size, and the 4K choice is disabled for takes narrower than ~3600 px.
- **Bitrate** (H.264, 24 fps): Low / Standard / High = 12 / 24 / 48 Mbit/s at 1080p and 50 / 100 / 150 Mbit/s at 4K. Both `GradedMp4Exporter` and `StabRenderer` clamp to what the phone's encoder supports.
- **Denoise** (RAW takes; **Off**, the default / Auto / Strong; opt-in, and the last choice is remembered): one GPU pass per frame between the demosaic and the grade (`shaders/video_denoise.frag`, run by `RawVideoFrameRenderer.renderFrame`; model and presets in the engine's `rawvideo/VideoDenoise.kt`). A recursive temporal filter: where a frame's 3×3 neighbourhood matches the last output's within its noise, the last output gets up to 70% of the weight (Strong 85%), which leaves a still picture about 40% (30%) of its noise; where the scene moved, the history fades out and is also clamped to the frame's own 3×3 range plus one sigma, so edges leave no trails. Plus a 5×5 edge-aware spatial mean everywhere (luma kept at 1 sigma, Strong 1.3; colour averaged over twice that), which carries moving parts. Every threshold is in units of the frame's own noise: each frame's `noiseProfile` (Camera2 SENSOR_NOISE_PROFILE, variance = S·x + O of the raw signal) is taken through the white balance, colour matrix, 2×2 bin and gain into a per-channel variance A·luminance + B; frames without one use a fit to three Pixel 9 Pro DNGs (S = 7.3e-7·ISO, O = 7e-7 + 2.3e-9·ISO). So a clean low-ISO take is left almost as it is and Auto needs no ISO table. History restarts on the first frame and after a skipped frame. Costs one extra full-size RGBA16F pass and two frame-size targets (~180 MB of GPU memory at 4K). Recorded clips (Log/HLG, already denoised by the ISP) don't offer it; the player and the live monitor are unchanged. On a synthetic ISO 3200-like take (headless Chrome, the web page's same shader) Auto cut the error against the clean picture from 17 to 8 levels in still areas and from 17 to 10-12 behind a square moving 6 px a frame. Not yet checked on a phone or on real takes.
- **Stabilization:** On renders the graded picture through RawBoy's stabilizer (the engine's `Stabilizer`, shared with RawBoy Camera: `StabPlan` + `StabRenderer`), using the gyro recorded with the take. It uses `take.motion` when the take has one, else the picture (below). OIS may be on or off: a lens that keeps OIS on without reporting `STATISTICS_OIS_SAMPLES` (Pixel 9 Pro `W`) is stabilized through a model of its lens (`OpticalModel`, below).

How it works: with **GYRO** on (capture screen chip, off by default since 2026-12-05: the 400 Hz sensors, the OIS sample stream and the second file slowed capture down) a take records motion data beside `take.rbraw` as `take.motion` (`RawVideoCameraController.startMotion` → engine `MotionRecording`, the same `.motion` format as RawBoy Camera: gyro + accelerometer at up to 400 Hz, each frame's exposure/rolling-shutter/intrinsics/OIS samples, and which frame went into the take at which time). Frames are timed as the exporter stamps them (time since the first frame). A stabilized export grades into a temporary MP4 at the final size and twice the bitrate (`StabilizedMp4Exporter`, `Options.outputFile`), then `Stabilizer.render` writes `<take>_<look>_<size>-stab.mp4` and the temporary file is deleted. The crop is chosen per take (`Stabilizer.plan`): the widest of 90%, 86% … 70% of each side whose smoothed path never reaches the frame's edge (at most 0.2% of frames), so a calm take keeps more of the picture and a shaky one gets the full 70% margin; Open Gate 4:3 takes use their vertical margin and keep 88% of the width. The export takes roughly twice as long. With OIS on and no lens-shift samples, `StabPlan` follows the picture instead of the body: `OpticalModel` treats the lens as a spring that takes up 93% of each small pitch/yaw turn within ±0.65° of travel and drifts back to centre over 0.35 s (a OnePlus 11's figures from Fasticamera's `video-stabilization` crate, MIT/Apache-2.0; not yet fitted to the Pixel), so tremor the lens already removed isn't corrected twice while sways and pans are. Takes without motion data (GYRO off, recorded earlier, or an unreadable `take.motion`) are stabilized from the picture: after grading, `PictureMotionReader` decodes the temporary MP4 into ~320 px grey copies and `PictureMotion` measures each frame's shift and turn against the one before (coarse search on quarter-size copies, then 48 patches matched to a fraction of a pixel and a robust shift + rotation fit that drops patches that disagree, such as a moving subject); the steps become gyro-like motion data (focal length guessed at 0.75 of the long side) for the same `StabPlan`. It is less accurate than the gyro (no rolling-shutter correction; moving subjects, dark or plain frames can pull or stall it), which the export sheet says, and the toast ends with "stabilized from the picture". A take the stabilizer can't plan exports as a plain graded MP4 with the reason in the toast.

Notes: the motion header is rewritten at export with the video's size, rate and bitrate; the lens's picture-per-gyro gain is RawBoy Camera's Pixel 9 Pro (Tensor) fit and 1.0 elsewhere (`MotionGains`), not yet fitted to this app. Not yet checked on a phone. Turning GYRO on switches the crop to Open Gate 4:3 (restored when it is turned off, unless the crop was changed by hand). Live HW Log (HEVC / AV1) takes record `<clip>.motion` in the app's `files/motion/` beside the MP4 in Movies, and exporting such a clip with Stabilise grades it into a temporary MP4 and runs `Stabilizer.render` as for a RAW take (`StabilizedMp4Exporter.exportClipToMovies`).

## 6c. External SSD, 30 fps and temperature (2026-12-07)

**Recording to a USB-C SSD.** Capture's **PHONE / SSD** chip picks where takes go. The first tap on SSD opens the system
folder picker (Storage Access Framework: Android gives apps no file path on USB drives); the folder is kept
(`SsdStore`, persistable read/write permission). A take on the drive is `<folder>/VID_<date>_<time>/take.rbraw` +
`take.wav` + `take.json` (+ `take.motion` with GYRO), the same layout as on the phone. The `.rbraw` is written straight
to the drive through a file descriptor (`openFileDescriptor("rw")` → `writerOpenFd`); the WAV, motion and JSON are
written to `files/ssd-staging/` while recording and copied next to it on stop. Unplugging mid-take stops it and keeps
what was written (the web page and the phone's reader recover a take without its footer by scanning frames).
Refused: FAT32 drives (4 GB per file, ~30 s of 4K) and under 1 GB free. Format the SSD **exFAT**: Windows and macOS
read it, Android writes it.

Speed: the Pixel 9 Pro's USB-C port is USB 3.2 Gen 1 (5 Gbit/s), ~180 MB/s to a portable SSD in practice, so the port
is the limit, not the SSD. Rates a mode needs (24 fps; 30 fps is 1.25×):

| Mode | Needs | On a USB-C SSD |
|---|---|---|
| 4K L10 (lossless) | ~120-135 MB/s | yes |
| Scope L10 | under 135 MB/s | yes |
| 2K L10 | ~35-40 MB/s | yes, even on slow drives |
| 4K P10 (packed) | ~249 MB/s | no (above the port) |
| Open Gate | over 250 MB/s | no |

Any USB 3.2 Gen 2 NVMe portable SSD (Samsung T7, SanDisk Extreme, Crucial X9/X10 class) is more than the phone can
use; what matters is a **USB 3 cable** (USB 2 cables give ~35 MB/s) and sustained writes past the drive's cache.
If the SSD isn't plugged in when a take starts, the take goes to the phone (Diagnostics › **If the SSD isn't plugged
in**: **Record to phone**, the default, or **Wait for it**, which refuses to record until the drive is back); the HUD
says "SSD missing: phone" and Clips lists those takes under the phone's. The drive's name is remembered while it's
unplugged (`SsdRules.labelFromDocId`, `SsdRules.target`).

Diagnostics › **Test SSD speed (1 GB)** writes 1 GB to the chosen folder in 4 MB chunks (`SsdStore.benchmark`, flushed
every 32 MB), shows the speed over the last second live as it runs (`SpeedMeter`), then the average, the file
system (`fstatfs`; "FUSE" means Android routes the drive through its slower FUSE layer) and a verdict
(`SsdRules.verdict`), and remembers the rate; until then 170 MB/s is assumed. The HUD warns before a take whose mode
outruns the drive (`SsdRules.tooFastWarning`, 20% headroom: lossless frame sizes vary with the scene) and shows free
space on the drive (`fstatvfs` while recording).

On the phone, Clips lists takes on the SSD as "SSD · VID_…" with **Play**, **Copy to phone** and **Delete**. Export,
MP4, DNG and share need a copy on the phone first (or the web page below). Not checked on a phone yet: SAF
throughput on the Pixel (FUSE or passthrough), and which drives the Pixel powers without a hub.

**Exporting SSD takes on a computer:** RawBoy Video's web page (`web/video.html`, **Open RAW take…**) opens a
`VID_…` folder, the SSD's folder of them, or a folder of `<name>.rbraw` + `<name>.wav` files such as the phone's Downloads export (File System Access API in Chrome/Edge; elsewhere pick `take.rbraw` +
`take.wav`), plays the take straight from the drive, develops each frame as the phone's player does (black, shading
map, white balance, MHC demosaic or 2×2 bin, camera → Rec.2020, the ISP's post-raw boost) and grades it with the same
looks and film stocks as clips. **Export** writes an MP4 (H.264/HEVC, the take's own rate, the WAV lined up with
`audioOffsetUs`) straight into a file chosen up front, so a long take never sits in memory. Code:
`web/src/video/rbraw.ts` (reader, tested against the C++ writer's output in `__tests__/fixtures`), `wav.ts`,
`render.ts` (`drawRaw`), `rawExportWorker.ts`. **Denoise (export)** (**Off**, the default / Auto / Strong, RAW takes, fast export
only; remembered in localStorage) runs the same `shaders/video_denoise.frag` as the phone's MP4 export (§6b) over the consecutive frames of the export
(`VideoRenderer.denoise`, `denoise.ts` = port of `VideoDenoise.kt`; the frame header's `noiseProfile` is read now); the
preview stays as recorded.

**Export range and stabilisation on the web page.** **From** / **To** (or **Start here** / **End here**) choose the part to
export: for a clip mediabunny's `trim`, for a take the frames whose own clock falls in the range (`range.ts`), with the WAV cut and
re-timed to the first one. **Stabilise** (off, fast export only; the real-time export ignores it) cannot use the Android apps' gyro
`.motion` file (the browser has none for a clip, and `StabPlan` is not ported), so `stab.ts` measures the picture instead: a first
pass reads every frame of the range into a 192 px grey copy, finds each frame's shift by block matching (±8 px, sub-pixel by a
parabola), smooths the path (Gaussian, 0.5 s) and the export shifts each frame onto it in the shader (`uStab`) behind a fixed 1.1 zoom,
the shift held inside the margin that leaves. Translation only; the pass takes ~30 % of the time. Checked on a shaky 640×360 clip:
frame-to-frame jitter 9.7/6.5 px → 1.2/0.3 px at 320 px wide.

**30 fps.** Capture's **24p / 30p** chip (`FrameRate`): AE target range [30, 30] (or the closest range containing 30),
`SENSOR_FRAME_DURATION` 33.3 ms, the take header's rate set to 30. Shutter angles follow the rate (180° = 1/60 s at
30p); manual exposure is capped at the frame time minus 0.6 ms. Lenses without a 30 fps range fall back to 24p.

**Temperature.** The HUD shows the battery temperature (`ACTION_BATTERY_CHANGED`, the phone's only temperature an
app can read; the SSD's own temperature isn't readable through Android) and, on Android 11+, the thermal headroom
(`getThermalHeadroom`, 1.0 = throttling starts), amber from 40 °C or 85% headroom, red at the system's warning
level. Each take stores its hottest reading (`maxTemperatureC` in `take.json`), shown in Clips.

## 6d. Capture and Clips UI (2026-12-07)

- **Capture** has a landscape layout as well as portrait (the GL viewfinder keeps its surface across a turn; tap-to-focus
  coordinates are turned back), an on-frame focus / AE-AF lock reticle, a red tally border while recording and optional
  framing guides (Guides button: Off, 3×3 thirds, 2.39:1 scope).
- The old strip of ten chips is now a grouped **lens selector**, a **Format pill** that opens the **Format tray**
  (resolution / crop, 24p / 30p, L10 vs P10, PHONE / SSD target, OIS, GYRO), a dedicated **AE/WB Lock** button, a **MON** pill
  (Film Look, Fast on REC, Fast Raw) and a clip counter (SSD + phone). A `?` button opens an in-app help sheet
  (`VideoHelp.kt`); the system Back button closes trays and screens first.
- The monitor starts on **Fast on REC** (2027-01-02). Lens, crop, codec, bitrate, sensor bus, frame rate, Gyro, monitor,
  film stock and the MP4 export's size, bitrate and stabilization are kept between launches (`SavedSettings.kt`, beside
  the lock-on-record, SSD, gimbal and export denoise choices already kept). Shutter, ISO, EV, Mon EV, the lock and the
  torch start fresh each time.
- Sliders (EV, monitor EV, WB, grade) are the engine's `CompactSlider` (centre-filled amber track, double-tap or value tap resets).
- **Clips** separates SSD and phone takes into sections and asks before deleting. The **Player** has icon transport
  controls, `MM:SS:FF` timecode and a menu for the secondary exports (Save Frame as DNG, Export CinemaDNG Sequence, Save RAW Take to Downloads); MP4 stays one tap.
  Dialogs follow `DESIGN.md`. Code: `app-video/.../ui/` (`CaptureScreen`, `ClipsScreen`, `PlayerScreen`, `ExportDialog`,
  `VideoComponents`, `VideoUiHelpers`). Not checked on a phone yet.
- **UI review pass (2026-12-09).** The player's top bar follows where the take is: an SSD take shows **Copy to phone**
  in place of Export MP4 and its menu keeps only Save Frame as DNG (the MP4, RAW and CinemaDNG exports read the phone's
  copy). While recording, the sound badge says what is recorded: `WAV <mic>` with L/R meters for RAW takes, `AAC`
  without meters for Log HEVC/AV1 (the encoder isn't metered), `MIC OFF` without the microphone
  (`VideoUiHelpers.audioBadge`). The export and Diagnostics dialogs scroll between their title and buttons, so a landscape
  phone reaches Cancel / Export. Guides are drawn on the recorded picture, not over the letterbox bars, and taps on a bar
  meter the picture's nearest edge (`VideoUiHelpers.fittedRect`, `normalizeInRect`); the 2.39:1 guide is hidden when the
  crop is already Scope. **Restore defaults…** moved from the Target chips to the bottom of the Format tray and asks
  first. The record button stays centred in portrait (Clips | ● | EXP + Look) and the EXP chip shows only the angle or
  time (`180°`, `1/250`). The landscape rail is up to 156 dp wide. Trays open over the bottom of the viewfinder in
  portrait too, so the picture no longer jumps. **Mon EV** (Capture) only brightens the viewfinder; the player's
  **Exposure** is a separate value and is what MP4 exports use; the player's Warmth no longer tints the Capture monitor.
  Picking a stock while the monitor is Fast Raw switches it back to Film Look. Clips notes that Log HEVC/AV1 clips are
  MP4s in Movies/RawBoy Video; the take card's Play button is gone (the card plays), sizes and section headers are no
  longer amber, Play in the player is secondary, icon buttons are 40 dp and lens buttons 38 × 36 dp, and the Material
  surface containers are graphite (no violet tint in the Help sheet). Not checked on a phone yet.

---

## 6e. Grading recorded MP4s (2026-12-09)

Log HEVC / AV1 recordings (and any video the phone decodes) can be graded in the app like a RAW take.

- **Where:** Clips lists the MP4s in `Movies/RawBoy Video` under *Videos · MP4* (MediaStore, the app's own files, no
  permission; `playback/VideoClipLibrary.kt`). *Open video…* takes any video through the system picker.
- **Player** (`ui/ClipPlayerScreen.kt`, `AppScreen.VIDEO`): the platform `MediaPlayer` plays the clip with sound into the
  viewfinder's `SurfaceTexture` (`playback/VideoClipPlayer.kt`); `ViewfinderRenderer`'s pass 1 decodes it to scene-linear
  Rec.2020 and the usual develop grades it with the player's look, Exposure and Warmth. Frame steps seek with
  `SEEK_CLOSEST`.
- **Input** (`gl/VideoTransfer.kt`, guessed by `VideoClipRules.guessTransfer`): *Apple Log* (Rec.2020; `Frame.appleLog`,
  BT.2020 Y'CbCr) for names with `_Log_HEVC` / `_Log_AV1` / `-flat`; *HLG* for an HLG or PQ transfer tag (PQ is decoded as
  HLG for now); *Rec.709* otherwise. RawBoy's Log clips hold the raw's own units × the ISP boost
  (`LiveHwVideoRecorder`), so they develop at Exposure 0 exactly like the RAW take would; Rec.709 and HLG are scaled so
  their grey lands on 0.18 after the develop's +0.7 EV lift.
- **Export** (`playback/GradedClipExporter.kt`): `MediaExtractor` + the hardware decoder into an OES texture in the export
  renderer's own context → `RawVideoFrameRenderer.renderExternalFrame` (same transfer maths as the viewfinder) → H.264
  BT.709 (`GradedMp4Exporter.createVideoEncoder`), the sound track copied untouched. Saved as
  `<source>_<look>_<size>.mp4` next to the source. No stabilization: MP4s carry no gyro data.
- **Not checked on a phone yet:** the driver's Y'CbCr → RGB for the export's external texture (the viewfinder converts
  BT.2020 itself, the export trusts the driver), 180° clips in the preview, HDR clips whose decoder output is tone mapped.
- Tests: `VideoClipRulesTest`.

## 6f. Opening clips (2026-12-11)

- Each player screen's `ViewfinderRenderer` kept the raw frame it was showing when the screen closed, so the player's
  2-frame `RawPreviewFrames` pool lost one per take opened and RAW takes stayed black from the third on. `release()`
  now gives it back (the Capture viewfinder's pool leaked the same way on each Clips round trip).
- RawBoy Video never enabled `GlProgramCache`, so every viewfinder compiled the develop shader again: ~2.5-3 s of black
  per clip opened. `VideoViewModel` turns it on; a take now shows within ~1 s.
- An MP4 the phone has no decoder for (Log AV1 at Open Gate, 3072×4080: the Pixel 9 Pro's AV1 decoders stop at
  3840×2160) used to open on a green frame for good; `VideoClipLibrary.probe` checks `findDecoderForFormat` and Clips
  says so instead (and `VideoClipPlayer` reports `MEDIA_INFO_VIDEO_NOT_PLAYING`).

## 6g. Log HEVC / AV1 start (2026-12-11)

`LiveHwVideoRecorder` warms up before the file starts: the first frames run through the queue, the Log pass and the
encoder, but their packets are thrown away until 6 frames in a row arrive on time (no drop, nothing waiting; at least 8
frames, at most 2 s). Then it asks the encoder for a key frame and the MP4 starts at it; the AAC is cut to the same
instant through `CLOCK_BOOTTIME` (`AudioRecord.getTimestamp` against the camera's `SENSOR_TIMESTAMP`). On the Pixel 9 Pro
the warm-up takes ~0.55-0.65 s, so the file starts about that much after the tap; before, the first 1.3 s of every take
skipped 5-10 frames (a 0.42 s hole after the 4th frame, then single drops).

Since 2026-12-13 the recording itself is the engine's `rawvideo/LiveRawVideoRecorder` (shared with RawBoy Camera's
RAW video, which records the graded look through the same path); `LiveHwVideoRecorder` keeps RawBoy Video's codec and
bitrate presets, file names and stats on top of it. The warm-up rule is `RecorderRules.WarmUp`, tested on the JVM.

## 6h. Phone / chipset onboarding probe (2026-12-13)

**Probe › Run Onboarding Probe** (`diagnostics/OnboardingProbeRunner.kt` + `diagnostics/OnboardingReport.kt`, UI in
`ui/DiagnosticsSheet.kt`) runs a ~30-40 s automated active probe while the live viewfinder is paused and writes a single
shareable `.zip` (`cache/reports/rawboy-video-onboard-<model>-<date>.zip`):

1. **Identity & full Camera2 topology:** `Build.*` / `SOC_*`, RAM, thermal headroom API, battery temp, and every
   logical + physical camera ID (including skipped cameras with reasons, `RAW_SENSOR`/`RAW10` min frame & stall
   durations, `HLG10`, AE FPS ranges, session keys + vendor key count).
2. **Live Camera2 session & 3A matrix** (per back RAW lens): opens both `RAW_SENSOR`-only and `RAW_SENSOR` + preview
   sessions to detect OnePlus-style HALs where RAW-only freezes 3A or outputs black frames; verifies `SENSOR_NEUTRAL_COLOR_POINT`,
   lens shading map, dynamic vs static fractional black diff, 24p/30p actual cadence + p95 delta + drops (AE as the app
   asks for it, and manual 24p as the app records it: AE off, `SENSOR_FRAME_DURATION` 1/24 s, boost 100, AE's exposure
   with the shutter capped to a frame), +1 EV boost behaviour (`BOOST_STAYS_DIGITAL` vs `AE_GAIN_IN_RAW`, from two windows
   that each wait for AE to converge; UNKNOWN when it doesn't; `NO_BOOST_IN_THIS_LIGHT` when the boost stays at 100 in
   both, as in daylight, where every phone adds the stop as shutter and ISO: run it in dim light to classify), `RAW10` bus delivery, `STATISTICS_OIS_SAMPLES`, and
   per-channel Bayer pixel stats (plus an optional single-frame sample DNG when toggled on, with that frame's exposure,
   ISO and noise profile). Cadence comes from the capture results' `SENSOR_TIMESTAMP`s (first 2 frames left out), and
   raw buffers are taken on a thread of their own with one copy per window; pixel stats and the DNG are worked out
   after the window, so that work can't show up as dropped frames.
3. **GPU / EGL & hardware encoder surface smoke tests:** queries GL/EGL capabilities (`EGL_IMG_context_priority`,
   `EGL_ANDROID_recordable`, `RGBA16F` rendering, a recordable 10-bit EGL config, `GL_EXT_YUV_target`), inventories H.264/HEVC/AV1 encoders, and
   actively renders 8 frames through an offscreen EGL context into the default encoder's `createInputSurface()` for each
   of HEVC 10-bit, HEVC 8-bit, H.264 and AV1 10-bit (`createEncoderByType`) to verify
   time-to-first-frame and surface acceptance.
4. **Audio & motion clocks:** tests `AudioRecord` (`CAMCORDER` → `MIC` → `UNPROCESSED`) with `TIMEBASE_BOOTTIME` and
   samples `TYPE_GYROSCOPE_UNCALIBRATED` + `TYPE_ACCELEROMETER` to measure actual Hz and clock domain (`BOOTTIME` vs
   `MONOTONIC`).
5. **Storage sustained write:** splits a 128 MB `/data` write (through the page cache, `fsync` after each half) into two
   halves (initial vs tail MB/s to expose SLC cache cliffs) with `fstatfs` filesystem type, plus FUSE and remembered SSD
   rates. Its figures are not the UFS Bench's (a different method), so the dialog's UFS Bench line keeps its own.
6. **Optional covered-lens Dark Frame (+ Dark Frame):** captures base ISO and high ISO (up to 3200) dark frames on the
   active lens to measure true black offsets, read noise, and black clipping, and updates the `.zip` bundle (the sample
   DNGs stay in it).

The `.zip` holds `report.txt` (fixed-order `Locale.ROOT` `key: value`, diffable against Pixel 9 Pro / OnePlus 11
baselines, zero PII), `summary.json`, `verdict.txt`, `probe.log`, and optional `samples/*.dng`. JVM tests:
`OnboardingReportTest`.

## 6i. Send to PC (2026-12-14, updated 2026-12-15)

**Clips › Send to PC** copies RAW takes to a computer over Wi-Fi with no cable, cloud or extra copy on the phone.
The phone runs a small read-only HTTP server (`engine/.../share/TransferServer.kt` (moved from `transfer/` on 2026-12-20, shared with Camera), plain `ServerSocket`, no new network
library) for as long as the Send to PC screen is open. The screen shows a short address like
`192.168.1.20:8765/k3x9` (with a **Copy** button to copy `http://192.168.1.20:8765/k3x9` as text) and a QR code;
opening it in any browser on the same Wi-Fi (or on the phone's hotspot, with the PC joined to it) lists every RAW
take, phone and SSD, with **Download all (.zip)**, a per-take **Download .zip**, and individual links for
`<take>.rbraw`, `<take>.wav`, `<take>.json` and `<take>.motion` when the take has them. Keep the `.rbraw` and `.wav`
names together, then open them with **Open RAW take…** on RawBoy Video's web page or run `tools/rbraw/unpack_cdng.py`.

- **Nothing is copied, moved or deleted on the phone.** Files and `.zip` archives are streamed directly from where
  they are (the phone's `takes/` folder, or the SSD through its document URI), so a 10 GB take needs no free space.
  `StreamingZipWriter` emits uncompressed (`STORED`) ZIPs with exact upfront `Content-Length` (classic ZIP32 under
  4 GiB, ZIP64 above) and each take's files inside its own `<take>/` subfolder so downloads stream at full Wi-Fi speed
  with progress bars. Individual files also support `Range` so a browser or download manager can resume an interrupted
  take.
- **Access:** every URL starts with a random 4-character token (case-insensitive, unambiguous alphabet, ~923k
  combinations); any other path gets the same 404. Wrong-token requests are limited to 10 a second (the rest are dropped)
  and don't count as activity, so guessing can't enumerate the token or keep sharing alive. The link is plain HTTP on the local network (a phone cannot get a
  TLS certificate for a LAN address), so anyone on that network who has the link can download: the screen says so.
- **Keep awake & battery:** the screen stays on (`keepScreenOn`) while Send to PC is open, and a `dataSync`
  foreground service (`transfer/TransferService.kt`) plus Wi-Fi and partial wake locks keep Android from putting the
  app to sleep if you switch apps to paste the address or lock the screen during a download. Sharing stops when you
  leave the screen, or after 10 minutes with no request and no download running (`TransferRules.idleExpired`). Mobile
  data and VPN interfaces are never offered (`TransferRules.pickHost`); with no Wi-Fi or hotspot the screen says so.
- Code: `transfer/` (`TransferServer`, `StreamingZipWriter`, `TransferPage`, `TransferRules`, `TransferSession`,
  `TransferService`), `ui/TransferScreen.kt`; permissions `INTERNET`, `ACCESS_WIFI_STATE`, `FOREGROUND_SERVICE`, and
  `FOREGROUND_SERVICE_DATA_SYNC` (all normal, granted at install). JVM tests: `TransferServerTest`.
- Left out on purpose: the Android share sheet for multi-GB files (a Share button on a take exists, but receiving
  apps copy the file first), a USB cable copy (still works from `Downloads/RawBoy Video` through the player's menu),
  and pairing with RawBoy Desktop.

## 6j. Torch (2026-12-14)

A torch button sits in the capture screen's top bar (lenses whose camera has a flash): the flash LED held on while
filming (`FLASH_MODE_TORCH` in `RawVideoCameraController.buildRequestBuilder`), for RAW takes and Log HEVC / AV1 alike.
FLASH_MODE works with `CONTROL_AE_MODE_ON` and `OFF`, so auto exposure follows the light, while a lock or manual
ISO / shutter keeps its values. It changes only the repeating request, so it can be switched mid-take. It is never
remembered (off whenever the camera closes: pause, Clips, player, probe), and `VideoViewModel` turns it off by itself
at thermal status SEVERE or at 10% battery unplugged (`TorchRules` in the engine, shared with RawBoy Camera), with a
toast. It draws about a watt next to the camera module, so long takes with it reach the heat limits sooner. Untested on
a phone when added.

## 6k. No dropped frames on a hot phone (2026-12-25)

Measured on a Pixel 9 Pro at 44-45 °C (thermal status SEVERE), where takes used to lose 5-40% of their frames. A connected
gimbal made no difference; the time per frame was simply too close to the frame time once the phone slowed down.

- **Developed and Log takes** (`LiveRawVideoRecorder`, RawBoy Camera's RAW video too): the raw is uploaded on a thread of its
  own (`gl/RawUploads.kt`), so the upload (~10 ms) and the drawing overlap. `RecorderRules.DetailLadder` keeps the drawing
  under 80% of the frame time: past that, or when frames start to queue, the develop runs at 0.8, 0.65, 0.5 or 0.4 of the size
  and is scaled up to the video's (takes that need the full demosaic, 4K Log and
  1080p from the selfie camera, use the binned one below full detail and keep it to the end of the take: the full one costs
  several times as much). It goes back up when there is time to spare, waiting longer
  after each failed try. The warm-up picks the first level; a take
  that starts at SEVERE or hotter begins at level 2 (graded) or 1 (Log). The encoder is emptied and the file written on a
  thread of their own (`VideoDrain`, "RawBoy-video-mux"): on the drawing thread that cost 10-17 ms a frame on a hot phone.
- **`.rbraw` takes** (`raw_video_writer.cpp`): every compressed codec hands its strips to whichever core is free (only W10
  did). L10+, C8 and W10 have a time limit per frame that steers itself so packing takes about 3/4 of the frame time; the rows
  left are coded as L10's (§3.2). Open Gate 30p on the hot phone: L10+ 48 → 22 ms, W10 45 → 22 ms, C8 30 → 23 ms, 0 drops.
  Storing the late rows uncompressed was tried first: the disk then fell behind instead.
- At thermal status CRITICAL RawBoy Camera still ends the take and keeps the file; nothing here changes that.
- **RawBoy Camera's standard video** (the camera's own stream, the fallback on the Pixel) lost 11-16 frames in 9 s: the
  camera delivered them, but the frame-ready signal waited for the busy main thread until the next frame had replaced
  them. `ViewfinderRenderer` now hears it on a thread of its own (`frameHandler`). The same `DetailLadder` runs there on the
  drawing time; a look at 4K starts at half size (`RecorderRules.ispStartLevel`).
- Logcat: `RawBoyRawRec` (`render … ms/frame … detail level N`), `RawBoyPack` (`pack avg … % of rows coded quickly`).

## 6l. Less work per frame (2026-12-25)

The same picture for less GPU and memory traffic, in RawBoy Camera's viewfinder and RawBoy Video's monitor. The numbers
in the list are sizes and rates worked out from the code, except where they say otherwise; what a phone showed is under it.

- **One copy of a raw frame while recording.** The recorder's queue and the viewfinder each copied every frame (25 MB at
  4080 × 3072, 0.75 GB/s at 30 fps). The viewfinder now uploads the recorder's copy (`RawPreviewFrames.offerLent`, pinned for
  the upload). The recorder never waits for it, except up to 20 ms when that copy is the only free one; a copy that has been
  filled again is passed over.
- **Frames that won't be drawn aren't copied.** The frame rate cap on a hot phone was applied after the copy
  (`RawPreviewFrames.admit`).
- **No mipmaps in the viewfinder.** The full chain was made each frame for one 512 px copy. `gl/BoxDown.kt` averages the pixels directly. Against the exact average of a test picture its median
  error is 0.010 EV (mipmaps: 0.024).
- **One develop per camera frame.** New live-develop settings (about three a second) drew the last frame again; they now go
  with the next one (`requestUpdate`). On phones that stream a preview beside the raw, both used to ask for a draw.
- **No loading of old pictures** into the GPU's tiles before a pass that draws over all of it (`discardOldPicture`), and the
  window is cleared right before it is drawn.

Measured on a Pixel 9 Pro (debug builds, before and after, two takes each, on the cable, thermal status 0-1):

- **RawBoy Video, 4K Log at 24 fps:** full detail for the whole take instead of mostly a step below it.
- **RawBoy Camera's viewfinder, idle, from the raw:** 30 draws a second instead of 33 (one per camera frame), but each took
  longer on the GPU (develop 7 → 8 ms), so the GPU was as busy as before. The develop itself hadn't changed; a lower GPU clock would
  explain it, but the clock wasn't recorded. No saving from the missing mipmaps could be shown.
- **RawBoy Camera, RAW video 1080p30 with a film look:** no difference that shows through the spread between takes, before or
  after: both spent much of a take at 0.8-0.5 of the size, without a dropped frame. Two takes per version said otherwise at
  first; compare at least three, started at the same temperature.

**The viewfinder's size decides the file's detail in RawBoy Camera.** Both draw on one GPU, and most of the recorder's time per
frame is waiting (`swap` 15-17 of ~20 ms), at any detail level. Eight 45 s takes on the Pixel 9 Pro (1080p30, film look, 36 → 37 °C, two each):

| Viewfinder while recording | Full detail, % of the take | At 0.65 or less, % |
|---|---|---|
| 30 fps, full size (before) | 20, 4 | 51, 66 |
| 24 fps, full size | 40, 16 | 0, 7 |
| 30 fps, 75% | 16, 73 | 0, 0 |
| 30 fps, 50% | 83, 100 | 0, 0 |

It is drawn at 75% while a RAW take records (`VideoCaptureEngines.screenScale`), 50% when it also sheds frames. No take dropped a
frame. Not measured: Flat and 4K takes, a phone at SEVERE.

## 6m. One upload and one develop for the file and the viewfinder (2026-12-26)

Until now every raw frame went to the GPU twice while a take recorded, and with a look it was developed twice: for the file and
for the screen. The recorder's GL context now joins the viewfinder's share group (`gl/ViewfinderShare.kt`,
`Config.viewfinder`; both apps):

- **With a look** (RawBoy Camera) the recorder draws the frame into one of three textures (`PictureRing`), copies it to the encoder
  and publishes it; the viewfinder only turns it onto the screen, mirrored for the selfie camera. It shows the file's own
  picture, at the file's detail level. The subject tracker gets the recorder's small linear copy.
- **Otherwise** (Flat and Log takes, the focus loupe, a held double exposure) the viewfinder still develops, but from the
  recorder's raw texture (`RawPreviewFrames.offerUploaded`), and is drawn at 75% as before.
- **The recorder never waits for the viewfinder.** Without a free texture it draws straight to the encoder. If the phone refuses
  the share group, or the view is made again during a take, both work apart as in 6l (logcat `RawBoyRawRec`: *the file and the viewfinder
  share their pictures: true/false*).
- **Ownership.** Objects in a share group outlive the context that made them, so everything is deleted by hand: by the recorder, or for the
  one picture on the screen when the take ends, by the viewfinder. A new texture in the recorder needs a `release`.
- **A frame is marked for the viewfinder before it is queued** (`RawPreviewFrame.show`): the upload thread can preempt the camera
  thread and be done before a later mark. That cost 4-6 frames a second on the screen.

The RAW viewfinder also no longer adds the still photo's gain in low light (`ViewfinderGain.raw`): it had shown up to a stop
more than the file, which has the frame's own boost and no more, and the live develop had metered by it.

Pixel 9 Pro, debug builds, 45 s takes from about 36 °C, thermal status 0-1, versions alternating. No take dropped a frame:

| Take | Full detail, % of the take | GPU clock, MHz | Recorder, ms a frame | Viewfinder, fps |
|---|---|---|---|---|
| Camera, film look 1080p30, before | 10, 67, 11 | 722, 750, 699 | 19-22 | 28-30 |
| after | 100, 100, 100, 100 | 585, 600, 586, 598 | 21 | 30 |
| Camera, Flat 1080p30, before | 100, 100 | 475, 483 | 13.4, 11.8 | 30 |
| after | 100, 100, 100 | 489, 477, 524 | 10.8, 8.9, 9.9 | 25, 24, then 30 with the mark in time |
| Video, 4K Log 24p, before | 100, 100 | 742, 742 | 25.0, 24.0 | 24 |
| after | 100, 100, 100 | 738, 727, 770 | 23.7, 21.3, 22.1 | 23.5, 23.5, then 24 with the mark in time |

The gain is in the film look: the recorder's time per frame is about the same (it still waits for the GPU at the swap), but now at full
size and at a lower GPU clock. The last take of each "after" row is the final build, one take each. With the focus loupe open during a film take
the viewfinder develops for itself again, and one 5 s stretch of the file fell to 0.8. Not measured: thermal status SEVERE, other phones.

## 6n. The live shader without what a picture doesn't use (2026-12-26)

One develop shader has every slider in it. What is off is skipped as it runs, but the GPU sets each pixel up for the largest
effect in the program (registers, and with them how many pixels it works on at once), on or not. The live renderers (both apps'
viewfinders, ISP and RAW video, RawBoy Video's player and MP4 export) now draw with a version of the same source in which the
uniforms of everything that is off are constants (`gl/LiveShader.kt`), so the driver's compiler leaves that code out. As optimised SPIR-V
the whole shader is 467 KB, the versions 17 to 65 KB. The maths left is the shader's own.

- **Versions:** film (off, mixed with the tone mapper, alone), LUT, bloom, grain, colour denoise, live colour denoise, high-pass
  contrast, halation summed per pixel. A picture that uses anything else (`needsWhole`: masks, leaks, lens corrections, curves...) gets
  the whole shader. A new effect in the shader is in every version until it is added there.
- **No pause when the look changes** (`LivePrograms`, `ShaderMaker`): a picture that needs a version not made yet keeps the last look on
  the screen while it is made on another thread, in a GL context of its own, into the program cache (`GlProgramCache`). It
  happens once per version, app version and driver. The first picture, and phones whose driver gives out no program files, make it
  at once as before.
- **Photos** are still developed by the whole shader.

Pixel 9 Pro, debug builds, three windows (viewfinder, ~21 s) or takes (~22 s) a side, alternating. The GPU lowers its clock when it has
less to do, so the last column multiplies the time by it (sampled every 1.5 s, not locked):

| Picture | Shader | Develop, ms | All GPU passes, ms | GPU clock, MHz | Develop, ms x MHz |
|---|---|---|---|---|---|
| Photo viewfinder, film look | whole | 9.1 | 14.6 | 307 | 2797 |
| | small | 3.1 | 8.6 | 302 | 939 (-66%) |
| Photo viewfinder, LUT look | whole | 14.2 | 16.4 | 637 | 9045 |
| | small | 13.5 | 16.6 | 384 | 5196 (-43%) |
| Photo viewfinder, no look | whole | 14.5 | 16.9 | 360 | 5206 |
| | small | 8.5 | 11.3 | 304 | 2575 (-51%) |
| RAW video 1080p30, film look | whole | 10.4 | 16.3 | 586 | 6083 |
| | small | 4.5 | 10.9 | 566 | 2553 (-58%) |

The film takes kept full detail and dropped no frame on either side; the recorder's whole time a frame went from 20.7 to 14.8 ms. In Flat
takes the file isn't developed; only the screen's develop got shorter (2.4-2.9 to 1.5 ms). The pictures of the two shaders
differ no more than two shots of the same one.

With an empty program cache (the first start after an install or update) the whole shader took 4.1-5.4 s to make, a film look's
version 0.03-0.4 s. Another look's version took 0.34-1.0 s on its own thread: the last look stayed for 0.6-1.6 s, then the new one appeared, every
time (photo, lenses, B&W, video mode, fast switching, RawBoy Video's paused player). The longest gap between frames was
mostly 50-67 ms (33-50 is normal there), but some of these first switches still hitched: 142-150 ms from a film to a LUT look in
2 of 3 tries, 217 ms once from a LUT look to B&W, 100 ms once in video mode. Not measured: battery, temperature over a long take, other phones.

## 6o. The viewfinder's bloom, grain and colour denoise (2026-12-27)

After 6n a look with bloom still took 13.5 ms a frame to develop in the photo viewfinder, against 3.1 for a film look. Leaving
parts out one at a time (Pixel 9 Pro, LUT look with bloom, ms x MHz): full colour denoise about 29,000, without it about 5,500; of those,
bloom was about 2,900 and grain about 1,800.

- **Bloom once a frame** (`gl/BloomPrepass.kt`, all live renderers): the halo's 49 taps and the tail were summed for every pixel of the
  screen. They are smooth, so they are now summed once a frame at the size of the 512 px copy, and the develop reads the sum with one tap. Of the
  tail only the current exposure's bands are scattered. Halation's own pass (`HalationPrepass`) now works beside bloom too.
- **Grain drawn once** (`gl/GrainField.kt`, photo viewfinder): its grain doesn't move, so the shader's own `grainField` draws it into a texture
  the size of the screen when the size or the grain changes, and each frame reads it. Video's grain changes with every frame and is worked out as before.
- **No colour denoise in the photo viewfinder**: the phone has denoised those frames already, and pictures with and without could not be
  told apart at 200% (day, and dark at ISO 3200). *Viewfinder from RAW* does need it (coloured speckle at ISO 3200 without), and
  gets the cheap one of RAW video (`uLiveChroma`), which looked like the full one. `ViewfinderQuality` lost its first step with it.
- **Photos** are developed as before: whole shader, bloom summed per pixel, full denoise.
- **Found on the way:** developed RAW video had the picture's 512 px copy bound where bloom's wide tail belongs, so looks with bloom laid a
  faint, stretched copy of the picture over it (worked out: 0.8 to 3.9% of its light, by look). It now gets the real tail.

The old and the new shader side by side in WebGL: grain differs by at most 0.012 of its standard deviation; bloom at normal exposures by 0.04
levels rms, with single pixels at tiny lights up to 5 levels (9 at the lowest exposure tried).

Pixel 9 Pro, debug builds, 1x lens, 20 s windows, old and new alternating. The old build is measured without any colour denoise, which is
where its own governor put it after about 5 s; the new one never had to lower anything. The GPU's clock is sampled, not locked:

| Photo viewfinder | Build | Develop, ms | All GPU passes, ms | GPU clock, MHz | Develop, ms x MHz | All, ms x MHz |
|---|---|---|---|---|---|---|
| LUT look with bloom (4 windows new, 2 old) | old | 13.6 | 16.7 | 396 | 5382 | 6590 |
| | new | 4.6 | 8.9 | 304 | 1406 (-74%) | 2719 (-59%) |
| No look (2 each) | old | 8.5 | 11.3 | 302 | 2560 | 3420 |
| | new | 3.3 | 6.1 | 302 | 988 (-61%) | 1841 (-46%) |
| Film look | old | | | | 941 | |
| | new | | | | 943 | |

Pictures of the two builds (fixed ISO and shutter, a LUT look and a film look, means of four frames) differ about as much as two runs of the new one: the grain lands on
the same pixels, and nothing shows at 200%. Lens changes, video mode and back, and the focus loupe worked without a black frame or a GL error.

*Viewfinder from RAW* (LUT look, ISO 3200) keeps 30 fps with 6.3 ms of develop at 302 MHz; the old build managed 16-17 fps with its full denoise (50 ms), until it gave
that up (10.5 ms at 639 MHz, 30 fps). RAW video 1080p30 with a bloom look, one 13 s take a side: develop 12.9 to 6.7 ms, all passes 17.3 to 12.4 ms (the copies take 1.2 ms more), the recorder's
whole time a frame 21.5 to 17.1 ms, full size and no dropped frame on either side. The stretched copy, visible as streaks on a wall in the old take, is gone. Not measured: bloom around a real lamp (white paper and a monitor were the brightest things in view), a long hot take, battery, other phones.

## 7. Phased Roadmap

| Phase | Scope | Status |
|---|---|---|
| **Phase 0 — Pixel 9 Pro Probe** | Camera2 RAW capability dump (`[24, 24]` FPS check, `RAW10` check, timestamp source) + 256 MB sequential UFS 3.1 benchmark inside the app. | **Included in Prototype** |
| **Phase 1 — Prototype Recorder & On-Phone Player** | `:app-video` module, native C++ `librawboyvideo.so` (ring buffer + NEON/64-bit `PACKED10` + sequential writer + O(1) reader), 48 kHz synced `.wav`, live RawBoy Film viewfinder, cinema HUD, manual/auto exposure & shutter angle, Clips list, synced on-phone RAW+Audio player, single-frame DNG export, CinemaDNG+WAV export, `tools/rbraw/unpack_cdng.py`, CI signed release APK. | **Implemented** |
| **Phase 2 — Lossless Compression & Graded MP4 Export** | Fast ARM64 NEON lossless Bayer compressor (per-channel DPCM + Golomb-Rice → ~1.9× smaller, ~125 MB/s at 4K 16:9), on-phone GPU export from `.rbraw` + `.wav` → 10-bit HEVC MP4 with Film stock baked in, optional `.motion` gyro recording + post stabilization (`StabPlan`). | Planned |
| **Phase 3 — Pro Monitoring & External SSD** | Live RAW clip zebras / RGB waveform / focus peaking, manual focus pull slider, SAF / USB-C external NVMe SSD recording target (**done 2026-12-07**, §6c), SMPTE timecode & BWF WAV metadata, multi-frame `BurstMerger` still extraction from takes. | Partly implemented |

---

## 8. Pixel 9 Pro Verification Checklist

Once the CI signed release APK is installed on the Pixel 9 Pro:
1. Open **Diagnostics / Probe** (the speedometer button in Capture's top row, beside the guides button and `?`) → inspect `[24, 24]` FPS support on `W`, `UW`, `T`, check `TIMESTAMP_SOURCE = REALTIME`, and run the **256 MB Storage Benchmark** (verify sustained write ≥ 250 MB/s).
2. Shoot a 15-second **4K 16:9** clip at 24 fps with a hand clap in frame (both Auto and Manual 180° shutter). Confirm:
   - HUD holds `~24.0 fps`, `0 drops`, ring buffer stays low (`< 4/24`), write speed `~249 MB/s`.
   - Open **Clips** → play the take on-phone → confirm smooth 24 fps motion, Film look switching works live, and the hand clap aligns visually with the audio click.
3. Pause a frame and choose **Save Frame as DNG** (Player menu) → open in RawBoy Pro / Gallery to verify colour matrix, white balance, black level, and Bayer demosaicing.
4. Shoot a 60-second take to test UFS 3.1 SLC-cache rollover and Tensor G4 thermals (`ThermalMonitor` ladder).
5. Try **2.39:1 Scope** and **2K 2× Crop** modes to verify even Bayer alignment and lower write rates.
