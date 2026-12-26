import CoreGraphics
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
        XCTAssertEqual(GalleryPairing.files(of: paired[0], raw: false), ["VIDEO"])
        XCTAssertNil(paired[0].raw)

        XCTAssertEqual(paired[1].kind, .raw)
        XCTAssertEqual(GalleryPairing.files(of: paired[1], raw: false), ["RAW"])
        XCTAssertEqual(paired[1].allIds, ["3"])

        XCTAssertEqual(paired[2].kind, .rawPlusPhoto)
        XCTAssertEqual(GalleryPairing.files(of: paired[2], raw: false), ["JPEG", "RAW"])
        XCTAssertEqual(GalleryPairing.files(of: paired[2], raw: true), ["RAW", "JPEG"], "the one on screen first")
        XCTAssertEqual(paired[2].primary.id, "1")
        XCTAssertEqual(paired[2].raw?.id, "2")
        XCTAssertEqual(paired[2].allIds, ["1", "2"])

        XCTAssertEqual(paired[3].kind, .photo)
        XCTAssertEqual(GalleryPairing.files(of: paired[3], raw: false), ["HEIC"])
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
        XCTAssertEqual(GalleryPairing.files(of: paired[3], raw: false), ["HEIC", "RAW"])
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
        XCTAssertEqual(GalleryPairing.files(of: paired[1], raw: false), ["JPEG", "RAW"])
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

    // MARK: - Which resource of an asset is its picture

    private func res(_ kind: GalleryResourceKind, _ name: String) -> GalleryResource {
        GalleryResource(kind: kind, filename: name)
    }

    func testPairPicksTheJpegWhateverTheResourceOrder() {
        let jpegFirst = [res(.photo, "IMG_1-camera.jpg"), res(.alternatePhoto, "IMG_1.dng")]
        let dngFirst = [res(.alternatePhoto, "IMG_1.dng"), res(.photo, "IMG_1-camera.jpg")]
        let picked1 = GalleryResources.pick(jpegFirst)
        XCTAssertEqual(picked1.main, 0)
        XCTAssertEqual(picked1.rawAlternate, 1)
        let picked2 = GalleryResources.pick(dngFirst)
        XCTAssertEqual(picked2.main, 1, "the DNG alternate listed first must not become the picture")
        XCTAssertEqual(picked2.rawAlternate, 0)
        XCTAssertEqual(dngFirst[picked2.main!].filename, "IMG_1-camera.jpg")
    }

    func testPairPicksThePhotoOverOtherResourcesListedFirst() {
        let list = [res(.other, "adjustments.plist"), res(.fullSizePhoto, "FullSizeRender.jpg"),
                    res(.alternatePhoto, "IMG_1.dng"), res(.photo, "IMG_1-camera.heic")]
        let picked = GalleryResources.pick(list)
        XCTAssertEqual(picked.main, 3)
        XCTAssertEqual(picked.rawAlternate, 2)
    }

    func testAlternateIsOnlyARawBesideAPhoto() {
        // A non-DNG alternate is no RAW.
        XCTAssertNil(GalleryResources.pick([res(.alternatePhoto, "IMG_1.heic"), res(.photo, "IMG_1.jpg")]).rawAlternate)
        // A video with an alternate is no RAW+JPEG pair.
        let video = GalleryResources.pick([res(.alternatePhoto, "IMG_1.dng"), res(.video, "VID_1.mov")])
        XCTAssertEqual(video.main, 1)
        XCTAssertNil(video.rawAlternate)
        // An asset that holds only the alternate still shows something, but isn't a pair.
        let lone = GalleryResources.pick([res(.alternatePhoto, "IMG_1.dng")])
        XCTAssertEqual(lone.main, 0)
        XCTAssertNil(lone.rawAlternate)
        XCTAssertEqual(GalleryResources.pick([]).main, nil)
    }

    func testSingleFilesUnchanged() {
        let jpeg = GalleryResources.pick([res(.photo, "IMG_1-camera.jpg")])
        XCTAssertEqual(jpeg.main, 0)
        XCTAssertNil(jpeg.rawAlternate)
        let dng = GalleryResources.pick([res(.photo, "IMG_1.dng")])
        XCTAssertEqual(dng.main, 0)
        XCTAssertNil(dng.rawAlternate)
        let video = GalleryResources.pick([res(.video, "VID_1-camera.mov")])
        XCTAssertEqual(video.main, 0)
    }

    func testDecodeLongSideCoversOrFitsTheTarget() {
        // 4000 x 3000 into a 480 px square: covering needs the short side at 480, fitting the long side.
        XCTAssertEqual(GalleryResources.decodeLongSide(width: 4000, height: 3000, orientation: 1,
                                                       target: CGSize(width: 480, height: 480), fill: true), 640)
        XCTAssertEqual(GalleryResources.decodeLongSide(width: 4000, height: 3000, orientation: 1,
                                                       target: CGSize(width: 480, height: 480), fill: false), 480)
        // Portrait by EXIF (6): into a tall screen it fits by height.
        XCTAssertEqual(GalleryResources.decodeLongSide(width: 4000, height: 3000, orientation: 6,
                                                       target: CGSize(width: 1000, height: 2000), fill: false), 1334)
        // Never above the picture's own size.
        XCTAssertEqual(GalleryResources.decodeLongSide(width: 4000, height: 3000, orientation: 1,
                                                       target: CGSize(width: 9000, height: 9000), fill: false), 4000)
    }

    /** To Photos with edits: the shot's own photo and RAW stay a pair, the edited picture is neither of them. */
    func testADeletedPhotoGivesWayToItsNeighbour() {
        let before = ["a", "b", "c", "d"]
        XCTAssertEqual(GalleryPairing.neighbour(of: "b", in: before, left: ["a", "c", "d"]), "c")
        // Several deleted at once: the next one that is left.
        XCTAssertEqual(GalleryPairing.neighbour(of: "b", in: before, left: ["a", "d"]), "d")
        // The last one: the one before it.
        XCTAssertEqual(GalleryPairing.neighbour(of: "d", in: before, left: ["a", "b", "c"]), "c")
        XCTAssertNil(GalleryPairing.neighbour(of: "b", in: before, left: []))
        XCTAssertNil(GalleryPairing.neighbour(of: "x", in: before, left: ["a"]))
    }

    func testEditedCopyNeverTakesTheOriginalsPlace() {
        for main in ["IMG_20261225_101500-camera.jpg", "IMG_20261225_101500-camera-001.heic"] {
            let raw = main.contains("-001") ? "IMG_20261225_101500-001.dng" : "IMG_20261225_101500.dng"
            let edited = GalleryPairing.editedCopyName(of: main, hasPhoto: true) + ".jpg"
            XCTAssertNotEqual(edited, main)
            XCTAssertEqual(GalleryPairing.stem(of: main), GalleryPairing.stem(of: raw))
            XCTAssertNotEqual(GalleryPairing.stem(of: edited), GalleryPairing.stem(of: raw), edited)
        }
        // A RAW alone: the edited picture is its photo, as the camera would have named it.
        let alone = GalleryPairing.editedCopyName(of: "IMG_20261225_101500.dng", hasPhoto: false) + ".jpg"
        XCTAssertEqual(alone, "IMG_20261225_101500-camera.jpg")
        XCTAssertEqual(GalleryPairing.stem(of: alone), GalleryPairing.stem(of: "IMG_20261225_101500.dng"))
    }
}
