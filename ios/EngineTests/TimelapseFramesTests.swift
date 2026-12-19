import AVFoundation
import CoreImage
import CoreVideo
import XCTest
@testable import RawBoyEngine

/** Camera's picture by picture timelapse render (`Camera/timelapse/TimelapseFrames.swift` and friends) on a generated clip. */
final class TimelapseFramesTests: XCTestCase {
    private var dir: URL!
    private var source: URL!
    private let seconds = 3
    private let fps = 30

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tlframes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        source = dir.appendingPathComponent("source.mov")
        try await Self.makeClip(at: source, width: 640, height: 360, seconds: seconds, fps: fps)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Edits

    func testEditsWrittenBeforeTheEffectsStillDecode() throws {
        let old = #"{"speed":15,"trimStart":0.1,"trimEnd":0.9,"loop":true,"crop":"square"}"#
        let e = try JSONDecoder().decode(TimelapseEdits.self, from: Data(old.utf8))
        XCTAssertEqual(e.speed, 15)
        XCTAssertTrue(e.loop)
        XCTAssertEqual(e.crop, .square)
        XCTAssertFalse(e.boomerang)
        XCTAssertNil(e.film)
        XCTAssertEqual(e.stabilize, .off)
        XCTAssertEqual(e.motionBlur, 0)
        XCTAssertFalse(e.needsFrameRender)
        var all = e
        all.boomerang = true
        all.film = "portra400"
        all.stabilize = .strong
        all.motionBlur = 50
        let back = try JSONDecoder().decode(TimelapseEdits.self, from: JSONEncoder().encode(all))
        XCTAssertEqual(back, all)
    }

    func testBlurFramesFollowSpeedAndStrength() {
        var e = TimelapseEdits()
        e.motionBlur = 100
        e.speed = 2
        XCTAssertEqual(e.blurFrames, 1, "no gap to fill below the minimum speed")
        e.speed = 8
        XCTAssertEqual(e.blurFrames, 8)
        e.motionBlur = 50
        XCTAssertEqual(e.blurFrames, 4)
        e.speed = 30
        e.motionBlur = 100
        XCTAssertEqual(e.blurFrames, TimelapseEdits.maxBlurFrames)
        e.motionBlur = 0
        XCTAssertEqual(e.blurFrames, 1)
        XCTAssertFalse(e.needsFrameRender)
        e.boomerang = true
        XCTAssertTrue(e.needsFrameRender)
        XCTAssertFalse(e.isHeavy)
        XCTAssertEqual(e.outputSeconds(sourceDuration: 8), 2 * 8.0 / 30, accuracy: 0.001)
    }

    // MARK: - Stabilizer

    func testCorrectionsLeaveASteadyPanAloneAndHoldAJitter() {
        let pan = [CGPoint](repeating: CGPoint(x: 0.01, y: 0), count: 60)
        let still = TimelapseStabilizer.corrections(steps: pan, radius: 8, limit: CGPoint(x: 0.1, y: 0.1))
        // Away from the ends a steady pan is its own smooth path.
        XCTAssertEqual(Double(still[30].x), 0, accuracy: 1e-6)

        // A shaky camera: alternating steps. The corrected path (path + correction) moves far less than the raw one.
        var steps = [CGPoint](repeating: .zero, count: 80)
        for i in 1..<80 { steps[i] = CGPoint(x: i % 2 == 0 ? 0.02 : -0.02, y: 0) }
        let fix = TimelapseStabilizer.corrections(steps: steps, radius: 8, limit: CGPoint(x: 1, y: 1))
        var path = 0.0
        var raw: [Double] = [], corrected: [Double] = []
        for i in 0..<80 {
            path += Double(steps[i].x)
            raw.append(path)
            corrected.append(path + Double(fix[i].x))
        }
        func spread(_ v: [Double]) -> Double { (v.max() ?? 0) - (v.min() ?? 0) }
        XCTAssertLessThan(spread(Array(corrected[10..<70])), spread(Array(raw[10..<70])) / 3)

        // The zoom's spare border caps the move.
        let capped = TimelapseStabilizer.corrections(steps: steps, radius: 8, limit: CGPoint(x: 0.005, y: 0.005))
        XCTAssertLessThanOrEqual(capped.map { abs(Double($0.x)) }.max() ?? 0, 0.005 + 1e-9)
    }

