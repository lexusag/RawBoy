package app.rawboy.camera

import android.content.Context
import android.content.SharedPreferences
import app.rawboy.device.DeviceMemory
import app.rawboy.camera.i18n.AppLanguage
import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.Look
import app.rawboy.auto.looks.LookApplier
import app.rawboy.color.BwFilter
import app.rawboy.develop.DevelopParams
import app.rawboy.camera.capture.CameraController
import app.rawboy.camera.capture.FlashGuides
import app.rawboy.camera.capture.FlashMode
import app.rawboy.camera.capture.ViewfinderGain
import app.rawboy.camera.platform.NoiseProfile
import app.rawboy.camera.platform.PreviewLevel
import app.rawboy.export.DateStampFormat
import app.rawboy.export.DateStampStyle
import app.rawboy.export.FilmFrameColor
import app.rawboy.export.Pentax645Field
import app.rawboy.export.PhotoFrame
import app.rawboy.export.TimeStampFormat
import app.rawboy.lens.FrameAspect
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * How the user changes focal length: continuous pinch zoom across lenses ([ZOOM], default — utilising the bigger
 * sensor and 50 MP crop in good light) or classic discrete lens buttons ([LENS_SWITCH], UW / W / T) with no crop.
 */
enum class ZoomMode { ZOOM, LENS_SWITCH }

