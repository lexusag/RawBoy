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
2. **Crop before packing** (always even `cropX`, `cropY`, `cropWidth`, `cropHeight` to preserve CFA phase) and **bit-pack 10-bit sensor samples into 5 bytes per 4 pixels** in native C++ (ARM64 NEON / 64-bit word packing) before writing sequentially to one container file.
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
| 44 | `uint32` | `pixelFormat` | `1`=`PACKED10` (4 px → 5 B), `2`=`RAW16`, `3`=`LOSSLESS10` (default: row-independent same-CFA DPCM + 16-pixel block bitpacking, bit-exact 10-bit, ~2× smaller) |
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
  - Zero-padded to the next 4096-byte boundary before the following `"RBFM"` header.

### 3.3 Footer Index (`"RBIX"`)

Written on clean stop for O(1) seeking in the on-phone player and frame grabber:
- `magic` (`"RBIX"`), `count` (`uint32`), followed by `count` × 24-byte entries `{ uint64 fileOffset; int64 timestampNs; uint32 payloadSize; uint32 flags; }`.
- If a recording is killed mid-take (`indexOffset == 0`), `RawVideoReader` walks `"RBFM"` chunk headers sequentially from offset `4096` to recover every complete frame.

---

## 4. Audio Recording & Sample-Accurate A/V Sync

1. **Capture:** `AudioRecord` at 48,000 Hz, 16-bit stereo PCM, preferring `MediaRecorder.AudioSource.UNPROCESSED` (raw Pixel mic without aggressive AGC/noise suppression), falling back to `CAMCORDER` → `MIC`.
2. **Clock alignment:**
   - Every RAW frame's `SENSOR_TIMESTAMP` is on `CLOCK_BOOTTIME` (exposure start of row 0). Frame 0's exposure midpoint is `tVideo0 = timestampNs + exposureTimeNs / 2`.
   - `AudioRecord.getTimestamp(ts, AudioTimestamp.TIMEBASE_BOOTTIME)` yields exact `(framePosition, nanoTime)` pairs on `CLOCK_BOOTTIME`.
   - Sample 0's exact start time is `tAudio0 = ts.nanoTime - round(ts.framePosition * 1e9 / sampleRate)`.
   - Taking the median of several anchored timestamps during the take rejects single-call jitter and exposes any audio-vs-sensor crystal drift.
3. **Sync offset:** `audioOffsetUs = (tAudio0 - tVideo0) / 1000`.
   - Negative `audioOffsetUs`: audio started before frame 0 → trim the first `|-audioOffsetUs|` µs of PCM on playback/export.
   - Positive `audioOffsetUs`: audio started after frame 0 → delay playback / prepend silence by `audioOffsetUs` µs.
4. **VFR / Drop compensation:** Because every frame stores its true `timestampNs`, the on-phone player paces frames against the audio clock (`AudioTrack.getPlaybackHeadPosition()`), and the CinemaDNG exporter (`tools/rbraw/unpack_cdng.py`) optionally inserts duplicate frames for any dropped slot so fixed-24 fps timelines in DaVinci Resolve stay locked to the WAV.

---

## 5. Camera2 Pipeline & Cinema Exposure Controls

- **Session:** `RAW_SENSOR` `ImageReader` (`maxImages = 10`) on the active back lens (`UW` / `W` / `T`), RAW-only repeating request (no ISP preview stream on Tensor; automatic fallback to adding a SurfaceTexture preview target if a device rejects RAW-only).
- **24 fps pacing:**
  - **Auto / Shutter-Angle hybrid:** requests `CONTROL_AE_TARGET_FPS_RANGE = [24, 24]` when advertised by the lens; if AE is OFF (Manual or 180°/90° locked shutter), sets `SENSOR_FRAME_DURATION = 41_666_667L` (`1e9 / 24`) explicitly so the sensor hardware locks to exact 24.000 fps even if AE ignores `[24, 24]`.
  - **180° shutter reality:** At 24 fps, 180° = `1/48 s` (`20.83 ms`). Because the Pixel 9 Pro main lens is fixed at f/1.68, daylight shooting at 1/48 s requires an ND filter; without one, **Auto Shutter** lets exposure shorten below 1/48 s while keeping 24 fps cadence, and **Manual ISO + Shutter** (`180° 1/48`, `90° 1/96`, `45° 1/192`, `1/250`, `1/500`, `1/1000`) gives full manual control.
  - **AE Lock** (toggleable, with optional auto-lock on record start) prevents stepped exposure jumps mid-take.
  - **Focus:** `CONTROL_AF_MODE_CONTINUOUS_VIDEO` with tap-to-focus and AF lock.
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

## 6b. MP4 export options and stabilization (2026-12-05)

The **MP4** button (Clips and the player) opens an export sheet:

