import Foundation
import RawBoyEngine

/**
 * The capture pipeline tier active for iOS video mode: better iPhones use true scene-linear 10-bit capture so the
 * develop shader grades real sensor latitude instead of filtering an 8-bit SDR ISP picture.
 */
enum VideoTier: String, CaseIterable, Sendable {
    /** 10-bit BT.2020 Apple Log (iPhone 15 Pro / 16 Pro / 17 Pro): flat sensor-referred log, minimal ISP sharpening/LTM. */
    case appleLog
    /** 10-bit BT.2020 HLG (iPhone 12+ and non-Pro models): real HDR highlight headroom and wide gamut in 10-bit. */
    case hlg
    /** 8-bit SDR (Display P3 preferred, sRGB fallback): older iPhones or lenses without 10-bit formats. */
    case sdr

    var label: String {
        switch self {
        case .appleLog: "Apple Log"
        case .hlg: "10-bit HLG"
        case .sdr: "SDR"
        }
    }

    /** True when this tier captures 10-bit bi-planar YUV (`kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`). */
    var isTenBitYuv: Bool { self != .sdr }
}

/**
 * User / debug preference for the video capture tier. Release builds always use `.auto`; Debug builds expose a
 * Settings picker so all three tiers can be A/B tested on a single Pro iPhone.
 */
enum VideoTierPreference: String, CaseIterable, Sendable {
    case auto
    case appleLog
    case hlg
    case sdr

    var label: String {
        switch self {
        case .auto: "Auto (best)"
        case .appleLog: "Apple Log"
        case .hlg: "10-bit HLG"
        case .sdr: "SDR"
        }
    }

    /** Ordered tiers to try when negotiating with a lens's supported formats. */
    var fallbackOrder: [VideoTier] {
        switch self {
        case .auto: [.appleLog, .hlg, .sdr]
        case .appleLog: [.appleLog, .hlg, .sdr]
        case .hlg: [.hlg, .sdr]
        case .sdr: [.sdr]
        }
    }
}

/** Supported video frame rates. */
enum VideoFrameRate: Int, CaseIterable, Sendable {
    case fps24 = 24
    case fps30 = 30

    var label: String { "\(rawValue) fps" }
}

/** Pure description of one `AVCaptureDevice.Format` for unit-testable format ranking (no AVFoundation dependency). */
struct VideoFormatCandidate: Equatable, Sendable {
    enum ColorSpace: Hashable, Sendable {
        case sRGB, p3D65, hlgBT2020, appleLog
    }

    let index: Int
    let width: Int
    let height: Int
    /** FourCC media subtype (`x420` for 10-bit 4:2:0 video range, `420f`/`420v` for 8-bit 4:2:0). */
    let mediaSubType: UInt32
    let colorSpaces: Set<ColorSpace>
    let supportsTargetFps: Bool
    let supportsStabilization: Bool
    let isBinned: Bool
    let isVideoHDRSupported: Bool

    /** `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (`'x420'`). */
    static let fourCCX420: UInt32 = 0x78343230

    var longSide: Int { max(width, height) }
    var shortSide: Int { min(width, height) }
    var isTenBitX420: Bool { mediaSubType == Self.fourCCX420 }

    /** Within 2% of 16:9 (1920x1080, 3840x2160, etc.). */
    var isSixteenByNine: Bool {
        guard shortSide > 0 else { return false }
        let ratio = Double(longSide) / Double(shortSide)
        return abs(ratio - 16.0 / 9.0) <= 0.04
    }
}

/** Selected capture format and colour configuration for video mode. */
struct VideoFormatChoice: Equatable, Sendable {
    let formatIndex: Int
    let tier: VideoTier
    let colorSpace: VideoFormatCandidate.ColorSpace
    let isTenBitYuv: Bool
}

/**
 * Picks the best `AVCaptureDevice.Format` and colour space for video mode across iPhone generations and lenses.
 * Prefers Apple Log → 10-bit HLG → SDR (P3 → sRGB), 16:9 at 1080p (falling back to 4K downscaled on GPU if a lens
 * only offers Apple Log / HLG at 4K), target frame rate, and video stabilization compatibility.
 */
enum VideoFormatSelection {
    static let targetLongSide = 1920
    static let targetShortSide = 1080

