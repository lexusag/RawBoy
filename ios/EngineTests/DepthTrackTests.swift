import CoreGraphics
import CoreVideo
import RawBoyEngine
import XCTest

/** DepthTrack: depth (LiDAR) in tap-to-track, and LidarChoice. */
final class DepthTrackTests: XCTestCase {
    /** A width x height depth picture at `far` metres with `things` (cells) at their distances. */
    private func scene(_ things: [(CGRect, Float)], far: Float = 2, width: Int = 240, height: Int = 320) -> SceneDepth {
        var z = [Float](repeating: far, count: width * height)
        for (r, d) in things {
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) { z[y * width + x] = d }
            }
        }
        return SceneDepth(width: width, height: height, metres: z)
    }

    private func mask(_ rects: [CGRect], width: Int = 240, height: Int = 320) -> [Bool] {
        var bits = [Bool](repeating: false, count: width * height)
        for r in rects {
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) { bits[y * width + x] = true }
            }
        }
        return bits
    }

    private let all = CGRect(x: 0, y: 0, width: 1, height: 1)
    /** A thin thing in front of a bottle: cells. */
    private let vape = CGRect(x: 110, y: 120, width: 14, height: 80)
    private let bottle = CGRect(x: 80, y: 90, width: 80, height: 160)
    private var tap: CGPoint { CGPoint(x: vape.midX / 240, y: vape.midY / 320) }

    func testNearTakesTheNearerSideAndSkipsHoles() {
        let map = scene([(CGRect(x: 0, y: 0, width: 120, height: 320), 0.5)])
        // On the edge: half near, half far.
        XCTAssertEqual(map.near(CGPoint(x: 0.5, y: 0.5)), 0.5)
        XCTAssertEqual(map.near(CGPoint(x: 0.9, y: 0.5)), 2)
        XCTAssertNil(scene([], far: .nan).near(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertNil(scene([], far: 30).near(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertNil(map.near(CGPoint(x: 1.2, y: 0.5)))
    }

    func testCutKeepsTheThingInFront() throws {
        let map = scene([(bottle, 0.65), (vape, 0.5)])
        let cut = map.cut(mask([bottle]), width: 240, height: 320, over: all, at: tap)
        let shape = try XCTUnwrap(ObjectShape.find(width: 240, height: 320, bits: cut, at: tap))
        XCTAssertEqual(shape.box.width * 240, vape.width, accuracy: 0.5)
        XCTAssertEqual(shape.box.height * 320, vape.height, accuracy: 0.5)
    }

    func testCutOfAMaskOverAPartOfThePicture() throws {
        let map = scene([(bottle, 0.65), (vape, 0.5)])
        // The mask covers the square 60..180 x 100..220, at twice the depth picture's resolution.
        let place = CGRect(x: 60.0 / 240, y: 100.0 / 320, width: 120.0 / 240, height: 120.0 / 320)
        let bits = [Bool](repeating: true, count: 240 * 240)
        let at = CGPoint(x: (vape.midX - 60) / 120, y: (vape.midY - 100) / 120)
        let cut = map.cut(bits, width: 240, height: 240, over: place, at: at)
        let shape = try XCTUnwrap(ObjectShape.find(width: 240, height: 240, bits: cut, at: at))
        XCTAssertEqual(shape.box.width, vape.width / 120, accuracy: 0.02)
    }

    func testCutLeavesASlantedSurfaceAndMissingDepth() {
        // A surface running away from 0.5 m to 1.3 m.
        var z = [Float](repeating: 0, count: 240 * 320)
        for y in 0..<320 {
            for x in 0..<240 { z[y * 240 + x] = 0.5 + Float(y) / 400 }
        }
        let slope = SceneDepth(width: 240, height: 320, metres: z)
        let bits = mask([bottle])
        let at = CGPoint(x: 0.5, y: 0.5)
        XCTAssertEqual(slope.cut(bits, width: 240, height: 320, over: all, at: at), bits)
        XCTAssertEqual(scene([], far: .nan).cut(bits, width: 240, height: 320, over: all, at: at), bits)
        // Mostly holes (glass): not cut to pieces.
        let holes = scene([(bottle, .nan), (vape, 0.5)])
        XCTAssertEqual(holes.cut(bits, width: 240, height: 320, over: all, at: tap), bits)
    }

    func testRegionFindsAThingWithoutAMaskAndNotTheWall() throws {
        let map = scene([(vape, 0.5)])
        let shape = try XCTUnwrap(map.region(at: tap))
        XCTAssertEqual(shape.box.width * 240, vape.width, accuracy: 0.5)
        XCTAssertNil(map.region(at: CGPoint(x: 0.1, y: 0.1)), "the wall")
        XCTAssertNil(scene([(vape, 4)], far: 5).region(at: tap), "too far")
    }

    func testSubjectDistanceRefusals() {
        var d = SubjectDistance(1)
        XCTAssertTrue(d.refuses(0.6, relock: false), "covered by something nearer")
        XCTAssertTrue(d.refuses(2, relock: false), "what is behind it")
        XCTAssertFalse(d.refuses(0.85, relock: false))
        XCTAssertFalse(d.refuses(0.65, relock: true), "it may have come closer while gone")
        XCTAssertTrue(d.refuses(0.4, relock: true))
        XCTAssertFalse(d.refuses(nil, relock: false))
        XCTAssertFalse(d.refuses(.nan, relock: false))
        d.follow(0.9)
        XCTAssertEqual(try XCTUnwrap(d.metres), 0.97, accuracy: 0.001)
        d.follow(0.1)
        XCTAssertEqual(try XCTUnwrap(d.metres), 0.97, accuracy: 0.001)
        var unknown = SubjectDistance()
        XCTAssertFalse(unknown.refuses(0.5, relock: false))
        unknown.follow(0.5)
        XCTAssertEqual(unknown.metres, 0.5)
        unknown.reset(nil)
        XCTAssertNil(unknown.metres)
    }

    func testTurnedAsTheGreyCopyIsTurned() throws {
        // A BGRA frame and a depth buffer of the same scene, turned by both: the bright corner stays the near corner.
        let w = 64, h = 48
        var z = [Float](repeating: 2, count: w * h)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels))
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<h {
            for x in 0..<w {
                let corner = x < w / 4 && y < h / 4
                if corner { z[y * w + x] = 0.5 }
                memset(base + y * stride + x * 4, corner ? 255 : 0, 4)
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        for rotation in 0..<4 {
            for mirror in [false, true] {
                let grey = try XCTUnwrap(TrackPixels.grey(pixels, rotation: rotation, mirror: mirror, maxDimension: 64))
                let depth = SceneDepth.turned(z, width: w, height: h, rotation: rotation, mirror: mirror)
                XCTAssertEqual(depth.width, grey.0)
                XCTAssertEqual(depth.height, grey.1)
                XCTAssertEqual(depth.metres.map { $0 < 1 }, grey.2.map { $0 > 127 }, "rotation \(rotation) \(mirror)")
            }
        }
    }

    func testHistoryGivesTheNearestInTime() {
        var history = DepthHistory(capacity: 3)
        for i in 0..<5 { history.add(SceneDepth(width: 1, height: 1, metres: [Float(i)]), time: Double(i) / 15) }
        XCTAssertNil(history.nearest(0), "gone")
        XCTAssertEqual(history.nearest(3.0 / 15 + 0.01)?.metres, [3])
        XCTAssertNil(history.nearest(1))
        history.add(SceneDepth(width: 1, height: 1, metres: [9]), time: 0)
        XCTAssertNil(history.nearest(4.0 / 15), "a clock that went back")
    }

    func testRefusedMatchIsNotFound() {
        let w = 96, h = 96
        var grey = [UInt8](repeating: 100, count: w * h)
        for y in 36..<60 {
            for x in 36..<60 { grey[y * w + x] = ((x / 4) + (y / 6)) % 2 == 0 ? 220 : 30 }
        }
        let tracker = PatternTracker()
        XCTAssertTrue(tracker.start(width: w, height: h, grey: grey, x: 0.5, y: 0.5, now: 0))
        tracker.refuses = { _, _, _ in true }
        XCTAssertEqual(tracker.update(width: w, height: h, grey: grey, now: 66)?.found, false)
        tracker.refuses = nil
        XCTAssertEqual(tracker.update(width: w, height: h, grey: grey, now: 132)?.found, true)
    }

    func testLidarOnlyForTheBackWideWhereItFits() {
        func wanted(front: Bool = false, lens: String = "W", video: Bool = false,
                    appleLog: Bool = false, fps: Int = 30, stabilization: Bool = false) -> Bool {
            LidarChoice.wanted(front: front, lens: lens, video: video, appleLog: appleLog, fps: fps,
                               stabilization: stabilization)
        }
        XCTAssertTrue(wanted())
        XCTAssertTrue(wanted(stabilization: true), "photo frames are never stabilized")
        XCTAssertFalse(wanted(front: true))
        XCTAssertFalse(wanted(lens: "UW"))
        XCTAssertFalse(wanted(lens: "T"))
        XCTAssertTrue(wanted(video: true))
        XCTAssertFalse(wanted(video: true, appleLog: true))
        XCTAssertFalse(wanted(video: true, fps: 60))
        XCTAssertFalse(wanted(video: true, stabilization: true))
    }

    func testLidarMustLoseNothing() {
        var wide = LidarChoice.Abilities()
        wide.customExposure = true
        wide.whiteBalanceGains = true
        wide.aperture = 1.78
        wide.minIso = 50
        wide.maxIso = 8000
        wide.minExposure = 1.0 / 50000
        wide.maxExposure = 1
        wide.photoPixels = 48_000_000
        XCTAssertEqual(LidarChoice.missing(wide: wide, lidar: wide), [])
        var lidar = wide
        lidar.customExposure = false
        lidar.maxExposure = 0.25
        lidar.photoPixels = 12_000_000
        XCTAssertEqual(LidarChoice.missing(wide: wide, lidar: lidar), ["custom exposure", "shutter range", "photo size"])
        // A narrower crop of the same lens, or a smaller white balance range, changes the photo too.
        wide.fieldOfView = 73.0
        wide.maxWhiteBalanceGain = 4
        var cropped = wide
        cropped.fieldOfView = 64.0
        cropped.maxWhiteBalanceGain = 3
        XCTAssertEqual(LidarChoice.missing(wide: wide, lidar: cropped), ["field of view", "white balance range"])
        cropped.fieldOfView = 73.3
        cropped.maxWhiteBalanceGain = 4
        XCTAssertEqual(LidarChoice.missing(wide: wide, lidar: cropped), [])
    }

    func testDepthFormatOfTheVideosShape() {
        let sizes = [LidarChoice.Size(width: 160, height: 120), LidarChoice.Size(width: 320, height: 180),
                     LidarChoice.Size(width: 320, height: 240), LidarChoice.Size(width: 640, height: 480)]
        XCTAssertEqual(LidarChoice.depthFormat(sizes, video: .init(width: 4032, height: 3024)), 2)
        XCTAssertEqual(LidarChoice.depthFormat(sizes, video: .init(width: 1920, height: 1080)), 1)
        XCTAssertNil(LidarChoice.depthFormat(sizes, video: .init(width: 1000, height: 1000)))
    }

    func testLidarOnlyWhileTracking() {
        var i = LidarSwap.Inputs()
        i.eligible = true
        XCTAssertEqual(LidarSwap.decide(i), .stay, "the plain camera is the normal one")
        i.tracking = true
        XCTAssertEqual(LidarSwap.decide(i), .toLidar)
        i.eligible = false
        XCTAssertEqual(LidarSwap.decide(i), .stay, "UW, T, selfie, refused or unfit")
        i.eligible = true
        for block in [\LidarSwap.Inputs.recording, \.held, \.hot] {
            var b = i
            b[keyPath: block] = true
            XCTAssertEqual(LidarSwap.decide(b), .stay)
        }
    }

    func testLidarHeldForAMomentAfterTracking() {
        var i = LidarSwap.Inputs()
        i.eligible = true
        i.onLidar = true
        i.tracking = true
        XCTAssertEqual(LidarSwap.decide(i), .stay)
        i.tracking = false
        i.sinceTracking = 1
        XCTAssertEqual(LidarSwap.decide(i), .stay, "a re-tap soon after doesn't swap twice")
        i.sinceTracking = LidarSwap.holdSeconds
        XCTAssertEqual(LidarSwap.decide(i), .toPlain)
        i.sinceTracking = .infinity
        XCTAssertEqual(LidarSwap.decide(i), .toPlain)
    }

    func testLidarLeftWhenHotOrUnfitButNotMidWay() {
        var i = LidarSwap.Inputs()
        i.eligible = true
        i.onLidar = true
        i.tracking = true
        i.hot = true
        XCTAssertEqual(LidarSwap.decide(i), .toPlain, "hot: back to the plain camera even while tracking")
        i.hot = false
        i.eligible = false
        XCTAssertEqual(LidarSwap.decide(i), .toPlain, "stabilization turned on in video")
        i.hot = true
        var b = i
        b.recording = true
        XCTAssertEqual(LidarSwap.decide(b), .stay, "never during a recording")
        b = i
        b.held = true
        XCTAssertEqual(LidarSwap.decide(b), .stay, "what is held by hand would be lost")
    }

    func testLidarSwapNeedsARestart() {
        func needs(size: Bool = false, tier: Bool = false, wants: Bool = false, stabilizes: Bool = true) -> Bool {
            LidarSwap.needsRestart(sizeChanged: size, tierChanged: tier, wantsStabilization: wants, available: true,
                                   stabilizes: stabilizes)
        }
        XCTAssertFalse(needs())
        XCTAssertFalse(needs(wants: true))
        XCTAssertFalse(needs(stabilizes: false))
        XCTAssertTrue(needs(size: true))
        XCTAssertTrue(needs(tier: true))
        XCTAssertTrue(needs(wants: true, stabilizes: false))
    }

    func testSwapErrorWaitsAndNeedsFramesToCountAsRecovered() {
        XCTAssertTrue(LidarSwap.defersError(swapping: true, sinceSwap: nil))
        XCTAssertTrue(LidarSwap.defersError(swapping: false, sinceSwap: 0.3))
        XCTAssertFalse(LidarSwap.defersError(swapping: false, sinceSwap: 5))
        XCTAssertFalse(LidarSwap.defersError(swapping: false, sinceSwap: nil))
        XCTAssertTrue(LidarSwap.recovered(running: true, lastFrame: 11, errorAt: 10, now: 11.1))
        XCTAssertFalse(LidarSwap.recovered(running: false, lastFrame: 11, errorAt: 10, now: 11.1), "stopped")
        XCTAssertFalse(LidarSwap.recovered(running: true, lastFrame: 9, errorAt: 10, now: 11), "no frame since")
        XCTAssertFalse(LidarSwap.recovered(running: true, lastFrame: 10.1, errorAt: 10, now: 11), "frames stopped")
    }

    func testSecondTapOnTheSameSpot() {
        let at = CGPoint(x: 100, y: 200)
        XCTAssertTrue(FocusTap.isSecond(sinceLast: 0.05, last: at, tap: at, radius: 40))
        XCTAssertFalse(FocusTap.isSecond(sinceLast: 0.4, last: at, tap: at, radius: 40))
        XCTAssertFalse(FocusTap.isSecond(sinceLast: 0.1, last: at, tap: CGPoint(x: 160, y: 200), radius: 40))
    }

    func testWideScalesLearnedWithLidarDroppedOnDevelopmentBuildsOnly() {
        let scales: [String: Float] = ["W": 3.5, "PW": 2.1, "UW": 0.4, "FW": 0.5, "PT": 4]
        XCTAssertEqual(LidarChoice.scalesWithoutLidarLearning(scales, bundleId: "app.rawboy.camera.dev"),
                       ["UW": 0.4, "FW": 0.5, "PT": 4])
        XCTAssertNil(LidarChoice.scalesWithoutLidarLearning(scales, bundleId: "app.rawboy.camera"))
        XCTAssertNil(LidarChoice.scalesWithoutLidarLearning(["UW": 0.4], bundleId: "app.rawboy.camera.dev"))
        XCTAssertNil(LidarChoice.scalesWithoutLidarLearning(scales, bundleId: nil))
    }
}
