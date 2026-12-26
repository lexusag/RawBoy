import XCTest

/** Camera's timelapse package, edits and limits (`Camera/timelapse/TimelapsePackage.swift`). */
final class TimelapsePackageTests: XCTestCase {
    private var saved: URL!

    override func setUp() {
        super.setUp()
        saved = TimelapseStore.root
        TimelapseStore.root = FileManager.default.temporaryDirectory.appendingPathComponent("timelapse-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: TimelapseStore.root)
        TimelapseStore.root = saved
        super.tearDown()
    }

    func testOutputLengthIsTheKeptPieceOverSpeed() {
        var edits = TimelapseEdits()
        edits.speed = 8
        XCTAssertEqual(edits.outputSeconds(sourceDuration: 240), 30, accuracy: 1e-9)
        edits.trimStart = 0.25
        edits.trimEnd = 0.75
        XCTAssertEqual(edits.outputSeconds(sourceDuration: 240), 15, accuracy: 1e-9)
        edits.loop = true
        XCTAssertEqual(edits.outputSeconds(sourceDuration: 240), 45, accuracy: 1e-9)
        // A GIF loops by its own flag: no repeats in the file.
        XCTAssertEqual(edits.outputSeconds(sourceDuration: 240, forVideo: false), 15, accuracy: 1e-9)
    }

    func testTrimKeepsItsMinimumLengthInsideTheSource() {
        var edits = TimelapseEdits()
        edits.trimStart = 0.5
        edits.trimEnd = 0.5
        let t = edits.clampedTrim(duration: 10)
        XCTAssertEqual(t.end - t.start, 0.05, accuracy: 1e-9)
        edits.trimStart = 0.99
        edits.trimEnd = 1
        let u = edits.clampedTrim(duration: 10)
        XCTAssertEqual(u.end, 1, accuracy: 1e-9)
        XCTAssertEqual(u.end - u.start, 0.05, accuracy: 1e-9)
        edits.trimStart = -1
        edits.trimEnd = 4
        XCTAssertEqual(edits.clampedTrim(duration: 10).start, 0)
        XCTAssertEqual(edits.clampedTrim(duration: 10).end, 1)
    }

    func testCropSizesAreEvenAndFitTheFrame() {
        var edits = TimelapseEdits()
        XCTAssertEqual(edits.croppedSize(width: 1920, height: 1080).width, 1920)
        edits.crop = .portrait9x16
        let a = edits.croppedSize(width: 1920, height: 1080)
        XCTAssertEqual(a.height, 1080)
        XCTAssertEqual(a.width, 606)
        edits.crop = .square
        let b = edits.croppedSize(width: 1920, height: 1080)
        XCTAssertEqual(b.width, 1080)
        XCTAssertEqual(b.height, 1080)
        // A portrait frame: the square is as wide as the frame.
        let c = edits.croppedSize(width: 1080, height: 1920)
        XCTAssertEqual(c.width, 1080)
        XCTAssertEqual(c.height, 1080)
        edits.crop = .portrait4x5
        let d = edits.croppedSize(width: 1920, height: 1080)
        XCTAssertEqual(d.height, 1080)
        XCTAssertEqual(d.width, 864)
    }

    func testCropToolCyclesBackToTheWholeFrame() {
        var crop = TimelapseEdits.Crop.original
        var seen: [TimelapseEdits.Crop] = []
        for _ in 0..<4 {
            crop = crop.next
            seen.append(crop)
        }
        XCTAssertEqual(seen, [.portrait9x16, .square, .portrait4x5, .original])
    }

    func testLimitsStopAtTheFloorAndTheFiveMinutes() {
        let bitrate = 40_000_000
        XCTAssertEqual(TimelapseLimits.secondsLeft(freeBytes: 500_000_000, bitrate: bitrate), 0)
        XCTAssertEqual(TimelapseLimits.secondsLeft(freeBytes: 1_000_000_000 + 5_000_000 * 20, bitrate: bitrate), 20)
        XCTAssertEqual(TimelapseLimits.secondsLeft(freeBytes: 500_000_000_000, bitrate: bitrate), 300)
        XCTAssertEqual(TimelapseLimits.secondsLeft(freeBytes: 500_000_000_000, bitrate: bitrate, elapsed: 290), 10)
    }

    func testPackageRoundTripsAndListsNewestFirst() throws {
        var a = try TimelapseStore.create(now: Date(timeIntervalSince1970: 1_000_000))
        var b = try TimelapseStore.create(now: Date(timeIntervalSince1970: 2_000_000))
        // A take that never finished is not listed.
        XCTAssertTrue(TimelapseStore.list().isEmpty)
        a.state = .ready
        a.duration = 12
        a.edits.speed = 15
        b.state = .ready
        try TimelapseStore.save(a)
        try TimelapseStore.save(b)
        let listed = TimelapseStore.list()
        XCTAssertEqual(listed.map(\.id), [b.id, a.id])
        XCTAssertEqual(TimelapseStore.load(a.id)?.edits.speed, 15)
        XCTAssertEqual(TimelapseStore.load(a.id)?.duration, 12)
    }

    func testTwoTakesInOneSecondGetOwnFolders() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let a = try TimelapseStore.create(now: now)
        let b = try TimelapseStore.create(now: now)
        XCTAssertNotEqual(a.id, b.id)
    }

