import Foundation
import XCTest
@testable import RawBoyEngine

/** DOUBLE mode's blends and the merge of two Bayer DNGs into one (`Camera/capture/DoubleExposure.swift`). */
final class DoubleExposureTests: XCTestCase {
    func testBlendsMapToTheStackAndCycle() {
        XCTAssertEqual(DoubleExposureBlend.mix.stackMode, .average)
        XCTAssertEqual(DoubleExposureBlend.lighten.stackMode, .lighten)
        XCTAssertEqual(DoubleExposureBlend.mix.next, .lighten)
        XCTAssertEqual(DoubleExposureBlend.lighten.next, .mix)
        XCTAssertEqual(DoubleExposureBlend.mix.effectiveFrames, 2)
        XCTAssertEqual(DoubleExposureBlend.lighten.effectiveFrames, 1)
    }

    func testStoredNamesComeBackAndUnknownOnesAreMix() {
        for b in DoubleExposureBlend.allCases { XCTAssertEqual(DoubleExposureBlend.of(b.rawValue), b) }
        XCTAssertEqual(DoubleExposureBlend.of(nil), .mix)
        XCTAssertEqual(DoubleExposureBlend.of("screen"), .mix)
    }

    func testLensIdTellsSidesApart() {
        XCTAssertEqual(DoubleExposure.lensId(front: false, lens: "W"), DoubleExposure.lensId(front: false, lens: "W"))
        XCTAssertNotEqual(DoubleExposure.lensId(front: false, lens: "W"), DoubleExposure.lensId(front: true, lens: "W"))
        XCTAssertNotEqual(DoubleExposure.lensId(front: false, lens: "W"), DoubleExposure.lensId(front: false, lens: "UW"))
    }

    private func assertPoint(_ x: Float, _ y: Float, _ p: (Float, Float), line: UInt = #line) {
        XCTAssertEqual(p.0, x, accuracy: 1e-4, line: line)
        XCTAssertEqual(p.1, y, accuracy: 1e-4, line: line)
    }

    /** The viewfinder's DOUBLE preview: the same cases as Android's `DoubleExposureTest`. */
    func testPreviewInPlaceWhenFramedAlike() {
        let v = DoubleExposurePreview.View(width: 3000, height: 4000, deviceDegrees: 0, flip: false)
        assertPoint(0.3, 0.8, DoubleExposurePreview.apply(DoubleExposurePreview.uvMap(first: v, now: v), 0.3, 0.8))
        // Another lens of the same aspect fills the same frame.
        let other = DoubleExposurePreview.View(width: 1500, height: 2000, deviceDegrees: 0, flip: false)
        assertPoint(0.3, 0.8, DoubleExposurePreview.apply(DoubleExposurePreview.uvMap(first: v, now: other), 0.3, 0.8))
        let side = DoubleExposurePreview.View(width: 3000, height: 4000, deviceDegrees: 90, flip: false)
        assertPoint(0.25, 0.6, DoubleExposurePreview.apply(DoubleExposurePreview.uvMap(first: side, now: side), 0.25, 0.6))
    }

    func testPreviewMirrorsASelfieSavedTrueBack() {
        let back = DoubleExposurePreview.View(width: 3000, height: 4000, deviceDegrees: 0, flip: false)
        let selfie = DoubleExposurePreview.View(width: 3000, height: 4000, deviceDegrees: 0, flip: true)
        assertPoint(0.8, 0.3, DoubleExposurePreview.apply(DoubleExposurePreview.uvMap(first: back, now: selfie), 0.2, 0.3))
        assertPoint(0.2, 0.3, DoubleExposurePreview.apply(DoubleExposurePreview.uvMap(first: selfie, now: selfie), 0.2, 0.3))
    }

