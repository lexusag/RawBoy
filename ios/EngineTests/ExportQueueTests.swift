import XCTest
@testable import RawBoyEngine

/** The editor's export queue: it stops and goes on from the same picture, and saves none twice. */
final class ExportQueueTests: XCTestCase {
    private func job(_ item: String, _ choice: ExportChoice = ExportChoice(), edits: String? = nil) -> ExportJob {
        ExportJob(key: "asset|raw|\(item)", item: item, raw: true, edits: edits.map { Data($0.utf8) }, choice: choice)
    }

    func testRunsInOrderAndCounts() {
        var q = ExportQueueState()
        q.add([job("a"), job("b"), job("c")])
        XCTAssertEqual(q.next?.item, "a")
        XCTAssertEqual([q.position, q.count], [1, 3])
        q.begin(q.next!.id)
        XCTAssertTrue(q.isWorking)
        q.save(q.jobs[0].id, asset: "A")
        q.begin(q.next!.id)
        q.fail(q.jobs[1].id)
        XCTAssertEqual([q.position, q.saved, q.failed.count], [3, 1, 1])
        XCTAssertFalse(q.isDone)
        q.save(q.next!.id, asset: nil)
        XCTAssertTrue(q.isDone)
        q.add([job("d")])
        XCTAssertEqual(q.jobs.map(\.item), ["d"], "a new run")
    }

    func testTheSamePictureIsOneJobAndOneCopy() {
        var q = ExportQueueState()
        q.add([job("a"), job("a"), job("a", edits: "x")])
        XCTAssertEqual(q.count, 2, "other edits are another picture")
        q.save(q.jobs[0].id, asset: "A")
        XCTAssertEqual(q.copy(of: job("a")), "A")
        XCTAssertNil(q.copy(of: job("a", edits: "x")))
        XCTAssertNil(q.copy(of: job("a", ExportChoice(quality: 80))))
        XCTAssertEqual(job("a", ExportChoice(format: .png, quality: 80)).signature, job("a", ExportChoice(format: .png)).signature, "no quality in a PNG")
    }

    func testStopKeepsWhatIsSaved() {
        var q = ExportQueueState()
        q.add([job("a"), job("b"), job("c")])
        q.save(q.jobs[0].id, asset: "A")
        q.begin(q.next!.id)
        let running = q.jobs[1].id
        q.stop()
        XCTAssertEqual(q.jobs.map(\.item), ["a"])
        XCTAssertTrue(q.isDone)
        q.interrupt(running)
        q.save(running, asset: "B")
        XCTAssertEqual(q.count, 1, "the stopped one doesn't come back")
    }

    func testGoesOnAfterTheAppWasEnded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ExportQueueStore(dir: dir)
        XCTAssertEqual(store.load(), ExportQueueState())
        var q = ExportQueueState()
        q.add([job("a", ExportChoice(format: .tiff, side: .medium, p3: false, location: true), edits: "{}"), job("b")])
        q.begin(q.next!.id)
        store.save(q)
        var ended = store.load()
        XCTAssertEqual(ended, q)
        ended.recover(store.commit) { _ in true }
        XCTAssertEqual(ended.next?.item, "a", "from the same picture")

        // Photos had taken it, only the queue hadn't heard.
        store.save(commit: ExportCommit(job: q.jobs[0].id, asset: "A"))
        var taken = store.load()
        taken.recover(store.commit) { $0 == "A" }
        XCTAssertEqual(taken.next?.item, "b")
        XCTAssertEqual(taken.saved, 1)
        var refused = store.load()
        refused.recover(store.commit) { _ in false }
        XCTAssertEqual(refused.next?.item, "a")
    }

    func testLeavingTheScreenKeepsItsTurn() {
        var q = ExportQueueState()
        q.add([job("a"), job("b")])
        let a = q.next!.id
        q.begin(a)
        q.interrupt(a)
        XCTAssertEqual(q.next?.id, a)
        q.save(a, asset: "A")
        q.interrupt(a)
        XCTAssertEqual(q.next?.item, "b", "saved stays saved")
    }

    func testChoice() {
        XCTAssertEqual(ExportChoice().formatText, "JPEG 90%")
        XCTAssertEqual(ExportChoice(format: .png).formatText, "PNG")
        XCTAssertEqual(ExportChoice(side: .medium).settings.maxLongSide, 2048)
        XCTAssertNil(ExportChoice().settings.maxLongSide)
        XCTAssertFalse(ExportChoice().settings.includeLocation)
        XCTAssertEqual(ExportChoice(p3: false).settings.color, .srgb)
        let s = ExportChoice.Side.medium.size(3024, 4032)
        XCTAssertEqual([s.width, s.height], [1536, 2048])
        XCTAssertEqual(ExportChoice.Side.offered(2000, 1500), [.full, .small])
        XCTAssertEqual(ExportChoice.Side.medium.size(800, 600).width, 800)
    }

    func testUntouchedFileStaysOnlyWhenItIsWhatWasAskedFor() {
        let jpg = URL(fileURLWithPath: "/a/IMG_1.JPG")
        func suits(_ c: ExportChoice, _ f: URL? = nil, p3: Bool = true) -> Bool { UntouchedCopy.suits(f ?? jpg, c, width: 3024, height: 4032, p3: p3) }
        XCTAssertTrue(suits(ExportChoice()))
        XCTAssertTrue(suits(ExportChoice(quality: 100)))
        XCTAssertFalse(suits(ExportChoice(quality: 70)))
        XCTAssertFalse(suits(ExportChoice(side: .large)))
        XCTAssertFalse(suits(ExportChoice(p3: false)))
        XCTAssertTrue(suits(ExportChoice(p3: false), p3: false))
        XCTAssertFalse(suits(ExportChoice(format: .heic)))
        XCTAssertTrue(suits(ExportChoice(format: .heic), URL(fileURLWithPath: "/a/b.heic")))
    }
}
