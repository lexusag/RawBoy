import XCTest
@testable import RawBoyEngine

/** Where private parts are in a body, and how what is seen in the frames becomes covers' paths (`Desktop/Video/VideoBody.swift`, pure). */
final class VideoBodyTests: XCTestCase {
    private typealias P = VideoBody.Point

    /** Someone standing: shoulders 100 px apart, the torso 140 long. */
    private var standing: VideoBody {
        VideoBody(nose: P(x: 200, y: 60), neck: P(x: 200, y: 100), leftShoulder: P(x: 250, y: 100), rightShoulder: P(x: 150, y: 100),
                  root: P(x: 200, y: 240), leftHip: P(x: 232, y: 240), rightHip: P(x: 168, y: 240), leftKnee: P(x: 235, y: 360), rightKnee: P(x: 165, y: 360))
    }

    private func area(_ b: VideoBody, _ part: VideoBodyPart) throws -> (middle: P, width: Double, height: Double) {
        let a = try XCTUnwrap(b.areas.first { $0.part == part }, "\(part)")
        return (a.middle, a.width, a.height)
    }

    /** Whether the ellipse in the area's box, a cover of 120%, holds [p]. */
    private func covers(_ a: (middle: P, width: Double, height: Double), _ p: P) -> Bool {
        hypot((p.x - a.middle.x) / (a.width * 0.6), (p.y - a.middle.y) / (a.height * 0.6)) <= 1
    }

    func testPartsOfSomeoneStanding() throws {
        let chest = try area(standing, .chest), groin = try area(standing, .groin)
        for x in [172.0, 200, 228] { XCTAssertTrue(covers(chest, P(x: x, y: 150)), "chest at \(x)") }
        XCTAssertFalse(covers(chest, P(x: 200, y: 62)), "the face stays")
        for y in [245.0, 270, 290] { XCTAssertTrue(covers(groin, P(x: 200, y: y)), "groin at \(y)") }
        XCTAssertFalse(covers(groin, P(x: 200, y: 340)))
        XCTAssertFalse(covers(groin, P(x: 200, y: 190)))
    }

    func testPartsTurnWithTheBody() throws {
        func turn(_ p: P?) -> P? { p.map { P(x: 300 - $0.y, y: $0.x) } }
        let s = standing
        let lying = VideoBody(nose: turn(s.nose), neck: turn(s.neck), leftShoulder: turn(s.leftShoulder), rightShoulder: turn(s.rightShoulder),
                              root: turn(s.root), leftHip: turn(s.leftHip), rightHip: turn(s.rightHip), leftKnee: turn(s.leftKnee), rightKnee: turn(s.rightKnee))
        for part in [VideoBodyPart.chest, .groin] {
            let a = try area(s, part), b = try area(lying, part)
            XCTAssertEqual(b.middle.x, 300 - a.middle.y, accuracy: 1e-6)
            XCTAssertEqual(b.middle.y, a.middle.x, accuracy: 1e-6)
            XCTAssertEqual(b.width, a.height, accuracy: 1e-6)
            XCTAssertEqual(b.height, a.width, accuracy: 1e-6)
        }
    }

    func testPartsOfHalfABody() throws {
        // Hips out of the picture: only the chest, below the head.
        var top = standing
        (top.root, top.leftHip, top.rightHip, top.leftKnee, top.rightKnee) = (nil, nil, nil, nil, nil)
        XCTAssertEqual(top.areas.map(\.part), [.chest])
        XCTAssertEqual(try area(top, .chest).middle.y, try area(standing, .chest).middle.y, accuracy: 3)
        // Only the lower body: the groin is towards the knees.
        var low = standing
        (low.nose, low.neck, low.leftShoulder, low.rightShoulder) = (nil, nil, nil, nil)
        XCTAssertEqual(low.areas.map(\.part), [.groin])
        XCTAssertEqual(try area(low, .groin).middle.y, try area(standing, .groin).middle.y, accuracy: 3)
        XCTAssertTrue(VideoBody().areas.isEmpty)
        XCTAssertTrue(VideoBody().sightings(width: 100, height: 100).isEmpty)
        // Bending towards the camera the torso looks short, its parts don't shrink with it.
        var bent = standing
        (bent.root, bent.leftHip, bent.rightHip) = (P(x: 200, y: 130), P(x: 232, y: 130), P(x: 168, y: 130))
        XCTAssertGreaterThan(try area(bent, .groin).width, 0.75 * (try area(standing, .groin).width))
    }

    func testSightingsAreFractionsOfThePicture() throws {
        let s = standing.sightings(width: 400, height: 500)
        let groin = try XCTUnwrap(s.first { $0.part == .groin })
        XCTAssertEqual(groin.rect.midX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(groin.rect.w * 400, groin.rect.h * 500, accuracy: 1e-6)
        var b = standing
        b.eyes = [P(x: 190, y: 52), P(x: 210, y: 52)]
        b.ears = [P(x: 178, y: 58), P(x: 222, y: 58)]
        let face = try XCTUnwrap(b.face(width: 400, height: 500))
        XCTAssertEqual(face.rect.midX, 0.5, accuracy: 0.01)
        XCTAssertEqual(face.rect.w * 400, 58, accuracy: 8)
        b.nose = nil
        b.eyes = []
        XCTAssertNil(b.face(width: 400, height: 500), "seen from behind")
    }

    // MARK: Paths

    private func sight(_ part: VideoBodyPart, _ x: Double, _ y: Double = 0.5) -> VideoSighting {
        VideoSighting(part: part, rect: VideoRect(x: x - 0.05, y: y - 0.05, w: 0.1, h: 0.1))
    }

    /** Runs [frames] at 10 a second; a missing path is lost by the tracker unless [follow] says where it is. */
    private func paths(_ seconds: Double, follow: (Int, Double) -> VideoRect? = { _, _ in nil }, _ frames: (Double) -> [VideoSighting])
        -> [VideoFound] {
        var s = VideoSightings(aspect: 16.0 / 9, from: 0, to: seconds)
        for i in 0...Int(seconds * 10) {
            let t = Double(i) / 10
            for m in s.add(frames(t), at: t) { s.follow(m, follow(m, t), at: t) }
        }
        return s.tracks()
    }

    func testTwoPeopleKeepTheirOwnCovers() {
        // They pass each other; at 3 s the faces are 0.02 apart in height only.
        let found = paths(6) { t in [self.sight(.face, 0.2 + 0.1 * t, 0.3), self.sight(.face, 0.8 - 0.1 * t, 0.7), self.sight(.groin, 0.5, 0.9)] }
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.filter { $0.part == .groin }.count, 1)
        for f in found where f.part == .face {
            let up = f.track.at(0)!.y < 0.5
            for t in stride(from: 0.5, to: 5.5, by: 0.5) {
                XCTAssertEqual(f.track.at(t)!.y, up ? 0.3 : 0.7, accuracy: 0.001)
                XCTAssertEqual(f.track.at(t)!.x, up ? 0.2 + 0.1 * t : 0.8 - 0.1 * t, accuracy: 0.01)
            }
            XCTAssertTrue(f.track.unsureSpans(from: 0, to: 6).isEmpty)
        }
    }

    func testNothingIsUncoveredWhileItIsntSeen() {
        // Missed for half a second: the cover stays where it was, and says so.
        var found = paths(4) { t in (1.5...2.0).contains(t) ? [] : [self.sight(.chest, 0.5)] }
        XCTAssertEqual(found.count, 1)
        for t in stride(from: 0, to: 4, by: 0.05) { XCTAssertFalse(found[0].track.at(t)!.isAbsent, "\(t)") }
        XCTAssertEqual(found[0].track.unsureSpans(from: 0, to: 4).count, 1)
        // Missed for longer, but the tracker still has it as it moves away.
        found = paths(6, follow: { _, t in VideoRect(x: 0.45 + 0.05 * (t - 2), y: 0.45, w: 0.1, h: 0.1) }) { t in t > 2 ? [] : [self.sight(.chest, 0.5)] }
        XCTAssertEqual(found[0].track.at(5)!.x, 0.65, accuracy: 0.01)
        XCTAssertLessThan(found[0].track.at(5)!.sure, VideoTrack.unsure)
    }

    func testCoversComeAndGoWithWhatTheyCover() {
        // Someone from 2 s to 4 s, and someone else elsewhere from 7 s on: one cover does for both.
        let found = paths(10) { t in (2...4).contains(t) ? [self.sight(.groin, 0.3)] : t >= 7 ? [self.sight(.groin, 0.8)] : [] }
        XCTAssertEqual(found.count, 1)
        let track = found[0].track
        XCTAssertTrue(track.at(0)!.isAbsent)
        XCTAssertTrue(track.at(1.4)!.isAbsent)
        for t in [1.6, 3, 4, 4.8] { XCTAssertEqual(track.at(t)!.x, 0.3, accuracy: 0.001, "\(t)"); XCTAssertFalse(track.at(t)!.isAbsent) }
        XCTAssertTrue(track.at(5.5)!.isAbsent)
        for t in [6.6, 8, 10] { XCTAssertEqual(track.at(t)!.x, 0.8, accuracy: 0.001, "\(t)"); XCTAssertFalse(track.at(t)!.isAbsent) }
        XCTAssertEqual(track.points.map(\.t), track.points.map(\.t).sorted())
        // Where there is nothing to cover there is nothing to doubt, but past what was looked at there is.
        XCTAssertTrue(track.unsureSpans(from: 0, to: 1).isEmpty)
        XCTAssertEqual(track.unsureSpans(from: 9, to: 12).count, 1)
    }