- **Size:** 1080p (long edge 1920, fast 2×2 Bayer bin) or **4K** (3840, full-resolution 5×5 Malvar-He-Cutler GPU Bayer demosaic). A take is never upscaled: a 2K-crop take exports at its own size, and the 4K choice is disabled for takes narrower than ~3600 px.
- **Bitrate** (H.264, 24 fps): Low / Standard / High = 12 / 24 / 48 Mbit/s at 1080p and 50 / 100 / 150 Mbit/s at 4K. Both `GradedMp4Exporter` and `StabRenderer` clamp to what the phone's encoder supports.
- **Stabilization:** On renders the graded picture through RawBoy's stabilizer (the engine's `Stabilizer`, shared with RawBoy Camera: `StabPlan` + `StabRenderer`), using the gyro recorded with the take. It needs `take.motion` (and `OIS OFF` on lenses that do not report `STATISTICS_OIS_SAMPLES`, such as Pixel 9 Pro `W`; the export sheet checks this up front).

How it works: with **GYRO** on (capture screen chip, off by default since 2026-12-05: the 400 Hz sensors, the OIS sample stream and the second file slowed capture down) a take records motion data beside `take.rbraw` as `take.motion` (`RawVideoCameraController.startMotion` → engine `MotionRecording`, the same `.motion` format as RawBoy Camera: gyro + accelerometer at up to 400 Hz, each frame's exposure/rolling-shutter/intrinsics/OIS samples, and which frame went into the take at which time). Frames are timed as the exporter stamps them (time since the first frame). A stabilized export grades into a temporary MP4 at the final size and twice the bitrate (`StabilizedMp4Exporter`, `Options.outputFile`), then `Stabilizer.render` writes `<take>_<look>_<size>-stab.mp4` and the temporary file is deleted. The picture is cropped to about 70% (the stabilizer's margin) and the export takes roughly twice as long. Takes without motion data (recorded earlier, no gyroscope, camera timestamps not on the sensor clock) and lenses that keep their optical stabilization without sending lens-shift samples export as plain graded MP4s, with the reason in the toast.

Notes: the motion header is rewritten at export with the video's size, rate and bitrate; the lens's picture-per-gyro gain is RawBoy Camera's Pixel 9 Pro (Tensor) fit and 1.0 elsewhere (`MotionGains`), not yet fitted to this app. Not yet checked on a phone.

---

## 7. Phased Roadmap

| Phase | Scope | Status |
|---|---|---|
| **Phase 0 — Pixel 9 Pro Probe** | Camera2 RAW capability dump (`[24, 24]` FPS check, `RAW10` check, timestamp source) + 256 MB sequential UFS 3.1 benchmark inside the app. | **Included in Prototype** |
| **Phase 1 — Prototype Recorder & On-Phone Player** | `:app-video` module, native C++ `librawboyvideo.so` (ring buffer + NEON/64-bit `PACKED10` + sequential writer + O(1) reader), 48 kHz synced `.wav`, live RawBoy Film viewfinder, cinema HUD, manual/auto exposure & shutter angle, Clips list, synced on-phone RAW+Audio player, single-frame DNG export, CinemaDNG+WAV export, `tools/rbraw/unpack_cdng.py`, CI signed release APK. | **Implemented** |
| **Phase 2 — Lossless Compression & Graded MP4 Export** | Fast ARM64 NEON lossless Bayer compressor (per-channel DPCM + Golomb-Rice → ~1.9× smaller, ~125 MB/s at 4K 16:9), on-phone GPU export from `.rbraw` + `.wav` → 10-bit HEVC MP4 with Film stock baked in, optional `.motion` gyro recording + post stabilization (`StabPlan`). | Planned |
| **Phase 3 — Pro Monitoring & External SSD** | Live RAW clip zebras / RGB waveform / focus peaking, manual focus pull slider, SAF / USB-C external NVMe SSD recording target, SMPTE timecode & BWF WAV metadata, multi-frame `BurstMerger` still extraction from takes. | Planned |

---

## 8. Pixel 9 Pro Verification Checklist

Once the CI signed release APK is installed on the Pixel 9 Pro:
1. Open **Diagnostics** (gear/info icon) → inspect `[24, 24]` FPS support on `W`, `UW`, `T`, check `TIMESTAMP_SOURCE = REALTIME`, and run the **256 MB Storage Benchmark** (verify sustained write ≥ 250 MB/s).
2. Shoot a 15-second **4K 16:9** clip at 24 fps with a hand clap in frame (both Auto and Manual 180° shutter). Confirm:
   - HUD holds `~24.0 fps`, `0 drops`, ring buffer stays low (`< 4/24`), write speed `~249 MB/s`.
   - Open **Clips** → play the take on-phone → confirm smooth 24 fps motion, Film look switching works live, and the hand clap aligns visually with the audio click.
3. Tap **Save DNG** on a paused frame → open in RawBoy Pro / Gallery to verify colour matrix, white balance, black level, and Bayer demosaicing.
4. Shoot a 60-second take to test UFS 3.1 SLC-cache rollover and Tensor G4 thermals (`ThermalMonitor` ladder).
5. Try **2.39:1 Scope** and **2K 2× Crop** modes to verify even Bayer alignment and lower write rates.
