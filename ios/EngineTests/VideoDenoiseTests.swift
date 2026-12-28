import CoreVideo
import Metal
import XCTest

/** The video editor's denoise: how much noise it measures, and what it does to a frame. */
final class VideoDenoiseTests: XCTestCase {
    private let width = 320, height = 180

    /** A repeatable normal random number. */
    private struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            func uniform() -> Float {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                return Float(state >> 40) / Float(1 << 24) + 1e-7
            }
            return sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform())
        }
    }

    /** Grey with a slow gradient, a step at [edge] of the width and noise of [sigma] in every channel. */
    private func frame(sigma: Float, seed: UInt64, edge: Double = 0.5, width: Int? = nil, height: Int? = nil) throws -> CVPixelBuffer {
        let width = width ?? self.width, height = height ?? self.height
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)), row = CVPixelBufferGetBytesPerRow(buffer)
        var noise = Noise(state: seed &* 7919 &+ 1)
        for y in 0..<height {
            for x in 0..<width {
                let level = Float(Double(x) < edge * Double(width) ? 0.3 : 0.6) + 0.1 * Float(y) / Float(height)
                let p = (base + y * row + x * 4).assumingMemoryBound(to: UInt8.self)
                for k in 0..<3 { p[k] = UInt8(min(255, max(0, ((level + sigma * noise.next()) * 255).rounded()))) }
                p[3] = 255
            }
        }
        return buffer
    }

    func testNoiseIsMeasuredAndACleanFrameHasNone() throws {
        let clean = try XCTUnwrap(VideoNoiseLevel.estimate(frame(sigma: 0, seed: 1)))
        XCTAssertLessThan(clean.luma, 0.002)
        for sigma: Float in [0.01, 0.03] {
            let n = try XCTUnwrap(VideoNoiseLevel.estimate(frame(sigma: sigma, seed: 2)))
            // Independent noise in three channels averages down in the brightness.
            let luma = sigma * sqrt(0.2126 * 0.2126 + 0.7152 * 0.7152 + 0.0722 * 0.0722)
            XCTAssertEqual(n.luma, luma, accuracy: 0.3 * luma, "luma at \(sigma)")
            XCTAssertGreaterThan(n.chroma, 0.5 * sigma, "colour at \(sigma)")
            XCTAssertLessThan(n.chroma, 1.6 * sigma, "colour at \(sigma)")
        }
    }

    /** Denoises [buffers] one after another and returns the last output's luma. */
    private func denoised(_ buffers: [CVPixelBuffer], _ settings: VideoClipDenoise, step: Double = 1.0 / 30) throws -> [Float] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(device.makeCommandQueue())
        let denoiser = try VideoClipDenoiser(device: device)
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
                var out: MTLTexture?
        let read = try XCTUnwrap(device.makeBuffer(length: width * height * 8, options: .storageModeShared))
        for (i, buffer) in buffers.enumerated() {
            var cv: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, try XCTUnwrap(cache), buffer, nil, .bgra8Unorm, width, height, 0, &cv)
            let picture = try XCTUnwrap(cv.flatMap(CVMetalTextureGetTexture))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            out = denoiser.encode(commands, picture: picture, buffer: buffer, frame: VideoDenoiseFrame(source: "a", time: Double(i) * step),
                                  settings: settings, stream: nil)
            if i == buffers.count - 1 {
                let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
                blit.copy(from: try XCTUnwrap(out), sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: width, height: height, depth: 1), to: read, destinationOffset: 0,
                          destinationBytesPerRow: width * 8, destinationBytesPerImage: width * height * 8)
                blit.endEncoding()
            }
            commands.commit()
            commands.waitUntilCompleted()
        }
        let p = read.contents().assumingMemoryBound(to: Float16.self)
        return (0..<width * height).map { 0.2126 * Float(p[$0 * 4]) + 0.7152 * Float(p[$0 * 4 + 1]) + 0.0722 * Float(p[$0 * 4 + 2]) }
    }

    /** The spread along a short stretch of a row, over many stretches: the noise, without the gradient down the frame. */
    private func spread(_ luma: [Float], _ columns: Range<Int>) -> Float {
        var sum: Float = 0
        for y in 0..<height {
            let row = columns.map { luma[y * width + $0] }
            let mean = row.reduce(0, +) / Float(row.count)
            sum += row.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(row.count)
        }
        return sqrt(sum / Float(height))
    }

    func testAutoTakesNoiseOutAndKeepsTheEdge() throws {
        let noisy = try (0..<6).map { try frame(sigma: 0.03, seed: UInt64($0 + 10)) }
        let off = try denoised([noisy[5]], VideoClipDenoise(mode: .manual).with(0, 0, 0))
        let one = try denoised([noisy[5]], VideoClipDenoise(mode: .auto))
        let six = try denoised(noisy, VideoClipDenoise(mode: .auto))
        let flat = 20..<120
        XCTAssertLessThan(spread(one, flat), 0.6 * spread(off, flat), "one frame")
        XCTAssertLessThan(spread(six, flat), 0.8 * spread(one, flat), "over time")
        let at = 90 * width + width / 2
        XCTAssertEqual(six[at + 2] - six[at - 3], 0.3, accuracy: 0.05, "the edge stays")
    }

    func testAMovedEdgeLeavesNoTrailAndAJumpStartsAfresh() throws {
        let before = try (0..<5).map { try frame(sigma: 0.01, seed: UInt64($0 + 30), edge: 0.5) }
        let moved = try frame(sigma: 0.01, seed: 40, edge: 0.7)
        let after = try denoised(before + [moved], VideoClipDenoise(mode: .auto))
        XCTAssertEqual(after[90 * width + width * 6 / 10], 0.35, accuracy: 0.04, "where the edge was")
        let jumped = try denoised(before, VideoClipDenoise(mode: .auto), step: 1)
        let alone = try denoised([before[4]], VideoClipDenoise(mode: .auto))
        XCTAssertEqual(spread(jumped, 20..<120), spread(alone, 20..<120), accuracy: 1e-5)
    }

    func testTheRendererDenoisesEightAndTenBitFramesAtFourK() throws {
        let renderer = try XCTUnwrap(VideoGradeRenderer.shared)
        for sigma: Float in [0, 0.03] {
            let source = try frame(sigma: sigma, seed: 50)
            var draw = VideoLayerDraw(source: .frame(source))
            let plain = try XCTUnwrap(renderer.still([draw], width: width, height: height, deep: true))
            draw.denoise = VideoClipDenoise(mode: .auto)
            let cleaned = try XCTUnwrap(renderer.still([draw], width: width, height: height, deep: true))
            // The 10-bit path: its half floats are read for the noise too.
            let before = try XCTUnwrap(VideoNoiseLevel.estimate(plain)), after = try XCTUnwrap(VideoNoiseLevel.estimate(cleaned))
            if sigma > 0 { XCTAssertLessThan(after.luma, 0.6 * before.luma) } else { XCTAssertLessThan(after.luma, 0.002) }
        }
        // Noisy frames, one after another, as playback has them.
        let large = try [60, 61].map { try frame(sigma: 0.03, seed: $0, width: 3840, height: 2160) }
        var count = 0
        func time(_ settings: VideoClipDenoise) -> Double {
            var total = 0.0
            for i in 0..<11 {
                var draw = VideoLayerDraw(source: .frame(large[i % 2]))
                draw.denoise = settings
                draw.denoiseFrame = VideoDenoiseFrame(source: "4k", time: Double(count) / 30)
                count += 1
                let start = Date()
                _ = renderer.still([draw], width: 3840, height: 2160)
                if i > 0 { total += Date().timeIntervalSince(start) }
            }
            return total / 10
        }
        let measureStart = Date()
        for i in 0..<10 { _ = VideoNoiseLevel.estimate(large[i % 2]) }
        print(String(format: "4K noise estimate: %.1f ms", Date().timeIntervalSince(measureStart) * 100))
        let off = time(VideoClipDenoise())
        print(String(format: "4K frame: %.1f ms, denoised %.1f ms", off * 1000, time(VideoClipDenoise(mode: .auto)) * 1000))
    }

    func testTheSameFrameAgainIsNotFilteredTwice() throws {
        let buffers = try (0..<3).map { try frame(sigma: 0.03, seed: UInt64($0 + 70)) }
        let once = try denoised(buffers, VideoClipDenoise(mode: .auto))
        let held = try denoised(buffers + [buffers[2], buffers[2]], VideoClipDenoise(mode: .auto))
        XCTAssertEqual(once, held)
    }

    func testSettingsAreReadWithDefaults() throws {
        let d = try JSONDecoder().decode(VideoClipDenoise.self, from: Data(#"{"mode":"manual","luma":3}"#.utf8))
        XCTAssertEqual(d.luma, 1)
        XCTAssertEqual(d.color, VideoClipDenoise.picked.color)
        XCTAssertTrue(d.isOn)
        XCTAssertFalse(VideoClipDenoise().isOn)
        XCTAssertEqual(try JSONDecoder().decode(VideoClipDenoise.self, from: JSONEncoder().encode(d)), d)
    }
}

private extension VideoClipDenoise {
    func with(_ l: Double, _ c: Double, _ t: Double) -> VideoClipDenoise {
        var d = self
        d.luma = l
        d.color = c
        d.temporal = t
        return d
    }
}
