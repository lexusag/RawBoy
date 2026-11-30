# Camera: Auto frame colour (plan)

Status: proposal, nothing built. Android first, iOS in the same change (as `docs/features-camera.md` requires).

## What it is

Camera's **Frames** (Pentax 645 / Contax 645 rebate with shoot info) imprint their text in an LED colour chosen in
Settings › Frames › Colour: Amber (default), Slide, Red, Green (`FilmFrameColor`). **Auto** would pick that colour per
photo so it suits the picture: the complement of the picture's main colour, snapped to the nearest real LED colour, with
a plain Amber fallback when the picture has no clear colour.

Not to be confused with Pro's and Auto's *photo view* frame colour (the neutral surround behind the photo, key `D`;
`project files/auto-frame/`), which is a viewing aid and unrelated to exports.

Scope of v1: Pentax 645 / Contax 645 only. The Date stamp has a *style* (Classic / Red LED), not a colour, and is drawn
over the photo; see open question 4.

## Algorithm (`FrameColorPicker`, pure, in the engine)

Input: a small developed picture (128 px long side, linear display RGB after the look, grain and crop), the same pixels
the viewer will see.

1. **Oklab** per pixel (cheap: 128 × 85 ≈ 11 k pixels). Drop pixels with L < 0.12 or L > 0.95 (shadows and paper-white
   carry no hue) and anything with chroma C < 0.02.
2. **Hue histogram**, 36 bins of 10°, each pixel weighted by C² (vivid things dominate, a grey wall doesn't) and by a
   centre weight (cos² falloff, 1 in the middle, 0.4 at the corners: the main subject usually sits there). Smooth the
   histogram with a [1 2 1] circular kernel.
3. **Dominant hue** = peak of the smoothed histogram (not the mean: a blue sky plus orange wall must not average to grey).
   **Confidence** = share of the weight inside ±45° of the peak × mean C of the kept pixels.
4. **Low colour fallback:** if fewer than 3% of pixels survive step 1, or confidence < 0.015, return Amber (today's
   default). B&W mode and `monochromeImprint` never run it (the imprint is already neutral).
5. **Target hue** = peak + 180°. Candidate LED colours are converted to Oklab hue (Amber ≈ 55°, Red ≈ 30°, Slide ≈ 115°,
   Green ≈ 145°); pick the one with the smallest circular distance to the target. A cyan or blue LED is not offered
   (no film data back had one), so blue-green pictures resolve to Red or Amber, orange/red pictures to Green/Slide.
6. **Legibility guard:** Pentax / Contax text sits on the black rebate, so contrast is always high; Contax keeps its
   info on the top strip too. No guard needed there. (For Date stamp, which sits on the photo, see open question 4.)
7. Ties and near-ties (two candidates within 10°): keep the one nearer Amber, the family's signature colour.

Pure function `pick(pixels: ShortArray|FloatArray, w, h): FilmFrameColor`, deterministic, no allocation beyond 36 + 1 k
floats. Same code in Swift (`ios/Engine/app/rawboy/export/`), same unit tests; the web does not need it yet.

## Where it hooks in

**Android** (`ShotSaver`)
- `prepare()` builds `ExportSettings` and `Pentax645Info(color = s.frameColor)` (ShotSaver.kt ~l.614-640) before the GPU
  stage. `a.base` is the 512 px copy *before* the look, so it would pick from the wrong colours (Redscale, Film stocks
  and B&W shift hue a lot). Instead resolve in `finish()` on the `RawBoy-develop` thread, which holds the `ExportGpu`:
  1. `OffscreenDeveloper.renderPreview(shader, preview, 128, h, buf)` with the shot's real `ShaderParams` (look, warmth,
     exposure, grain; the same call Auto's `ThumbnailRenderer` uses),
  2. `FrameColorPicker.pick(buf)`,
  3. `p.export.copy(pentax645 = info.copy(color = picked))` and carry on. The embedded DNG preview and the saved JPEG use
     the same copy, so they agree.
- `frameColor` stays what Settings holds; the picked colour is per shot and never written back.

**iOS** (`CameraViewModel.swift` ~l.1505, where `Pentax645Info(color: s.frameColor)` is built): same, using the Metal
`OffscreenDeveloper.renderPreview`/`ThumbnailRenderer` at 128 px, then the Swift `FrameColorPicker`.

**Shared:** burst-merged shots and ring-buffer frames go through the same `finish`, so nothing special. `Edition`,
Street/Easy mode: Easy forces a plain shot (no frame), unchanged.

## UI and settings

- Settings › Frames, under **Colour** (shown for Pentax 645 / Contax 645): a switch **Auto colour** (off by default, so
  nothing changes for existing users; the owner can flip the default). On: the Colour row greys and reads "Auto";
  off: the manual colour applies as before.
- `CameraSettings.frameColorAuto: Boolean` (pref `frameColorAuto`, iOS `camera.frameColorAuto`). Not part of
  `lastPhotoFrame` logic.
- Optional readout: the shot's JPEG description is untouched; no viewfinder preview (the frame isn't drawn live).
- Strings: add to `StringsUk.kt` and keep `StringsTest` passing; iOS has no catalogue yet.
- Docs in the same change: `docs/camera.md` (Frames paragraph), `docs/features-camera.md` (new row, Android/iOS marks),
  Camera help text, a `changelog/YYYY-MM-DD-camera-auto-frame-colour.md` fragment.

## Performance

One extra 128 px GPU develop (a ~10 ms draw, 128 × 85 × 8 B ≈ 87 KB readback) plus ~11 k Oklab conversions on the
CPU (< 1 ms): well under 1% of a 2.8-3 s shot, on the develop thread that already overlaps the next shot's decode. No
change to the viewfinder or to shutter-to-DNG time. Zero cost when the switch is off.

## Tests and tuning

- JVM (`engine/src/test`) and Swift tests: synthetic fields (blue sky → Red/Amber, green foliage → Red, orange wall →
  Green/Slide, grey / near-black / near-white → Amber, two-colour split picks the larger weight, hue wrap at 0°/360°,
  low-chroma noise doesn't flip the result).
- Contact sheet over the project's raws (`DSCF*.RAF`, `DSC09*.ARW`, the Pixel DNGs) developed with a few looks and Film
  stocks: expected colour per photo reviewed by the owner before any thresholds are frozen. Thresholds above (3%,
  0.015, 0.12/0.95, centre weight 0.4) are starting values, not measured ones.

## Open questions

1. **Complement or analogous?** Complement (default here) stands out; analogous (nearest LED to the dominant hue) looks
   calmer. Could be a second choice under the switch ("Contrast" / "Match").
2. **Colour set.** Auto is limited to Amber, Red, Slide, Green so it still looks like a film data back. Add Cyan / White
   for Auto only?
3. **Consistency across a roll.** A real data back keeps one colour for the whole roll; Auto may change colour from shot
   to shot. Option: lock the colour for the session, or only change when the picture's dominant hue clearly differs
   (hysteresis, needs state across shots).
4. **Date stamp.** Its two styles (Classic orange, Red LED) are drawn on the photo's corner, so legibility there matters:
   pick the style whose colour differs most from the corner patch, or leave it out of v1.
5. **Pro / Auto / web exports.** They share `Pentax645Frame` and `ExportSettings.frameColor`; the picker lives in the
   engine, so adding Auto there later is a UI-only change, but the web needs a TS port.
6. **Default.** Off, as proposed, or on for new installs?
