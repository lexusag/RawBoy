import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * A finished RAW series is compressed frame by frame (`Camera/timelapse/SeriesCompressor.swift`, `FrameCompress`): a frame
 * is the original or a checked copy whatever stops the work, and the work goes on later from where it was.
 */
@MainActor
final class SeriesCompressorTests: XCTestCase {
    private var saved: URL!
    private var folder: URL!

    override func setUp() async throws {
        saved = TimelapseStore.root
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("compressor-\(UUID().uuidString)", isDirectory: true)
        TimelapseStore.root = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        TimelapseStore.root = saved
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - One frame

    private func realFrame(_ name: String = "Bayer-test.dng") throws -> Data {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".raw/jxl").appendingPathComponent(name)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "needs .raw/jxl/\(name)")
        return try Data(contentsOf: url)
    }

    private func put(_ data: Data) throws -> (frame: URL, temporary: URL) {
        let frame = folder.appendingPathComponent("00000.dng")
        try data.write(to: frame)
        return (frame, folder.appendingPathComponent("frame.part"))
    }

    func testAFrameIsReplacedByItsCheckedCopy() throws {
        let original = try realFrame()
        let (frame, temporary) = try put(original)
        // What a kill left of an earlier try is in the way of nothing.
        try Data("left over".utf8).write(to: temporary)
        XCTAssertFalse(DngTags.isJxlRaw(original))
        guard case .compressed(let saved) = try FrameCompress.compress(frame, temporary: temporary) else { return XCTFail("not compressed") }
        let small = try Data(contentsOf: frame)
        XCTAssertEqual(original.count - small.count, saved)
        XCTAssertLessThan(small.count, original.count * 3 / 4)
        XCTAssertTrue(DngTags.isJxlRaw(small))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertEqual(try FrameCompress.compress(frame, temporary: temporary), .done)
        XCTAssertEqual(try Data(contentsOf: frame), small)
    }

    func testAKillBeforeTheSwapAndADamagedCopyLeaveTheOriginal() throws {
        let original = try realFrame()
        let (frame, temporary) = try put(original)
        struct Killed: Error {}
        XCTAssertThrowsError(try FrameCompress.compress(frame, temporary: temporary) { _ in throw Killed() })
        XCTAssertEqual(try Data(contentsOf: frame), original)
        let outcome = try FrameCompress.compress(frame, temporary: temporary) { copy in
            var bytes = try Data(contentsOf: copy)
            bytes[bytes.count / 2] ^= 0xFF
            try bytes.write(to: copy)
        }
        XCTAssertEqual(outcome, .kept)
        XCTAssertEqual(try Data(contentsOf: frame), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testAFrameDeletedMeanwhileDoesNotComeBack() throws {
        let original = try realFrame()
        let (frame, temporary) = try put(original)
        XCTAssertThrowsError(try FrameCompress.compress(frame, temporary: temporary) { _ in try FileManager.default.removeItem(at: frame) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: frame.path))
    }

    func testACopyWithAnotherPictureIsNotTheSame() throws {
        let original = try realFrame()
        XCTAssertTrue(try FrameCompress.samePicture(original, original))
        let stage = try MergedDngWriter.extractStage1(from: original)
        // A hundredth of the range more everywhere.
        let brighter = try MergedDngWriter.writeMergedCfa(referenceDng: original, pixels: stage.pixels.map { $0 &+ 36 },
                                                          width: stage.width, height: stage.height, effectiveFrames: 1)
        XCTAssertFalse(try FrameCompress.samePicture(original, brighter))
    }

    func testAProRawFrameIsReplacedByItsCheckedCopy() throws {
        let original = try realFrame("IMG_20261128_183140.dng")
        XCTAssertTrue(DngTags.isLinearRaw(original))
        let (frame, temporary) = try put(original)
        // Not only no error: a check that never passed would keep every frame as it was.
        guard case .compressed(let saved) = try FrameCompress.compress(frame, temporary: temporary) else { return XCTFail("not compressed") }
        let small = try Data(contentsOf: frame)
        XCTAssertEqual(original.count - small.count, saved)
        XCTAssertLessThan(small.count, original.count / 3)
        XCTAssertTrue(DngTags.isJxlRaw(small))
        XCTAssertEqual(try FrameCompress.compress(frame, temporary: temporary), .done)
    }

    func testAProRawCopyWithAnotherPictureIsNotTheSame() throws {
        let original = try realFrame("IMG_20261128_183140.dng")
        XCTAssertTrue(try FrameCompress.samePicture(original, original))
        // A twentieth of a stop more light.
        let brighter = try XCTUnwrap(DngPreview.rewrite(dng: original, baselineExposureDelta: 0.05))
        XCTAssertFalse(try FrameCompress.samePicture(original, brighter))
        // Another photo of the same size.
        XCTAssertFalse(try FrameCompress.samePicture(original, try realFrame("ProRAW-JXL-test.dng")))
    }

    // MARK: - The series

    /** A finished series of three stand-in frames. */
    private func series(compress: Bool? = true, drive: Data? = nil, format: IntervalFormat = .compressed, state: TimelapseManifest.State = .ready) throws -> String {
        var m = try TimelapseStore.create(kind: .rawFrames)
        m.series = .init(interval: 5, planned: 3, format: format)
        m.series?.compress = compress
        m.series?.drive = drive
        m.state = state
        try TimelapseStore.save(m)
        try FileManager.default.createDirectory(at: TimelapseStore.framesURL(m.id), withIntermediateDirectories: true)
        for n in 0..<3 {
            try Data(count: 1000).write(to: TimelapseStore.framesURL(m.id).appendingPathComponent(String(format: "%05d.dng", n)))
        }
        return m.id
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var all: [String] { lock.withLock { names } }
        func add(_ name: String) { lock.withLock { names.append(name) } }
        func clear() { lock.withLock { names = [] } }
    }

    /** A compressor that halves a frame, or does what [with] does. */
    private func compressor(_ calls: Calls, _ with: (@Sendable (URL) throws -> FrameCompress.Outcome)? = nil) -> SeriesCompressor {
        let c = SeriesCompressor()
        c.free = { 1_000_000_000 }
        c.pause = .milliseconds(5)
        c.compress = { frame, _, _ in
            calls.add(frame.lastPathComponent)
            if let with { return try with(frame) }
            try Data(count: 500).write(to: frame)
            return .compressed(saved: 500)
        }
        return c
    }

    private func finish(_ c: SeriesCompressor) async {
        c.wake()
        await c.task?.value
    }

    func testASeriesIsGoneThroughOnceAndMarked() async throws {
        let id = try series()
        let calls = Calls()
        let c = compressor(calls)
        var ratio = 0.0, kind: IntervalFormat?
        c.onRatio = { ratio = $0; kind = $1 }
        await finish(c)
        XCTAssertEqual(calls.all, ["00000.dng", "00001.dng", "00002.dng"])
        let m = try XCTUnwrap(TimelapseStore.load(id))
        XCTAssertEqual(m.series?.compress, false)
        // Three frames of 500 bytes and the package's own notes.
        XCTAssertEqual(Double(m.bytes), Double(TimelapseStore.bytes(of: id)), accuracy: 16)
        XCTAssertEqual(ratio, 0.5)
        XCTAssertEqual(kind, .compressed)
        XCTAssertFalse(c.running)
        await finish(c)
        XCTAssertEqual(calls.all.count, 3)
    }

    func testWhatIsNotAskedForOnADriveOrStillRunningIsLeftAlone() async throws {
        _ = try series(compress: nil)
        _ = try series(drive: Data([1]))
        _ = try series(state: .recording)
        let calls = Calls()
        await finish(compressor(calls))
        XCTAssertEqual(calls.all, [])
    }

    func testItWaitsUntilThereIsRoomForIt() async throws {
        _ = try series()
        let calls = Calls()
        let c = compressor(calls)
        var free = false
        c.allowed = { free }
        c.wake()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(calls.all, [])
        XCTAssertFalse(c.running)
        free = true
        await c.task?.value
        XCTAssertEqual(calls.all.count, 3)
    }

    func testAFullDiskStopsItAndItGoesOnLater() async throws {
        let id = try series()
        let calls = Calls()
        var told = 0
        let full = compressor(calls)
        full.free = { 1000 }
        full.onNoSpace = { told += 1 }
        await finish(full)
        XCTAssertEqual(calls.all, [])
        XCTAssertEqual(told, 1)
        let failing = compressor(calls) { _ in throw POSIXError(.ENOSPC) }
        failing.onNoSpace = { told += 1 }
        await finish(failing)
        XCTAssertEqual(calls.all, ["00000.dng"])
        XCTAssertEqual(told, 2)
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, true)
        await finish(compressor(calls))
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, false)
    }

    func testAFrameThatFailsIsPassedOver() async throws {
        let id = try series()
        let calls = Calls()
        await finish(compressor(calls) { frame in
            if frame.lastPathComponent == "00000.dng" { throw CocoaError(.fileReadCorruptFile) }
            return frame.lastPathComponent == "00001.dng" ? .done : .kept
        })
        XCTAssertEqual(calls.all, ["00000.dng", "00001.dng", "00002.dng"])
        // The one that failed has two more tries, another time. One that was kept would come out no better.
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, true)
        let failing = compressor(calls) { _ in throw CocoaError(.fileReadCorruptFile) }
        calls.clear()
        await finish(failing)
        await finish(failing)
        XCTAssertEqual(calls.all, ["00000.dng", "00001.dng", "00000.dng", "00001.dng"])
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, true)
        calls.clear()
        await finish(failing)
        XCTAssertEqual(calls.all, ["00001.dng"])
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: triesFile(id).path))
    }

    private func triesFile(_ id: String) -> URL { TimelapseStore.folder(id).appendingPathComponent("compress.json") }

    func testAFrameThatTookTheAppDownIsNotTriedAgain() async throws {
        let first = triesFile(try series())
        let calls = Calls()
        // What a crash in the middle of the second frame would leave.
        await finish(compressor(calls) { frame in
            if frame.lastPathComponent == "00001.dng" { calls.add(String(decoding: try Data(contentsOf: first), as: UTF8.self)) }
            return .done
        })
        XCTAssertEqual(calls.all, ["00000.dng", "00001.dng", #"{"00001.dng":3}"#, "00002.dng"])
        let next = try series()
        try Data(#"{"00001.dng":3}"#.utf8).write(to: triesFile(next))
        calls.clear()
        await finish(compressor(calls))
        XCTAssertEqual(calls.all, ["00000.dng", "00002.dng"])
        XCTAssertEqual(TimelapseStore.load(next)?.series?.compress, false)
    }

    func testAFrameTheAppWasLeftDuringIsTriedAgain() async throws {
        let id = try series()
        let calls = Calls()
        let go = DispatchSemaphore(value: 0)
        let c = compressor(calls) { _ in
            go.wait()
            return .done
        }
        c.wake()
        while calls.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(try String(contentsOf: triesFile(id), encoding: .utf8), #"{"00000.dng":3}"#)
        c.left()
        XCTAssertEqual(try String(contentsOf: triesFile(id), encoding: .utf8), "{}")
        c.wake()
        XCTAssertEqual(try String(contentsOf: triesFile(id), encoding: .utf8), #"{"00000.dng":3}"#)
        for _ in 0..<3 { go.signal() }
        await c.task?.value
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, false)
    }

    func testSwitchedOffNothingIsReplacedAndItGoesOnWhenOnAgain() async throws {
        let id = try series()
        let calls = Calls()
        let c = compressor(calls)
        let go = DispatchSemaphore(value: 0)
        c.compress = { frame, _, proceed in
            calls.add(frame.lastPathComponent)
            go.wait()
            guard proceed() else { throw CancellationError() }
            return .done
        }
        c.wake()
        while calls.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        c.enabled = false
        go.signal()
        await c.task?.value
        XCTAssertNil(c.task)
        XCTAssertEqual(calls.all, ["00000.dng"])
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, true)
        c.wake()
        XCTAssertNil(c.task)
        for _ in 0..<3 { go.signal() }
        c.enabled = true
        await c.task?.value
        XCTAssertEqual(calls.all, ["00000.dng", "00000.dng", "00001.dng", "00002.dng"])
        XCTAssertEqual(TimelapseStore.load(id)?.series?.compress, false)
    }

    func testSwitchedOffDuringTheCheckTheOriginalStays() throws {
        let original = try realFrame()
        let (frame, temporary) = try put(original)
        XCTAssertThrowsError(try FrameCompress.compress(frame, temporary: temporary, proceed: { false })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: frame), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testAFileThatCannotBeReadIsAFailureNotAVerdict() {
        XCTAssertThrowsError(try FrameCompress.samePicture(Data(count: 100), Data(count: 100)))
    }

    func testTooLittleMemoryForOneSeriesDoesNotHoldUpAnother() async throws {
        let bayer = try series()
        let proRaw = try series(format: .proRaw)
        let calls = Calls()
        let c = compressor(calls)
        c.memoryLooks = 3
        c.memory = { $0 != .proRaw }
        await finish(c)
        XCTAssertEqual(calls.all.count, 3)
        XCTAssertEqual(TimelapseStore.load(bayer)?.series?.compress, false)
        XCTAssertEqual(TimelapseStore.load(proRaw)?.series?.compress, true)
    }

    func testOnlyWithPowerToSpare() {
        XCTAssertTrue(SeriesCompressor.powered(battery: 0.05, charging: true, lowPower: true))
        XCTAssertTrue(SeriesCompressor.powered(battery: 0.3, charging: false, lowPower: false))
        XCTAssertFalse(SeriesCompressor.powered(battery: 0.29, charging: false, lowPower: false))
        XCTAssertFalse(SeriesCompressor.powered(battery: 1, charging: false, lowPower: true))
        XCTAssertTrue(SeriesCompressor.powered(battery: -1, charging: false, lowPower: false))
    }

    func testASeriesDeletedMeanwhileStaysDeleted() async throws {
        let id = try series()
        let calls = Calls()
        await finish(compressor(calls) { _ in
            TimelapseStore.delete(id)
            return .kept
        })
        XCTAssertEqual(calls.all, ["00000.dng"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: TimelapseStore.folder(id).path))
    }

    func testOnlyTheCamerasRawOnThePhoneIsCompressed() {
        XCTAssertTrue(IntervalSettings.compresses(.compressed, onDrive: false))
        XCTAssertFalse(IntervalSettings.compresses(.compressed, onDrive: true))
        XCTAssertTrue(IntervalSettings.compresses(.proRaw, onDrive: false))
        XCTAssertFalse(IntervalSettings.compresses(.proRaw, onDrive: true))
        XCTAssertFalse(IntervalSettings.compresses(.heic, onDrive: false))
        XCTAssertFalse(IntervalSettings.compresses(.compressed, onDrive: false, front: true))
        XCTAssertTrue(IntervalSettings.compresses(.proRaw, onDrive: false, front: true))
        // Each kind of raw shrinks by its own share, and one kind's series says nothing about the other's.
        var settings = IntervalSettings()
        XCTAssertEqual(settings.compressedBytes(1000, .compressed), 600)
        XCTAssertEqual(settings.compressedBytes(1000, .proRaw), 300)
        settings.measured(0.5, .compressed)
        XCTAssertEqual(settings.compressedBytes(1000, .compressed), 500)
        XCTAssertEqual(settings.compressedBytes(1000, .proRaw), 300)
        settings.measured(0.05, .proRaw)
        XCTAssertEqual(settings.compressedBytes(1000, .proRaw), 100)
        XCTAssertEqual(try? JSONDecoder().decode(IntervalSettings.self, from: JSONEncoder().encode(settings)), settings)
    }

    func testAPackageFromBeforeSaysNothingAboutCompression() throws {
        var series = TimelapseManifest.Series(interval: 5, planned: 3, format: .compressed)
        series.compress = true
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(series)) as? [String: Any])
        XCTAssertNotNil(old.removeValue(forKey: "compress"))
        XCTAssertNil(try JSONDecoder().decode(TimelapseManifest.Series.self, from: JSONSerialization.data(withJSONObject: old)).compress)
    }
}
