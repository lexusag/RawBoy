import Foundation

/**
 * The last step of RawBoy Camera's photo editor: a light grade of the finished picture, over the film, the levels and curves, the
 * light leaks and the effects. It works on the picture's own values (Display P3 with DevelopParams.wideColor), on a photo without a
 * film and on a JPEG just the same. Rendered through a fine table (FinishTable, shaders/finish.glsl) on Metal only so far.
 */
public struct Finish: Equatable, Sendable {
    /** EV around the middle; black stays black and white stays white. */
    public var exposure: Float = 0
    /** -100...100, each of these. */
    public var contrast: Float = 0
    public var warmth: Float = 0
    public var saturation: Float = 0
    /** Its own curve; the levels are left alone. */
    public var tone = Tone.none
    /** The eye: off keeps the values and leaves the picture as it is without them. */
    public var on = true

    public static let none = Finish()
    public static let exposureRange: ClosedRange<Float> = -2...2

    public init() {}

    /** Nothing is set. Switched off with nothing set is no edit either: see [tidy]. */
    public var isEmpty: Bool { exposure == 0 && contrast == 0 && warmth == 0 && saturation == 0 && tone.isIdentity }

    /** Without an eye that is off over nothing. */
    public var tidy: Finish { isEmpty ? .none : self }

    // MARK: - JSON

    /** Only what is set. */
    public func toJson() -> [String: Any] {
        var o: [String: Any] = [:]
        for (k, v) in [("exposure", exposure), ("contrast", contrast), ("warmth", warmth), ("saturation", saturation)] where v != 0 { o[k] = Masks.num(v) }
        if !tone.isIdentity { o["tone"] = tone.toJson() }
        if !on, !o.isEmpty { o["off"] = true }
        return o
    }

    /** Values that are missing or malformed stay unset. */
    public static func parse(_ value: Any?) -> Finish {
        guard let o = value as? [String: Any] else { return .none }
        func number(_ k: String, _ r: ClosedRange<Float>) -> Float {
            guard let n = (o[k] as? NSNumber)?.floatValue, n.isFinite else { return 0 }
            return min(max(n, r.lowerBound), r.upperBound)
        }
        var f = Finish()
        f.exposure = number("exposure", exposureRange)
        f.contrast = number("contrast", -100...100)
        f.warmth = number("warmth", -100...100)
        f.saturation = number("saturation", -100...100)
        f.tone = Tone.parse(o["tone"])
        f.on = !(o["off"] as? Bool ?? false)
        return f.tidy
    }

    // MARK: - The sums

    private static func decode(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
    private static func encode(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055 }

    /** How many stops red goes up, and blue down, at full warmth; then all three so that a grey keeps its light. */
    private static let warmthStops: Float = 0.35

    /** Linear gains of red, green and blue in the darks. */
    func gains() -> [Float] {
        let r = exp2f(warmth / 100 * Self.warmthStops), b = exp2f(-warmth / 100 * Self.warmthStops)
        let g = (1 - 0.2289746 * r - 0.0792869 * b) / 0.6917385  // the luminance of Display P3
        return [r, g, b].map { $0 * exp2f(exposure) }
    }

    /** An encoded value of a channel with [gain] and the contrast. As light grows the gain fades: white stays where it is, nothing is cut. */
    func channel(_ x: Float, gain: Float) -> Float {
        var v = min(max(x, 0), 1)
        if gain != 1 {
            let l = Self.decode(v)
            v = Self.encode(gain * l / (1 + (gain - 1) * l))
        }
        guard contrast != 0 else { return v }
        // Each half bends towards its own end; the middle gets the slope 2^(contrast / 100).
        let s = exp2f(contrast / 100)
        func half(_ t: Float) -> Float { t / (t + s * (1 - t)) }
        return v < 0.5 ? half(2 * v) / 2 : 1 - half(2 * (1 - v)) / 2
    }
}

/** A Finish worked out for the shader: `uFinishTable` and `uFinishParts`. An object of its own, so that a texture is made once for it. */
public final class FinishTable: Sendable {
    /** FINISH_SIZE in shaders/finish.glsl. */
    public static let size = ToneTable.size
    /** Light and warmth, the curve, what the curves of a and b add. */
    public static let rows = 3

    /** RGBA, [size] x [rows]: the channels' values, then the lightness's; in the last row a's and b's moves. */
    let data: [Float]
    /** The first row is there; how much the saturation changes (-1...1); the curve of the channels; the curve of the lightness (+ 2: those of a and b). */
    let parts: [Float]

    /** nil when [finish] changes nothing. */
    public init?(_ finish: Finish) {
        guard finish.on, !finish.isEmpty else { return nil }
        let curves = ToneTable(finish.tone)
        let basic = finish.exposure != 0 || finish.contrast != 0 || finish.warmth != 0
        // A tone without levels has its whole curve in the first row (ToneTable).
        parts = [basic ? 1 : 0, finish.saturation / 100, curves?.parts[0] ?? 0, (curves?.parts[1] ?? 0) + (curves?.parts[3] ?? 0)]
        if parts.allSatisfy({ $0 == 0 }) { return nil }
        let gains = finish.gains()
        var out = [Float](repeating: 0, count: Self.size * Self.rows * 4)
        for i in 0..<Self.size {
            let x = Float(i) / Float(Self.size - 1)
            for k in 0..<3 { out[i * 4 + k] = basic ? finish.channel(x, gain: gains[k]) : x }
            out[i * 4 + 3] = x
            for k in 0..<4 { out[(Self.size + i) * 4 + k] = curves?.data[i * 4 + k] ?? x }
            for k in 0..<2 { out[(2 * Self.size + i) * 4 + k] = curves?.data[(2 * Self.size + i) * 4 + k] ?? 0 }
        }
        data = out
    }
}
