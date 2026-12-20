package app.rawboy.gl

import java.util.stream.IntStream
import kotlin.math.max
import kotlin.math.min

/**
 * Linear-light blend modes for DOUBLE exposure, shared between the final raw merge (`CameraController.doubleExposureDng`)
 * and the live viewfinder preview ([ViewfinderRenderer.HeldFrame] / `HeldBlendProgram`), so the preview matches the saved
 * result. Mirrors iOS `ios/Engine/app/rawboy/metal/HeldBlend.swift`; keep both in step.
 */
enum class HeldBlend(val id: Int) {
    /** Mean of the two frames: `(a + b) / 2`. */
    MIX(0),

    /** Per-pixel maximum: `max(a, b)`. */
    LIGHTEN(1),

    /** Soft linear-light brightening without clipping: `1 - (1 - a)(1 - b)`, i.e. `a + b - ab`, white at 1. */
    SCREEN(2),

    /** Per-pixel minimum: `min(a, b)`. */
    DARKEN(3),
    ;

    /**
     * Combines two linear-light samples [a] and [b] (normalized: 0 = sensor black, 1 = white).
     * [SCREEN] caps both inputs at 1 (past white `1 - a` would turn negative and invert the other shot), but keeps
     * samples below black: `a + b - ab` is linear in each, so the noise around black still averages out. Clipping it
     * at 0 would lift and tint the deepest shadows, as clipped noise does elsewhere.
     */
    fun apply(a: Float, b: Float): Float = when (this) {
        MIX -> (a + b) * 0.5f
        LIGHTEN -> max(a, b)
        SCREEN -> {
            val ca = min(a, 1f)
            val cb = min(b, 1f)
            1f - (1f - ca) * (1f - cb)
        }
        DARKEN -> min(a, b)
    }

    /**
     * Blends two 16-bit single-plane CFA raw images [a] and [b] (`width * height` unsigned 16-bit samples stored in
     * [ShortArray], already on the same grid and black/white levels) in linear light using [apply].
     */
    fun blendRaw(
        a: ShortArray,
        b: ShortArray,
        width: Int,
        height: Int,
        black: FloatArray,
        white: Float,
    ): ShortArray {
        val count = width * height
        if (width <= 0 || height <= 0 || a.size < count || b.size < count) return ShortArray(0)
        val b0 = if (black.size == 4) black[0] else black.firstOrNull() ?: 0f
        val b1 = if (black.size == 4) black[1] else b0
        val b2 = if (black.size == 4) black[2] else b0
        val b3 = if (black.size == 4) black[3] else b0
        val out = ShortArray(count)
        val bands = max(1, min(64, height / 16))
        IntStream.range(0, bands).parallel().forEach { band ->
            val y0 = band * height / bands
            val y1 = (band + 1) * height / bands
            for (y in y0 until y1) {
                val row = y * width
                val rowBlackEven = if ((y and 1) == 0) b0 else b2
                val rowBlackOdd = if ((y and 1) == 0) b1 else b3
                for (x in 0 until width) {
                    val idx = row + x
                    val siteBlack = if ((x and 1) == 0) rowBlackEven else rowBlackOdd
                    val range = white - siteBlack
                    if (!siteBlack.isFinite() || !range.isFinite() || range <= 0f) {
                        out[idx] = a[idx]
                        continue
                    }
                    val na = ((a[idx].toInt() and 0xFFFF) - siteBlack) / range
                    val nb = ((b[idx].toInt() and 0xFFFF) - siteBlack) / range
                    val blended = siteBlack + apply(na, nb) * range
                    out[idx] = (blended + 0.5f).coerceIn(0f, 65535f).toInt().toShort()
                }
            }
        }
        return out
    }
}
