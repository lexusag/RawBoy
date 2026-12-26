import XCTest
@testable import RawBoyEngine

final class PhotoMarksTests: XCTestCase {
    private func entry(_ id: String, _ name: String, raw: Bool = false) -> GalleryRawEntry {
        GalleryRawEntry(id: id, displayName: name, dateAddedSeconds: 1, isRaw: raw, isVideo: false, fileExtension: (name as NSString).pathExtension)
    }

    private lazy var items = GalleryPairing.pair([entry("1", "IMG_1-camera.jpg"), entry("2", "IMG_1.dng", raw: true),
                                                  entry("3", "IMG_2-camera.jpg"), entry("4", "IMG_3.dng", raw: true)])
    private func item(_ id: String) -> GalleryItemGroup { items.first { $0.allIds.contains(id) }! }

    func testKeptFilterAndClearing() {
        var m = PhotoMarks()
        XCTAssertEqual(m.filter(items, by: .all).count, 3)
        XCTAssertTrue(m.filter(items, by: .kept).isEmpty)
        m.set(.keep, on: item("1"))
        m.set(.reject, on: item("3"))
        XCTAssertEqual(m.filter(items, by: .kept), [item("1")])
        XCTAssertEqual(m.filter(items, by: .all).count, 3, "a rejected photo stays")
        m.set(nil, on: item("1"))
        XCTAssertNil(m[item("1")])
        XCTAssertTrue(m.filter(items, by: .kept).isEmpty)
    }

    func testAPairKeepsItsMarkWithoutOneOfItsFiles() {
        var m = PhotoMarks()
        m.set(.keep, on: item("1"))
        for left in [entry("1", "IMG_1-camera.jpg"), entry("2", "IMG_1.dng", raw: true)] {
            XCTAssertEqual(m[GalleryPairing.pair([left])[0]], .keep)
        }
    }

    func testFileAndPruning() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rb-marks-\(UUID().uuidString)/marks.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var m = PhotoMarks(url)
        m.set(.keep, on: item("3"))
        m.set(.reject, on: item("4"))
        let day: TimeInterval = 24 * 3600, start = Date(timeIntervalSince1970: 1e9)
        XCTAssertTrue(m.prune(now: start, existing: ["3"]))
        try m.write(url)
        m = PhotoMarks(url)
        XCTAssertFalse(m.prune(now: start + 20 * day, existing: ["3"]))
        XCTAssertEqual(m[item("4")], .reject)
        // Recovered in Photos: the count starts again.
        XCTAssertTrue(m.prune(now: start + 25 * day, existing: ["3", "4"]))
        XCTAssertTrue(m.prune(now: start + 40 * day, existing: ["3"]))
        XCTAssertFalse(m.prune(now: start + 60 * day, existing: ["3"]))
        XCTAssertEqual(m[item("4")], .reject)
        XCTAssertTrue(m.prune(now: start + 71 * day, existing: ["3"]))
        XCTAssertNil(m[item("4")])
        XCTAssertEqual(m[item("3")], .keep)
    }

    /** On a restored phone Photos gives every photo another id: none of the marks is dropped for that. */
    func testMarksOutliveARestoredPhone() {
        var m = PhotoMarks()
        m.set(.keep, on: item("3"))
        m.set(.reject, on: item("4"))
        let day: TimeInterval = 24 * 3600, start = Date(timeIntervalSince1970: 1e9)
        for at in [0, 31, 62] as [Double] { _ = m.prune(now: start + at * day, existing: []) }
        XCTAssertEqual(m[item("3")], .keep)
        XCTAssertEqual(m[item("4")], .reject)
        // One of them is found again and the other deleted later: that one still isn't counted as deleted from the restore on.
        _ = m.prune(now: start + 63 * day, existing: ["3"])
        _ = m.prune(now: start + 95 * day, existing: ["3"])
        XCTAssertEqual(m[item("4")], .reject)
    }
}
