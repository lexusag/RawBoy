package app.rawboy.retouch

import app.rawboy.develop.DevelopParams
import app.rawboy.gl.PreviewImage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.hypot

class PortraitRetouchTest {
    private fun floatToHalf(f: Float): Short {
        val bits = f.toRawBits()
        val sign = (bits ushr 16) and 0x8000
        var exp = ((bits ushr 23) and 0xFF) - 127 + 15
        var mant = (bits and 0x007FFFFF) ushr 13
        if (exp <= 0) return sign.toShort()
        if (exp >= 31) return (sign or 0x7C00).toShort()
        return (sign or (exp shl 10) or mant).toShort()
    }

    private fun makePreview(w: Int, h: Int, pixel: (x: Int, y: Int) -> Triple<Float, Float, Float>): PreviewImage {
        val buf = ByteBuffer.allocateDirect(w * h * 6).order(ByteOrder.nativeOrder())
        val sb = buf.asShortBuffer()
        for (y in 0 until h) {
            for (x in 0 until w) {
                val (r, g, b) = pixel(x, y)
                sb.put(floatToHalf(r))
                sb.put(floatToHalf(g))
                sb.put(floatToHalf(b))
            }
        }
        buf.position(0)
        return PreviewImage(w, h, buf, w * 2, h * 2)
    }

