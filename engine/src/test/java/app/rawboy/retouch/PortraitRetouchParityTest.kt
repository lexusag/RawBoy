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
            abs = floatArrayOf(3.972889f, 3.637195f, 2.529062f),
            pts = floatArrayOf(0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.226948f, 0.234985f, 0.185975f, -0.001415f, -0.001354f, -0.001243f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "skinEven", PortraitWeights(0f, 60f, 0f, 0f, 0f, 0f),
            abs = floatArrayOf(35.204742f, 35.202658f, 35.199395f),
            pts = floatArrayOf(0.000754f, 0.000754f, 0.000754f, 0.004251f, 0.004250f, 0.004251f, -0.001444f, -0.001444f, -0.001444f, 0.002989f, 0.002989f, 0.002988f, -0.001495f, -0.001495f, -0.001496f, 0.019654f, 0.019653f, 0.019651f, -0.044615f, -0.044612f, -0.044608f, -0.020995f, -0.020994f, -0.020992f),
        ),
        Case(
            "redness", PortraitWeights(0f, 0f, 60f, 0f, 0f, 0f),
            abs = floatArrayOf(38.039216f, 23.893583f, 27.822006f),
            pts = floatArrayOf(-0.005162f, 0.007237f, -0.056689f, -0.064210f, 0.052590f, 0.001403f, -0.004208f, 0.001303f, 0.013523f, -0.000874f, 0.000385f, 0.001831f, 0.000968f, -0.000481f, -0.001051f, -0.004744f, 0.004682f, -0.023874f, -0.002873f, 0.000849f, 0.009923f, -0.000116f, -0.000472f, 0.007543f),
        ),
        Case(
            "underEye", PortraitWeights(0f, 0f, 0f, 60f, 0f, 0f),
            abs = floatArrayOf(38.245264f, 39.520479f, 36.816667f),
            pts = floatArrayOf(0.374264f, 0.374601f, 0.325440f, -0.016217f, 0.024653f, 0.005374f, -0.000227f, 0.000121f, -0.000005f, 0.000801f, 0.000930f, 0.000881f, 0.000113f, -0.000010f, -0.000806f, 0.163512f, 0.165244f, 0.143160f, -0.000156f, 0.000083f, -0.000003f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "lines", PortraitWeights(0f, 0f, 0f, 0f, 60f, 0f),
            abs = floatArrayOf(2.412994f, 2.412848f, 2.412605f),
            pts = floatArrayOf(0.040939f, 0.040937f, 0.040933f, 0.003234f, 0.003233f, 0.003233f, 0.000000f, 0.000000f, 0.000000f, 0.000844f, 0.000844f, 0.000843f, 0.000000f, 0.000000f, 0.000000f, 0.044868f, 0.044865f, 0.044861f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "shine", PortraitWeights(0f, 0f, 0f, 0f, 0f, 60f),
            abs = floatArrayOf(8.560991f, 8.530439f, 8.242706f),
            pts = floatArrayOf(0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.087813f, -0.085723f, -0.080549f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.097291f, -0.094854f, -0.089046f, -0.129844f, -0.131438f, -0.129529f),
        ),
        Case(
            "all", PortraitWeights(80f, 50f, 40f, 70f, 30f, 90f),
            abs = floatArrayOf(94.078196f, 103.881118f, 100.553710f),
            pts = floatArrayOf(0.454516f, 0.462427f, 0.367394f, -0.056652f, 0.068326f, 0.012368f, -0.136121f, -0.128741f, -0.112669f, 0.003265f, 0.004255f, 0.005160f, -0.000469f, -0.001579f, -0.002887f, 0.529550f, 0.547031f, 0.445084f, -0.187259f, -0.180554f, -0.165319f, -0.212331f, -0.215019f, -0.206485f),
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