    /** Vision's measure agrees with a known shift, in the direction the stabilizer assumes. */
    func testStepFindsAKnownShift() throws {
        let w = 192, h = 128
        var noise = [UInt8](repeating: 0, count: (w + 64) * (h + 64) * 4)
        var seed: UInt32 = 12345
        for i in stride(from: 0, to: noise.count, by: 4) {
            seed = seed &* 1664525 &+ 1013904223
            let v = UInt8(truncatingIfNeeded: seed >> 24)
            noise[i] = v; noise[i + 1] = v &* 3; noise[i + 2] = v &* 7; noise[i + 3] = 255
        }
        let big = try XCTUnwrap(Self.image(noise, w + 64, h + 64))
        // A window onto the noise; the second one is the same noise seen 12 px to the right and 5 px up: the content moved
        // left by 12 and down by 5 in the picture.
        func window(_ ox: Int, _ oy: Int) throws -> CGImage {
            try XCTUnwrap(big.cropping(to: CGRect(x: ox, y: oy, width: w, height: h)))
        }
        let a = try window(20, 20)
        let b = try window(32, 15)
        let s = try XCTUnwrap(TimelapseStabilizer.step(from: a, to: b))
        XCTAssertEqual(Double(s.x) * Double(w), -12, accuracy: 1.5, "content moved left")
        XCTAssertEqual(Double(s.y) * Double(h), -5, accuracy: 1.5, "content moved down (y up): window moved up in image rows")
    }

    // MARK: - Pictures

    func testBlendAveragesPictures() throws {
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let mixed = TimelapseFrames.blend([black, white])
        let cg = try XCTUnwrap(CIContext().createCGImage(mixed, from: CGRect(x: 0, y: 0, width: 8, height: 8)))
        let m = Self.mean(cg)
        XCTAssertGreaterThan(m, 90)
        XCTAssertLessThan(m, 220)
        XCTAssertEqual(TimelapseFrames.blend([white]).extent, white.extent)
    }