    func testRemoveUnfinishedKeepsReadyOnes() throws {
        var ready = try TimelapseStore.create(now: Date(timeIntervalSince1970: 1_000_000))
        let unfinished = try TimelapseStore.create(now: Date(timeIntervalSince1970: 2_000_000))
        ready.state = .ready
        try TimelapseStore.save(ready)
        TimelapseStore.removeUnfinished()
        XCTAssertTrue(FileManager.default.fileExists(atPath: TimelapseStore.folder(ready.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TimelapseStore.folder(unfinished.id).path))
    }

    /** A take whose last manifest never got written (no space, the app killed) has its video: it is listed, not hidden. */
    func testAnUnfinishedTakeWithItsVideoIsListed() throws {
        let stranded = try TimelapseStore.create(now: Date(timeIntervalSince1970: 1_000_000))
        try Data([1, 2, 3]).write(to: TimelapseStore.sourceURL(stranded.id))
        XCTAssertTrue(TimelapseStore.list().isEmpty)
        TimelapseStore.removeUnfinished()
        XCTAssertEqual(TimelapseStore.list().map(\.id), [stranded.id])
        XCTAssertEqual(TimelapseStore.load(stranded.id)?.bytes, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: TimelapseStore.sourceURL(stranded.id).path))
    }

    /** One being kept right now is left as it is. */
    func testAYoungUnfinishedTakeIsLeftAlone() throws {
        let young = try TimelapseStore.create()
        try Data([1, 2, 3]).write(to: TimelapseStore.sourceURL(young.id))
        TimelapseStore.removeUnfinished()
        XCTAssertEqual(TimelapseStore.load(young.id)?.state, .recording)
    }

    func testARecordingACrashLeftBecomesAPackage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let take = dir.appendingPathComponent(TimelapseStore.recordingPrefix + "20261225_120000-camera.mov")
        try Data([1, 2, 3, 4]).write(to: take)
        XCTAssertTrue(TimelapseStore.isRecording(take))
        XCTAssertFalse(TimelapseStore.isRecording(dir.appendingPathComponent("VID_20261225_120000-camera.mov")))
        let manifest = try TimelapseStore.adopt(take)
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.path))
        XCTAssertEqual(TimelapseStore.list().map(\.id), [manifest.id])
        XCTAssertEqual(TimelapseStore.load(manifest.id)?.bytes, 4)
    }

    func testDeleteRemovesTheWholePackage() throws {
        var m = try TimelapseStore.create()
        m.state = .ready
        try TimelapseStore.save(m)
        try Data([1, 2, 3]).write(to: TimelapseStore.sourceURL(m.id))
        XCTAssertGreaterThan(TimelapseStore.bytes(of: m.id), 3)
        TimelapseStore.delete(m.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TimelapseStore.folder(m.id).path))
    }

    func testGifEstimateScalesWithFramesAndSize() {
        let small = TimelapseGifEstimate.bytes(frames: 100, width: 320, height: 180)
        let big = TimelapseGifEstimate.bytes(frames: 100, width: 640, height: 360)
        XCTAssertEqual(big, small * 4, accuracy: 4)
    }
}
