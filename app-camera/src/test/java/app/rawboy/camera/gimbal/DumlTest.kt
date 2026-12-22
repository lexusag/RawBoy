package app.rawboy.camera.gimbal

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DumlTest {
    private fun hex(s: String) = s.split(" ").map { it.toInt(16).toByte() }.toByteArray()

    /** Frames known to turn an Osmo Mobile (published by the community, see docs/camera.md). */
    @Test
    fun speedFramesMatchKnownOnes() {
        assertArrayEquals(
            hex("55 15 04 A9 02 04 01 00 00 04 0C 2C 01 00 00 00 00 80 02 23 DE"),
            Duml.speed(30f, 0f, 0.2f, 1),
        )
        assertArrayEquals(
            hex("55 15 04 A9 02 04 02 00 00 04 0C 00 00 00 00 00 00 80 01 08 F0"),
            Duml.speed(0f, 0f, 0.1f, 2),
        )
    }

    @Test
    fun speedsStayWithinTheLimitAndNonsenseStops() {
        val p = Duml.Parser().feed(Duml.speed(500f, Float.NaN, 0.2f, 3)).single().payload
        assertEquals(1200, (p[0].toInt() and 0xFF) or (p[1].toInt() shl 8))
        assertEquals(0, p[4].toInt())
        assertEquals(0, p[5].toInt())
    }

    @Test
    fun framesSplitAndJoinedByBluetoothComeOutWhole() {
        val a = Duml.frame(4, 0x57, ByteArray(300) { it.toByte() }, 7)
        val b = Duml.speed(-10f, 5f, 0.2f, 8)
        val stream = byteArrayOf(0, 0x55, 0x13) + a + b
        val parser = Duml.Parser()
        val out = stream.toList().chunked(20).flatMap { parser.feed(it.toByteArray()) }
        assertEquals(listOf(0x57, 0x0C), out.map { it.id })
        assertArrayEquals(ByteArray(300) { it.toByte() }, out[0].payload)
    }

    @Test
    fun aDamagedFrameIsDroppedAndTheNextOneRead() {
        val bad = Duml.speed(10f, 0f, 0.2f, 1)
        bad[12] = (bad[12] + 1).toByte()
        val out = Duml.Parser().feed(bad + Duml.speed(20f, 0f, 0.2f, 2))
        assertEquals(1, out.size)
        assertTrue(Duml.Parser().feed(bad).isEmpty())
    }
}
