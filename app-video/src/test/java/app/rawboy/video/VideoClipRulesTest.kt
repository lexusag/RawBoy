package app.rawboy.video

import app.rawboy.gl.VideoTransfer
import app.rawboy.video.playback.VideoClipRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoClipRulesTest {
    @Test
    fun logClipsAreAppleLogByName() {
        assertEquals(VideoTransfer.APPLE_LOG, VideoClipRules.guessTransfer("VID_20261209_101500_Log_HEVC.mp4", null))
        assertEquals(VideoTransfer.APPLE_LOG, VideoClipRules.guessTransfer("VID_20261209_101500_Log_AV1.mp4", 7))
        assertEquals(VideoTransfer.APPLE_LOG, VideoClipRules.guessTransfer("RawBoy_0012-flat+1.0ev.mp4", null))
    }

    @Test
    fun hdrTagsAreHlgAndTheRestSdr() {
        assertEquals(VideoTransfer.HLG, VideoClipRules.guessTransfer("PXL_20261209.mp4", 7))
        assertEquals(VideoTransfer.HLG, VideoClipRules.guessTransfer("PXL_20261209.mp4", 6))
        assertEquals(VideoTransfer.SDR, VideoClipRules.guessTransfer("PXL_20261209.mp4", 3))
        assertEquals(VideoTransfer.SDR, VideoClipRules.guessTransfer("holiday.mp4", null))
    }

    @Test
    fun gradedNamesKeepTheSourceAndAddLookAndSize() {
        assertEquals(
            "VID_1_Log_HEVC_vision250d_1080p.mp4",
            VideoClipRules.gradedName("VID_1_Log_HEVC.mp4", "vision250d", "_1080p"),
        )
        assertEquals("video_a_b_4K.mp4", VideoClipRules.gradedName(".mp4", "a/b", "_4K"))
        assertTrue(VideoClipRules.isGradedExport("VID_1_Log_HEVC_vision250d_1080p.mp4"))
        assertTrue(VideoClipRules.isGradedExport("T0001_portra400_4K-stab.mp4"))
        assertFalse(VideoClipRules.isGradedExport("VID_1_Log_HEVC.mp4"))
    }

    @Test
    fun frameTimesRoundTrip() {
        val fps = 23.976f
        for (i in listOf(0, 1, 23, 24, 1000)) {
            val ms = VideoClipRules.frameTimeMs(i, fps) + (500f / fps).toLong()
            assertEquals(i, VideoClipRules.frameAt(ms, fps))
        }
        assertEquals(240, VideoClipRules.frameCount(10_000, 24f))
        assertEquals(1, VideoClipRules.frameCount(0, 24f))
        assertEquals(0, VideoClipRules.frameAt(500, 0f))
    }
}
