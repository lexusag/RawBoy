# Feature matrix: RawBoy Camera

What RawBoy Camera does on **Android** (`app-camera`, `app.rawboy.camera`) and on **iOS** (`ios/Camera`), and which
release first shipped each feature. The editors (Pro, Auto, Browse, Packer) are in [features.md](features.md). There is
no web or Desktop camera (a Mac or browser has no RAW camera path here), so those columns don't exist.

Written 2026-11-17 against `main` at 4cbc445; updated 2026-11-22 (at 1af5290) for the iOS Random light leak and the Android
video changes since (motion data, stabilized copies, no dropped frames). The original sources were from the Camera entries of `CHANGELOG.md` (dated by the first tag that
contains each: `git blame` + `git tag --contains`), `docs/camera.md`, `docs/video.md` and the two source trees. Nothing
was run (no phone or emulator in the session). RawBoy Film (`app.rawboy.camera.film`) was merged into Camera's Film mode
in v1.7.0 (2026-10-31); its own history before that is not listed.

Marks: ✓ has it · ✓ 1.x.y has it from that release (shown when later than the first) · ◐ partly · — missing · n/a not
possible or not intended · ? inferred from the changelog, not checked in the code. `≤1.1.1` = before the 2026-10-18
baseline (the history before v1.1.1 was squashed).

The phones differ at the hardware layer, not by neglect: Android drives Camera2 (RAW_SENSOR, one logical + physical
lenses, burst merge), iOS drives AVFoundation (**ProRAW at 12 MP by default**, one physical lens at a time).

## Capture

