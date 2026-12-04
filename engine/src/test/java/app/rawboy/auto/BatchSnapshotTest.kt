package app.rawboy.auto

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BatchSnapshotTest {
    private fun entry(uri: String, date: String? = null) =
        BatchSnapshot.Entry(uri, "n", date, "FILM", "natural", "portra400", 80f, true)

    @Test
    fun roundTrips() {
        val s = BatchSnapshot(listOf(entry("content://a/1", "2026:10:01 12:00:00"), entry("content://a/2")))
        assertEquals(s, BatchSnapshot.parse(s.toJson()))
    }

    @Test
    fun duplicatesAreDropped() {
        val s = BatchSnapshot(listOf(entry("content://a/1"), entry("content://a/1")))
        assertEquals(1, BatchSnapshot.parse(s.toJson()).photos.size)
    }

    @Test
    fun garbageAndMissingGiveAnEmptyBatch() {
        assertTrue(BatchSnapshot.parse(null).photos.isEmpty())
        assertTrue(BatchSnapshot.parse("{not json").photos.isEmpty())
        assertTrue(BatchSnapshot.parse("{\"version\":99,\"photos\":[]}").photos.isEmpty())
    }
}
