package app.rawboy.camera

import app.rawboy.auto.looks.Looks
import app.rawboy.camera.platform.PreviewLevel
import app.rawboy.camera.platform.generic.neutralPlatform
import app.rawboy.develop.DevelopParams
import app.rawboy.export.DateStampFormat
import app.rawboy.export.DateStampStyle
import app.rawboy.export.Pentax645Field
import app.rawboy.export.PhotoFrame
import app.rawboy.export.TimeStampFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraSettingsTest {
    @Test
    fun easyModeForcesThePlainShotAndKeepsTheStoredValues() {
        val pro = CameraSettings(
            exposureEv = 1f, warmth = -20f, keepDng = true, burstMode = BurstMode.ON, selfTimer = 5, longExposure = 10,
            experimental = true, randomLightLeak = true, photoFrame = PhotoFrame.DATE_STAMP, trackFocus = true,
            flatVideo = true, videoStabilizationMode = VideoStabilizationMode.ENHANCED, zslBurst = true, burstHighlightBracket = true, saveDepth = true, depthPortrait = true,
            showHistogram = true, showGrid = true, showLevel = true,
            showZoomControl = true, smallExport = false, jpegQuality = 90, lens = "T", film = false,
        )
        // Off: nothing changes.
        assertEquals(pro, pro.effective)
        val easy = pro.copy(easy = true)
        val e = easy.effective
        assertEquals(0f, e.exposureEv)
        assertEquals(0f, e.warmth)
        assertEquals(BurstMode.AUTO, e.burstMode)
        assertEquals(0, e.activeSelfTimer)
        assertEquals(null, e.longExposureSpec(true, null, PreviewLevel.BOOSTED, 1f))
        // LONG mode decides, not Experimental.
        assertEquals(10, pro.longExposureSpec(true, null, PreviewLevel.BOOSTED, 1f)?.seconds)
        assertEquals(null, pro.longExposureSpec(false, null, PreviewLevel.BOOSTED, 1f))
        assertEquals(10, pro.copy(experimental = false).longExposureSpec(true, null, PreviewLevel.BOOSTED, 1f)?.seconds)
        assertFalse(e.randomLightLeak)
        assertFalse(e.trackFocus || e.flatVideo || e.videoMotionData || e.zslBurst || e.burstHighlightBracket || e.saveDepth || e.depthPortrait)
        assertFalse(e.showHistogram || e.showGrid || e.showLevel || e.showZoomControl)
        // Colour: Film mode on the default film stock; B&W: Film + B&W on the default mono stock.
        assertEquals(Edition.filmLook(Edition.defaultFilmLookId), e.look)
        assertTrue(e.filmMode)
        val bw = easy.copy(easyMono = true).effective
        assertTrue(bw.filmMono)
        assertEquals(Edition.monoLook(Edition.defaultMonoLookId), bw.look)
        assertFalse(pro.copy(easyMono = true).effective.monoMode)
        // What Easy mode leaves alone: RAW, frames, size, quality, lens.
        assertTrue(e.keepDng)
        assertEquals(PhotoFrame.DATE_STAMP, e.photoFrame)
        assertFalse(e.smallExport)
        assertEquals(90, e.jpegQuality)
        assertEquals("T", e.lens)
        // The stored settings keep the user's own values for when Easy mode is off again.
        assertEquals(1f, easy.exposureEv)
        assertEquals(BurstMode.ON, easy.burstMode)
        assertEquals(pro, easy.copy(easy = false).effective)
    }

    @Test
    fun streetModeForcesFastSingleFrameAndKeepsStoredValues() {
        val pro = CameraSettings(
            exposureEv = 2f / 3f, warmth = -15f, keepDng = true, burstMode = BurstMode.ON,
            flash = app.rawboy.camera.capture.FlashMode.FOCUS_FLASH, maxRes = true,
            selfTimer = 5, longExposure = 10, experimental = true, randomLightLeak = true,
            hdrGainMap = true, scanQr = true, trackFocus = true, flatVideo = true,
            videoStabilizationMode = VideoStabilizationMode.ENHANCED, rawViewfinder = true, zslBurst = true, burstHighlightBracket = true, saveDepth = true,
            depthPortrait = true, showHistogram = true, showGrid = true, showLevel = true,
            showZoomControl = true, lens = "UW", film = false,
        )
        assertFalse(pro.streetOnPowerLaunch)
        assertTrue(pro.streetZsl)
        // Ephemeral Street session overrides without mutating settings.street.
        val s = pro.effectiveFor(streetActive = true)
        assertEquals(0f, s.exposureEv)
        assertEquals(0f, s.warmth)
        assertEquals(BurstMode.OFF, s.burstMode)
        assertEquals(app.rawboy.camera.capture.FlashMode.OFF, s.flash)
        assertFalse(s.maxRes || s.hdrGainMap || s.scanQr || s.randomLightLeak || s.rawViewfinder || s.zslBurst || s.burstHighlightBracket)
        assertFalse(s.trackFocus || s.flatVideo || s.videoMotionData || s.saveDepth || s.depthPortrait)
        // Enhanced stabilization (motion data) is off in Street mode: the lens's own stabilization instead.
        assertEquals(VideoStabilizationMode.OPTICAL, s.videoStabilizationMode)
        assertTrue(pro.videoMotionData)
        assertFalse(s.showHistogram || s.showZoomControl)
        assertEquals(0, s.activeSelfTimer)
        // Easy-mode look handling: Colour = default film stock; B&W = Film + B&W default mono stock.
        assertTrue(s.filmMode)
        assertEquals(Edition.filmLook(Edition.defaultFilmLookId), s.look)
        val bw = pro.copy(streetMono = true).effectiveFor(streetActive = true)
        assertTrue(bw.filmMono)
        assertEquals(Edition.monoLook(Edition.defaultMonoLookId), bw.look)
        // Preserves framing guides, RAW choice, and lens.
        assertTrue(s.showGrid)
        assertTrue(s.showLevel)
        assertTrue(s.keepDng)
        assertEquals("UW", s.lens)
        // Stored values remain intact when Street session ends.
        assertEquals(pro, pro.effectiveFor(streetActive = false))
    }

    @Test
    fun defaultsHaveFramesDisabled() {
        val s = CameraSettings()
        assertEquals(PhotoFrame.NONE, s.photoFrame)
        assertEquals(PhotoFrame.PENTAX_645, s.lastPhotoFrame)
        assertEquals(DateStampFormat.DMY, s.dateStampFormat)
        assertEquals(DateStampStyle.CLASSIC, s.dateStampStyle)
        assertEquals(TimeStampFormat.H24, s.timeStampFormat)
        assertFalse(s.pentax645Flip)
        assertFalse(s.showZoomControl)
        assertEquals(Pentax645Field.DEFAULT, s.pentax645Fields)
        assertEquals(Pentax645Field.DEFAULT_ORDER, s.pentax645Order)
        val subset = setOf(Pentax645Field.SHUTTER, Pentax645Field.ISO, Pentax645Field.DATE, Pentax645Field.TIME)
        assertEquals(subset, Pentax645Field.parseSet(Pentax645Field.serialize(subset)))
        // Legacy "datetime" key migrates to both DATE and TIME.
        assertEquals(setOf(Pentax645Field.DATE, Pentax645Field.TIME), Pentax645Field.parseSet("datetime"))
        val customOrder = listOf(Pentax645Field.TIME, Pentax645Field.DATE, Pentax645Field.FRAME_NUMBER)
        val parsedOrder = Pentax645Field.parseOrder(Pentax645Field.serializeOrder(customOrder))
        assertEquals(Pentax645Field.entries.size, parsedOrder.size)
        assertEquals(customOrder, parsedOrder.take(3))
    }

    @Test
    fun grainIsOnByDefaultAndOffRemovesIt() {
        val base = DevelopParams(grain = 20f, filmGrain = 75f)
        val on = CameraSettings()
        assertEquals(true, on.grain)
        val off = on.copy(grain = false).develop(base, false, neutralPlatform.noise)
        assertEquals(0f, off.grain, 0f)
        assertEquals(0f, off.filmGrain, 0f)
    }

    @Test
    fun monoFxFollowsBwMode() {
        val base = DevelopParams()
        assertFalse(CameraSettings().develop(base, false, neutralPlatform.noise).monoFx)
        // B&W (also with Film on): the leaks and effects go grey with the picture.
        assertTrue(CameraSettings(mono = true).develop(base, false, neutralPlatform.noise).monoFx)
        assertTrue(CameraSettings(mono = true, film = true).develop(base, false, neutralPlatform.noise).monoFx)
    }

    @Test
    fun extremeHalationAppliesToDevelopAndDisablesInEasyAndStreet() {
        val base = DevelopParams()
        val off = CameraSettings()
        assertFalse(off.extremeHalation)
        assertFalse(off.develop(base, false, neutralPlatform.noise).extremeHalation)
        val on = CameraSettings(extremeHalation = true)
        assertTrue(on.develop(base, false, neutralPlatform.noise).extremeHalation)
        assertTrue(on.copy(mono = true).develop(base, false, neutralPlatform.noise).extremeHalation)
        assertTrue(on.copy(film = false).develop(base, false, neutralPlatform.noise).extremeHalation)
        assertFalse(on.copy(easy = true).effective.extremeHalation)
        assertFalse(on.effectiveFor(streetActive = true).extremeHalation)
        assertTrue(on.effectiveFor(streetActive = false).extremeHalation)
        assertFalse(on.resetToDefaults().extremeHalation)
    }

    @Test
    fun bwFilterDefaultsToNoneAndSeesColourOnlyWhenOff() {
        val noise = neutralPlatform.noise
        val base = DevelopParams(denoise = 10f)
        assertEquals(app.rawboy.color.BwFilter.NONE, CameraSettings().filter)
        assertEquals(app.rawboy.color.BwFilter.NONE, CameraSettings(easy = true, filter = app.rawboy.color.BwFilter.RED).effective.filter)
        assertEquals(app.rawboy.color.BwFilter.NONE, CameraSettings(filter = app.rawboy.color.BwFilter.RED).effectiveFor(streetActive = true).filter)

        // Filter None: stock sees colour (saturation not forced to -100), colour denoise gets LUT floor, monoFx greys result.
        val none = CameraSettings(mono = true, filter = app.rawboy.color.BwFilter.NONE).develop(base, false, noise)
        assertEquals(app.rawboy.color.BwFilter.NONE, none.bwFilter)
        assertTrue(none.monoFx)
        assertTrue(none.saturation > -100f)
        assertEquals(noise.lutColorFloor, none.colorDenoise!!, 0f)

        // With a filter: grey before the stock (saturation -100), no LUT colour denoise override.
        val yellow = CameraSettings(mono = true, filter = app.rawboy.color.BwFilter.YELLOW).develop(base, false, noise)
        assertEquals(app.rawboy.color.BwFilter.YELLOW, yellow.bwFilter)
        assertTrue(yellow.monoFx)
        assertEquals(-100f, yellow.saturation, 0f)
        assertEquals(null, yellow.colorDenoise)
    }

    @Test
    fun softBwStocksUseFinerGrainSizeScale() {
        val normal = CameraViewModel.GRAIN_SIZE_SCALE
        val soft = normal * 0.7f
        assertEquals(soft, CameraViewModel.grainSizeScale(CameraSettings(mono = true, monoLookId = Looks.TRIX_SOFT.id)), 1e-6f)
        assertEquals(soft, CameraViewModel.grainSizeScale(CameraSettings(mono = true, monoLookId = Looks.DOUBLE_X_SOFT.id)), 1e-6f)
        assertEquals(normal, CameraViewModel.grainSizeScale(CameraSettings(mono = true, monoLookId = Looks.TRIX_400.id)), 1e-6f)
        assertEquals(normal, CameraViewModel.grainSizeScale(CameraSettings(mono = false, monoLookId = Looks.TRIX_SOFT.id)), 1e-6f)
    }

    @Test
    fun resetToDefaultsKeepsCalibration() {
        val scales = mapOf("W" to 0.42f, "FW" to 0.6f)
        val guides = mapOf("W" to 12.5f)
        val modified = CameraSettings(
            jpegQuality = 80,
            strength = 50f,
            exposureEv = -1f / 3f,
            warmth = -15f,
            mono = true,
            film = false,
            keepDng = true,
            smallExport = false,
            rememberLast = true,
            showGrid = true,
            showLevel = true,
            showHistogram = true,
            videoQuality = VideoQuality.HIGH,
            grain = false,
            scanQr = false,
            photoFrame = PhotoFrame.PENTAX_645,
            front = true,
            lens = "T",
            previewScales = scales,
            flashGuides = guides,
        )
        val reset = modified.resetToDefaults()
        assertEquals(CameraSettings(previewScales = scales, flashGuides = guides), reset)
        assertEquals(scales, reset.previewScales)
        assertEquals(guides, reset.flashGuides)
    }

    @Test
    fun rawCaptureModeDefaultsAndHelpers() {
        // Default (RAW off): saves JPEG only, no DNG preview, not Pure RAW.
        val jpegOnly = CameraSettings()
        assertFalse(jpegOnly.keepDng)
        assertFalse(jpegOnly.rawWithJpeg)
        assertEquals(RawPreview.P3000, jpegOnly.rawPreview)
        assertEquals(85, CameraSettings.RAW_PREVIEW_QUALITY)
        assertEquals(3000, RawPreview.P3000.maxLongSide)
        assertEquals(4000, RawPreview.MP12.maxLongSide)
        assertEquals(null, RawPreview.NONE.maxLongSide)
        assertTrue(jpegOnly.saveJpeg)
        assertFalse(jpegOnly.embedDngPreview)
        assertFalse(jpegOnly.pureRaw)

        // RAW on (default): RAW only with 3000 px embedded preview.
        val rawDefault = jpegOnly.copy(keepDng = true)
        assertFalse(rawDefault.saveJpeg)
        assertTrue(rawDefault.embedDngPreview)
        assertFalse(rawDefault.pureRaw)

        // RAW + JPEG with 12 MP embedded preview.
        val rawAndJpeg = rawDefault.copy(rawWithJpeg = true, rawPreview = RawPreview.MP12)
        assertTrue(rawAndJpeg.saveJpeg)
        assertTrue(rawAndJpeg.embedDngPreview)
        assertFalse(rawAndJpeg.pureRaw)

        // Pure RAW: RAW only, no embedded preview -> skips develop.
        val pureRaw = rawDefault.copy(rawPreview = RawPreview.NONE)
        assertFalse(pureRaw.saveJpeg)
        assertFalse(pureRaw.embedDngPreview)
        assertTrue(pureRaw.pureRaw)

        // RAW + JPEG with embedded preview off: still saves JPEG, so not Pure RAW.
        val rawAndJpegNoPreview = rawAndJpeg.copy(rawPreview = RawPreview.NONE)
        assertTrue(rawAndJpegNoPreview.saveJpeg)
        assertFalse(rawAndJpegNoPreview.embedDngPreview)
        assertFalse(rawAndJpegNoPreview.pureRaw)

        // Easy mode preserves RAW sub-options.
        val easyPure = pureRaw.copy(easy = true).effective
        assertTrue(easyPure.keepDng)
        assertFalse(easyPure.rawWithJpeg)
        assertEquals(RawPreview.NONE, easyPure.rawPreview)
        assertTrue(easyPure.pureRaw)
    }

    @Test
    fun automaticCalibrationKeepsItsStorageKeys() {
        // The owner's learned calibration lives under these keys; a debug build's chosen profile learns beside them.
        assertEquals("previewScales3", CameraSettingsStore.scalesKey(""))
        assertEquals("flashGuides", CameraSettingsStore.flashGuidesKey(""))
        assertEquals("previewScales3@neutral+tensor", CameraSettingsStore.scalesKey("neutral+tensor"))
        assertEquals("flashGuides@neutral", CameraSettingsStore.flashGuidesKey("neutral"))
        assertEquals("previewScales3", CameraSettingsStore.scalesKey("", PreviewLevel.BOOSTED))
    }

    @Test
    fun eachPreviewLevelLearnsItsOwnScales() {
        // A scale learned under one level means something else under another (OnePlus: ~0.4 boosted, ~1.0 white balanced).
        assertEquals("previewScalesWb", CameraSettingsStore.scalesKey("", PreviewLevel.STILL_WHITE_BALANCED))
        assertEquals("previewScalesWb@neutral+tensor", CameraSettingsStore.scalesKey("neutral+tensor", PreviewLevel.STILL_WHITE_BALANCED))
        assertEquals(PreviewLevel.entries.size, PreviewLevel.entries.map { it.scalesKey }.toSet().size)
    }

    @Test
    fun descriptionNoteIncludesModeAndLut() {
        assertEquals("cameraMode=film lut=${Edition.defaultFilmLookId}", CameraSettings().descriptionNote())
        // Film mode only knows film stocks (plus Natural): a colour-only look id falls back to the default stock.
        val stock = Edition.filmLooks.last().id
        assertEquals("cameraMode=film lut=$stock", CameraSettings(film = true, filmLookId = stock).descriptionNote())
        assertEquals(
            "cameraMode=film lut=${Looks.NATURAL.id}",
            CameraSettings(film = true, filmLookId = Looks.NATURAL.id).descriptionNote(),
        )
        assertEquals(
            "cameraMode=film lut=${Edition.defaultFilmLookId}",
            CameraSettings(film = true, filmLookId = Looks.MOVIE_GREEN.id).descriptionNote(),
        )
        assertEquals(
            "cameraMode=look lut=${Looks.EKTAR_100.id}",
            CameraSettings(film = false, lookId = Looks.EKTAR_100.id).descriptionNote(),
        )
        assertEquals(
            "cameraMode=look lut=${Looks.NATURAL.id}",
            CameraSettings(film = false, lookId = Looks.NATURAL.id).descriptionNote(),
        )
        assertEquals(
            "cameraMode=bw lut=${Edition.defaultMonoLookId}",
            CameraSettings(mono = true, film = true).descriptionNote(),
        )
    }

    @Test
    fun videoQualityDefaultsAndBitrates() {
        assertEquals(VideoQuality.OPTIMAL, CameraSettings().videoQuality)
        assertEquals(listOf(VideoQuality.LOW, VideoQuality.OPTIMAL, VideoQuality.HIGH), VideoQuality.entries)
        assertEquals(listOf("Low", "Optimal", "High"), VideoQuality.entries.map { it.label })
        assertTrue(VideoQuality.LOW.bitrate(false) < VideoQuality.OPTIMAL.bitrate(false))
        assertTrue(VideoQuality.OPTIMAL.bitrate(false) < VideoQuality.HIGH.bitrate(false))
        assertTrue(VideoQuality.LOW.bitrate(true) < VideoQuality.OPTIMAL.bitrate(true))
        assertTrue(VideoQuality.OPTIMAL.bitrate(true) < VideoQuality.HIGH.bitrate(true))
        for (q in VideoQuality.entries) {
            assertTrue(q.bitrate(true) > q.bitrate(false))
        }
    }

    @Test
    fun randomLightLeakRateDefaultsAndExactCountsPerFivePhotoSequence() {
        assertEquals(CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE, CameraSettings().randomLightLeakRate)
        assertEquals(listOf(1, 2, 3, 4, 5), CameraSettings.LIGHT_LEAK_RATES)

        val rng = kotlin.random.Random(42)
        for (rate in CameraSettings.LIGHT_LEAK_RATES) {
            var state: String? = null
            repeat(20) {
                var leaks = 0
                repeat(CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE) {
                    val (leak, next) = LightLeakSequence.next(state, rate, random = rng)
                    if (leak) leaks++
                    state = next
                }
                assertEquals("rate $rate should produce exactly $rate leaks per 5 shots", rate, leaks)
                assertEquals("", state)
            }
        }
    }

    @Test
    fun randomLightLeakOneOfFiveHitsAllPositionsUnpredictably() {
        val rng = kotlin.random.Random(12345)
        var state: String? = null
        val positions = mutableSetOf<Int>()
        repeat(50) {
            var hitIndex = -1
            repeat(CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE) { idx ->
                val (leak, next) = LightLeakSequence.next(state, rate = 1, random = rng)
                if (leak) hitIndex = idx
                state = next
            }
            assertTrue(hitIndex in 0 until CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE)
            positions += hitIndex
        }
        assertEquals(setOf(0, 1, 2, 3, 4), positions)
    }

    @Test
    fun randomLightLeakSequenceResetsOnRateChangeOrCorruptState() {
        val rng = kotlin.random.Random(7)
        val (_, midState) = LightLeakSequence.next(null, rate = 1, random = rng)
        assertTrue(midState.startsWith("1:"))

        // Switching rate mid-sequence deals a fresh 5-shot sequence for the new rate.
        var state: String? = midState
        var leaks = 0
        repeat(CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE) {
            val (leak, next) = LightLeakSequence.next(state, rate = 3, random = rng)
            if (leak) leaks++
            state = next
        }
        assertEquals(3, leaks)

        // Malformed states fall back cleanly without crashing.
        for (bad in listOf("", "bad", "2:", ":0101", "2:abc", "2:010101")) {
            val (_, next) = LightLeakSequence.next(bad, rate = 2, random = rng)
            assertTrue(next.startsWith("2:"))
        }
    }

    @Test
    fun powerLaunchCameraDefaultsToBackWideAndRoundTrips() {
        val defaults = CameraSettings()
        assertEquals(PowerLaunchCamera.Lens(front = false, lens = "W"), defaults.powerLaunchCamera)
        assertEquals(PowerLaunchCamera.DEFAULT, defaults.powerLaunchCamera)

        val cases = listOf(
            PowerLaunchCamera.Last to "LAST",
            PowerLaunchCamera.Lens(front = false, lens = "UW") to "B:UW",
            PowerLaunchCamera.Lens(front = false, lens = "W") to "B:W",
            PowerLaunchCamera.Lens(front = false, lens = "T2") to "B:T2",
            PowerLaunchCamera.Lens(front = true, lens = "W") to "F:W",
        )
        for ((value, encoded) in cases) {
            assertEquals(encoded, value.serialize())
            assertEquals(value, PowerLaunchCamera.parse(encoded))
        }

        // Null, empty, or malformed values fall back safely to back W.
        for (bad in listOf(null, "", "W", "X:W", "B:", "F:", "B")) {
            assertEquals(PowerLaunchCamera.DEFAULT, PowerLaunchCamera.parse(bad))
        }

        // Resolution picks last camera for Last and the configured camera for Lens.
        assertEquals(true to "W", PowerLaunchCamera.resolve(PowerLaunchCamera.Last, lastFront = true, lastLens = "W"))
        assertEquals(false to "T", PowerLaunchCamera.resolve(PowerLaunchCamera.Last, lastFront = false, lastLens = "T"))
        assertEquals(false to "W", PowerLaunchCamera.resolve(PowerLaunchCamera.DEFAULT, lastFront = true, lastLens = "W"))
        assertEquals(false to "UW", PowerLaunchCamera.resolve(PowerLaunchCamera.Lens(false, "UW"), lastFront = false, lastLens = "T"))

        // Option list lists back lenses widest-first, then front lenses, and keeps the selected lens visible before discovery.
        assertEquals(
            listOf(
                PowerLaunchCamera.Lens(false, "UW"),
                PowerLaunchCamera.Lens(false, "W"),
                PowerLaunchCamera.Lens(false, "T"),
                PowerLaunchCamera.Lens(true, "W"),
            ),
            PowerLaunchCamera.optionsFor(listOf("UW", "W", "T"), listOf("W"), PowerLaunchCamera.DEFAULT),
        )
        assertEquals(
            listOf(PowerLaunchCamera.Lens(false, "W"), PowerLaunchCamera.Lens(false, "T")),
            PowerLaunchCamera.optionsFor(emptyList(), emptyList(), PowerLaunchCamera.Lens(false, "T")),
        )

        // Resetting settings returns powerLaunchCamera to back W.
        assertEquals(
            PowerLaunchCamera.DEFAULT,
            defaults.copy(powerLaunchCamera = PowerLaunchCamera.Last).resetToDefaults().powerLaunchCamera,
        )
        assertEquals(
            PowerLaunchCamera.DEFAULT,
            defaults.copy(powerLaunchCamera = PowerLaunchCamera.Lens(true, "W")).resetToDefaults().powerLaunchCamera,
        )
    }

    @Test
    fun exposureSnapsToThirdsWithinThreeStops() {
        assertEquals(0f, CameraSettings.snapExposure(0.1f))
        assertEquals(1f / 3f, CameraSettings.snapExposure(0.3f), 1e-6f)
        assertEquals(-2f / 3f, CameraSettings.snapExposure(-0.7f), 1e-6f)
        assertEquals(3f, CameraSettings.snapExposure(5f))
        assertEquals(-3f, CameraSettings.snapExposure(-4f))
        assertEquals(0f, CameraSettings.snapExposure(Float.NaN))
    }

    @Test
    fun exposureDevelopsAsTheLookBrightness() {
        // +1 EV of Exposure is the look's Brightness of +1 EV (100 = LookApplier.BRIGHTNESS_EV).
        val base = app.rawboy.develop.DevelopParams()
        val noise = app.rawboy.camera.platform.generic.neutralPlatform.noise
        val zero = CameraSettings(film = false).develop(base, false, noise)
        val up = CameraSettings(film = false, exposureEv = 1f).develop(base, false, noise)
        assertEquals(zero.exposure + 1f, up.exposure, 1e-4f)
    }

    @Test
    fun videoSettingsDefaultsAndBitrates() {
        val d = CameraSettings()
        assertEquals(VideoStabilizationMode.STANDARD, d.videoStabilizationMode)
        assertEquals(VideoFps.FPS_30, d.videoFps)
        assertTrue(d.videoTenBit)
        assertFalse(d.videoHorizonLock)
        assertFalse(d.videoMotionData)
        assertEquals(StabilizedFiles.BOTH, d.videoSavedFiles)
        assertTrue(d.copy(videoStabilizationMode = VideoStabilizationMode.ENHANCED).videoMotionData)
        // 1080p bitrates match iOS #559 parity.
        assertEquals(12_000_000, VideoQuality.LOW.bitrate(flat = false))
        assertEquals(22_000_000, VideoQuality.OPTIMAL.bitrate(flat = false))
        assertEquals(35_000_000, VideoQuality.HIGH.bitrate(flat = false))
        assertEquals(18_000_000, VideoQuality.LOW.bitrate(flat = true))
        assertEquals(34_000_000, VideoQuality.OPTIMAL.bitrate(flat = true))
        assertEquals(50_000_000, VideoQuality.HIGH.bitrate(flat = true))
        val changed = d.copy(
            videoStabilizationMode = VideoStabilizationMode.OFF,
            videoFps = VideoFps.FPS_24,
            videoTenBit = false,
            videoHorizonLock = true,
            videoSavedFiles = StabilizedFiles.STABILIZED_ONLY,
        )
        assertEquals(d, changed.resetToDefaults())
    }

    @Test
    fun burstFrameCountDefaultsToEightAndAppliesWhenMerging() {
        val d = CameraSettings()
        assertEquals(listOf(4, 8), CameraSettings.BURST_FRAME_COUNTS)
        assertEquals(8, d.burstFrameCount)
        assertEquals(1, d.copy(burstMode = BurstMode.OFF, burstFrameCount = 4).burstFrames(lowLight = true))
        assertEquals(1, d.copy(burstMode = BurstMode.AUTO, burstFrameCount = 4).burstFrames(lowLight = false))
        assertEquals(4, d.copy(burstMode = BurstMode.AUTO, burstFrameCount = 4).burstFrames(lowLight = true))
        assertEquals(4, d.copy(burstMode = BurstMode.ON, burstFrameCount = 4).burstFrames(lowLight = false))
        assertEquals(8, d.copy(burstMode = BurstMode.ON, burstFrameCount = 8).burstFrames(lowLight = false))
        assertEquals(8, d.copy(burstFrameCount = 4).resetToDefaults().burstFrameCount)
    }

    @Test
    fun burstFramesSelectsOneFourOrEightByLightLevel() {
        val auto8 = CameraSettings(burstMode = BurstMode.AUTO, burstFrameCount = 8)
        assertEquals(1, auto8.burstFrames(LowLight.Level.NONE))
        assertEquals(4, auto8.burstFrames(LowLight.Level.MODERATE))
        assertEquals(8, auto8.burstFrames(LowLight.Level.DEEP))

        val auto4 = CameraSettings(burstMode = BurstMode.AUTO, burstFrameCount = 4)
        assertEquals(1, auto4.burstFrames(LowLight.Level.NONE))
        assertEquals(4, auto4.burstFrames(LowLight.Level.MODERATE))
        assertEquals(4, auto4.burstFrames(LowLight.Level.DEEP))

        val on8 = CameraSettings(burstMode = BurstMode.ON, burstFrameCount = 8)
        assertEquals(8, on8.burstFrames(LowLight.Level.NONE))
        assertEquals(8, on8.burstFrames(LowLight.Level.MODERATE))
        assertEquals(8, on8.burstFrames(LowLight.Level.DEEP))

        val off = CameraSettings(burstMode = BurstMode.OFF, burstFrameCount = 8)
        assertEquals(1, off.burstFrames(LowLight.Level.DEEP))
    }

    @Test
    fun portraitSwitchesDepthSaveAndPortraitTogether() {
        val base = CameraSettings(depthSource = DepthSource.DUAL_PIXEL)
        assertFalse(base.portraitActive)
        // One of the two alone is not portrait blur; the switch sets both either way and leaves the depth source.
        for (from in listOf(base, base.copy(saveDepth = true), base.copy(depthPortrait = true))) {
            assertFalse(from.portraitActive)
            val on = from.withPortrait(true)
            assertTrue(on.saveDepth && on.depthPortrait && on.portraitActive)
            val off = on.withPortrait(false)
            assertFalse(off.saveDepth || off.depthPortrait || off.portraitActive)
            assertEquals(DepthSource.DUAL_PIXEL, off.depthSource)
        }
    }

    /** The viewfinder from RAW takes out colour noise as Optimal video does, by what the look's photo would get. */
    @Test
    fun rawViewfinderColourDenoiseFollowsTheLook() {
        assertEquals(1.4f, CameraViewModel.rawViewfinderChroma(DevelopParams(colorDenoise = 70f)), 1e-4f)
        assertEquals(0.4f, CameraViewModel.rawViewfinderChroma(DevelopParams(denoise = 20f)), 1e-4f)
        assertEquals(0f, CameraViewModel.rawViewfinderChroma(DevelopParams()), 1e-4f)
    }
}
