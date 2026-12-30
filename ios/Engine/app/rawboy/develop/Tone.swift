import CoreGraphics
import Foundation
import os

/** What a levels setting or a curve works on. [luma] is OKLab's lightness: colours keep their hue and most of their colour. */
public enum ToneChannel: String, CaseIterable, Sendable {
    case rgb, luma, red, green, blue
    /** OKLab's a (green to magenta) and b (blue to yellow). They have curves, no levels. */
    case labA = "a", labB = "b"

    /** What Levels are shown for. */
    public static let levels: [ToneChannel] = [.rgb, .luma, .red, .green, .blue]
    public static let rgbCurves: [ToneChannel] = [.rgb, .red, .green, .blue]
    /** [luma] is Lab's L. */
    public static let labCurves: [ToneChannel] = [.luma, .labA, .labB]

    public var isColor: Bool { self == .labA || self == .labB }

    /** A curve without edits. That of a and b has a point on grey (Tone.grey), which only moves up and down. */
    public var identity: [CurvePoint] { isColor ? [CurvePoint(0, 0), CurvePoint(Tone.grey, Tone.grey), CurvePoint(1, 1)] : ToneCurves.identity }
}

/** Levels of one channel on the 0..255 scale: what becomes black and white, the middle as a gamma (over 1 = lighter), and the darkest and lightest value that come out. */
public struct LevelsSetting: Equatable, Sendable {
    public var black: Float = 0
    public var mid: Float = 1
    public var white: Float = 255
    public var outBlack: Float = 0
    public var outWhite: Float = 255

    public static let none = LevelsSetting()
    public static let midRange: ClosedRange<Float> = 0.1...9.99
    /** Closest black and white may come. */
    public static let minGap: Float = 2

    public init(black: Float = 0, mid: Float = 1, white: Float = 255, outBlack: Float = 0, outWhite: Float = 255) {
        self.black = black
        self.mid = mid
        self.white = white
        self.outBlack = outBlack
        self.outWhite = outWhite
    }

    /** [x] and the result are 0..1. */
    public func apply(_ x: Float) -> Float {
        let t = min(max((x * 255 - black) / max(white - black, 1), 0), 1)
        return (outBlack + (mid == 1 ? t : powf(t, 1 / mid)) * (outWhite - outBlack)) / 255
    }

    /** The input value that comes out half way (where the middle handle stands). */
    public var middle: Float { black + powf(0.5, mid) * (white - black) }

    /** The gamma that puts [middle] at [value]. */
    public func mid(at value: Float) -> Float {
        let t = min(max((value - black) / max(white - black, 1), 0.0005), 0.9995)
        return min(max(logf(t) / logf(0.5), Self.midRange.lowerBound), Self.midRange.upperBound)
    }

    fileprivate var json: [Double] { [black, mid, white, outBlack, outWhite].map { Masks.num($0) } }

    fileprivate init?(json: Any?) {
        guard let a = (json as? [Any])?.compactMap({ ($0 as? NSNumber)?.floatValue }), a.count == 5, a.allSatisfy(\.isFinite) else { return nil }
        func byte(_ v: Float) -> Float { min(max(v, 0), 255) }
        self.init(black: byte(a[0]), mid: min(max(a[1], Self.midRange.lowerBound), Self.midRange.upperBound), white: byte(a[2]),
                  outBlack: byte(a[3]), outWhite: byte(a[4]))
        guard white - black >= Self.minGap, outWhite >= outBlack else { return nil }
    }
}

/**
 * Levels and curves of RawBoy Camera's photo editor: after the film or LUT, before the effects, on the finished picture's own
 * values (Display P3 with DevelopParams.wideColor). Levels come first, then the curves; in each the RGB setting, the channels'
 * own, then the lightness, and after the curves' lightness those of OKLab's a and b. Rendered through a fine table (ToneTable, shaders/tone.glsl) on Metal only so far.
 * DevelopParams.curves is the older set, on sRGB values through 33 points, which Pro, Desktop, Android and the web have.
 */
public struct Tone: Equatable, Sendable {
    private var levels = [LevelsSetting](repeating: .none, count: ToneChannel.allCases.count)
    private var curves = ToneChannel.allCases.map(\.identity)

    public static let none = Tone()

    /** Where grey is on the curves of a and b, whose 0..1 stands for -[labRange]..[labRange] (LAB_RANGE in shaders/tone.glsl). */
    public static let grey: Float = 0.5
    /** 100 % of a and b, as CSS has it. */
    public static let labRange: Float = 0.4

    public init() {}

    /** The place of an a or b on its curve. */
    static func place(_ ab: Float) -> Float { min(max(ab / (2 * labRange) + grey, 0), 1) }

