package app.rawboy.raw

import java.nio.ByteBuffer

/**
 * JNI surface of the long exposure stack (librawboy, see engine/src/main/cpp/long_exposure.h); RawBoy Camera's
 * Long exposure mode. Frames are folded in as they arrive; memory stays at one accumulator.
 */
object LongExposureNative {
    init {
        System.loadLibrary("rawboy")
    }

    /** [lighten]: keep the brightest sample (trails); else the mean (smooth water). */
    @JvmStatic external fun create(width: Int, height: Int, lighten: Boolean): Long

    /**
     * The extended stack: [mode] is `rawboy::LongExposureMode` (0 average, 1 lighten, 2 sigma-clip: a mean of what most
     * frames agree on, ~14 bytes a pixel), [black4] the 2x2 black levels in sensor order (`(y & 1) * 2 + (x & 1)`) or
     * null, [white] the white level, [align] lines each frame up on the first (whole pixels, Bayer-safe). With
     * `align = false` and mode 0 or 1 it is [create]'s stack, byte for byte.
     */
    @JvmStatic external fun createStack(width: Int, height: Int, mode: Int, black4: FloatArray?, white: Float, align: Boolean): Long

    /** Folds in one RAW_SENSOR plane; returns the frames so far. */
    @JvmStatic external fun addFrame(handle: Long, plane: ByteBuffer, width: Int, height: Int, rowStride: Int): Int

    /** The stacked 16-bit samples (a direct buffer valid until [destroy]). Throws if no frame was added. */
    @JvmStatic external fun finish(handle: Long, width: Int, height: Int): ByteBuffer

    @JvmStatic external fun destroy(handle: Long)
}
