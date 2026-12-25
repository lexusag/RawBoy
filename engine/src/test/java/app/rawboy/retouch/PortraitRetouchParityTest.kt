package app.rawboy.retouch

import app.rawboy.gl.PreviewImage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.max

/**
 * Checks the Kotlin port of Portrait retouch against the web's numbers: the same synthetic portrait as web's
 * `portraitRetouchParity.test.ts` (no randomness or trigonometry, so both build it bit for bit) and the gains the web
 * composes for it. When the web's maths changes, update both files' numbers together.
 */
class PortraitRetouchParityTest {
    private class Case(val name: String, val weights: PortraitWeights, val abs: FloatArray, val pts: FloatArray)

    private val points = arrayOf(
        intArrayOf(70, 90), intArrayOf(95, 120), intArrayOf(80, 60), intArrayOf(60, 80),
        intArrayOf(100, 140), intArrayOf(70, 93), intArrayOf(84, 62), intArrayOf(77, 58),
    )

    private val cases = listOf(
        Case(
            "blemishes", PortraitWeights(60f, 0f, 0f, 0f, 0f, 0f),
            abs = floatArrayOf(1.389836f, 1.590686f, 1.541519f),
            pts = floatArrayOf(0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.060218f, 0.231155f, 0.193391f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "skinEven", PortraitWeights(0f, 60f, 0f, 0f, 0f, 0f),
            abs = floatArrayOf(136.633321f, 136.625081f, 136.612012f),
            pts = floatArrayOf(0.048255f, 0.048253f, 0.048248f, 0.019408f, 0.019407f, 0.019405f, -0.003145f, -0.003145f, -0.003145f, 0.068333f, 0.068329f, 0.068323f, -0.006443f, -0.006443f, -0.006443f, 0.141557f, 0.141549f, 0.141536f, -0.087151f, -0.087145f, -0.087137f, -0.064583f, -0.064579f, -0.064573f),
        ),
        Case(
            "redness", PortraitWeights(0f, 0f, 60f, 0f, 0f, 0f),
            abs = floatArrayOf(36.458276f, 20.628569f, 43.161464f),
            pts = floatArrayOf(-0.001532f, 0.003505f, -0.035514f, -0.019464f, 0.015859f, 0.007431f, -0.004275f, 0.001616f, 0.009483f, -0.002791f, 0.000538f, 0.022461f, 0.001312f, -0.000609f, -0.002076f, -0.006259f, 0.006857f, -0.041395f, -0.006103f, 0.002182f, 0.015452f, 0.002883f, -0.001472f, -0.000275f),
        ),
        Case(
            "underEye", PortraitWeights(0f, 0f, 0f, 60f, 0f, 0f),
            abs = floatArrayOf(46.044036f, 49.458049f, 43.245968f),
            pts = floatArrayOf(0.324525f, 0.331818f, 0.278693f, -0.031499f, 0.050675f, 0.012204f, 0.000651f, 0.001673f, 0.001305f, -0.001411f, 0.039316f, 0.021401f, 0.000203f, -0.000019f, -0.001449f, 0.216409f, 0.227553f, 0.183138f, -0.000819f, 0.000437f, -0.000015f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "lines", PortraitWeights(0f, 0f, 0f, 0f, 60f, 0f),
            abs = floatArrayOf(7.172547f, 7.172126f, 7.171476f),
            pts = floatArrayOf(0.043565f, 0.043563f, 0.043558f, 0.009005f, 0.009004f, 0.009004f, 0.000000f, 0.000000f, 0.000000f, 0.117474f, 0.117467f, 0.117456f, 0.000000f, 0.000000f, 0.000000f, 0.084606f, 0.084601f, 0.084593f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "shine", PortraitWeights(0f, 0f, 0f, 0f, 0f, 60f),
            abs = floatArrayOf(8.560991f, 8.530440f, 8.242706f),
            pts = floatArrayOf(0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.087813f, -0.085723f, -0.080549f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.097291f, -0.094854f, -0.089046f, -0.129844f, -0.131438f, -0.129529f),
        ),
        Case(
            "all", PortraitWeights(80f, 50f, 40f, 70f, 30f, 90f),
            abs = floatArrayOf(168.763314f, 194.691608f, 202.853843f),
            pts = floatArrayOf(0.439698f, 0.451061f, 0.366951f, -0.028957f, 0.089450f, 0.039844f, -0.136577f, -0.128124f, -0.115331f, 0.103945f, 0.371008f, 0.307831f, -0.004257f, -0.005797f, -0.008447f, 0.409179f, 0.429550f, 0.350609f, -0.226017f, -0.214827f, -0.196999f, -0.246548f, -0.252091f, -0.248307f),
        ),
    )

    /** Float to half by truncation, as the web fixture does. */
    private fun half(f: Float): Short {
        val bits = f.toRawBits()
        val sign = (bits ushr 16) and 0x8000
        val exp = ((bits ushr 23) and 0xFF) - 127 + 15
        val mant = (bits and 0x007FFFFF) ushr 13
        if (exp <= 0) return sign.toShort()
        if (exp >= 31) return (sign or 0x7C00).toShort()
        return (sign or (exp shl 10) or mant).toShort()
    }

    private fun input(): Pair<PreviewImage, SkinMask> {
        val w = 160
        val h = 200
        val buf = ByteBuffer.allocateDirect(w * h * 6).order(ByteOrder.nativeOrder())
        val px = buf.asShortBuffer()
        val maskBuf = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        val face = FloatArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                // The web does this in doubles; every step here is exact or rounds the same way once made a Float.
                val n = (((x * 73856093) xor (y * 19349663)) and 1023) / 1023.0 * 0.02
                var r = 0.30 + n
                var g = 0.20 + n
                var b = 0.15 + n
                if ((x - 70) * (x - 70) + (y - 90) * (y - 90) <= 9) { r *= 0.6; g *= 0.55; b *= 0.6 }
                if ((x - 95) * (x - 95) + (y - 120) * (y - 120) <= 64) { r *= 1.25; g *= 0.85 }
                if ((x - 80) * (x - 80) + (y - 60) * (y - 60) <= 25) { r *= 2.2; g *= 2.4; b *= 2.5 }
                if (x == 60 && y == 80) { r *= 0.97; g *= 0.75; b *= 0.78 } // a pimple
                px.put(half(r.toFloat())); px.put(half(g.toFloat())); px.put(half(b.toFloat()))
                val dx = x - 80
                val dy = y - 100
                val v = if (dx * dx * 6400 + dy * dy * 3136 <= 3136 * 6400) 1f else 0f
                maskBuf.put(v)
                face[y * w + x] = v
            }
        }
        buf.position(0)
        maskBuf.position(0)
        val mesh = FloatArray(478 * 2)
        for (i in 0 until 478) {
            mesh[i * 2] = (0.25 + 0.5 * ((i * 37) % 100) / 100).toFloat()
            mesh[i * 2 + 1] = (0.2 + 0.6 * ((i * 61) % 100) / 100).toFloat()
        }
        val shape = FaceShape.fromMesh(mesh)!!
        val preview = PreviewImage(w, h, buf, w * 2, h * 2)
        val skin = SkinMask(w, h, maskBuf, sigmaPx = 12f, hasSkin = true, faceDiameterPx = 192f, face = face, faces = listOf(shape), meshes = listOf(mesh))
        return preview to skin
    }

    @Test
    fun composesTheWebsGainsOnTheSyntheticPortrait() {
        val (preview, skin) = input()
        val basis = PortraitRetouch.analyze(preview, skin)
        assertNotNull(basis)
        for (c in cases) {
            val m = PortraitRetouch.compose(basis!!, c.weights)
            assertEquals("${c.name} width", 160, m.width)
            assertEquals("${c.name} height", 200, m.height)
            val sums = DoubleArray(3)
            for (i in 0 until m.width * m.height) for (k in 0..2) sums[k] += abs(m.data[i * 4 + 1 + k]).toDouble()
            for (k in 0..2) {
                // Float maths here, doubles on the web: totals within 2%.
                assertEquals("${c.name} sum |gain| $k", c.abs[k].toDouble(), sums[k], max(0.02 * c.abs[k], 0.01))
            }
            points.forEachIndexed { p, (x, y) ->
                val i = (y * m.width + x) * 4
                for (k in 0..2) {
                    assertEquals("${c.name} ($x, $y) $k", c.pts[p * 3 + k], m.data[i + 1 + k], 2e-3f)
                }
            }
        }
    }
}
