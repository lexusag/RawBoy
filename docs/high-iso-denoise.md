# RawBoy Camera: cheapest high-ISO denoise (plan)

> **Status (2026-12-14):** the owner picked options 0 (gate), 1 (ISP noise reduction), 2 (colour only) and, as an
> experimental setting, 4 (binned 4K); 3, 5, 6, 7 and 8 are skipped for now. Built the same day (see *What was built*
> below), not yet measured on the phone. Estimates marked **est.** come from the shader structure and earlier Pixel 9
> Pro measurements (graded develop ~56 ms per 4K frame, ~16 ms per 1080p frame; 4K linearize ~12 ms).

## What was built (2026-12-14)

- **Gate:** engine `auto/analysis/LiveNoise.kt`. `LiveNoise.colorDenoise(S, O, boost, exposure)` predicts the colour
  denoise slider from the frame's `SENSOR_NOISE_PROFILE` (`CameraController.FrameState.noiseS/noiseO`);
  `LiveNoiseGate` takes the median over 1 s, switches on at 40 (about ISO 800 at 0 EV, from the Pixel 9 Pro DNGs' noise profiles: ISO 22 reads 9, ISO 483 reads 32, ISO 1410 reads 54) and off under 28, and ramps 15 per second
  (`settle()` jumps to the target when a take starts). `CameraViewModel.videoNoise` runs it in video mode and logs
  `RawBoyNoise` once a second. `LiveNoise.PROFILE_TO_CHROMA` (1) is a first guess.
- **Levels:** `CameraSettings.videoDenoise` (`VideoDenoiseLevel`, Settings › *Denoise at high ISO*): Off; Light (on at 40,
  strength × 1, footprint 8 px); Optimal, default (32, × 2, 12 px); High (24, × 3, 16 px); off at 70% of on.
  `ShaderParams.liveChroma` goes up to 3 and `liveChromaFootprint` carries the footprint.
- **Phone check (Light, 2026-12-14, Pixel 9 Pro W, indoors):** graded RAW video's exposure lift (+1.3 to +1.55 EV)
  put the reading at 51-60 at ISO ~500, so the gate was on; colour noise on a flat wall "fell 7-14%", hard to see;
  no measurable GPU cost. That build's filter was a no-op (see *RAW video, colour only*), so the 7-14% was run to
  run noise; to be measured again.
- **ISP video:** `CameraController.setIspNoiseReductionHq` puts `NOISE_REDUCTION_MODE_HIGH_QUALITY` on the video
  request while the gate is on and the lens lists it; the device report lists every camera's modes.
- **RAW video, colour only:** `ShaderParams.liveChroma` → `uLiveChroma` → `liveChroma()` in `main_body.glsl` (kept
  out of `develop.glsl`, which is near the 64 KB limit of a generated Kotlin string): a 3x3 tent of bilinear
  taps of the 512 px base copy the live renderers make every frame, spaced a third of the level's footprint (8-16
  full-res pixels), weighted by luma (2σ) and chroma (4σ) closeness. Graded RAW video only; Flat has no develop
  (and no ISP HIGH_QUALITY either). The first version read a mip level of `uImage` with `textureLod`, but the
  develop pass sets `uImage`'s min filter to plain `GL_LINEAR`, so it only ever read level 0 and changed nothing
  (found in the owner's review): the base copy needs no filter change for the other taps.
- **Experimental binned 4K:** Settings › Experimental › *Softer 4K RAW video at high ISO* →
  `LiveRawVideoRecorder.Config.binnedDemosaic` → `RawVideoFrameRenderer` skips the 5x5 demosaic. Graded RAW video is
  1080p already (4K needs Flat), so this applies to Flat 4K takes that start with the gate on.

The rest of this document is the plan as written before the choice.

## Recommendation in one paragraph

Add a **noise gate fed by the frame's own `SENSOR_NOISE_PROFILE`** (zero GPU cost, already delivered with every
capture result) and use it to switch on, in order: the **ISP's own `NOISE_REDUCTION_MODE_HIGH_QUALITY`** for ISP video
(free for our GPU), then a **chroma-only filter that reads the mipmapped linear texture the viewfinder and the RAW
video renderer already build** (1-3 extra fetches per pixel, est. +0.3-0.6 ms at 1080p, +1-2 ms at 4K), then a
**noise-aware weighting inside the RAW demosaic pass** for RAW video (reuses the taps it already reads). Temporal
denoise is the best quality per millisecond for 1080p RAW video but needs a history buffer and motion rejection, so it
comes after those. Photos already get the full wavelet denoise from measured noise; their cheapest further gain is
turning on the existing burst merge by ISO, not more shader work. AI denoise stays a stills-only, opt-in, off-the-
shutter-path idea.