    static func choose(
        candidates: [VideoFormatCandidate],
        preferredTier: VideoTierPreference = .auto,
        wantStabilization: Bool = true
    ) -> VideoFormatChoice? {
        guard !candidates.isEmpty else { return nil }
        for tier in preferredTier.fallbackOrder {
            if let choice = bestForTier(tier, candidates: candidates, wantStabilization: wantStabilization) {
                return choice
            }
        }
        // Last resort: first candidate in sRGB so the camera never fails to open.
        let fallback = candidates[0]
        let cs: VideoFormatCandidate.ColorSpace = fallback.colorSpaces.contains(.p3D65) ? .p3D65 : .sRGB
        return VideoFormatChoice(formatIndex: fallback.index, tier: .sdr, colorSpace: cs, isTenBitYuv: false)
    }

    private static func bestForTier(
        _ tier: VideoTier,
        candidates: [VideoFormatCandidate],
        wantStabilization: Bool
    ) -> VideoFormatChoice? {
        let matching = candidates.filter { c in
            guard c.shortSide >= targetShortSide else { return false }
            switch tier {
            case .appleLog:
                return c.colorSpaces.contains(.appleLog) && c.isTenBitX420
            case .hlg:
                return c.colorSpaces.contains(.hlgBT2020) && c.isTenBitX420
            case .sdr:
                return !c.isTenBitX420 && (c.colorSpaces.contains(.p3D65) || c.colorSpaces.contains(.sRGB))
            }
        }
        guard !matching.isEmpty else { return nil }

        // Rank descending: higher FormatRank wins.
        let best = matching.max { a, b in
            rank(a, tier: tier, wantStabilization: wantStabilization)
                < rank(b, tier: tier, wantStabilization: wantStabilization)
        }!

        let colorSpace: VideoFormatCandidate.ColorSpace = switch tier {
        case .appleLog: .appleLog
        case .hlg: .hlgBT2020
        case .sdr: best.colorSpaces.contains(.p3D65) ? .p3D65 : .sRGB
        }
        return VideoFormatChoice(
            formatIndex: best.index,
            tier: tier,
            colorSpace: colorSpace,
            isTenBitYuv: tier.isTenBitYuv
        )
    }

    private struct FormatRank: Comparable {
        let fields: [Int]
        static func < (lhs: FormatRank, rhs: FormatRank) -> Bool {
            lhs.fields.lexicographicallyPrecedes(rhs.fields)
        }
    }

    private static func rank(
        _ c: VideoFormatCandidate,
        tier: VideoTier,
        wantStabilization: Bool
    ) -> FormatRank {
        let fpsScore = c.supportsTargetFps ? 1 : 0
        let aspectScore = c.isSixteenByNine ? 1 : 0
        let stabScore = (!wantStabilization || c.supportsStabilization) ? 1 : 0
        // Prefer exact 1080p (lower heat & memory bandwidth), then smallest resolution >= 1080p (e.g. 4K if Log is 4K-only).
        let exact1080 = (c.longSide == targetLongSide && c.shortSide == targetShortSide) ? 1 : 0
        let sizePenalty = -abs(c.longSide - targetLongSide) - abs(c.shortSide - targetShortSide)
        // Prefer Display P3 over sRGB in SDR tier.
        let gamutScore = (tier == .sdr && c.colorSpaces.contains(.p3D65)) ? 1 : 0
        // Prefer non-binned sensor readout when resolution & capabilities tie.
        let binnedScore = c.isBinned ? 0 : 1
        return FormatRank(fields: [fpsScore, aspectScore, stabScore, exact1080, sizePenalty, gamutScore, binnedScore])
    }
}

/**
 * Exact transfer-function and 10-bit YUV conversion constants shared (and kept in step) with `Helpers.metal`.
 * Keeping a pure Swift reference allows unit tests to verify round-trips and photometric alignment offline.
 */
enum VideoTransferMath {
    /** RawBoy's ShaderParams.baseExposureEv (+0.7 EV): linear inputs scaled by 2^-0.7 land on 0.18 grey at Exposure 0. */
    static let baseExposureEv: Double = 0.7
    static let rawUnitScale: Double = pow(2.0, -baseExposureEv)  // 0.61557221

    // Apple Log Profile white paper (2023) constants — keep in step with shaders/film_form.glsl & Helpers.metal.
    static let appleLogR0: Double = -0.05641088
    static let appleLogRt: Double = 0.01
    static let appleLogC: Double = 47.28711236
    static let appleLogB: Double = 0.00964052
    static let appleLogG: Double = 0.08550479
    static let appleLogBeta: Double = 0.69336945
    static let appleLogPt: Double = appleLogC * (appleLogRt - appleLogR0) * (appleLogRt - appleLogR0)

