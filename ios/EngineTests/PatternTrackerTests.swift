import XCTest
@testable import RawBoyEngine

/**
 * The camera's subject tracker on synthetic frames: the cases of PatternTrackerTest.kt, and the search after a loss,
 * the stored views and the ambiguity test, which are iOS only.
 */
final class PatternTrackerTests: XCTestCase {
    private let w = 320
    private let h = 240
    private lazy var background = texture(seed: 1, w, h)
    private lazy var subject = texture(seed: 2, 40, 40)

    /** A textured 3x3-smoothed noise image (a small LCG, so no platform random), as a busy background or subject. */
    private func texture(seed: UInt64, _ tw: Int, _ th: Int) -> [Int] {
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        let raw = (0..<(tw * th)).map { _ -> Int in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 56)
        }
        return (0..<(tw * th)).map { i in
            let x = i % tw, y = i / tw
            var s = 0, n = 0
            for dy in -1...1 {
                for dx in -1...1 where (0..<tw).contains(x + dx) && (0..<th).contains(y + dy) {
                    s += raw[(y + dy) * tw + x + dx]
                    n += 1
                }
            }
            return s / n
        }
    }

    /** img box-blurred radius px each way (a box of that radius, twice: soft shading), stretched to full contrast. */
    private func smooth(_ img: [Int], _ radius: Int) -> [Int] {
        var cur = img
        for _ in 0..<2 {
            let prev = cur
            cur = (0..<(w * h)).map { i in
                let x = i % w, y = i / w
                var s = 0, n = 0
                for dy in -radius...radius {
                    for dx in -radius...radius where (0..<w).contains(x + dx) && (0..<h).contains(y + dy) {
                        s += prev[(y + dy) * w + x + dx]
                        n += 1
                    }
                }
                return s / n
            }
        }
        let lo = cur.min() ?? 0, hi = cur.max() ?? 255
        return cur.map { ($0 - lo) * 255 / max(1, hi - lo) }
    }

    /** The background with the subject's top left at (sx, sy); gain scales the whole frame (exposure). */
    private func frame(_ sx: Int, _ sy: Int, gain: Float = 1, covered: Bool = false) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let inside = (0..<40).contains(x - sx) && (0..<40).contains(y - sy)
                let v = inside ? (covered ? 128 : subject[(y - sy) * 40 + x - sx]) : background[y * w + x]
                out[y * w + x] = UInt8(min(max(Int(Float(v) * gain), 0), 255))
            }
        }
        return out
    }

    func testFollowsAMovingSubject() throws {
        let t = PatternTracker()
        var sx = 60
        let sy = 100
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(sx, sy), x: Float(sx + 20) / Float(w),
                              y: Float(sy + 20) / Float(h), now: 0))
        for i in 1...25 {
            sx += 7
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(sx, sy + i), now: Int64(i) * 66))
            XCTAssertFalse(r.lost)
            XCTAssertEqual(r.x, Float(sx + 20) / Float(w), accuracy: 2 / Float(w))
            XCTAssertEqual(r.y, Float(sy + i + 20) / Float(h), accuracy: 2 / Float(h))
        }
    }

    func testKeepsFollowingThroughAnExposureChange() throws {
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(104, 82, gain: 0.6), now: 66))
        XCTAssertFalse(r.lost)
        XCTAssertEqual(r.x, 124 / Float(w), accuracy: 2 / Float(w))
        XCTAssertEqual(r.y, 102 / Float(h), accuracy: 2 / Float(h))
    }

    /** A move of half a pixel is measured between pixels, not rounded to one. */
    func testAHalfPixelMoveIsMeasuredBetweenPixels() throws {
        let t = PatternTracker()
        let a = frame(100, 80), b = frame(101, 80)
        let half = zip(a, b).map { UInt8((Int($0.0) + Int($0.1)) / 2) }
        XCTAssertTrue(t.start(width: w, height: h, grey: a, x: 120 / Float(w), y: 100 / Float(h), now: 0))
        let r = try XCTUnwrap(t.update(width: w, height: h, grey: half, now: 66))
        XCTAssertEqual(r.x * Float(w), 120.5, accuracy: 0.25)
        XCTAssertEqual(r.y * Float(h), 100, accuracy: 0.25)
    }

    func testTheParabolasTopStaysWithinHalfAStep() {
        XCTAssertEqual(PatternTracker.peak(0.5, 0.9, 0.5), 0)
        XCTAssertEqual(PatternTracker.peak(0.5, 0.9, 0.7), 1.0 / 6, accuracy: 1e-6)
        XCTAssertEqual(PatternTracker.peak(0.9, 0.5, 0.9), 0)
        XCTAssertEqual(PatternTracker.peak(0.1, 0.9, 0.95), 0.5)
    }

    /** The middle of a frame at twice the size, as a copy taken through digital zoom. */
    private func middle(_ f: [UInt8]) -> [UInt8] {
        (0..<(w * h)).map { i in
            let x = Float(i % w) / 2 + Float(w) / 4 - 0.25, y = Float(i / w) / 2 + Float(h) / 4 - 0.25
            let ix = Int(x), iy = Int(y)
            let tx = x - Float(ix), ty = y - Float(iy)
            func v(_ x: Int, _ y: Int) -> Float { Float(f[min(y, h - 1) * w + min(x, w - 1)]) }
            let top = v(ix, iy) * (1 - tx) + v(ix + 1, iy) * tx
            let bottom = v(ix, iy + 1) * (1 - tx) + v(ix + 1, iy + 1) * tx
            return UInt8(top * (1 - ty) + bottom * ty)
        }
    }

    /** Digital zoom moves what the copy shows: the patch goes with it. */
    func testAReframedPatchIsFoundInTheZoomedCopy() throws {
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(160, 110), x: 180 / Float(w), y: 130 / Float(h), now: 0))
        t.reframe(2)
        XCTAssertEqual(t.scale, 2)
        let r = try XCTUnwrap(t.update(width: w, height: h, grey: middle(frame(160, 110)), now: 66))
        XCTAssertTrue(r.found)
        XCTAssertEqual(r.x * Float(w), 160 + (180 - 160) * 2, accuracy: 3)
        XCTAssertEqual(r.y * Float(h), 120 + (130 - 120) * 2, accuracy: 3)
    }

    /** A patch sized to a larger object is followed at that size. */
    func testFollowsAPatchStartedAtALargerScale() throws {
        let tracker = PatternTracker()
        XCTAssertTrue(tracker.start(width: w, height: h, grey: frame(100, 100), x: Float(120) / Float(w),
                                    y: Float(120) / Float(h), now: 0, scale: 1.6))
        let r = try XCTUnwrap(tracker.update(width: w, height: h, grey: frame(106, 103), now: 66))
        XCTAssertTrue(r.found)
        XCTAssertEqual(r.scale, 1.6, accuracy: 0.2)
        XCTAssertEqual(r.x * Float(w), 126, accuracy: 3)
        XCTAssertEqual(r.y * Float(h), 123, accuracy: 3)
    }

    /** A flat black screen with a lighter bezel on a plain wall: `dx`, `dy` move the camera. */
    private func screen(_ dx: Int, _ dy: Int) -> [UInt8] {
        var g = [UInt8](repeating: 150, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let u = x + dx, v = y + dy
                if u >= 60 && u < 260 && v >= 60 && v < 180 { g[y * w + x] = 60 }
                if u >= 66 && u < 254 && v >= 66 && v < 174 { g[y * w + x] = 15 }
            }
        }
        return g
    }

    /** The outline of that screen's mask, as shares of the frame. */
    private var screenOutline: [CGPoint] {
        let across = stride(from: 60, through: 260, by: 10).flatMap { [($0, 60), ($0, 180)] }
        let down = stride(from: 60, through: 180, by: 10).flatMap { [(60, $0), (260, $0)] }
        return (across + down).map { CGPoint(x: Double($0.0) / Double(w), y: Double($0.1) / Double(h)) }
    }

    /** A large plain object is followed by a corner of its outline, not refused for its plain middle. */
    func testAPlainScreenIsFollowedByACornerOfItsOutline() throws {
        let tracker = PatternTracker()
        XCTAssertFalse(tracker.start(width: w, height: h, grey: screen(0, 0), x: 0.5, y: 0.5, now: 0, scale: 3))
        let spots = PatternTracker.texturedSpots(width: w, height: h, grey: screen(0, 0), candidates: screenOutline,
                                                 scale: 1.5)
        let spot = try XCTUnwrap(spots.first)
        let x = spot.x * Double(w), y = spot.y * Double(h)
        XCTAssertLessThan(min(abs(x - 60), abs(x - 260)), 12)
        XCTAssertLessThan(min(abs(y - 60), abs(y - 180)), 12)
        XCTAssertTrue(tracker.start(width: w, height: h, grey: screen(0, 0), x: Float(spot.x), y: Float(spot.y), now: 0,
                                    scale: 1.5))
        let r = try XCTUnwrap(tracker.update(width: w, height: h, grey: screen(-8, -5), now: 66))
        XCTAssertTrue(r.found)
        XCTAssertEqual(Double(r.x) * Double(w), x + 8, accuracy: 3)
        XCTAssertEqual(Double(r.y) * Double(h), y + 5, accuracy: 3)
    }

    func testNothingPlainOffersNoSpot() {
        let grey = [UInt8](repeating: 90, count: w * h)
        XCTAssertEqual(PatternTracker.texturedSpots(width: w, height: h, grey: grey, candidates: screenOutline,
                                                    scale: 1.5), [])
    }

    /** A spot at the frame's edge is the centre `start` takes, so the object's box is placed from the right point. */
    func testASpotIsKeptInsideTheFrame() throws {
        var grey = [UInt8](repeating: 150, count: w * h)
        for y in 0..<12 { for x in 0..<12 { grey[y * w + x] = 20 } }
        let spot = try XCTUnwrap(PatternTracker.texturedSpots(width: w, height: h, grey: grey,
                                                              candidates: [CGPoint(x: 0, y: 0)], scale: 1.5).first)
        XCTAssertEqual(spot.x * Double(w), 18, accuracy: 1e-3)
        XCTAssertEqual(spot.y * Double(h), 18, accuracy: 1e-3)
    }

    func testAPlainPatchIsNotFollowed() {
        let t = PatternTracker()
        XCTAssertFalse(t.start(width: w, height: h, grey: [UInt8](repeating: 90, count: w * h), x: 0.5, y: 0.5, now: 0))
        XCTAssertFalse(t.active)
    }

    func testHoldsThroughABriefOcclusionThenLoses() throws {
        // Without the search after a loss.
        let t = PatternTracker(searchForMs: 0)
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        let held = try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: 100))
        XCTAssertFalse(held.lost)
        XCTAssertEqual(held.x, 120 / Float(w), accuracy: 1 / Float(w))
        // Back in view within the grace time: found again.
        let back = try XCTUnwrap(t.update(width: w, height: h, grey: frame(103, 80), now: 300))
        XCTAssertFalse(back.lost)
        XCTAssertGreaterThan(back.score, PatternTracker.minScore)
        // Covered for longer than lostAfterMs: lost, and nothing is followed any more.
        XCTAssertFalse(try XCTUnwrap(t.update(width: w, height: h, grey: frame(103, 80, covered: true), now: 400)).lost)
        XCTAssertTrue(try XCTUnwrap(t.update(width: w, height: h, grey: frame(103, 80, covered: true), now: 800)).lost)
        XCTAssertFalse(t.active)
    }

    func testASubjectLeavingTheFrameIsLostNotSwapped() throws {
        // A smooth room the subject leaves by the left edge; once it's gone, something a bit like it (half its
        // texture) sits where it was last seen.
        let soft = smooth(texture(seed: 4, w, h), 6)
        let other = texture(seed: 5, 40, 40)
        func room(_ sx: Int, _ sy: Int) -> [UInt8] {
            (0..<(w * h)).map { i in
                let x = i % w, y = i / w
                if (0..<40).contains(x - sx) && (0..<40).contains(y - sy) { return UInt8(subject[(y - sy) * 40 + x - sx]) }
                if sx <= -40 && (0..<40).contains(x - 2) && (0..<40).contains(y - sy) {
                    let k = (y - sy) * 40 + x - 2
                    return UInt8((subject[k] * 3 + other[k] * 2) / 5)
                }
                return UInt8(soft[i])
            }
        }
        let t = PatternTracker()
        var sx = 40
        let sy = 100
        XCTAssertTrue(t.start(width: w, height: h, grey: room(sx, sy), x: Float(sx + 20) / Float(w),
                              y: Float(sy + 20) / Float(h), now: 0))
        var lost = false
        // Long enough for the search after the loss too: it must not take the look-alike.
        for i in 1...170 {
            sx -= 6
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: room(sx, sy), now: Int64(i) * 66))
            if r.lost {
                lost = true
                break
            }
            // Followed while in view, then held near the edge: never on the background or the look-alike.
            XCTAssertLessThanOrEqual(r.x * Float(w), max(Float(sx + 20), 12) + 3, "frame \(i)")
            XCTAssertEqual(r.y, Float(sy + 20) / Float(h), accuracy: 3 / Float(h))
            XCTAssertTrue(sx > -40 || r.score < PatternTracker.minScore, "frame \(i): following the look-alike")
        }
        XCTAssertTrue(lost)
    }

    func testARepeatingPatternIsFollowedWithoutSkipping() throws {
        // A striped door: the same 16 px tile over and over (plus a little noise), panning 5 px a frame.
        let tile = texture(seed: 3, 16, 16)
        func striped(_ offset: Int, _ seed: UInt64) -> [UInt8] {
            var state = seed &* 6364136223846793005 &+ 1442695040888963407
            return (0..<(w * h)).map { i in
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let x = i % w + offset, y = i / w
                let v = Float(tile[(y % 16) * 16 + ((x % 16) + 16) % 16]) * 0.8 + 25 + Float(state >> 60)
                return UInt8(min(max(Int(v), 0), 255))
            }
        }
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: striped(0, 0), x: 0.5, y: 0.5, now: 0))
        for i in 1...20 {
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: striped(i * 5, UInt64(i)), now: Int64(i) * 66))
            XCTAssertFalse(r.lost)
            XCTAssertEqual(r.x, (Float(w) / 2 - Float(i * 5)) / Float(w), accuracy: 2 / Float(w))
        }
    }

    func testASubjectGrowingAsTheCameraApproachesIsFollowed() throws {
        // Walking up to the subject: it grows 6% a frame, from 40 to ~180 px, its centre drifting a little.
        func approach(_ z: Float, _ cx: Float, _ cy: Float) -> [UInt8] {
            (0..<(w * h)).map { i in
                let x = i % w, y = i / w
                let u = Int(floor((Float(x) + 0.5 - cx) / z + 20)), v = Int(floor((Float(y) + 0.5 - cy) / z + 20))
                return UInt8((0..<40).contains(u) && (0..<40).contains(v) ? subject[v * 40 + u] : background[i])
            }
        }
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: approach(1, 150, 120), x: 150 / Float(w), y: 120 / Float(h),
                              now: 0))
        var z: Float = 1
        for i in 1...26 {
            z *= 1.06
            let cx = 150 + Float(i)
            let cy = 120 - Float(i) * 0.5
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: approach(z, cx, cy), now: Int64(i) * 66))
            XCTAssertFalse(r.lost, "frame \(i) lost (size \(z))")
            XCTAssertEqual(r.x, cx / Float(w), accuracy: 3 / Float(w))
            XCTAssertEqual(r.y, cy / Float(h), accuracy: 3 / Float(h))
        }
    }

    /** A tracker on the subject at (100, 80) that has been covered until it searches (at 500 ms). */
    private func searchingTracker() throws -> PatternTracker {
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: 500))
        XCTAssertTrue(r.searching)
        XCTAssertFalse(r.lost)
        XCTAssertFalse(r.found)
        return t
    }

    func testASubjectComingBackElsewhereIsTakenUpAgain() throws {
        let t = try searchingTracker()
        var now: Int64 = 500
        var back: PatternTracker.Result?
        for _ in 1...10 where back == nil {
            now += 66
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160), now: now))
            XCTAssertFalse(r.lost)
            if r.found { back = r }
        }
        let r = try XCTUnwrap(back)
        XCTAssertFalse(r.searching)
        XCTAssertEqual(r.x, 250 / Float(w), accuracy: 2 / Float(w))
        XCTAssertEqual(r.y, 180 / Float(h), accuracy: 2 / Float(h))
        // And followed from there.
        let next = try XCTUnwrap(t.update(width: w, height: h, grey: frame(235, 160), now: now + 66))
        XCTAssertTrue(next.found)
        XCTAssertEqual(next.x, 255 / Float(w), accuracy: 2 / Float(w))
    }

    /** A hand held in front for seconds: the subject is still taken up when it shows again. */
    func testASubjectCoveredForSecondsIsFoundAgain() throws {
        let t = try searchingTracker()
        var now: Int64 = 500
        while now < 7000 {
            now += 66
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: now))
            XCTAssertFalse(r.lost, "lost at \(now) ms")
            XCTAssertTrue(r.searching)
        }
        // Searched about once a second by now (slowSearchEveryMs), each search at the next of its sizes.
        var back: PatternTracker.Result?
        for _ in 1...40 where back == nil {
            now += 66
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(102, 81), now: now))
            XCTAssertFalse(r.lost)
            if r.found { back = r }
        }
        XCTAssertEqual(try XCTUnwrap(back).x, 122 / Float(w), accuracy: 2 / Float(w))
    }

    /** A long search slows down: after the quick ones, at most one whole-frame search per slowSearchEveryMs. */
    func testALongSearchSlowsDown() throws {
        let t = try searchingTracker()
        var now: Int64 = 500
        while now < 3000 {
            now += 66
            _ = t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: now)
        }
        // The subject shows now. The last search was shortly before, so the quick pace would have found it within a
        // few hundred ms; at the slow one each of the three sizes gets a search per slowSearchEveryMs.
        var found: Int64?
        let shown = now
        for _ in 1...50 where found == nil {
            now += 66
            if try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160), now: now)).found { found = now }
        }
        let after = try XCTUnwrap(found) - shown
        XCTAssertGreaterThan(after, 2 * PatternTracker.searchEveryMs + 66)
        XCTAssertLessThanOrEqual(after, 3 * PatternTracker.slowSearchEveryMs + 132)
    }

    /** A subject found again and then lost once more is searched for at the quick pace again. */
    func testASecondLossSearchesQuicklyAgain() throws {
        let t = try searchingTracker()
        var now: Int64 = 500
        while now < 3000 {
            now += 66
            _ = t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: now)
        }
        var back = false
        for _ in 1...50 where !back {
            now += 66
            back = try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160), now: now)).found
        }
        XCTAssertTrue(back)
        // Covered again until it searches, then shown elsewhere.
        now += 500
        XCTAssertTrue(try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160, covered: true), now: now)).searching)
        let shown = now
        var found: Int64?
        for _ in 1...30 where found == nil {
            now += 66
            if try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80), now: now)).found { found = now }
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(found) - shown, 3 * PatternTracker.searchEveryMs + 132)
    }

    /** While the frame isn't to be searched (a detector sees the subject, or the phone is hot), nothing is taken up. */
    func testNoSearchWhileSearchingIsHeld() throws {
        let t = try searchingTracker()
        t.searchesFrame = false
        var now: Int64 = 500
        for _ in 1...15 {
            now += 66
            XCTAssertFalse(try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160), now: now)).found)
        }
        t.searchesFrame = true
        var back: PatternTracker.Result?
        for _ in 1...10 where back == nil {
            now += 66
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160), now: now))
            if r.found { back = r }
        }
        XCTAssertEqual(try XCTUnwrap(back).x, 250 / Float(w), accuracy: 2 / Float(w))
    }

    /** While a detector says the subject is hidden, nothing in view is learned (a hand coming in front). */
    func testNothingIsLearnedWhileLearningIsHeld() throws {
        let other = texture(seed: 7, 40, 40)
        // The subject half covered by something else: still matched, and with learning on it would be learned.
        var half = frame(100, 80)
        for y in 0..<40 {
            for x in 0..<40 { half[(80 + y) * w + 100 + x] = UInt8((subject[y * 40 + x] * 4 + other[y * 40 + x]) / 5) }
        }
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        t.learns = false
        for i in 1...30 { _ = t.update(width: w, height: h, grey: half, now: Int64(i) * 66) }
        XCTAssertEqual(t.viewCount, 0)
        XCTAssertTrue(t.templateIsAnchor)
    }

    func testLikenessTellsTheSubjectFromSomethingElse() throws {
        let t = PatternTracker()
        let seen = frame(100, 80)
        XCTAssertNil(t.likeness(width: w, height: h, grey: seen, x: 0.5, y: 0.5))
        XCTAssertTrue(t.start(width: w, height: h, grey: seen, x: 120 / Float(w), y: 100 / Float(h), now: 0))
        let moved = frame(200, 150)
        XCTAssertGreaterThan(try XCTUnwrap(t.likeness(width: w, height: h, grey: moved, x: 220 / Float(w),
                                                      y: 170 / Float(h))), 0.9)
        XCTAssertLessThan(try XCTUnwrap(t.likeness(width: w, height: h, grey: moved, x: 120 / Float(w),
                                                   y: 100 / Float(h))), PatternTracker.minScore)
    }

    /** A patch that shrank (the subject went away) is still searched for at its own size. */
    func testAShrunkPatchIsFoundAgain() throws {
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0,
                              scale: 0.5))
        _ = t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: 500)
        var now: Int64 = 500
        var back: PatternTracker.Result?
        for _ in 1...30 where back == nil {
            now += 66
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(230, 160), now: now))
            if r.found { back = r }
        }
        XCTAssertEqual(try XCTUnwrap(back).x, 250 / Float(w), accuracy: 3 / Float(w))
    }

    /** Frames that stopped for a minute (a paused viewfinder) don't count as the subject being gone. */
    func testAfterAPauseThePatchIsStillFollowed() throws {
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        t.rebase(now: 60_000)
        let r = try XCTUnwrap(t.update(width: w, height: h, grey: frame(102, 81), now: 60_066))
        XCTAssertFalse(r.lost)
        XCTAssertTrue(r.found)
    }

    func testTheSearchGivesUp() throws {
        let t = try searchingTracker()
        var now: Int64 = 500
        while t.active && now < 15000 {
            now += 66
            XCTAssertFalse(try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80, covered: true),
                                                  now: now)).found)
        }
        XCTAssertFalse(t.active)
        XCTAssertGreaterThan(now, PatternTracker.lostAfterMs + PatternTracker.searchForMs)
        XCTAssertLessThan(now, PatternTracker.lostAfterMs + PatternTracker.searchForMs + 100)
    }

    func testTwoAlikeSubjectsAreNotChosenBetween() throws {
        let t = try searchingTracker()
        var two = frame(30, 40)
        for y in 0..<40 {
            for x in 0..<40 { two[(160 + y) * w + 230 + x] = UInt8(subject[y * 40 + x]) }
        }
        var now: Int64 = 500
        while t.active && now < 15000 {
            now += 66
            XCTAssertFalse(try XCTUnwrap(t.update(width: w, height: h, grey: two, now: now)).found)
        }
        XCTAssertFalse(t.active)
    }

    func testARepeatingPatternIsAmbiguous() throws {
        let tile = texture(seed: 3, 16, 16)
        let striped = (0..<(w * h)).map { UInt8(tile[($0 / w % 16) * 16 + $0 % w % 16]) }
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: striped, x: 0.5, y: 0.5, now: 0))
        XCTAssertTrue(try XCTUnwrap(t.update(width: w, height: h, grey: striped, now: 66)).ambiguous)
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        XCTAssertFalse(try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80), now: 66)).ambiguous)
    }

    func testALaterViewOfATurningSubjectFindsItAgain() throws {
        // The subject's look slowly becomes half another's (it turns), then it is covered and comes back elsewhere:
        // the tap's view alone correlates about 0.7 with that.
        let other = texture(seed: 6, 40, 40)
        func turned(_ k: Float, _ sx: Int, _ sy: Int) -> [UInt8] {
            var out = frame(sx, sy)
            for y in 0..<40 {
                for x in 0..<40 {
                    let v = Float(subject[y * 40 + x]) * (1 - k) + Float(other[y * 40 + x]) * k
                    out[(sy + y) * w + sx + x] = UInt8(v)
                }
            }
            return out
        }
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: turned(0, 100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        var now: Int64 = 0
        for i in 1...30 {
            now += 66
            let k = min(Float(i) / 40, 0.5)
            XCTAssertTrue(try XCTUnwrap(t.update(width: w, height: h, grey: turned(k, 100, 80), now: now)).found)
        }
        now += 500
        XCTAssertTrue(try XCTUnwrap(t.update(width: w, height: h, grey: frame(100, 80, covered: true), now: now)).searching)
        var back: PatternTracker.Result?
        for _ in 1...10 where back == nil {
            now += 200
            let r = try XCTUnwrap(t.update(width: w, height: h, grey: turned(0.5, 220, 150), now: now))
            if r.found { back = r }
        }
        XCTAssertEqual(try XCTUnwrap(back).x, 240 / Float(w), accuracy: 2 / Float(w))
    }

    func testTimingsOfATrackedFrameAndASearch() throws {
        let t = PatternTracker()
        let seen = frame(100, 80)
        XCTAssertTrue(t.start(width: w, height: h, grey: seen, x: 120 / Float(w), y: 100 / Float(h), now: 0))
        var began = Date()
        for i in 1...50 { _ = t.update(width: w, height: h, grey: seen, now: Int64(i)) }
        print("PatternTracker tracked frame: \(-began.timeIntervalSinceNow * 1000 / 50) ms")
        let gone = frame(100, 80, covered: true)
        _ = t.update(width: w, height: h, grey: gone, now: 500)
        began = Date()
        for i in 1...10 { _ = t.update(width: w, height: h, grey: gone, now: 500 + Int64(i) * 200) }
        print("PatternTracker whole-frame search: \(-began.timeIntervalSinceNow * 1000 / 10) ms")
    }

    func testADifferentFrameSizeIsLost() throws {
        let t = PatternTracker()
        XCTAssertTrue(t.start(width: w, height: h, grey: frame(100, 80), x: 120 / Float(w), y: 100 / Float(h), now: 0))
        XCTAssertTrue(try XCTUnwrap(t.update(width: 160, height: 120, grey: [UInt8](repeating: 0, count: 160 * 120),
                                             now: 66)).lost)
        XCTAssertFalse(t.active)
    }
}
