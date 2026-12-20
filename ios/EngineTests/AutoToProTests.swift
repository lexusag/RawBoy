import XCTest
@testable import RawBoyEngine
import enum RawBoyBrowseKit.XmpSidecar

/** A photo in Auto's batch opened in Pro from the Viewer: Pro's sidecar wins, the Viewer's turn is kept. */
final class AutoToProTests: XCTestCase {
    private func auto() -> DevelopParams {
        var p = DevelopParams()
        p.contrast = 20
        return p
    }

    func testNoSidecarOpensAsAuto() {
        XCTAssertEqual(AutoToPro.initial(auto: auto(), sidecarText: nil, fileOrientation: 1), auto())
    }

    func testSavedEditsWinOverAuto() throws {
        let text = try XmpSidecar.writeDevelop(nil, #"{"format":"rawboy-edit","version":1,"values":{}}"#)
        XCTAssertNil(AutoToPro.initial(auto: auto(), sidecarText: text, fileOrientation: 1))
    }

    func testViewerTurnIsKeptOnTopOfAuto() throws {
        let text = try XmpSidecar.writeOrientation(nil, 6)
        let p = try XCTUnwrap(AutoToPro.initial(auto: auto(), sidecarText: text, fileOrientation: 1))
        XCTAssertEqual(p.contrast, 20)
        XCTAssertEqual(p.rotation, 1)
    }
}
