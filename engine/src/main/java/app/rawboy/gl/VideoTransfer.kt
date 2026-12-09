package app.rawboy.gl

/**
 * How an encoded video's pixels relate to light, for grading a recorded clip: decoded to scene-linear Rec.2020 in the
 * develop's input units (the develop lifts by `ShaderParams.BASE_EXPOSURE_EV`, 0.7 EV, after which 0.18 is middle grey).
 * The order is the shaders' `uTransfer` code ([RawVideoFrameRenderer.renderExternalFrame]).
 */
enum class VideoTransfer(
    /** The clip is on Rec.2020 primaries (else Rec.709 / sRGB, converted to Rec.2020). */
    val rec2020: Boolean,
    /** Gain after the inverse curve, so the transfer's reference grey lands on 0.18. */
    val linearScale: Float,
) {
    /** Ordinary phone or camera video (Rec.709 / sRGB curve): grey decodes to ~0.18, so 2^-0.7 undoes the lift. */
    SDR(rec2020 = false, linearScale = 0.6156f),

    /** HLG HDR video (BT.2100). The inverse OETF puts 18% grey (signal ~0.38) at ~0.048: x3.75 to 0.18, then 2^-0.7. */
    HLG(rec2020 = true, linearScale = 2.3087f),

    /**
     * Apple Log on Rec.2020: RawBoy Video's Log HEVC / AV1 clips, which hold the raw's own units (x the ISP's boost),
     * so they develop exactly like the RAW take would at the same Exposure. Other Apple Log video (an iPhone's) comes
     * out ~0.7 EV brighter; the Exposure slider takes it back.
     */
    APPLE_LOG(rec2020 = true, linearScale = 1f),
}
