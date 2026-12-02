package app.rawboy.camera.gallery

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class GalleryPairingTest {
    @Test
    fun stemMatchesJpegHeicAndDngWithAndWithoutCounters() {
        assertEquals("img_20261202_091500", GalleryPairing.stem("IMG_20261202_091500-camera.jpg"))
        assertEquals("img_20261202_091500", GalleryPairing.stem("IMG_20261202_091500-camera.heic"))
        assertEquals("img_20261202_091500", GalleryPairing.stem("IMG_20261202_091500.dng"))
        assertEquals("img_20261202_091500-001", GalleryPairing.stem("IMG_20261202_091500-camera-001.jpg"))
        assertEquals("img_20261202_091500-001", GalleryPairing.stem("IMG_20261202_091500-001.dng"))
    }

    @Test
    fun pairsRawAndPhotoAndSortsNewestFirst() {
        val entries = listOf(
            GalleryRawEntry("1", "IMG_20261202_091500-camera.jpg", 100L, isRaw = false, isVideo = false, extension = "jpg"),
            GalleryRawEntry("2", "IMG_20261202_091500.dng", 101L, isRaw = true, isVideo = false, extension = "dng"),
            GalleryRawEntry("3", "IMG_20261202_091600.dng", 200L, isRaw = true, isVideo = false, extension = "dng"),
            GalleryRawEntry("4", "VID_20261202_091700-camera.mp4", 300L, isRaw = false, isVideo = true, extension = "mp4", durationSeconds = 12.4),
            GalleryRawEntry("5", "IMG_20261202_091400-camera.heic", 50L, isRaw = false, isVideo = false, extension = "heic"),
        )
        val paired = GalleryPairing.pair(entries)
        assertEquals(4, paired.size)

        assertEquals(GalleryMediaKind.VIDEO, paired[0].kind)
        assertEquals("VIDEO", GalleryPairing.badge(paired[0]))
        assertNull(paired[0].raw)

        assertEquals(GalleryMediaKind.RAW, paired[1].kind)
        assertEquals("RAW", GalleryPairing.badge(paired[1]))
        assertEquals(listOf("3"), paired[1].allIds)

        assertEquals(GalleryMediaKind.RAW_PLUS_PHOTO, paired[2].kind)
        assertEquals("RAW+JPG", GalleryPairing.badge(paired[2]))
        assertEquals("1", paired[2].primary.id)
        assertEquals("2", paired[2].raw?.id)
        assertEquals(listOf("1", "2"), paired[2].allIds)

        assertEquals(GalleryMediaKind.PHOTO, paired[3].kind)
        assertEquals("HEIC", GalleryPairing.badge(paired[3]))
    }

    @Test
    fun filtersByKind() {
        val entries = listOf(
            GalleryRawEntry("1", "IMG_1-camera.heic", 10L, isRaw = false, isVideo = false, extension = "heic"),
            GalleryRawEntry("2", "IMG_1.dng", 10L, isRaw = true, isVideo = false, extension = "dng"),
            GalleryRawEntry("3", "IMG_2.dng", 20L, isRaw = true, isVideo = false, extension = "dng"),
            GalleryRawEntry("4", "IMG_3-camera.jpg", 30L, isRaw = false, isVideo = false, extension = "jpg"),
            GalleryRawEntry("5", "VID_4-camera.mp4", 40L, isRaw = false, isVideo = true, extension = "mp4"),
        )
        val paired = GalleryPairing.pair(entries)
        assertEquals(4, GalleryPairing.filter(paired, GalleryFilter.ALL).size)
        assertEquals(2, GalleryPairing.filter(paired, GalleryFilter.PHOTOS).size)
        assertEquals(2, GalleryPairing.filter(paired, GalleryFilter.RAW).size)
        assertEquals(1, GalleryPairing.filter(paired, GalleryFilter.VIDEO).size)
        assertEquals("RAW+HEIC", GalleryPairing.badge(paired.last()))
    }

    @Test
    fun formatsVideoDurations() {
        assertEquals("0:00", GalleryPairing.formatDuration(0.0))
        assertEquals("0:05", GalleryPairing.formatDuration(5.2))
        assertEquals("1:05", GalleryPairing.formatDuration(65.0))
        assertEquals("1:02:03", GalleryPairing.formatDuration(3723.0))
    }
}
