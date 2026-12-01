package app.rawboy.gl

import android.util.Half
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max

/**
 * The viewfinder's small whole-image copy for analysis, made from [ViewfinderRenderer]'s readback
 * (PhotoSession.BASE_MAX_DIMENSION). The renderer makes its own base and bloom textures on the GPU.
 */
class ViewfinderBase(val base: PreviewImage) {
    companion object {
        /** [rgba]: [width] x [height] linear floats, row 0 = top; full* = the raw's upright size. */
        fun from(width: Int, height: Int, rgba: FloatArray, fullWidth: Int, fullHeight: Int): ViewfinderBase {
            val count = width * height
            val out = ByteBuffer.allocateDirect(count * 6).order(ByteOrder.nativeOrder())
            val shorts = out.asShortBuffer()
            var src = 0
            for (i in 0 until count) {
                shorts.put(Half.toHalf(max(0f, rgba[src])))
                shorts.put(Half.toHalf(max(0f, rgba[src + 1])))
                shorts.put(Half.toHalf(max(0f, rgba[src + 2])))
                src += 4
            }
            return ViewfinderBase(PreviewImage(width, height, out, fullWidth, fullHeight))
        }
    }
}