/** The look controls, camera choice and output settings. */
data class CameraSettings(
    val lookId: String = Edition.defaultLookId,
    val strength: Float = LookApplier.DEFAULT_STRENGTH,
    /**
     * Exposure compensation (EV, -3..+3 in thirds), as on a camera in P mode: AE meters at 0, the viewfinder adds it in
     * the develop, and a still is exposed this much brighter or darker by hand ([app.rawboy.camera.capture.ExposureProgram]).
     */
    val exposureEv: Float = 0f,
    val warmth: Float = 0f,
    /**
     * B&W mode ([Edition.monoLooks]): the photo is black and white, on [monoLookId]'s stock seen through
     * [filter], whether Film is on or not (only black and white looks in B&W: owner's choice, 2026-10-31). Colour mode
     * keeps [lookId] and [warmth], so switching back and forth keeps each mode's picks.
     */
    val mono: Boolean = false,
    val monoLookId: String = Edition.defaultMonoLookId,
    /**
     * Film mode (the Film toggle, [Edition.filmLooks]): colour photos on [filmLookId]'s film stock instead of
     * [lookId]'s LUT look. Each mode keeps its own pick; Strength, Exposure and Warmth are shared. B&W mode wins over it,
     * but leaves it on, so leaving B&W comes back to it. On by default (owner's choice, 2026-10-31).
     */
    val film: Boolean = true,
    val filmLookId: String = Edition.defaultFilmLookId,
    /** B&W mode's colour filter; None by default, so the stock's own colour response sets how colours turn grey. */
    val filter: BwFilter = BwFilter.NONE,
    /** JPEG quality, [MIN_QUALITY]..100. */
    val jpegQuality: Int = 95,
    /**
     * Save photos as HEIC instead of JPEG (about half the size), quality from [jpegQuality]; offered and used only where
     * the phone has a hardware encoder ([app.rawboy.export.HeicSupport]). No HDR gain map in HEIC.
     */
    val saveHeic: Boolean = false,
    /** New photos go to the app's own folder instead of the phone's gallery ([app.rawboy.camera.gallery.PrivatePhotos]). */
    val onlyInApp: Boolean = false,
    /** Save the raw as DNG in Pictures/<Edition.FOLDER>/RAW (RAW only by default unless [rawWithJpeg] is on). */
    val keepDng: Boolean = false,
    /** When [keepDng] is on, also save a standalone developed JPEG alongside the DNG. */
    val rawWithJpeg: Boolean = false,
    /**
     * With [rawWithJpeg]: name the pair `<stem>.RAW-01.COVER.jpg` + `<stem>.RAW-02.ORIGINAL.dng` and keep both in
     * Pictures/<Edition.FOLDER> ([StackedNames]), so Google Photos can stack them with the developed JPEG on top.
     */
    val stackRawJpeg: Boolean = false,
    /** Embedded processed JPEG preview written into saved DNGs (3000 px @ Q85 by default, 12 MP @ Q85, or Pure RAW). */
    val rawPreview: RawPreview = RawPreview.P3000,
    /** Save the kept raw as a lossy JPEG XL DNG (a fraction of the size) instead of an uncompressed one. */
    val lossyDng: Boolean = false,
    /**
     * With [lossyDng]: the lossy re-save waits until the phone charges ([DngCompressQueue]); the DNG stays uncompressed
     * until then. On by default: the re-save kept the phone busy in the pocket after every shot.
     */
    val lossyDngWhenCharging: Boolean = true,
    /** Save photos at [SMALL_LONG_SIDE] px on the long side instead of full size. */
    val smallExport: Boolean = true,
    /**
     * Shoot at the lens's maximum-resolution sensor mode (50 MP on a Pixel 9 Pro) on lenses that have one; others keep
     * their normal size. One raw per shot: no frame merging.
     */
    val maxRes: Boolean = false,
    /**
     * List the cameras that give no raw (an ultra-wide or selfie camera on many phones) as well: they shoot the phone's
     * own JPEG, which is developed like Auto develops a JPEG (lower quality than a raw). Off by default: those cameras
     * stay hidden.
     */
    val nonRawLenses: Boolean = false,
    /**
     * Keep the camera (facing, lens), look and sliders between launches. Off: each launch starts on the back
     * W lens with the default look and sliders. Output settings and calibration are always kept.
     */
    val rememberLast: Boolean = false,
    /** While charging the camera doesn't wind down ([IdlePolicy]), unless the phone gets warm. On by default. */
    val noSavingOnCharger: Boolean = true,
    /** A live RGB histogram in a corner of the viewfinder. */
    val showHistogram: Boolean = false,
    /** A 3 x 3 grid over the viewfinder (rule of thirds). Off by default. */
    val showGrid: Boolean = false,
    /** The interface language: the phone's by default, or one picked here. Kept when settings are reset. */
    val language: AppLanguage = AppLanguage.SYSTEM,
    /** The zoom buttons (+, zoom, −) over the viewfinder (only in [ZoomMode.ZOOM]). Off by default. */
    val showZoomControl: Boolean = false,
    /** Continuous pinch zoom across lenses ([ZoomMode.ZOOM], default) or discrete lens buttons ([ZoomMode.LENS_SWITCH]). */
    val zoomMode: ZoomMode = ZoomMode.ZOOM,
    /** A level line over the viewfinder that turns yellow when the phone is straight. Off by default. */
    val showLevel: Boolean = false,
    /** Whether each shot (without flash) takes [burstFrameCount] raws and merges them into one: see [BurstMode]. */
    val burstMode: BurstMode = BurstMode.AUTO,
    /** Number of RAW frames to merge when [burstMode] merges (4 or 8, [BURST_FRAME_COUNTS]). */
    val burstFrameCount: Int = BURST_FRAMES,
    /** Seconds the shutter waits before shooting, so the phone can settle on a tripod: 0 (off), 2, 5 or 10 ([SELF_TIMERS]). */
    val selfTimer: Int = 0,
    /**
     * LONG mode's length: seconds of frames stacked into each photo, one of [LONG_EXPOSURES]. Easy and Street mode put 0
     * here (no long exposures). The mode itself is the shutter area's switch, never remembered (CameraViewModel.longMode).
     */
    val longExposure: Int = DEFAULT_LONG_EXPOSURE,
    /** How a long exposure's frames are stacked: the mean (smooth water), the brightest (trails), or a mean without passers-by. */
    val longExposureStack: app.rawboy.camera.capture.LongExposureStack = app.rawboy.camera.capture.LongExposureStack.WATER,
    /** How the double exposure lays its two shots over each other: Mix (default), Lighten, Screen, or Darken. */
    val doubleExposureBlend: app.rawboy.camera.capture.DoubleExposureBlend = app.rawboy.camera.capture.DoubleExposureBlend.MIX,
    /** Play the camera shutter click on each shot. Where the law requires it, Android plays it regardless (ShutterSound). */
    val shutterSound: Boolean = false,
    /** Save where each photo was taken (GPS tags in the JPEG and DNG). Needs location permission, asked when turned on. */
    val geotag: Boolean = false,
    /** Save the JPEG as an Ultra HDR JPEG: the same picture plus a gain map that lets HDR screens show brighter highlights (`ultrahdr.h`). */
    val hdrGainMap: Boolean = false,
    /** Save selfies mirrored, as the viewfinder shows them. Off: the true image (text and signs read correctly). */
    val mirrorSelfie: Boolean = false,
    /** Add a completely random procedural film light leak (edge burn, blob, sprocket holes, rebate glow, flare, start of roll) to saved shots. */
    val randomLightLeak: Boolean = false,
    /**
     * How many photos in each [LIGHT_LEAK_SEQUENCE_SIZE]-photo sequence get a random light leak (1..5; 5 = every shot).
     * Within each 5-photo sequence the leak slots are shuffled randomly so the next leak cannot be predicted.
     */
    val randomLightLeakRate: Int = LIGHT_LEAK_SEQUENCE_SIZE,
    /** Allow randomly generated sprocket holes on the short edges of the frame as well as the long edges. */
    val shortSideSprockets: Boolean = false,
    /** Wide, intense CineStill-style red-orange halation around bright lights (live viewfinder and saved photos; white glow in B&W). */
    val extremeHalation: Boolean = false,
    /** Frame / stamp option: Off by default, or Date stamp / Pentax 645 (mutually exclusive). */
    val photoFrame: PhotoFrame = PhotoFrame.NONE,
    /** Last enabled frame / stamp option, restored when toggling frames back on from the top bar. */
    val lastPhotoFrame: PhotoFrame = PhotoFrame.PENTAX_645,
    /**
     * The photo's shape: the developed JPEG/HEIC is cropped to it (centred, after any digital zoom) and the viewfinder
     * shades what falls outside; the DNG keeps the whole sensor. [FrameAspect.FULL] (no crop) by default.
     */
    val frameAspect: FrameAspect = FrameAspect.FULL,
    /** The shape video records ([FrameAspect.FULL] is 4:3 there). Read [videoShape]. */
    val videoAspect: FrameAspect = FrameAspect.SIXTEEN_NINE,
    /** Date order for [PhotoFrame.DATE_STAMP] and [Pentax645Field.DATE]: `DD MM 'YY` by default. */
    val dateStampFormat: DateStampFormat = DateStampFormat.DMY,
    /** Visual style for [PhotoFrame.DATE_STAMP]: `Classic` (yellow-orange Digital-7) or `Red LED`. */
    val dateStampStyle: DateStampStyle = DateStampStyle.CLASSIC,
    /** Time format for [Pentax645Field.TIME]: `24h` by default. */
    val timeStampFormat: TimeStampFormat = TimeStampFormat.H24,
    /** Shoot-info items imprinted on the [PhotoFrame.PENTAX_645] rebate (all on by default). */
    val pentax645Fields: Set<Pentax645Field> = Pentax645Field.DEFAULT,
    /** Display order of shoot-info items on the [PhotoFrame.PENTAX_645] rebate. */
    val pentax645Order: List<Pentax645Field> = Pentax645Field.DEFAULT_ORDER,
    /** Rotate the [PhotoFrame.PENTAX_645] / [PhotoFrame.CONTAX_645] shoot-info LED text 180° upside down (like on real film). */
    val pentax645Flip: Boolean = false,
    /** LED imprint color for [PhotoFrame.PENTAX_645] and [PhotoFrame.CONTAX_645] (`Amber`, `Slide`, or `Red`). */
    val frameColor: FilmFrameColor = FilmFrameColor.AMBER,
    /** Imprint in the complement of the picture's dominant hue ([app.rawboy.export.FrameColorPicker]); [frameColor] is the fallback. */
    val frameColorAuto: Boolean = false,
    /** With [frameColorAuto]: the picture's own dominant hue (matching) instead of its complement. */
    val frameColorMatch: Boolean = false,
    /** Look for QR codes in the viewfinder and offer to open them, as the phone's own camera does. */
    val scanQr: Boolean = true,
    /** Film grain on the viewfinder and the saved photos; off = a clean picture (no look's grain, Film's included). */
    val grain: Boolean = true,
    /** After a tap, keep focus on what was tapped as it moves (CameraViewModel's tracker); off = the focus stays put. */
    val trackFocus: Boolean = false,
    /** Connect to a DJI Osmo Mobile gimbal ([app.rawboy.gimbal.Gimbal]): its buttons, and turning after a tracked subject. */
    val gimbal: Boolean = false,
    /** Features still in testing (self-timer and long exposure today); hidden until switched on in Settings. */
    val experimental: Boolean = false,
    /**
     * Easy mode (prototype, 2026-11-22): a point-and-shoot screen for someone who just wants photos (viewfinder, lenses,
     * RAW, Frames, flash, Photo / Video, Colour / B&W, a big shutter) and a short Settings sheet. The other settings keep their values but take
     * no part while it is on: see [effective]. Off by default.
     */
    val easy: Boolean = false,
    /**
     * Easy mode's Colour / B&W switch: B&W = Film + B&W on the default mono stock ([filmMono]), Colour = Film on the
     * default film stock. Kept apart from [mono] and [film], so the full camera's own picks stay as they were.
     */
    val easyMono: Boolean = false,
    /**
     * Street mode: fast-start pocket camera using Easy mode's Colour / B&W look, single-frame / ZSL capture,
     * Snap Focus (zone focus), and minimum shutter speed floor. Stored settings keep their values while on: see [effectiveFor].
     */
    val street: Boolean = false,
    /**
     * Launching RawBoy Camera via a double press of the power button (`STILL_IMAGE_CAMERA` / `STILL_IMAGE_CAMERA_SECURE`)
     * enters Street mode automatically for that session. Off by default.
     */
    val streetOnPowerLaunch: Boolean = false,
    /**
     * Which camera opens on a double press of the power button (`STILL_IMAGE_CAMERA` / `STILL_IMAGE_CAMERA_SECURE`):
     * the back main `W` lens by default, another selected camera/lens, or [PowerLaunchCamera.Last] ("Last opened").
     */
    val powerLaunchCamera: PowerLaunchCamera = PowerLaunchCamera.DEFAULT,
    /** Street mode's Colour / B&W switch (same Easy-mode default film / mono stocks, kept separate from [mono] and [easyMono]). */
    val streetMono: Boolean = false,
    /** Street mode's zone focus preset (AF, 1.5 m, 2.5 m, 5 m, or hyperfocal/infinity). */
    val streetSnapFocus: app.rawboy.camera.capture.SnapFocus = app.rawboy.camera.capture.SnapFocus.AF,
    /** Street mode's minimum shutter speed target (Auto 1/30 s ceiling, or 1/125, 1/250, 1/500). */
    val streetShutter: app.rawboy.camera.capture.StreetShutter = app.rawboy.camera.capture.StreetShutter.AUTO,
    /** Street mode: tapping anywhere on the viewfinder shoots immediately instead of locking focus. */
    val streetTapToShoot: Boolean = false,
    /** Street mode: lightweight 3-frame continuous RAW ring buffer (~65 MB RAM) for 0 ms shutter lag on supported phones. */
    val streetZsl: Boolean = true,
    /**
     * Experimental (Android): video mode records 4K (3840 x 2160) at 30 fps from a 4K viewfinder stream without RAW
     * (docs/video-4k30.md). Offered where a lens streams 4K and a hardware encoder takes it; motion data keeps 1080p.
     */
    val video4k: Boolean = false,
    /**
     * Experimental prototype: the viewfinder is built from the camera's RAW_SENSOR stream instead of the ISP's preview
     * (`ViewfinderRenderer.Frame.raw`), so it shows the photo's own sensor data and colours. Offered only where the
     * phone profile allows it (`PreviewProfile.rawViewfinder`).
     */
    val rawViewfinder: Boolean = false,
    /**
     * Experimental: video from RAW on a phone whose profile doesn't allow it yet (`PreviewProfile.rawVideo`). Off by
     * default; the switch shows only on those phones.
     */
    val rawVideoUntested: Boolean = false,
    /**
     * Android-only: keep a rolling ring buffer of streamed RAW_SENSOR frames while the viewfinder is
     * open and stack them on shutter press (zero-shutter-lag burst merge, falling back to a normal burst if too few
     * frames are buffered). Offered only where the phone profile allows RAW streaming (`PreviewProfile.rawViewfinder`).
     * Uses ~200 MB more native RAM and more battery while active.
     */
    val zslBurst: Boolean = false,
    /**
     * Experimental (Android): include 2 underexposed (-2 EV) frames in burst merges (and right after a ZSL ring drain)
     * to recover clipped highlights into a 16-bit linear DNG with extended BaselineExposure for postprocessing.
     */
    val burstHighlightBracket: Boolean = false,
    /**
     * Experimental (Android): 4K video from RAW at high ISO (the live noise gate on when the take starts) demosaics
     * by the 2x2 bin and upscales: softer noise and a cheaper first pass for about 1080p detail
     * (`LiveRawVideoRecorder.Config.binnedDemosaic`, docs/high-iso-denoise.md).
     */
    val binnedHighIso4k: Boolean = false,
    /** How hard video denoises at high ISO ([VideoDenoiseLevel]; docs/high-iso-denoise.md). */
    val videoDenoise: VideoDenoiseLevel = VideoDenoiseLevel.OPTIMAL,
    /**
     * With [VideoStabilizationMode.ENHANCED]: level the horizon (roll) using the accelerometer gravity vector during
     * post-recording stabilization.
     */
    val videoHorizonLock: Boolean = false,
    /** With [VideoStabilizationMode.ENHANCED]: keep only the stabilized video, or the original beside it. */
    val videoSavedFiles: StabilizedFiles = StabilizedFiles.BOTH,
    /**
     * Experimental: embed an upright depth map in saved DNG files (`"RBDP"` trailer, [app.rawboy.export.DngDepth]) for
     * portrait post-processing in RawBoy Pro, made the way [depthSource] says.
     */
    val saveDepth: Boolean = false,
    /** Where [saveDepth]'s map comes from; a source the active lens lacks falls back ([DepthSource.usable]). */
    val depthSource: DepthSource = DepthSource.AI,
    /**
     * Experimental, with [saveDepth]: blur the background of saved JPEGs from the depth map around the focused subject.
     */
    val depthPortrait: Boolean = false,
    /**
     * Video stabilization while recording: Off, Optical (OIS only), Standard (Camera2 EIS + OIS; video from the ISP only)
     * or Enhanced (OIS, the whole 4:3 frame and motion data, steadied after recording).
     */
    val videoStabilizationMode: VideoStabilizationMode = VideoStabilizationMode.STANDARD,
    /** Video mode frame rate: 30 fps (default) or 24 fps where supported by the lens. */
    val videoFps: VideoFps = VideoFps.FPS_30,
    /** Prefer 10-bit HLG10 capture and 10-bit HEVC Main10 encoding where supported (falls back to 8-bit SDR cleanly). */
    val videoTenBit: Boolean = true,
    /** Video mode records a flat Apple Log picture without the look, to be graded later (the web video page). */
    val flatVideo: Boolean = false,
    /** Video recording quality (bitrate): Low, Optimal (default), or High. */
    val videoQuality: VideoQuality = VideoQuality.OPTIMAL,
    /**
     * Per camera ([lensKey]): gain from the linearised preview to raw units (1.0 = sensor clip), learned
     * from each shot (raw key / viewfinder key), so the viewfinder's auto exposure matches the final.
     */
    val previewScales: Map<String, Float> = emptyMap(),
    /**
     * Per camera ([lensKey]): the flash's guide (still gain at 1 m, see CameraController.flashExposure), learned from
     * each flash shot, so flash raws come out neither clipped nor dark.
     */
    val flashGuides: Map<String, Float> = emptyMap(),
    /** Selfie camera instead of the back cameras. */
    val front: Boolean = false,
    /** Lens label within the current side: UW, W, T, T2… */
    val lens: String = "W",
    /** Flash for the next shots (used only on lenses with a flash). */
    val flash: FlashMode = FlashMode.OFF,
) {
    /** The lens's key for per-lens values: the label, prefixed with "H" in maximum-resolution mode, "F" on the front side. */
    fun lensKey(hiRes: Boolean = false): String = lensKey(front, lens, hiRes)
    val lensKey: String get() = lensKey(false)

    fun previewScale(hiRes: Boolean = false): Float = previewScales[lensKey(hiRes)] ?: previewScales[lensKey] ?: 1f
    val previewScale: Float get() = previewScale(false)

    /** The current lens's flash guides; the one for shots without a focus distance is kept under "<lens>?". */
    fun flashGuide(hiRes: Boolean = false): FlashGuides {
        val k = lensKey(hiRes)
        return FlashGuides(
            flashGuides[k] ?: flashGuides[lensKey],
            flashGuides[flashGuideKey(k, distanceKnown = false)] ?: flashGuides[flashGuideKey(lensKey, distanceKnown = false)],
        )
    }
    val flashGuide: FlashGuides get() = flashGuide(false)

    /** B&W mode is on and this edition has one. */
    val monoMode: Boolean get() = mono && Edition.monoLooks.isNotEmpty()

    /** Film mode is on (and B&W mode isn't) and this edition has one. */
    val filmMode: Boolean get() = film && !monoMode

    /** B&W with Film on too: the black and white looks with [FILM_MONO_CONTRAST] and more grain (see grainStrength). */
    val filmMono: Boolean get() = monoMode && film

    /** The look in effect: B&W mode's stock, Film mode's stock or the colour look. */
    val look: Look get() = when {
        monoMode -> Edition.monoLook(monoLookId)
        filmMode -> Edition.filmLook(filmLookId)
        else -> Edition.look(lookId)
    }

    /** The active mode's selectable looks or film stocks. */
    val activeLooks: List<Look> get() = Edition.looksFor(monoMode, filmMode)

    /** Active camera mode name for metadata: `film`, `look`, or `bw`. */
    val cameraMode: String get() = when {
        monoMode -> "bw"
        filmMode -> "film"
        else -> "look"
    }

    /** Mode and LUT/stock tag appended to the saved DNG and JPEG `ImageDescription`. */
    fun descriptionNote(): String = "cameraMode=$cameraMode lut=${look.id}"

    /**
     * [base] (the auto develop) with the look and the sliders, as the viewfinder shows it and the shot is saved. B&W mode:
     * with filter None ([BwFilter.NONE]), the stock sees the picture in colour so its own response sets how colours turn
     * grey, `monoFx` greys the result, and colour denoise gets the LUT floor; with a filter, the scene is made grey
     * (Saturation -100) before the stock. Warmth isn't shown there and doesn't apply. With Film on too ([filmMono]) it
     * has [FILM_MONO_CONTRAST] more contrast.
     * [noise] gives the denoise floors of the non-Film colour looks (the phone's platform profile).
     */
    fun develop(base: DevelopParams, hasFace: Boolean, noise: NoiseProfile): DevelopParams {
        // B&W: the leaks and effects go grey with the picture (monoFx).
        val p = developLook(base, hasFace, noise).copy(monoFx = monoMode, extremeHalation = extremeHalation)
        return if (grain) p else p.copy(grain = 0f, filmGrain = 0f)
    }

    private fun developLook(base: DevelopParams, hasFace: Boolean, noise: NoiseProfile): DevelopParams {
        val bw = monoMode
        val adjust = Adjustments(
            brightness = exposureEv / LookApplier.BRIGHTNESS_EV * 100f,
            warmth = if (bw) 0f else warmth,
            contrast = if (filmMono) FILM_MONO_CONTRAST else 0f,
        )
        val p = LookApplier.apply(base, look, strength, adjust, hasFace)
        if (bw) {
            return if (filter == BwFilter.NONE) {
                // The stock sees the colour, so its own response (Tri-X, Double-X) sets how colours turn grey; monoFx
                // greys the result. The colour's noise would print as grain: clean it as for the LUT looks.
                p.copy(
                    bwFilter = filter,
                    colorDenoise = maxOf(p.colorDenoise ?: p.denoise, noise.lutColorFloor),
                )
            } else {
                // A filter alone sets the response: grey before the stock (with colour it also darkened the picture).
                p.copy(saturation = -100f, bwFilter = filter)
            }
        }
        if (look.film != null) return p
        // LUT and neutral looks have no film grain and scatter to hide shadow noise, and a LUT steepens the shadows
        // (Redscale ~4x): clean the shadows more than the ISO table does. Mirrors iOS CameraSettings.develop.
        val experimental = look.experimental
        val luma = if (experimental) noise.experimentalLumaFloor else noise.lutLumaFloor
        val color = if (experimental) noise.experimentalColorFloor else noise.lutColorFloor
        // Neutral and plain LUT looks start a little punchier than Auto's base (2026-11-07, tuned on Pixel night/stage DNGs
        // through the web develop); the colour-swap looks keep their own colour.
        // Clean has its contrast and saturation in the look itself.
        val punch = !experimental && !look.noCameraPunch
        return p.copy(
            denoise = maxOf(p.denoise, luma),
            colorDenoise = maxOf(p.colorDenoise ?: p.denoise, color),
            contrast = if (punch) (p.contrast + LOOK_CONTRAST).coerceAtMost(100f) else p.contrast,
            saturation = if (punch) (p.saturation + LOOK_SATURATION).coerceAtMost(100f) else p.saturation,
        )
    }

    /** The long side to save at, or null for full size. */
    val maxLongSide: Int? get() = if (smallExport) SMALL_LONG_SIDE else null

    /**
     * Raws per shot:
     * - [BurstMode.OFF]: always 1.
     * - [BurstMode.ON]: [burstFrameCount] (4 or 8).
     * - [BurstMode.AUTO]: 1 in good light ([LowLight.Level.NONE]), 4 in moderate low light
     *   ([LowLight.Level.MODERATE]), and up to [burstFrameCount] in deep low light ([LowLight.Level.DEEP]).
     */
    fun burstFrames(lightLevel: LowLight.Level): Int = when (burstMode) {
        BurstMode.OFF -> 1
        BurstMode.ON -> burstFrameCount
        BurstMode.AUTO -> when (lightLevel) {
            LowLight.Level.NONE -> 1
            LowLight.Level.MODERATE -> minOf(4, burstFrameCount)
            LowLight.Level.DEEP -> burstFrameCount
        }
    }

    /** Raws per shot: [burstFrameCount] (4 or 8) when the mode merges (for AUTO: when [lowLight]), else 1. */
    fun burstFrames(lowLight: Boolean): Int =
        burstFrames(if (lowLight) LowLight.Level.DEEP else LowLight.Level.NONE)

    /** The self-timer is experimental: it does nothing (and its button hides) unless [experimental] is on. */
    val activeSelfTimer: Int get() = if (experimental) selfTimer else 0

    /**
     * The long exposure to take, or null when [longMode] (the LONG mode switch) is off. [sceneKey]: the viewfinder's scene key per unit of scale,
     * turned into the raw's key by the lens's calibration ([ViewfinderGain.longExposureKey], [level] and the frame's
     * [neutralFloor]); none until the lens is calibrated. [tripod]: the Tripod switch is on, so frames aren't aligned.
     * Phones under 6 GB stack the outlier-rejecting choices as a plain mean ([LongExposureStack.forMemory]).
     */
    fun longExposureSpec(longMode: Boolean, sceneKey: Float?, level: PreviewLevel, neutralFloor: Float, tripod: Boolean = false): app.rawboy.camera.capture.LongExposure? =
        if (longMode && longExposure > 0) {
            val stack = longExposureStack.forMemory(DeviceMemory.heavyFeatures)
            app.rawboy.camera.capture.LongExposure(
                longExposure, stack,
                sceneKey?.takeIf { lensKey in previewScales }?.let { ViewfinderGain.longExposureKey(level, it, previewScale, neutralFloor) },
                align = stack.alignsWhen(tripod),
            )
        } else null

    /**
     * Videos record the whole 4:3 frame and save a `.motion` file of gyroscope and frame data beside it
     * (MotionRecording), to stabilize them afterwards: [VideoStabilizationMode.ENHANCED].
     */
    val videoMotionData: Boolean get() = videoStabilizationMode == VideoStabilizationMode.ENHANCED

    /** The shape the next video records: Enhanced stabilization always saves 16:9. */
    val videoShape: FrameAspect get() = if (videoMotionData) FrameAspect.SIXTEEN_NINE else videoAspect

    /** [videoStabilizationMode] without Enhanced (Optical in its place), for modes and phones that can't run it. */
    private val stabilizationWithoutMotion: VideoStabilizationMode
        get() = if (videoMotionData) VideoStabilizationMode.OPTICAL else videoStabilizationMode

    /**
     * The settings that take part: these, or in Street mode ([streetActive]) / [easy] mode these with everything the
     * simplified screen has no control for set to fast defaults while keeping stored settings untouched.
     * Street mode takes precedence when active (e.g. an ephemeral power-button double-press launch): Easy-mode Colour /
     * B&W stocks, single-frame capture (`BurstMode.OFF`), flash OFF, no QR/histogram/depth/portrait/HDR/max-res/timer/
     * long-exposure/tracking/video-motion, while keeping grid, level, RAW, frames, size, quality, grain, and lens.
     */
    fun effectiveFor(streetActive: Boolean): CameraSettings = forMemory(forMode(streetActive))

    /**
     * Phones under 6 GB (`DeviceMemory`) never run the features that need hundreds of MB on top of the shot: burst
     * merge, the raw ring buffer, 4K, motion data and stabilization, the depth map and Portrait. Stored values stay,
     * so they apply again if the user shows everything ([DeviceMemory.setShowAll]).
     */
    private fun forMemory(s: CameraSettings): CameraSettings =
        if (DeviceMemory.heavyFeatures) s else s.copy(
            burstMode = BurstMode.OFF,
            zslBurst = false,
            burstHighlightBracket = false,
            video4k = false,
            videoStabilizationMode = s.stabilizationWithoutMotion,
            videoHorizonLock = false,
            saveDepth = false,
            depthPortrait = false,
        )

    private fun forMode(streetActive: Boolean): CameraSettings = when {
        streetActive -> copy(
            film = true,
            filmLookId = Edition.defaultFilmLookId,
            mono = streetMono,
            monoLookId = Edition.defaultMonoLookId,
            filter = BwFilter.NONE,
            strength = LookApplier.DEFAULT_STRENGTH,
            exposureEv = 0f,
            warmth = 0f,
            burstMode = BurstMode.OFF,
            flash = FlashMode.OFF,
            maxRes = false,
            selfTimer = 0,
            longExposure = 0,
            experimental = false,
            randomLightLeak = false,
            extremeHalation = false,
            hdrGainMap = false,
            scanQr = false,
            trackFocus = false,
            flatVideo = false,
            videoStabilizationMode = stabilizationWithoutMotion,
            video4k = false,
            videoAspect = FrameAspect.SIXTEEN_NINE,
            rawViewfinder = false,
            rawVideoUntested = false,
            zslBurst = false,
            burstHighlightBracket = false,
            saveDepth = false,
            depthPortrait = false,
            showHistogram = false,
            showZoomControl = false,
        )
        easy -> copy(
            film = true,
            filmLookId = Edition.defaultFilmLookId,
            mono = easyMono,
            monoLookId = Edition.defaultMonoLookId,
            filter = BwFilter.NONE,
            strength = LookApplier.DEFAULT_STRENGTH,
            exposureEv = 0f,
            warmth = 0f,
            burstMode = BurstMode.AUTO,
            selfTimer = 0,
            longExposure = 0,
            experimental = false,
            randomLightLeak = false,
            extremeHalation = false,
            trackFocus = false,
            flatVideo = false,
            videoStabilizationMode = stabilizationWithoutMotion,
            video4k = false,
            videoAspect = FrameAspect.SIXTEEN_NINE,
            zslBurst = false,
            burstHighlightBracket = false,
            saveDepth = false,
            depthPortrait = false,
            showHistogram = false,
            showGrid = false,
            showLevel = false,
            showZoomControl = false,
        )
        else -> this
    }

    val effective: CameraSettings get() = effectiveFor(street)

    /** Save a standalone developed JPEG (always on when RAW is off; optional when RAW is on). */
    val saveJpeg: Boolean get() = !keepDng || rawWithJpeg

    /** The kept DNG and the JPEG are saved under [StackedNames]. */
    val stacked: Boolean get() = keepDng && rawWithJpeg && stackRawJpeg

    /** Embed a processed JPEG preview inside the saved DNG. */
    val embedDngPreview: Boolean get() = keepDng && rawPreview != RawPreview.NONE

    /** Pure RAW: save only the DNG with no embedded processed preview, bypassing develop entirely. */
    val pureRaw: Boolean get() = keepDng && !rawWithJpeg && rawPreview == RawPreview.NONE

    /** Whether the FX panel's Portrait blur is on (both [saveDepth] and [depthPortrait]). */
    val portraitActive: Boolean get() = saveDepth && depthPortrait

    /**
     * The FX panel's Portrait blur: on switches both [saveDepth] and [depthPortrait] on; off switches both off, so
     * normal shots stop computing and saving depth maps.
     */
    fun withPortrait(on: Boolean): CameraSettings = copy(saveDepth = on, depthPortrait = on)

    /** Resets all user settings to their defaults while keeping learned lens calibration. */
    fun resetToDefaults(): CameraSettings = CameraSettings(previewScales = previewScales, flashGuides = flashGuides, language = language)

    companion object {
        /** Exposure's range (EV) either side of 0. */
        const val EXPOSURE_RANGE_EV = 3f

        /** Exposure's steps per EV (thirds, as cameras step). */
        const val EXPOSURE_STEPS_PER_EV = 3

        /** [ev] on Exposure's scale: the nearest third within ±[EXPOSURE_RANGE_EV]. */
        fun snapExposure(ev: Float): Float {
            if (!ev.isFinite()) return 0f
            val steps = kotlin.math.round(ev.coerceIn(-EXPOSURE_RANGE_EV, EXPOSURE_RANGE_EV) * EXPOSURE_STEPS_PER_EV)
            return if (steps == 0f) 0f else steps / EXPOSURE_STEPS_PER_EV
        }

        /** Self-timer choices in seconds; the button cycles through them. */
        val SELF_TIMERS = listOf(0, 2, 5, 10)

        /** LONG mode's lengths in seconds (the duration row). */
        val LONG_EXPOSURES = listOf(5, 10, 30, 60)

        /** LONG mode's length before a preset is picked (Water's own). */
        const val DEFAULT_LONG_EXPOSURE = 5

        /** Length of a random light leak sequence (photos per cycle). */
        const val LIGHT_LEAK_SEQUENCE_SIZE = 5

        /** Choices for how many photos in each [LIGHT_LEAK_SEQUENCE_SIZE]-photo sequence get a random light leak. */
        val LIGHT_LEAK_RATES = listOf(1, 2, 3, 4, 5)

        const val MIN_QUALITY = 70

        /** JPEG quality for the processed preview embedded inside saved DNGs. */
        const val RAW_PREVIEW_QUALITY = 85

        const val SMALL_LONG_SIDE = 3000
        /** Light sharpening after the downscale to [SMALL_LONG_SIDE] (luma unsharp mask, `band_ops.h`); full size gets none. */
        const val SMALL_SHARPEN = 0.5f
        /** Default raws merged per shot with [BurstMode]: noise about 1/sqrt of it where nothing moves (~2.8x less). */
        const val BURST_FRAMES = 8

        /** Allowed frame counts for RAW burst merge (`4` or `8`, matching iOS). */
        val BURST_FRAME_COUNTS = listOf(4, 8)
        /** Film + B&W: added to the Contrast slider's value (owner's choice, 2026-10-31: punchier than plain B&W). */
        const val FILM_MONO_CONTRAST = 20f

        /** Added to Contrast / Saturation for Natural and the plain LUT looks (not Film, B&W or the experimental looks). */
        const val LOOK_CONTRAST = 6f
        const val LOOK_SATURATION = 8f

        /**
         * Range of the preview calibration; the Pixel's lenses need 0.5 (selfie) to ~9 (T3), the Galaxy Tab S11 Ultra's
         * back camera ~0.045 (its ISP adds a gain the raw never gets).
         */
        const val MIN_SCALE = 1f / 64
        const val MAX_SCALE = 32f

        fun lensKey(front: Boolean, lens: String, hiRes: Boolean = false) =
            (if (hiRes) "H" else "") + (if (front) "F" else "") + lens

        fun flashGuideKey(lensKey: String, distanceKnown: Boolean) = if (distanceKnown) lensKey else "$lensKey?"
    }
}

