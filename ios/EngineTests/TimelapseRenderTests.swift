import AVFoundation
import CoreVideo
import XCTest

/** Camera's timelapse render (`Camera/timelapse/TimelapseRender.swift`) on a generated source clip. */
final class TimelapseRenderTests: XCTestCase {
    private var dir: URL!
    private var source: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tlrender-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        source = dir.appendingPathComponent("source.mov")
        try await Self.makeClip(at: source, width: 640, height: 360, seconds: 3, fps: 30)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testProbeReadsTheClip() async throws {
        let found = await TimelapseRender.probe(source)
        let probe = try XCTUnwrap(found)
        XCTAssertEqual(probe.duration, 3, accuracy: 0.1)
        XCTAssertEqual(probe.width, 640)
        XCTAssertEqual(probe.height, 360)
        XCTAssertEqual(probe.fps, 30, accuracy: 1)
    }

    func testPlanLengthFollowsSpeedTrimAndLoop() async throws {
        var edits = TimelapseEdits()
        edits.speed = 2
        var plan = try await TimelapseRender.plan(source: source, edits: edits)
        XCTAssertEqual(plan.seconds, 1.5, accuracy: 0.1)
        edits.trimStart = 0.5
        plan = try await TimelapseRender.plan(source: source, edits: edits)
        XCTAssertEqual(plan.seconds, 0.75, accuracy: 0.1)
        edits.loop = true
        plan = try await TimelapseRender.plan(source: source, edits: edits)
        XCTAssertEqual(plan.seconds, 0.75 * Double(TimelapseEdits.loopRepeats), accuracy: 0.15)
        // A GIF carries its own loop flag: the clip is not repeated.
        let gif = try await TimelapseRender.plan(source: source, edits: edits, forVideo: false)
        XCTAssertEqual(gif.seconds, 0.75, accuracy: 0.1)
    }

    func testSquareCropExportsASquareVideo() async throws {
        var edits = TimelapseEdits()
        edits.speed = 4
        edits.crop = .square
        let plan = try await TimelapseRender.plan(source: source, edits: edits)
        XCTAssertEqual(plan.size.width, plan.size.height)
        let out = dir.appendingPathComponent("out.mp4")
        try await TimelapseRender.exportVideo(plan, to: out, progress: { _ in })
        let found = await TimelapseRender.probe(out)
        let probe = try XCTUnwrap(found)
        XCTAssertEqual(probe.width, probe.height)
        XCTAssertEqual(probe.duration, 0.75, accuracy: 0.2)
    }

    func testGifIsWrittenAndCoverAndStripWork() async throws {
        var edits = TimelapseEdits()
        edits.speed = 4
        let plan = try await TimelapseRender.plan(source: source, edits: edits, forVideo: false)
        let out = dir.appendingPathComponent("out.gif")
        try await TimelapseRender.exportGif(plan, width: 320, fps: 10, to: out, progress: { _ in })
        let data = try Data(contentsOf: out)
        XCTAssertTrue(["GIF87a", "GIF89a"].contains(String(data: data.prefix(6), encoding: .ascii) ?? ""))
        // The endless loop flag (the NETSCAPE application extension).
        XCTAssertNotNil(data.range(of: Data("NETSCAPE2.0".utf8)))
        let cover = dir.appendingPathComponent("cover.jpg")
        let wrote = await TimelapseRender.writeCover(source: source, to: cover)
        XCTAssertTrue(wrote)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cover.path))
        let strip = await TimelapseRender.strip(of: source, count: 5, maxSide: 120)
        XCTAssertEqual(strip.count, 5)
    }

    /** The exported picture is not black, whole frame or cut. */
    func testExportedFramesHavePicture() async throws {
        for crop in [TimelapseEdits.Crop.original, .square] {
            var edits = TimelapseEdits()
            edits.speed = 2
            edits.crop = crop
            let plan = try await TimelapseRender.plan(source: source, edits: edits)
            let out = dir.appendingPathComponent("p-\(crop.rawValue).mp4")
            try await TimelapseRender.exportVideo(plan, to: out, progress: { _ in })
            let image = await TimelapseRender.frame(of: out, at: 0.6, maxSide: 64)
            let cg = try XCTUnwrap(image)
            XCTAssertGreaterThan(Self.mean(cg), 30, "\(crop.rawValue) export is dark")
        }
    }

    private static func mean(_ image: CGImage) -> Double {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: bytes.count, by: 4) { sum += Double(bytes[i]) + Double(bytes[i + 1]) + Double(bytes[i + 2]) }
        return sum / Double(w * h * 3)
    }

    func testPortraitTransformKeepsTheShownSize() async throws {
        let turned = dir.appendingPathComponent("turned.mov")
        try await Self.makeClip(at: turned, width: 640, height: 360, seconds: 2, fps: 30, rotated: true)
        var edits = TimelapseEdits()
        edits.speed = 2
        var plan = try await TimelapseRender.plan(source: turned, edits: edits)
        XCTAssertEqual(plan.size, CGSize(width: 360, height: 640))
        var out = dir.appendingPathComponent("o1.mp4")
        try await TimelapseRender.exportVideo(plan, to: out, progress: { _ in })
        var found = await TimelapseRender.probe(out)
        XCTAssertEqual(found?.width, 360)
        XCTAssertEqual(found?.height, 640)
        edits.crop = .square
        plan = try await TimelapseRender.plan(source: turned, edits: edits)
        out = dir.appendingPathComponent("o2.mp4")
        try await TimelapseRender.exportVideo(plan, to: out, progress: { _ in })
        found = await TimelapseRender.probe(out)
        XCTAssertEqual(found?.width, 360)
        XCTAssertEqual(found?.height, 360)
    }

    // MARK: - A generated clip

    /** A moving gradient, `fps` frames a second, H.264 in a .mov. */
    private static func makeClip(at url: URL, width: Int, height: Int, seconds: Int, fps: Int, rotated: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        if rotated { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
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
                    base[o + 2] = UInt8(i * 255 / (seconds * fps))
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