    /** The curves of a and b are used: a version of the app without them would show another picture. */
    public var hasLab: Bool { [ToneChannel.labA, .labB].contains { !ToneCurves.isIdentity(self[curve: $0]) } }

    private static func index(_ c: ToneChannel) -> Int {
        switch c {
        case .rgb: 0
        case .luma: 1
        case .red: 2
        case .green: 3
        case .blue: 4
        case .labA: 5
        case .labB: 6
        }
    }

    public subscript(levels c: ToneChannel) -> LevelsSetting {
        get { levels[Self.index(c)] }
        set { levels[Self.index(c)] = newValue }
    }

    /** Points as in ToneCurves, whose rules (order, gaps, the curve between them) hold here too. */
    public subscript(curve c: ToneChannel) -> [CurvePoint] {
        get { curves[Self.index(c)] }
        set { curves[Self.index(c)] = newValue }
    }

    public var isIdentity: Bool { self == .none }

    /** What has been done to the picture by the time [c]'s levels, or its curve, get it: RGB comes first, then the channels, then the lightness, then a and b together. */
    public func before(_ c: ToneChannel, inCurves: Bool) -> Tone {
        let done: [ToneChannel] = switch c {
        case .rgb: []
        case .red, .green, .blue: [.rgb]
        case .luma: [.rgb, .red, .green, .blue]
        case .labA, .labB: ToneChannel.levels
        }
        var t = Tone()
        for d in inCurves ? ToneChannel.allCases : done { t[levels: d] = self[levels: d] }
        if inCurves { for d in done { t[curve: d] = self[curve: d] } }
        return t
    }

    // MARK: - JSON

    /** Only what is set: {"levels": {"rgb": [black, mid, white, outBlack, outWhite]}, "curves": {"luma": [[x, y], ...]}}. */
    public func toJson() -> [String: Any] {
        var l: [String: Any] = [:], c: [String: Any] = [:]
        for ch in ToneChannel.allCases {
            if self[levels: ch] != .none { l[ch.rawValue] = self[levels: ch].json }
            if self[curve: ch] != ch.identity { c[ch.rawValue] = self[curve: ch].map { [Masks.num($0.x), Masks.num($0.y)] } }
        }
        var out: [String: Any] = [:]
        if !l.isEmpty { out["levels"] = l }
        if !c.isEmpty { out["curves"] = c }
        return out
    }

    /** Channels that are missing or malformed stay as they are without edits. */
    public static func parse(_ value: Any?) -> Tone {
        guard let o = value as? [String: Any] else { return .none }
        let l = o["levels"] as? [String: Any], c = o["curves"] as? [String: Any]
        var t = Tone()
        for ch in ToneChannel.allCases {
            if !ch.isColor, let v = LevelsSetting(json: l?[ch.rawValue]) { t[levels: ch] = v }
            guard let v = c?[ch.rawValue], let read = ToneCurves.parse(["rgb": v])?.rgb else { continue }
            // Without its point on grey a curve of a or b is no curve of ours.
            if !ch.isColor || read.contains(where: { $0.x == grey }) { t[curve: ch] = read }
        }
        return t
    }
}

/** A Tone worked out for the shader: `uToneTable`'s rows and `uToneParts`. An object of its own, so that a texture is made once for it. */
public final class ToneTable: Sendable {
    /** TONE_SIZE in shaders/tone.glsl. */
    public static let size = 1024
    /** Rows of one Tone (TONE_ROWS): levels, curves, what the curves of a and b add. */
    public static let rows = 3

    /** RGBA, [size] x [rows]: the channels' values, then the lightness's; in the last row a's and b's moves. */
    let data: [Float]
    let parts: [Float]

    private static let kept = OSAllocatedUnfairLock<[(tone: Tone, table: ToneTable)]>(initialState: [])

    /** The table of [tone], kept from the last draws: of a photo's many layers a drag changes one. */
    public static func of(_ tone: Tone) -> ToneTable? {
        if tone.isIdentity { return nil }
        if let t = kept.withLock({ k in k.first { $0.tone == tone }?.table }) { return t }
        guard let made = ToneTable(tone) else { return nil }
        kept.withLock { k in
            k.insert((tone, made), at: 0)
            if k.count > 2 * Masks.maxLayers { k.removeLast() }
        }
        return made
    }