object CameraSettingsStore {
    private const val PREFS = "camera"

    /*
     * Calibration storage. Preview scales: each [PreviewLevel] has its own key ([PreviewLevel.scalesKey]), as a scale
     * learned under one means something else under another. "previewScales3" (BOOSTED): learned with the explicit sRGB
     * preview curve and the still-exposure prediction (CameraController.stillGain); earlier values were learned
     * without them and are dropped.
     */
    private const val FLASH_GUIDES_KEY = "flashGuides"

    /**
     * Where [slot]'s preview scales under [level] are stored (`CameraPlatform.calibrationSlot`; empty = the phone's
     * own).
     */
    internal fun scalesKey(slot: String, level: PreviewLevel = PreviewLevel.BOOSTED) =
        if (slot.isEmpty()) level.scalesKey else "${level.scalesKey}@$slot"

    /** Where [slot]'s flash guides are stored. */
    internal fun flashGuidesKey(slot: String) = if (slot.isEmpty()) FLASH_GUIDES_KEY else "$FLASH_GUIDES_KEY@$slot"

    /** [CameraSettings.onlyInApp] alone, for what runs without the rest. */
    fun onlyInApp(context: Context): Boolean = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("onlyInApp", false)

    /** The saved settings, with the calibration learned under [calibrationSlot] (preview scales: under [level]). */
    @Synchronized
    fun load(context: Context, calibrationSlot: String, level: PreviewLevel = PreviewLevel.BOOSTED): CameraSettings {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val d = CameraSettings()
        // Saved before Saved files existed, with the experimental motion data switch on (read once: saving writes both).
        val legacyMotion = !p.contains("videoSavedFiles") && p.getBoolean("videoMotionData", false)
        val always = CameraSettings(
            jpegQuality = p.getInt("jpegQuality", d.jpegQuality).coerceIn(CameraSettings.MIN_QUALITY, 100),
            saveHeic = p.getBoolean("saveHeic", d.saveHeic),
            onlyInApp = p.getBoolean("onlyInApp", d.onlyInApp),
            keepDng = p.getBoolean("keepDng", d.keepDng),
            rawWithJpeg = p.getBoolean("rawWithJpeg", d.rawWithJpeg),
            stackRawJpeg = p.getBoolean("stackRawJpeg", d.stackRawJpeg),
            rawPreview = runCatching { RawPreview.valueOf(p.getString("rawPreview", null)!!) }.getOrDefault(d.rawPreview),
            lossyDng = p.getBoolean("lossyDng", d.lossyDng),
            lossyDngWhenCharging = p.getBoolean("lossyDngWhenCharging", d.lossyDngWhenCharging),
            smallExport = p.getBoolean("smallExport", d.smallExport),
            maxRes = p.getBoolean("maxRes", d.maxRes),
            nonRawLenses = p.getBoolean("nonRawLenses", d.nonRawLenses),
            rememberLast = p.getBoolean("rememberLast", d.rememberLast),
            noSavingOnCharger = p.getBoolean("noSavingOnCharger", d.noSavingOnCharger),
            showHistogram = p.getBoolean("showHistogram", d.showHistogram),
            showGrid = p.getBoolean("showGrid", d.showGrid),
            language = AppLanguage.of(p.getString("language", null)),
            showLevel = p.getBoolean("showLevel", d.showLevel),
            showZoomControl = p.getBoolean("showZoomControl", d.showZoomControl),
            zoomMode = p.getString("zoomMode", null)
                ?.let { runCatching { ZoomMode.valueOf(it) }.getOrNull() }
                ?: d.zoomMode,
            burstMode = runCatching { BurstMode.valueOf(p.getString("burstMode", null)!!) }.getOrDefault(d.burstMode),
            burstFrameCount = p.getInt("burstFrameCount", d.burstFrameCount).takeIf { it in CameraSettings.BURST_FRAME_COUNTS } ?: d.burstFrameCount,
            selfTimer = p.getInt("selfTimer", d.selfTimer).takeIf { it in CameraSettings.SELF_TIMERS } ?: d.selfTimer,
            longExposure = p.getInt("longExposure", d.longExposure).takeIf { it in CameraSettings.LONG_EXPOSURES } ?: d.longExposure,
            // Before the stack choice, a Boolean: lighten (trails) or the mean.
            longExposureStack = app.rawboy.camera.capture.LongExposureStack.of(
                p.getString("longExposureStack", null), p.getBoolean("longExposureLighten", false),
            ),
            shutterSound = p.getBoolean("shutterSound", d.shutterSound),
            geotag = p.getBoolean("geotag", d.geotag),
            hdrGainMap = p.getBoolean("hdrGainMap", d.hdrGainMap),
            mirrorSelfie = p.getBoolean("mirrorSelfie", d.mirrorSelfie),
            randomLightLeak = p.getBoolean("randomLightLeak", d.randomLightLeak),
            randomLightLeakRate = p.getInt("randomLightLeakRate", d.randomLightLeakRate)
                .takeIf { it in CameraSettings.LIGHT_LEAK_RATES } ?: d.randomLightLeakRate,
            shortSideSprockets = p.getBoolean("shortSideSprockets", d.shortSideSprockets),
            extremeHalation = p.getBoolean("extremeHalation", d.extremeHalation),
            photoFrame = p.getString("photoFrame", null)
                ?.let { runCatching { PhotoFrame.valueOf(it) }.getOrNull() }
                ?: if (p.getBoolean("dateStamp", false)) PhotoFrame.DATE_STAMP else d.photoFrame,
            lastPhotoFrame = p.getString("lastPhotoFrame", null)
                ?.let { runCatching { PhotoFrame.valueOf(it) }.getOrNull() }
                ?.takeIf { it != PhotoFrame.NONE }
                ?: (p.getString("photoFrame", null)
                    ?.let { runCatching { PhotoFrame.valueOf(it) }.getOrNull() }
                    ?.takeIf { it != PhotoFrame.NONE }
                    ?: if (p.getBoolean("dateStamp", false)) PhotoFrame.DATE_STAMP else d.lastPhotoFrame),
            frameAspect = FrameAspect.byId(p.getString("frameAspect", d.frameAspect.id)),
            videoAspect = FrameAspect.byId(p.getString("videoAspect", d.videoAspect.id)),
            dateStampFormat = runCatching { DateStampFormat.valueOf(p.getString("dateStampFormat", null)!!) }.getOrDefault(d.dateStampFormat),
            dateStampStyle = runCatching { DateStampStyle.valueOf(p.getString("dateStampStyle", null)!!) }.getOrDefault(d.dateStampStyle),
            timeStampFormat = runCatching { TimeStampFormat.valueOf(p.getString("timeStampFormat", null)!!) }.getOrDefault(d.timeStampFormat),
            pentax645Fields = Pentax645Field.parseSet(p.getString("pentax645Fields", null)),
            pentax645Order = Pentax645Field.parseOrder(p.getString("pentax645Order", null)),
            pentax645Flip = p.getBoolean("pentax645Flip", d.pentax645Flip),
            frameColor = runCatching { FilmFrameColor.valueOf(p.getString("frameColor", null)!!) }.getOrDefault(d.frameColor),
            frameColorAuto = p.getBoolean("frameColorAuto", d.frameColorAuto),
            frameColorMatch = p.getBoolean("frameColorMatch", d.frameColorMatch),
            scanQr = p.getBoolean("scanQr", d.scanQr),
            grain = p.getBoolean("grain", d.grain),
            trackFocus = p.getBoolean("trackFocus", d.trackFocus),
            gimbal = p.getBoolean("gimbal", d.gimbal),
            experimental = p.getBoolean("experimental", d.experimental),
            easy = p.getBoolean("easy", d.easy),
            easyMono = p.getBoolean("easyMono", d.easyMono),
            street = p.getBoolean("street", d.street),
            streetOnPowerLaunch = p.getBoolean("streetOnPowerLaunch", d.streetOnPowerLaunch),
            powerLaunchCamera = PowerLaunchCamera.parse(p.getString("powerLaunchCamera", null)),
            streetMono = p.getBoolean("streetMono", d.streetMono),
            streetSnapFocus = runCatching { app.rawboy.camera.capture.SnapFocus.valueOf(p.getString("streetSnapFocus", null)!!) }.getOrDefault(d.streetSnapFocus),
            streetShutter = runCatching { app.rawboy.camera.capture.StreetShutter.valueOf(p.getString("streetShutter", null)!!) }.getOrDefault(d.streetShutter),
            streetTapToShoot = p.getBoolean("streetTapToShoot", d.streetTapToShoot),
            streetZsl = p.getBoolean("streetZsl", d.streetZsl),
            video4k = p.getBoolean("video4k", d.video4k),
            rawViewfinder = p.getBoolean("rawViewfinder", d.rawViewfinder),
            rawVideoUntested = p.getBoolean("rawVideoUntested", d.rawVideoUntested),
            zslBurst = p.getBoolean("zslBurst", d.zslBurst),
            burstHighlightBracket = p.getBoolean("burstHighlightBracket", d.burstHighlightBracket),
            binnedHighIso4k = p.getBoolean("binnedHighIso4k", d.binnedHighIso4k),
            videoDenoise = runCatching { VideoDenoiseLevel.valueOf(p.getString("videoDenoise", null)!!) }.getOrDefault(d.videoDenoise),
            videoHorizonLock = p.getBoolean("videoHorizonLock", d.videoHorizonLock),
            saveDepth = p.getBoolean("saveDepth", d.saveDepth),
            depthPortrait = p.getBoolean("depthPortrait", d.depthPortrait),
            depthSource = runCatching { DepthSource.valueOf(p.getString("depthSource", null)!!) }.getOrDefault(d.depthSource),
            videoStabilizationMode = when {
                // Before Saved files: the experimental motion data switch is Enhanced now.
                legacyMotion -> VideoStabilizationMode.ENHANCED
                else -> p.getString("videoStabilizationMode", null)
                    ?.let { runCatching { VideoStabilizationMode.valueOf(it) }.getOrNull() }
                    ?: if (p.contains("videoStabilization")) {
                        if (p.getBoolean("videoStabilization", false)) VideoStabilizationMode.OPTICAL else VideoStabilizationMode.OFF
                    } else {
                        d.videoStabilizationMode
                    }
            },
            // Those who had motion data on kept their videos beside the stabilized copies.
            videoSavedFiles = if (legacyMotion) StabilizedFiles.BOTH
            else runCatching { StabilizedFiles.valueOf(p.getString("videoSavedFiles", null)!!) }.getOrDefault(d.videoSavedFiles),
            videoFps = runCatching { VideoFps.valueOf(p.getString("videoFps", null)!!) }.getOrDefault(d.videoFps),
            videoTenBit = p.getBoolean("videoTenBit", d.videoTenBit),
            flatVideo = p.getBoolean("flatVideo", d.flatVideo),
            videoQuality = runCatching { VideoQuality.valueOf(p.getString("videoQuality", null)!!) }.getOrDefault(d.videoQuality),
            previewScales = parseScales(p.getString(scalesKey(calibrationSlot, level), null)),
            flashGuides = parseScales(p.getString(flashGuidesKey(calibrationSlot), null), min = 1e-2f, max = 1e4f),
            // "FLASH" (plain flash, since removed) becomes Focus-flash.
            flash = when (val f = p.getString("flash", null)) {
                "FLASH" -> FlashMode.FOCUS_FLASH
                else -> runCatching { FlashMode.valueOf(f!!) }.getOrDefault(d.flash)
            },
            // The B&W button, its stock and its filter come back with or without rememberLast.
            mono = p.getBoolean("mono", d.mono),
            monoLookId = p.getString("monoLook", d.monoLookId) ?: d.monoLookId,
            filter = BwFilter.fromKey(p.getString("filter", null)) ?: d.filter,
        )
        if (!always.rememberLast) return always
        val remembered = always.copy(
            lookId = p.getString("look", d.lookId) ?: d.lookId,
            strength = p.getFloat("strength", d.strength).coerceIn(0f, 100f),
            // Brightness (-100..100 = -3..+3 EV) before it became Exposure (2026-11-28).
            exposureEv = CameraSettings.snapExposure(
                if (p.contains("exposureEv")) p.getFloat("exposureEv", d.exposureEv)
                else p.getFloat("brightness", 0f) / 100f * LookApplier.BRIGHTNESS_EV,
            ),
            warmth = p.getFloat("warmth", d.warmth).coerceIn(-100f, 100f),
            film = p.getBoolean("film", d.film),
            filmLookId = p.getString("filmLook", d.filmLookId) ?: d.filmLookId,
            doubleExposureBlend = app.rawboy.camera.capture.DoubleExposureBlend.of(p.getString("doubleExposureBlend", null)),
            front = p.getBoolean("front", d.front),
            lens = p.getString("lens", d.lens) ?: d.lens,
        )
        // A black and white look picked before RawBoy Camera had B&W mode now opens that mode on it.
        if (Edition.monoLooks.none { it.id == remembered.lookId }) return remembered
        return remembered.copy(mono = true, monoLookId = remembered.lookId, lookId = d.lookId)
    }

