package app.rawboy.video

import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class RbrawMathTest {
    @Test
    fun cropsPreserveEvenBayerOriginAndQuadWidth() {
        val sensors = listOf(4080 to 3072, 4000 to 3000, 4032 to 3024, 3440 to 2448)
        for ((w, h) in sensors) {
            for (preset in RbrawFormat.CropPreset.entries) {
                val crop = RbrawFormat.computeCrop(w, h, preset)
                assertEquals("x even for $preset on ${w}x$h", 0, crop.x % 2)
                assertEquals("y even for $preset on ${w}x$h", 0, crop.y % 2)
                assertEquals("width % 4 == 0 for $preset on ${w}x$h", 0, crop.width % 4)
                assertEquals("height even for $preset on ${w}x$h", 0, crop.height % 2)
                assertTrue("crop fits X", crop.x + crop.width <= w)
                assertTrue("crop fits Y", crop.y + crop.height <= h)
            }
        }
    }

    @Test
    fun pixel9Pro4kCropIsExactUhd() {
        val crop = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.UHD_4K_16_9)
        assertEquals(3840, crop.width)
        assertEquals(2160, crop.height)
        assertEquals(120, crop.x)
        assertEquals(456, crop.y)
        assertEquals(10_368_000L, crop.packed10FrameBytes)
        val mbpsPacked = RbrawFormat.estimatedMBps(crop, fps = 24, pixelFormat = RawVideoNative.PIXEL_PACKED10)
        assertTrue("4K 24fps PACKED10 should be ~237-248 MiB/s, got $mbpsPacked", mbpsPacked in 235.0..248.0)
        val mbpsLossless = RbrawFormat.estimatedMBps(crop, fps = 24, pixelFormat = RawVideoNative.PIXEL_LOSSLESS10)
        assertTrue("4K 24fps LOSSLESS10 should be ~125-140 MiB/s, got $mbpsLossless", mbpsLossless in 125.0..140.0)
    }

    @Test
    fun ringCapacityStaysBoundedWithinBudget() {
        val crop4k = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.UHD_4K_16_9)
        val capPacked = RbrawFormat.recommendedRingCapacity(crop4k, RawVideoNative.PIXEL_PACKED10)
        assertTrue("4K PACKED10 ring capacity should be 16..28, got $capPacked", capPacked in 16..28)
        assertTrue("PACKED10 ring RAM stays within budget", capPacked * crop4k.packed10FrameBytes <= RbrawFormat.MAX_RING_BYTES)

        val capLosslessDefault = RbrawFormat.recommendedRingCapacity(crop4k, RawVideoNative.PIXEL_LOSSLESS10)
        assertTrue("4K LOSSLESS10 default ring should be 32..46, got $capLosslessDefault", capLosslessDefault in 32..46)

        val highRamBudget = RbrawFormat.ringBudgetForTotalRam(16L * 1024L * 1024L * 1024L)
        assertEquals(RbrawFormat.HIGH_RAM_RING_BYTES, highRamBudget)
        val capLosslessHighRam = RbrawFormat.recommendedRingCapacity(crop4k, RawVideoNative.PIXEL_LOSSLESS10, highRamBudget)
        assertTrue("4K LOSSLESS10 16GB ring should be 54..64, got $capLosslessHighRam", capLosslessHighRam in 54..64)
    }

    @Test
    fun audioSyncOffsetComputesMidpointAndSamplesAccurately() {
        // Frame 0 starts at 10.000 s with 20 ms exposure -> midpoint = 10.010 s.
        // Audio started 15 ms earlier at 9.995 s -> offset = -15,000 us (-720 samples at 48 kHz).
        val offsetUs = RbrawFormat.computeAudioOffsetUs(
            audioStartBoottimeNs = 9_995_000_000L,
            frame0TimestampNs = 10_000_000_000L,
            frame0ExposureNs = 20_000_000L,
        )
        assertEquals(-15_000L, offsetUs)
        assertEquals(-720L, RbrawFormat.audioOffsetSamples(offsetUs, 48_000))
    }

    @Test
    fun wavHeaderHasValidRiffLayout() {
        val dataBytes = 48_000L * 4L // 1 second stereo 16-bit
        val hdr = RbrawFormat.buildWavHeader(dataBytes, 48_000, 2, 16)
        assertEquals(44, hdr.size)
        assertEquals("RIFF", String(hdr, 0, 4, Charsets.US_ASCII))
        assertEquals("WAVE", String(hdr, 8, 4, Charsets.US_ASCII))
        assertEquals("fmt ", String(hdr, 12, 4, Charsets.US_ASCII))
        assertEquals("data", String(hdr, 36, 4, Charsets.US_ASCII))
        val bb = ByteBuffer.wrap(hdr).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals((36 + dataBytes).toInt(), bb.getInt(4))
        assertEquals(48_000, bb.getInt(24))
        assertEquals(dataBytes.toInt(), bb.getInt(40))
    }

    @Test
    fun shutterFormattingMatchesCinemaAngles() {
        assertEquals("1/48", RbrawFormat.formatShutter(20_833_333L))
        assertEquals("180°", RbrawFormat.formatShutterAngle(20_833_333L, 24))
        assertEquals("90°", RbrawFormat.formatShutterAngle(10_416_667L, 24))
    }

    @Test
    fun gradedMp4ExportDimensionsAlignToEight() {
        val (w4k, h4k) = app.rawboy.video.playback.GradedMp4Exporter.computeExportSize(2160, 3840, 1920)
        assertEquals(1080, w4k)
        assertEquals(1920, h4k)

        val (wOpen, hOpen) = app.rawboy.video.playback.GradedMp4Exporter.computeExportSize(3072, 4080, 1920)
        assertEquals(0, wOpen % 8)
        assertEquals(1920, hOpen)

        val (wScope, hScope) = app.rawboy.video.playback.GradedMp4Exporter.computeExportSize(1708, 4080, 1920)
        assertEquals(0, wScope % 8)
        assertEquals(1920, hScope)
    }

    @Test
    fun shutterAnglesFollowTheFrameRate() {
        val p = RbrawFormat.ShutterPreset.ANGLE_180
        assertEquals(20_833_333L, p.exposureNs(24))
        assertEquals(16_666_667L, p.exposureNs(30))
        assertEquals("180° · 1/48", p.label(24))
        assertEquals("180° · 1/60", p.label(30))
        assertEquals("1/250", RbrawFormat.ShutterPreset.S_1_250.label(30))
        assertEquals(4_000_000L, RbrawFormat.ShutterPreset.S_1_250.exposureNs(30))
        assertEquals(null, RbrawFormat.ShutterPreset.AUTO.exposureNs(24))
        assertEquals(33_333_333L, RbrawFormat.FrameRate.FPS_30.frameDurationNs)
        assertEquals(41_666_667L, RbrawFormat.FrameRate.FPS_24.frameDurationNs)
    }

    @Test
    fun fpsRangesAndSupport() {
        val pixel = listOf(15 to 30, 24 to 24, 30 to 30, 7 to 30)
        assertEquals(24 to 24, RbrawFormat.pickFpsRange(pixel, 24))
        assertEquals(30 to 30, RbrawFormat.pickFpsRange(pixel, 30))
        assertEquals(15 to 30, RbrawFormat.pickFpsRange(listOf(15 to 30), 24))
        assertEquals(null, RbrawFormat.pickFpsRange(listOf(15 to 24), 30))
        // A raw mode whose minimum frame duration is 1/24 s can't do 30.
        assertTrue(RbrawFormat.supportsFps(pixel, 33_333_333L, 30))
        assertTrue(!RbrawFormat.supportsFps(pixel, 41_666_667L, 30))
        // 30 fps writes 25% more than 24.
        val crop = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.UHD_4K_16_9)
        val r = RbrawFormat.estimatedMBps(crop, 30, RawVideoNative.PIXEL_LOSSLESS10) /
            RbrawFormat.estimatedMBps(crop, 24, RawVideoNative.PIXEL_LOSSLESS10)
        assertTrue("30/24 rate ratio $r", r in 1.24..1.26)
    }

    @Test
    fun bandwidthEstimatesOrderAllCodecsCorrectly() {
        val crop4k = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.UHD_4K_16_9)
        val crop3k = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.CROP_3K_16_9)
        assertEquals(3072, crop3k.width)
        assertEquals(1728, crop3k.height)

        val p10 = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.PACKED10)
        val l10 = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.LOSSLESS10)
        val l102d = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.LOSSLESS10_2D)
        val c8 = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.COMPAND8)
        val w10 = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.WAVELET10)
        val hevc = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.LOG_HEVC, RbrawFormat.HwBitratePreset.STANDARD)
        val hevcIntra = RbrawFormat.estimatedMBps(crop4k, 24, RbrawFormat.RecordingCodec.LOG_HEVC, RbrawFormat.HwBitratePreset.INTRA)

        assertTrue("Expected P10 > L10 > L10+ > C8 > W10 > HEVC", p10 > l10 && l10 > l102d && l102d > c8 && c8 > w10 && w10 > hevc)
        assertTrue("HEVC Std ~12 MB/s, got $hevc", hevc in 10.0..14.0)
        assertTrue("HEVC Intra > HEVC Std", hevcIntra > hevc)
    }
}
