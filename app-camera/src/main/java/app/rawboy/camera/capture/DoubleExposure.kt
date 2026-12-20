package app.rawboy.camera.capture

/**
 * How the double exposure lays its two shots over each other ([CameraController.captureDoubleFirst], then the second shot's
 * `captureDng(doubleExposure = …)`). Both raws are folded through the long exposure stack (`long_exposure.h`), never
 * aligned: the two pictures are meant to be different. iOS has the same two (`ios/Camera/capture/DoubleExposure.swift`).
 */
enum class DoubleExposureBlend(
    /** `LongExposureNative.create`'s `lighten`: false = the mean of the two raws, true = the brighter sample. */
    val lighten: Boolean,
    /** The blend's name on the capsule (English; the UI translates it). */
    val label: String,
) {
    /**
     * The mean of the two raws: each shot gives half the light, as two exposures at -1 EV on one frame of film. Bright
     * parts of either picture show through the other.
     */
    MIX(lighten = false, label = "Mix"),

    /**
     * The brighter of the two at every photosite: a dark silhouette against a bright sky fills with the second picture,
     * and the sky stays as it was.
     */
    LIGHTEN(lighten = true, label = "Lighten"),
    ;

    /** The other blend: the capsule's tap cycles them. */
    fun next(): DoubleExposureBlend = entries[(ordinal + 1) % entries.size]

    /** Frames the result is worth for noise (as a burst merge's effective frames): the mean of two halves the noise's variance. */
    val effectiveFrames: Float get() = if (lighten) 1f else 2f

    /** For the DNG's description and the log. */
    val logName: String get() = name.lowercase()

    companion object {
        /** A stored name back to the blend; [MIX] for none or an unknown one. */
        fun of(name: String?): DoubleExposureBlend = entries.firstOrNull { it.name == name } ?: MIX
    }
}

/**
 * Whether a held first shot can take a second: the same camera (open id and physical lens) and the same raw size. A
 * lens switch in between ends the double exposure instead (CameraViewModel discards the first shot on a switch).
 */
fun doubleExposureMatches(
    firstCamera: String,
    firstWidth: Int,
    firstHeight: Int,
    secondCamera: String,
    secondWidth: Int,
    secondHeight: Int,
): Boolean = firstCamera == secondCamera && firstWidth == secondWidth && firstHeight == secondHeight