    // ITU-R BT.2100 HLG OETF constants.
    static let hlgA: Double = 0.17883277
    static let hlgB: Double = 0.28466892
    static let hlgC: Double = 0.55991073
    /** Maps HLG diffuse white (E = 0.75, O ≈ 0.264963) to 1.0 after RawBoy's +0.7 EV base lift (raw units = 0.615572). */
    static let hlgRawScale: Double = (1.0 / hlgInverseOetf(0.75)) * rawUnitScale  // 2.323242

    /** Apple Log encode (scene-linear reflectance, 0.18 = middle grey -> [0, 1]). */
    static func appleLogEncode(_ x: Double) -> Double {
        if x < appleLogR0 { return 0 }
        if x < appleLogRt { return appleLogC * (x - appleLogR0) * (x - appleLogR0) }
        return appleLogG * log2(x + appleLogB) + appleLogBeta
    }

    /** Apple Log decode ([0, 1] -> scene-linear reflectance, 0.18 = middle grey). */
    static func appleLogDecode(_ p: Double) -> Double {
        if p <= 0 { return appleLogR0 }
        if p < appleLogPt { return sqrt(p / appleLogC) + appleLogR0 }
        return pow(2.0, (p - appleLogBeta) / appleLogG) - appleLogB
    }

    /** Apple Log -> RawBoy linear Rec.2020 raw units (where Exposure 0 + baseExposureEv 0.7 lands 0.18 on 0.18). */
    static func appleLogToRawUnits(_ p: Double) -> Double {
        max(appleLogDecode(p), 0) * rawUnitScale
    }

    /** HLG inverse OETF ([0, 1] -> [0, 1], diffuse white E=0.75 -> 0.264963). */
    static func hlgInverseOetf(_ e: Double) -> Double {
        let clamped = max(e, 0)
        if clamped <= 0.5 { return (clamped * clamped) / 3.0 }
        return (exp((clamped - hlgC) / hlgA) + hlgB) / 12.0
    }

    /** HLG -> RawBoy linear Rec.2020 raw units. */
    static func hlgToRawUnits(_ e: Double) -> Double {
        hlgInverseOetf(e) * hlgRawScale
    }

    /**
     * Unpacks one CoreVideo `x420` 10-bit video-range pixel (left-aligned in `UInt16`, read as `.r16Unorm` / `.rg16Unorm`)
     * using ITU-R BT.2020 NCL coefficients into non-linear R'G'B'.
     */
    static func yuv10VideoRangeBT2020ToRgb(yUnorm: Double, cbUnorm: Double, crUnorm: Double) -> (Double, Double, Double) {
        let scale = 65535.0 / 64.0
        let y = (yUnorm * scale - 64.0) / 876.0
        let cb = (cbUnorm * scale - 512.0) / 896.0
        let cr = (crUnorm * scale - 512.0) / 896.0
        let r = y + 1.4746 * cr
        let g = y - 0.16455313 * cb - 0.57135313 * cr
        let b = y + 1.8814 * cb
        return (r, g, b)
    }

    /**
     * Packs display-encoded BT.709 R'G'B' [0, 1] into CoreVideo `x420` 10-bit video-range `.r16Unorm` / `.rg16Unorm` values.
     */
    static func rgbBT709ToYuv10VideoRange(r: Double, g: Double, b: Double) -> (yUnorm: Double, cbUnorm: Double, crUnorm: Double) {
        let rc = min(max(r, 0), 1)
        let gc = min(max(g, 0), 1)
        let bc = min(max(b, 0), 1)
        let y = 0.2126 * rc + 0.7152 * gc + 0.0722 * bc
        let cb = -0.11457211 * rc - 0.38542789 * gc + 0.5 * bc
        let cr = 0.5 * rc - 0.45415291 * gc - 0.04584709 * bc
        let invScale = 64.0 / 65535.0
        return (
            yUnorm: (64.0 + 876.0 * y) * invScale,
            cbUnorm: (512.0 + 896.0 * cb) * invScale,
            crUnorm: (512.0 + 896.0 * cr) * invScale
        )
    }

    /** Forward AgX sigmoid polynomial from `shaders/develop.glsl` (keep in step). */
    static func agxSigmoid(_ x: Double) -> Double {
        let x2 = x * x
        let x4 = x2 * x2
        return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
    }

    /** Inverse AgX sigmoid by 16-step bisection, matching `Helpers.metal` for Tier 3 SDR `DisplayInverse`. */
    static func inverseAgxSigmoid(_ y: Double) -> Double {
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<16 {
            let mid = 0.5 * (lo + hi)
            if agxSigmoid(mid) < y { lo = mid } else { hi = mid }
        }
        return 0.5 * (lo + hi)
    }
}

