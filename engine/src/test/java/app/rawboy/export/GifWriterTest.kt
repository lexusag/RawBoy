package app.rawboy.export

import java.io.ByteArrayOutputStream
import kotlin.math.abs
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GifWriterTest {
    private class Read(val width: Int, val height: Int, val delays: List<Int>, val frames: List<IntArray>)

    /** A reader of the plain GIFs the writer makes: whole frames with their own 256 colours. */
    private fun read(gif: ByteArray): Read {
        var at = 6
        fun byte() = gif[at++].toInt() and 255
        fun short() = byte() or (byte() shl 8)
        assertEquals("GIF89a", String(gif, 0, 6, Charsets.US_ASCII))
        val width = short()
        val height = short()
        at += 3
        val delays = ArrayList<Int>()
        val frames = ArrayList<IntArray>()
        while (true) {
            when (val block = byte()) {
                0x21 -> {
                    val kind = byte()
                    val size = byte()
                    if (kind == 0xf9) delays += (gif[at + 1].toInt() and 255) or (gif[at + 2].toInt() and 255 shl 8)
                    at += size
                    while (true) {
                        val n = byte().takeIf { it > 0 } ?: break
                        at += n
                    }
                }
                0x2c -> {
                    at += 8
                    assertEquals(0x87, byte())
                    val palette = IntArray(256) { byte() shl 16 or (byte() shl 8) or byte() }
                    val bits = byte()
                    val data = ByteArrayOutputStream()
                    while (true) {
                        val n = byte().takeIf { it > 0 } ?: break
                        data.write(gif, at, n)
                        at += n
                    }
                    frames += unpack(data.toByteArray(), bits, width * height).map { palette[it.toInt() and 255] }.toIntArray()
                }
                0x3b -> break
                else -> throw AssertionError("block $block at $at")
            }
        }
        assertEquals("nothing after the end", gif.size, at)
        return Read(width, height, delays, frames)
    }

    private fun unpack(data: ByteArray, bits: Int, count: Int): ByteArray {
        val clear = 1 shl bits
        val table = ArrayList<ByteArray>()
        val out = ByteArrayOutputStream()
        var size = bits + 1
        var last: ByteArray? = null
        var at = 0
        fun reset() {
            table.clear()
            repeat(clear + 2) { table += byteArrayOf(it.toByte()) }
            size = bits + 1
            last = null
        }
        reset()
        while (true) {
            var code = 0
            for (i in 0 until size) if (data[(at + i) / 8].toInt() shr ((at + i) % 8) and 1 == 1) code = code or (1 shl i)
            at += size
            if (code == clear) {
                reset()
                continue
            }
            if (code == clear + 1) break
            val before = last
            val now = if (code < table.size) table[code] else before!! + before[0]
            assertTrue("code $code of ${table.size}", code <= table.size)
            if (before != null && table.size < 4096) table += before + now[0]
            if (table.size == 1 shl size && size < 12) size++
            out.write(now)
            last = now
        }
        assertEquals(count, out.size())
        return out.toByteArray()
    }

    private fun written(width: Int, height: Int, vararg frames: IntArray): Read {
        val out = ByteArrayOutputStream()
        val gif = GifWriter(out, width, height, 12)
        frames.forEach(gif::add)
        gif.finish()
        return read(out.toByteArray())
    }

    @Test
    fun `a gradient comes back close and even`() {
        val w = 160
        val h = 120
        val picture = IntArray(w * h) { i -> (0xff shl 24) or (i % w * 255 / (w - 1) shl 16) or (i / w * 255 / (h - 1) shl 8) or 90 }
        val back = written(w, h, picture).frames.single()
        for (shift in listOf(16, 8, 0)) {
            var sum = 0
            for (i in picture.indices) {
                val d = (back[i] shr shift and 255) - (picture[i] shr shift and 255)
                assertTrue("off by $d", abs(d) <= 28)
                sum += d
            }
            // The dither keeps the brightness.
            assertTrue("mean ${sum.toFloat() / picture.size}", abs(sum.toFloat() / picture.size) < 1.5f)
        }
    }

    @Test
    fun `noise fills the code table over and over`() {
        val random = Random(1)
        val noise = IntArray(200 * 150) { random.nextInt() }
        val back = written(200, 150, noise)
        assertEquals(200 * 150, back.frames.single().size)
    }

    @Test
    fun `black, white and one colour stay themselves`() {
        for (c in listOf(0x000000, 0xffffff)) assertTrue(written(5, 3, IntArray(15) { c }).frames.single().all { it == c })
        assertEquals(1, written(1, 1, intArrayOf(0x336699)).frames.single().size)
    }

    @Test
    fun `twelve frames last a second`() {
        val read = written(4, 4, *Array(12) { IntArray(16) { 0x808080 } })
        assertEquals(12, read.delays.size)
        assertEquals(100, read.delays.sum())
    }
}
