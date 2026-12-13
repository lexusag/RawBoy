import XCTest
import RawBoyEngine

/** Tap-to-track's rules, on made-up boxes and masks (SubjectPick, compiled into the test target). */
final class SubjectPickTests: XCTestCase {
    private func box(_ kind: SubjectPick.Detection.Kind, _ x: Double, _ y: Double, _ side: Double,
                     id: Int? = nil) -> SubjectPick.Detection {
        SubjectPick.Detection(kind: kind, id: id, rect: CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side))
    }

    func testAFaceWinsOverEverythingElseUnderTheTap() {
        let face = box(.face, 0.5, 0.5, 0.3)
        let found = [box(.humanBody, 0.5, 0.6, 0.8), box(.catHead, 0.5, 0.5, 0.1), face]
        XCTAssertEqual(SubjectPick.pick(CGPoint(x: 0.5, y: 0.5), in: found), face)
    }

    func testTheSmallestBoxUnderTheTapWins() {
        let dog = box(.dogHead, 0.4, 0.4, 0.2)
        let found = [box(.dogBody, 0.5, 0.5, 0.7), dog]
        XCTAssertEqual(SubjectPick.pick(CGPoint(x: 0.4, y: 0.4), in: found), dog)
        XCTAssertNil(SubjectPick.pick(CGPoint(x: 0.95, y: 0.95), in: found))
    }

    func testFollowerTakesTheSameIdThenSearchesThenGivesUp() {
        var follower = SubjectPick.Follower(box(.face, 0.3, 0.5, 0.2, id: 1), now: 0)
        let other = box(.face, 0.35, 0.5, 0.2, id: 2)
        XCTAssertEqual(follower.update([other, box(.face, 0.7, 0.5, 0.2, id: 1)], now: 100), .seen)
        XCTAssertEqual(follower.target.rect.midX, 0.7, accuracy: 1e-9)
        // Just gone: a neighbour with another ID isn't taken.
        XCTAssertEqual(follower.update([box(.face, 0.72, 0.5, 0.2, id: 2)], now: 300), .hidden)
        XCTAssertEqual(follower.update([], now: 700), .searching)
        // Long enough to have come back under a new ID, near where it was.
        XCTAssertEqual(follower.update([box(.face, 0.72, 0.5, 0.2, id: 3)], now: 900), .seen)
        XCTAssertEqual(follower.update([], now: 900 + PatternTracker.lostAfterMs + PatternTracker.searchForMs + 1), .lost)
    }

    func testReacquireKeepsTheKindAndStaysNearTheLastPlace() {
        let last = box(.humanBody, 0.3, 0.3, 0.1)
        XCTAssertNil(SubjectPick.reacquire(last, in: [box(.dogBody, 0.3, 0.3, 0.1), box(.humanBody, 0.9, 0.9, 0.1)],
                                           otherId: true))
        let near = box(.humanBody, 0.35, 0.32, 0.1)
        XCTAssertEqual(SubjectPick.reacquire(last, in: [box(.humanBody, 0.45, 0.3, 0.1), near], otherId: false), near)
    }

    /** The same spot as focusAt's device point: back (y, 1 - x), selfie (y, x). */
    func testSensorBoxesTurnUpright() {
        let sensor = CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4)
        let back = SubjectPick.upright(sensor, front: false)
        XCTAssertEqual(back.midY, sensor.midX, accuracy: 1e-9)
        XCTAssertEqual(1 - back.midX, sensor.midY, accuracy: 1e-9)
        XCTAssertEqual(back.width, sensor.height, accuracy: 1e-9)
        let front = SubjectPick.upright(sensor, front: true)
        XCTAssertEqual(front.midY, sensor.midX, accuracy: 1e-9)
        XCTAssertEqual(front.midX, sensor.midY, accuracy: 1e-9)
    }

    func testMaskBoxIsTheObjectUnderTheTap() throws {
        let inside = { (x: Int, y: Int) in (20..<40).contains(x) && (10..<60).contains(y) }
        let found = try XCTUnwrap(SubjectPick.maskBox(width: 100, height: 100, at: CGPoint(x: 0.3, y: 0.3), isSet: inside))
        XCTAssertEqual(found, CGRect(x: 0.2, y: 0.1, width: 0.2, height: 0.5))
        XCTAssertNil(SubjectPick.maskBox(width: 100, height: 100, at: CGPoint(x: 0.8, y: 0.8), isSet: inside))
        XCTAssertNil(SubjectPick.maskBox(width: 100, height: 100, at: CGPoint(x: 0.5, y: 0.5), isSet: { _, _ in true }))
    }

    func testPatchScaleFollowsTheBoxWithinLimits() {
        let scale = { (side: Double) in
            SubjectPick.patchScale(CGRect(x: 0, y: 0, width: side, height: side), width: 240, height: 320)
        }
        XCTAssertEqual(scale(0.01), 1)
        XCTAssertEqual(scale(0.25), 1.5, accuracy: 0.001)
        XCTAssertEqual(scale(0.9), 3)
    }

    func testSizeHoldsStillForSmallChangesAndEasesLargeOnes() {
        var smoother = SubjectPick.SizeSmoother()
        let first = CGSize(width: 0.2, height: 0.3)
        XCTAssertEqual(smoother.update(first), first)
        XCTAssertEqual(smoother.update(CGSize(width: 0.205, height: 0.295)), first)
        var shown = first
        for _ in 0..<20 { shown = smoother.update(CGSize(width: 0.4, height: 0.3)) }
        XCTAssertEqual(shown.width, 0.4, accuracy: 0.03)
    }

    func testFrameIsNeverTooSmallAndStaysInsideThePicture() {
        let picture = CGSize(width: 300, height: 400)
        let tiny = SubjectPick.frame(size: CGSize(width: 0.01, height: 0.01), zoom: 1, centre: CGPoint(x: 5, y: 395),
                                     picture: picture)
        XCTAssertEqual(tiny, CGRect(x: 0, y: 344, width: 56, height: 56))
        let huge = SubjectPick.frame(size: CGSize(width: 0.8, height: 0.5), zoom: 2, centre: CGPoint(x: 100, y: 200),
                                     picture: picture)
        XCTAssertEqual(huge, CGRect(x: 0, y: 0, width: 300, height: 400))
    }
}
