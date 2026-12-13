import CoreVideo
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
        XCTAssertEqual(follower.update([], now: 900 + SubjectPick.Follower.giveUpMs - 1), .searching)
        XCTAssertEqual(follower.update([], now: 900 + SubjectPick.Follower.giveUpMs + 1), .lost)
    }

    /** A hand in front of a followed face for seconds: held on the person's body box, the face taken back after. */
    func testAFaceCoveredForSecondsIsHeldOnItsBodyAndTakenBack() {
        var follower = SubjectPick.Follower(box(.face, 0.5, 0.3, 0.1, id: 1), now: 0)
        let body = SubjectPick.Detection(kind: .humanBody, id: 7, rect: CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.7))
        // Only a moment gone: the face may be back any frame.
        XCTAssertEqual(follower.update([body], now: 100), .hidden)
        // Gone longer: the same person's body, which holds where the face was, is followed.
        XCTAssertEqual(follower.update([body], now: 600), .seen)
        XCTAssertEqual(follower.target.kind, .humanBody)
        // The hand covers the body too, for five seconds.
        XCTAssertEqual(follower.update([], now: 1100), .searching)
        XCTAssertEqual(follower.update([], now: 6000), .searching)
        // The hand goes: the face (new number) inside the body wins back over the body.
        let face = box(.face, 0.52, 0.32, 0.1, id: 2)
        XCTAssertEqual(follower.update([SubjectPick.Detection(kind: .humanBody, id: 8, rect: body.rect), face],
                                       now: 6100), .seen)
        XCTAssertEqual(follower.target, face)
    }

    func testABodyThatComesBackOnlyAsAFaceIsTakenUp() {
        var follower = SubjectPick.Follower(
            SubjectPick.Detection(kind: .humanBody, id: 3, rect: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.6)), now: 0)
        XCTAssertEqual(follower.update([], now: 3000), .searching)
        let face = box(.face, 0.45, 0.3, 0.08, id: 9)
        XCTAssertEqual(follower.update([face], now: 3100), .seen)
        XCTAssertEqual(follower.target, face)
    }

    func testSomeoneElseIsNotTakenUp() {
        var follower = SubjectPick.Follower(box(.face, 0.3, 0.3, 0.1, id: 1), now: 0)
        // A body that doesn't hold where the face was, a face far off, a cat where it was.
        let elsewhere = [SubjectPick.Detection(kind: .humanBody, id: 4, rect: CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.8)),
                         box(.face, 0.75, 0.3, 0.1, id: 5), box(.catHead, 0.3, 0.3, 0.1)]
        XCTAssertEqual(follower.update(elsewhere, now: 1000), .searching)
        XCTAssertEqual(follower.update(elsewhere, now: 5000), .searching)
        XCTAssertEqual(follower.target.kind, .face)
        XCTAssertEqual(follower.target.rect.midX, 0.3, accuracy: 1e-9)
    }

    /** The patch sees the subject while the detector doesn't: the lock holds and moves with it. */
    func testAGlimpseKeepsTheFollowerAliveAndMovesWhereItIsLookedFor() {
        var follower = SubjectPick.Follower(box(.face, 0.3, 0.3, 0.1, id: 1), now: 0)
        XCTAssertEqual(follower.update([], now: 1000), .searching)
        follower.glimpse(CGPoint(x: 0.6, y: 0.3), now: 2000)
        // Just seen by the patch: held, not searched for (the frame mustn't flip between the two).
        XCTAssertEqual(follower.update([], now: 2100), .hidden)
        // Taken up near where the patch last saw it, far from where the detector did.
        let face = box(.face, 0.62, 0.3, 0.1, id: 6)
        XCTAssertEqual(follower.update([face], now: 5000), .seen)
        XCTAssertEqual(follower.target, face)
    }

    /** A patch left on the background sees its picture for ever: without a detector the lock still ends. */
    func testAPatchAloneDoesNotKeepADetectedSubjectForEver() {
        var follower = SubjectPick.Follower(box(.face, 0.3, 0.3, 0.1, id: 1), now: 0)
        for ms in stride(from: Int64(500), through: SubjectPick.Follower.giveUpMs, by: 500) {
            follower.glimpse(CGPoint(x: 0.3, y: 0.3), now: ms)
            XCTAssertEqual(follower.update([], now: ms), .hidden)
        }
        follower.glimpse(CGPoint(x: 0.3, y: 0.3), now: SubjectPick.Follower.giveUpMs + 500)
        XCTAssertEqual(follower.update([], now: SubjectPick.Follower.giveUpMs + 500), .lost)
    }

    func testReacquireTakesAShrunkBoxsReturnHoldingItsMiddle() {
        // The box shrank to the part a hand left visible (top of a body), then the whole body came back.
        let last = SubjectPick.Detection(kind: .humanBody, id: 1, rect: CGRect(x: 0.4, y: 0.1, width: 0.1, height: 0.1))
        let whole = SubjectPick.Detection(kind: .humanBody, id: 2, rect: CGRect(x: 0.3, y: 0.05, width: 0.35, height: 0.9))
        XCTAssertEqual(SubjectPick.reacquire(last, in: [whole], otherId: true), whole)
    }

    /** A patch being searched for is handed to a detection only where the subject was, at a likely size. */
    func testADetectionTakesOverALostPatchOnlyWhereItWas() {
        let person = SubjectPick.Detection(kind: .humanBody, id: 1, rect: CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.6))
        let face = box(.face, 0.45, 0.3, 0.08, id: 2)
        let alike: (CGPoint) -> Float = { _ in 0.75 }
        XCTAssertEqual(SubjectPick.takeOver(at: CGPoint(x: 0.45, y: 0.6), size: CGSize(width: 0.25, height: 0.5),
                                            in: [person, face], likeness: alike), person)
        XCTAssertEqual(SubjectPick.takeOver(at: CGPoint(x: 0.45, y: 0.3), size: nil, in: [person, face], likeness: alike),
                       face)
        XCTAssertNil(SubjectPick.takeOver(at: CGPoint(x: 0.8, y: 0.6), size: nil, in: [person, face], likeness: alike))
        // A small thing tapped on the body: the whole person is not it.
        XCTAssertNil(SubjectPick.takeOver(at: CGPoint(x: 0.45, y: 0.6), size: CGSize(width: 0.05, height: 0.05),
                                          in: [person], likeness: alike))
        // Someone walking in front of the subject: there and at their middle the picture isn't the subject.
        XCTAssertNil(SubjectPick.takeOver(at: CGPoint(x: 0.45, y: 0.6), size: CGSize(width: 0.25, height: 0.5),
                                          in: [person], likeness: { _ in 0.2 }))
        // Still the subject at its middle: taken.
        XCTAssertEqual(SubjectPick.takeOver(at: CGPoint(x: 0.45, y: 0.6), size: nil, in: [person],
                                            likeness: { $0.y == 0.5 ? 0.7 : 0.1 }), person)
    }

    func testReacquireKeepsTheKindAndStaysNearTheLastPlace() {
        let last = box(.humanBody, 0.3, 0.3, 0.1)
        XCTAssertNil(SubjectPick.reacquire(last, in: [box(.dogBody, 0.3, 0.3, 0.1), box(.humanBody, 0.9, 0.9, 0.1)],
                                           otherId: true))
        let near = box(.humanBody, 0.35, 0.32, 0.1)
        XCTAssertEqual(SubjectPick.reacquire(last, in: [box(.humanBody, 0.45, 0.3, 0.1), near], otherId: false), near)
    }

    /** The same spot as focusAt's device point: back (y, 1 - x), selfie (y, x). */
    /** A hand passes: the body holds the lock, then the face is back. Its name is said again. */
    func testAFaceTakenBackFromTheBodyIsNamedAgain() {
        var follower = SubjectPick.Follower(box(.face, 0.5, 0.3, 0.1, id: 1), now: 0)
        var cue = SubjectPick.NameCue()
        let body = SubjectPick.Detection(kind: .humanBody, id: 7, rect: CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.7))
        XCTAssertEqual(follower.update([body], now: 100), .hidden)
        XCTAssertFalse(cue.moved(found: false, hidden: false, standIn: follower.standingIn))
        XCTAssertEqual(follower.update([body], now: 600), .seen)
        XCTAssertTrue(follower.standingIn)
        XCTAssertFalse(cue.moved(found: false, hidden: true, standIn: true))
        // The body takes over with no search shown: the hand is still there, nothing to say yet.
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: true))
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: true))
        XCTAssertEqual(follower.update([body, box(.face, 0.52, 0.32, 0.1, id: 2)], now: 3000), .seen)
        XCTAssertFalse(follower.standingIn)
        XCTAssertTrue(cue.moved(found: true, hidden: false, standIn: follower.standingIn))
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: false))
    }

    /** Searched for (the dashed brackets showed), then found on the body: said at once. */
    func testAStandInFoundAfterSearchingIsNamed() {
        var cue = SubjectPick.NameCue()
        cue.searched()
        XCTAssertTrue(cue.moved(found: true, hidden: false, standIn: true))
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: true))
        XCTAssertTrue(cue.moved(found: true, hidden: false, standIn: false))
    }

    /** Searched for, then a frame without it (frames paused): the next sighting still names it. */
    func testASightingAfterSearchingIsNamedOnce() {
        var cue = SubjectPick.NameCue()
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: false))
        cue.searched()
        XCTAssertFalse(cue.moved(found: false, hidden: false, standIn: false))
        XCTAssertTrue(cue.moved(found: true, hidden: false, standIn: false))
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: false))
        // A miss too short to show says nothing.
        XCTAssertFalse(cue.moved(found: false, hidden: false, standIn: false))
        XCTAssertFalse(cue.moved(found: true, hidden: false, standIn: false))
    }

    func testAMaskPartsOutlineRunsAlongItsEdge() throws {
        let shape = try XCTUnwrap(ObjectShape.find(width: 40, height: 30, bits: bits(40, 30) { x, y in
            x >= 2 && x < 38 && y >= 3 && y < 24
        }, at: CGPoint(x: 0.5, y: 0.5)))
        XCTAssertEqual(shape.box.width, 0.9, accuracy: 1e-9)
        XCTAssertTrue(shape.outline.contains(CGPoint(x: 2.5 / 40, y: 3.5 / 30)))
        XCTAssertTrue(shape.outline.allSatisfy { p in
            let x = Int(p.x * 40), y = Int(p.y * 30)
            return x == 2 || x == 37 || y == 3 || y == 23
        })
        // Carried from a crop to the picture with the box.
        let out = try XCTUnwrap(SubjectPick.uncrop(shape, crop: CGRect(x: 100, y: 100, width: 200, height: 150),
                                                   in: CGSize(width: 1000, height: 1000)))
        XCTAssertTrue(out.outline.contains(CGPoint(x: (100 + 2.5 / 40 * 200) / 1000, y: (100 + 3.5 / 30 * 150) / 1000)))
    }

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

    func testVisionLooksUprightByGravityAndComesBackAsShown() {
        let buffer = CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4)
        for turn in 0...1 {
            for held in 0...3 {
                for mirror in [false, true] {
                    let t = SubjectPick.visionTurns(turn: turn, held: held, mirror: mirror)
                    let seen = SubjectPick.turned(buffer, turns: t.look, mirror: false)
                    let shown = SubjectPick.turned(buffer, turns: turn, mirror: mirror)
                    let back = SubjectPick.turned(seen, turns: t.back, mirror: mirror)
                    // Upright by gravity: the shown picture turned by the hold, mirrored back for the selfie camera.
                    var level = SubjectPick.turned(shown, turns: held, mirror: false)
                    if mirror { level = SubjectPick.turned(level, turns: 0, mirror: true) }
                    for (a, b) in [(back, shown), (seen, level)] {
                        XCTAssertEqual(a.minX, b.minX, accuracy: 1e-9)
                        XCTAssertEqual(a.minY, b.minY, accuracy: 1e-9)
                        XCTAssertEqual(a.width, b.width, accuracy: 1e-9)
                        XCTAssertEqual(a.height, b.height, accuracy: 1e-9)
                    }
                }
            }
        }
    }

    private func bits(_ w: Int, _ h: Int, _ set: (Int, Int) -> Bool) -> [Bool] {
        (0..<(w * h)).map { set($0 % w, $0 / w) }
    }

    func testTheObjectUnderTheTapIsItsConnectedPart() throws {
        // Two things side by side: only the tapped one.
        let two = bits(100, 100) { x, y in ((20..<40).contains(x) && (10..<60).contains(y)) || ((70..<90).contains(x) && (20..<30).contains(y)) }
        let found = try XCTUnwrap(ObjectShape.find(width: 100, height: 100, bits: two, at: CGPoint(x: 0.3, y: 0.3)))
        XCTAssertEqual(found.box, CGRect(x: 0.2, y: 0.1, width: 0.2, height: 0.5))
        XCTAssertEqual(found.seed.x, 0.305, accuracy: 0.006)
        XCTAssertEqual(found.seed.y, 0.35, accuracy: 0.006)
        XCTAssertNil(ObjectShape.find(width: 100, height: 100, bits: two, at: CGPoint(x: 0.55, y: 0.8)))
        XCTAssertNil(ObjectShape.find(width: 100, height: 100, bits: bits(100, 100) { _, _ in true },
                                      at: CGPoint(x: 0.5, y: 0.5)))
    }

    /** A ring (a clock's rim): its centroid is off it, so the seed is its nearest pixel. */
    func testTheSeedOfARingIsOnTheRing() throws {
        let ring = bits(101, 101) { x, y in
            let d = hypot(Double(x - 50), Double(y - 50))
            return d >= 20 && d <= 30
        }
        let found = try XCTUnwrap(ObjectShape.find(width: 101, height: 101, bits: ring, at: CGPoint(x: 0.75, y: 0.5)))
        XCTAssertTrue(ring[Int(found.seed.y * 101) * 101 + Int(found.seed.x * 101)])
        XCTAssertEqual(found.box.midX, 0.5, accuracy: 0.01)
    }

    /** A cup held in front of a person is the cup; the person's own silhouette and any face stand. */
    func testABoxMuchBiggerThanTheTappedObjectDoesNotStand() {
        let torso = SubjectPick.Detection(kind: .humanBody, id: 1, rect: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.6))
        let cup = CGRect(x: 0.45, y: 0.5, width: 0.08, height: 0.1)
        XCTAssertFalse(SubjectPick.keeps(torso, object: cup))
        XCTAssertTrue(SubjectPick.keeps(torso, object: CGRect(x: 0.32, y: 0.32, width: 0.34, height: 0.55)))
        XCTAssertTrue(SubjectPick.keeps(box(.face, 0.5, 0.5, 0.4), object: cup))
        XCTAssertTrue(SubjectPick.keeps(box(.catHead, 0.5, 0.5, 0.4), object: cup))
    }

    func testTheCropStaysInsideAndRefusesACutObject() throws {
        let size = CGSize(width: 768, height: 1024)
        let corner = SubjectPick.cropRect(around: CGPoint(x: 0.99, y: 0.01), in: size)
        XCTAssertEqual(corner, CGRect(x: 461, y: 0, width: 307, height: 307))
        let crop = SubjectPick.cropRect(around: CGPoint(x: 0.5, y: 0.5), in: size)
        let small = ObjectShape(box: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), seed: CGPoint(x: 0.5, y: 0.5))
        let back = try XCTUnwrap(SubjectPick.uncrop(small, crop: crop, in: size))
        XCTAssertEqual(back.seed.x, 0.5, accuracy: 0.002)
        XCTAssertEqual(back.seed.y, 0.5, accuracy: 0.002)
        XCTAssertEqual(back.box.width, 0.5 * 307 / 768, accuracy: 0.001)
        let cut = ObjectShape(box: CGRect(x: 0, y: 0.25, width: 0.5, height: 0.5), seed: CGPoint(x: 0.2, y: 0.5))
        XCTAssertNil(SubjectPick.uncrop(cut, crop: crop, in: size))
        XCTAssertNotNil(SubjectPick.uncrop(cut, crop: crop, in: size, allowCut: true))
        // The same side of the picture's own edge cuts nothing.
        let left = SubjectPick.cropRect(around: CGPoint(x: 0.02, y: 0.5), in: size)
        XCTAssertNotNil(SubjectPick.uncrop(cut, crop: left, in: size))
    }

    func testATallThingCutByTheSquareIsSearchedAgainAroundWhatWasSeen() throws {
        // The phone's case: a vape standing on a desk, tapped near its foot; the square around the tap cut its top.
        let size = CGSize(width: 1181, height: 1574)
        let tap = CGPoint(x: 0.3726, y: 0.5604)
        let square = SubjectPick.cropRect(around: tap, in: size)
        let mask = ObjectShape(box: CGRect(x: 0.27, y: 0, width: 0.28, height: 0.72), seed: CGPoint(x: 0.4, y: 0.5))
        XCTAssertNil(SubjectPick.uncrop(mask, crop: square, in: size))
        let seen = try XCTUnwrap(SubjectPick.uncrop(mask, crop: square, in: size, allowCut: true))
        let grown = SubjectPick.grownSquare(around: seen.box, in: size, least: square.width)
        // Larger, reaching up past the cut side, holding what was seen with room, and inside the picture.
        XCTAssertGreaterThan(grown.width, square.width)
        XCTAssertEqual(grown.width, grown.height)
        XCTAssertLessThan(grown.minY, square.minY)
        let seenPx = CGRect(x: seen.box.minX * size.width, y: seen.box.minY * size.height,
                            width: seen.box.width * size.width, height: seen.box.height * size.height)
        XCTAssertTrue(grown.insetBy(dx: 20, dy: 20).contains(seenPx))
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(grown))
        // The vape's top (y 585 px) is inside now.
        XCTAssertLessThan(grown.minY, 585)
    }

    func testTheGrownSquareStaysInsideAtThePicturesEdge() {
        let size = CGSize(width: 1000, height: 750)
        // Cut part along the picture's top edge, and one taller than the picture's short side.
        let top = SubjectPick.grownSquare(around: CGRect(x: 0.4, y: 0, width: 0.1, height: 0.3), in: size, least: 300)
        XCTAssertEqual(top.minY, 0)
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(top))
        let tall = SubjectPick.grownSquare(around: CGRect(x: 0.9, y: 0, width: 0.1, height: 1), in: size, least: 300)
        XCTAssertEqual(tall.width, 750)
        XCTAssertEqual(tall.maxX, 1000)
        // Never smaller than the square before.
        let tiny = SubjectPick.grownSquare(around: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.01), in: size, least: 300)
        XCTAssertEqual(tiny.width, 300)
    }

    func testTheSmallestObjectnessBoxHoldingTheTapFramesIt() throws {
        let size = CGSize(width: 1000, height: 1000)
        let crop = CGRect(x: 300, y: 300, width: 400, height: 400)
        let tap = CGPoint(x: 0.5, y: 0.5)
        let boxes = [CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.6),
                     CGRect(x: 0.7, y: 0.7, width: 0.1, height: 0.1)]
        let shape = try XCTUnwrap(SubjectPick.smallestBox(boxes, holding: tap, crop: crop, in: size))
        XCTAssertEqual(shape.box.width, 0.08, accuracy: 1e-6)
        XCTAssertEqual(shape.box.height, 0.24, accuracy: 1e-6)
        // Cut by the square's side, or nearly all of it: nothing.
        XCTAssertNil(SubjectPick.smallestBox([CGRect(x: 0, y: 0.2, width: 0.6, height: 0.5)], holding: tap, crop: crop,
                                             in: size))
        XCTAssertNil(SubjectPick.smallestBox([CGRect(x: 0.02, y: 0.02, width: 0.96, height: 0.96)], holding: tap,
                                             crop: crop, in: size))
    }

    func testAMaskOfNearlyEverythingIsNotTheTappedThing() {
        XCTAssertTrue(SubjectPick.nearlyWhole(CGRect(x: 0, y: 0.1, width: 0.95, height: 0.8)))
        // A person filling most of the height.
        XCTAssertFalse(SubjectPick.nearlyWhole(CGRect(x: 0.2, y: 0.05, width: 0.6, height: 0.9)))
    }

    func testTheTrackersWindowFollowsDigitalZoom() {
        XCTAssertEqual(SubjectPick.Window.over(zoom: 1).zoom, 1)
        XCTAssertEqual(SubjectPick.Window.over(zoom: 1.2).zoom, 1)
        XCTAssertEqual(SubjectPick.Window.over(zoom: 2.5).zoom, 2, accuracy: 1e-6)
        XCTAssertEqual(SubjectPick.Window.over(zoom: 10).zoom, SubjectPick.Window.maxZoom)
        let w = SubjectPick.Window(zoom: 2)
        let copied = w.inside(CGPoint(x: 0.6, y: 0.4))
        XCTAssertEqual(copied.x, 0.7, accuracy: 1e-9)
        XCTAssertEqual(copied.y, 0.3, accuracy: 1e-9)
        let back = w.outside(w.inside(CGPoint(x: 0.61, y: 0.33)))
        XCTAssertEqual(back.x, 0.61, accuracy: 1e-9)
        XCTAssertEqual(back.y, 0.33, accuracy: 1e-9)
        XCTAssertEqual(w.inside(CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.2)).width, 0.2, accuracy: 1e-9)
        XCTAssertTrue(w.holds(CGPoint(x: 0.3, y: 0.7)))
        XCTAssertFalse(w.holds(CGPoint(x: 0.2, y: 0.5)))
        XCTAssertFalse(w.differs(from: SubjectPick.Window(zoom: 2.05)))
        XCTAssertTrue(w.differs(from: SubjectPick.Window(zoom: 2.3)))
        XCTAssertTrue(SubjectPick.Window(zoom: 1.02).differs(from: SubjectPick.Window()))
    }

    func testTheNameIsTheMostSpecificSureClass() {
        XCTAssertEqual(SubjectPick.name(classes: [("toy", 0.9), ("figurine", 0.6)]), "Figurine")
        XCTAssertEqual(SubjectPick.name(classes: [("clock", 0.5), ("timepiece", 0.6)]), "Clock")
        XCTAssertNil(SubjectPick.name(classes: [("clock", 0.2), ("material", 0.9)]))
        XCTAssertEqual(SubjectPick.name(.humanFullBody), "Person")
        XCTAssertEqual(SubjectPick.name(.dogHead), "Dog")
    }

    func testAFollowerRebasedAfterAPauseIsNotLost() {
        var follower = SubjectPick.Follower(box(.face, 0.5, 0.5, 0.2, id: 1), now: 0)
        follower.rebase(now: 60_000)
        XCTAssertEqual(follower.update([], now: 60_100), .hidden)
    }

    func testPatchScaleFollowsTheBoxWithinLimits() {
        let scale = { (side: Double) in
            SubjectPick.patchScale(CGRect(x: 0, y: 0, width: side, height: side), width: 240, height: 320)
        }
        XCTAssertEqual(scale(0.01), 0.6)
        XCTAssertEqual(scale(0.08), 0.6, accuracy: 0.001)
        XCTAssertEqual(scale(0.11), 0.66, accuracy: 0.001)
        XCTAssertEqual(scale(0.25), 1.5, accuracy: 0.001)
        XCTAssertEqual(scale(0.9), 3)
    }

    func testTheMarkHoldsStillAgainstShakeAndKeepsUpWithAMove() {
        var smoother = SubjectPick.MarkSmoother()
        let size = CGSize(width: 0.2, height: 0.3)
        var shaken: [CGFloat] = []
        for i in 0..<30 {
            let c = CGPoint(x: 0.5 + (i % 2 == 0 ? 0.004 : -0.004), y: 0.5)
            shaken.append(smoother.update(SubjectPick.Mark(centre: c, size: size), time: Double(i) / 15).centre.x)
        }
        let tail = shaken.suffix(10)
        XCTAssertLessThan(tail.max()! - tail.min()!, 0.004)
        // A steady move of 0.3 frame widths a second is followed closely.
        var last = SubjectPick.Mark(centre: .zero)
        for i in 30..<60 {
            let c = CGPoint(x: 0.5 + 0.02 * Double(i - 30), y: 0.5)
            last = smoother.update(SubjectPick.Mark(centre: c, size: size), time: Double(i) / 15)
        }
        XCTAssertEqual(last.centre.x, 0.5 + 0.02 * 29, accuracy: 0.03)
        XCTAssertEqual(last.size?.width ?? 0, 0.2, accuracy: 0.001)
    }

    func testAnOldBoxIsCarriedByThePatch() {
        let box = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let moved = SubjectPick.carried(box, patchThen: CGPoint(x: 0.5, y: 0.45), patchNow: CGPoint(x: 0.56, y: 0.44))
        XCTAssertEqual(moved.x, 0.56, accuracy: 1e-9)
        XCTAssertEqual(moved.y, 0.49, accuracy: 1e-9)
        // A patch that ran off isn't the subject.
        let stayed = SubjectPick.carried(box, patchThen: CGPoint(x: 0.5, y: 0.5), patchNow: CGPoint(x: 0.9, y: 0.5))
        XCTAssertEqual(stayed, CGPoint(x: 0.5, y: 0.5))
    }

    /** A segmentation mask is read from its buffer, whatever its number format, and cut at half its top. */
    func testAMaskBufferIsReadAndCutAtHalfItsTop() throws {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 8, 4, kCVPixelFormatType_OneComponent8, nil, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<4 {
            for x in 0..<8 { base.storeBytes(of: x >= 4 && y < 2 ? 204 : 51, toByteOffset: y * stride + x, as: UInt8.self) }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let values = try XCTUnwrap(TrackPixels.values(buffer, width: 4, height: 2))
        XCTAssertEqual(values, [0.2, 0.2, 0.8, 0.8, 0.2, 0.2, 0.2, 0.2])
        let cut = TrackPixels.upperHalf(values, floor: 0.25)
        XCTAssertEqual(cut.top, 0.8, accuracy: 1e-6)
        XCTAssertEqual(cut.bits, [false, false, true, true, false, false, false, false])
        XCTAssertNil(TrackPixels.upperHalf(values, floor: 0.9).bits)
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

    /** The name stands under the brackets, above them without room below, and inside the picture always. */
    func testTheNameStaysInsideThePicture() {
        let picture = CGSize(width: 300, height: 400)
        let label = CGSize(width: 80, height: 16)
        func inside(_ p: CGPoint, _ size: CGSize) -> Bool {
            CGRect(origin: .zero, size: picture).contains(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2,
                                                                 width: size.width, height: size.height))
        }
        // Below a small thing in the middle.
        let below = SubjectPick.labelPosition(CGRect(x: 100, y: 100, width: 100, height: 100), picture: picture,
                                              turns: 0, label: label)
        XCTAssertEqual(below.x, 150)
        XCTAssertEqual(below.y, 200 + SubjectPick.labelGap + 8)
        // Above one at the bottom.
        let above = SubjectPick.labelPosition(CGRect(x: 100, y: 300, width: 100, height: 100), picture: picture,
                                              turns: 0, label: label)
        XCTAssertEqual(above.y, 300 - SubjectPick.labelGap - 8)
        // A tall thing leaves room on neither side: the name sits over it, inside the picture.
        let tall = SubjectPick.labelPosition(CGRect(x: 100, y: 0, width: 100, height: 400), picture: picture,
                                             turns: 0, label: label)
        XCTAssertTrue(inside(tall, label))
        // A long name beside the edge is kept off it, whatever its width.
        let long = CGSize(width: 200, height: 16)
        let edge = SubjectPick.labelPosition(CGRect(x: 0, y: 100, width: 40, height: 40), picture: picture, turns: 0,
                                             label: long)
        XCTAssertTrue(inside(edge, long))
        XCTAssertEqual(edge.x, 100 + SubjectPick.labelMargin)
        // Turned a quarter (held sideways): screen "down" is the picture's +x, and the label lies across.
        let turned = SubjectPick.labelPosition(CGRect(x: 100, y: 100, width: 100, height: 100), picture: picture,
                                               turns: 1, label: label)
        XCTAssertEqual(turned.x, 200 + SubjectPick.labelGap + 8)
        XCTAssertEqual(turned.y, 150)
        XCTAssertTrue(inside(turned, CGSize(width: 16, height: 80)))
    }

    func testOnlyAMoveOfAFewPercentSetsTheFocusBoxAgain() {
        let at = CGPoint(x: 0.5, y: 0.5)
        XCTAssertFalse(SubjectPick.refocuses(from: at, to: CGPoint(x: 0.52, y: 0.49)))
        XCTAssertTrue(SubjectPick.refocuses(from: at, to: CGPoint(x: 0.53, y: 0.5)))
        XCTAssertTrue(SubjectPick.refocuses(from: at, to: CGPoint(x: 0.5, y: 0.46)))
    }

    func testVideoMovesTheFocusBoxOnlyForALargerMove() {
        let at = CGPoint(x: 0.5, y: 0.5)
        XCTAssertFalse(SubjectPick.refocuses(from: at, to: CGPoint(x: 0.54, y: 0.5), video: true))
        XCTAssertTrue(SubjectPick.refocuses(from: at, to: CGPoint(x: 0.56, y: 0.5), video: true))
    }

    func testAFollowedSubjectNeverReMetersInVideoAndSeldomInPhoto() {
        let at = CGPoint(x: 0.5, y: 0.5), far = CGPoint(x: 0.8, y: 0.2), near = CGPoint(x: 0.53, y: 0.52)
        // A tap or release always meters, in both modes.
        XCTAssertTrue(SubjectPick.remeters(follow: false, video: true, from: at, to: far, sinceLast: 0))
        XCTAssertTrue(SubjectPick.remeters(follow: false, video: false, from: at, to: at, sinceLast: 0))
        // Video: the exposure stays where the tap metered, however far and however long.
        XCTAssertFalse(SubjectPick.remeters(follow: true, video: true, from: at, to: far, sinceLast: 60))
        // Photo: only a real move, and not more often than the interval.
        XCTAssertFalse(SubjectPick.remeters(follow: true, video: false, from: at, to: near, sinceLast: 60))
        XCTAssertFalse(SubjectPick.remeters(follow: true, video: false, from: at, to: far,
                                            sinceLast: SubjectPick.remeterInterval / 2))
        XCTAssertTrue(SubjectPick.remeters(follow: true, video: false, from: at, to: far,
                                           sinceLast: SubjectPick.remeterInterval))
    }

    /** The grey copy as before the offsets were worked out once: each pixel the mean of a 4 x 4 grid of samples. */
    private func referenceGrey(_ px: [UInt8], _ bw: Int, _ bh: Int, rotation: Int, mirror: Bool, maxDimension: Int,
                               zoom: Double) -> (Int, Int, [UInt8]) {
        let turned = rotation % 2 == 1
        let uw = turned ? bh : bw, uh = turned ? bw : bh
        let scale = min(1, Double(maxDimension) / Double(max(uw, uh)))
        let w = max(1, Int((Double(uw) * scale).rounded())), h = max(1, Int((Double(uh) * scale).rounded()))
        let sub = 4
        func inside(_ u: Double) -> Double { 0.5 + (u - 0.5) / max(1, zoom) }
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for j in 0..<sub {
                    let v = inside((Double(y * sub + j) + 0.5) / Double(h * sub))
                    for i in 0..<sub {
                        var u = inside((Double(x * sub + i) + 0.5) / Double(w * sub))
                        if mirror { u = 1 - u }
                        let b: (Double, Double)
                        switch rotation {
                        case 1: b = (v, 1 - u)
                        case 2: b = (1 - u, 1 - v)
                        case 3: b = (1 - v, u)
                        default: b = (u, v)
                        }
                        let bx = min(bw - 1, Int(b.0 * Double(bw))), by = min(bh - 1, Int(b.1 * Double(bh)))
                        let p = (by * bw + bx) * 4
                        sum += (Int(px[p + 2]) * 54 + Int(px[p + 1]) * 183 + Int(px[p]) * 19) >> 8
                    }
                }
                out[y * w + x] = UInt8(sum / (sub * sub))
            }
        }
        return (w, h, out)
    }

    /** The reused copier gives the same copy as the plain loop, for every turn and mirror, frame after frame. */
    func testTheGreyCopyIsTheSameMadeOnceOrAgain() throws {
        let bw = 96, bh = 72
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, bw, bh, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try XCTUnwrap(made)
        var px = [UInt8](repeating: 0, count: bw * bh * 4)
        var seed: UInt32 = 12345
        for i in px.indices {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            px[i] = UInt8(seed >> 24)
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<bh {
            for x in 0..<(bw * 4) { base.storeBytes(of: px[y * bw * 4 + x], toByteOffset: y * stride + x, as: UInt8.self) }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let copier = TrackPixels.GreyCopier()
        var kept: [[UInt8]] = []
        for rotation in 0..<4 {
            for mirror in [false, true] {
                for _ in 0..<2 {
                    let got = try XCTUnwrap(copier.grey(buffer, rotation: rotation, mirror: mirror, maxDimension: 24))
                    let want = referenceGrey(px, bw, bh, rotation: rotation, mirror: mirror, maxDimension: 24, zoom: 1)
                    XCTAssertEqual(got.0, want.0)
                    XCTAssertEqual(got.1, want.1)
                    XCTAssertEqual(got.2, want.2, "rotation \(rotation) mirror \(mirror)")
                    // A copy kept by its caller isn't changed by the next one.
                    kept.append(got.2)
                    XCTAssertEqual(kept.last, want.2)
                }
            }
        }
        XCTAssertEqual(kept[0], referenceGrey(px, bw, bh, rotation: 0, mirror: false, maxDimension: 24, zoom: 1).2)
    }
}
