import Foundation
import RawBoyEngine
import XCTest

/**
 * Unit tests for the iOS tiered video pipeline (`Camera/capture/VideoFormatSelection.swift`):
 * - Format selection across Pro iPhones (Apple Log), non-Pro 10-bit (HLG BT.2020), and legacy SDR (P3 / sRGB),
 *   including 4K-only Log lenses, stabilization/fps ranking, and Debug tier overrides.
 * - Transfer function & 10-bit `x420` math parity with `Helpers.metal` (Apple Log, HLG, BT.2020/BT.709, DisplayInverse).
 * - "Real camera" video develop policy (no AutoTone pumping, hardware exposure bias residual, decoupled video grain).
 */
final class VideoPipelineTests: XCTestCase {
    private static let fourCC420f: UInt32 = 0x34323066  // '420f' (8-bit full range)
    private static let fourCCX420: UInt32 = VideoFormatCandidate.fourCCX420

    private func candidate(
        index: Int,
        width: Int = 1920,
        height: Int = 1080,
        subType: UInt32,
        spaces: Set<VideoFormatCandidate.ColorSpace>,
        fps: Bool = true,
        stab: Bool = true,
        binned: Bool = false,
        hdr: Bool = false
    ) -> VideoFormatCandidate {
        VideoFormatCandidate(
            index: index,
            width: width,
            height: height,
            mediaSubType: subType,
            colorSpaces: spaces,
            supportsTargetFps: fps,
            supportsStabilization: stab,
            isBinned: binned,
            isVideoHDRSupported: hdr
        )
    }

    // MARK: - VideoFormatSelection

