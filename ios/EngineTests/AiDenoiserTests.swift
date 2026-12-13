import XCTest
@testable import RawBoyEngine

final class AiDenoiserTests: XCTestCase {
    func testTileStartsCoverWithMinimumOverlap() {
        XCTAssertEqual(AiDenoiser.tileStarts(size: 400, tile: 512, overlap: 48), [0])
        XCTAssertEqual(AiDenoiser.tileStarts(size: 512, tile: 512, overlap: 48), [0])
        for size in [513, 1000, 1365, 2048, 2560] {
            let starts = AiDenoiser.tileStarts(size: size, tile: 512, overlap: 48)
            XCTAssertEqual(starts.first, 0)
            XCTAssertEqual((starts.last ?? 0) + 512, size)
            for i in 1..<starts.count {
                XCTAssertGreaterThanOrEqual(starts[i - 1] + 512 - starts[i], 48)
            }
        }
    }

    func testFeatherAndReflect() {
        let w = AiDenoiser.feather1D(valid: 512, overlap: 48, rampLeft: true, rampRight: false)
        XCTAssertEqual(w[0], 0.5 / 48, accuracy: 1e-5)
        XCTAssertEqual(w[48], 1)
        XCTAssertEqual(w[511], 1)
        XCTAssertEqual(AiDenoiser.reflectIndex(-1, size: 4), 1)
        XCTAssertEqual(AiDenoiser.reflectIndex(4, size: 4), 2)
    }

    func testBlendHalfRgb() {
        let a: [UInt16] = [Float16(0.2).bitPattern, Float16(0.4).bitPattern, Float16(0.6).bitPattern]
        let b: [UInt16] = [Float16(0.8).bitPattern, Float16(0.4).bitPattern, Float16(0.0).bitPattern]
        XCTAssertEqual(AiDenoiser.blendHalfRgb(a, b, strength: 0), a)
        XCTAssertEqual(AiDenoiser.blendHalfRgb(a, b, strength: 100), b)
        let mid = AiDenoiser.blendHalfRgb(a, b, strength: 50)
        XCTAssertEqual(Float(Float16(bitPattern: mid[0])), 0.5, accuracy: 0.01)
        XCTAssertEqual(Float(Float16(bitPattern: mid[1])), 0.4, accuracy: 0.01)
        XCTAssertEqual(Float(Float16(bitPattern: mid[2])), 0.3, accuracy: 0.01)
    }
}
