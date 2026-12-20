import XCTest

final class GalleryPairingTests: XCTestCase {
    func testStemMatchesJpegHeicAndDngWithAndWithoutCounters() {
        XCTAssertEqual(GalleryPairing.stem(of: "IMG_20261202_091500-camera.jpg"), "img_20261202_091500")
        XCTAssertEqual(GalleryPairing.stem(of: "IMG_20261202_091500-camera.heic"), "img_20261202_091500")
        XCTAssertEqual(GalleryPairing.stem(of: "IMG_20261202_091500.dng"), "img_20261202_091500")
        XCTAssertEqual(GalleryPairing.stem(of: "IMG_20261202_091500-camera-001.jpg"), "img_20261202_091500-001")
        XCTAssertEqual(GalleryPairing.stem(of: "IMG_20261202_091500-001.dng"), "img_20261202_091500-001")
    }

    func testPairsRawAndPhotoAndSortsNewestFirst() {
        let entries = [
            GalleryRawEntry(id: "1", displayName: "IMG_20261202_091500-camera.jpg", dateAddedSeconds: 100, isRaw: false, isVideo: false, fileExtension: "jpg"),
            GalleryRawEntry(id: "2", displayName: "IMG_20261202_091500.dng", dateAddedSeconds: 101, isRaw: true, isVideo: false, fileExtension: "dng"),
            GalleryRawEntry(id: "3", displayName: "IMG_20261202_091600.dng", dateAddedSeconds: 200, isRaw: true, isVideo: false, fileExtension: "dng"),
            GalleryRawEntry(id: "4", displayName: "VID_20261202_091700-camera.mp4", dateAddedSeconds: 300, isRaw: false, isVideo: true, fileExtension: "mp4", durationSeconds: 12.4),
            GalleryRawEntry(id: "5", displayName: "IMG_20261202_091400-camera.heic", dateAddedSeconds: 50, isRaw: false, isVideo: false, fileExtension: "heic"),
        ]
        let paired = GalleryPairing.pair(entries)
        XCTAssertEqual(paired.count, 4)

        XCTAssertEqual(paired[0].kind, .video)
        XCTAssertEqual(GalleryPairing.badge(for: paired[0]), "VIDEO")
        XCTAssertNil(paired[0].raw)

        XCTAssertEqual(paired[1].kind, .raw)
        XCTAssertEqual(GalleryPairing.badge(for: paired[1]), "RAW")
        XCTAssertEqual(paired[1].allIds, ["3"])

        XCTAssertEqual(paired[2].kind, .rawPlusPhoto)
        XCTAssertEqual(GalleryPairing.badge(for: paired[2]), "RAW+JPG")
        XCTAssertEqual(paired[2].primary.id, "1")
        XCTAssertEqual(paired[2].raw?.id, "2")
        XCTAssertEqual(paired[2].allIds, ["1", "2"])

        XCTAssertEqual(paired[3].kind, .photo)
        XCTAssertEqual(GalleryPairing.badge(for: paired[3]), "HEIC")
    }

    func testFiltersByKind() {
        let entries = [
            GalleryRawEntry(id: "1", displayName: "IMG_1-camera.heic", dateAddedSeconds: 10, isRaw: false, isVideo: false, fileExtension: "heic"),
            GalleryRawEntry(id: "2", displayName: "IMG_1.dng", dateAddedSeconds: 10, isRaw: true, isVideo: false, fileExtension: "dng"),
            GalleryRawEntry(id: "3", displayName: "IMG_2.dng", dateAddedSeconds: 20, isRaw: true, isVideo: false, fileExtension: "dng"),
            GalleryRawEntry(id: "4", displayName: "IMG_3-camera.jpg", dateAddedSeconds: 30, isRaw: false, isVideo: false, fileExtension: "jpg"),
            GalleryRawEntry(id: "5", displayName: "VID_4-camera.mp4", dateAddedSeconds: 40, isRaw: false, isVideo: true, fileExtension: "mp4"),
        ]
        let paired = GalleryPairing.pair(entries)
        XCTAssertEqual(GalleryPairing.filter(paired, by: .all).count, 4)
        XCTAssertEqual(GalleryPairing.filter(paired, by: .photos).count, 2)
        XCTAssertEqual(GalleryPairing.filter(paired, by: .raw).count, 2)
        XCTAssertEqual(GalleryPairing.filter(paired, by: .video).count, 1)
        XCTAssertEqual(GalleryPairing.badge(for: paired[3]), "RAW+HEIC")
    }

    func testOneAssetRawPlusJpegIsAPairByItself() {
        let entries = [
            GalleryRawEntry(id: "1", displayName: "IMG_1-camera.jpg", dateAddedSeconds: 10, isRaw: false, isVideo: false, fileExtension: "jpg",
                            rawAlternate: "IMG_1.dng"),
            GalleryRawEntry(id: "2", displayName: "IMG_2-camera.jpg", dateAddedSeconds: 20, isRaw: false, isVideo: false, fileExtension: "jpg"),
        ]
        let paired = GalleryPairing.pair(entries)
        XCTAssertEqual(paired.count, 2)
        XCTAssertEqual(paired[1].kind, .rawPlusPhoto)
        XCTAssertEqual(GalleryPairing.badge(for: paired[1]), "RAW+JPG")
        XCTAssertEqual(paired[1].raw?.id, "1")
        XCTAssertEqual(paired[1].raw?.displayName, "IMG_1.dng")
        XCTAssertEqual(paired[1].raw?.isRaw, true)
        XCTAssertTrue(paired[1].rawInsidePrimary)
        // One asset: deleting the item deletes it once.
        XCTAssertEqual(paired[1].allIds, ["1"])
        XCTAssertEqual(paired[0].kind, .photo)
        XCTAssertFalse(paired[0].rawInsidePrimary)
        XCTAssertEqual(GalleryPairing.filter(paired, by: .raw).count, 1)
    }

    func testFormatsVideoDurations() {
        XCTAssertEqual(GalleryPairing.formatDuration(0), "0:00")
        XCTAssertEqual(GalleryPairing.formatDuration(5.2), "0:05")
        XCTAssertEqual(GalleryPairing.formatDuration(65), "1:05")
        XCTAssertEqual(GalleryPairing.formatDuration(3723), "1:02:03")
    }

    func testClassifiesStandardVerticalSwipesAndIgnoresHorizontal() {
        XCTAssertEqual(GalleryGestures.classifyVerticalSwipe(dx: 10, dy: 100), .down)
        XCTAssertEqual(GalleryGestures.classifyVerticalSwipe(dx: 5, dy: 40, velocityY: 800), .down)
        XCTAssertEqual(GalleryGestures.classifyVerticalSwipe(dx: -8, dy: -80), .up)
        XCTAssertEqual(GalleryGestures.classifyVerticalSwipe(dx: 0, dy: -30, velocityY: -750), .up)
        XCTAssertEqual(GalleryGestures.classifyVerticalSwipe(dx: 120, dy: 95), .none)
        XCTAssertEqual(GalleryGestures.classifyVerticalSwipe(dx: 2, dy: 30, velocityY: 100), .none)
        XCTAssertEqual(GalleryGestures.dragDownScale(0), 1, accuracy: 1e-4)
        XCTAssertEqual(GalleryGestures.dragDownBackdropAlpha(-20), 1, accuracy: 1e-4)
    }
}
