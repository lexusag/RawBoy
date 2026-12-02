import XCTest
@testable import RawBoyEngine

/** Web's faceparser.test.ts, on the Swift port (3-channel colour guided filter + 19-class FaceParser). */
final class FaceParserTests: XCTestCase {
    func testColorGuidedFilterSnapsToIsoluminantEdge() {
        let w = 40, h = 40
        var rgb = [Float](repeating: 0, count: w * h * 3)
        var coarse = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let isSkin = x < 20
                rgb[i * 3] = Float(isSkin ? 210 : 94) / 255
                rgb[i * 3 + 1] = Float(isSkin ? 140 : 173) / 255
                rgb[i * 3 + 2] = Float(isSkin ? 110 : 125) / 255
                coarse[i] = min(1, max(0, Float(23 - x) / 6))
            }
        }
        let refined = Filters.guidedFilterColor(rgb, coarse, w, h, radius: 4, eps: 1e-3)
        XCTAssertGreaterThan(refined[20 * w + 18], 0.85)
        XCTAssertLessThan(refined[20 * w + 21], 0.22)
        XCTAssertGreaterThan(refined[20 * w + 19] - refined[20 * w + 20], 0.55)
    }

    func testLogitsToFaceSkinMaskAndMerge() throws {
        let w = 8, h = 1, C = 19
        var logits = [Float](repeating: -8, count: C * w * h)
        func setStrong(_ x: Int, _ cls: Int) { logits[cls * w * h + x] = 8 }
        setStrong(0, FaceParser.FaceClass.skin)
        setStrong(1, FaceParser.FaceClass.nose)
        setStrong(2, FaceParser.FaceClass.neck)
        setStrong(3, FaceParser.FaceClass.eyeglasses)
        setStrong(4, FaceParser.FaceClass.hair)
        setStrong(5, FaceParser.FaceClass.leftEye)
        setStrong(6, FaceParser.FaceClass.upperLip)
        setStrong(7, FaceParser.FaceClass.background)

        let parsed = FaceParser.logitsToFaceSkinMask(logits, numClasses: C, width: w, height: h)
        XCTAssertGreaterThan(parsed.faceSkin[0], 0.95)
        XCTAssertGreaterThan(parsed.faceSkin[1], 0.95)
        XCTAssertGreaterThan(parsed.neckSkin[2], 0.95)
        for x in [3, 4, 5, 6, 7] {
            XCTAssertLessThan(parsed.faceSkin[x], 0.01)
            XCTAssertLessThan(parsed.neckSkin[x], 0.01)
        }

        let crop = try XCTUnwrap(FaceParser.cropBox(minX: 0.4, minY: 0.3, maxX: 0.6, maxY: 0.5, width: 512, height: 512))
        XCTAssertGreaterThanOrEqual(crop.size, 200)
        XCTAssertLessThanOrEqual(crop.x0 + crop.size, 512)
        XCTAssertLessThanOrEqual(crop.y0 + crop.size, 512)
    }
}
