package app.rawboy.camera.gallery

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.OutputStream
import java.io.RandomAccessFile
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** "To Photos" deletes the original after its copy, so a copy that isn't whole has to fail. */
class PrivatePhotosTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val bytes = ByteArray(3_000_000) { (it * 31).toByte() }

    @Test
    fun aWholeCopyIsTheFile() {
        val file = temp.newFile("a.dng").apply { writeBytes(bytes) }
        val out = ByteArrayOutputStream()
        assertEquals(bytes.size.toLong(), PrivatePhotos.copyWhole(file, out))
        assertArrayEquals(bytes, out.toByteArray())
    }

    /** What a DNG being compressed in place looks like: emptied, then written again. */
    @Test
    fun aFileCutShortWhileItIsReadFails() {
        val file = temp.newFile("a.dng").apply { writeBytes(bytes) }
        val out = object : OutputStream() {
            override fun write(b: Int) = Unit
            override fun write(b: ByteArray, off: Int, len: Int) = RandomAccessFile(file, "rw").use { it.setLength(0) }
        }
        assertThrows(IOException::class.java) { PrivatePhotos.copyWhole(file, out) }
        assertTrue(file.exists())
    }

    @Test
    fun anEmptyFileFails() {
        assertThrows(IOException::class.java) { PrivatePhotos.copyWhole(temp.newFile("a.dng"), ByteArrayOutputStream()) }
    }

    @Test
    fun aRewriteWaitsForTheMove() {
        val rewritten = CountDownLatch(1)
        val rewrite = PrivatePhotos.alone {
            thread { PrivatePhotos.alone { rewritten.countDown() } }.also { assertFalse(rewritten.await(200, TimeUnit.MILLISECONDS)) }
        }
        rewrite.join(5_000)
        assertEquals(0L, rewritten.count)
    }

    @Test
    fun theLockScreenShowsOnlyItsOwnSeries() {
        val unlocked: Set<String>? = null
        assertTrue(unlocked.allows("old"))
        assertFalse(emptySet<String>().allows("old"))
        assertTrue(setOf("new").allows("new"))
        assertFalse(setOf("new").allows("old"))
    }
}