    /**
     * Last camera `(front, lens)` persisted by [save] or [saveLastCamera], regardless of [CameraSettings.rememberLast].
     * Used when [CameraSettings.powerLaunchCamera] is [PowerLaunchCamera.Last] on a cold start.
     */
    @Synchronized
    fun lastCamera(context: Context): Pair<Boolean, String> {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val d = CameraSettings()
        return p.getBoolean("front", d.front) to (p.getString("lens", d.lens) ?: d.lens)
    }

    /** Records the last opened `(front, lens)` when it changed, for [PowerLaunchCamera.Last] on cold starts. */
    @Synchronized
    fun saveLastCamera(context: Context, front: Boolean, lens: String) {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val d = CameraSettings()
        if (p.getBoolean("front", d.front) == front && (p.getString("lens", d.lens) ?: d.lens) == lens) return
        p.edit().putBoolean("front", front).putString("lens", lens).apply()
    }

    /**
     * Saves user controls, so switching [CameraSettings.rememberLast] on later starts from the current state.
     * Calibration maps are written by [updatePreviewScale] and [updateFlashGuide] so background develops never race a
     * slider edit.
     */
    @Synchronized
    fun save(context: Context, s: CameraSettings) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("look", s.lookId)
            .putFloat("strength", s.strength)
            .putFloat("exposureEv", s.exposureEv)
            .putFloat("warmth", s.warmth)
            .putBoolean("mono", s.mono)
            .putString("monoLook", s.monoLookId)
            .putBoolean("film", s.film)
            .putString("filmLook", s.filmLookId)
            .putString("filter", s.filter.key)
            .putInt("jpegQuality", s.jpegQuality)
            .putBoolean("saveHeic", s.saveHeic)
            .putBoolean("onlyInApp", s.onlyInApp)
            .putBoolean("keepDng", s.keepDng)
            .putBoolean("rawWithJpeg", s.rawWithJpeg)
            .putBoolean("stackRawJpeg", s.stackRawJpeg)
            .putString("rawPreview", s.rawPreview.name)
            .putBoolean("lossyDng", s.lossyDng)
            .putBoolean("lossyDngWhenCharging", s.lossyDngWhenCharging)
            .putBoolean("smallExport", s.smallExport)
            .putBoolean("maxRes", s.maxRes)
            .putBoolean("nonRawLenses", s.nonRawLenses)
            .putBoolean("rememberLast", s.rememberLast)
            .putBoolean("noSavingOnCharger", s.noSavingOnCharger)
            .putBoolean("showHistogram", s.showHistogram)
            .putBoolean("showGrid", s.showGrid)
            .putString("language", s.language.name)
            .putBoolean("showLevel", s.showLevel)
            .putBoolean("showZoomControl", s.showZoomControl)
            .putString("zoomMode", s.zoomMode.name)
            .putString("burstMode", s.burstMode.name)
            .putInt("burstFrameCount", s.burstFrameCount)
            .putInt("selfTimer", s.selfTimer)
            .putInt("longExposure", s.longExposure)
            .putString("longExposureStack", s.longExposureStack.name)
            .putString("doubleExposureBlend", s.doubleExposureBlend.name)
            .putBoolean("shutterSound", s.shutterSound)
            .putBoolean("geotag", s.geotag)
            .putBoolean("hdrGainMap", s.hdrGainMap)
            .putBoolean("mirrorSelfie", s.mirrorSelfie)
            .putBoolean("randomLightLeak", s.randomLightLeak)
            .putInt("randomLightLeakRate", s.randomLightLeakRate)
            .putBoolean("shortSideSprockets", s.shortSideSprockets)
            .putBoolean("extremeHalation", s.extremeHalation)
            .putString("photoFrame", s.photoFrame.name)
            .putString("lastPhotoFrame", (if (s.photoFrame != PhotoFrame.NONE) s.photoFrame else s.lastPhotoFrame).name)
            .putBoolean("dateStamp", s.photoFrame == PhotoFrame.DATE_STAMP)
            .putString("frameAspect", s.frameAspect.id)
            .putString("videoAspect", s.videoAspect.id)
            .putString("dateStampFormat", s.dateStampFormat.name)
            .putString("dateStampStyle", s.dateStampStyle.name)
            .putString("timeStampFormat", s.timeStampFormat.name)
            .putString("pentax645Fields", Pentax645Field.serialize(s.pentax645Fields))
            .putString("pentax645Order", Pentax645Field.serializeOrder(s.pentax645Order))
            .putBoolean("pentax645Flip", s.pentax645Flip)
            .putString("frameColor", s.frameColor.name)
            .putBoolean("frameColorAuto", s.frameColorAuto)
            .putBoolean("frameColorMatch", s.frameColorMatch)
            .putBoolean("scanQr", s.scanQr)
            .putBoolean("grain", s.grain)
            .putBoolean("trackFocus", s.trackFocus)
            .putBoolean("gimbal", s.gimbal)
            .putBoolean("experimental", s.experimental)
            .putBoolean("easy", s.easy)
            .putBoolean("easyMono", s.easyMono)
            .putBoolean("street", s.street)
            .putBoolean("streetOnPowerLaunch", s.streetOnPowerLaunch)
            .putString("powerLaunchCamera", s.powerLaunchCamera.serialize())
            .putBoolean("streetMono", s.streetMono)
            .putString("streetSnapFocus", s.streetSnapFocus.name)
            .putString("streetShutter", s.streetShutter.name)
            .putBoolean("streetTapToShoot", s.streetTapToShoot)
            .putBoolean("streetZsl", s.streetZsl)
            .putBoolean("video4k", s.video4k)
            .putBoolean("rawViewfinder", s.rawViewfinder)
            .putBoolean("rawVideoUntested", s.rawVideoUntested)
            .putBoolean("zslBurst", s.zslBurst)
            .putBoolean("burstHighlightBracket", s.burstHighlightBracket)
            .putBoolean("binnedHighIso4k", s.binnedHighIso4k)
            .putString("videoDenoise", s.videoDenoise.name)
            .putString("videoSavedFiles", s.videoSavedFiles.name)
            .putBoolean("videoHorizonLock", s.videoHorizonLock)
            .putBoolean("saveDepth", s.saveDepth)
            .putBoolean("depthPortrait", s.depthPortrait)
            .putString("depthSource", s.depthSource.name)
            .putString("videoStabilizationMode", s.videoStabilizationMode.name)
            .putString("videoFps", s.videoFps.name)
            .putBoolean("videoTenBit", s.videoTenBit)
            .putBoolean("flatVideo", s.flatVideo)
            .putString("videoQuality", s.videoQuality.name)
            .putBoolean("front", s.front)
            .putString("lens", s.lens)
            .putString("flash", s.flash.name)
            .apply()
    }

    /**
     * Every learned calibration entry, all slots: storage key ("previewScales3", "flashGuides@neutral+tensor") to its
     * "lens=value;…" text (the device report). Nothing else from the settings.
     */
    @Synchronized
    fun calibration(context: Context): List<Pair<String, String>> =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).all.entries
            .filter { (key, value) ->
                value is String && (PreviewLevel.entries.any { key == it.scalesKey || key.startsWith("${it.scalesKey}@") } ||
                    key == FLASH_GUIDES_KEY || key.startsWith("$FLASH_GUIDES_KEY@"))
            }
            .map { it.key to it.value as String }
            .sortedBy { it.first }

    /** Updates one lens's [CameraSettings.previewScales] entry in [slot]'s storage under [level], returning the new scale. */
    @Synchronized
    fun updatePreviewScale(context: Context, slot: String, level: PreviewLevel, lens: String, estimate: Float): Float {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val scales = parseScales(p.getString(scalesKey(slot, level), null))
        val known = scales[lens]
        val scale = if (known == null) estimate else known * kotlin.math.sqrt(estimate / known)
        val clamped = scale.coerceIn(CameraSettings.MIN_SCALE, CameraSettings.MAX_SCALE)
        val updated = scales + (lens to clamped)
        p.edit().putString(scalesKey(slot, level), updated.entries.joinToString(";") { "${it.key}=${it.value}" }).apply()
        return clamped
    }

    /** Updates one lens's [CameraSettings.flashGuides] entry in [slot]'s storage, returning the new guide. */
    @Synchronized
    fun updateFlashGuide(context: Context, slot: String, key: String, estimate: Float, min: Float, max: Float): Float {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val guides = parseScales(p.getString(flashGuidesKey(slot), null), min = min, max = max)
        val known = guides[key]
        val guide = (if (known == null) estimate else known * kotlin.math.sqrt(estimate / known)).coerceIn(min, max)
        val updated = guides + (key to guide)
        p.edit().putString(flashGuidesKey(slot), updated.entries.joinToString(";") { "${it.key}=${it.value}" }).apply()
        return guide
    }

    /**
     * Increments and returns today's 1-based frame counter (resetting to 1 at the start of each local calendar day).
     */
    @Synchronized
    fun nextFrameNumber(context: Context, timeMs: Long = System.currentTimeMillis()): Int {
        val day = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(timeMs))
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        return nextFrameNumberForDay(p, day)
    }

    internal fun nextFrameNumberForDay(p: SharedPreferences, day: String): Int {
        val storedDay = p.getString("frameCountDay", null)
        val next = if (storedDay == day) p.getInt("frameCount", 0) + 1 else 1
        p.edit().putString("frameCountDay", day).putInt("frameCount", next).apply()
        return next
    }

    /**
     * Draws whether the next shot should receive a random light leak under [rate] (1..5 out of 5 photos),
     * persisting the remaining shuffled sequence across app launches.
     */
    @Synchronized
    fun nextLightLeak(context: Context, rate: Int): Boolean {
        val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val (leak, next) = LightLeakSequence.next(p.getString("randomLightLeakSeq", null), rate)
        p.edit().putString("randomLightLeakSeq", next).apply()
        return leak
    }

    /** "W=1.1;T=0.95;FW=1.0" -> map; malformed entries are skipped. */
    private fun parseScales(text: String?, min: Float = CameraSettings.MIN_SCALE, max: Float = CameraSettings.MAX_SCALE): Map<String, Float> =
        text.orEmpty().split(';').mapNotNull { entry ->
            val (key, value) = entry.split('=').takeIf { it.size == 2 } ?: return@mapNotNull null
            value.toFloatOrNull()?.takeIf { it > 0f }?.let { key to it.coerceIn(min, max) }
        }.toMap()
}

