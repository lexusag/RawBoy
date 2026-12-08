package app.rawboy.raw

import java.nio.ByteBuffer

/**
 * JNI surface of the burst merge (librawboy, see engine/src/main/cpp/burst_merge.h); RawBoy Camera's burst shots.
 * A worker thread merges each frame as soon as its exposure and the reference's levels are known, then frees it.
 */
object BurstNative {
    init {
        System.loadLibrary("rawboy")
    }

    /**
     * A merger for [width] x [height] Bayer frames. [black]: per 2x2 CFA position, row-major, until [setLevels];
     * frames wait for [setLevels] before they merge. [extendHighlights]: underexposed frames recover clipped reference
     * highlights into a 16-bit linear range ([outputLevels] reports the resulting levels and extra BaselineExposure EV).
     */
    @JvmStatic external fun create(
        width: Int,
        height: Int,
        black: FloatArray,
        white: Float,
        extendHighlights: Boolean = false,
    ): Long

    /** Copies one RAW_SENSOR plane; returns its index (0 = the reference). */
    @JvmStatic external fun addFrame(handle: Long, plane: ByteBuffer, width: Int, height: Int, rowStride: Int): Int

    /** Frame [frame]'s exposure (time x ISO), once its result is in. */
    @JvmStatic external fun setGain(handle: Long, frame: Int, gain: Double)

    /**
     * The reference's black levels (null: keep [create]'s) and noise model: variance = scale x signal + offset in
     * units of the white-black range (0, 0 = estimate from the frames).
     */
    @JvmStatic external fun setLevels(handle: Long, black: FloatArray?, noiseScale: Float, noiseOffset: Float)

    /** Hands over the 2x2 Bayer pattern (0=R, 1=G, 2=B) and camera as-shot neutral point for highlight fallback. */
    @JvmStatic external fun setColor(handle: Long, cfa: IntArray, neutral: FloatArray)

    /** Merges the frames still waiting; the returned direct buffer holds the 16-bit samples until [destroy]. */
    @JvmStatic external fun finish(handle: Long, width: Int, height: Int): ByteBuffer

    /**
     * Output levels of the finished buffer: `[black0, black1, black2, black3, white, extraBaselineEv]`.
     * `extraBaselineEv > 0` when highlight headroom was extended into 16-bit integer DNG space.
     */
    @JvmStatic external fun outputLevels(handle: Long): FloatArray

    /** Mean tile weight of each frame after the reference, 0..1 (how much of it was used). */
    @JvmStatic external fun frameWeights(handle: Long): FloatArray

    /** Most frames that waited at once (copied, not yet merged). */
    @JvmStatic external fun maxQueued(handle: Long): Int

    @JvmStatic external fun destroy(handle: Long)

    // ---- Continuous RAW ring buffer (zero-shutter-lag burst stacking) ----

    /** Allocates a native ring buffer holding up to [capacity] Bayer frames of [width] x [height]. */
    @JvmStatic external fun ringCreate(capacity: Int, width: Int, height: Int): Long

    /** Copies one RAW_SENSOR plane into the oldest slot, tagged with [timestampNs]. */
    @JvmStatic external fun ringPush(handle: Long, plane: ByteBuffer, width: Int, height: Int, rowStride: Int, timestampNs: Long): Boolean

    /** Timestamps currently in the ring, oldest to newest. */
    @JvmStatic external fun ringTimestamps(handle: Long): LongArray

    /**
     * Moves frames matching [orderedTimestamps] (in that order; index 0 = reference) into [mergerHandle] without
     * copying and empties the ring. Returns the timestamps actually moved, in order.
     */
    @JvmStatic external fun ringDrainTo(ringHandle: Long, mergerHandle: Long, orderedTimestamps: LongArray): LongArray

    /**
     * Copies one buffered frame matching [timestampNs] (or the newest when 0) into the direct [dest] buffer without
     * emptying the ring. Returns the copied frame's timestamp, or 0 if unavailable.
     */
    @JvmStatic external fun ringCopyFrame(handle: Long, timestampNs: Long, dest: ByteBuffer): Long

    /** Releases all buffered frames immediately (pause, lens switch, low memory). */
    @JvmStatic external fun ringClear(handle: Long)

    @JvmStatic external fun ringDestroy(handle: Long)

    /**
     * Pins the frame tagged [timestampNs] (the newest when 0 or gone) and returns its samples (packed rows, width × 2
     * bytes each) as a direct buffer over the ring's own memory, its timestamp in [pinnedTs][0]; null when nothing is
     * held. Until [ringUnpin], pushes skip it and drain, clear and destroy wait. For one GL upload at a time.
     */
    @JvmStatic external fun ringPin(handle: Long, timestampNs: Long, pinnedTs: LongArray): ByteBuffer?

    @JvmStatic external fun ringUnpin(handle: Long)
}
