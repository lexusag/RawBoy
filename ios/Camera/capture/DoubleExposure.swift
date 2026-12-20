import Foundation
import ImageIO
import RawBoyEngine

/**
 * How the double exposure lays its two shots over each other. Both are 12 MP Bayer raws, perhaps from two lenses,
 * blended in linear light through the shared `HeldBlend` implementation also used by the live viewfinder preview
 * (`ViewfinderRenderer.HeldFrame`).
 */
enum DoubleExposureBlend: String, CaseIterable, Equatable, Sendable {
    /**
     * The mean of the two raws: each shot gives half the light, as two exposures at -1 EV on one frame of film. Bright
     * parts of either picture show through the other.
     */
    case mix
    /**
     * The brighter of the two at every photosite: a dark silhouette against a bright sky fills with the second picture,
     * and the sky stays as it was.
     */
    case lighten
    /**
     * Soft linear-light brightening without clipping: `1 - (1 - a)(1 - b)` (white = 1). Good for lights and
     * silhouettes without blowing out highlights.
     */
    case screen
    /**
     * The darker of the two at every photosite: `min(a, b)`. Good for bright backgrounds such as sky.
     */
    case darken

    /** Shared blend mode used by both the final raw merge and the live viewfinder preview. */
    var heldBlend: HeldBlend {
        switch self {
        case .mix: .mix
        case .lighten: .lighten
        case .screen: .screen
        case .darken: .darken
        }
    }

    /** The blend's short name on the DOUBLE capsule and menu (English; the UI translates it). */
    var titleKey: String {
        switch self {
        case .mix: "Mix"
        case .lighten: "Lighten"
        case .screen: "Screen"
        case .darken: "Darken"
        }
    }

    /** One-line explanation shown under the blend's name in the mode picker menu (English; the UI translates it). */
    var subtitleKey: String {
        switch self {
        case .mix: "Blends both shots evenly"
        case .lighten: "Keeps the brighter pixel"
        case .screen: "Brightens softly, no blown highlights"
        case .darken: "Keeps the darker pixel"
        }
    }

    /** Next blend in order: Mix → Lighten → Screen → Darken → Mix. */
    var next: DoubleExposureBlend {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }

    /**
     * Frames the result is worth for noise (as a merge's effective frames): the mean of two halves the noise's variance,
     * and Screen is close to their sum below the highlights (`a + b - ab`), which gains the same. Lighten and Darken keep
     * one shot's sample at each point.
     */
    var effectiveFrames: Float { self == .mix || self == .screen ? 2 : 1 }

    /** UserDefaults key for the remembered blend mode. */
    static let defaultsKey = "camera.doubleExposureBlend"

    /** A stored name back to the blend; `.mix` for none or an unknown one. */
    static func of(_ raw: String?) -> DoubleExposureBlend { raw.flatMap(DoubleExposureBlend.init(rawValue:)) ?? .mix }

    /**
     * Loads the stored blend when "remember settings" (`rememberLast`) is on; returns the default (`.mix`) when it is
     * off or no valid value is stored.
     */
    static func load(from defaults: UserDefaults = .standard, rememberLast: Bool) -> DoubleExposureBlend {
        guard rememberLast else { return .mix }
        return of(defaults.string(forKey: defaultsKey))
    }

    /** Stores this blend so enabling "remember settings" restores the last choice. */
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/** DOUBLE mode's first shot, held until the second: its DNG and what the saved photo needs from it. */
struct DoubleExposureFirst: Sendable {
    /** The first shot's Bayer DNG; the merged photo keeps its metadata (white balance, lens, orientation, GPS). */
    let dng: Data
    /** The lens it was taken with (`DoubleExposure.lensId`), for the log: the second may come from another. */
    let lens: String
    /** The phone's rotation at the first shot: the second is taken with it, so the photo is turned as composed first. */
    let deviceDegrees: Int
    let iso: Float
    let exposureSeconds: Float
    let compensationEv: Float
}

enum DoubleExposure {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /** Which lens a shot came from. */
    static func lensId(front: Bool, lens: String) -> String { "\(front ? "F" : "B")/\(lens)" }

