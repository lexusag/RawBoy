package app.rawboy.color

/**
 * Which of the photo's colour channels the red, green and blue of the picture show: [BGR] puts blue into red and red into
 * blue, the usual start for infrared colour photos. Applied to linear light right after white balance, so greys stay
 * grey and everything later (primaries, saturation, film, LUT) sees the new colours. The channels are sRGB's, as in other
 * photo editors: swapping Rec.2020's turned brown into a teal near the gamut's edge. [key] is stored in presets and
 * edits. Port: ChannelOrder.ts, ChannelOrder.swift.
 */
enum class ChannelOrder(val key: String, val note: String) {
    RGB("rgb", "Channels as shot. BGR swaps red and blue, the usual start for infrared colour."),
    BGR("bgr", "Red and blue swapped."),
    GRB("grb", "Red and green swapped."),
    RBG("rbg", "Green and blue swapped."),
    GBR("gbr", "Red shows green, green shows blue, blue shows red."),
    BRG("brg", "Red shows blue, green shows red, blue shows green.");

    val label: String get() = name

    /** The source channel (0..2) of each output channel. */
    private val sources = IntArray(3) { "rgb".indexOf(key[it]) }

    /** Row-major matrix on linear Rec.2020: the channels change places in linear sRGB. Identity for [RGB]. */
    fun matrix(): DoubleArray {
        if (this == RGB) return Mat3.diagonal(1.0, 1.0, 1.0)
        val swap = DoubleArray(9) { if (it % 3 == sources[it / 3]) 1.0 else 0.0 }
        val toSrgb = PrimariesTrack.REC2020_TO_SRGB
        return Mat3.multiply(Mat3.inverse(toSrgb), Mat3.multiply(swap, toSrgb))
    }

    /**
     * Per-channel values [v] (rgb, anything after that is kept) moved to the channels that end up as red, green and blue:
     * for light added before the channels change places (anamorphic flare, film halation), which has to keep its own colour (nearly: these are Rec.2020's).
     */
    fun before(v: FloatArray): FloatArray {
        if (this == RGB) return v
        val out = v.copyOf()
        for (i in 0..2) out[sources[i]] = v[i]
        return out
    }

    companion object {
        fun fromKey(key: String?): ChannelOrder? = entries.firstOrNull { it.key == key }
    }
}