/** Frame merging for each shot (the burst button): cycles ON -> AUTO -> OFF. */
enum class BurstMode {
    /** Always merge [CameraSettings.BURST_FRAMES] frames. */
    ON,

    /** Merge only in low light ([LowLight]); one frame otherwise. The default: stacking is not obvious to users. */
    AUTO,

    /** Always one frame. */
    OFF;

    fun merges(lowLight: Boolean): Boolean = this == ON || (this == AUTO && lowLight)

    fun next(): BurstMode = when (this) {
        ON -> AUTO
        AUTO -> OFF
        OFF -> ON
    }
}

/**
 * Where Settings › Save depth map gets its depth. [SENSOR] and [DUAL_PIXEL] need the active lens to offer them
 * (`CameraController.Info.hasHardwareDepth` / `hasDualPixel`); [AI] works on any lens.
 */
enum class DepthSource(val label: String) {
    /** The camera's own depth output (`ImageFormat.DEPTH16`): a ToF or stereo depth camera. */
    SENSOR("Depth sensor"),

    /** Depth from the sensor's dual-pixel autofocus data (a raw depth stream), streamed with the still. */
    DUAL_PIXEL("Dual pixel"),

    /** Estimated from the photo by an on-device model (Depth Anything V2 Small). */
    AI("AI estimate");