| Feature | Since | Android | iOS | Notes |
|---|---|---|---|---|
| Live viewfinder developed with Auto's pipeline and a look | ≤1.1.1 | ✓ | ✓ | Same shader as Pro and Auto; the viewfinder is calibrated against the raw after each shot; pauses rendering and per-frame readbacks while Settings is open (unless recording video) |
| **Scene recognition map** (`SceneRecognition`): sunny day with blue sky brightened moderately, grey overcast sky lifted about +1 EV (highlight-safe, live viewfinder + saved shots) | unreleased | ✓ | ✓ | Extensible `CameraScene` → `SceneAdjustment` map in the shared engine; sunny blue-sky scenes lift up to +0.45 EV and grey-sky scenes (grey covering the upper half, overcast light level) up to +1 EV, smoothly blended by sky share and light level and guarded against clipping |
| Raw capture (DNG): RAW only by default, optional **Also save JPEG**, **Embedded preview** (`3000 px` / `12 MP` @ Q85 via Adobe DNG SDK) or **Pure RAW** | ≤1.1.1; RAW-only + preview unreleased | ✓ Camera2 `RAW_SENSOR` | ✓ ProRAW (Bayer as a setting) | RAW off by default since 1.1.6; when on, saves DNG only with a 3000 px Q85 processed preview by default (optional 12 MP @ Q85, or Pure RAW skipping develop) |
| Lenses UW / W / T, selfie | ≤1.1.1 | ✓ | ✓ one physical lens at a time | |
| Full-resolution raw (50 MP / 48 MP) | 1.5.7 | ✓ | ? | Android remosaics Quad-Bayer into a standard DNG (`MaxResDngWriter`); iOS follows the system 48 MP option |
| **Merge 8 frames** (burst, align + merge, On / Auto / Off) | ≤1.1.1 | ✓ | — | HDR+-style merge in C++ (`burst_merge.*`); iOS relies on ProRAW's own merge. Frame merging Auto by default 1.5.7; written into the photo's description 1.10.6 |
| Digital zoom up to 10× | 1.10.1 | ✓ | — | Compact zoom control 1.10.2, can be hidden 1.10.3 |
| Tap to focus and meter | ≤1.1.1 | ✓ | ✓ | More precise ring (5% square) 1.5.3; iOS 26 needed for the small square |
| AF LOCK, drag the ring with a 3× loupe | 1.5.3 | ✓ | ✓ | |
| **AE LOCK and WB LOCK** (exposure and white balance locks in photo and video modes, independent of focus lock) | 1.10.7 (video AE); unreleased (WB + photo mode) | ✓ | ✓ | Locks camera AE (`CONTROL_AE_LOCK` on Android; `exposureMode` `.locked` on iOS) and holds the live/shot develop exposure so recomposing does not re-meter it; white balance locks with LOCK under WB in the manual controls (Android: the develop's white, AWB keeps running; iOS: `whiteBalanceMode` `.locked`). No lock button on the picture; one lock chip (AF LOCK, AE/AF LOCK, TRACKING). iOS also: **AE LOCK** from EV off 0 or a press and hold; compare moved to an eye button |
| **Track the subject after a tap** (off by default) | 1.6.0 | ✓ | ✓ | `PatternTracker` shared; iOS untested on the phone when added |
| Brightness slider that also sets exposure compensation | 1.6.2 | — | — | Brightness holds in low light: 1.7.3; replaced by Exposure (below) on both |
| **Exposure** slider as in P mode: −3..+3 EV in thirds, AE meters at 0, the viewfinder adds it in the develop, stills (and bursts) exposed by hand along a program line (time to 1/30 s, ISO, time to the still limit; flicker-safe), the rest digital | unreleased | ✓ | ✓ | `ExposureProgram` (iOS: `setExposureModeCustom` per still, no bursts; both Android & iOS video drive hardware AE bias directly); Android ring-buffer, flash and long exposure frames: develop only |
| Info readout: shutter · ISO · kelvin, always shown; held values yellow with ✕ back to auto | unreleased | ✓ | ✓ | Shows the program's exposure for the next photo, photo and video; a tap opens the manual controls. iOS: in the top bar (landscape: at the top of the picture; timer, Saving and Retry stand next to the flash). Android: a pill at the top middle of the picture, EV added off 0, Street mode keeps its corner readout; the Settings switch is gone (`capture/InfoReadout.kt`, `ui/ManualPanel.kt` `InfoReadoutBar`) |
| **Held values in the info readout + one lock chip**: yellow values, ✕ = auto; chip AE/AF LOCK, AF LOCK or TRACKING on one row with the eye and histogram | unreleased | ✓ | ✓ | `capture/InfoReadout.swift`; Android `capture/InfoReadout.kt`, `ui/ManualPanel.kt` (`InfoReadoutBar`, `LockChip`: the chip sits under the readout) |
| **Manual values stay over a lens, selfie or photo/video switch** (ISO, shutter, WB, EV, AE LOCK); out of range: the nearest with a note, the wanted one comes back. A second tap on the selected name in the panel = auto | unreleased | ✓ | ✓ | ISO and shutter set aside in video, on lenses without them and where the flash fires; `ManualExposure.moved`; iOS `AeLock.cameraRestarts`, `CameraViewModel.carryManualValues`; Android `CameraViewModel.carryManualTo`, AE LOCK relocks after 4 analysed frames |
| **Vertical swipe on the viewfinder**: Exposure in thirds with a ruler (mark fixed at the middle, ticks follow the finger) and haptics; the shutter while ISO and shutter are set by hand (Android: the shutter too while it is set by hand) | unreleased | ✓ | ✓ | iOS `ViewfinderSwipe` (`capture/CameraOrientation.swift`), `ui/SwipeRuler.swift`; Android `ui/ViewfinderSwipe.kt` (port, same numbers, `ViewfinderSwipeTest`), `ui/SwipeRuler.kt` |
| **Fixed viewfinder zone**: controls over the picture don't move between photo and video; the frame letterboxes inside | unreleased | ✓ | ✓ | `CameraLayout`; Android `ui/CameraGeometry.kt` (`PortraitGeometry`, tested) |
| Active format line under Video settings | unreleased | — | ✓ | `1080p · 30 fps · HEVC 10-bit` |
| Warmth slider | ≤1.1.1 | ✓ | ✓ | Becomes the filter in B&W mode |
| Look strength | ≤1.1.1 | ✓ (in Settings since 1.14.8) | ✓ | |
| Flash: Focus-flash (torch focus, then the flash) | ≤1.1.1; only mode 1.3.0 | ✓ manual flash exposure | ◐ the camera's own flash AE | Flash exposure at zoom 1.10.0 |
| Selfie flash (screen flash with a lit frame) | 1.10.0 | ✓ | — | |
| Self-timer (2 / 5 / 10 s), experimental | 1.14.3 | ✓ | — | Behind Settings › Experimental |
| Long exposure (5–60 s), experimental | 1.14.3 | ✓ | — | Gathers light in dark scenes 1.14.5 |
| **Video** (PHOTO / VIDEO pill; HEVC; look baked in; AE/WB LOCK; quality Low / Optimal / High; 24 / 30 fps; 10-bit) | 1.10.1 prototype; 1.14.7 not experimental; 10-bit / 24 fps / thermal ladder unreleased | ✓ | ✓ | Android: dedicated `TEMPLATE_RECORD` 16:9 session, 10-bit HLG10 → 10-bit HEVC Main10 (12 / 22 / 35 Mbit/s, SDR/8-bit fallback), 24 or 30 fps, real-camera `VideoDevelopPolicy` (no AutoTone pumping, hardware AE bias), 3-way Video stabilization (`Off` / `Optical` / `Standard` EIS+OIS), zero-GC muxing & `ThermalLadder` long-take protection. iOS: tiered 10-bit Apple Log (Pro) → 10-bit HLG BT.2020 (iPhone 12+) → SDR DisplayInverse, 24 or 30 fps, 10-bit HEVC Main10 BT.709 (12 / 22 / 35 Mbit/s), camera-driven GPU pipeline |
| Video: flat video for grading (Apple Log) | 1.10.8 | ✓ | — | 0 EV on 10-bit HLG10 (`-flat.mp4`), +1.0 EV on 8-bit SDR (`-flat+1.0ev.mp4`); not planned for iOS |
| Volume buttons take a photo | ≤1.1.1 | ✓ | ✓ volume + Camera Control click | Launching from Camera Control would need a LockedCameraCapture extension: not done |
| Shutter sound (optional) | 1.3.0 | ✓ | ✓ 1.4.7 | iOS 18: `isShutterSoundSuppressionEnabled`; always on where the law requires |
| Level and Grid options | 1.10.0 | ✓ | ✓ | Level follows the horizon 1.15.12, moves smoothly 1.15.1 |
| QR codes (Open, Join Wi-Fi, Email, Call, Message, Map, Copy) | 1.5.6 | ✓ ZXing | ✓ AVFoundation | |
| Smudged lens warning ("The lens looks smudged: wipe it") | unreleased | — | ✓ iOS 26 | AVFoundation's lens smudge detection; Settings › Viewfinder › Smudged lens warning (on by default); photo mode only |
| **Internal gallery** (full-screen pager with pinch-to-zoom, swipe down → All Photos grid, swipe up → EXIF info, pull down at top → close, inline video playback, RAW+JPEG pairing, Share / Share RAW, Edit in RawBoy, Delete, 3-column grid with filters and long-press multi-select, startup & video thumbnails) | unreleased | ✓ MediaStore (no `READ_MEDIA_IMAGES`, lock-screen session mode) | ✓ PhotoKit (`RawBoy Camera` & `RAW` albums, add-only session fallback) | Tapping the thumbnail opens the latest shot directly inside the camera; Android also offers one-tap **Open in Photos** and **Edit** in RawBoy Pro |
| Geotag (JPEG and DNG GPS tags) | 1.4.0 | ✓ | ✓ 1.4.7 | Android writes a full GPS IFD into the DNG (`DngGps`) |
| Landscape layout (controls on the right edge) | 1.7.0 | ✓ | ✓ | iOS (unreleased): the picture takes the full height between two narrow columns, the shutter's always opposite the Dynamic Island; readout, histogram, lenses and manual panel lie on the picture; only stop and manual controls stay while recording |
| Upright video picture 9:16 at full width, under the buttons | unreleased | — | ✓ | No side bars; buttons stay where they are in photo mode |
| **Clean screen**: flash, RAW and Settings on top; stock name, film button, shutter and manual controls button under the picture; Film, B&W, Filter and Warmth in the stock tray; Frames and Help in Settings | unreleased | ✓ | ✓ | Android (2026-12-13): stock name under the picture; Film, B&W, and Filter or Warmth in the stock tray, the manual controls' button beside the name; Frames, Portrait, Burst and Help stay in the top bar |
| **Help by topic** (a list of six topics, each on its own page with a few short sentences) | unreleased | ✓ | ✓ | Android (2026-12-13): `CameraHelpTopics` in `ui/Help.kt`, from the top bar's ? and Settings › Help; the full reference stays as **All controls** after the topics |
| **Manual controls panel** (ISO, shutter, WB in kelvin, EV on a horizontal dial under a fixed pointer; a row of usual values; AUTO; WB LOCK; AE lock button for EV) | unreleased | ✓ | ✓ | Android (2026-12-13): `ui/ManualPanel.kt`, `capture/ManualExposure.kt`, `ManualWhite.kt`, `DialMath.kt`; ISO and shutter stream to the viewfinder with AE off (over 1/15 s shortened, the ISO and then the develop make up the light) and expose stills and bursts (`CameraController.setManualExposure`, `captureDng(manual)`); WB is the develop's kelvin (AWB keeps running, the DNG keeps the as-shot white); the panel's button sits right of the stock name, the sliders stay. iOS: WB kelvin 2000–10000 K (`capture/ManualWhite.swift`); ISO and shutter by hand, photo mode only, EV off meanwhile, the viewfinder follows the frames' own light and ends at the photo's (`capture/ManualExposure.swift`); AUTO a filled pill while automatic; ProRAW shots by hand (and Exposure ≠ 0) use `.speed` prioritisation so the DNG keeps the set ISO/shutter; `ui/ManualPanel.swift`, dial and ruler geometry `capture/DialMath.swift` |
| Short screens (16:9 phones such as the Pixel 2): top bar and controls over the viewfinder, which takes the full width | unreleased | ✓ | — | `CameraLayout` switches when the stacked picture would be under 90% of the width |
| **Easy mode** (Settings › Easy mode, off by default; prototype): viewfinder, lenses, RAW, Frames, flash, Photo / Video, Colour / B&W (default film stock, or Film + B&W on the default mono stock) and a 96 dp shutter; a short Settings sheet | unreleased | ✓ | — | Forces a plain shot without changing the stored settings (`CameraSettings.effective`): no leak, Exposure/Warmth, timer, long exposure, tracking, flat video, motion data, histogram, grid, level or zoom buttons; merging on Auto; no hold-to-compare or loupe |
| **Street mode & fast start** (double-press power button, off by default, pinned **Street** shortcut, Quick Settings tile, Settings › Street mode): instant cached camera open + binary GL shader cache + frame-0 live preview + queued early shutter + Snap Focus (`AF`/`1.5m`/`2.5m`/`5m`/`∞`) + min shutter floor + 3-frame single-shot ZSL + Easy-mode Colour / B&W | unreleased | ✓ | — | Fast-start pipeline (`FastLensCache`, early `preopen`, `GlProgramCache`, `FastPreviewProgram`, off-lock DNG write, Baseline Profile) speeds up all modes; Street mode forces single-frame/ZSL capture without changing stored full-camera settings; iOS parity planned next |
| **Instant capture** (Settings › Photo, on by default): the shutter never waits for the previous photo (iOS 17 responsive capture + fast-capture prioritisation where the iPhone reports support) | unreleased | — | ✓ | iOS counterpart of Street mode's instant capture; zero shutter lag isn't offered for RAW on iOS, so there is no frame ring. Rest of Street mode (launch, Snap focus, min shutter) not ported yet |
| Lock-screen camera, double-press power button (opens `W` by default, or **Last opened** / any selected lens via Settings › Power double-press camera) | 1.5.5; 1.5.6; camera choice unreleased | ✓ | — | iOS: not done (needs LockedCameraCapture) |
| **Keep screen on** (Settings, on by default): the phone doesn't lock while the camera is shown | unreleased | — | ✓ | `updateIdleTimer` |
| **Idle power saving**: a slower viewfinder after 30 s without use, dimmed after 60 s, the camera asleep after 90 s (half that when hot (iOS: from *serious*) or in Low Power Mode); **Tripod** switch turns it off until you leave | unreleased | ✓ | ✓ | `capture/IdlePolicy.swift`; Android (`IdlePolicy.kt`) has its own stages (ZSL ring after 10 s, dim 60 s, stream stop 90 s; halved from SEVERE or in Battery Saver) with the same Tripod switch, **Stay awake on the charger** and heat rule |
| **Tiered notices**: info goes by itself, a warning stays while its state lasts, a critical card until ✕ or Retry | unreleased | — | ✓ | `view/Notices.swift` (Pro and Auto use the same cards) |
| Opens fast and saves while locking right after a shot | 1.5.7 | ✓ foreground service + wake lock | n/a | |
| Saves back off when memory is low | 1.10.9 | ✓ | ? | |
| Samsung tablets / phones match the viewfinder better | 1.8.11; 1.10.8 | ✓ | n/a | |
| **Phone profiles** detected at start (chip, maker, model layers; *Phone profile* line in Settings) | unreleased (branch `camera-device-compat`) | ✓ | n/a | Pixel 9 Pro (Tensor) and OnePlus 11 measured; others neutral. See [camera-platforms.md](camera-platforms.md) |
| Share device report (Settings) | unreleased (same) | ✓ | — | Plain text through the share sheet, for tuning a new phone |
| Collect tuning data (Settings) | unreleased (same); iOS unreleased | ✓ | ✓ | Viewfinder/photo 512 px copies of the next 10 shots + the camera's log, zipped with the device report for the share sheet. iOS also keeps a 256 px full-resolution crop and a `<n>-shot.txt` (ISO, shutter, measured noise, denoise, decode/develop timings) per shot, and its report lists every camera format's ISO and shutter range |
| Viewfinder steps down when the GPU can't keep up (colour denoise off, then 75% / 50% resolution) | unreleased | ✓ | ✓ | `ViewfinderQuality`, from each frame's GPU time; for older Android phones and older iPhones (iPhone 11). Photos unchanged |
| Denoise self-tunes to an untested phone's sensor (Bayer RAW) | iOS unreleased | n/a (phone profiles) | ✓ | `NoiseSelfTuning`: the ISO table's noise scale learned per lens from each shot's measured noise; ProRAW and the iPhone 17 Pro Max keep the hand-set 4 / 8. iPhone 11 Pro fitted from a tester's zip (W 16, T 24). Luma follows the shot's measured noise (Auto's calibration) except on lenses a zip fitted, which keep the learned ISO table scale |
| Lenses without RAW left out (falls back to the wide lens) | iOS unreleased | n/a | ✓ | The iPhone 11 / 11 Pro ultra-wide and selfie camera (the flip button hides); learned on the phone |
| **Show cameras without RAW** (Settings, off by default, warns first): lenses without RAW listed too, shooting the phone's JPEG developed like a JPEG in Auto | unreleased | ✓ | ✓ | Lower quality than RAW; no DNG kept. Android: no burst, ZSL, raw viewfinder, max resolution, depth, long exposure or flash on them; iOS keeps the iPhone's flash |
| Cameras without RAW: **Exposure set in the camera**, half grain, no glow from a white sky | unreleased | ✓ manual still | ✓ AE bias | Develop no longer adds the EV to the finished JPEG; bloom/halation cap a JPEG's light at a raw's clip |
| Cameras without RAW: **HEIF in Display P3** from the phone | unreleased | — (JPEG, quality 100) | ✓ | Less compression damage, reds past sRGB kept; viewfinder linearises P3 |
| **Save as HEIC** (Settings › Saving; off by default) | unreleased | ✓ hardware encoder only | ✓ | About half a JPEG's size, 8-bit, EXIF kept; Android shows it only with a hardware HEIC or constant-quality HEVC encoder |
| **4K video** (experimental: 3840 × 2160 at 24/30 fps, 10-bit HLG10 where supported, mipmapped preview, 30 / 50 / 80 Mbit/s) | unreleased | ✓ | — | Settings › Experimental; vitals, drops, thermal ladder and 4K capabilities in the device report |
| Video motion data + **Stabilize after recording** + **Horizon lock** (experimental, 16:9 `-stab.mp4` copy) | unreleased | ✓ | — | Async `.motion` writer, streaming reader, 4:3 → 16:9 crop (`0.88` horiz / 34% vert margin), 9-tap Catmull-Rom bicubic, Brown-Conrady distortion, drift subtraction, pan-aware smoothing, optional accelerometer Horizon lock, lenses with OIS on and no lens-shift samples stabilized through a modelled lens (`OpticalModel`); rendered under a `dataSync` foreground service with a result notification; gallery **Stabilize** button re-renders from the `.motion` file; Settings › Experimental |
| **Merge progress line**: a thin amber line along the top of the viewfinder while a burst (or the continuous RAW ring buffer's frames) merges | unreleased | ✓ | — | iOS has no merge of its own; Settings › Photo › Continuous RAW ring buffer (moved out of Experimental) |
| **Highlight bracket in burst merge** (experimental: 2 frames at −2 EV in normal and hybrid ZSL bursts, packed into a 16-bit linear DNG with extended `BaselineExposure` for +2 EV postprocessing highlight headroom without an HDR look) | unreleased | ✓ | — | Settings › Experimental (off by default, hidden under 6 GB RAM); `BurstMerger(extendHighlights)` + `MaxResDngWriter.LevelsOverride`; iOS relies on ProRAW's own merge |
| **Low-RAM phones**: under 6 GB, Portrait, depth, burst merge, ring buffer, 4K and motion data are hidden (override in Experimental) | unreleased | ✓ | — | `DeviceMemory`, docs/low-ram.md |
| **Save depth map in DNG** + **Generate portrait in camera** (experimental) | unreleased | ✓ | — | Settings › Experimental. **Depth from**: the lens's depth sensor (`DEPTH16`), its dual-pixel autofocus data (Pixel 9 Pro back lenses) or an AI estimate (Depth Anything V2 Small, any lens; also the fallback). Appended to the DNG as an `RBDP` trailer (kept by the lossy JPEG XL re-save); with the second switch the saved JPEG gets portrait blur from it. **Calibrate dual-pixel distances** (once, with ARCore): the main lens's maps then carry millimetres (trailer v2). Top bar **Portrait** button: toggles both switches on and off together |
| **Viewfinder from RAW** (Settings › Viewfinder, off by default) | unreleased | ✓ | — | The viewfinder is developed from the RAW_SENSOR stream instead of the ISP's preview; offered where the phone profile allows (Tensor). AVFoundation has no raw video stream, so iOS can't have it |
| Video on phones whose standard encoder path fails (probe) | unreleased (same) | ✓ | — | OnePlus 11 records through the encoder's own GL context |

## Looks and output

| Feature | Since | Android | iOS | Notes |
|---|---|---|---|---|
| Look & stock picker: non-blocking bottom-docked tray with family filters (Colour negative, Cinema print, Slide; Colour, Experimental) and 1-line character notes per stock | ≤1.1.1; tray/groups unreleased | ✓ | ✓ | Keeps the upper viewfinder live while auditioning stocks; Pro's stock dropdown also groups film stocks with notes |
| **Swipe viewfinder to switch stock/look** (orientation-aware horizontal swipe + background neighbour preloading; Android: transient HUD; iOS: animated name and note under the picture, also for a pick in the stock tray; the name under the lenses changes sideways) | unreleased | ✓ | ✓ | Wraps through the active mode's list with haptics; locked during video recording and in Android Easy/Street modes; TalkBack / VoiceOver step actions |
| **Film mode** (12 stocks in Colour negative, Cinema print & Slide families, grain, halation) | 1.7.0 (was RawBoy Film) | ✓ | ✓ | On by default; its own pick |
| **B&W mode** with filters (None, Yellow, Orange, Red, Green) | 1.6.3 | ✓ | ✓ | Filter as a menu 1.8.5; the DNG stays colour |
| **B&W film colour response** (filter None: the stock sees colour) and finer grain on the soft stocks | unreleased | ✓ | ✓ | Default filter is None |
| Film + B&W together (punchier) | 1.7.0 | ✓ | ✓ | |
| **B&W button on the main screen** (beside the shutter; sideways beside the film button / under the stock picker; hidden while the stock tray is open and while recording) | unreleased | ✓ | ✓ | Also in the stock tray |
| Grain setting (on by default) | 1.16.10 | ✓ | ✓ | |
| JPEG with jpegli (4:4:4, quality 70–100) | ≤1.1.1 | ✓ | ✓ | |
| Smaller photos (3000 px, light sharpening) | 1.3.0 | ✓ | ✓ | |
| EXIF kept (shutter, aperture, ISO, focal length) | 1.2.0 | ✓ | ✓ | |
| **Mirror selfies** (Settings; off = true image) | 2026-12-07 | ✓ | — | iOS still saves selfies mirrored |
| **HDR gain map** (Ultra HDR JPEG) | 1.10.1 | ✓ | — | Visible lift 1.15.11; scaled to the look's white 1.16.11; smoothed 1.5 EV curve + blur 2026-12-01 |
| **Lossy JPEG XL DNG** re-save | 1.5.10 | ✓ | n/a | iOS keeps ProRAW. **Compress while charging** (on by default, unreleased): the re-save waits for the charger |
| **Battery savings**: stream stopped under Settings and the gallery, raw viewfinder sharing the ZSL ring's frame, ZSL burst ring at 15 fps, idle stages (ring off at 10 s, dim at 60 s, stream off and screen allowed to sleep at 90 s) | unreleased | ✓ | partial | `docs/camera.md` › Battery. iOS (2026-12-12): camera, motion and location stopped after 20 s in the gallery (not under Settings), no redraw of a still viewfinder, 30 fps video screen, ~10 m geotag accuracy, Photos scanned only while the gallery is open; no idle stages |
| Frames: Date stamp (Classic, Red LED, 3 orders) | 1.15.13; refined 1.15.14–1.15.15 | ✓ | ✓ | Pro and Auto got them in 1.16.12 |
| **Random light leak** (one random procedural film leak on saved JPEGs; Frequency 1/5–5/5 in shuffled 5-photo sequences; Short-side sprockets) | unreleased (branch `claude/project-thread-lw6gpc`; Android before that) | ✓ | ✓ | Same generator (`FilmLeaks.randomForCamera`, types edge, blob, sprocket, rebate, flare, start). The DNG and the viewfinder don't get it. iOS ported 2026-11-22, not yet tried on a phone |
| **B&W greys the random light leak** (`monoFx`) | unreleased | ✓ | ✓ | In B&W mode (also with Film on) the random light leak goes grey with the picture |
| Frames: Pentax 645 / Contax 645 rebate with shoot info | 1.15.16 | ✓ | ✓ | |
| **Frames keep the photo's size** (Pentax / Contax 645 rebates cover its edges instead of extending it) | unreleased | ✓ | ✓ | 4:3 stays 4:3, 3:2 stays 3:2; the strips are as wide as before, drawn over the photo, which is not scaled |
| **Auto frame colour** (Pentax / Contax 645 imprint in the complement of, or matching, the photo's main colour; Settings › Frames › Auto colour, off by default, then Complementary / Matching) | unreleased | ✓ | ✓ | `FrameColorPicker` (Oklab hue histogram, any hue, Amber-family fallback for low colour), picked in the export from a 128 px develop with the shot's own look; Date stamp unchanged. Not tried on a phone yet |
| Remember camera & settings (off by default) | ≤1.1.1 | ✓ | ✓ | |
| Reset settings to defaults | 1.16.11 | ✓ | ✓ | |
| Settings regrouped, one line per setting | 1.15.0 | ✓ | ? | |
| Settings as a short list (Photo, Video, Viewfinder, Saving, General, Help, About), one page each | unreleased | ✓ | ✓ | `ui/SettingsSheet.swift` (design page 16). Android (2026-12-13): `SettingsPage` in `ui/CameraScreen.kt`, with an Experimental page too; Easy and Street modes keep their short single list |
| Burst, Flash, RAW, Frames buttons in the top bar | 1.1.2 | ✓ | ✓ | iOS has no experimental button, and since the clean screen only Flash and RAW (hidden in video mode) |
| TalkBack / VoiceOver labels | 1.8.5 | ✓ | ✓ | |
| **Interface language** (Settings › General › Language: Phone / English / Українська; Ukrainian translation of the whole camera UI, the help sheet and messages) | unreleased | ✓ | ✓ | Follows the phone's language by default, a pick overrides it. Android `i18n/Strings.kt` + `StringsUk.kt`, iOS `i18n/Strings.swift` + `StringsUk.swift` (the same table and keys): the code keeps its English text as the key (`tr("…")`), an untranslated string shows in English. iOS also translates the system permission prompts (`uk.lproj/InfoPlist.strings`, by the phone's language) |
| **Shots never lost** (iOS reliability, 2026-12-11): the captured raw goes to disk at the shutter, the DNG is saved before the JPEG, a failed develop keeps the plain raw, a failed Photos save keeps the files and shows a **N unsaved · Retry** chip (retried on its own on return to the app), no develop in the background, camera interruptions (call, Siri, another app) handled, a shot queue bounded by count and free space | unreleased | partial | ✓ | Android (2026-12-13): a failed develop saves the plain DNG (or a non-RAW lens's phone JPEG), a failed gallery save shows **N unsaved · Retry** (also retried on return), raws a killed process left are saved on the next start (`UnsavedShots.kt`); no disk queue bound, no interruption handling. iOS `capture/PhotoSaver.swift` + `UnsavedStore.swift`; files wait in `Application Support/Unsaved`. Needs a check on a real iPhone (background GPU, interruptions, denied Photos access, 48 MP ProRAW disk/memory) |
| **Heat protection** (system pressure + thermal state: iOS: thermometer and 24 fps camera at *serious*; simpler viewfinder, develop paused and a warning at *critical* (only 24 fps when the cause is peak battery power alone); iOS: an overheated phone that stops the camera says so and the camera restarts after cooling; Android simplifies from *serious*; recording finished and saved at *shutdown*) | unreleased | ✓ (recording: `ThermalLadder`; photo mode 2026-12-13: thermal status + headroom forecast, the same steps with a pill instead of the thermometer) | ✓ | iOS `capture/ThermalPolicy.swift` + `ThermalMonitor.swift`; Android `capture/ThermalPolicy.kt` + `ThermalMonitor.kt`. Not checked on a phone yet. iOS also refuses to start a video and stops one (with a warning first) on low storage (< 500 MB) or a low unplugged battery (≤ 5 %): `capture/RecordingGuard.swift` (2026-12-12) |
| Open-source licences in Settings | ≤1.1.1 | ✓ | ✓ | |

## What iOS lacks that Android has

In order of how much it changes the photo: **burst merge** (iOS is single-frame ProRAW, which the changelog says gives
"far less grain than a single Bayer frame in low light"), **4K video**, **video motion data and stabilized copies** (iOS records video, with the camera's own stabilization only, no flat video), the **viewfinder from RAW** prototype (AVFoundation offers no raw video stream),
**Mirror selfies** setting, **Frames button** on the screen (iOS: Settings › Frames), **HDR gain map** (Ultra HDR JPEG), **lock-screen and power-button launch**, **digital zoom up to 10×**, **selfie
screen flash**, **self-timer and long exposure**, **lossy JXL DNG**, **full-resolution (remosaic) raw** (iOS follows the
system 48 MP option, unchecked), **phone profiles and a separate Share device report** (iOS self-tunes instead, and its tuning zip holds the device report),
**Pixel workarounds** (YUV matrix, tone curve, extra black, manual flash exposure: iOS uses the camera's own flash AE),
**the stream stopped under Settings** (iOS stops it when idle for 90 s or 20 s in the gallery).
**Easy mode** (Android prototype, 2026-11-22).
**Street mode & fast start** (Android, 2026-11-26: power-button double-press launch, cached camera open, GL shader binary cache, frame-0 preview, Snap Focus, min shutter floor, 3-frame single-shot ZSL ring; iOS parity planned next).
Random light leak and video recording are no longer on this list (ported 2026-11-22).

## Other platform gaps worth knowing

- Android's clean screen (2026-12-13) keeps Frames, Portrait, Burst and Help in the top bar (Help is also in Settings).
- iOS-only in Camera: ProRAW as the default raw, Camera Control click, and 10-bit Apple Log capture tier (Android uses 10-bit HLG10 BT.2020 → 10-bit HEVC Main10 at 24/30 fps).
- Android has no Lensfun port (Pro on web, Desktop and iOS have it) and no `healStroke` JNI binding (healing brush on web and Desktop).
- Android's Pro light leak overlay has no outline dots (web, iOS and Desktop do). Camera's random leaks are not shown in the viewfinder on either platform.
- There is no web or Desktop camera (see top).

## Known open items (from the code and `CLAUDE.md`)

- **iPhone photos don't match the Pixel's looks** (owner: "need to find a way to match looks"): ProfileGainTableMap
  tried and not adopted; the next step noted is a same-scene Pixel vs iPhone comparison.
- iOS lacks the Pixel workarounds (YUV matrix, tone curve, extra black, manual flash exposure); the iPhone's own flash AE is used.
- Subject tracking and focus-lock changes were marked "untested on the phones when added".
- Video: Android now has 10-bit HLG10 → 10-bit HEVC Main10 at 24/30 fps, 4K experimental, flat Apple Log, `PREVIEW_STABILIZATION`, upgraded post-recording stabilization, and `ThermalLadder` (pending on-device verification on Pixel 9 Pro); iOS captures 10-bit Apple Log / HLG graded live to 10-bit HEVC at 1080p 24/30 fps (pending on-device check on iPhone 17 Pro Max).