    func testStabilizedMovesAndKeepsTheFrameFilled() throws {
        let rect = CGRect(x: 0, y: 0, width: 64, height: 48)
        let img = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: rect)
        let moved = TimelapseFrames.stabilized(img, shift: CGPoint(x: 0.04, y: 0), zoom: 1.12, rect: rect)
        XCTAssertEqual(moved.extent, rect)
        let cg = try XCTUnwrap(CIContext().createCGImage(moved, from: rect))
        // Every corner is still red: the zoom's border covers a 4% shift.
        XCTAssertGreaterThan(Self.red(cg), 200)
    }

    // MARK: - Renders

    func testBoomerangGoesThereAndBack() async throws {
        var edits = TimelapseEdits()
        edits.speed = 2
        edits.boomerang = true
        let out = dir.appendingPathComponent("boom.mp4")
        try await TimelapseFrames.export(source: source, edits: edits, film: nil, to: out, progress: { _ in })
        let probe = try await Self.probe(out)
        // 3 s at 2x is 1.5 s, there and back (the ends are not shown twice).
        XCTAssertEqual(probe.duration, 3.0 - 2.0 / 30, accuracy: 0.15)
        XCTAssertEqual(probe.width, 640)
        // The source's red grows with the frame index: up, then down.
        let reds = try await [0.1, 0.7, 1.45, 2.2, 2.8].asyncMap { t -> Double in
            Self.red(try await Self.frame(out, t))
        }
        XCTAssertLessThan(reds[0], reds[1])
        XCTAssertLessThan(reds[1], reds[2])
        XCTAssertGreaterThan(reds[2], reds[3])
        XCTAssertGreaterThan(reds[3], reds[4])
    }

    func testBoomerangThenLoopRepeatsTheCycle() async throws {
        var edits = TimelapseEdits()
        edits.speed = 4
        edits.boomerang = true
        edits.loop = true
        let out = dir.appendingPathComponent("boomloop.mp4")
        try await TimelapseFrames.export(source: source, edits: edits, film: nil, to: out, progress: { _ in })
        let probe = try await Self.probe(out)
        let cycle = 2 * Double(seconds) / 4
        XCTAssertEqual(probe.duration, cycle * Double(TimelapseEdits.loopRepeats), accuracy: 0.3)
    }

    func testMotionBlurStabilizeAndFilmStageRunOnEveryPicture() async throws {
        var edits = TimelapseEdits()
        edits.speed = 8
        edits.motionBlur = 50
        edits.stabilize = .light
        edits.film = "portra400"
        let calls = Counter()
        // A stand-in develop: the stage sees every output picture once, at its size.
        let film: TimelapseFrames.FilmStage = { image in
            calls.add(image.width)
            return image
        }
        let out = dir.appendingPathComponent("heavy.mp4")
        try await TimelapseFrames.export(source: source, edits: edits, film: film, to: out, progress: { _ in })
        let probe = try await Self.probe(out)
        let expected = Int((Double(seconds * fps) / 8).rounded())
        XCTAssertEqual(calls.count, expected, accuracy: 1)
        XCTAssertEqual(calls.width, 640)
        XCTAssertEqual(probe.width, 640)
        XCTAssertEqual(probe.height, 360)
        XCTAssertEqual(probe.duration, Double(expected) / 30, accuracy: 0.1)
        let image = try await Self.frame(out, 0.15)
        XCTAssertGreaterThan(Self.mean(image), 30)
    }

    func testCancelRemovesTheFile() async throws {
        var edits = TimelapseEdits()
        edits.speed = 2
        edits.motionBlur = 100
        edits.speed = 8
        let out = dir.appendingPathComponent("cancel.mp4")
        let task = Task {
            try await TimelapseFrames.export(source: source, edits: edits, film: nil, to: out, progress: { _ in })
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("a cancelled render finished")
        } catch is CancellationError {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testRealFilmLookDevelopsAPicture() async throws {
        let film = try TimelapseFilm(look: "portra400", strength: 100)
        let frame = try await Self.frame(source, 1, 320)
        let developed = try await film.develop(frame)
        XCTAssertEqual(developed.width, frame.width)
        XCTAssertEqual(developed.height, frame.height)
        XCTAssertNotEqual(Self.mean(developed), Self.mean(frame), accuracy: 1, "the look changed the picture")
    }

    // MARK: - Helpers

    private static func probe(_ url: URL) async throws -> TimelapseRender.Probe {
        let found = await TimelapseRender.probe(url)
        return try XCTUnwrap(found)
    }

    /** The picture at [t] exactly (the render's own `frame(of:)` may stop at a key frame; the tests need the real one). */
    private static func frame(_ url: URL, _ t: Double, _ side: Int = 64) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var w = 0
        func add(_ width: Int) { lock.lock(); n += 1; w = width; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        var width: Int { lock.lock(); defer { lock.unlock() }; return w }
    }

    private static func image(_ rgba: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        var copy = rgba
        return copy.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .makeImage()
        }
    }

    private static func channels(_ image: CGImage) -> [Double] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = [0.0, 0.0, 0.0]
        for i in stride(from: 0, to: bytes.count, by: 4) { for c in 0..<3 { sum[c] += Double(bytes[i + c]) } }
        return sum.map { $0 / Double(w * h) }
    }

    private static func mean(_ image: CGImage) -> Double { channels(image).reduce(0, +) / 3 }
    private static func red(_ image: CGImage) -> Double { channels(image)[0] }

    /** The same moving gradient as the render tests; red grows with the frame number. */
    private static func makeClip(at url: URL, width: Int, height: Int, seconds: Int, fps: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            for y in 0..<height {
                for x in 0..<width {
                    let o = y * stride + x * 4
                    base[o] = UInt8((x + i * 4) % 256)
                    base[o + 1] = UInt8(y * 255 / height)
                    base[o + 2] = UInt8(40 + i * 200 / (seconds * fps))
                    base[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? NSError(domain: "clip", code: 1) }
    }
}

private extension Sequence {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var out: [T] = []
        for element in self { out.append(try await transform(element)) }
        return out
    }
}
