package app.rawboy.rawvideo

import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Digital zoom of a RAW take: the first pass (raw samples to linear light) draws only the centre `1 / zoom` of the frame,
 * as the viewfinder's does, so everything after it (copies, look, grain, subject tracker) sees what the screen shows.
 */
object RawVideoZoom {
    /** From here on the 2x2 bin of the part shown is too coarse, and it is demosaiced; the viewfinder changes there too. */
    const val DEMOSAIC_FROM = 1.15f

    /** The same while the recorder saves GPU time (a hot phone) or was asked to bin: from here the part shown is small enough. */
    const val DEMOSAIC_FROM_BINNED = 2f

    /** The first pass: its picture's size, and whether it is demosaiced or binned. */
    data class Pass(val width: Int, val height: Int, val demosaic: Boolean)

    /**
     * The first pass for a [fullW] x [fullH] frame (upright) of which the centre 1 / [zoom] is shown. [fullRes]: the file
     * needs the full demosaic without zoom already (4K). [binned]: bin where that will do. [sizedFor]: the zoom the size is
     * for ([Settled]), [zoom] itself unless that is changing. Never more pixels than without zoom, nor than the sensor has there.
     */
    fun pass(fullW: Int, fullH: Int, zoom: Float, fullRes: Boolean, binned: Boolean, sizedFor: Float = zoom): Pass {
        val demosaic = fullRes || zoom > if (binned) DEMOSAIC_FROM_BINNED else DEMOSAIC_FROM
        val z = sizedFor.coerceIn(1f, SIZED_MAX)
        fun side(full: Int): Int {
            val shown = full / z
            val wanted = when {
                fullRes -> shown
                demosaic -> min(shown, full / 2f)
                else -> shown / 2f
            }
            return wanted.roundToInt().coerceIn(MIN_SIDE, full)
        }
        // Without zoom exactly the size there always was.
        if (z == 1f) return Pass(if (fullRes) fullW else fullW / 2, if (fullRes) fullH else fullH / 2, demosaic)
        return Pass(side(fullW), side(fullH), demosaic)
    }

    /**
     * The zoom to size the first pass for: the last one that stayed the same for [FRAMES] frames. A pinch changes it with
     * every frame, and new textures each time would cost the take frames.
     */
    class Settled {
        private var sized = 0f
        private var last = 0f
        private var same = 0

        fun frame(zoom: Float): Float {
            same = if (zoom == last) same + 1 else 0
            last = zoom
            if (sized == 0f || same >= FRAMES) sized = zoom
            return sized
        }
    }

    const val FRAMES = 6
    private const val MIN_SIDE = 16

    /** Beyond this the pass gets no smaller: the ~512 px copies are made from it. */
    private const val SIZED_MAX = 6f
}
