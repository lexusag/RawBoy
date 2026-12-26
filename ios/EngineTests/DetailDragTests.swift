import Metal
import XCTest
@testable import RawBoyEngine

/** What a drag of Noise or of a layer's slider runs again in the photo editor's preview, and that the picture stays the same. */
final class DetailDragTests: XCTestCase {
    private typealias Canvas = StagedDevelopTests.Canvas

    private func params(_ copy: WorkingCopy, _ change: (inout DevelopParams) -> Void) -> ShaderParams {
        var p = StagedDevelopTests.cameraLike(copy.defaults)
        p.film = nil
        change(&p)
        return copy.shaderParams(p, lut: nil, film: nil)
    }

    /** The denoise's working textures stay while Noise is dragged, go once it rests, and leave no mark on the picture. */
    func testNoiseDragKeepsItsTexturesUntilItRests() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        let dragged = Canvas(copy, staged: true, width: 260, height: 200)
        func noise(_ n: Float) -> ShaderParams { params(copy) { $0.denoise = n } }
        for n in [Float(10), 30, 50, 70] {
            dragged.draw(noise(n))
            XCTAssertTrue(dragged.renderer.holdsScratch)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
        XCTAssertFalse(dragged.renderer.holdsScratch)
        dragged.draw(params(copy) { $0.denoise = 70; $0.exposure = 1 })
        XCTAssertFalse(dragged.renderer.holdsScratch, "the light alone makes no new result")
        XCTAssertEqual(dragged.draw(noise(40)), Canvas(copy, staged: true, width: 260, height: 200).draw(noise(40)))
    }
}
