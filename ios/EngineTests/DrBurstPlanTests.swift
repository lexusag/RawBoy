import XCTest
@testable import RawBoyEngine

/** How DR rides in a burst (`Camera/capture/DrBurstPlan.swift`). */
final class DrBurstPlanTests: XCTestCase {
    private func choose(_ dr: Float, bracket: Bool = false, night: Bool = false, maxBracket: Int = 8, base: Int = 4,
                        mb: Double = 1500, hot: Bool = false) -> DrBurstPlan.Choice {
        DrBurstPlan.choose(drEv: dr, userBracket: bracket, night: night, maxBracket: maxBracket, baseFrames: base,
                           availableMB: mb, hot: hot)
    }

    func testNoDrNoTail() {
        XCTAssertEqual(choose(0), .init(tailOffsets: [], baseDrEv: 0))
        XCTAssertEqual(choose(.nan), .init(tailOffsets: [], baseDrEv: 0))
    }

    func testTailAtTheLevelWhenAffordable() {
        XCTAssertEqual(choose(1), .init(tailOffsets: [-1, -1], baseDrEv: 0))
        XCTAssertEqual(choose(2), .init(tailOffsets: [-2, -2], baseDrEv: 0))
        XCTAssertTrue(choose(2).tailCarriesDr)
        XCTAssertEqual(choose(5).tailOffsets, [-2, -2])
    }

    func testFallsBackToAllFramesUnderWhenNotAffordable() {
        let under = DrBurstPlan.Choice(tailOffsets: [], baseDrEv: 2)
        XCTAssertEqual(choose(2, night: true), under)
        XCTAssertEqual(choose(2, hot: true), under)
        XCTAssertEqual(choose(2, maxBracket: 2), under)
        XCTAssertEqual(choose(2, base: 1), under)
        XCTAssertEqual(choose(2, mb: 599), under)
        XCTAssertFalse(under.tailCarriesDr)
        XCTAssertEqual(choose(2, mb: 600).tailOffsets, [-2, -2])
    }

    func testUsersOwnBracketWinsAndDrAddsNothing() {
        XCTAssertEqual(choose(2, bracket: true), .init(tailOffsets: [], baseDrEv: 0))
    }

    func testCurveLevelIsWhatWasReachedNeverMoreThanAsked() {
        XCTAssertEqual(DrBurstPlan.curveEv(tailCarriesDr: true, requested: 2, appliedDrEv: 0, extraBaselineEv: 1.5), 1.5)
        XCTAssertEqual(DrBurstPlan.curveEv(tailCarriesDr: true, requested: 1, appliedDrEv: 0, extraBaselineEv: 2.1), 1)
        XCTAssertEqual(DrBurstPlan.curveEv(tailCarriesDr: true, requested: 2, appliedDrEv: 0, extraBaselineEv: 0), 0, "tail did not help")
        XCTAssertEqual(DrBurstPlan.curveEv(tailCarriesDr: false, requested: 2, appliedDrEv: 1.4, extraBaselineEv: 0), 1.4)
        XCTAssertEqual(DrBurstPlan.curveEv(tailCarriesDr: false, requested: 0, appliedDrEv: 1, extraBaselineEv: 0), 0)
        XCTAssertEqual(DrBurstPlan.curveEv(tailCarriesDr: true, requested: 2, appliedDrEv: 0, extraBaselineEv: .nan), 0)
    }
}