    /** This source if the lens offers it, else the next best it does: sensor, then dual pixel, then AI. */
    fun usable(sensor: Boolean, dualPixel: Boolean): DepthSource = when {
        this == SENSOR && sensor -> SENSOR
        this == DUAL_PIXEL && dualPixel -> DUAL_PIXEL
        this == AI -> AI
        sensor -> SENSOR
        dualPixel -> DUAL_PIXEL
        else -> AI
    }
}

/** Video recording quality (bitrate): Low, Optimal (the default), or High. */
enum class VideoQuality(val label: String, val bitrate: Int, val flatBitrate: Int) {
    LOW("Low", bitrate = 12_000_000, flatBitrate = 18_000_000),
    OPTIMAL("Optimal", bitrate = 22_000_000, flatBitrate = 34_000_000),
    HIGH("High", bitrate = 35_000_000, flatBitrate = 50_000_000);

    fun bitrate(flat: Boolean): Int = if (flat) flatBitrate else bitrate
}

/** Video frame rate choice: 30 fps (default) or 24 fps (cinematic cadence and ~20% lower heat/GPU load). */
enum class VideoFps(val value: Int, val label: String) {
    FPS_30(30, "30 fps"),
    FPS_24(24, "24 fps"),
}

/**
 * Video mode stabilization:
 * - [OFF]: OIS and EIS both off (tripod / gimbal).
 * - [OPTICAL]: lens OIS only (no crop, no delay).
 * - [STANDARD]: Camera2 hardware preview stabilization (EIS + OIS, zero double-compression; falls back to OIS where unavailable).
 */
