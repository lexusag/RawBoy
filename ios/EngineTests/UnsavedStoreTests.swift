import Photos
import XCTest

/** Camera's on-disk home for shots not yet in Photos (`Camera/capture/UnsavedStore.swift`). */
final class UnsavedStoreTests: XCTestCase {
    private var saved: URL!

    override func setUp() {
        super.setUp()
        saved = UnsavedStore.root
        UnsavedStore.root = FileManager.default.temporaryDirectory.appendingPathComponent("unsaved-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: UnsavedStore.root)
        UnsavedStore.root = saved
        super.tearDown()
    }

    func testExtensionFollowsTheBytes() {
        XCTAssertEqual(UnsavedStore.fileExtension(of: Data([0x49, 0x49, 0x2A, 0x00, 1, 2, 3])), "dng")
        XCTAssertEqual(UnsavedStore.fileExtension(of: Data([0x4D, 0x4D, 0x00, 0x2A, 1, 2, 3])), "dng")
        XCTAssertEqual(UnsavedStore.fileExtension(of: Data([0xFF, 0xD8, 0xFF, 0xE0])), "jpg")
        XCTAssertEqual(UnsavedStore.fileExtension(of: Data([0, 0, 0, 0x18] + Array("ftypheic".utf8))), "heic")
        XCTAssertEqual(UnsavedStore.fileExtension(of: Data()), "dng")
    }

    func testStoreWritesTheShotUnderItsName() throws {
        let url = try UnsavedStore.store(Data([0xFF, 0xD8, 1, 2]), name: "IMG_1", inApp: false)
        XCTAssertEqual(url.lastPathComponent, "IMG_1.jpg")
        XCTAssertEqual(try Data(contentsOf: url), Data([0xFF, 0xD8, 1, 2]))
    }

    func testShotsStillBeingCapturedCountAgainstTheQueue() {
        var slots = ShotSlots()
        XCTAssertFalse(slots.isFull(queued: 6, max: 8))
        slots.reserve()
        slots.reserve()
        XCTAssertTrue(slots.isFull(queued: 6, max: 8))
        slots.release()
        XCTAssertFalse(slots.isFull(queued: 6, max: 8))
        slots.release()
        slots.release()
        XCTAssertEqual(slots.reserved, 0)
    }

    func testRetryStopsOnlyOnErrorsEveryFileWouldMeet() {
        func photos(_ code: PHPhotosError.Code) -> Error { NSError(domain: PHPhotosErrorDomain, code: code.rawValue) }
        XCTAssertTrue(UnsavedStore.stopsRetry(photos(.accessUserDenied)))
        XCTAssertTrue(UnsavedStore.stopsRetry(photos(.notEnoughSpace)))
        XCTAssertFalse(UnsavedStore.stopsRetry(photos(.invalidResource)))
        XCTAssertFalse(UnsavedStore.stopsRetry(NSError(domain: "other", code: 1)))
    }

    func testAVideoThatDoesNotPlayIsNotPlayable() async throws {
        let url = UnsavedStore.recording.appendingPathComponent("MOV_broken.mp4")
        try Data([0, 1, 2, 3, 4, 5, 6, 7]).write(to: url)
        let playable = await UnsavedStore.isPlayable(url)
        XCTAssertFalse(playable)
    }

    func testKindByExtension() {
        XCTAssertEqual(UnsavedStore.kind(of: URL(fileURLWithPath: "/a/IMG_1.dng")), .raw)
        XCTAssertEqual(UnsavedStore.kind(of: URL(fileURLWithPath: "/a/IMG_1.JPG")), .photo)
        XCTAssertEqual(UnsavedStore.kind(of: URL(fileURLWithPath: "/a/IMG_1.heic")), .photo)
        XCTAssertEqual(UnsavedStore.kind(of: URL(fileURLWithPath: "/a/MOV_1.mp4")), .video)
        XCTAssertEqual(UnsavedStore.kind(of: URL(fileURLWithPath: "/a/MOV_1.MOV")), .video)
    }

    func testStageMovesTheFileToReadyAndReplacesAnOlderOne() throws {
        let first = try UnsavedStore.store(Data([1, 2, 3]), name: "IMG_2", inApp: false)
        let ready = try UnsavedStore.stage(first)
        XCTAssertEqual(ready.deletingLastPathComponent().lastPathComponent, "ready")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        // The develop's DNG with a preview and the original raw share a name: the later move wins.
        let again = try UnsavedStore.store(Data([9, 9]), name: "IMG_2", inApp: false)
        let replaced = try UnsavedStore.stage(again)
        XCTAssertEqual(replaced, ready)
        XCTAssertEqual(try Data(contentsOf: replaced), Data([9, 9]))
        XCTAssertEqual(UnsavedStore.files(in: UnsavedStore.ready).count, 1)
    }

    func testStageLeavesAFileAlreadyInReadyAlone() throws {
        let file = UnsavedStore.readyURL(name: "IMG_5", ext: "dng")
        try Data([4, 5, 6]).write(to: file)
        let staged = try UnsavedStore.stage(file)
        XCTAssertEqual(staged.standardizedFileURL.path, file.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: staged), Data([4, 5, 6]))
        XCTAssertEqual(UnsavedStore.files(in: UnsavedStore.ready).count, 1)
    }

    func testUniqueNameAvoidsQueuedFiles() throws {
        UnsavedStore.resetHandedOutNames()
        _ = try UnsavedStore.store(Data([1]), name: "IMG_6", inApp: false)
        XCTAssertEqual(UnsavedStore.uniqueName("IMG_6"), "IMG_6_2")
    }