    func testASingleFrameIsNoSubject() {
        XCTAssertTrue(paths(3) { t in t == 1 ? [self.sight(.face, 0.5)] : [] }.isEmpty)
        var s = VideoSightings(aspect: 1, from: 0, to: 0)
        _ = s.add([sight(.face, 0.5)], at: 0)
        XCTAssertEqual(s.tracks().count, 1, "unless there is only one")
    }

    // MARK: Bare or dressed

    /** A chest in the picture from 0 to [seconds], whose fabric at the times looked at is [fabric]. */
    private func chest(_ seconds: Double, _ fabric: [(Double, Double)]) -> VideoFound {
        VideoFound(part: .chest, track: VideoTrack(points: (0...Int(seconds * 10)).map { VideoTrackPoint(t: Double($0) / 10, x: 0.5, y: 0.4, w: 0.2, h: 0.1) }),
                   fabric: fabric.map { VideoFabric(t: $0.0, share: $0.1) })
    }

    private func every(_ seconds: Double, _ share: (Double) -> Double) -> [(Double, Double)] {
        stride(from: 0, through: seconds, by: 0.5).map { ($0, share($0)) }
    }

    func testWhatIsDressedAllAlongNeedsNoCover() {
        XCTAssertNil(chest(10, every(10) { _ in 0.95 }).bare)
        // Looked at from a little after it was there until a little before it goes.
        XCTAssertNil(chest(10, [(1, 1), (3.5, 0.9), (6, 1), (8, 1)]).bare)
        // A photo.
        XCTAssertNil(chest(0, [(0, 1)]).bare)
        XCTAssertNotNil(chest(0, [(0, 0.3)]).bare)
        // Faces are never dressed.
        var face = chest(10, every(10) { _ in 1 })
        face.part = .face
        XCTAssertEqual(face.bare, face.track)
    }

    func testInDoubtItIsCovered() {
        let never = chest(10, [])
        XCTAssertEqual(never.bare, never.track, "nobody could tell")
        let half = chest(10, every(10) { _ in 0.5 })
        XCTAssertEqual(half.bare, half.track)
        // Dressed, then nothing known for six seconds, then dressed again.
        let gap = chest(12, every(12) { _ in 1 }.filter { $0.0 <= 3 || $0.0 >= 9 }).bare
        XCTAssertEqual(gap?.at(2)?.isAbsent, true)
        XCTAssertEqual(gap?.at(6)?.isAbsent, false)
        XCTAssertEqual(gap?.at(10)?.isAbsent, true)
        // A single dressed moment among bare ones doesn't make the cover flicker.
        let once = chest(10, every(10) { $0 == 5 ? 1 : 0.1 })
        XCTAssertEqual(once.bare?.at(5)?.isAbsent, false)
    }

