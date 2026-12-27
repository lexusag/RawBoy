package app.rawboy.retouch

import app.rawboy.gl.PixelRect
import app.rawboy.gl.PreviewImage
import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min

/** log2 gains of linear Rec.2020 for a part of the picture ([rect], in the preview's pixels), three a pixel: what the retouch does to an eye or a mouth. */
internal class RetouchGains(val rect: PixelRect, val width: Int, val height: Int, val data: FloatArray)

/**
 * What the values of Eyes & teeth do, as gains for the retouch map (port of iOS `EyeRetouch.swift`). Everything is held back where it
 * would show: glints and pupils stay, whites never get brighter than the light on the face, and nothing becomes pure grey.
 */
internal object EyeRetouch {
    private val NO_COLOUR = floatArrayOf(1f, 1f, 1f)

    /** Values in 0..1. [skin]: the face's skin ([FaceParts.tone]). */
    fun gains(eye: EyeMasks, image: PreviewImage, skin: FloatArray, whites: Float, light: Float, colour: Float, sharp: Float): RetouchGains? {
        if (maxOf(whites, light, colour, sharp) <= 0) return null
        val m = eye.iris
        val w = m.width
        val h = m.height
        val n = w * h
        val c = FaceCrop.cut(image, m.rect, w, h)
        val y = FloatArray(n) { max(c.light(it), 1e-6f) }
        val iris = m.data
        val white = eye.whites.data
        val out = FloatArray(n * 3)
        if (light > 0 || colour > 0) {
            val inside = (0 until n).filter { iris[it] > 0.7f }.map { y[it] }.sorted()
            // The upper half is the coloured ring: the lower one has the pupil and the lid's shadow.
            val ring = if (inside.isEmpty()) 1f else inside[inside.size * 5 / 8]
            // Fades inwards from its edge: a disc of light would look like a lens.
            val inner = FaceParts.blurred(iris, w, h, max(w / 24, 1))
            for (i in 0 until n) {
                if (iris[i] <= 0) continue
                val r = y[i] / ring
                val on = iris[i] * FaceParts.smoothstep(0.35f, 0.95f, inner[i]) * FaceParts.smoothstep(0.3f, 0.8f, r) * (1 - FaceParts.smoothstep(2f, 4f, r))
                // Brown is strong already: more of it soon glows red.
                val top = max(maxOf(c.rgb[i * 3], c.rgb[i * 3 + 1], c.rgb[i * 3 + 2]), 1e-6f)
                val strong = (1 - minOf(c.rgb[i * 3], c.rgb[i * 3 + 1], c.rgb[i * 3 + 2]) / top).coerceIn(0f, 1f)
                change(out, i, c, y[i], NO_COLOUR, 1 + 0.8f * colour * on * (1 - strong), 0.6f * light * on)
            }
        }
        if (whites > 0) {
            val paper = paper(skin)
            for (i in 0 until n) if (white[i] > 0) pale(out, i, c, y[i], whites * white[i], skin, paper, 0.42f)
        }
        if (sharp > 0) sharpen(out, y, iris, white, w, h, sharp)
        return RetouchGains(m.rect, w, h, out)
    }

    private fun sharpen(out: FloatArray, y: FloatArray, iris: FloatArray, white: FloatArray, w: Int, h: Int, sharp: Float) {
        val n = w * h
        val logs = FloatArray(n) { log2(y[it] + 0.002f) }
        // About a fourteenth of the iris: lashes and the iris's threads, not the shape of the eye.
        val base = FaceParts.blurred(logs, w, h, max(w / 40, 1))
        val whole = FloatArray(n) { min(iris[it] + white[it] * 1.5f, 1f) }
        // What is no larger than the noise of this eye stays as it is: sharpened, a dim eye would turn to grain.
        val fine = FaceParts.blurred(logs, w, h, 1)
        val small = (0 until n).filter { whole[it] > 0.7f }.map { abs(logs[it] - fine[it]) }.sorted()
        val noise = if (small.isEmpty()) 0f else min(small[small.size / 2] / 0.6745f * 2.5f, 0.12f)
        val around = FaceParts.blurred(whole, w, h, max(w / 20, 1))
        for (i in 0 until n) {
            val u = i % w + 0.5f
            val v = i / w + 0.5f
            val edge = FaceParts.smoothstep(0f, w * 0.08f, min(u, w - u)) * FaceParts.smoothstep(0f, h * 0.12f, min(v, h - v))
            val detail = logs[i] - base[i]
            val real = detail - detail.coerceIn(-noise, noise)
            val d = (real * 1.6f * sharp).coerceIn(-0.5f, 0.35f) * FaceParts.smoothstep(0.1f, 0.6f, around[i]) * edge
            for (k in 0 until 3) out[i * 3 + k] += d
        }
    }

    fun teeth(m: MaskPatch, image: PreviewImage, skin: FloatArray, value: Float): RetouchGains? {
        if (value <= 0) return null
        val c = FaceCrop.cut(image, m.rect, m.width, m.height)
        val paper = paper(skin)
        val out = FloatArray(m.data.size * 3)
        for (i in m.data.indices) if (m.data[i] > 0) pale(out, i, c, max(c.light(i), 1e-6f), value * m.data[i], skin, paper, 0.35f)
        return RetouchGains(m.rect, m.width, m.height, out)
    }

    /** Paler and a little lighter, the less so the lighter it is already beside the skin. */
    private fun pale(out: FloatArray, i: Int, c: FacePixels, y: Float, on: Float, skin: FloatArray, white: FloatArray, ev: Float) {
        val room = 1 - FaceParts.smoothstep(1.2f, 3f, y / max(FaceParts.luminance(skin), 1e-6f))
        change(out, i, c, y, white, 1 - 0.55f * on, ev * on * room)
    }

    /** [white]: what has no colour here, at the light 1. */
    private fun change(out: FloatArray, i: Int, c: FacePixels, y: Float, white: FloatArray, saturation: Float, ev: Float) {
        val floor = y * 0.02f
        for (k in 0 until 3) {
            val v = c.rgb[i * 3 + k]
            val w = y * white[k]
            out[i * 3 + k] += log2(max(w + (v - w) * saturation, floor) / max(v, floor)) + ev
        }
    }

    /** White paper in the light on this face, judged by its skin: under a stage's orange lamp a grey eye would look blue. */
    fun paper(skin: FloatArray): FloatArray {
        val l = max(FaceParts.luminance(skin), 1e-6f)
        // Only ever warmer than grey: fair skin says little about cold light.
        val w = FloatArray(3) { (1 + (skin[it] / l / PLAIN[it] - 1) * 0.7f).coerceIn(0.35f, TOP[it]) }
        val lw = FaceParts.luminance(w)
        return FloatArray(3) { w[it] / lw }
    }

    /** Skin in plain light, whoever's: its colour differs far less than its lightness. */
    private val PLAIN = floatArrayOf(1.33f, 0.9f, 0.7f)
    private val TOP = floatArrayOf(1.8f, 1.2f, 1f)
}