enum class VideoStabilizationMode(val label: String) {
    OFF("Off"),
    OPTICAL("Optical"),
    STANDARD("Standard"),

    /**
     * OIS while recording the whole 4:3 frame with motion data, then a steadied 16:9 video rendered from it
     * ([app.rawboy.camera.stab.VideoStabilizer]); [CameraSettings.videoSavedFiles] says what is kept.
     */
    ENHANCED("Enhanced"),
}

/**
 * Video's high-ISO denoise (docs/high-iso-denoise.md). Every level but [OFF] runs only while the frame's noise
 * profile reads past [onAt] ([app.rawboy.auto.analysis.LiveNoiseGate]): video from the ISP then asks for the ISP's
 * HIGH_QUALITY noise reduction; graded video from RAW gets a colour-only denoise of [strength] × what the noise asks
 * for, reading the 512 px live copy over about [footprint] full-resolution pixels.
 */
enum class VideoDenoiseLevel(val label: String, val onAt: Float, val strength: Float, val footprint: Float) {
    OFF("No denoise", Float.POSITIVE_INFINITY, 0f, 8f),
    LIGHT("Light", 40f, 1f, 8f),
    OPTIMAL("Optimal", 32f, 2f, 12f),
    HIGH("High", 24f, 3f, 16f),
}

/** What [VideoStabilizationMode.ENHANCED] keeps: the steadied video alone (the original goes once it is saved), or both. */
enum class StabilizedFiles(val label: String) {
    STABILIZED_ONLY("Stabilized only"),
    BOTH("Original + stabilized"),
}

