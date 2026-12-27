package app.rawboy.camera.timelapse

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * How light a finished photo is, for [SeriesLevel]. Port of iOS `PictureFrame.light`; the tone curve is the inverse of
 * develop.glsl's AgX, as display_inverse.cpp has it (keep in step).
 */
object SeriesLight {
    private const val MIN_EV = -12.47393
    private const val MAX_EV = 4.026069
    private const val BASE_EXPOSURE_EV = 0.7

    /** Display level (0..1, 2.2 encoded) to the scene's light, log2, evenly spaced. */
    private val toScene: DoubleArray by lazy {
        val low = sigmoid(0.0)
        val high = sigmoid(1.0)
        DoubleArray(1024) { i ->
            val y = (i / 1023.0).coerceIn(low, high)
            var a = 0.0
            var b = 1.0
            repeat(40) {
                val mid = (a + b) / 2
                if (sigmoid(mid) < y) a = mid else b = mid
            }
            (a + b) / 2 * (MAX_EV - MIN_EV) + MIN_EV - BASE_EXPOSURE_EV
        }
    }

    private fun sigmoid(x: Double): Double {
        val x2 = x * x
        val x4 = x2 * x2
        return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
    }

    /** log2 of the scene's light behind the sRGB grey [v] (0..1). */
    fun scene(v: Double): Double {
        val light = if (v <= 0.04045) v / 12.92 else ((v + 0.055) / 1.055).pow(2.4)
        val at = light.coerceIn(0.0, 1.0).pow(1 / 2.2) * (toScene.size - 1)
        val i = min(at.toInt(), toScene.size - 2)
        return toScene[i] + (toScene[i + 1] - toScene[i]) * (at - i)
    }

    /**
     * The mean light of the middle tones and lights over a coarse grid of [argb]. Not the darkest 40%, where 8 bits are too
     * few, nor the lightest 10%: a lamp or a passing car is no reason to change the frame. null for a picture too small.
     */
    fun of(argb: IntArray, width: Int, height: Int): Double? {
        val columns = width / CELL
        val rows = height / CELL
        if (columns < 2 || rows < 2) return null
        val cells = DoubleArray(columns * rows)
        for (y in 0 until rows * CELL) for (x in 0 until columns * CELL) {
            val p = argb[y * width + x]
            cells[y / CELL * columns + x / CELL] += 0.2126 * (p shr 16 and 0xff) + 0.7152 * (p shr 8 and 0xff) + 0.0722 * (p and 0xff)
        }
        cells.sort()
        val used = cells.copyOfRange(cells.size * 4 / 10, cells.size * 9 / 10)
        return used.sumOf { scene(it / (CELL * CELL * 255)) } / used.size
    }

    /** The same of a file; null when it can't be read. */
    fun of(file: File): Double? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0) return null
        val options = BitmapFactory.Options().apply {
            inSampleSize = max(1, Integer.highestOneBit(max(bounds.outWidth, bounds.outHeight) / 512))
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val b = BitmapFactory.decodeFile(file.path, options) ?: return null
        val px = IntArray(b.width * b.height)
        b.getPixels(px, 0, b.width, 0, 0, b.width, b.height)
        return of(px, b.width, b.height).also { b.recycle() }
    }

    private const val CELL = 8
}