    /** nil when [tone] changes nothing. */
    public init?(_ tone: Tone) {
        if tone.isIdentity { return nil }
        let color: [ToneChannel] = [.red, .green, .blue]
        let straight: ([CurvePoint]) -> Bool = ToneCurves.isIdentity
        let levels = ([.rgb] + color).contains { tone[levels: $0] != .none }
        let curves = ([.rgb] + color).contains { !straight(tone[curve: $0]) }
        let lightLevels = tone[levels: .luma] != .none, lightCurve = !straight(tone[curve: .luma])
        let labs: [ToneChannel] = [.labA, .labB], bent = labs.map { !straight(tone[curve: $0]) }, lab = bent.contains(true)
        // Without lightness levels between them the channels' two steps are one, and so one lookup.
        let one = !lightLevels
        // The lightness's curve is worked out together with those of a and b.
        let last: Float = (lightCurve ? 1 : 0) + (lab ? 2 : 0)
        parts = one ? [levels || curves ? 1 : 0, lightCurve && !lab ? 1 : 0, 0, lab ? last : 0] : [levels ? 1 : 0, 1, curves ? 1 : 0, last]
        if parts.allSatisfy({ $0 == 0 }) { return nil }

        func curve(_ c: ToneChannel) -> (Float) -> Float {
            let p = tone[curve: c], m = ToneCurves.tangents(p)
            return { ToneCurves.evaluate(p, $0, m) }
        }
        let all = curve(.rgb), own = color.map(curve), light = curve(.luma), ab = labs.map(curve)
        let allLevels = tone[levels: .rgb], ownLevels = color.map { tone[levels: $0] }, lightLevel = tone[levels: .luma]
        var out = [Float](repeating: 0, count: Self.size * Self.rows * 4)
        for i in 0..<Self.size {
            let x = Float(i) / Float(Self.size - 1)
            let leveled = levels ? allLevels.apply(x) : x, curved = curves ? all(x) : x
            let row = i * 4, next = (Self.size + i) * 4
            for k in 0..<3 {
                let l = levels ? ownLevels[k].apply(leveled) : x
                out[row + k] = one && curves ? own[k](all(l)) : l
                out[next + k] = curves ? own[k](curved) : x
            }
            out[row + 3] = one ? light(x) : lightLevel.apply(x)
            out[next + 3] = light(x)
            for k in 0..<2 where bent[k] { out[(2 * Self.size + i) * 4 + k] = ab[k](x) - x }
        }
        data = out
    }
}

/**
 * How a finished picture's values are spread, for the Levels and Curve graphs: [bins] per channel, the lightness as the grey that
 * is as light, RGB as all three together, and OKLab's a and b on their curves' scale. Made from the picture without the tone itself, which is what the graph's lower
 * edge stands for.
 */
public struct ToneHistogram: Sendable {
    public static let bins = 256
    /** Of a and b: a graph shows two fifths of them at a time, and grey has a bin of its own, the middle one. */
    public static let labBins = 641

    private var counts: [[Int]]
    public subscript(_ c: ToneChannel) -> [Int] {
        switch c {
        case .rgb: counts[0]
        case .luma: counts[1]
        case .red: counts[2]
        case .green: counts[3]
        case .blue: counts[4]
        case .labA: counts[5]
        case .labB: counts[6]
        }
    }