    func testUniqueNameAvoidsReadyFilesOfAnyExtension() throws {
        UnsavedStore.resetHandedOutNames()
        try Data([1]).write(to: UnsavedStore.readyURL(name: "IMG_7", ext: "jpg"))
        try Data([1]).write(to: UnsavedStore.readyURL(name: "IMG_7_2", ext: "dng"))
        XCTAssertEqual(UnsavedStore.uniqueName("IMG_7"), "IMG_7_3")
    }

    func testUniqueNameTwiceInARowWithoutFiles() {
        UnsavedStore.resetHandedOutNames()
        let a = UnsavedStore.uniqueName("IMG_8")
        let b = UnsavedStore.uniqueName("IMG_8")
        let c = UnsavedStore.uniqueName("IMG_8", taken: ["IMG_8_3"])
        XCTAssertEqual(a, "IMG_8")
        XCTAssertEqual(b, "IMG_8_2")
        XCTAssertEqual(c, "IMG_8_4")
    }

    func testRecoverQueuedMovesWhatACrashLeftToReady() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_3", inApp: false)
        _ = try UnsavedStore.store(Data([0xFF, 0xD8]), name: "IMG_4", inApp: false)
        XCTAssertEqual(UnsavedStore.recoverQueued(), 2)
        XCTAssertTrue(UnsavedStore.files(in: UnsavedStore.queued).isEmpty)
        XCTAssertEqual(UnsavedStore.files(in: UnsavedStore.ready).map(\.lastPathComponent), ["IMG_3.dng", "IMG_4.jpg"])
        XCTAssertEqual(UnsavedStore.recoverQueued(), 0)
    }

    /** A video still being finished in `recording` keeps its name: the next recording's writer would delete that file. */
    func testUniqueNameAvoidsRecordingFiles() throws {
        UnsavedStore.resetHandedOutNames()
        try Data([0, 0, 0, 24]).write(to: UnsavedStore.recording.appendingPathComponent("VID_9-camera.mp4"))
        XCTAssertEqual(UnsavedStore.uniqueName("VID_9-camera"), "VID_9-camera_2")
    }

    func testTwoVideosInOneSecondGetTwoNames() {
        UnsavedStore.resetHandedOutNames()
        XCTAssertNotEqual(UnsavedStore.uniqueName("VID_10-camera"), UnsavedStore.uniqueName("VID_10-camera"))
    }

    func testRecoverQueuedDropsARawWhoseDngIsAlreadyInReady() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_11", inApp: false)
        try Data([7, 7]).write(to: UnsavedStore.readyURL(name: "IMG_11", ext: "dng"))
        XCTAssertEqual(UnsavedStore.recoverQueued(), 0)
        XCTAssertTrue(UnsavedStore.files(in: UnsavedStore.queued).isEmpty)
        // The DNG already in `ready` (the developed one) is kept, not replaced by the plain raw.
        XCTAssertEqual(try Data(contentsOf: UnsavedStore.readyURL(name: "IMG_11", ext: "dng")), Data([7, 7]))
    }

    func testRecoverQueuedPrefersTheDevelopedDng() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_12", inApp: false)
        try Data([8, 8]).write(to: UnsavedStore.developedURL(name: "IMG_12", ext: "dng"))
        try Data([9]).write(to: UnsavedStore.developedURL(name: "IMG_13", ext: "dng"))
        XCTAssertEqual(UnsavedStore.recoverQueued(), 1)
        XCTAssertTrue(UnsavedStore.files(in: UnsavedStore.queued).isEmpty)
        XCTAssertEqual(UnsavedStore.files(in: UnsavedStore.ready).map(\.lastPathComponent), ["IMG_12.dng"])
        XCTAssertEqual(try Data(contentsOf: UnsavedStore.readyURL(name: "IMG_12", ext: "dng")), Data([8, 8]))
        // A developed file with no shot left is dropped.
        XCTAssertTrue(UnsavedStore.files(in: UnsavedStore.developed).isEmpty)
    }

    func testRecordingFolderFeedsReadyThroughStage() throws {
        let file = UnsavedStore.recording.appendingPathComponent("VID_1.mp4")
        try Data([0, 0, 0, 24]).write(to: file)
        // Resolved paths: on macOS the temporary folder lists as /private/var/... while it was built as /var/...
        XCTAssertEqual(UnsavedStore.files(in: UnsavedStore.recording).map { $0.resolvingSymlinksInPath().path },
                       [file.resolvingSymlinksInPath().path])
        XCTAssertEqual(UnsavedStore.kind(of: file), .video)
        let ready = try UnsavedStore.stage(file)
        XCTAssertEqual(ready.deletingLastPathComponent().lastPathComponent, "ready")
        XCTAssertTrue(UnsavedStore.files(in: UnsavedStore.recording).isEmpty)
    }

    func testFreeSpaceIsReported() {
        XCTAssertGreaterThan(UnsavedStore.freeBytes(), 0)
    }

    func testRetryPairsAShotsPhotoWithItsDng() {
        let dir = URL(fileURLWithPath: "/tmp/ready", isDirectory: true)
        let files = ["IMG_1-camera.jpg", "IMG_1.dng", "IMG_2-camera.heic", "IMG_3.dng", "IMG_4-camera-001.jpg", "IMG_4-001.dng",
                     "VID_5-camera.mp4"].map { dir.appendingPathComponent($0) }
        let groups = UnsavedStore.retryGroups(files, jpegSuffix: "camera").map { $0.map(\.lastPathComponent) }
        XCTAssertEqual(groups, [["IMG_1-camera.jpg", "IMG_1.dng"], ["IMG_2-camera.heic"], ["IMG_3.dng"],
                                ["IMG_4-camera-001.jpg", "IMG_4-001.dng"], ["VID_5-camera.mp4"]])
    }
}
