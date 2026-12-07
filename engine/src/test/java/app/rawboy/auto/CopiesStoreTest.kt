package app.rawboy.auto

import app.rawboy.gl.BloomSources
import app.rawboy.gl.PreviewImage
import app.rawboy.retouch.SkinMask
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class CopiesStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private fun image(w: Int, h: Int, bytes: Int, seed: Int): PreviewImage {
        val b = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
        for (i in 0 until bytes) b.put(i, (i * 7 + seed).toByte())
        return PreviewImage(w, h, b, 6000, 4000)
    }

    private fun copies(seed: Int, withSkin: Boolean): HeldCopies {
        val skin = if (!withSkin) null else {
            val data = ByteBuffer.allocateDirect(8 * 6 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
            for (i in 0 until 48) data.put(i, i / 48f)
            SkinMask(8, 6, data, 3.5f, true, 120f, face = FloatArray(48) { it * 0.5f })
        }
        return HeldCopies(image(8, 6, 8 * 6 * 6, seed), BloomSources(image(8, 6, 8 * 6 * 6, seed + 1), image(2, 2, 2 * 2 * 6 * 6, seed + 2)), skin)
    }

    private fun bytes(i: PreviewImage) = ByteArray(i.pixels.capacity()).also { i.pixels.duplicate().apply { rewind() }.get(it) }

    @Test
    fun spilledCopiesReadBackIdenticallyAfterEviction() {
        val store = CopiesStore(File(folder.root, "c"), maxBytes = 1) // nothing stays in memory but the newest
        val a = copies(1, withSkin = true)
        val spilled = store.spill("a", a)
        store.spill("b", copies(2, withSkin = false)) // evicts "a"
        assertEquals(8, spilled.baseWidth)
        assertTrue(bytes(a.base).contentEquals(bytes(spilled.base)))
        assertTrue(bytes(a.bloom.halo).contentEquals(bytes(spilled.bloom.halo)))
        assertTrue(bytes(a.bloom.tail).contentEquals(bytes(spilled.bloom.tail)))
        val s = spilled.skin!!
        assertEquals(3.5f, s.sigmaPx, 0f)
        assertEquals(a.skin!!.toFloatArray().toList(), s.toFloatArray().toList())
        assertEquals(a.skin!!.face!!.toList(), s.face!!.toList())
    }

    @Test
    fun noSkinStaysNoSkin() {
        val store = CopiesStore(File(folder.root, "c"), maxBytes = 1)
        val spilled = store.spill("a", copies(1, withSkin = false))
        store.spill("b", copies(2, withSkin = false))
        assertNull(spilled.skin)
        assertNotNull(spilled.base)
    }

    @Test
    fun removedPhotosLeaveNoFile() {
        val dir = File(folder.root, "c")
        val store = CopiesStore(dir)
        store.spill("a", copies(1, withSkin = false))
        assertEquals(1, dir.listFiles()!!.size)
        store.remove("a")
        assertEquals(0, dir.listFiles()!!.size)
    }

    @Test
    fun readingRemovedCopiesFailsWithIllegalState() {
        // Clearing the batch removes every photo's copies while a thumbnail or the detail preview may still hold them:
        // the failure must be this one, which AutoViewModel catches, and never a crash.
        val store = CopiesStore(File(folder.root, "c"), maxBytes = 1)
        val spilled = store.spill("a", copies(1, withSkin = true))
        store.spill("b", copies(2, withSkin = false)) // "a" is no longer in memory
        store.remove("a")
        store.clear()
        assertTrue(runCatching { spilled.base }.exceptionOrNull() is IllegalStateException)
    }
}
