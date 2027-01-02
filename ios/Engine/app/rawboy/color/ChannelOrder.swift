import Foundation

/**
 * Which of the photo's colour channels the red, green and blue of the picture show (port of color/ChannelOrder.kt): `bgr`
 * puts blue into red and red into blue, the usual start for infrared colour photos. Applied to linear light right
 * after white balance, so greys stay grey and everything later (primaries, saturation, film, LUT) sees the new colours.
 * The channels are sRGB's, as in other photo editors: swapping Rec.2020's turned brown into a teal near the gamut's edge.
 * The key is stored in presets and edits.
 */
public enum ChannelOrder: String, CaseIterable, Sendable {
    case rgb, bgr, grb, rbg, gbr, brg

    /** Stored key (as ChannelOrder.kt / ChannelOrder.ts). */
    public var key: String { rawValue }

    public var label: String { rawValue.uppercased() }

    public var note: String {
        switch self {
        case .rgb: "Channels as shot. BGR swaps red and blue, the usual start for infrared colour."
        case .bgr: "Red and blue swapped."
        case .grb: "Red and green swapped."
        case .rbg: "Green and blue swapped."
        case .gbr: "Red shows green, green shows blue, blue shows red."
        case .brg: "Red shows blue, green shows red, blue shows green."
        }
    }

    /** The source channel (0..2) of each output channel. */
    private var sources: [Int] {
        switch self {
        case .rgb: [0, 1, 2]
        case .bgr: [2, 1, 0]
        case .grb: [1, 0, 2]
        case .rbg: [0, 2, 1]
        case .gbr: [1, 2, 0]
        case .brg: [2, 0, 1]
        }
    }

    /** Row-major matrix on linear Rec.2020: the channels change places in linear sRGB. Identity for `.rgb`. */
    public func matrix() -> [Double] {
        if self == .rgb { return Mat3.diagonal(1, 1, 1) }
        let from = sources
        let swap: [Double] = (0..<9).map { $0 % 3 == from[$0 / 3] ? 1 : 0 }
        let toSrgb = PrimariesTrack.rec2020ToSrgb
        return Mat3.multiply(Mat3.inverse(toSrgb), Mat3.multiply(swap, toSrgb))
    }

    /**
     * Per-channel values [v] (rgb, anything after that is kept) moved to the channels that end up as red, green and blue:
     * for light added before the channels change places (anamorphic flare, film halation), which has to keep its own colour (nearly: these are Rec.2020's).
     */
    public func before(_ v: [Float]) -> [Float] {
        if self == .rgb { return v }
        var out = v
        for (i, s) in sources.enumerated() { out[s] = v[i] }
        return out
    }

    public static func fromKey(_ key: String?) -> ChannelOrder? { key.flatMap { ChannelOrder(rawValue: $0) } }
}