/**
 * Low-light criteria for [BurstMode.AUTO]. TUNE HERE.
 *
 * The measure is the preview's exposure product `ISO x exposure time (s) x postRawBoost` (what the camera's AE
 * needed for the scene; higher = darker). Rough scale: sunny day ~0.1, bright indoors ~3, dim indoors ~10-20,
 * dark indoors / night 24-60+. Schmitt triggers avoid flicker at both edges:
 * - Good light ([Level.NONE], 1 frame) <-> moderate low light ([Level.MODERATE], 4 frames):
 *   switches ON at or above [ENTER_PRODUCT] (6) and OFF again only below [EXIT_PRODUCT] (4)
 *   (e.g. ISO 400 at 1/60 s, 6.7, enters 4 frames; bright indoors at ~3 stays at 1 frame).
 * - Moderate low light ([Level.MODERATE], 4 frames) <-> deep low light ([Level.DEEP], 8 frames):
 *   switches ON at or above [ENTER_DEEP_PRODUCT] (24) and OFF again only below [EXIT_DEEP_PRODUCT] (16)
 *   (e.g. ISO 800 at 1/30 s, 26.7, or ISO 1400 at 1/15 s, 93, enters 8 frames).
 *
 * Check the logcat line "shutter ..." (ISO, exposure, boost, light=...) in real scenes, and adjust.
 * Flash shots never merge, whatever the light.
 */
object LowLight {
    /**
     * Three light tiers for [BurstMode.AUTO]:
     * - [NONE]: good light (1 frame).
     * - [MODERATE]: dim indoors / shade (4 frames).
     * - [DEEP]: dark indoors / night (8 frames).
     */
    enum class Level(val frames: Int) {
        NONE(1),
        MODERATE(4),
        DEEP(8);

        val isLowLight: Boolean get() = this != NONE
    }

    const val ENTER_PRODUCT = 6f
    const val EXIT_PRODUCT = 4f
    const val ENTER_DEEP_PRODUCT = 24f
    const val EXIT_DEEP_PRODUCT = 16f

    fun product(iso: Float, exposureNs: Long, postRawBoost: Float): Float =
        iso * (exposureNs / 1e9f) * postRawBoost.coerceAtLeast(1f)

    /** Next low-light state given the previous one (hysteresis). Unknown exposure keeps [previous]. */
    fun next(previous: Boolean, iso: Float, exposureNs: Long, postRawBoost: Float): Boolean {
        if (iso <= 0f || exposureNs <= 0L) return previous
        val v = product(iso, exposureNs, postRawBoost)
        return if (previous) v >= EXIT_PRODUCT else v >= ENTER_PRODUCT
    }

    /**
     * Next light tier given the previous one (hysteresis at both the 4-frame and 8-frame thresholds).
     * Large jumps (e.g. sunlight straight into a dark room, or vice versa) can cross both thresholds at once.
     * Unknown exposure keeps [previous].
     */
    fun nextLevel(previous: Level, iso: Float, exposureNs: Long, postRawBoost: Float): Level {
        if (iso <= 0f || exposureNs <= 0L) return previous
        val v = product(iso, exposureNs, postRawBoost)
        return when (previous) {
            Level.NONE -> when {
                v >= ENTER_DEEP_PRODUCT -> Level.DEEP
                v >= ENTER_PRODUCT -> Level.MODERATE
                else -> Level.NONE
            }
            Level.MODERATE -> when {
                v >= ENTER_DEEP_PRODUCT -> Level.DEEP
                v < EXIT_PRODUCT -> Level.NONE
                else -> Level.MODERATE
            }
            Level.DEEP -> when {
                v < EXIT_PRODUCT -> Level.NONE
                v < EXIT_DEEP_PRODUCT -> Level.MODERATE
                else -> Level.DEEP
            }
        }
    }
}

/**
 * Draws random light leak decisions in shuffled sequences of [CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE] (5) photos:
 * in every 5-photo sequence, exactly `rate` photos (1..5) get a leak at uniformly random positions so the next
 * leak cannot be predicted.
 *
 * State is encoded as `"<rate>:<remainingBits>"` (e.g. `"2:0101"`) so it can be persisted across app launches.
 */
object LightLeakSequence {
    /**
     * Consumes the next shot's decision for [rate] (clamped to `1..sequenceSize`) from [state], returning
     * `(shouldLeak, nextState)`. When [state] is null, malformed, empty, or belongs to a different rate, a fresh
     * shuffled sequence of [sequenceSize] slots with `rate` leaks is dealt.
     */
    fun next(
        state: String?,
        rate: Int,
        sequenceSize: Int = CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE,
        random: kotlin.random.Random = kotlin.random.Random.Default,
    ): Pair<Boolean, String> {
        val k = rate.coerceIn(1, sequenceSize)
        if (k >= sequenceSize) return true to ""
        val remaining = parseRemaining(state, k, sequenceSize)
        val queue = if (remaining.isNullOrEmpty()) deal(k, sequenceSize, random) else remaining
        val decision = queue[0] == '1'
        val rest = queue.substring(1)
        val nextState = if (rest.isEmpty()) "" else "$k:$rest"
        return decision to nextState
    }

    private fun parseRemaining(state: String?, rate: Int, sequenceSize: Int): String? {
        if (state.isNullOrEmpty()) return null
        val sep = state.indexOf(':')
        if (sep <= 0 || sep == state.lastIndex) return null
        val storedRate = state.substring(0, sep).toIntOrNull() ?: return null
        if (storedRate != rate) return null
        val bits = state.substring(sep + 1)
        if (bits.length > sequenceSize || bits.any { it != '0' && it != '1' }) return null
        return bits
    }

    private fun deal(rate: Int, sequenceSize: Int, random: kotlin.random.Random): String {
        val slots = CharArray(sequenceSize) { if (it < rate) '1' else '0' }
        for (i in sequenceSize - 1 downTo 1) {
            val j = random.nextInt(i + 1)
            val tmp = slots[i]
            slots[i] = slots[j]
            slots[j] = tmp
        }
        return String(slots)
    }
}

/** Embedded processed JPEG preview written into saved DNG files (Adobe DNG SDK). */
enum class RawPreview(val label: String, val maxLongSide: Int?) {
    /** 3000 px long-side processed JPEG at quality 85 (default). */
    P3000("3000 px", 3000),
    /** 12 MP (4000 px long-side cap) processed JPEG at quality 85. */
    MP12("12 MP", 4000),
    /** Pure RAW: no embedded processed preview; skips develop when [CameraSettings.rawWithJpeg] is off. */
    NONE("Pure RAW", null),
}

/**
 * Which camera opens when RawBoy Camera is launched via a power-button double press
 * (`STILL_IMAGE_CAMERA` / `STILL_IMAGE_CAMERA_SECURE`).
 *
 * Defaults to the back main (`W`) lens; can be switched to [Last] ("Last opened") or any specific lens on the phone.
 */
sealed class PowerLaunchCamera {
    /** Reopen whichever camera and lens were last opened. */
    data object Last : PowerLaunchCamera()

    /** Always open a specific camera ([front] = selfie vs back) and [lens] label (`UW`, `W`, `T`, …). */
    data class Lens(val front: Boolean, val lens: String) : PowerLaunchCamera()

    fun serialize(): String = when (this) {
        Last -> LAST_KEY
        is Lens -> if (front) "F:$lens" else "B:$lens"
    }

    companion object {
        private const val LAST_KEY = "LAST"

        /** Default fixed camera: back main wide lens (`W`). */
        val DEFAULT_LENS: Lens = Lens(front = false, lens = "W")

        /** Default setting value: open the back `W` camera on power-button double press. */
        val DEFAULT: PowerLaunchCamera = DEFAULT_LENS

        fun parse(text: String?): PowerLaunchCamera {
            if (text.isNullOrEmpty()) return DEFAULT
            if (text == LAST_KEY) return Last
            if (text.length > 2 && text[1] == ':') {
                val label = text.substring(2)
                return when (text[0]) {
                    'B' -> Lens(front = false, lens = label)
                    'F' -> Lens(front = true, lens = label)
                    else -> DEFAULT
                }
            }
            return DEFAULT
        }

        /** Resolves [choice] to `(front, lens)` given the last opened camera `(lastFront, lastLens)`. */
        fun resolve(choice: PowerLaunchCamera, lastFront: Boolean, lastLens: String): Pair<Boolean, String> =
            when (choice) {
                Last -> lastFront to lastLens
                is Lens -> choice.front to choice.lens
            }

        /**
         * Builds the selectable camera list for Settings (back lenses widest-first, then front lenses), always
         * including `W` if back lenses have not been discovered yet and keeping [selected] visible if it is a [Lens].
         */
        fun optionsFor(
            backLenses: List<String>,
            frontLenses: List<String>,
            selected: PowerLaunchCamera = DEFAULT,
        ): List<Lens> {
            val out = ArrayList<Lens>(backLenses.size + frontLenses.size + 1)
            val backs = backLenses.ifEmpty { listOf("W") }
            for (l in backs) {
                val item = Lens(front = false, lens = l)
                if (item !in out) out += item
            }
            for (l in frontLenses) {
                val item = Lens(front = true, lens = l)
                if (item !in out) out += item
            }
            if (selected is Lens && selected !in out) {
                out += selected
            }
            return out
        }
    }
}


