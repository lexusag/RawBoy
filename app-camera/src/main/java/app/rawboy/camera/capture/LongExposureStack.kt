package app.rawboy.camera.capture

/**
 * How a long exposure's frames are folded into one raw ([CameraController.longExposureDng], `long_exposure.h`). Ported
 * from the iPhone's Long exposure presets (`ios/Camera/capture/LongExposurePreset.swift`): the iPhone's Sky is
 * [WATER] here (the same mean; Android picks the length in the duration row), and Android keeps stacking raw frames for every
 * choice (no video route).
 */
enum class LongExposureStack(
    /** `rawboy::LongExposureMode`: 0 Average, 1 Lighten, 2 SigmaClip. */
    val nativeMode: Int,
    /** Longest exposure of one frame; the shorter of this and the sensor's limit is used. */
    val maxFrameNs: Long,
    /** Frames are lined up on the first one (whole-pixel, Bayer-safe), unless the phone is on a tripod. */
    val aligns: Boolean,
    /** Needs ~170 MB at 12 MP (14 bytes a pixel): phones under 6 GB stack as [WATER] instead ([forMemory]). */
    val heavy: Boolean,
    /** The preset's name in LONG mode (English; the UI translates it). */
    val label: String,
    /** The length a newly picked preset brings, one of `CameraSettings.LONG_EXPOSURES` (the iPhone's presets do the same). */
    val defaultSeconds: Int,
) {
    /** The mean of the frames: smooth water and clouds, less noise, like an ND filter. */
    WATER(nativeMode = 0, maxFrameNs = 500_000_000L, aligns = true, heavy = false, label = "Water", defaultSeconds = 5),

    /** The brightest value of every frame: light and star trails. Never aligned, so trails stay where they were drawn. */
    TRAILS(nativeMode = 1, maxFrameNs = 500_000_000L, aligns = false, heavy = false, label = "Trails", defaultSeconds = 30),

    /**
     * A mean that leaves out what crossed the frame in a minority of the frames (people, cars): each pixel keeps the
     * value most frames agree on. Frames of at most 1/4 s, so a passer-by stays distinct from frame to frame.
     */
    REMOVE_PEOPLE(nativeMode = 2, maxFrameNs = 250_000_000L, aligns = true, heavy = true, label = "Remove people", defaultSeconds = 10),

    /** The same outlier-rejecting mean with long frames, for a night scene on a tripod: planes and headlights drop out. */
    NIGHT(nativeMode = 2, maxFrameNs = 500_000_000L, aligns = true, heavy = true, label = "Night", defaultSeconds = 10),
    ;

    /** What a phone without the memory for [heavy] stacks stacks as. */
    fun forMemory(heavyFeatures: Boolean): LongExposureStack = if (heavy && !heavyFeatures) WATER else this

    /** Whether the frames are aligned on this shot: only when the stack aligns and the phone isn't on a tripod. */
    fun alignsWhen(tripod: Boolean): Boolean = aligns && !tripod

    /** Frames a stack of [frames] is worth for noise (as a burst merge's effective frames): a lighten stack keeps each frame's noise. */
    fun effectiveFrames(frames: Int): Float = if (this == TRAILS) 1f else frames.toFloat().coerceIn(1f, 8f)

    /** For the DNG's description and the log. */
    val logName: String get() = name.lowercase()

    companion object {
        /** A stored name back to the stack; [lighten] is the setting from before this choice existed. */
        fun of(name: String?, lighten: Boolean): LongExposureStack =
            name?.let { n -> entries.firstOrNull { it.name == n } } ?: if (lighten) TRAILS else WATER
    }
}