    private fun makeSkin(w: Int, h: Int): SkinMask {
        val data = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        val face = FloatArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val inside = hypot((x - w * 0.5f) / (w * 0.35f), (y - h * 0.5f) / (h * 0.4f)) <= 1f
                val v = if (inside) 1f else 0f
                data.put(v)
                face[y * w + x] = v
            }
        }
        data.position(0)
        val shape = FaceShape(
            lowerLidRight = listOf(FaceShape.Point(0.32f, 0.40f), FaceShape.Point(0.42f, 0.41f)),
            lowerLidLeft = listOf(FaceShape.Point(0.68f, 0.40f), FaceShape.Point(0.58f, 0.41f)),
            glabella = FaceShape.Point(0.50f, 0.36f),
            forehead = FaceShape.Point(0.50f, 0.25f),
            nasolabialRight = FaceShape.Point(0.42f, 0.58f),
            nasolabialLeft = FaceShape.Point(0.58f, 0.58f),
            marionetteRight = FaceShape.Point(0.43f, 0.72f),
            marionetteLeft = FaceShape.Point(0.57f, 0.72f),
            width = 0.6f,
        )
        return SkinMask(w, h, data, sigmaPx = 12f, hasSkin = true, faceDiameterPx = w * 1.2f, face = face, faces = listOf(shape))
    }

    @Test
    fun cachedBasisComposesBlemishesRednessAndShineIndependently() {
        val w = 160
        val h = 160
        // Base skin: warm Rec.2020 (0.35, 0.24, 0.17)
        // Pimple (a little darker, and red) at (64, 80), a brown mole at (64, 100), red blotch at (96, 80), specular shine at (80, 56)
        val preview = makePreview(w, h) { x, y ->
            var r = 0.35f
            var g = 0.24f
            var b = 0.17f
            if (x == 64 && y == 80) { r *= 0.97f; g *= 0.75f; b *= 0.78f }
            if (x == 64 && y == 100) { r *= 0.45f; g *= 0.42f; b *= 0.40f }
            val redD = hypot((x - 96).toFloat(), (y - 80).toFloat())
            if (redD <= 7f) {
                val t = 1f - redD / 7f
                r += 0.12f * t
                g -= 0.04f * t
            }
            val shineD = hypot((x - 80).toFloat(), (y - 56).toFloat())
            if (shineD <= 6f) {
                val t = 1f - shineD / 6f
                r += 0.32f * t
                g += 0.32f * t
                b += 0.32f * t
            }
            Triple(r, g, b)
        }
        val skin = makeSkin(w, h)
        val basis = PortraitRetouch.analyze(preview, skin)
        assertNotNull(basis)

        // Zero weights -> zero log2 gains everywhere.
        val zero = PortraitRetouch.compose(basis!!, PortraitWeights.ZERO)
        for (i in 0 until zero.width * zero.height) {
            assertEquals(0f, zero.data[i * 4 + 1], 1e-6f)
            assertEquals(0f, zero.data[i * 4 + 2], 1e-6f)
            assertEquals(0f, zero.data[i * 4 + 3], 1e-6f)
        }

        // Blemishes heals the pimple at (64, 80) and keeps the mole.
        val blem = PortraitRetouch.compose(basis, PortraitWeights(blemishes = 100f))
        val bi = (80 * blem.width + 64) * 4
        assertTrue("Expected positive lift on the pimple, got ${blem.data[bi + 2]}", blem.data[bi + 2] > 0.15f)
        val mi = (100 * blem.width + 64) * 4
        assertTrue("Expected the mole to stay, got ${blem.data[mi + 2]}", blem.data[mi + 2] < 0.1f)

        // Redness reduces R relative to G on the red patch at (96, 80).
        val red = PortraitRetouch.compose(basis, PortraitWeights(redness = 100f))
        val ri = (80 * red.width + 96) * 4
        assertTrue("Expected R gain < G gain on red patch", red.data[ri + 1] < red.data[ri + 2] - 0.01f)

        // Shine attenuates the bright desaturated hot-spot at (80, 56).
        val shine = PortraitRetouch.compose(basis, PortraitWeights(shine = 100f))
        val si = (56 * shine.width + 80) * 4
        assertTrue("Expected negative gain on oily specular shine, got ${shine.data[si + 2]}", shine.data[si + 2] < -0.05f)
    }

    @Test
    fun skinFixHandlesModularAndLegacyMasterCorrectly() {
        val map100 = RetouchMap(2, 2, FloatArray(16), strength = 100f)
        val map40 = RetouchMap(2, 2, FloatArray(16), strength = 40f)
        assertEquals(0f, PortraitRetouch.skinFix(DevelopParams(), map100), 1e-6f)
        assertEquals(1f, PortraitRetouch.skinFix(DevelopParams(retouchRedness = 50f), map100), 1e-6f)
        assertEquals(1.5f, PortraitRetouch.skinFix(DevelopParams(portraitRetouch = 60f), map40), 1e-6f)
        assertTrue(abs(PortraitRetouch.skinFix(DevelopParams(portraitRetouch = 80f), map100) - 1f) < 1e-6f)
    }

    @Test
    fun largeSkinAreaStaysWithinTheWorkBudget() {
        // A close portrait: skin over most of a 2048 x 1365 preview, the face ~750 px wide. At full scale the analysis
        // needed over 512 MB of heap and crashed Android; it must step the work scale down instead.
        val w = 2048
        val h = 1365
        val preview = makePreview(w, h) { x, y -> val v = 0.2f + 0.05f * ((x * 7 + y * 13) % 17) / 17f; Triple(v * 1.2f, v, v * 0.8f) }
        val sw = 512
        val sh = 341
        val data = ByteBuffer.allocateDirect(sw * sh * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        for (y in 0 until sh) for (x in 0 until sw) {
            data.put(if (hypot((x - sw / 2f) / (sw * 0.45f), (y - sh / 2f) / (sh * 0.45f)) <= 1f) 1f else 0f)
        }
        data.position(0)
        val skin = SkinMask(sw, sh, data, sigmaPx = 12f, hasSkin = true, faceDiameterPx = 1500f)
        val basis = PortraitRetouch.analyze(preview, skin)
        assertNotNull(basis)
        basis!!
        assertTrue("work ${basis.w}x${basis.h}", basis.w.toLong() * basis.h <= PortraitRetouch.MAX_WORK_PIXELS)
        val map = PortraitRetouch.compose(basis, PortraitWeights(50f, 50f, 50f, 50f, 50f, 50f))
        assertEquals(basis.mapW * basis.mapH * 4, map.halves.capacity())
    }

    @Test
    fun halfFloatsRoundTrip() {
        for (v in floatArrayOf(0f, -0f, 1f, -1f, 0.5f, 0.1f, -0.65f, 1e-5f, 3e-8f, 65504f, 1e6f, -2.5f)) {
            val back = PortraitRetouch.halfToFloat(PortraitRetouch.floatToHalf(v))
            when {
                abs(v) > 65520f -> assertTrue(back.isInfinite())
                abs(v) < 6.2e-5f -> assertEquals(v, back, 3e-8f)
                else -> assertEquals(v, back, abs(v) / 1024f)
            }
        }
        // Rounds to nearest even: 1 + 1/2048 is halfway between 1 and the next half.
        assertEquals(1f, PortraitRetouch.halfToFloat(PortraitRetouch.floatToHalf(1f + 1f / 2048f)), 0f)
    }
}
