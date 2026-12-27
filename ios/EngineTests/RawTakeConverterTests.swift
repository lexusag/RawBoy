#if os(macOS)
import AVFoundation
import XCTest
@testable import RawBoyEngine

/** RAW takes' lens shading: which gain goes to which colour, and where the recorded frame lies on the map. */
final class RawTakeConverterTests: XCTestCase {
    /** A 3 x 3 map: red, green and blue each 1 in the middle, 2, 3 and 4 around it; the fourth value is always 1. */
    private let map: [Float] = (0..<9).flatMap { $0 == 4 ? [1, 1, 1, 1] : [2, 3, 4, 1] as [Float] }

    private func gain(_ area: RawTakeConverter.ShadingArea, _ u: Double, _ v: Double) -> [Float] {
        map.withUnsafeBufferPointer {
            let g = RawTakeConverter.shadingGain($0.baseAddress!, cols: 3, rows: 3, area: area, u: u, v: v)
            return [g.0, g.1, g.2]
        }
    }

    func testEveryColourHasItsOwnGain() {
        let whole = RawTakeConverter.ShadingArea(sensorWidth: 400, sensorHeight: 300, cropX: 0, cropY: 0, width: 400, height: 300)
        XCTAssertEqual(gain(whole, 0, 0), [2, 3, 4])  // blue came out as 1 here: yellow edges
        XCTAssertEqual(gain(whole, 1, 1), [2, 3, 4])
        XCTAssertEqual(gain(whole, 0.5, 0.5), [1, 1, 1])
    }

    func testACroppedTakeReadsItsOwnPartOfTheMap() {
        let crop = RawTakeConverter.ShadingArea(sensorWidth: 400, sensorHeight: 400, cropX: 0, cropY: 100, width: 400, height: 200)
        XCTAssertEqual(gain(crop, 0.5, 0), [1.5, 2, 2.5])  // halfway between the map's top and its middle
        XCTAssertEqual(gain(crop, 0.5, 0.5), [1, 1, 1])
        XCTAssertEqual(gain(crop, 0.5, 1), [1.5, 2, 2.5])
    }

    func testAHeaderWithoutASensorSizeCountsAsUncropped() {
        let area = RawTakeConverter.ShadingArea(sensorWidth: 0, sensorHeight: 0, cropX: 0, cropY: 0, width: 400, height: 200)
        XCTAssertEqual(gain(area, 0, 0), [2, 3, 4])
    }

    /** Converts real takes: RAWBOY_TAKES = `.rbraw` paths separated by newlines, RAWBOY_TAKES_OUT = the folder for the files. */
    func testConvertTakes() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let takes = env["RAWBOY_TAKES"], let out = env["RAWBOY_TAKES_OUT"] else { throw XCTSkip("RAWBOY_TAKES not set") }
        for path in takes.split(separator: "\n") {
            let take = URL(fileURLWithPath: String(path))
            let output = URL(fileURLWithPath: out).appendingPathComponent(RawTakeConverter.outputURL(for: take).lastPathComponent)
            let start = Date()
            try await RawTakeConverter.convert(take, to: output, progress: { _ in }, isCancelled: { false })
            print("converted \(output.lastPathComponent) in \(Date().timeIntervalSince(start)) s")
            let tracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .video)
            XCTAssertEqual(tracks.count, 1)
            let current = await RawTakeConverter.isCurrent(output)
            XCTAssertTrue(current)
            // A cancelled conversion leaves the file that was there.
            do {
                try await RawTakeConverter.convert(take, to: output, progress: { _ in }, isCancelled: { true })
                XCTFail("not cancelled")
            } catch is CancellationError {}
            let left = await RawTakeConverter.isCurrent(output)
            XCTAssertTrue(left)
        }
    }
}
#endif
