import XCTest
@testable import RawBoyEngine

/** AutoAnalysis.redevelop (RawBoy Camera's second pass) gives what analyzing the decoded image again gives. */
final class RedevelopTests: XCTestCase {
    private static let rawDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".raw")

    func testRedevelopMatchesASecondAnalysis() throws {
        let file = Self.rawDir.appendingPathComponent("sim/IMG_0060.DNG")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: file.path), "no \(file.path)")
        let image = try RawImage.open(url: file)
        defer { image.close() }
        let meter = MeterArea.centre(0.5)
        func analyze(_ captureEv: Float) -> Analysis {
            AutoAnalysis.analyze(image, label: "t", noiseIsoScale: 4, fallbackIso: 100, detectSkin: true, meter: meter,
                                 phoneAe: true, captureEv: captureEv, splitLuma: false)
        }
        let again = analyze(-1.3)
        let fast = AutoAnalysis.redevelop(analyze(0), label: "t", noiseIsoScale: 4, meter: meter,
                                          captureEv: -1.3, splitLuma: false)
        XCTAssertEqual(String(describing: fast.autoBase), String(describing: again.autoBase))
        XCTAssertEqual(String(describing: fast.defaults), String(describing: again.defaults))
        XCTAssertEqual(String(describing: fast.stats), String(describing: again.stats))
    }
}
