import XCTest
@testable import RawBoyEngine

/** The notices' rules: one per state, one info at a time, higher levels shown first, at most two cards. */
final class NoticesTests: XCTestCase {
    func testSameKeyReplacesTheOlderNotice() {
        var n: [Notice] = []
        n.post(Notice("getting hot", level: .warning, key: "thermal"))
        n.post(Notice("saved"))
        n.post(Notice("very hot", level: .critical, key: "thermal"))
        XCTAssertEqual(n.map(\.text), ["saved", "very hot"])
    }

    func testInfoReplacesInfo() {
        var n: [Notice] = []
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.post(Notice("copied"))
        n.post(Notice("saved"))
        XCTAssertEqual(n.map(\.text), ["hot", "saved"])
    }

    func testShownPutsHigherLevelsFirstAndKeepsTwo() {
        var n: [Notice] = []
        n.post(Notice("saved"))
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.post(Notice("failed", level: .critical))
        XCTAssertEqual(n.shown.map(\.text), ["failed", "hot"])
        // The info waits, and shows once a card goes.
        n.removeAll { $0.text == "failed" }
        XCTAssertEqual(n.shown.map(\.text), ["hot", "saved"])
    }

    func testOlderFirstWithinALevel() {
        var n: [Notice] = []
        n.post(Notice("first", level: .critical))
        n.post(Notice("second", level: .critical))
        n.post(Notice("third", level: .critical))
        XCTAssertEqual(n.shown.map(\.text), ["first", "second"])
    }

    func testKeptDropsTheOldestOfTheLowestLevel() {
        var n: [Notice] = []
        n.post(Notice("w", level: .warning, key: "a"))
        for i in 0..<6 { n.post(Notice("c\(i)", level: .critical)) }
        XCTAssertEqual(n.count, Notice.maxKept)
        XCTAssertFalse(n.contains { $0.text == "w" })
        XCTAssertEqual(n.first?.text, "c0")
    }

    func testAHeldInfoStaysUntilItsOwnerClearsIt() {
        var notices = [Notice]()
        notices.post(Notice("Without look", key: "compare", held: true))
        notices.post(Notice("Saved"))
        notices.message = nil
        XCTAssertEqual(notices.map(\.text), ["Without look"])
        notices.clear(key: "compare")
        XCTAssertTrue(notices.isEmpty)
    }

    func testTheSameKeylessNoticeIsNotStacked() {
        var n: [Notice] = []
        n.post(Notice("no camera", level: .critical))
        n.post(Notice("no camera", level: .critical))
        n.post(Notice("other", level: .critical))
        n.post(Notice("no camera", level: .warning))
        XCTAssertEqual(n.map(\.text), ["no camera", "other", "no camera"])
    }

    func testClearTakesOnlyThatState() {
        var n: [Notice] = []
        n.post(Notice("paused", level: .warning, key: "interrupted"))
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.clear(key: "thermal")
        XCTAssertEqual(n.map(\.text), ["paused"])
    }

    func testMessagePostsInfoAndNilKeepsTheRest() {
        var n: [Notice] = []
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.message = "Copied"
        XCTAssertEqual(n.message, "Copied")
        XCTAssertEqual(n.last?.level, .info)
        n.message = nil
        XCTAssertEqual(n.map(\.text), ["hot"])
    }

    func testCriticalAlwaysHasAnIconAndInfoNone() {
        XCTAssertEqual(Notice("failed", level: .critical).icon, "exclamationmark.triangle.fill")
        XCTAssertEqual(Notice("very hot", level: .critical, icon: "thermometer.medium").icon, "thermometer.medium")
        XCTAssertNil(Notice("saved", icon: "arrow.clockwise").icon)
    }

    /** `onTap` means the user: taking a card away any other way says nothing (RawBoy Camera's "Hold still"). */
    func testOnTapRunsOnlyForTheUsersTap() {
        var taps = 0
        let hint = Notice("hold still", key: "holdStill", held: true, onTap: { taps += 1 })
        var n: [Notice] = [hint]
        n.post(Notice("saved"))
        n.post(Notice("hot", level: .warning, key: "thermal"))
        n.post(Notice("failed", level: .critical))
        n.message = nil
        XCTAssertTrue(n.contains(hint))
        // Past the limit the oldest info goes, and so does the owner's clear: neither is a tap.
        for i in 0..<Notice.maxKept { n.post(Notice("warning \(i)", level: .warning, key: "w\(i)")) }
        XCTAssertFalse(n.contains(hint))
        n.clear(key: "holdStill")
        XCTAssertEqual(taps, 0)
        XCTAssertTrue(hint.tapped())
        XCTAssertEqual(taps, 1)
        XCTAssertFalse(Notice("failed", level: .critical, onTap: { taps += 1 }).tapped())
        XCTAssertEqual(taps, 1)
    }
}
