package app.rawboy.camera.capture

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoCaptureEngineTest {
    private val gb = 1024L * 1024 * 1024
    private val pixelW = RawVideoFacts(raw = true, hiRes = false, fps30 = true, fps24 = true, hardwareEncoder = true, totalMemoryBytes = 15 * gb)

    private fun choose(facts: RawVideoFacts, failure: RawVideoFailure? = null, override: VideoCaptureEngine? = null) =
        VideoCaptureEngines.choose(facts, failure, override)

    @Test
    fun rawWhereTheLensStreamsItFastEnough() {
        assertEquals(VideoEngineChoice(VideoCaptureEngine.RAW), choose(pixelW))
        assertTrue(choose(pixelW.copy(fps30 = false)).raw) // 24 fps alone is enough
        assertTrue(choose(pixelW.copy(fps24 = false)).raw)
    }

    @Test
    fun ispForLensesWithoutAUsableRawStream() {
        assertEquals(IspReason.NO_RAW, choose(pixelW.copy(raw = false)).reason)
        assertEquals(IspReason.MAX_RES_ONLY, choose(pixelW.copy(hiRes = true)).reason)
        assertEquals(IspReason.NO_RAW_FPS, choose(pixelW.copy(fps30 = false, fps24 = false)).reason)
    }

    @Test
    fun ispWithoutAnEncoderOrMemory() {
        assertEquals(IspReason.NO_ENCODER, choose(pixelW.copy(hardwareEncoder = false)).reason)
        assertEquals(IspReason.LOW_MEMORY, choose(pixelW.copy(totalMemoryBytes = 3 * gb)).reason)
        // A 4 GB phone reports ~3.7 GB: still RAW. Unknown memory (0) doesn't block it.
        assertTrue(choose(pixelW.copy(totalMemoryBytes = 3_700L * 1024 * 1024)).raw)
        assertTrue(choose(pixelW.copy(totalMemoryBytes = 0)).raw)
    }

    @Test
    fun untestedPhonesRecordFromTheIspUnlessAllowed() {
        assertEquals(IspReason.UNTESTED_PHONE, choose(pixelW.copy(allowed = false)).reason)
        // The debug override still forces RAW, and a lens without a usable RAW stream keeps its own reason.
        assertTrue(choose(pixelW.copy(allowed = false), override = VideoCaptureEngine.RAW).raw)
        assertEquals(IspReason.NO_RAW, choose(pixelW.copy(raw = false, allowed = false)).reason)
    }

    @Test
    fun aRememberedFailureSendsTheLensToTheIsp() {
        for (f in RawVideoFailure.entries) assertEquals(IspReason.FELL_BACK, choose(pixelW, f).reason)
    }

    @Test
    fun theDebugOverrideWinsWhereTheLensAllowsIt() {
        assertEquals(IspReason.DEBUG, choose(pixelW, override = VideoCaptureEngine.ISP).reason)
        assertTrue(choose(pixelW.copy(totalMemoryBytes = gb), RawVideoFailure.NO_FRAMES, VideoCaptureEngine.RAW).raw)
        assertTrue(choose(pixelW.copy(hardwareEncoder = false), override = VideoCaptureEngine.RAW).raw)
        // No RAW stream can't be overridden.
        assertEquals(IspReason.NO_RAW, choose(pixelW.copy(raw = false), override = VideoCaptureEngine.RAW).reason)
        assertEquals(IspReason.MAX_RES_ONLY, choose(pixelW.copy(hiRes = true), override = VideoCaptureEngine.RAW).reason)
    }

    @Test
    fun fallbacksAreKeptPerBuildAndLens() {
        val a = RawVideoFallbacks().with("build1", "back W", RawVideoFailure.NO_FRAMES)
        assertEquals(RawVideoFailure.NO_FRAMES, a.failureOf("build1", "back W"))
        assertNull(a.failureOf("build1", "back T"))
        assertNull(a.failureOf("build2", "back W")) // an update forgets them
        val b = a.with("build1", "front W", RawVideoFailure.DEAD_3A)
        assertEquals(2, b.lenses.size)
        val c = b.with("build2", "back T", RawVideoFailure.SESSION_FAILED)
        assertEquals(mapOf("back T" to RawVideoFailure.SESSION_FAILED), c.lenses)
        assertEquals(listOf("back W: no RAW frames", "front W: no auto white balance"), b.describe())
    }

    @Test
    fun fallbacksRoundTripThroughText() {
        val a = RawVideoFallbacks("k", mapOf("back W" to RawVideoFailure.RECORDER_FAILED, "front W" to RawVideoFailure.DEAD_3A))
        assertEquals(a, RawVideoFallbacks.decode("k", a.encode()))
        assertEquals(RawVideoFallbacks("k"), RawVideoFallbacks.decode("k", null))
        // Unknown failures (from a later version) and broken lines are dropped.
        assertEquals(RawVideoFallbacks("k", mapOf("back W" to RawVideoFailure.NO_FRAMES)), RawVideoFallbacks.decode("k", "back W=NO_FRAMES\nback T=LATER\njunk"))
    }

    @Test
    fun neutralWatchTripsAfterTheLimitInARow() {
        val w = NeutralWatch(limit = 3)
        val good = floatArrayOf(0.5f, 1f, 0.6f)
        assertFalse(w.frame(null))
        assertFalse(w.frame(floatArrayOf(Float.NaN, 1f, 1f)))
        assertFalse(w.frame(good)) // a usable white starts the count again
        assertFalse(w.frame(null))
        assertFalse(w.frame(floatArrayOf(0f, 0f, 0f)))
        assertTrue(w.frame(null))
        assertFalse(w.frame(null)) // only once
    }

    @Test
    fun usableNeutrals() {
        assertTrue(NeutralWatch.usable(floatArrayOf(0.5f, 1f, 0.6f)))
        assertFalse(NeutralWatch.usable(null))
        assertFalse(NeutralWatch.usable(floatArrayOf(1f, 1f)))
        assertFalse(NeutralWatch.usable(floatArrayOf(1f, Float.POSITIVE_INFINITY, 1f)))
        assertFalse(NeutralWatch.usable(floatArrayOf(1f, -0.1f, 1f)))
    }

    @Test
    fun smallPreviewKeepsTheRawsAspect() {
        val sizes = listOf(1920 to 1440, 1280 to 960, 1280 to 720, 640 to 480, 1024 to 768)
        assertEquals(1280 to 960, VideoCaptureEngines.smallPreviewSize(sizes, 4080, 3072)) // 1.328 vs 1.333
        assertEquals(1280 to 720, VideoCaptureEngines.smallPreviewSize(sizes, 3840, 2160))
        assertNull(VideoCaptureEngines.smallPreviewSize(sizes, 3440, 2448)) // 1.40: no such preview
        assertNull(VideoCaptureEngines.smallPreviewSize(emptyList(), 4000, 3000))
    }

    @Test
    fun framingFollowsMotionDataAnd4k() {
        assertEquals(app.rawboy.rawvideo.RawVideoFormat.Framing.HD_16_9, VideoCaptureEngines.framing(motionData = false, uhd = false))
        assertEquals(app.rawboy.rawvideo.RawVideoFormat.Framing.UHD_16_9, VideoCaptureEngines.framing(motionData = false, uhd = true))
        assertEquals(app.rawboy.rawvideo.RawVideoFormat.Framing.OPEN_GATE_4_3, VideoCaptureEngines.framing(motionData = true, uhd = true))
    }

    @Test
    fun rotationAsThePhotosOrientation() {
        // Back camera, sensor at 90: portrait 90, landscape (device 90) 180, other landscape (270) 0.
        assertEquals(90, VideoCaptureEngines.rotation(90, isFront = false, deviceDegrees = 0))
        assertEquals(180, VideoCaptureEngines.rotation(90, isFront = false, deviceDegrees = 90))
        assertEquals(0, VideoCaptureEngines.rotation(90, isFront = false, deviceDegrees = 270))
        // Selfie camera, sensor at 270: portrait 270, device 90 -> 180.
        assertEquals(270, VideoCaptureEngines.rotation(270, isFront = true, deviceDegrees = 0))
        assertEquals(180, VideoCaptureEngines.rotation(270, isFront = true, deviceDegrees = 90))
    }

    @Test
    fun theViewfinderStepsBackForTheRecorder() {
        assertEquals(0, VideoCaptureEngines.sheddingLevel(thermalStride = 1, queued = 0, droppedSinceLastTick = 0))
        assertEquals(1, VideoCaptureEngines.sheddingLevel(thermalStride = 1, queued = 2, droppedSinceLastTick = 0))
        assertEquals(2, VideoCaptureEngines.sheddingLevel(thermalStride = 1, queued = 0, droppedSinceLastTick = 1))
        assertEquals(1, VideoCaptureEngines.sheddingLevel(thermalStride = 2, queued = 0, droppedSinceLastTick = 0))
        assertEquals(2, VideoCaptureEngines.sheddingLevel(thermalStride = 3, queued = 1, droppedSinceLastTick = 0))
        assertEquals(0, VideoCaptureEngines.screenFps(0, 30))
        assertEquals(15, VideoCaptureEngines.screenFps(1, 30))
        assertEquals(12, VideoCaptureEngines.screenFps(1, 24)) // never under 12
        assertEquals(12, VideoCaptureEngines.screenFps(2, 30))
        assertEquals(0.75f, VideoCaptureEngines.screenScale(0), 0f)
        assertEquals(0.5f, VideoCaptureEngines.screenScale(1), 0f)
        assertEquals(0.5f, VideoCaptureEngines.screenScale(2), 0f)
    }

    @Test fun `a video shape cuts the take and turns with the phone`() {
        val square = app.rawboy.lens.FrameAspect.SQUARE
        val cinema = app.rawboy.lens.FrameAspect.CINEMA
        val crop = VideoCaptureEngines.crop(4080, 3072, motionData = false, uhd = false, shape = square)
        assertEquals(crop.width, crop.height)
        assertEquals(800 to 1920, VideoCaptureEngines.outputSize(false, false, cinema, 90))
        // Enhanced records the whole 4:3 frame whatever the shape.
        assertEquals(1440 to 1920, VideoCaptureEngines.outputSize(true, false, cinema, 90))
        assertEquals(
            app.rawboy.rawvideo.RawVideoFormat.CropRect(0, 0, 4080, 3072),
            VideoCaptureEngines.crop(4080, 3072, motionData = true, uhd = false, shape = square),
        )
    }
}