    func testProIphonePrefers1080pAppleLogOver4KLogHlgAndSdr() {
        let formats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB, .p3D65]),
            candidate(index: 1, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.hlgBT2020], hdr: true),
            candidate(index: 2, width: 3840, height: 2160, subType: Self.fourCCX420, spaces: [.hlgBT2020, .appleLog]),
            candidate(index: 3, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.hlgBT2020, .appleLog]),
        ]

        let choice = VideoFormatSelection.choose(candidates: formats, preferredTier: .auto, wantStabilization: true)
        XCTAssertEqual(choice, VideoFormatChoice(formatIndex: 3, tier: .appleLog, colorSpace: .appleLog, isTenBitYuv: true))
    }

    func testFourKOnlyAppleLogWinsOver1080pHlg() {
        let formats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB, .p3D65]),
            candidate(index: 1, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.hlgBT2020], hdr: true),
            candidate(index: 2, width: 3840, height: 2160, subType: Self.fourCCX420, spaces: [.hlgBT2020, .appleLog]),
        ]

        let choice = VideoFormatSelection.choose(candidates: formats, preferredTier: .auto, wantStabilization: true)
        XCTAssertEqual(choice, VideoFormatChoice(formatIndex: 2, tier: .appleLog, colorSpace: .appleLog, isTenBitYuv: true))
    }

    func testNonProIphoneSelects10BitHlgOverSdr() {
        let formats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB, .p3D65]),
            candidate(index: 1, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.hlgBT2020], hdr: true),
            candidate(index: 2, width: 3840, height: 2160, subType: Self.fourCCX420, spaces: [.hlgBT2020], hdr: true),
        ]

        let choice = VideoFormatSelection.choose(candidates: formats, preferredTier: .auto, wantStabilization: true)
        XCTAssertEqual(choice, VideoFormatChoice(formatIndex: 1, tier: .hlg, colorSpace: .hlgBT2020, isTenBitYuv: true))
    }

    func testLegacyIphoneSelectsDisplayP3OverSrgbInSdrTier() {
        let formats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB]),
            candidate(index: 1, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB, .p3D65]),
        ]

        let choice = VideoFormatSelection.choose(candidates: formats, preferredTier: .auto, wantStabilization: true)
        XCTAssertEqual(choice, VideoFormatChoice(formatIndex: 1, tier: .sdr, colorSpace: .p3D65, isTenBitYuv: false))
    }

    func testDebugTierOverridesAndGracefulFallback() {
        let proFormats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB, .p3D65]),
            candidate(index: 1, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.hlgBT2020], hdr: true),
            candidate(index: 2, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.hlgBT2020, .appleLog]),
        ]

        let forcedHlg = VideoFormatSelection.choose(candidates: proFormats, preferredTier: .hlg)
        XCTAssertEqual(forcedHlg?.tier, .hlg)
        XCTAssertEqual(forcedHlg?.colorSpace, .hlgBT2020)
        XCTAssertTrue(forcedHlg?.isTenBitYuv == true)

        let forcedSdr = VideoFormatSelection.choose(candidates: proFormats, preferredTier: .sdr)
        XCTAssertEqual(forcedSdr?.tier, .sdr)
        XCTAssertEqual(forcedSdr?.colorSpace, .p3D65)
        XCTAssertTrue(forcedSdr?.isTenBitYuv == false)

        // Forcing Apple Log on a legacy lens gracefully falls back to SDR instead of failing.
        let legacyFormats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCC420f, spaces: [.sRGB]),
        ]
        let fallback = VideoFormatSelection.choose(candidates: legacyFormats, preferredTier: .appleLog)
        XCTAssertEqual(fallback, VideoFormatChoice(formatIndex: 0, tier: .sdr, colorSpace: .sRGB, isTenBitYuv: false))
    }

    func testPrefersStabilizedAndTargetFpsFormat() {
        let formats = [
            candidate(index: 0, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.appleLog], fps: false, stab: true),
            candidate(index: 1, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.appleLog], fps: true, stab: false),
            candidate(index: 2, width: 1920, height: 1080, subType: Self.fourCCX420, spaces: [.appleLog], fps: true, stab: true),
        ]
        let choice = VideoFormatSelection.choose(candidates: formats, preferredTier: .auto, wantStabilization: true)
        XCTAssertEqual(choice?.formatIndex, 2)
    }

    // MARK: - VideoTransferMath

    func testAppleLogRoundTripAndPhotometricAlignment() {
        for linear in [0.0, 0.005, 0.01, 0.05, 0.18, 0.9, 1.0, 4.0, 12.0] {
            let encoded = VideoTransferMath.appleLogEncode(linear)
            let decoded = VideoTransferMath.appleLogDecode(encoded)
            XCTAssertEqual(decoded, linear, accuracy: 1e-6, "Apple Log roundtrip at \(linear)")
        }
        // 18% middle grey in Apple Log must land on exact 0.18 after RawBoy's +0.7 EV baseExposureEv lift.
        let greyLog = VideoTransferMath.appleLogEncode(0.18)
        let rawUnits = VideoTransferMath.appleLogToRawUnits(greyLog)
        let afterBaseExposure = rawUnits * pow(2.0, VideoTransferMath.baseExposureEv)
        XCTAssertEqual(afterBaseExposure, 0.18, accuracy: 1e-5)
    }

    func testHlgPhotometricAlignmentAndHighlightHeadroom() {
        let diffuseWhiteRaw = VideoTransferMath.hlgToRawUnits(0.75)
        let diffuseWhiteExposed = diffuseWhiteRaw * pow(2.0, VideoTransferMath.baseExposureEv)
        XCTAssertEqual(diffuseWhiteExposed, 1.0, accuracy: 1e-4)

        let peakExposed = VideoTransferMath.hlgToRawUnits(1.0) * pow(2.0, VideoTransferMath.baseExposureEv)
        // HLG preserves ~3.77x (+1.92 stops) of real highlight headroom above diffuse white.
        XCTAssertGreaterThan(peakExposed, 3.7)
        XCTAssertLessThan(peakExposed, 3.85)
    }

    func testX420TenBitUnpackAndPackRoundTrip() {
        let k = 64.0 / 65535.0
        // BT.2020 video-range black (64, 512, 512) and white (940, 512, 512).
        let (r0, g0, b0) = VideoTransferMath.yuv10VideoRangeBT2020ToRgb(
            yUnorm: 64.0 * k, cbUnorm: 512.0 * k, crUnorm: 512.0 * k)
        XCTAssertEqual(r0, 0.0, accuracy: 1e-5)
        XCTAssertEqual(g0, 0.0, accuracy: 1e-5)
        XCTAssertEqual(b0, 0.0, accuracy: 1e-5)

        let (r1, g1, b1) = VideoTransferMath.yuv10VideoRangeBT2020ToRgb(
            yUnorm: 940.0 * k, cbUnorm: 512.0 * k, crUnorm: 512.0 * k)
        XCTAssertEqual(r1, 1.0, accuracy: 1e-5)
        XCTAssertEqual(g1, 1.0, accuracy: 1e-5)
        XCTAssertEqual(b1, 1.0, accuracy: 1e-5)

        // BT.709 RGB -> x420 10-bit packing: black, white, mid-grey.
        let black = VideoTransferMath.rgbBT709ToYuv10VideoRange(r: 0, g: 0, b: 0)
        XCTAssertEqual(black.yUnorm / k, 64.0, accuracy: 1e-4)
        XCTAssertEqual(black.cbUnorm / k, 512.0, accuracy: 1e-4)
        XCTAssertEqual(black.crUnorm / k, 512.0, accuracy: 1e-4)

        let white = VideoTransferMath.rgbBT709ToYuv10VideoRange(r: 1, g: 1, b: 1)
        XCTAssertEqual(white.yUnorm / k, 940.0, accuracy: 1e-4)
        XCTAssertEqual(white.cbUnorm / k, 512.0, accuracy: 1e-4)
        XCTAssertEqual(white.crUnorm / k, 512.0, accuracy: 1e-4)

        let grey = VideoTransferMath.rgbBT709ToYuv10VideoRange(r: 0.5, g: 0.5, b: 0.5)
        XCTAssertEqual(grey.yUnorm / k, 502.0, accuracy: 1e-4)
        XCTAssertEqual(grey.cbUnorm / k, 512.0, accuracy: 1e-4)
        XCTAssertEqual(grey.crUnorm / k, 512.0, accuracy: 1e-4)
    }

    func testInverseAgxSigmoidRoundTrip() {
        for x in stride(from: 0.05, through: 0.95, by: 0.05) {
            let y = VideoTransferMath.agxSigmoid(x)
            let x2 = VideoTransferMath.inverseAgxSigmoid(y)
            XCTAssertEqual(x2, x, accuracy: 1e-4, "inverseAgxSigmoid at \(x)")
        }
    }

    private func sdrShadowsHighlights(_ asShot: DevelopParams) -> Float {
        let p = VideoDevelopPolicy.baseParams(tier: .sdr, asShot: asShot, isFilmLook: false, appliedHardwareBiasEv: 0)
        return p.shadows + p.highlights
    }

    // MARK: - VideoDevelopPolicy

    func testRealCameraVideoDevelopPolicy() {
        var asShot = DevelopParams()
        asShot.temperature = 5200
        asShot.tint = 4

        // Apple Log + Film stock: pure negative->print conversion, no AutoTone pumping.
        let logFilm = VideoDevelopPolicy.baseParams(tier: .appleLog, asShot: asShot, isFilmLook: true, appliedHardwareBiasEv: -1.0)
        XCTAssertFalse(logFilm.displaySource)
        XCTAssertEqual(logFilm.exposure, 1.0 + VideoDevelopPolicy.appleLogExposureOffsetEv, accuracy: 1e-5)
        XCTAssertEqual(logFilm.highlights, VideoDevelopPolicy.toneHighlights)
        XCTAssertEqual(logFilm.shadows, VideoDevelopPolicy.toneShadows)
        XCTAssertEqual(logFilm.contrast, 0)
        XCTAssertEqual(logFilm.saturation, 0)
        XCTAssertEqual(logFilm.denoise, 0)
        XCTAssertEqual(logFilm.colorDenoise, 0)

        // Apple Log + AgX/LUT look: fixed AgX base contrast/saturation, zero dynamic highlights/shadows.
        let logLut = VideoDevelopPolicy.baseParams(tier: .appleLog, asShot: asShot, isFilmLook: false, appliedHardwareBiasEv: 0)
        XCTAssertFalse(logLut.displaySource)
        XCTAssertEqual(logLut.contrast, VideoDevelopPolicy.agxBaseContrast)
        XCTAssertEqual(logLut.saturation, VideoDevelopPolicy.agxBaseSaturation)
        XCTAssertEqual(logLut.exposure, VideoDevelopPolicy.appleLogExposureOffsetEv, accuracy: 1e-5)
        XCTAssertEqual(logLut.highlights, VideoDevelopPolicy.toneHighlights)
        XCTAssertEqual(logLut.shadows, VideoDevelopPolicy.toneShadows)
        XCTAssertEqual(sdrShadowsHighlights(asShot), 0)

        // SDR tier: DisplayInverse with displaySource = true, no double tone-mapping.
        let sdr = VideoDevelopPolicy.baseParams(tier: .sdr, asShot: asShot, isFilmLook: true, appliedHardwareBiasEv: 0.33)
        XCTAssertTrue(sdr.displaySource)
        XCTAssertEqual(sdr.contrast, 0)
        XCTAssertEqual(sdr.saturation, 0)
        XCTAssertEqual(sdr.exposure, -0.33, accuracy: 1e-5)

        // Video grain is decoupled from photo-only ProRAW (3x) and smallExport (1.34x).
        XCTAssertEqual(VideoDevelopPolicy.grainStrength(tier: .appleLog, monoMode: false, filmMono: false), 1.0, accuracy: 1e-5)
        XCTAssertEqual(VideoDevelopPolicy.grainStrength(tier: .sdr, monoMode: false, filmMono: false), 0.6, accuracy: 1e-5)
        XCTAssertGreaterThan(VideoDevelopPolicy.grainStrength(tier: .appleLog, monoMode: true, filmMono: true), 1.5)
    }
}
