package app.rawboy.export

import app.rawboy.develop.Imprint
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * An imprint as a layer: every value of the picture under it becomes `value * mul + add`. That is all a frame or a stamp does (it
 * covers, or adds light), so what it does to black and to white says what it does to any picture. The preview lays it over the
 * photo ([app.rawboy.gl.ImprintPass]); the exports draw the imprint itself, at the file's own size. Port of Swift's
 * `ImprintOverlay.swift`.
 */
class ImprintOverlay(val key: Key) {
    data class Key(
        val imprint: Imprint,
        val monochrome: Boolean,
        /** Of the whole picture as it is exported. */
        val width: Int,
        val height: Int,
    )

    /** The size of the picture it was drawn for: the export's shape. */
    val width: Int
    val height: Int

    /** The part of that picture that isn't left as it was: x, y, width, height; empty when nothing is drawn. */
    var x = 0
        private set
    var y = 0
        private set
    var partWidth = 0
        private set
    var partHeight = 0
        private set

    /** RGB pixels of that part, 8 bits each, in rows without padding. */
    val mul: ByteBuffer
    val add: ByteBuffer

    init {
        val side = if (key.imprint.kind == PhotoFrame.DATE_STAMP) STAMP_SIDE else FRAME_SIDE
        val scale = min(1.0, side.toDouble() / max(max(key.width, key.height), 1))
        val w = max(1, (key.width * scale).roundToInt())
        val h = max(1, (key.height * scale).roundToInt())
        width = w
        height = h
        val black = ShortArray(w * STEP * 3)
        val white = ShortArray(w * STEP * 3)
        val kept = ShortArray(w * STEP * 3)
        fun bands(use: (y: Int, rows: Int) -> Unit) {
            for (y in 0 until h step STEP) {
                val rows = min(STEP, h - y)
                black.fill(0)
                white.fill(-1)
                key.imprint.draw(black, w, h, y, rows, key.monochrome) { kept }
                key.imprint.draw(white, w, h, y, rows, key.monochrome) { kept }
                use(y, rows)
            }
        }
        // Where it is, then what it is: a stamp's corner would otherwise take the memory of the whole picture.
        var left = w
        var right = 0
        var top = h
        var bottom = 0
        bands { y, rows ->
            for (r in 0 until rows) {
                val row = r * w * 3
                var from = 0
                while (from < w * 3 && black[row + from].toInt() == 0 && white[row + from].toInt() == -1) from++
                if (from == w * 3) continue
                var to = w * 3 - 1
                while (black[row + to].toInt() == 0 && white[row + to].toInt() == -1) to--
                left = min(left, from / 3)
                right = max(right, to / 3 + 1)
                top = min(top, y + r)
                bottom = y + r + 1
            }
        }
        if (right > left) {
            x = left
            y = top
            partWidth = right - left
            partHeight = bottom - top
        }
        val size = partWidth * partHeight * 3
        mul = ByteBuffer.allocateDirect(size).order(ByteOrder.nativeOrder())
        add = ByteBuffer.allocateDirect(size).order(ByteOrder.nativeOrder())
        if (size > 0) bands { bandY, rows ->
            for (r in 0 until rows) {
                val at = bandY + r - y
                if (at !in 0 until partHeight) continue
                for (i in 0 until partWidth * 3) {
                    val from = (r * w + x) * 3 + i
                    val b = black[from].toInt() and 0xffff
                    val t = white[from].toInt() and 0xffff
                    mul.put(at * partWidth * 3 + i, to8(max(t - b, 0)))
                    add.put(at * partWidth * 3 + i, to8(b))
                }
            }
        }
    }

    private fun to8(v: Int): Byte = ((v * 255 + 32767) / 65535).toByte()

    companion object {
        /** Long side of the picture a frame is drawn for, and a stamp, which is small and so may be finer. */
        private const val FRAME_SIDE = 2048
        private const val STAMP_SIDE = 4096
        private const val STEP = 64
    }
}