    func testPreviewTurnsAndCropsWhenThePhoneTurnedBetweenShots() {
        let m = DoubleExposurePreview.uvMap(
            first: .init(width: 1000, height: 1000, deviceDegrees: 0, flip: false),
            now: .init(width: 1000, height: 1000, deviceDegrees: 90, flip: false))
        assertPoint(1, 0, DoubleExposurePreview.apply(m, 0, 0))
        assertPoint(1, 1, DoubleExposurePreview.apply(m, 1, 0))
        assertPoint(0.5, 0.5, DoubleExposurePreview.apply(m, 0.5, 0.5))
        let m2 = DoubleExposurePreview.uvMap(
            first: .init(width: 3000, height: 4000, deviceDegrees: 0, flip: false),
            now: .init(width: 3000, height: 4000, deviceDegrees: 90, flip: false))
        assertPoint(0.5, 0.5, DoubleExposurePreview.apply(m2, 0.5, 0.5))
        XCTAssertGreaterThan(DoubleExposurePreview.apply(m2, 0.5, 0).0, 1)
        XCTAssertLessThan(DoubleExposurePreview.apply(m2, 0.5, 1).0, 0)
        assertPoint(0.5, 1, DoubleExposurePreview.apply(m2, 1, 0.5))
    }

    /** Two synthetic raws: a bright left half on the first, a bright right half on the second. */
    private func pair(width: Int = 64, height: Int = 48) -> (Data, Data, [UInt16], [UInt16]) {
        var a = [UInt16](repeating: 600, count: width * height)
        var b = [UInt16](repeating: 600, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                if x < width / 2 { a[y * width + x] = 3000 } else { b[y * width + x] = 2000 }
            }
        }
        let first = SyntheticBayerDng.build(width: width, height: height, pixels: a, orientation: 6)
        let second = SyntheticBayerDng.build(width: width, height: height, pixels: b, orientation: 1)
        return (first, second, a, b)
    }

    func testMixIsTheMeanOfBothRaws() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let (first, second, a, b) = pair()
        let merged = try DoubleExposure.merge(first: first, second: second, blend: .mix)
        let out = try MergedDngWriter.extractStage1(from: merged)
        XCTAssertEqual(out.width, 64)
        XCTAssertEqual(out.height, 48)
        for i in 0..<a.count {
            XCTAssertEqual(Int(out.pixels[i]), (Int(a[i]) + Int(b[i])) / 2, accuracy: 1)
        }
    }

    func testLightenKeepsTheBrighterSample() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let (first, second, a, b) = pair()
        let merged = try DoubleExposure.merge(first: first, second: second, blend: .lighten)
        let out = try MergedDngWriter.extractStage1(from: merged)
        for i in 0..<a.count {
            XCTAssertEqual(out.pixels[i], max(a[i], b[i]))
        }
    }

    func testTheFirstShotsMetadataIsKept() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let (first, second, _, _) = pair()
        let merged = try DoubleExposure.merge(first: first, second: second, blend: .mix)
        let image = try RawImage.open(data: merged)
        defer { image.close() }
        // The first shot's orientation (6, the second's is 1) turns the 64 x 48 sensor upright: 48 x 64.
        XCTAssertEqual(image.lens.orientation, 6)
        XCTAssertEqual(image.width, 48)
        XCTAssertEqual(image.height, 64)
    }

    func testARawOfAnotherSizeIsFittedOntoTheFirst() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let (first, _, _, _) = pair()
        let (other, _, _, _) = pair(width: 32, height: 32)
        let merged = try DoubleExposure.merge(first: first, second: other, blend: .mix)
        let out = try MergedDngWriter.extractStage1(from: merged)
        XCTAssertEqual(out.width, 64)
        XCTAssertEqual(out.height, 48)
    }

    // MARK: CfaFit (another lens's raw onto the first's grid)

    private func raw(_ w: Int, _ h: Int, orientation: Int = 1, black: Float = 64, white: Float = 1023,
                     neutral: [Float] = [0.5, 1, 0.6], value: (Int, Int) -> Float) -> CfaRaw {
        var s = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { s[y * w + x] = UInt16(black + value(x, y) * (white - black)) } }
        return CfaRaw(width: w, height: h, samples: s, cfa: [0, 1, 1, 2], black: [black, black, black, black],
                      white: white, neutral: neutral, orientation: orientation)
    }

    func testOrientationsGoUprightAndBack() {
        for o in 1...8 {
            let (x, y) = CfaFit.toUpright(o, 0.2, 0.7)
            let (u, v) = CfaFit.fromUpright(o, x, y)
            XCTAssertEqual(u, 0.2, accuracy: 1e-6, "orientation \(o)")
            XCTAssertEqual(v, 0.7, accuracy: 1e-6, "orientation \(o)")
        }
    }

    func testARawOnItselfStaysAsItIs() {
        let a = raw(64, 48) { x, _ in Float(x) / 64 * 0.8 }
        let out = CfaFit.fit(a, onto: a)
        for y in 4..<44 { for x in 4..<60 {
            XCTAssertEqual(Float(out[y * 64 + x]), Float(a.samples[y * 64 + x]), accuracy: 1.5)
        } }
    }

    func testLevelsAndGreyMoveFromOneCameraToTheOther() {
        let src = raw(40, 30, black: 256, white: 4095, neutral: [0.4, 1, 0.7]) { x, y in
            let c = [[0, 1], [1, 2]][y & 1][x & 1]
            return 0.3 * [0.4, 1, 0.7][c]
        }
        let dst = raw(40, 30, black: 64, white: 1023, neutral: [0.6, 1, 0.5]) { _, _ in 0 }
        let out = CfaFit.fit(src, onto: dst)
        let r = (Float(out[10 * 40 + 10]) - 64) / (1023 - 64)
        let g = (Float(out[10 * 40 + 11]) - 64) / (1023 - 64)
        let b = (Float(out[11 * 40 + 11]) - 64) / (1023 - 64)
        XCTAssertEqual(g, 0.3, accuracy: 0.01)
        XCTAssertEqual(r / g, 0.6, accuracy: 0.03)
        XCTAssertEqual(b / g, 0.5, accuracy: 0.03)
    }

    func testASmallWhiteBalanceDriftSkipsTheResample() {
        let a = raw(40, 30, neutral: [0.5, 1, 0.6]) { _, _ in 0.2 }
        XCTAssertTrue(CfaFit.closeEnough(a, raw(40, 30, black: 64.5, neutral: [0.505, 1, 0.595]) { _, _ in 0.2 }))
        XCTAssertFalse(CfaFit.closeEnough(a, raw(40, 30, neutral: [0.55, 1, 0.6]) { _, _ in 0.2 }))
        XCTAssertFalse(CfaFit.closeEnough(a, raw(40, 30, black: 70, neutral: [0.5, 1, 0.6]) { _, _ in 0.2 }))
        XCTAssertFalse(CfaFit.closeEnough(a, raw(40, 30, orientation: 6, neutral: [0.5, 1, 0.6]) { _, _ in 0.2 }))
    }

    func testClippedHighlightsStayClipped() {
        let src = raw(40, 30, neutral: [0.4, 1, 0.7]) { _, _ in 1 }
        let dst = raw(40, 30, neutral: [0.6, 1, 0.5]) { _, _ in 0 }
        let out = CfaFit.fit(src, onto: dst)
        XCTAssertEqual(out[10 * 40 + 10], 1023)
        XCTAssertEqual(out[11 * 40 + 11], 1023)
    }

    func testATurnedRawLandsWhereItShowedUpright() {
        // Upright, both show a bright top half. The source is stored turned (6): its sensor x runs down the upright picture.
        let src = raw(48, 64, orientation: 6) { x, _ in x < 24 ? 0.8 : 0.1 }
        let dst = raw(64, 48) { _, _ in 0 }
        let out = CfaFit.fit(src, onto: dst)
        let top = (Float(out[6 * 64 + 32]) - 64) / (1023 - 64)
        let bottom = (Float(out[40 * 64 + 32]) - 64) / (1023 - 64)
        XCTAssertGreaterThan(top, 0.5)
        XCTAssertLessThan(bottom, 0.3)
    }
}
