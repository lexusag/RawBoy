package app.rawboy.video

import app.rawboy.video.diagnostics.AudioMotionProbeResult
import app.rawboy.video.diagnostics.AudioSourceProbe
import app.rawboy.video.diagnostics.CameraTopologyEntry
import app.rawboy.video.diagnostics.CodecInventoryEntry
import app.rawboy.video.diagnostics.DeviceIdentity
import app.rawboy.video.diagnostics.EncoderSmokeResult
import app.rawboy.video.diagnostics.FrameTimingStats
import app.rawboy.video.diagnostics.GlCodecProbeResult
import app.rawboy.video.diagnostics.LiveLensProbeResult
import app.rawboy.video.diagnostics.OnboardingReport
import app.rawboy.video.diagnostics.OnboardingReportData
import app.rawboy.video.diagnostics.RawSizeTiming
import app.rawboy.video.diagnostics.StorageProbeResult
import app.rawboy.video.diagnostics.VerdictStatus
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OnboardingReportTest {

    private fun sampleIdentity() = DeviceIdentity(
        appVersion = "1.24.0 (240)",
        packageName = "app.rawboy.video",
        date = "2026-12-13",
        manufacturer = "Google",
        brand = "google",
        model = "Pixel 9 Pro",
        device = "caiman",
        board = "caiman",
        hardware = "caiman",
        display = "BP1A.250305.019",
        sdkInt = 36,
        socManufacturer = "Google",
        socModel = "Tensor G4",
        totalRamMb = 16384L,
        lowRamDevice = false,
        cpuCores = 8,
        thermalHeadroomSupported = true,
        batteryTempC = 32.5f,
    )

    @Test
    fun zipFileNameSanitizesModelAndDate() {
        assertEquals(
            "rawboy-video-onboard-pixel-9-pro-2026-12-13.zip",
            OnboardingReport.zipFileName("Pixel 9 Pro", "2026-12-13"),
        )
        assertEquals(
            "rawboy-video-onboard-sm-f966b-ds-2026-12-13.zip",
            OnboardingReport.zipFileName("SM-F966B/DS", "2026-12-13"),
        )
    }

    @Test
    fun computePixelStatsDetectsBlackFrameAndLitFrame() {
        val w = 32
        val h = 32
        val blackBuf = ShortArray(w * h) { 64 }
        val blackStats = OnboardingReport.computePixelStats(
            samples = blackBuf,
            width = w,
            height = h,
            rowStrideShorts = w,
            blackLevels = floatArrayOf(64f, 64f, 64f, 64f),
            stepPairs = 1,
        )
        assertTrue(blackStats.looksBlackFrame)
        assertEquals(256, blackStats.sampleCountPerChannel)
        for (c in 0 until 4) {
            assertEquals(64, blackStats.p50Dn[c])
            assertEquals(1.0, blackStats.clippedAtBlackFraction[c], 1e-6)
        }

        val litBuf = ShortArray(w * h) { idx ->
            val x = idx % w
            val y = idx / w
            when ((y and 1) * 2 + (x and 1)) {
                0 -> 300
                1 -> 450
                2 -> 460
                else -> 280
            }.toShort()
        }
        val litStats = OnboardingReport.computePixelStats(
            samples = litBuf,
            width = w,
            height = h,
            rowStrideShorts = w,
            blackLevels = floatArrayOf(64f, 64f, 64f, 64f),
            stepPairs = 1,
        )
        assertFalse(litStats.looksBlackFrame)
        assertEquals(300, litStats.p50Dn[0])
        assertEquals(450, litStats.p50Dn[1])
        assertEquals(460, litStats.p50Dn[2])
        assertEquals(280, litStats.p50Dn[3])
        assertEquals(0.0, litStats.clippedAtBlackFraction[0], 1e-6)
    }

    @Test
    fun computeFrameTimingMeasuresSteady24pAndDetectsDrops() {
        val step = 41_666_667L
        val steady = List(25) { i -> 1_000_000_000L + i * step }
        val tSteady = OnboardingReport.computeFrameTiming(steady, 24)
        assertEquals(24.0, tSteady.measuredFps, 0.05)
        assertEquals(0, tSteady.droppedSlots)
        assertEquals(41.67, tSteady.medianDeltaMs, 0.05)

        // Drop 2 consecutive frames in the middle
        val withDrop = steady.filterIndexed { idx, _ -> idx != 10 && idx != 11 }
        val tDrop = OnboardingReport.computeFrameTiming(withDrop, 24)
        assertEquals(2, tDrop.droppedSlots)
    }

    @Test
    fun classifyBoostBehaviorSeparatesDigitalVsRawGain() {
        assertEquals(
            "BOOST_STAYS_DIGITAL",
            OnboardingReport.classifyBoostBehavior(baseBoost = 100, plusEvBoost = 200, baseExpIso = 10.0, plusEvExpIso = 10.2),
        )
        assertEquals(
            "AE_GAIN_IN_RAW",
            OnboardingReport.classifyBoostBehavior(baseBoost = 200, plusEvBoost = 200, baseExpIso = 10.0, plusEvExpIso = 20.0),
        )
        // Daylight: no boost at either step, AE adds the stop as shutter and ISO on any phone (the Pixel 9 Pro's probe).
        assertEquals(
            "NO_BOOST_IN_THIS_LIGHT",
            OnboardingReport.classifyBoostBehavior(baseBoost = 100, plusEvBoost = 100, baseExpIso = 10.0, plusEvExpIso = 20.0),
        )
        assertEquals(
            "MIXED_RAW_AND_BOOST",
            OnboardingReport.classifyBoostBehavior(baseBoost = 100, plusEvBoost = 150, baseExpIso = 10.0, plusEvExpIso = 15.0),
        )
    }

    @Test
    fun evaluateVerdictsFlagsOnePlusStylePreviewRequirement() {
        val data = OnboardingReportData(
            identity = sampleIdentity().copy(manufacturer = "OnePlus", model = "CPH2447", socManufacturer = "QTI", socModel = "SM8550"),
            topology = listOf(
                CameraTopologyEntry(
                    id = "2",
                    facing = "BACK",
                    hardwareLevel = "FULL",
                    isLogical = false,
                    lensLabel = "W",
                    rawSensorSizes = listOf(RawSizeTiming(4096, 3072, 33_333_333L, 0L)),
                    timestampSource = "REALTIME",
                ),
            ),
            liveLenses = listOf(
                LiveLensProbeResult(
                    label = "W",
                    cameraId = "2",
                    physicalId = null,
                    rawOnlySupported = true,
                    rawOnlyOk = true,
                    rawOnlyFrames = 16,
                    rawOnlyNeutralValid = false,
                    rawOnlyShadingPresent = false,
                    rawOnlyBlackFrame = true,
                    rawPlusPreviewOk = true,
                    rawPlusPreviewFrames = 24,
                    rawPlusPreviewNeutralValid = true,
                    rawPlusPreviewShadingPresent = true,
                    rawPlusPreviewBlackFrame = false,
                    timing24p = FrameTimingStats(24, 24, 24.0, 41.67, 42.1, 0),
                    fractionalBlackMaxDiff = 0.45f,
                ),
            ),
            glCodec = GlCodecProbeResult(
                glVendor = "Qualcomm",
                glRenderer = "Adreno 740",
                glVersion = "OpenGL ES 3.2",
                supportsContextPriority = true,
                supportsAndroidRecordable = true,
                supportsRgba16fRender = true,
                hasRecordable10BitConfig = true,
                supportsExtYuvTarget = true,
                maxTextureSize = 16384,
                encoders = listOf(
                    CodecInventoryEntry("c2.qti.hevc.encoder", "video/hevc", true, true, maxWidth = 7680, maxHeight = 4320, maxFps4k = 60.0, maxBitrateBps = 200_000_000),
                ),
                smokeTests = listOf(
                    EncoderSmokeResult("HEVC 10-bit", "video/hevc", true, 1920, 1080, "OWN_CONTEXT_10BIT", ok = true, timeToFirstFrameMs = 48, encodedFrames = 8, codecName = "c2.qti.hevc.encoder"),
                ),
            ),
            audioMotion = AudioMotionProbeResult(
                audioPermissionGranted = true,
                audioSources = listOf(AudioSourceProbe("UNPROCESSED", opened = true, channels = 2, sampleRateHz = 48000, boottimeTimestampOk = true, offsetToWallBoottimeUs = -1200L)),
                gyroPresent = true,
                gyroMeasuredHz = 400.0,
                gyroClockDomain = "BOOTTIME",
                accelPresent = true,
                accelMeasuredHz = 400.0,
                oisSamplesOnAnyLens = false,
            ),
            storage = StorageProbeResult(
                internalInitialMBps = 420.0,
                internalTailMBps = 295.0,
                internalFsType = "F2FS",
                fuseMBps = 130.0,
            ),
        )

        val verdicts = OnboardingReport.evaluateVerdicts(data)
        val rawSession = verdicts.first { it.area == "RAW Session" }
        assertEquals(VerdictStatus.WARN, rawSession.status)
        assertTrue(rawSession.summary.contains("Needs ISP preview stream"))

        val blackVerdict = verdicts.first { it.area == "Sensor Black" }
        assertEquals(VerdictStatus.WARN, blackVerdict.status)

        val hwVerdict = verdicts.first { it.area == "HW Encoder" }
        assertEquals(VerdictStatus.PASS, hwVerdict.status)

        val storageVerdict = verdicts.first { it.area == "Storage (/data)" }
        assertEquals(VerdictStatus.PASS, storageVerdict.status)

        // Deterministic text and valid JSON round-trip
        val text = OnboardingReport.renderText(data)
        assertTrue(text.contains("format: 1"))
        assertTrue(text.contains("soc_model: SM8550"))
        assertTrue(text.contains("lens.W.raw_only: supported=true,ok=true"))
        assertTrue(text.contains("internal.tail_mbps: 295.0"))

        val json = JSONObject(OnboardingReport.renderJson(data))
        assertEquals(1, json.getInt("formatVersion"))
        assertEquals("CPH2447", json.getJSONObject("identity").getString("model"))
        assertEquals(1, json.getJSONArray("liveLenses").length())
        assertTrue(json.getJSONArray("verdicts").length() >= 4)
    }

    private fun lensOnly(vararg lenses: LiveLensProbeResult) = OnboardingReportData(
        identity = sampleIdentity(),
        topology = emptyList(),
        liveLenses = lenses.toList(),
    )

    @Test
    fun rawSessionWithoutAnyNeutralIsNotHealthy() {
        val lens = LiveLensProbeResult(
            label = "W",
            cameraId = "0",
            physicalId = null,
            rawOnlyOk = true,
            rawOnlyFrames = 16,
            rawOnlyNeutralValid = false,
            rawPlusPreviewOk = true,
            rawPlusPreviewFrames = 24,
            rawPlusPreviewNeutralValid = false,
        )
        val rawSession = OnboardingReport.evaluateVerdicts(lensOnly(lens)).first { it.area == "RAW Session" }
        assertEquals(VerdictStatus.WARN, rawSession.status)
        assertTrue(rawSession.summary.contains("No as-shot neutral"))

        val healthy = lens.copy(rawOnlyNeutralValid = true)
        val ok = OnboardingReport.evaluateVerdicts(lensOnly(healthy)).first { it.area == "RAW Session" }
        assertEquals(VerdictStatus.PASS, ok.status)
    }

    @Test
    fun cadenceVerdictCountsManual24pToo() {
        val lens = LiveLensProbeResult(
            label = "W",
            cameraId = "0",
            physicalId = null,
            rawOnlyOk = true,
            rawOnlyNeutralValid = true,
            timing24p = FrameTimingStats(24, 24, 24.0, 41.67, 42.1, 0),
            timingManual24p = FrameTimingStats(24, 24, 20.5, 41.67, 83.4, 4),
        )
        val cadence = OnboardingReport.evaluateVerdicts(lensOnly(lens)).first { it.area == "24p Cadence" }
        assertEquals(VerdictStatus.WARN, cadence.status)
        assertTrue(cadence.summary.contains("manual"))

        val steady = lens.copy(timingManual24p = FrameTimingStats(24, 30, 23.98, 41.7, 42.0, 0))
        val ok = OnboardingReport.evaluateVerdicts(lensOnly(steady)).first { it.area == "24p Cadence" }
        assertEquals(VerdictStatus.PASS, ok.status)

        val json = JSONObject(OnboardingReport.renderJson(lensOnly(lens)))
        val l0 = json.getJSONArray("liveLenses").getJSONObject(0)
        assertEquals(4, l0.getJSONObject("timingManual24p").getInt("droppedSlots"))
        assertTrue(OnboardingReport.renderText(lensOnly(lens)).contains("lens.W.timing_manual_24p:"))
    }
}