    private static let linear: [Float] = (0..<256).map { decode(Float($0) / 255) }
    static func decode(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
    static func encode(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055 }

    /** P3_TO_LMS and SRGB_TO_LMS of shaders/tone.glsl, by rows. */
    static let lmsP3: [SIMD3<Float>] = [SIMD3(0.48137985, 0.46211837, 0.05650178), SIMD3(0.22883194, 0.65321681, 0.11795124), SIMD3(0.08394576, 0.22416527, 0.69188898)]
    static let lmsSrgb: [SIMD3<Float>] = [SIMD3(0.41222147, 0.53633254, 0.05144599), SIMD3(0.21190350, 0.68069955, 0.10739696), SIMD3(0.08830246, 0.28171884, 0.62997870)]

    /** The lightness of an encoded colour, as the encoded grey that is as light (0..255). [p3]: its values are Display P3. */
    public static func light(_ r: Int, _ g: Int, _ b: Int, p3: Bool) -> Float { lab(r, g, b, p3: p3).light }

    /** [light], and OKLab's a and b. */
    static func lab(_ r: Int, _ g: Int, _ b: Int, p3: Bool) -> (light: Float, a: Float, b: Float) {
        if r == g, g == b { return (Float(r), 0, 0) }
        let c = SIMD3(linear[r], linear[g], linear[b]), m = p3 ? lmsP3 : lmsSrgb
        let x = cbrtf((m[0] * c).sum()), y = cbrtf((m[1] * c).sum()), z = cbrtf((m[2] * c).sum())
        let l = 0.2104542553 * x + 0.7936177850 * y - 0.0040720403 * z
        return (encode(l * l * l) * 255, 1.9779984951 * x - 2.4285922050 * y + 0.4505937099 * z, 0.0259040371 * x + 0.7827717662 * y - 0.8086758033 * z)
    }

    public init(_ picture: TonePicture) {
        var c = ToneChannel.allCases.map { [Int](repeating: 0, count: $0.isColor ? Self.labBins : Self.bins) }
        picture.bytes.withUnsafeBufferPointer { px in
            for i in 0..<px.count / 4 {
                let r = Int(px[i * 4]), g = Int(px[i * 4 + 1]), b = Int(px[i * 4 + 2])
                c[2][r] += 1
                c[3][g] += 1
                c[4][b] += 1
                let v = Self.lab(r, g, b, p3: picture.p3)
                c[1][min(max(Int(v.light.rounded()), 0), 255)] += 1
                c[5][Int((Tone.place(v.a) * Float(Self.labBins - 1)).rounded())] += 1
                c[6][Int((Tone.place(v.b) * Float(Self.labBins - 1)).rounded())] += 1
            }
        }
        for i in 0..<Self.bins { c[0][i] = c[2][i] + c[3][i] + c[4][i] }
        counts = c
    }

    /** The values [share] of the pixels lie under and over (0..255). */
    private func ends(_ c: ToneChannel, share: Double) -> (low: Int, high: Int) {
        let a = self[c], cut = Int(Double(a.reduce(0, +)) * share)
        var low = 0, high = Self.bins - 1, n = a[0]
        while low < high, n <= cut {
            low += 1
            n += a[low]
        }
        n = a[high]
        while high > low, n <= cut {
            high -= 1
            n += a[high]
        }
        return (low, high)
    }

    /**
     * AUTO: black and white where the picture's own values begin and end, a thousandth of the pixels left out at each. RGB takes the
     * darkest and the lightest of the three channels, so none of them is cut and no colour shifts. nil: too little to stretch.
     */
    public func auto(_ c: ToneChannel) -> LevelsSetting? {
        let e = (c == .rgb ? [.red, .green, .blue] : [c]).map { ends($0, share: 0.001) }
        guard let low = e.map(\.low).min(), let high = e.map(\.high).max(), high - low >= 24 else { return nil }
        return LevelsSetting(black: Float(low), white: Float(high))
    }
}

/** A small finished picture whose values can be read: for the graphs' histogram and the curve's dropper. */
public struct TonePicture: Sendable {
    public let width: Int
    public let height: Int
    let bytes: [UInt8]
    let p3: Bool

    /** From an 8-bit RGBX image, as ThumbnailRenderer makes them; nil for other layouts. */
    public init?(_ image: CGImage) {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32, let data = image.dataProvider?.data as Data?,
              data.count >= image.bytesPerRow * image.height else { return nil }
        width = image.width
        height = image.height
        p3 = image.colorSpace?.name == CGColorSpace.displayP3
        let (row, w) = (image.bytesPerRow, image.width * 4)
        var px = [UInt8]()
        px.reserveCapacity(w * image.height)
        for y in 0..<image.height { px.append(contentsOf: data[data.startIndex + y * row..<data.startIndex + y * row + w]) }
        bytes = px
    }

    /** The picture's values are Display P3, else sRGB. */
    public var isP3: Bool { p3 }

    /**
     * The mean encoded colour (0..1) of the square of [radius] pixels around a place given in fractions of the picture: what a pick
     * takes, never one pixel.
     */
    public func color(x: Float, y: Float, radius: Int) -> SIMD3<Float> { mean(x: x, y: y, radius: radius) / 255 }

    /** As [color], in 0..255. */
    private func mean(x: Float, y: Float, radius: Int) -> SIMD3<Float> {
        let cx = min(max(Int(x * Float(width)), 0), width - 1), cy = min(max(Int(y * Float(height)), 0), height - 1)
        let r = max(radius, 0)
        var sum = SIMD3<Float>.zero, n: Float = 0
        for j in max(cy - r, 0)...min(cy + r, height - 1) {
            for i in max(cx - r, 0)...min(cx + r, width - 1) {
                let o = (j * width + i) * 4
                sum += SIMD3(Float(bytes[o]), Float(bytes[o + 1]), Float(bytes[o + 2]))
                n += 1
            }
        }
        return sum / n
    }

    /** The value (0..1) [c] has around a place given in fractions of the picture: the mean of 5 x 5 pixels, so that noise doesn't pick it. */
    public func value(_ c: ToneChannel, x: Float, y: Float) -> Float {
        let m = mean(x: x, y: y, radius: 2)
        switch c {
        case .rgb: return (m.x + m.y + m.z) / 765
        case .luma: return ToneHistogram.light(Int(m.x.rounded()), Int(m.y.rounded()), Int(m.z.rounded()), p3: p3) / 255
        case .red: return m.x / 255
        case .green: return m.y / 255
        case .blue: return m.z / 255
        case .labA, .labB:
            let v = ToneHistogram.lab(Int(m.x.rounded()), Int(m.y.rounded()), Int(m.z.rounded()), p3: p3)
            return Tone.place(c == .labA ? v.a : v.b)
        }
    }
}
