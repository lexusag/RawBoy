package app.rawboy.auto

import app.rawboy.auto.analysis.MeterArea
import app.rawboy.auto.analysis.SceneAnalyzer
import app.rawboy.gl.PreviewImage
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.pow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SceneAnalyzerTest {
    private fun referenceHalfToFloat(bits: Int): Float {
        val sign = if ((bits and 0x8000) != 0) -1f else 1f
        val exp = (bits ushr 10) and 0x1F
        val mant = bits and 0x3FF
        return when (exp) {
            0 -> sign * (mant.toDouble() * 2.0.pow(-24)).toFloat()
            31 -> if (mant == 0) sign * Float.POSITIVE_INFINITY else Float.NaN
            else -> sign * ((1.0 + mant / 1024.0) * 2.0.pow(exp - 15)).toFloat()
        }
    }

    private fun encodeHalf(value: Float): Short {
        val bits = value.toRawBits()
        val sign = (bits ushr 16) and 0x8000
        val exp = ((bits ushr 23) and 0xFF) - 127
        val mant = bits and 0x7FFFFF
        return when {
            exp > 15 -> (sign or 0x7C00).toShort()
            exp < -14 -> {
                val shift = -14 - exp
                if (shift > 10) sign.toShort()
                else (sign or ((0x400 or (mant ushr 13)) ushr shift)).toShort()
            }
            else -> (sign or ((exp + 15) shl 10) or (mant ushr 13)).toShort()
        }
    }

    @Test
    fun halfLutMatchesIeee754AcrossAll65536BitPatterns() {
        for (bits in 0..0xFFFF) {
            val expected = referenceHalfToFloat(bits)
            val actual = SceneAnalyzer.halfToFloat(bits.toShort())
            if (expected.isNaN()) {
                assertTrue("bits=0x${bits.toString(16)} should be NaN", actual.isNaN())
            } else {
                assertEquals(
                    "bits=0x${bits.toString(16)}",
                    expected.toRawBits(),
                    actual.toRawBits(),
                )
            }
        }
    }

    @Test
    fun analyzeComputesExpectedKeyClipAndColourStats() {
        val w = 32
        val h = 24
        val buf = ByteBuffer.allocateDirect(w * h * 6).order(ByteOrder.nativeOrder())
        val sb = buf.asShortBuffer()
        // Fill upper half with bright blue sky, lower half with 0.18 mid-grey, and 4 pixels clipped.
        val skyR = encodeHalf(0.08f)
        val skyG = encodeHalf(0.22f)
        val skyB = encodeHalf(0.55f)
        val mid = encodeHalf(0.18f)
        val clip = encodeHalf(1.0f)
        for (y in 0 until h) {
            for (x in 0 until w) {
                when {
                    y == 0 && x < 4 -> { sb.put(clip); sb.put(clip); sb.put(clip) }
                    y < h / 2 -> { sb.put(skyR); sb.put(skyG); sb.put(skyB) }
                    else -> { sb.put(mid); sb.put(mid); sb.put(mid) }
                }
            }
        }
        val preview = PreviewImage(w, h, buf, fullWidth = w * 8, fullHeight = h * 8)
        val stats = SceneAnalyzer.analyze(preview, skin = null, iso = 200f)

        assertEquals(4f / (w * h), stats.clipped, 1e-5f)
        assertTrue("expected ~half blue sky, got ${stats.blueSky}", abs(stats.blueSky - 0.5f) < 0.02f)
        assertTrue("expected key near 0.18..0.22, got ${stats.key}", stats.key in 0.16f..0.24f)
        assertEquals(200f, stats.iso, 0f)

        // Spot metering on the bottom mid-grey half should read key ~= 0.18.
        val metered = SceneAnalyzer.analyze(preview, skin = null, iso = 200f, meter = MeterArea.Spot(0.5f, 0.8f))
        assertEquals(0.18f, metered.key, 0.005f)
    }

    @Test
    fun negativeHalfValuesClampToZero() {
        val w = 8
        val h = 8
        val buf = ByteBuffer.allocateDirect(w * h * 6).order(ByteOrder.nativeOrder())
        val sb = buf.asShortBuffer()
        val neg = encodeHalf(-0.25f)
        for (i in 0 until w * h * 3) sb.put(neg)
        val preview = PreviewImage(w, h, buf, fullWidth = w, fullHeight = h)
        val stats = SceneAnalyzer.analyze(preview, skin = null, iso = 100f)
        assertEquals(1e-6f, stats.key, 1e-6f)
        assertEquals(0f, stats.clipped, 0f)
        assertEquals(0f, stats.chroma, 0f)
    }
}