## Where noise is handled today

| Path | Who denoises now | Gated how | Headroom |
|---|---|---|---|
| **Photo** (DNG → JPEG, `ShotSaver`) | Our develop: wavelet pre-pass (`WaveletDenoise`, 5 levels) + chroma bilateral and coarse stages in `develop.glsl` | ISO table × `NoiseProfile.backIsoScale` (4) / `frontIsoScale` (8), `highIsoDenoise` above equivalent ISO 3200, colour from measured noise (`img.measureNoise()` → `measuredColorDenoise`), LUT/B&W floors | Off the live path, one develop per shot (~0.5 s GPU for everything); not the bottleneck |
| **Photo viewfinder** | ISP (preview stream) alone since 2026-12-27: with the looks' colour denoise on top (up to 147 taps a pixel) it couldn't be told apart in screenshots at ISO 377 and 3200 (Pixel 9 Pro; colour noise 0.4-0.5 of 255 with, 0.5-0.7 without) | — | Fine on the Pixel |
| **Photo viewfinder from RAW** (setting) | RAW video's live colour denoise (`uLiveChroma`), Optimal's strength and footprint on what the look's photo gets (`rawViewfinderChroma`): colour noise 8.6/9.9 of 255 at ISO 3200, 10.3/9.1 with the full denoise, 13.6/18.3 with none | Always on | Fine on the Pixel |
| **ISP video** (`TEMPLATE_RECORD`, SDR/HLG10) | **ISP only**: `VideoPolicy.baseParams` sets `denoise = colorDenoise = 0`, and `CameraViewModel` drops colour denoise in video because its coarse taps took a non-Film clip to 12 fps | None: we never set `NOISE_REDUCTION_MODE`, so the template's default applies (`DebugProbe.logTemplates` prints it) | Develop draws once per frame; 4K has little room |
| **RAW video** (Camera's RAW video, RawBoy Video live takes) | **Nobody.** `RawVideoFrameRenderer` bins 2×2 (1080p) or runs 5×5 Malvar-He-Cutler (4K), then develops with denoise 0. The ISP's spatial and temporal NR are bypassed by design | — | 1080p ~16 ms of 33 ms; 4K ~56 ms, already over a 30 fps frame |

So the gap is video, and RAW video most of all: it is the only path where high ISO reaches the file with no denoise at
all, and the one with the least GPU to spare at 4K.

## The gate (prerequisite, zero GPU cost)

Every capture result carries `SENSOR_NOISE_PROFILE`: per CFA channel `(S, O)` with variance `σ²(x) = S·x + O` for a
signal `x` in normalised raw units. `CameraController.noiseModel` already averages it for the burst merge; RAW video
already copies it per frame (`.rbraw` frame header `noiseProfile[2]`).

- **Predicted noise:** at the frame's metered key `k_raw` (normalised raw units), with `g` the gain the develop puts on
  top (`exposureGain` / `stillGain` / post-raw boost), noise in the shader's sqrt domain is
  `σ_sqrt ≈ sqrt(S·k_raw + O) / (2·sqrt(k_raw)) × sqrt(g)`. That is the same quantity `noise.cpp estimateNoise`
  measures on stills (`NoiseLevel.luma`), so the existing `AutoTone.measuredNoiseSettings` maps it to slider values with no new tuning table. Chroma: the same σ times
  a fixed ratio (fit once, see step 0).
- **Calibration, offline, no phone needed:** the Pixel DNGs in the project files (`IMG_20261030_*.dng`) carry
  `NoiseProfile` and get `estimateNoise`; fit `measured / predicted` per lens once. If the ratio is stable (±20%) the
  profile alone drives the gate; if not, fall back to ISO × noise scale, which is what photos use today.
- **ISP video fallback:** where the profile is missing (some HALs leave it out of video results), use
  `SENSOR_SENSITIVITY × CONTROL_POST_RAW_SENSITIVITY_BOOST / 100 × noiseIsoScale`, the photo ISO table's input.
- **No pumping:** decide on a 1 s moving median, change strength by at most 5 slider units per second, hold while AE
  is converging (`CompensationTracker` already knows), and in video never switch a stage *on* mid-clip from fully off:
  decide at the record start, then only ramp. Hysteresis: on at threshold T, off at 0.7 T.
- **Measurable:** one logcat line per second while live (`RawBoyNoise: iso … boost … S … O … σ_sqrt … → stage chroma
  45, raw 0, temporal 0`), and the stages in force written into the debug `video-debug.txt` report and the device
  report. Low ISO shows `→ off`, which is the proof it costs nothing there.

## Options ranked by cost on the Pixel 9 Pro

GPU ms are per frame on top of today's develop; photo costs are per shot. "Applies to": P = photo, VF = photo
viewfinder, IV = ISP video, RV = RAW video (both apps).

| # | Option | Applies to | Extra cost (est.) | Quality at high ISO | Verdict |
|---|---|---|---|---|---|
| 0 | Gate from `SENSOR_NOISE_PROFILE` | all | ~0 (CPU math per result) | — | **Do first**; every other row hangs off it |
| 1 | `NOISE_REDUCTION_MODE_HIGH_QUALITY` on the record request when gated on (else template default) | IV | 0 GPU ms; possible ISP power or fps cost, to measure | Google's tuned spatial + temporal NR, the best available for ISP video | **Do**, if the mode is listed and holds 30 fps |
| 2 | **Chroma from the mip**: replace the pixel's chroma with the chroma of mip level 1-2 of the linear texture, weighted by luma similarity (joint/cross bilateral, 2-4 taps, ratio chroma as `chromaOf` in `develop.glsl`) | RV, IV (very high ISO only), VF when the governor drops colour denoise | 1080p +0.3-0.6 ms, 4K +1-2 ms (mips already built every frame for the 512 px copies) | Removes the colour speckle and blotches, which are what makes high ISO look cheap; luma noise stays and reads as grain (Film looks add grain anyway). Risk: colour bleed at thin edges, kept down by the luma weight | **Do** — best quality per ms |
| 3 | **Noise-aware demosaic**: in `RawLinearizeProgram`, weight the same-colour samples it already reads (2×2 bin: 4 → a 4×4 same-colour neighbourhood with σ-based weights; full-res MHC: its 5×5 taps) by `exp(-(d/2σ)²)` with σ from the gate | RV | 1080p +0.5-1 ms, 4K +1-3 ms (ALU, few new fetches) | Luma and chroma, mild (one sensor-scale step); also stops the demosaic turning noise into maze/worm patterns, which no later filter can undo | **Do** for RAW video after #2 |
| 4 | **High-ISO 4K from the binned demosaic**: above a gate level, 4K RAW video takes the 2×2-binned 1080p-style linear (half the noise std) and the develop upsamples | RV 4K | **Negative**: pass 1 gets cheaper (no MHC, ¼ of the upload work) | Clean, but detail drops to ~1080p in a 4K file | Offer as the 4K fallback when 4K can't hold 30 fps anyway |
| 5 | **Temporal recursive filter** on the linear texture: `out = mix(cur, hist, α)`, α from `|cur - hist|` against σ (motion rejection), history in RGBA16F; optional global shift from the gyro (`motion/MotionRecording` already samples it at 400 Hz) | RV 1080p (IV already has the ISP's) | 1080p +1.5-3 ms, 4K +4-7 ms (bandwidth: read + write 66 MB per 4K frame); +16 MB (1080p) / +66 MB (4K) memory | Best per ms on a tripod or a still scene (√N at N frames); handheld without the gyro shift it rejects most pixels and gains little; ghost risk on fast motion | Second phase, **1080p only** until 4K has headroom |
| 6 | Existing wavelet pre-pass in video, 2-3 levels at half res | RV 1080p | 1080p est. 8-15 ms | Best spatial quality we have | No for live: eats the 1080p headroom; it stays the photo denoise |
| 7 | **Auto burst merge by ISO** (existing `mergeBurst`, ~3.2× less noise on the Pixel) switched on by the gate above e.g. equivalent ISO 6400 | P | +2-3 s to DNG, ~320 MB peak per merged shot (measured); no extra GPU | The biggest photo gain there is: real signal, so the develop then picks *less* denoise and keeps detail | Do for photos instead of more shader denoise; respect `DeviceMemory.heavyFeatures` |
| 8 | AI denoise (RawNIND, as in #664/#673) on the phone, ONNX Runtime | P only | est. 10-60 s per 12 MP shot on GPU/NNAPI, plus heat and ~100+ MB | Best stills quality | Not in Camera's shutter path. Keep it in Pro/Desktop/Web; on the phone at most an opt-in "clean later" job while charging |

Not worth doing: a denoise pass on the encoder side (the encoder input is display-referred and graded, so noise is
already shaped by the look), or a second ISP stream just to borrow its NR for RAW video (it would double the sensor
readout and break the RAW path's point).

## Why this order

- Rows 0-2 cost under 2 ms even at 4K and attack the ugliest part (colour noise). Row 2 is the one the old colour
  denoise failed at: that one spent many jittered taps per pixel at full resolution; this one reads a mip level that is
  already in memory.
- Row 3 is cheap because the demosaic already fetches those samples; it matters only for RAW video, which has no other
  denoise.
- Temporal (row 5) gives the most luma noise reduction, but it is the only option with a memory and bandwidth bill that
  scales with resolution, and 4K is already over budget.
- Encoders spend bits on noise: at the same bitrate a denoised high-ISO clip should keep more real detail. Measure it
  (below) rather than assume it.

## How to measure activation and cost on the phone

The Pixel 9 Pro is often connected to the owner's Mac; **ask before using it**. All tools exist already:

- **GPU time:** `GpuTimer` stages. Add a `denoise` stage to `RawVideoFrameRenderer.GPU_STAGES` and to the viewfinder's
  timer, so `RawBoyVideo` / `RawBoyViewfinder` lines show it next to `linearize / copies / develop`.
- **Frame rate and drops:** `VideoDropStats` / `RecordingVitals` (already logged per recording), and `ffprobe` of the
  MP4 frame timestamps.
- **ISP NR mode in force:** `DebugProbe.logTemplates` prints the record template's default `nr`; add
  `NOISE_REDUCTION_AVAILABLE_NOISE_REDUCTION_MODES` per camera to the device report, and the applied
  `CaptureResult.NOISE_REDUCTION_MODE` to the per-second gate line; `adb shell dumpsys media.camera` ("Last request
  sent") cross-checks.
- **Heat:** `ThermalLadder` status/headroom over a 10 min take, with and without each stage.
- **Quality:** extract frames with `ffmpeg`, measure std of a flat patch (σ10 high-pass, as the colour-floor work did)
  and a textured patch's high-pass energy (detail kept); stills through the existing shot log line
  (`measured luma … chroma … -> denoise …`).
- **Test matrix:** a dim room, tripod and handheld, W and T, ISO ~200 / 800 / 3200 / 6400+, 1080p and 4K, each stage
  off/on; 2 min per cell, one 10 min take per resolution for heat. Low-ISO cells must show the gate `off` and the same
  GPU ms as today.

## Recommended first step

**Step 0 (measure, no visible change), est. 1-2 days of code + one phone session:**

1. Gate line only: compute `σ_sqrt` from `SENSOR_NOISE_PROFILE` per result and log it (photo viewfinder, ISP video,
   RAW video); fit `measured / predicted` on the project's Pixel DNGs offline.
2. Device report: available NR modes per camera; per-second line: applied NR mode.
3. `GpuTimer` `denoise` stage, and option 2 (chroma from the mip) behind a debug-only `denoise=chroma` switch in
   `video-debug.txt`, plus `nr=hq` for option 1.
4. Run the test matrix above on the Pixel 9 Pro.

**What to decide from it:** the gate threshold (σ at which colour noise is visible after the look), whether the
profile alone predicts measured noise well enough, whether `HIGH_QUALITY` NR holds 30 fps in ISP video, and the real
cost of option 2 at 1080p and 4K. If option 2 is ≤ 1 ms at 1080p and ≤ 2 ms at 4K and the owner likes the frames, ship
it with the gate (step 1), then option 3 for RAW video (step 2), then temporal for 1080p RAW video (step 3).