/**
 * Pure "like a real camera" develop policy for iOS video mode:
 * - No per-frame `AutoTone` / `SceneRecognition` pumping (highlights, shadows, dynamic contrast stay steady at 0).
 * - Hardware AE (`exposureTargetBias`) handles the user's Exposure EV slider; only the unapplied residual (e.g. while
 *   AE/WB is locked) is applied in the shader.
 * - Grain is calibrated specifically for 1080p motion video, decoupled from ProRAW's 3x and smallExport's 1.34x boosts.
 */
enum VideoDevelopPolicy {
    /** Fixed AgX base contrast/saturation when a non-Film LUT/Natural look grades scene-linear Apple Log or HLG. */
    static let agxBaseContrast: Float = 15
    static let agxBaseSaturation: Float = 30
    static let baseGrain: Float = 5
    /** Video grain size scale: 1.0 keeps a clean ~1 px grain cell at 1080p (photo mode's 0.5 aliases sub-pixel). */
    static let grainSizeScale: Float = 1.0
    /**
     * Apple Log grey placement. The decode puts scene reflectance 0.18 on AgX's grey pivot, but the iPhone's AE exposes Log
     * footage for a display-referred picture (a face lands near code 0.5, about 0.2 linear, a normal scene's key near 0.15-0.2),
     * while photo mode deliberately meters a key of 0.043 x 2^0.7 = 0.07 ("film looks read better darker", AutoTone) and
     * a face at 0.09 x 1.62 = 0.15. Video at Exposure 0 came out about a stop brighter than the same scene as a photo
     * (white fur and windows clipped on the print). A fixed offset (no pumping) closes that gap; Exposure still adds to it.
     * Estimated from those targets, kept at -1.0 after the owner tried -1.5 on an iPhone 17 Pro.
     */
    static let appleLogExposureOffsetEv: Float = -1.0
    /**
     * Fixed tone softening for Apple Log / HLG (no pumping). Photo mode's AutoTone lifts shadows (0..40) and pulls highlights
     * in (0..-60) per shot; video had both at 0, so on an iPhone 17 Pro the same scene came out with crushed blacks and
     * bright whites (TestFlight, 2026-12-09: lower quartile 21/255 vs the photo's 58, luma std 72 vs 56). A steady, mild
     * version of that, applied before the film/AgX stage.
     */
    static let toneShadows: Float = 30
    static let toneHighlights: Float = -25

    /**
     * Builds the base `DevelopParams` before `CameraSettings.develop(...)` applies the chosen look/stock and controls.
     * - Apple Log / HLG + Film stock: pure zero-contrast/zero-saturation negative→print conversion (exact Apple Log input).
     * - Apple Log / HLG + AgX/LUT look: fixed AgX base (+15 contrast, +30 saturation), zero dynamic pumping.
     * - SDR tier: `displaySource = true` (paired with `DisplayInverse` linearisation), zero double tone-mapping.
     */
    static func baseParams(
        tier: VideoTier,
        asShot: DevelopParams,
        isFilmLook: Bool,
        appliedHardwareBiasEv: Float
    ) -> DevelopParams {
        var p = asShot
        // Hardware AE bias already exposed the sensor at `appliedHardwareBiasEv`; subtract it so CameraSettings.develop's
        // brightness adjustment only applies any residual (0 when unlocked, user trim when AE/WB is locked).
        p.exposure = -appliedHardwareBiasEv + (tier == .appleLog ? appleLogExposureOffsetEv : 0)
        p.highlights = 0
        p.shadows = 0
        p.denoise = 0
        p.colorDenoise = 0
        p.sharpening = 0
        p.skinRetouch = 0
        p.grain = baseGrain

        switch tier {
        case .appleLog, .hlg:
            p.displaySource = false
            p.shadows = toneShadows
            p.highlights = toneHighlights
            p.contrast = isFilmLook ? 0 : agxBaseContrast
            p.saturation = isFilmLook ? 0 : agxBaseSaturation
        case .sdr:
            p.displaySource = true
            p.contrast = 0
            p.saturation = 0
        }
        return p
    }

    /**
     * Video grain strength multiplier: completely independent of photo-only `rawFormat == .proRaw` (3x) and
     * `smallExport` (1.34x). Keeps authentic cinema texture without overwhelming HEVC compression.
     */
    static func grainStrength(tier: VideoTier, monoMode: Bool, filmMono: Bool) -> Float {
        let base: Float = tier == .sdr ? 0.6 : 1.0
        let mono: Float = monoMode ? 1.5 : 1.0
        let extra: Float = filmMono ? 1.2 : 1.0
        return base * mono * extra
    }
}
