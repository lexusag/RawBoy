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
            abs = floatArrayOf(2.990961f, 3.559837f, 3.894502f),
            pts = floatArrayOf(0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.060218f, 0.231155f, 0.193391f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.072172f, -0.068029f, -0.061073f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "skinEven", PortraitWeights(0f, 60f, 0f, 0f, 0f, 0f),
            abs = floatArrayOf(147.107856f, 147.098926f, 147.084642f),
            pts = floatArrayOf(0.036333f, 0.036331f, 0.036327f, 0.022926f, 0.022924f, 0.022922f, 0.001284f, 0.001284f, 0.001283f, 0.081809f, 0.081803f, 0.081796f, -0.007359f, -0.007358f, -0.007358f, 0.149766f, 0.149758f, 0.149744f, -0.061653f, -0.061649f, -0.061644f, -0.044541f, -0.044538f, -0.044534f),
        ),
        Case(
            "redness", PortraitWeights(0f, 0f, 60f, 0f, 0f, 0f),
            abs = floatArrayOf(24.016877f, 13.424599f, 28.979867f),
            pts = floatArrayOf(-0.000866f, 0.002082f, -0.021346f, -0.009750f, 0.007912f, 0.004784f, -0.002688f, 0.001031f, 0.005778f, -0.001907f, 0.000394f, 0.015007f, 0.000760f, -0.000347f, -0.001284f, -0.003925f, 0.004476f, -0.028248f, -0.003858f, 0.001393f, 0.009615f, 0.002004f, -0.000982f, -0.000777f),
        ),
        Case(
            "underEye", PortraitWeights(0f, 0f, 0f, 60f, 0f, 0f),
            abs = floatArrayOf(52.512050f, 58.504940f, 58.318792f),
            pts = floatArrayOf(0.337872f, 0.398812f, 0.344166f, -0.052588f, 0.073386f, 0.019049f, -0.016740f, -0.017979f, -0.017773f, 0.021984f, 0.033834f, 0.034777f, 0.000687f, -0.001933f, -0.001744f, 0.249354f, 0.294860f, 0.285139f, -0.011001f, -0.011914f, -0.011922f, -0.010747f, -0.011778f, -0.011971f),
        ),
        Case(
            "lines", PortraitWeights(0f, 0f, 0f, 0f, 60f, 0f),
            abs = floatArrayOf(8.175873f, 8.175390f, 8.174637f),
            pts = floatArrayOf(0.044876f, 0.044873f, 0.044869f, 0.009005f, 0.009004f, 0.009004f, 0.000000f, 0.000000f, 0.000000f, 0.116588f, 0.116581f, 0.116570f, 0.000000f, 0.000000f, 0.000000f, 0.086966f, 0.086961f, 0.086953f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f),
        ),
        Case(
            "shine", PortraitWeights(0f, 0f, 0f, 0f, 0f, 60f),
            abs = floatArrayOf(9.809795f, 9.781208f, 9.507895f),
            pts = floatArrayOf(0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.096709f, -0.094648f, -0.089727f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, 0.000000f, -0.100930f, -0.098509f, -0.092848f, -0.136362f, -0.137990f, -0.136260f),
        ),
        Case(
            "all", PortraitWeights(80f, 50f, 40f, 70f, 30f, 90f),
            abs = floatArrayOf(193.230645f, 215.865190f, 226.418903f),
            pts = floatArrayOf(0.447465f, 0.518388f, 0.442335f, -0.044037f, 0.113361f, 0.048979f, -0.165392f, -0.161169f, -0.150146f, 0.133686f, 0.368733f, 0.324056f, -0.004821f, -0.008620f, -0.009024f, 0.458458f, 0.513898f, 0.483759f, -0.368601f, -0.353238f, -0.323270f, -0.252754f, -0.258659f, -0.256089f),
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