    func testTheCoverComesBeforeTheClothesGo() throws {
        let bare = try XCTUnwrap(chest(12, every(12) { $0 >= 5 && $0 < 8 ? 0.2 : 1 }).bare)
        for t in stride(from: 0, through: 12, by: 0.05) {
            let covered = try XCTUnwrap(bare.at(t)).isAbsent == false
            if t >= 4.55 && t <= 7.95 { XCTAssertTrue(covered, "\(t)") }
            if t < 4.45 || t > 8.05 { XCTAssertFalse(covered, "\(t)") }
        }
        XCTAssertEqual(bare.at(6)?.w ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertTrue(zip(bare.points, bare.points.dropFirst()).allSatisfy { $0.t <= $1.t })
        XCTAssertTrue(bare.unsureSpans(from: 0, to: 12).isEmpty)
        // Someone who comes in later, dressed: their own stretch goes, the other's stays.
        var two = chest(4, every(4) { _ in 0 })
        two.track.points += [.absent(two.track.points[40], at: 4.002), .absent(two.track.points[40], at: 5.998)]
        two.track.points += (60...100).map { VideoTrackPoint(t: Double($0) / 10, x: 0.2, y: 0.4, w: 0.2, h: 0.1) }
        two.fabric += stride(from: 6, through: 10, by: 0.5).map { VideoFabric(t: $0, share: 1) }
        XCTAssertEqual(two.bare?.at(3)?.isAbsent, false)
        XCTAssertEqual(two.bare?.at(5)?.isAbsent, true)
        XCTAssertEqual(two.bare?.at(8)?.isAbsent, true)
        XCTAssertEqual(two.bare?.at(10)?.isAbsent, true)
    }

    func testWhatIsSeenOfTheClothesStaysWithItsPath() {
        let found = paths(4) { t in
            [VideoSighting(part: .chest, rect: VideoRect(x: 0.1, y: 0.3, w: 0.1, h: 0.1), fabric: 1),
             VideoSighting(part: .chest, rect: VideoRect(x: 0.7, y: 0.3, w: 0.1, h: 0.1), fabric: Int(t * 10) % 5 == 0 ? 0 : nil)]
        }
        XCTAssertEqual(found.count, 2)
        for f in found {
            let left = (f.track.at(2)?.x ?? 0) < 0.5
            XCTAssertEqual(f.bare == nil, left)
            XCTAssertEqual(f.fabric.count, left ? 41 : 9)
        }
    }

    func testOneLookThatSeesSkinIsEnough() {
        func places(_ n: Int, _ kinds: VideoSkinKind...) -> [[VideoSkinKind]] { [[VideoSkinKind]](repeating: kinds, count: n) }
        func share(_ middle: [[VideoSkinKind]], _ around: [[VideoSkinKind]]? = nil, seen: Bool = true) -> Double? {
            VideoFabric.share(middle: middle, around: around ?? middle, seen: seen)
        }
        XCTAssertEqual(share(places(100, .clothes, .clothes)), 1)
        // White before a white wall: only the wider look sees clothes.
        XCTAssertEqual(share(places(100, .background, .clothes)), 1)
        XCTAssertEqual(share(places(100, .clothes, .bodySkin)), 0)
        XCTAssertEqual(share(places(100, .background, .background, .faceSkin)), 0)
        XCTAssertEqual(share(places(30, .bodySkin) + places(70, .clothes)) ?? 0, 0.7, accuracy: 1e-9)
        // A bag or a camera hides it as well; hair alone may not, but no skin round it does.
        XCTAssertEqual(share(places(100, .other)), 1)
        XCTAssertEqual(share(places(100, .hair), places(50, .hair) + places(50, .bodySkin)), 0)
        // Nothing but wall: a body that was seen there is missed by the model, one that was only followed has gone.
        XCTAssertNil(share(places(100, .background)))
        XCTAssertEqual(share(places(100, .background), seen: false), 1)
        XCTAssertNil(share(places(100, .background), places(90, .background) + places(10, .bodySkin), seen: false), "but not if there is skin beside it")
        XCTAssertNil(share([], []))
    }

    func testAPlaceThatEverybodyHasLeftIsNotCovered() throws {
        // Seen bare for two seconds; then a tracker stays with the curtain for six more, where nobody is.
        let rect = VideoRect(x: 0.1, y: 0.3, w: 0.1, h: 0.1)
        var s = VideoSightings(aspect: 1.5, from: 0, to: 10)
        for i in 0...100 {
            let t = Double(i) / 10, look = i % 5 == 0
            for m in s.add(t <= 2 ? [VideoSighting(part: .groin, rect: rect, fabric: look ? 0 : nil)] : [], at: t) { s.follow(m, rect, fabric: look ? 1 : nil, at: t) }
        }
        let found = try XCTUnwrap(s.tracks().first)
        XCTAssertEqual(found.track.at(6)?.isAbsent, false)
        let bare = try XCTUnwrap(found.bare)
        XCTAssertEqual(bare.at(2)?.isAbsent, false)
        XCTAssertEqual(bare.at(2.4)?.isAbsent, false, "until it is known")
        XCTAssertEqual(bare.at(3)?.isAbsent, true)
        XCTAssertEqual(bare.at(7)?.isAbsent, true)
    }

    // MARK: Covers

    /** Something that moves from left to right in ten seconds. */
    private func walking() -> VideoCover {
        var c = VideoCover(kind: .blur, track: VideoTrack(points: (0...100).map { VideoTrackPoint(t: Double($0) / 10, x: 0.2 + Double($0) / 200, y: 0.5, w: 0.2, h: 0.1) }))
        c.size = 1.2
        return c
    }

    func testAChangeByHandHoldsForItsMomentAndFades() throws {
        var c = walking()
        let found = c.track
        c.change(at: 5, dx: 0.1, dy: -0.2, scale: 2, reach: 1.5)
        XCTAssertEqual(c.track, found)
        XCTAssertEqual(c.size, 1.2)
        let there = try XCTUnwrap(c.at(5))
        XCTAssertEqual(there.x, 0.55, accuracy: 1e-9)
        XCTAssertEqual(there.y, 0.3, accuracy: 1e-9)
        XCTAssertEqual(there.w, 0.4, accuracy: 1e-9)
        XCTAssertEqual(there.h, 0.2, accuracy: 1e-9)
        for t in [0, 3.5, 6.5, 9] { XCTAssertEqual(c.at(t), found.at(t), "\(t)") }
        // Without a jump on the way back.
        var before = there.w
        for t in stride(from: 5.05, through: 6.5, by: 0.05) {
            let w = try XCTUnwrap(c.at(t)).w
            XCTAssertLessThanOrEqual(w, before + 1e-9)
            XCTAssertLessThan(before - w, 0.02)
            before = w
        }
        // On top of what is there already, to the size's limits.
        c.change(at: 5.02, dx: 0.05, scale: 1.5, reach: 1.5)
        XCTAssertEqual(c.changes.count, 1)
        XCTAssertEqual(try XCTUnwrap(c.at(5.02)).x, 0.601, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(c.at(5.02)).w, 0.6, accuracy: 1e-3)
        c.change(at: 5.02, scale: 9)
        XCTAssertEqual(try XCTUnwrap(c.at(5.02)).w * c.size, 0.2 * VideoCover.sizes.upperBound, accuracy: 1e-9)
        c.unchange(at: 6)
        XCTAssertEqual(c.at(5), found.at(5))
    }

    func testTwoChangesCloseTogetherLeaveOneAnotherAlone() throws {
        var c = walking()
        c.change(at: 5, dx: 0.1, scale: 2, reach: 1.5)
        c.change(at: 5.6, dy: 0.2, scale: 0.5, reach: 1.5)
        XCTAssertEqual(try XCTUnwrap(c.at(5)).x, 0.55, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(c.at(5)).y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(c.at(5)).w, 0.4, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(c.at(5.6)).y, 0.7, accuracy: 1e-9)
        XCTAssertEqual(c.at(7.2), c.track.at(7.2))
        XCTAssertEqual(c.at(3.4), c.track.at(3.4))
        // What was set by hand is certain, and the picture can be turned and mirrored after it.
        var d = walking()
        for i in d.track.points.indices { d.track.points[i].sure = 0.1 }
        d.change(at: 5, dx: 0.1, reach: 1.5)
        XCTAssertEqual(d.path.unsureSpans(from: 0, to: 10).count, 2)
        XCTAssertEqual(try XCTUnwrap(d.mirrored.at(5)).x, 1 - 0.55, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(d.turned(1).at(5)).y, 0.55, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(d.turned(1).at(5)).x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode(VideoCover.self, from: JSONEncoder().encode(d)), d)
        // Of a photo or a held frame there is one moment.
        var photo = VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)]))
        photo.change(at: 0, dx: 0.1)
        photo.change(at: 0, dx: 0.1)
        XCTAssertEqual(try XCTUnwrap(photo.at(0)).x, 0.7, accuracy: 1e-9)
    }

    func testAChangeFadesAsLongInSlowMotion() {
        var c = clip(0, 10)
        XCTAssertEqual(c.rate(ofSource: 4), 1)
        c.speed = 0.25
        XCTAssertEqual(c.rate(ofSource: 4), 0.25)
        c.hold = 2
        XCTAssertEqual(c.rate(ofSource: 0), 1)
    }

    func testACoverCanGoWhereItIsWrongOnly() {
        var t = walking().track
        XCTAssertFalse(t.isBroken)
        t.points[30] = .absent(t.points[30], at: 3)
        t.points[60] = .absent(t.points[60], at: 6)
        XCTAssertTrue(t.isBroken)
        let without = t.without(stretchAt: 4.5)
        XCTAssertEqual(without.at(2), t.at(2))
        XCTAssertEqual(without.at(4.5)?.isAbsent, true)
        XCTAssertEqual(without.at(3.5)?.isAbsent, true)
        XCTAssertEqual(without.at(8), t.at(8))
        XCTAssertEqual(t.without(stretchAt: 3), t, "nothing is there")
        XCTAssertTrue(t.without(stretchAt: 1).without(stretchAt: 5).without(stretchAt: 9).points.allSatisfy(\.isAbsent))
    }

    func testCoversGrowAsTheTrackerLosesThem() {
        XCTAssertEqual(VideoCover.margin(sure: 1), 1)
        XCTAssertEqual(VideoCover.margin(sure: 0.65), 1)
        XCTAssertEqual(VideoCover.margin(sure: 0.5), 1.35, accuracy: 1e-9)
        XCTAssertEqual(VideoCover.margin(sure: 0), 1.35, accuracy: 1e-9)
    }

    func testCoversTurnWithTheirLight() {
        var c = VideoCover(kind: .leak, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.2, y: 0.3, w: 0.1, h: 0.2)]))
        c.leak.angle = 120
        c.flare.angle = -170
        XCTAssertEqual(c.turned(1).leak.angle, -150, accuracy: 1e-9)
        XCTAssertEqual(c.turned(-1).flare.angle, 100, accuracy: 1e-9)
        XCTAssertEqual(c.turned(4), c)
        XCTAssertEqual(c.mirrored.leak.angle, 60, accuracy: 1e-9)
        XCTAssertEqual(c.mirrored.mirrored.flare.angle, -170, accuracy: 1e-9)
    }

    func testSteadyingKeepsStretchesApart() {
        var points = (0..<20).map { VideoTrackPoint(t: Double($0) / 10, x: 0.3 + ($0 % 2 == 0 ? 0.01 : -0.01), y: 0.5, w: 0.1, h: 0.1) }
        points.append(.absent(points[19], at: 1.902))
        points.append(.absent(points[19], at: 1.998))
        points += (0..<20).map { VideoTrackPoint(t: 2 + Double($0) / 10, x: 0.8, y: 0.5, w: 0.2, h: 0.1) }
        let s = VideoTrack(points: points).steadied(seconds: 0.2)
        XCTAssertEqual(s.points[10].x, 0.3, accuracy: 0.002)
        XCTAssertEqual(s.points[19].x, 0.3, accuracy: 0.006)
        XCTAssertTrue(s.points[20].isAbsent)
        XCTAssertEqual(s.points[22].x, 0.8, accuracy: 1e-9)
        XCTAssertEqual(s.points[22].w, 0.2, accuracy: 1e-9)
    }

    func testOldCoversKeepTheirPlaceAndSeed() throws {
        let old = #"{"version":3,"clips":[{"path":"a.mov","sourceOut":3,"covers":[{"kind":"leak","size":2,"seed":1250,"track":{"points":[{"t":0,"x":0.4,"y":0.5,"w":0.1,"h":0.1,"sure":1}]}}]}]}"#
        let c = try XCTUnwrap(VideoProject.decode(Data(old.utf8)).clips[0].covers.first)
        XCTAssertEqual(c.kind, .leak)
        XCTAssertEqual(c.size, 2)
        XCTAssertEqual(c.track.points[0].x, 0.4)
        XCTAssertEqual(c.leak.type, "streak")
        XCTAssertEqual(c.leak.seed, 0.25, accuracy: 1e-9)
        XCTAssertEqual(c.softness, 30)
        XCTAssertNil(c.found)
    }

    // MARK: Auto Cover

    private func found(_ part: VideoBodyPart, x: Double, _ kind: VideoCoverKind = .leak) -> VideoCover {
        var c = VideoCover(kind: kind, track: VideoTrack(points: [0.0, 5, 10].map { VideoTrackPoint(t: $0, x: x, y: 0.5, w: 0.1, h: 0.1) }))
        c.found = part
        c.size = part.coverSize
        return c
    }

    private func clip(_ from: Double, _ to: Double) -> VideoClip {
        var c = VideoClip(path: "a.mov", sourceDuration: 10)
        c.sourceIn = from
        c.sourceOut = to
        return c
    }

    func testAClipIsLookedThroughOnceForWhatItShows() {
        let intimate = VideoBodySearch.intimate.parts, both = VideoBodySearch.both.parts
        var c = clip(3, 5)
        XCTAssertEqual(c.unsearched(intimate), intimate)
        c.cover([], parts: intimate, from: 2, to: 6)
        XCTAssertTrue(c.unsearched(intimate).isEmpty)
        XCTAssertEqual(c.unsearched(both), [.face])
        // A trim within what was looked at needs nothing, one past it everything again.
        c.sourceOut = 6
        XCTAssertTrue(c.unsearched(intimate).isEmpty)
        c.sourceOut = 6.5
        XCTAssertEqual(c.unsearched(both), both)
        // A held frame counts by its moment.
        c.sourceIn = 5.5
        c.hold = 2
        XCTAssertTrue(c.unsearched(intimate).isEmpty)
        c.sourceIn = 1
        XCTAssertEqual(c.unsearched(intimate), intimate)
        // Faces looked for later, over the same stretch, are added to what is known.
        var d = clip(3, 5)
        d.cover([], parts: intimate, from: 2, to: 6)
        d.cover([], parts: [.face], from: 2, to: 6)
        XCTAssertTrue(d.unsearched(both).isEmpty)
        d.cover([], parts: [.face], from: 1, to: 7)
        XCTAssertEqual(d.unsearched(both), intimate)
    }

    func testBareSkinOnlyLooksAgain() throws {
        let intimate = VideoBodySearch.intimate.parts, both = VideoBodySearch.both.parts
        var c = clip(3, 5)
        c.cover([], parts: both, from: 2, to: 6)
        XCTAssertEqual(c.unsearched(both, bareOnly: true), intimate, "a face is a face")
        c.cover([], parts: intimate, from: 2, to: 6, bareOnly: true)
        XCTAssertTrue(c.unsearched(both, bareOnly: true).isEmpty)
        XCTAssertEqual(c.unsearched(both), intimate)
        // A search for faces leaves that as it is.
        c.cover([], parts: [.face], from: 2, to: 6)
        XCTAssertTrue(c.unsearched(both, bareOnly: true).isEmpty)

        var p = VideoProject()
        p.clips = [c]
        p.setAutoCover(.both, look: found(.chest, x: 0), bareOnly: true)
        XCTAssertTrue(p.unsearched.isEmpty)
        let back = try VideoProject.decode(p.encoded())
        XCTAssertEqual(back.autoCover?.bareOnly, true)
        XCTAssertTrue(back.unsearched.isEmpty)
        p.autoCover?.bareOnly = false
        XCTAssertEqual(p.unsearched.first?.parts, intimate)
        // What an earlier version told with a closer look is looked at again; only where that mattered.
        p.autoCover?.bareOnly = true
        p.clips[0].searched?.way = 1
        XCTAssertEqual(p.unsearched.first?.parts, intimate)
        p.autoCover?.bareOnly = false
        p.clips[0].searched?.bareOnly = false
        XCTAssertTrue(p.unsearched.isEmpty)
        // Projects from before there was a choice.
        let old = try JSONDecoder().decode(VideoCoverSearch.self, from: Data(#"{"parts":["chest"],"from":0,"to":2}"#.utf8))
        XCTAssertFalse(old.bareOnly)
    }

    func testSearchingAgainKeepsWhatWasChangedByHand() {
        var c = clip(3, 5)
        var hand = found(.chest, x: 0.8)
        hand.found = nil
        c.covers = [hand]
        c.cover([found(.chest, x: 0.3), found(.chest, x: 0.7), found(.groin, x: 0.3)], parts: VideoBodySearch.intimate.parts, from: 2, to: 6)
        XCTAssertEqual(c.covers.count, 4)
        c.covers[2].kind = .blur
        c.covers[2].size = 2
        c.covers[2].change(at: c.covers[2].firstSeen, dy: 0.1)
        let kept = c.covers[2].id
        c.cover([found(.chest, x: 0.72), found(.chest, x: 0.3)], parts: VideoBodySearch.intimate.parts, from: 1, to: 8)
        XCTAssertEqual(c.covers.map(\.found), [nil, .chest, .chest])
        XCTAssertEqual(c.covers[1].id, kept)
        XCTAssertEqual(c.covers[1].kind, .blur)
        XCTAssertEqual(c.covers[1].size, 2)
        XCTAssertEqual(c.covers[1].changes.first?.dy ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(c.covers[1].track.points[0].x, 0.72)
        XCTAssertEqual(c.covers[2].kind, .leak)
        XCTAssertEqual(Set(c.covers.map(\.id)).count, 3)
        // As many as there are.
        c.cover((0..<30).map { found(.face, x: Double($0) / 30) }, parts: [.face], from: 1, to: 8)
        XCTAssertEqual(c.covers.count, 33)
    }

    func testClipsThatHadTooManyCoversAreLookedThroughAgain() {
        var c = clip(3, 5)
        c.cover((0..<8).map { found(.chest, x: Double($0) / 8) }, parts: VideoBodySearch.intimate.parts, from: 2, to: 6, bareOnly: true)
        XCTAssertTrue(c.unsearched(VideoBodySearch.intimate.parts, bareOnly: true).isEmpty, "all of them are covered")
        c.searched?.way = 2
        XCTAssertEqual(c.unsearched(VideoBodySearch.intimate.parts, bareOnly: true), VideoBodySearch.intimate.parts, "there may be more")
        // Looking for faces says nothing about them.
        var faces = c
        faces.cover([], parts: [.face], from: 2, to: 6)
        XCTAssertEqual(faces.unsearched(VideoBodySearch.both.parts), VideoBodySearch.intimate.parts)
        // With fewer covers nothing was left out.
        c.covers.removeLast()
        XCTAssertTrue(c.unsearched(VideoBodySearch.intimate.parts, bareOnly: true).isEmpty)
    }

    // MARK: Covers over the same thing

    /** A path of the chest from [from] to [to] with 15 looks a second, there all along. */
    private func path(_ from: Double, _ to: Double, x: Double = 0.4, y: Double = 0.4, w: Double = 0.2, sure: Double = 1,
                      _ part: VideoBodyPart = .chest) -> VideoCoverPath {
        var points = stride(from: from, through: to + 0.001, by: 1.0 / 15).map { VideoTrackPoint(t: $0, x: x, y: y, w: w, h: w, sure: sure) }
        if from > 0 { points.insert(.absent(points[0], at: from - 0.002), at: 0) }
        points.append(.absent(points[points.count - 1], at: points[points.count - 1].t + 0.002))
        return VideoCoverPath(part: part, track: VideoTrack(points: points))
    }

    private func isThere(_ p: VideoCoverPath, _ t: Double) -> Bool { p.track.at(t).map { !$0.isAbsent } ?? false }

    func testTwoCoversOnTheSameSpotBecomeOne() {
        // One within the other, in whatever order they come.
        for paths in [[path(0, 10), path(2, 5, x: 0.41)], [path(2, 5, x: 0.41), path(0, 10)]] {
            let one = VideoCoverPath.tidied(paths)
            XCTAssertEqual(one, [path(0, 10)])
        }
        // Next to one another, another part, or one that is larger than the cover over it: both stay.
        XCTAssertEqual(VideoCoverPath.tidied([path(0, 10), path(2, 5, x: 0.55)]).count, 2)
        XCTAssertEqual(VideoCoverPath.tidied([path(0, 10), path(2, 5, .groin)]).count, 2)
        XCTAssertEqual(VideoCoverPath.tidied([path(0, 10), path(2, 5, w: 0.3)]).count, 2)
        // A cover that is only believed to be there takes nothing from one that is seen.
        XCTAssertEqual(VideoCoverPath.tidied([path(0, 10, sure: 0.1), path(2, 5)]).count, 2)
        XCTAssertEqual(VideoCoverPath.tidied([path(0, 10), path(2, 5, sure: 0.1)]).count, 1)
        XCTAssertTrue(VideoCoverPath.tidied([]).isEmpty)
    }

    func testACoverGivesWayOnlyWhileItIsHidden() {
        // Somebody walks past somebody else.
        let still = path(0, 12)
        var walker = path(1, 9, y: 0.4)
        for i in walker.track.points.indices where !walker.track.points[i].isAbsent { walker.track.points[i].x = 0.1 * walker.track.points[i].t }
        let both = VideoCoverPath.tidied([walker, still])
        XCTAssertEqual(both.count, 2)
        XCTAssertEqual(both[0], still)
        XCTAssertFalse(isThere(both[1], 4), "one cover is enough there")
        for t in stride(from: 1.0, through: 8.9, by: 0.05) where !isThere(both[1], t) {
            guard let w = walker.track.at(t), let s = still.track.at(t) else { return XCTFail() }
            XCTAssertTrue(VideoCoverPath.hides(s, w, size: 1.2), "open at \(t)")
        }
        XCTAssertTrue(isThere(both[1], 2) && isThere(both[1], 8))
        XCTAssertFalse(isThere(both[1], 0.5) || isThere(both[1], 9.5), "nobody was there")
        XCTAssertEqual(zip(both[1].track.points, both[1].track.points.dropFirst()).filter { $0.t >= $1.t }.count, 0, "in order")
    }

    func testACoverStaysWhereTheOtherOneIsGoneForAMoment() {
        // The long one is away between two points of the short one, which are far apart.
        var long = path(0, 10)
        long.track.points = long.track.points.map { $0.t > 4.4 && $0.t < 4.8 ? .absent($0, at: $0.t) : $0 }
        let ends = [VideoTrackPoint(t: 1.998, x: 0.4, y: 0.4, w: 0, h: 0), VideoTrackPoint(t: 2, x: 0.4, y: 0.4, w: 0.2, h: 0.2), VideoTrackPoint(t: 3, x: 0.4, y: 0.4, w: 0.2, h: 0.2),
                    VideoTrackPoint(t: 4, x: 0.4, y: 0.4, w: 0.2, h: 0.2), VideoTrackPoint(t: 5, x: 0.4, y: 0.4, w: 0.2, h: 0.2), VideoTrackPoint(t: 5.002, x: 0.4, y: 0.4, w: 0, h: 0)]
        let tidy = VideoCoverPath.tidied([long, VideoCoverPath(part: .chest, track: VideoTrack(points: ends))])
        for t in stride(from: 2.0, through: 5, by: 0.05) { XCTAssertTrue(tidy.contains { isThere($0, t) }, "open at \(t)") }
    }

    func testPathsThatFollowOneAnotherAreOneCover() {
        let tidy = VideoCoverPath.tidied([path(0, 2), path(1, 9, x: 0.8), path(3, 5, x: 0.2), path(6, 8, x: 0.6), path(6, 7, .face)])
        XCTAssertEqual(tidy.map(\.part), [.chest, .chest, .face])
        XCTAssertTrue(isThere(tidy[0], 1.5) && !isThere(tidy[0], 0.5))
        XCTAssertEqual([1, 2.5, 4, 5.5, 7, 9].map { isThere(tidy[1], $0) }, [true, false, true, false, true, false])
        XCTAssertEqual(tidy[1].track.at(4)?.x ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertEqual(tidy[1].track.at(7)?.x ?? 0, 0.6, accuracy: 1e-9)
    }

    func testMomentsWithMoreCoversThanAreDrawnAreFound() {
        func cover(_ from: Double, _ to: Double, _ i: Int) -> VideoCover { VideoCover(kind: .blur, track: path(from, to, x: Double(i) / 40).track) }
        var p = VideoProject()
        p.clips = [clip(0, 4), clip(2, 8)]
        p.clips[1].covers = (0..<16).map { cover(1, 7.5, $0) } + (0..<16).map { cover(8, 9, $0) }
        XCTAssertTrue(p.crowdedCovers().isEmpty, "as many as are drawn")
        p.clips[1].covers.append(cover(5, 6, 20))
        let at = p.crowdedCovers()
        XCTAssertEqual(at.map(\.clip.id), [p.clips[1].id])
        XCTAssertEqual(at.first?.at ?? 0, 7, accuracy: 0.05, "the second clip starts at 4 with its second 2")
        XCTAssertTrue(p.crowdedCovers(from: 0, to: 6).isEmpty)
        XCTAssertEqual(p.crowdedCovers(from: 7.5, to: 7.501).count, 1)
        XCTAssertTrue(p.crowdedCovers(from: 8.5, to: 10).isEmpty)
        // Those that aren't shown don't matter.
        var off = p
        off.coversShown = false
        XCTAssertTrue(off.crowdedCovers().isEmpty)
        off = p
        off.clips[1].hidden = true
        XCTAssertTrue(off.crowdedCovers().isEmpty)
        // A clip that lies above.
        p.overlays = [VideoOverlay(start: 1, clip: p.clips[1])]
        XCTAssertEqual(p.crowdedCovers().map { ($0.at * 10).rounded() / 10 }, [4, 7])
        // A trim takes the moment away.
        p.overlays = []
        p.clips[1].sourceOut = 4.9
        XCTAssertTrue(p.crowdedCovers().isEmpty)
    }

    func testAutoCoverInTheProject() throws {
        var p = VideoProject()
        p.clips = [clip(0, 5), clip(5, 9), clip(1, 2)]
        p.clips[2].hidden = true
        p.overlays = [VideoOverlay(start: 1, clip: clip(2, 4)), VideoOverlay(light: .leak, start: 0, seconds: 1, seed: 1)]
        XCTAssertTrue(p.unsearched.isEmpty, "off")
        p.coversShown = false
        p.setAutoCover(.intimate, look: found(.chest, x: 0))
        XCTAssertTrue(p.coversShown)
        XCTAssertEqual(p.unsearched.map(\.clip.id), [p.clips[0].id, p.clips[1].id, p.overlays[0].clip.id])
        p.changeClip(p.overlays[0].clip.id) { $0.cover([found(.chest, x: 0.5)], parts: VideoBodySearch.intimate.parts, from: 1, to: 5) }
        p.changeClip(p.clips[0].id) { $0.cover([found(.groin, x: 0.5)], parts: VideoBodySearch.intimate.parts, from: 0, to: 6) }
        XCTAssertEqual(p.unsearched.map(\.clip.id), [p.clips[1].id])
        // It is saved, with what has been looked through.
        let back = try VideoProject.decode(p.encoded())
        XCTAssertEqual(back.autoCover, p.autoCover)
        XCTAssertEqual(back.clips[0].searched, p.clips[0].searched)
        XCTAssertEqual(back.unsearched.map(\.clip.id), [p.clips[1].id])
        // Both halves of a cut clip are covered already.
        XCTAssertTrue(p.split(0, within: 2))
        XCTAssertEqual(p.unsearched.count, 1)
        // Faces too: only they are looked for.
        p.setAutoCover(.both, look: found(.chest, x: 0))
        XCTAssertEqual(p.unsearched.first?.parts, [.face])
        // Off: what it covered goes, what was covered by hand stays.
        var hand = found(.face, x: 0.2)
        hand.found = nil
        p.clips[0].covers.append(hand)
        p.setAutoCover(nil, look: found(.chest, x: 0))
        XCTAssertNil(p.autoCover)
        XCTAssertEqual(p.clips[0].covers, [hand])
        XCTAssertTrue(p.overlays[0].clip.covers.isEmpty)
        XCTAssertEqual(p.clips[0].unsearched([.groin]), [.groin])
    }

    /** Projects of earlier versions: copies of something in the row above had the same clip id. */
    func testCopiesThatShareAnIdAreSeparated() throws {
        let intimate = VideoBodySearch.intimate.parts
        var p = VideoProject()
        var a = clip(6, 10)
        a.cover([found(.chest, x: 0.5)], parts: intimate, from: 0, to: 10)
        var b = a, other = clip(0, 2)
        (b.sourceIn, b.sourceOut) = (0, 3)
        other.cover([], parts: intimate, from: 0, to: 3)
        p.clips = [a, other, b]
        p.overlays = [VideoOverlay(start: 1, clip: b)]
        var v = VideoVersion(name: "Tall", width: 1080, height: 1920)
        v.hidden = [a.id.uuidString]
        p.versions = [v]
        p.setAutoCover(.intimate, look: found(.chest, x: 0))
        XCTAssertTrue(p.unsearched.isEmpty)
        let back = try VideoProject.decode(p.encoded())
        let ids = back.clips.map(\.id) + back.overlays.map(\.clip.id)
        XCTAssertEqual(Set(ids).count, 4)
        XCTAssertEqual(back.clips[0].id, a.id, "the first keeps its id")
        XCTAssertEqual(back.unsearched.map(\.clip.id), [ids[0], ids[2], ids[3]], "whose covers they are isn't known")
        XCTAssertEqual(back.versions[0].hidden, [ids[0].uuidString, ids[2].uuidString])
        XCTAssertEqual(try VideoProject.decode(back.encoded()), back, "once")
    }

    /** Earlier versions turned the covers of a mirrored clip the wrong way. */
    func testCoversThatMayHaveBeenTurnedAwayAreLookedForAgain() {
        let intimate = VideoBodySearch.intimate.parts
        for (turns, flip) in [(0, true), (1, true), (1, false)] {
            var c = clip(3, 5)
            (c.turns, c.flip) = (turns, flip)
            c.cover([found(.chest, x: 0.2)], parts: intimate, from: 2, to: 6)
            XCTAssertTrue(c.unsearched(intimate).isEmpty)
            c.searched?.way = 3
            XCTAssertEqual(c.unsearched(intimate), intimate)
            c.cover([found(.chest, x: 0.8)], parts: intimate, from: 2, to: 6)
            XCTAssertTrue(c.unsearched(intimate).isEmpty)
            XCTAssertEqual(c.covers.count, 1)
        }
        var plain = clip(3, 5)
        plain.cover([], parts: intimate, from: 2, to: 6)
        plain.searched?.way = 3
        XCTAssertTrue(plain.unsearched(intimate).isEmpty)
    }

    func testALookIsTheSameWhicheverWayItPoints() {
        let a = found(.chest, x: 0.3)
        var b = found(.groin, x: 0.6)
        b.leak.angle = 120
        b.flare.angle = -50
        b.size = 3
        XCTAssertTrue(a.looks(like: b))
        b.leak.palette = "cool"
        XCTAssertFalse(a.looks(like: b))
    }

    // MARK: Detection level

    func testDetectionMappingMatchesDefaultAndIsMonotonic() {
        XCTAssertEqual(VideoCoverDetection.standard, 70)
        XCTAssertEqual(VideoCoverDetection(-10).level, 0)
        XCTAssertEqual(VideoCoverDetection(150).level, 100)
        XCTAssertEqual(VideoCoverDetection(69.6).level, 70)
        XCTAssertTrue(VideoCoverDetection(0).isOff)
        XCTAssertFalse(VideoCoverDetection(1).isOff)

        // 70% gives today's exact constants.
        let d70 = VideoCoverDetection(70)
        XCTAssertFalse(d70.isOff)
        XCTAssertEqual(d70.faceConfidence, 0)
        XCTAssertTrue(d70.useBodyFace)
        XCTAssertEqual(d70.jointConfidence, 0.15)
        XCTAssertEqual(d70.extraLooks, 0)
        XCTAssertEqual(d70.trackConfidence, 0.4)
        XCTAssertEqual(d70.minSeen, 2)
        XCTAssertEqual(d70.lead, VideoSightings.lead)
        XCTAssertEqual(d70.patience, VideoSightings.patience)
        XCTAssertEqual(d70.trust, VideoSightings.trust)
        XCTAssertEqual(d70.dressed, VideoFabric.dressed)
        XCTAssertEqual(d70.noSkin, VideoFabric.noSkin)
        XCTAssertEqual(d70.fabricGap, VideoFabric.gap)
        XCTAssertEqual(d70.fabricLeast, VideoFabric.least)

        // Higher level never covers less across the whole 1...100 range.
        for level in 2...100 {
            let prev = VideoCoverDetection(level - 1), curr = VideoCoverDetection(level)
            XCTAssertLessThanOrEqual(curr.faceConfidence, prev.faceConfidence, "faceConfidence at \(level)")
            if prev.useBodyFace { XCTAssertTrue(curr.useBodyFace, "useBodyFace at \(level)") }
            XCTAssertLessThanOrEqual(curr.jointConfidence, prev.jointConfidence, "jointConfidence at \(level)")
            XCTAssertGreaterThanOrEqual(curr.extraLooks, prev.extraLooks, "extraLooks at \(level)")
            XCTAssertLessThanOrEqual(curr.trackConfidence, prev.trackConfidence, "trackConfidence at \(level)")
            XCTAssertLessThanOrEqual(curr.minSeen, prev.minSeen, "minSeen at \(level)")
            XCTAssertGreaterThanOrEqual(curr.lead, prev.lead, "lead at \(level)")
            XCTAssertGreaterThanOrEqual(curr.patience, prev.patience, "patience at \(level)")
            XCTAssertGreaterThanOrEqual(curr.trust, prev.trust, "trust at \(level)")
            XCTAssertGreaterThanOrEqual(curr.dressed, prev.dressed, "dressed at \(level)")
            XCTAssertLessThanOrEqual(curr.noSkin, prev.noSkin, "noSkin at \(level)")
            XCTAssertLessThanOrEqual(curr.fabricGap, prev.fabricGap, "fabricGap at \(level)")
            XCTAssertGreaterThanOrEqual(curr.fabricLeast, prev.fabricLeast, "fabricLeast at \(level)")
        }

        // Strict movement on both sides of 70%.
        let low = VideoCoverDetection(10), high = VideoCoverDetection(100)
        XCTAssertGreaterThan(low.faceConfidence, d70.faceConfidence)
        XCTAssertFalse(low.useBodyFace)
        XCTAssertGreaterThan(low.jointConfidence, d70.jointConfidence)
        XCTAssertGreaterThan(low.trackConfidence, d70.trackConfidence)
        XCTAssertGreaterThan(low.minSeen, d70.minSeen)
        XCTAssertLessThan(low.lead, d70.lead)
        XCTAssertLessThan(low.patience, d70.patience)
        XCTAssertLessThan(low.trust, d70.trust)
        XCTAssertLessThan(low.dressed, d70.dressed)
        XCTAssertGreaterThan(low.noSkin, d70.noSkin)
        XCTAssertGreaterThan(low.fabricGap, d70.fabricGap)
        XCTAssertLessThan(low.fabricLeast, d70.fabricLeast)

        XCTAssertLessThan(high.jointConfidence, d70.jointConfidence)
        XCTAssertGreaterThan(high.extraLooks, d70.extraLooks)
        XCTAssertLessThan(high.trackConfidence, d70.trackConfidence)
        XCTAssertLessThan(high.minSeen, d70.minSeen)
        XCTAssertGreaterThan(high.lead, d70.lead)
        XCTAssertGreaterThan(high.patience, d70.patience)
        XCTAssertGreaterThan(high.trust, d70.trust)
        XCTAssertGreaterThan(high.dressed, d70.dressed)
        XCTAssertLessThan(high.noSkin, d70.noSkin)
        XCTAssertLessThan(high.fabricGap, d70.fabricGap)
        XCTAssertGreaterThan(high.fabricLeast, d70.fabricLeast)
    }

    func testDetectionZeroCoversNothingAndHigherCoversMore() {
        func run(_ level: Int, _ frames: (Double) -> [VideoSighting]) -> [VideoFound] {
            var s = VideoSightings(aspect: 16.0 / 9, from: 0, to: 5, detection: VideoCoverDetection(level))
            for i in 0...50 {
                let t = Double(i) / 10
                for m in s.add(frames(t), at: t) { s.follow(m, nil, at: t) }
            }
            return s.tracks()
        }
        // 0% produces nothing even when a subject is clearly present all along.
        XCTAssertTrue(run(0) { _ in [self.sight(.face, 0.5)] }.isEmpty)
        // A single-frame glimpse is ignored at 70% and caught at 95%.
        XCTAssertTrue(run(70) { t in abs(t - 2) < 0.01 ? [self.sight(.face, 0.5)] : [] }.isEmpty)
        XCTAssertEqual(run(95) { t in abs(t - 2) < 0.01 ? [self.sight(.face, 0.5)] : [] }.count, 1)
        // A 3-frame sighting is dropped at 10%, kept at 70%, and held longer at 100%.
        let brief: (Double) -> [VideoSighting] = { t in t >= 2.0 - 0.01 && t <= 2.21 ? [self.sight(.chest, 0.5)] : [] }
        XCTAssertTrue(run(10, brief).isEmpty)
        let at70 = run(70, brief)
        let at100 = run(100, brief)
        XCTAssertEqual(at70.count, 1)
        XCTAssertEqual(at100.count, 1)
        XCTAssertTrue(at70[0].track.at(1.2)?.isAbsent == true)
        XCTAssertTrue(at100[0].track.at(1.2)?.isAbsent == false, "longer lead at 100%")
        XCTAssertTrue(at70[0].track.at(3.6)?.isAbsent == true)
        XCTAssertTrue(at100[0].track.at(3.6)?.isAbsent == false, "longer patience at 100%")

        // Bare-skin-only thresholds: 0% covers nothing, higher level covers more.
        let bareChest = chest(4, every(4) { _ in 0 })
        XCTAssertNil(bareChest.bare(detection: VideoCoverDetection(0)))
        var face = bareChest
        face.part = .face
        XCTAssertNil(face.bare(detection: VideoCoverDetection(0)))

        let mid = chest(4, every(4) { _ in 0.5 })
        XCTAssertNil(mid.bare(detection: VideoCoverDetection(20)), "50% fabric counts as dressed at low detection")
        XCTAssertNotNil(mid.bare(detection: VideoCoverDetection(70)))

        let mostlyDressed = chest(4, every(4) { _ in 0.75 })
        XCTAssertNil(mostlyDressed.bare(detection: VideoCoverDetection(70)))
        XCTAssertNotNil(mostlyDressed.bare(detection: VideoCoverDetection(95)), "requires more fabric at high detection")

        // Skin fraction around the part: 2% skin is ignored as noSkin at 70% (0.03) but counts at 100% (0.005).
        let middle = [[VideoSkinKind]](repeating: [.bodySkin], count: 50) + [[VideoSkinKind]](repeating: [.clothes], count: 50)
        let around = [[VideoSkinKind]](repeating: [.bodySkin], count: 2) + [[VideoSkinKind]](repeating: [.clothes], count: 98)
        XCTAssertEqual(VideoFabric.share(middle: middle, around: around, seen: true, detection: VideoCoverDetection(70)), 1)
        XCTAssertEqual(VideoFabric.share(middle: middle, around: around, seen: true, detection: VideoCoverDetection(100)) ?? 1, 0.5, accuracy: 1e-9)
    }

    func testDetectionCodingDefaultAndUnsearchedAfterLevelChange() throws {
        // Older project JSON without detection decodes as 70 and does not invalidate finds already made at 70.
        let legacy = #"{"version":3,"autoCover":{"search":"intimate","look":{"kind":"leak","track":{"points":[]}},"bareOnly":false},"clips":[{"path":"a.mov","sourceIn":0,"sourceOut":4,"sourceDuration":4,"searched":{"parts":["chest","groin"],"from":0,"to":4,"bareOnly":false,"way":4}}]}"#
        let decoded = try VideoProject.decode(Data(legacy.utf8))
        XCTAssertEqual(decoded.autoCover?.detection, 70)
        XCTAssertEqual(decoded.clips[0].searched?.detection, 70)
        XCTAssertTrue(decoded.unsearched.isEmpty)

        // Out-of-range detection values clamp on decode.
        let clamped = try JSONDecoder().decode(VideoCoverSearch.self, from: Data(#"{"parts":["face"],"from":0,"to":2,"detection":180,"way":4}"#.utf8))
        XCTAssertEqual(clamped.detection, 100)

        // Changing detection invalidates unsearched and round-trips through JSON.
        var p = decoded
        p.setAutoCoverDetection(85)
        XCTAssertEqual(p.autoCover?.detection, 85)
        XCTAssertEqual(p.unsearched.first?.parts, VideoBodySearch.intimate.parts)
        let back = try VideoProject.decode(p.encoded())
        XCTAssertEqual(back.autoCover?.detection, 85)
        XCTAssertEqual(back.unsearched.first?.parts, VideoBodySearch.intimate.parts)

        // Searching at the new level clears unsearched, replaces untouched auto covers, and keeps hand-made / hand-changed covers.
        var hand = found(.chest, x: 0.9)
        hand.found = nil
        var tweaked = found(.chest, x: 0.2)
        tweaked.change(at: 0, dx: 0.05)
        let untouched = found(.groin, x: 0.5)
        p.clips[0].covers = [hand, tweaked, untouched]
        p.clips[0].cover([found(.chest, x: 0.7)], parts: VideoBodySearch.intimate.parts, from: 0, to: 4, detection: 85)
        XCTAssertTrue(p.unsearched.isEmpty)
        XCTAssertEqual(p.clips[0].searched?.detection, 85)
        XCTAssertEqual(p.clips[0].covers.count, 3, "hand-made, hand-changed, and newly found cover")
        XCTAssertTrue(p.clips[0].covers.contains { $0.id == hand.id })
        XCTAssertTrue(p.clips[0].covers.contains { $0.id == tweaked.id })
        XCTAssertFalse(p.clips[0].covers.contains { $0.id == untouched.id })

        // 0% clears untouched automatic covers, keeps hand-made and hand-changed covers, and requires no search.
        p.setAutoCoverDetection(0)
        XCTAssertEqual(p.autoCover?.detection, 0)
        XCTAssertTrue(p.unsearched.isEmpty)
        XCTAssertEqual(p.clips[0].covers.map(\.id), [hand.id, tweaked.id])

        // Raising back to 70% schedules a search again rather than pretending the clip is already covered.
        p.setAutoCoverDetection(70)
        XCTAssertEqual(p.unsearched.first?.parts, VideoBodySearch.intimate.parts)
    }

    /** Covers made by Find belong to the person: Auto Cover's 0%, lower levels and off switch leave them alone. */
    func testFindCoversSurviveAutoCoverZeroLowLevelAndOff() throws {
        // Older project JSON without `own` decodes it as false, and `own = true` round-trips.
        let legacy = #"{"version":3,"clips":[{"path":"a.mov","sourceOut":4,"covers":[{"kind":"blur","found":"chest","track":{"points":[{"t":0,"x":0.4,"y":0.5,"w":0.1,"h":0.1,"sure":1}]}}]}]}"#
        let decoded = try VideoProject.decode(Data(legacy.utf8))
        XCTAssertFalse(try XCTUnwrap(decoded.clips[0].covers.first).own)

        let intimate = VideoBodySearch.intimate.parts
        var p = VideoProject()
        var c = clip(0, 4)
        var fromFind = found(.chest, x: 0.3)
        fromFind.own = true
        let auto = found(.groin, x: 0.6)
        c.cover([auto], parts: intimate, from: 0, to: 4, detection: 70)
        c.cover([fromFind], parts: [.chest], from: 0, to: 4, automatic: false)
        p.clips = [c]
        p.setAutoCover(.intimate, look: found(.chest, x: 0))
        let back = try VideoProject.decode(p.encoded())
        XCTAssertTrue(back.clips[0].covers.contains { $0.id == fromFind.id && $0.own })

        // Lower automatic level finding nothing drops the automatic cover and keeps the Find cover.
        var low = p
        low.clips[0].cover([], parts: intimate, from: 0, to: 4, detection: 40, autoLook: low.autoCover?.look, automatic: true)
        XCTAssertEqual(low.clips[0].covers.map(\.id), [fromFind.id])

        // Dropping to 0% clears the automatic cover and keeps the Find cover.
        var zero = p
        zero.setAutoCoverDetection(0)
        XCTAssertEqual(zero.clips[0].covers.map(\.id), [fromFind.id])

        // Switching Auto Cover off also keeps the Find cover.
        var off = p
        off.setAutoCover(nil, look: found(.chest, x: 0))
        XCTAssertEqual(off.clips[0].covers.map(\.id), [fromFind.id])

        // Running Find again matches and updates its own cover instead of duplicating it.
        var refind = c
        var movedFind = found(.chest, x: 0.32)
        movedFind.own = true
        refind.cover([movedFind], parts: [.chest], from: 0, to: 4, automatic: false)
        XCTAssertEqual(refind.covers.filter { $0.own }.count, 1)
        XCTAssertEqual(refind.covers.first { $0.own }?.track.points.first?.x ?? 0, 0.32, accuracy: 1e-9)
    }

    /** Above 70%, low-threshold pose and extra looks keep every 70% box intact and drop additions only when largely contained. */
    func testHigherDetectionKeepsStandardBoxesAndDropsOnlyLargelyContained() {
        let baseBody = standing
        // Weak noisy shoulders and hips pull the relaxed chest and groin boxes off the 70% placement, and a shifted nose moves body.face.
        let relaxedBody = VideoBody(
            nose: P(x: 235, y: 60), neck: P(x: 200, y: 100),
            leftShoulder: P(x: 340, y: 95), rightShoulder: P(x: 150, y: 100),
            root: P(x: 200, y: 240), leftHip: P(x: 330, y: 245), rightHip: P(x: 168, y: 240),
            leftKnee: P(x: 235, y: 360), rightKnee: P(x: 165, y: 360)
        )
        let parts: Set<VideoBodyPart> = [.face, .chest, .groin]
        let at70 = VideoSighting.combine(faces: [], bodies: [(standard: baseBody, relaxed: nil)], width: 400, height: 400, parts: parts, detection: VideoCoverDetection(70))
        let at90 = VideoSighting.combine(faces: [], bodies: [(standard: baseBody, relaxed: relaxedBody)], width: 400, height: 400, parts: parts, detection: VideoCoverDetection(90))
        XCTAssertEqual(at90.base, at70.all, "70% base stays identical")
        // Every 70% box is kept bit-identical in the 90% output.
        for s in at70.all {
            XCTAssertTrue(at90.all.contains { $0.part == s.part && $0.rect == s.rect }, "70% \(s.part) box was altered or dropped")
        }
        // The shifted relaxed boxes are added as extra boxes rather than replacing the 70% ones.
        XCTAssertGreaterThan(at90.all.filter { $0.part == .chest }.count, at70.all.filter { $0.part == .chest }.count)
        XCTAssertGreaterThan(at90.all.filter { $0.part == .groin }.count, at70.all.filter { $0.part == .groin }.count)
        XCTAssertGreaterThan(at90.all.filter { $0.part == .face }.count, at70.all.filter { $0.part == .face }.count)

        // Boxes that merely touch or partly overlap stay; only a largely-contained box of the same part is dropped.
        let a = VideoSighting(part: .chest, rect: VideoRect(x: 0.4, y: 0.4, w: 0.2, h: 0.2))
        let touching = VideoSighting(part: .chest, rect: VideoRect(x: 0.52, y: 0.4, w: 0.2, h: 0.2))
        let contained = VideoSighting(part: .chest, rect: VideoRect(x: 0.41, y: 0.41, w: 0.16, h: 0.16))
        let otherPart = VideoSighting(part: .groin, rect: VideoRect(x: 0.41, y: 0.41, w: 0.16, h: 0.16))
        XCTAssertTrue(a.rect.touches(touching.rect))
        XCTAssertFalse(a.rect.largelyContains(touching.rect))
        XCTAssertTrue(a.rect.largelyContains(contained.rect))
        let merged = VideoSighting.union([a], with: [touching, contained, otherPart])
        XCTAssertEqual(merged.map(\.rect), [a.rect, touching.rect, otherPart.rect])
    }

    /** Above 70%, tracks never cover less than 70% does: reappearances get lead-in and drifted/extra paths never lose 70% coverage. */
    func testHigherDetectionNeverCoversLessThanStandardOnTracks() {
        func covered(_ tracks: [VideoFound], part: VideoBodyPart, at t: Double, x: Double, y: Double) -> Bool {
            tracks.contains { f in
                guard f.part == part, let p = f.track.at(t), !p.isAbsent else { return false }
                let hw = max(p.w, 1e-6) * f.part.coverSize / 2
                let hh = max(p.h, 1e-6) * f.part.coverSize / 2
                return abs(x - p.x) <= hw && abs(y - p.y) <= hh
            }
        }
        func run(level: Int, to: Double,
                 baseAt: (Double) -> [VideoSighting],
                 extraAt: (Double) -> [VideoSighting] = { _ in [] },
                 track: (VideoRect, Double) -> (box: VideoRect, confidence: Double)? = { _, _ in nil }) -> [VideoFound] {
            let det = VideoCoverDetection(level)
            var s = VideoSightings(aspect: 16.0 / 9, from: 0, to: to, detection: det)
            for i in 0...Int((to * 10).rounded()) {
                let t = Double(i) / 10
                let base = baseAt(t)
                let all = det.level > VideoCoverDetection.standard ? VideoSighting.union(base, with: extraAt(t)) : base
                for m in s.add(all, base: base, at: t) {
                    let path = s.paths[m]
                    if let followed = track(path.box, t) {
                        let minConf = path.isStandard ? VideoCoverDetection(VideoCoverDetection.standard).trackConfidence : det.trackConfidence
                        s.follow(m, followed.confidence >= minConf ? followed.box : nil, at: t)
                    } else {
                        s.follow(m, nil, at: t)
                    }
                }
            }
            return s.tracks()
        }

        // 1. Patience / lead-in: subject leaves x=0.25 at 0.5 s and reappears nearby at x=0.42 at 1.7 s
        // (1.2 s gap: past 70%'s 1.0 s patience, inside 80%/90%/100% patience, and within the pairing radius).
        let reappear: (Double) -> [VideoSighting] = { t in
            if t <= 0.51 { return [self.sight(.chest, 0.25)] }
            if t >= 1.69 && t <= 2.21 { return [self.sight(.chest, 0.42)] }
            return []
        }
        let base70 = run(level: 70, to: 3.5, baseAt: reappear)
        // 70% with explicit base is bit-identical to single-argument add.
        var plain70 = VideoSightings(aspect: 16.0 / 9, from: 0, to: 3.5, detection: VideoCoverDetection(70))
        for i in 0...35 {
            let t = Double(i) / 10
            for m in plain70.add(reappear(t), at: t) { plain70.follow(m, nil, at: t) }
        }
        let plainTracks = plain70.tracks()
        XCTAssertEqual(base70.map(\.part), plainTracks.map(\.part), "70% stays bit-identical")
        XCTAssertEqual(base70.map(\.track), plainTracks.map(\.track), "70% stays bit-identical")
        XCTAssertEqual(base70.map(\.fabric), plainTracks.map(\.fabric), "70% stays bit-identical")
        XCTAssertTrue(covered(base70, part: .chest, at: 1.3, x: 0.42, y: 0.5), "70% gives lead-in at the new place")

        for level in [80, 90, 100] {
            let hi = run(level: level, to: 3.5, baseAt: reappear)
            let det = VideoCoverDetection(level)
            // The new place gets its full `lead` lead-in at every level above 70%.
            XCTAssertTrue(covered(hi, part: .chest, at: 1.7 - det.lead + 0.05, x: 0.42, y: 0.5), "missing lead-in at \(level)%")
            // Every moment and spot covered at 70% is also covered at higher levels.
            for t in stride(from: 0.0, through: 3.5, by: 0.1) {
                for x in [0.25, 0.42] where covered(base70, part: .chest, at: t, x: x, y: 0.5) {
                    XCTAssertTrue(covered(hi, part: .chest, at: t, x: x, y: 0.5), "uncovered at \(level)% t=\(t) x=\(x)")
                }
            }
        }

        // 2. Tracker drift & trust: a low-confidence tracker (0.25) drifts off-target while 70% holds the last seen box.
        let brief: (Double) -> [VideoSighting] = { t in t <= 0.41 ? [self.sight(.chest, 0.3)] : [] }
        let drifting: (VideoRect, Double) -> (box: VideoRect, confidence: Double)? = { box, _ in
            (VideoRect(x: min(0.85, box.x + 0.15), y: box.y, w: box.w, h: box.h), 0.25)
        }
        let held70 = run(level: 70, to: 3, baseAt: brief, track: drifting)
        let drifted100 = run(level: 100, to: 3, baseAt: brief, track: drifting)
        for t in stride(from: 0.0, through: 3.0, by: 0.1) where covered(held70, part: .chest, at: t, x: 0.3, y: 0.5) {
            XCTAssertTrue(covered(drifted100, part: .chest, at: t, x: 0.3, y: 0.5), "100% lost 70% held coverage at t=\(t)")
        }

        // 3. Extra relaxed sightings (and minSeen=1) never reduce 70% coverage.
        let extraNoise: (Double) -> [VideoSighting] = { t in
            abs(t - 1.0) < 0.01 ? [self.sight(.chest, 0.7)] : [self.sight(.chest, 0.28)]
        }
        let withExtra95 = run(level: 95, to: 3.5, baseAt: reappear, extraAt: extraNoise)
        for t in stride(from: 0.0, through: 3.5, by: 0.1) {
            for x in [0.25, 0.42] where covered(base70, part: .chest, at: t, x: x, y: 0.5) {
                XCTAssertTrue(covered(withExtra95, part: .chest, at: t, x: x, y: 0.5), "extra sighting reduced 70% coverage at t=\(t) x=\(x)")
            }
        }
        XCTAssertTrue(covered(withExtra95, part: .chest, at: 1.0, x: 0.7, y: 0.5), "minSeen=1 single glimpse still caught at 95%")
    }

    /** Hand-changed size or look counts as changed by hand, and unmatched hand-changed covers survive only level changes or 0%, not unchanged re-searches or cut/misplaced clips. */
    func testHandChangedSizeAndLookSurviveLevelChangeAndZeroOnly() {
        let intimate = VideoBodySearch.intimate.parts
        let autoLook = found(.chest, x: 0, .leak)

        var resized = found(.chest, x: 0.2, .leak)
        resized.size = 1.8
        var restyled = found(.groin, x: 0.5, .blur)
        restyled.size = VideoBodyPart.groin.coverSize
        let untouched = found(.chest, x: 0.8, .leak)

        XCTAssertTrue(resized.isHandChanged(autoLook: autoLook))
        XCTAssertTrue(restyled.isHandChanged(autoLook: autoLook))
        XCTAssertFalse(untouched.isHandChanged(autoLook: autoLook))

        var p = VideoProject()
        var c = clip(0, 4)
        c.cover([resized, restyled, untouched], parts: intimate, from: 0, to: 4, detection: 70, autoLook: autoLook)
        p.clips = [c]
        p.setAutoCover(.intimate, look: autoLook)
        XCTAssertTrue(p.clips[0].hasUntouchedAutoCovers(intimate, autoLook: autoLook))

        // Going to 0% drops the untouched cover and keeps the hand-resized and hand-restyled ones.
        p.setAutoCoverDetection(0)
        XCTAssertEqual(p.clips[0].covers.map(\.id), [resized.id, restyled.id])
        XCTAssertFalse(p.clips[0].hasUntouchedAutoCovers(intimate, autoLook: autoLook))

        // Raising back to 70% with no matches keeps both hand-changed covers (cleared at 0%).
        p.setAutoCoverDetection(70)
        p.clips[0].cover([], parts: intimate, from: 0, to: 4, detection: 70, autoLook: autoLook)
        XCTAssertEqual(p.clips[0].covers.map(\.id), [resized.id, restyled.id])

        // Dropping to 40% (level differs from 70%) with no matches keeps both hand-changed covers.
        p.setAutoCoverDetection(40)
        p.clips[0].cover([], parts: intimate, from: 0, to: 4, detection: 40, autoLook: autoLook)
        XCTAssertEqual(p.clips[0].covers.map(\.id), [resized.id, restyled.id])

        // Re-searching at an UNCHANGED level (40% -> 40%) with no match drops unmatched hand-changed covers.
        var unchanged = p.clips[0]
        unchanged.cover([], parts: intimate, from: 0, to: 6, detection: 40, autoLook: autoLook)
        XCTAssertTrue(unchanged.covers.isEmpty)

        // When the previous search was cut short (>= 8 covers, way < 3) or may be misplaced on a flipped clip (way < 4),
        // unmatched hand-changed covers are dropped even on level change.
        var cutShort = p.clips[0]
        cutShort.covers += (0..<6).map { found(.chest, x: Double($0) / 10) }
        cutShort.searched?.way = 2
        cutShort.cover([], parts: intimate, from: 0, to: 4, detection: 85, autoLook: autoLook)
        XCTAssertTrue(cutShort.covers.isEmpty)

        var misplaced = p.clips[0]
        misplaced.flip = true
        misplaced.searched?.way = 3
        misplaced.cover([], parts: intimate, from: 0, to: 4, detection: 85, autoLook: autoLook)
        XCTAssertTrue(misplaced.covers.isEmpty)
    }
}
