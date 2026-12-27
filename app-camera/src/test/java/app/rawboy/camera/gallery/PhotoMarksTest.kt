package app.rawboy.camera.gallery

import java.util.Calendar
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Keep and Reject, and the dates of the app's own photos (iOS `PhotoMarksTests`). */
class PhotoMarksTest {
    private fun entry(id: String, name: String) = GalleryRawEntry(id, name, 1L, name.endsWith(".dng"), false, name.substringAfterLast('.'))

    private val items = GalleryPairing.pair(
        listOf(entry("1", "IMG_1-camera.jpg"), entry("2", "IMG_1.dng"), entry("3", "IMG_2-camera.jpg"), entry("4", "IMG_3.dng")),
    )

    private fun item(id: String) = items.first { id in it.allIds }

    @Test
    fun keptIsAFilterAndRejectedPhotosStay() {
        var m = PhotoMarks()
        assertEquals(3, m.filter(items, GalleryFilter.ALL).size)
        assertTrue(m.filter(items, GalleryFilter.KEPT).isEmpty())
        m = m.with(PhotoMark.KEEP, item("1")).with(PhotoMark.REJECT, item("3"))
        assertEquals(listOf(item("1")), m.filter(items, GalleryFilter.KEPT))
        assertEquals(3, m.filter(items, GalleryFilter.ALL).size)
        assertEquals(listOf(item("3")), m.of(PhotoMark.REJECT, items))
        m = m.with(null, item("1"))
        assertNull(m[item("1")])
        assertTrue(m.filter(items, GalleryFilter.KEPT).isEmpty())
    }

    @Test
    fun aPairKeepsItsMarkWithoutOneOfItsFiles() {
        val m = PhotoMarks().with(PhotoMark.KEEP, item("1"))
        for (left in listOf(entry("1", "IMG_1-camera.jpg"), entry("2", "IMG_1.dng"))) {
            assertEquals(PhotoMark.KEEP, m[GalleryPairing.pair(listOf(left)).single()])
        }
    }

    @Test
    fun aPrivatePhotosDateIsInItsName() {
        val c = Calendar.getInstance().apply { timeInMillis = PrivatePhotos.takenAt("IMG_20261226_134502-camera.jpg")!! * 1000 }
        assertEquals(listOf(2026, 11, 26, 13, 45, 2), listOf(Calendar.YEAR, Calendar.MONTH, Calendar.DAY_OF_MONTH, Calendar.HOUR_OF_DAY, Calendar.MINUTE, Calendar.SECOND).map { c.get(it) })
        assertNull(PrivatePhotos.takenAt("holiday.jpg"))
    }
}
