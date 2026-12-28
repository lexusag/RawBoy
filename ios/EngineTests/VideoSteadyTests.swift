import AVFoundation
import RawBoyEngine
import XCTest

/** Steady the picture: the path taken out, from the picture and from the phone's motion data, and what is drawn in the end. */
final class VideoSteadyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-steady-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /** Where the hand has the picture at [t]: shifts in fractions of it, turn in radians. */
    private static func hand(_ t: Double) -> (x: Double, y: Double, turn: Double) {
        (0.015 * sin(t * 13), 0.02 * sin(t * 11 + 1), 0.012 * sin(t * 9 + 2))
    }

    private func steps(_ times: [Double], _ path: (Double) -> (x: Double, y: Double, turn: Double)) -> [VideoShakeStep] {
        times.indices.map { i in
            guard i > 0 else { return VideoShakeStep() }
            let a = path(times[i - 1]), b = path(times[i])
            return VideoShakeStep(dx: b.x - a.x, dy: b.y - a.y, turn: b.turn - a.turn)
        }
    }

    // MARK: The path

    func testAShakyShotIsSteadied() {
        // The camera drifts right while shaking; every seventh frame is missing.
        let times = (0..<150).filter { $0 % 7 != 3 }.map { Double($0) / 30 }
        let s = VideoStabiliser(times: times, steps: steps(times) { t in (0.06 * t + 0.01 * sin(t * 30), 0.01 * sin(t * 40), 0.01 * sin(t * 25)) }, aspect: 1.5)
        for (i, t) in times.enumerated() where t > 1 && t < 4 {
            XCTAssertEqual(s.x[i], 0.01 * sin(t * 30), accuracy: 0.001)
            XCTAssertEqual(s.y[i], 0.01 * sin(t * 40), accuracy: 0.001)
            XCTAssertEqual(s.turn[i], 0.01 * sin(t * 25), accuracy: 0.001)
        }
        // A drift that goes on past the clip's ends isn't taken for shake there.
        let pan = VideoStabiliser(times: times, steps: steps(times) { (0.3 * $0, 0, 0) }, aspect: 1.5)
        for x in pan.x { XCTAssertEqual(x, 0, accuracy: 1e-6) }
    }

    /** At the margin's edge the frame gives in gently. Held there, it went from one edge to the other from frame to frame. */
    func testMoreShakeThanTheMarginHoldsDoesNotJolt() {
        let times = (0..<240).map { Double($0) / 30 }, aspect = 2.39
        // A jerk of a third of the picture, and a turn.
        let path = { (t: Double) in (x: 0.35 / (1 + exp(-(t - 4) * 8)), y: 0.05 * sin(t * 3), turn: 0.05 * sin(t * 2)) }
        let s = VideoStabiliser(times: times, steps: steps(times, path), aspect: aspect)
        XCTAssertGreaterThan(s.x.map(abs).max() ?? 0, 0.01)
        for i in times.indices {
            let t = abs(sin(s.turn[i]))
            XCTAssertLessThanOrEqual(abs(s.x[i]) + 0.5 * t / aspect, VideoStabiliser.margin + 1e-6)
            XCTAssertLessThanOrEqual(abs(s.y[i]) + 0.5 * t * aspect, VideoStabiliser.margin + 1e-6)
            if i > 0 { XCTAssertLessThan(abs(s.x[i] - s.x[i - 1]), 0.012) }
        }
    }

    func testFramesNobodyCouldMeasureGoOnAtTheSameSpeed() {
        let times = (0..<120).map { Double($0) / 30 }
        var all = steps(times) { (0.3 * $0, 0, 0) }
        for i in [40, 41, 42, 90] { all[i] = .unknown }
        for x in VideoStabiliser(times: times, steps: all, aspect: 1.5).x { XCTAssertEqual(x, 0, accuracy: 1e-6) }
        for x in VideoStabiliser(times: times, steps: times.map { _ in .unknown }, aspect: 1.5).x { XCTAssertEqual(x, 0) }
    }

    /** Where frames are missing the last one stays on the screen, and so does its shift. */
    func testAFrameThatStaysKeepsItsShift() {
        var s = VideoStabiliser(times: [0, 0.04, 0.16, 0.2], steps: [VideoShakeStep](repeating: VideoShakeStep(), count: 4), aspect: 1)
        s.x = [0, 0.01, 0.03, 0.02]
        XCTAssertEqual(s.shift(at: 0.15).x, 0.01)
        XCTAssertEqual(s.shift(at: 0.1595).x, 0.03)
        XCTAssertEqual(s.shift(at: 9).x, 0.02)
        XCTAssertEqual(s.shift(at: 0.10, between: true).x, 0.02, accuracy: 1e-9)
    }

    /** The frame stays inside the picture wherever it was put, and a place is shown where it is drawn. */
    func testTheFrameStaysInThePicture() {
        var s = VideoStabiliser(times: [0, 1], steps: [VideoShakeStep(), VideoShakeStep()], aspect: 2)
        let t = 0.02, m = VideoStabiliser.margin
        s.turn = [t, t]
        s.x = [m - 0.25 * sin(t), m - 0.25 * sin(t)]
        s.y = [sin(t) - m, sin(t) - m]
        for centre in [0, 0.3, 0.5, 1.0] {
            for out in [(9.0, 16.0), (16, 9), (2, 1)] {
                let p = VideoPlacement.of(VideoCrop(zoom: VideoStabiliser.zoom, centerX: centre, centerY: centre), fill: .crop, sourceWidth: 2000,
                                          sourceHeight: 1000, outWidth: out.0, outHeight: out.1)
                let q = s.steadied(p, at: 0, between: false, aspect: 2)
                for (u, v) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] {
                    let dx = u * q.source.w * 2, dy = v * q.source.h
                    let x = q.source.x + q.source.w / 2 + (cos(t) * dx - sin(t) * dy) / 2, y = q.source.y + q.source.h / 2 + sin(t) * dx + cos(t) * dy
                    XCTAssertTrue((-1e-3...1.001).contains(x) && (-1e-3...1.001).contains(y), "\(centre) \(out): \(x) \(y)")
                    let back = q.shown(x, y, aspect: 2)
                    XCTAssertEqual(back.x, u + 0.5, accuracy: 1e-9)
                    XCTAssertEqual(back.y, v + 0.5, accuracy: 1e-9)
                }
            }
        }
    }

    // MARK: From the picture

    /** Smooth hills of random heights: nothing in them repeats. */
    private static func hills(_ x: Double, _ y: Double) -> Double {
        let i = Int(x.rounded(.down)), j = Int(y.rounded(.down)), u = x - Double(i), v = y - Double(j)
        func hill(_ i: Int, _ j: Int) -> Double { Double((((i &* 73_856_093) ^ (j &* 19_349_663)) &* 83_492_791 >> 7) & 0xff) }
        return (hill(i, j) * (1 - u) + hill(i + 1, j) * u) * (1 - v) + (hill(i, j + 1) * (1 - u) + hill(i + 1, j + 1) * u) * v
    }

    /** What moved is told in fractions of the picture (told in pixels, it once threw the frame about), somebody walking through it left out. */
    func testTheShakeIsFoundInThePicture() {
        let w = 320, h = 180, turn = 0.01
        func picture(_ moved: Bool) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    if abs(x - 150) < 45, y > 40 { // a person in the middle, going the other way
                        p[y * w + x] = UInt8(Self.hills(Double(x + (moved ? 6 : 0)) / 5 + 500, Double(y) / 5 + 500))
                        continue
                    }
                    var dx = Double(x) - 159.5, dy = Double(y) - 89.5
                    if moved {
                        (dx, dy) = (dx - 5.5, dy + 3)
                        (dx, dy) = (cos(turn) * dx + sin(turn) * dy, cos(turn) * dy - sin(turn) * dx)
                    }
                    p[y * w + x] = UInt8(Self.hills(dx / 7 + 100, dy / 7 + 100))
                }
            }
            return p
        }
        let s = VideoShakeFinder.step(picture(false), picture(true), w, h)
        XCTAssertTrue(s.measured)
        XCTAssertEqual(s.dx * Double(w), 5.5, accuracy: 0.25)
        XCTAssertEqual(s.dy * Double(h), -3, accuracy: 0.25)
        XCTAssertEqual(s.turn, turn, accuracy: 0.002)
        let flat = [UInt8](repeating: 90, count: w * h)
        XCTAssertFalse(VideoShakeFinder.step(flat, flat, w, h).measured)
    }

    // MARK: From the motion data

    /** A `.motion` file for a landscape recording of [width] x [height] whose picture moves along [path]. */
    private static func motion(_ times: [Double], _ width: Int, _ height: Int, facing: String = "back",
                               _ path: (Double) -> (x: Double, y: Double, turn: Double)) -> Data {
        var d = Data("RBMOTION".utf8)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put(_ v: Double) { put(Float(v).bitPattern) }
        let header = Data(#"{"recording":{"width":\#(width),"height":\#(height),"turns":3},"lens":{"facing":"\#(facing)","sensorOrientation":90,"activeArray":[0,0,4000,3000]}}"#.utf8)
        put(UInt16(1))
        put(UInt32(header.count))
        d.append(header)
        let start: Int64 = 5_000_000_000, f = 0.75, shape = Double(width) / Double(height), end = (times.last ?? 0) + 0.1
        for k in 0..<Int((end + 0.1) * 400) {
            let t = Double(k) / 400 - 0.05, a = path(t - 5e-4), b = path(t + 5e-4)
            d.append(1)
            put(start + Int64(t * 1e9))
            // With a drift, which the phone knows of.
            put((b.x - a.x) * 1000 / f + 0.02)
            put(-(b.y - a.y) * 1000 / (f * shape) - 0.01)
            put((b.turn - a.turn) * 1000)
            for v in [0.02, -0.01, 0] { put(v) }
        }
        for t in times {
            let at = start + Int64(t * 1e9)
            d.append(3)
            for v in [at, 0, 33_000_000, 0] { put(v) }
            put(0.0)
            put(6.9)
            put(UInt8(0))
            put(UInt16(1))
            d.append(contentsOf: Array("2".utf8))
            for v in [Int32(0), 0, 4000, 3000] { put(v) }
            put(UInt8(4))
            for v in [f * 4000, f * 4000, 2000, 1500] { put(v) }
            put(UInt16(0))
            d.append(4)
            put(at)
            put(Int64(t * 1e9))
        }
        return d
    }

    func testMotionDataTellsHowThePictureMoved() throws {
        let times = (0..<60).filter { $0 % 9 != 4 }.map { Double($0) / 30 }
        let data = Self.motion(times, 1920, 1080, Self.hand)
        let m = try XCTUnwrap(VideoMotionData(data))
        XCTAssertTrue(m.fits(duration: 2, width: 1920, height: 1080))
        XCTAssertFalse(m.fits(duration: 9, width: 1920, height: 1080), "another length")
        XCTAssertFalse(m.fits(duration: 2, width: 1440, height: 1080), "another shape")
        XCTAssertFalse(try XCTUnwrap(VideoMotionData(Self.motion(times, 1920, 1080, facing: "front", Self.hand))).fits(duration: 2, width: 1920, height: 1080))
        for (a, b) in zip(m.steps(at: times), steps(times, Self.hand)) {
            XCTAssertEqual(a.dx, b.dx, accuracy: 2e-4)
            XCTAssertEqual(a.dy, b.dy, accuracy: 2e-4)
            XCTAssertEqual(a.turn, b.turn, accuracy: 2e-4)
        }
        // Cut short anywhere, or not a motion file: no crash.
        for n in stride(from: 0, to: data.count, by: 997) { _ = VideoMotionData(data.prefix(n))?.steps(at: times) }
        XCTAssertNil(VideoMotionData(Data("something else altogether".utf8)))
        let take = URL(fileURLWithPath: "/takes/VID_1/VID_1-flat.mov")
        XCTAssertEqual(VideoMotionData.files(for: take).map(\.lastPathComponent), ["VID_1-flat.motion", "VID_1.motion", "take.motion"])
        XCTAssertEqual(VideoMotionData.files(for: URL(fileURLWithPath: "/a/VID_1-stab.mp4")).map(\.lastPathComponent), ["VID_1-stab.motion"])
    }

    // MARK: What is drawn

    /** A dot on a shaken picture, some of whose frames are missing, keeps still once steadied: by its motion data and without, turned and mirrored. */
    func testADotKeepsStillInTheSteadiedClip() async throws {
        guard VideoGradeRenderer.shared != nil else { throw XCTSkip("No Metal device") }
        let w = 384, h = 216, shape = 16.0 / 9
        let url = try await VideoTestClip.make(in: folder, "shaken.mov", width: w, height: h, seconds: 3, without: [20, 21, 44, 60]) { x, y, t in
            let p = Self.hand(t), dx = (x - 0.5 - p.x) * shape, dy = y - 0.5 - p.y
            let u = cos(p.turn) * dx + sin(p.turn) * dy, v = cos(p.turn) * dy - sin(p.turn) * dx
            if hypot(u - 0.45, v + 0.25) < 0.03 { return SIMD3(0.9, 0.05, 0.05) }
            return SIMD3(repeating: 0.2 + 0.5 * Self.hills(u * 18 + 100, v * 18 + 100) / 255)
        }
        let media = try await VideoMedia.load(url)
        let times = try XCTUnwrap(VideoDropFinder.times(media))
        XCTAssertEqual(times.count, 86)
        for byMotion in [false, true] {
            if byMotion { try Self.motion(times, w, h, Self.hand).write(to: url.deletingPathExtension().appendingPathExtension("motion")) }
            XCTAssertEqual(VideoMotionData.beside(url, duration: media.duration, width: media.width, height: media.height) != nil, byMotion)
            var m = VideoMaterial()
            m.media[url.path] = media
            m.filler = await VideoFiller.media()
            m.steady[url.path] = try VideoShake.analyse(media, work: VideoWork())
            for (turns, flip) in [(0, false), (1, false), (0, true)] {
                func wander(_ on: Bool) async throws -> Double {
                    var p = VideoProject()
                    p.automaticSize = false
                    (p.width, p.height) = turns == 0 ? (w, h) : (h, w)
                    p.clips = [VideoClip(path: url.path, sourceDuration: media.duration)]
                    p.clips[0].turns = turns
                    p.clips[0].flip = flip
                    p.clips[0].stabilise = on
                    let built = try VideoTimeline.build(p, m)
                    let g = AVAssetImageGenerator(asset: built.composition)
                    g.videoComposition = built.videoComposition
                    g.requestedTimeToleranceBefore = .zero
                    g.requestedTimeToleranceAfter = .zero
                    var places: [SIMD2<Double>] = []
                    for f in stride(from: 15, to: 75, by: 3) {
                        places.append(try Self.dot(await g.image(at: VideoTimeline.time((Double(f) + 0.5) / 30)).image))
                    }
                    let middle = places.reduce(.zero, +) / Double(places.count)
                    return places.map { hypot($0.x - middle.x, $0.y - middle.y) }.max() ?? 0
                }
                let before = try await wander(false), after = try await wander(true)
                XCTAssertGreaterThan(before, 5, "pixels")
                XCTAssertLessThan(after, 0.2 * before, "motion data \(byMotion), turned \(turns), mirrored \(flip): \(before) -> \(after) pixels")
            }
        }
    }

    /** The middle of what is red in [image], in pixels. */
    private static func dot(_ image: CGImage) throws -> SIMD2<Double> {
        let w = image.width, h = image.height
        let c = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = try XCTUnwrap(c.data).assumingMemoryBound(to: UInt8.self)
        var sum = SIMD2<Double>.zero, n = 0.0
        for y in 0..<h {
            for x in 0..<w where Int(p[(y * w + x) * 4]) > Int(p[(y * w + x) * 4 + 1]) + 80 {
                sum += SIMD2(Double(x), Double(y))
                n += 1
            }
        }
        XCTAssertGreaterThan(n, 20)
        return sum / max(1, n)
    }

    /** Exports the clip in RAWBOY_STEADY_IN steadied to RAWBOY_STEADY_OUT, at RAWBOY_STEADY_FPS, for a look at a real one. */
    func testExportARealClip() async throws {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["RAWBOY_STEADY_IN"], let out = e["RAWBOY_STEADY_OUT"] else { throw XCTSkip("RAWBOY_STEADY_IN isn't set") }
        let url = URL(fileURLWithPath: path), media = try await VideoMedia.load(url)
        var m = VideoMaterial()
        m.media[path] = media
        m.filler = await VideoFiller.media()
        m.steady[path] = try VideoShake.analyse(media, work: VideoWork())
        var p = VideoProject()
        p.automaticSize = false
        (p.width, p.height) = (1280, 720)
        p.fps = VideoRate.named(Double(e["RAWBOY_STEADY_FPS"] ?? "") ?? 30)
        p.clips = [VideoClip(path: path, sourceDuration: media.duration)]
        p.clips[0].stabilise = true
        let s = VideoExportSettings(), t = try VideoTimeline.build(p, m, deep: s.writesTenBit)
        _ = try await VideoExporter().export(t, project: p, settings: s, range: CMTimeRange(start: .zero, duration: t.duration), evenLoudness: false,
                                             to: URL(fileURLWithPath: out)) { _, _ in }
    }
}