    /**
     * Lays [second]'s Bayer raw over [first]'s as [blend] says and returns one DNG with [first]'s metadata. Both must be
     * 16-bit single-plane CFA DNGs. A second shot from another lens (another size, colour layout or levels, or turned
     * otherwise) is first laid onto the first's raw grid as composed (`CfaFit`).
     */
    static func merge(first: Data, second: Data, blend: DoubleExposureBlend) throws -> Data {
        let a = try MergedDngWriter.extractStage1(from: first)
        let b = try MergedDngWriter.extractStage1(from: second)
        let ra = cfaRaw(a, orientation: orientation(of: first))
        let rb = cfaRaw(b, orientation: orientation(of: second))
        let secondPixels = CfaFit.closeEnough(ra, rb)
            ? b.pixels : CfaFit.fit(rb, onto: ra)
        let mergedPixels = blend.heldBlend.blendRaw(
            a.pixels,
            secondPixels,
            width: a.width,
            height: a.height,
            black: a.black,
            white: a.white
        )
        guard mergedPixels.count == a.width * a.height else {
            throw Failure(message: "nothing blended")
        }
        return try mergedPixels.withUnsafeBufferPointer { buf in
            try MergedDngWriter.writeMergedCfa(
                referenceDng: first,
                pixels: buf.baseAddress!,
                width: a.width,
                height: a.height,
                effectiveFrames: blend.effectiveFrames
            )
        }
    }

    /** [s] as `CfaFit` reads it. */
    static func cfaRaw(_ s: MergedDngWriter.Stage1, orientation: Int) -> CfaRaw {
        CfaRaw(width: s.width, height: s.height, samples: s.pixels, cfa: s.cfa.map { Int($0) }, black: s.black,
               white: s.white, neutral: s.asShotNeutral, orientation: orientation)
    }

    /** A DNG's EXIF orientation (1-8), 1 when it has none. */
    static func orientation(of dng: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(dng as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let o = props[kCGImagePropertyOrientation] as? Int, (1...8).contains(o)
        else { return 1 }
        return o
    }
}

/**
 Where DOUBLE mode's held first shot sits in the live viewfinder while the second is framed, so the blend the viewfinder
 draws (`ViewfinderRenderer.HeldFrame`) lines up as the saved merge will: both shots turned level by the phone's rotation
 at each, the second's picture centred over the first's and scaled to cover it (`CfaFit`), mirrored back where the
 viewfinder shows a mirror image the photo doesn't keep. Android has the same (`DoubleExposure.kt`); keep the two in step.
 */
enum DoubleExposurePreview {
    /**
     One shot as the viewfinder sees it: its upright (portrait) picture's size, the phone's rotation (degrees clockwise from
     portrait), and whether the viewfinder showed a mirror image the photo doesn't keep (the selfie camera, saved true).
     */
    struct View: Equatable, Sendable {
        let width: Int
        let height: Int
        let deviceDegrees: Int
        let flip: Bool
    }

    /** [d] degrees as clockwise quarter turns, 0-3. */
    private static func quarters(_ d: Int) -> Int { (((d + 45) / 90) % 4 + 4) % 4 }

    /** A point (fractions, y down) of a picture turned clockwise by [k] quarter turns (as `MeterArea.Spot.turned`). */
    private static func turn(_ k: Int, _ x: Float, _ y: Float) -> (Float, Float) {
        switch k {
        case 1: (1 - y, x)
        case 2: (1 - x, 1 - y)
        case 3: (y, 1 - x)
        default: (x, y)
        }
    }

    /**
     The held frame's point (fractions, y down) under each point of the live viewfinder, as an affine map: the held point
     of live point (u, v) is (m[0] + u m[2] + v m[4], m[1] + u m[3] + v m[5]). Points outside 0...1 are parts of the live
     picture the merge crops off (the phone was turned between the shots).
     */
    static func uvMap(first: View, now: View) -> [Float] {
        let k1 = quarters(first.deviceDegrees)
        let k2 = quarters(now.deviceDegrees)
        // Level (photo) sizes of both shots, and the second's scale over the first's (it covers it).
        let w1 = Float(k1 % 2 == 1 ? first.height : first.width)
        let h1 = Float(k1 % 2 == 1 ? first.width : first.height)
        let w2 = Float(k2 % 2 == 1 ? now.height : now.width)
        let h2 = Float(k2 % 2 == 1 ? now.width : now.height)
        let scale = min(w2 / w1, h2 / h1)
        func map(_ u: Float, _ v: Float) -> (Float, Float) {
            let (p2x, p2y) = turn(k2, now.flip ? 1 - u : u, v)
            // The second's level point -> the first's level point (pixels about the centres, then fractions).
            let p1x = ((p2x - 0.5) * w2 / scale) / w1 + 0.5
            let p1y = ((p2y - 0.5) * h2 / scale) / h1 + 0.5
            let (fx, fy) = turn((4 - k1) % 4, p1x, p1y)
            return (first.flip ? 1 - fx : fx, fy)
        }
        let o = map(0, 0)
        let a = map(1, 0)
        let b = map(0, 1)
        return [o.0, o.1, a.0 - o.0, a.1 - o.1, b.0 - o.0, b.1 - o.1]
    }

    /** The held point of live point ([u], [v]) under [m] (`uvMap`). */
    static func apply(_ m: [Float], _ u: Float, _ v: Float) -> (Float, Float) {
        (m[0] + u * m[2] + v * m[4], m[1] + u * m[3] + v * m[5])
    }
}
