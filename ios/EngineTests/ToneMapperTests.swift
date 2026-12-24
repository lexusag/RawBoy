import XCTest
@testable import RawBoyEngine

final class ToneMapperTests: XCTestCase {
    /** The keys (stored in presets and edits) and shader ids are the web's (`TONE_MAPPERS`). */
    func testKeysAndShaderIdsMatchTheWeb() {
        XCTAssertEqual(ToneMapper.allCases.map(\.key), ["agx", "filmic", "sigmoid", "aces", "neutral", "gt", "opendrt"])
        XCTAssertEqual(ToneMapper.allCases.map(\.shaderId), [0, 1, 2, 3, 4, 5, 6])
        for t in ToneMapper.allCases { XCTAssertEqual(ToneMapper.fromKey(t.key), t) }
        for removed in ["reinhard", "hable", "lottes"] { XCTAssertNil(ToneMapper.fromKey(removed)) }
    }
}
