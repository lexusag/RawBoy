import XCTest
@testable import RawBoyEngine

/** The notice stack's rules: one notice per state, at most `Notice.maxShown`, infos dropped first. */
final class NoticesTests: XCTestCase {
    func testSameKeyReplacesTheOlderNotice() {
        var n: [Notice] = []
        n.post(Notice("getting hot", level: .warning, key: "thermal"))
        n.post(Notice("saved"))
        n.post(Notice("very hot", level: .critical, key: "thermal"))
        XCTAssertEqual(n.map(\.text), ["saved", "very hot"])
    }

    func testOverflowDropsTheOldestInfoFirst() {
        var n: [Notice] = []
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.post(Notice("info 1"))
        n.post(Notice("failed", level: .critical))
        n.post(Notice("info 2"))
        XCTAssertEqual(n.map(\.text), ["hot", "failed", "info 2"])
    }

    func testOverflowWithoutInfosDropsTheOldest() {
        var n: [Notice] = []
        for i in 0..<4 { n.post(Notice("failed \(i)", level: .critical)) }
        XCTAssertEqual(n.map(\.text), ["failed 1", "failed 2", "failed 3"])
    }

    func testClearTakesOnlyThatState() {
        var n: [Notice] = []
        n.post(Notice("paused", level: .warning, key: "interrupted"))
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.clear(key: "thermal")
        XCTAssertEqual(n.map(\.text), ["paused"])
    }

    func testMessagePostsInfoAndNilKeepsWarnings() {
        var n: [Notice] = []
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.message = "Copied"
        XCTAssertEqual(n.message, "Copied")
        XCTAssertEqual(n.last?.level, .info)
        n.message = nil
        XCTAssertEqual(n.map(\.text), ["hot"])
    }
}
