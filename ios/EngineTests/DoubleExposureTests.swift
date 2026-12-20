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

    func testRawsOfDifferentSizesAreRefused() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let (first, _, _, _) = pair()
        let (other, _, _, _) = pair(width: 32, height: 32)
        XCTAssertThrowsError(try DoubleExposure.merge(first: first, second: other, blend: .mix))
    }
}
