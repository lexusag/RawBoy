import Foundation
import Metal
import XCTest
@testable import RawBoyEngine

/**
 * GPU unit tests for `LongExposureAccumulator` and `LongExposure.metal` (Wave 6 / T5.2).
 * Runs on macOS CI (`RawBoyEngineTestsMac`) and iOS (`RawBoyEngineTests`).
 */
final class LongExposureMetalTests: XCTestCase {
    private func makeHalfTexture(device: MTLDevice, width: Int, height: Int, fill: (Int, Int) -> (Float, Float, Float)) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d) else {
            throw MetalError(message: "failed to allocate test texture")
        }
        var data = [UInt16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = fill(x, y)
                let i = (y * width + x) * 4
                data[i + 0] = Float16(c.0).bitPattern
                data[i + 1] = Float16(c.1).bitPattern
                data[i + 2] = Float16(c.2).bitPattern
                data[i + 3] = Float16(1.0).bitPattern
            }
        }
        tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 8)
        return tex
    }

    func testSmoothMeanAndRelease() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        defer { acc.release() }

        let w = 32, h = 24
        let values: [Float] = [0.10, 0.20, 0.30, 0.40, 0.50, 0.60, 0.70, 0.80]
        for v in values {
            let tex = try makeHalfTexture(device: device, width: w, height: h) { _, _ in (v, v * 0.5, v * 0.25) }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            acc.encodeAccumulate(commandBuffer: cmd, input: tex)
            cmd.commit()
            cmd.waitUntilCompleted()
        }

        XCTAssertEqual(acc.frameCount, values.count)
        XCTAssertTrue(acc.hasTextures)

        let out = try acc.readbackLinear16(look: .smooth)
        XCTAssertEqual(out.width, w)
        XCTAssertEqual(out.height, h)
        XCTAssertEqual(out.baselineExposure, 0, accuracy: 1e-4)

        let meanV: Float = values.reduce(0, +) / Float(values.count)  // 0.45
        let mid = (h / 2 * w + w / 2) * 3
        XCTAssertEqual(Float(out.pixels[mid + 0]) / 65535.0, meanV, accuracy: 0.002)
        XCTAssertEqual(Float(out.pixels[mid + 1]) / 65535.0, meanV * 0.5, accuracy: 0.002)
        XCTAssertEqual(Float(out.pixels[mid + 2]) / 65535.0, meanV * 0.25, accuracy: 0.002)

        acc.release()
        XCTAssertFalse(acc.hasTextures)
        XCTAssertEqual(acc.frameCount, 0)
    }

    func testTrailsAndHybridSeparateStaticBackgroundFromBrightMover() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        defer { acc.release() }

        let w = 48, h = 24
        // 10 frames: static dark grey background (0.10) with small +/-0.005 jitter, plus a bright 0.90 dot moving across row h/2.
        for f in 0..<10 {
            let jitter: Float = (f % 2 == 0) ? 0.005 : -0.005
            let moverX = 6 + f * 3
            let tex = try makeHalfTexture(device: device, width: w, height: h) { x, y in
                if y == h / 2 && abs(x - moverX) <= 1 {
                    return (0.90, 0.85, 0.20)
                }
                let bg = 0.10 + jitter
                return (bg, bg, bg)
            }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            acc.encodeAccumulate(commandBuffer: cmd, input: tex)
            cmd.commit()
            cmd.waitUntilCompleted()
        }

        let smooth = try acc.readbackLinear16(look: .smooth)
        let trails = try acc.readbackLinear16(look: .trails)
        let hybrid = try acc.readbackLinear16(look: .hybrid)

        // Static background pixel (top-left): hybrid should stay near the clean mean (~0.10), not the +jitter max (0.105).
        let bgIdx = (2 * w + 2) * 3
        let bgSmooth = Float(smooth.pixels[bgIdx]) / 65535.0
        let bgHybrid = Float(hybrid.pixels[bgIdx]) / 65535.0
        XCTAssertEqual(bgSmooth, 0.10, accuracy: 0.002)
        XCTAssertEqual(bgHybrid, bgSmooth, accuracy: 0.002)

        // Moving trail pixel at frame 5 (moverX = 21, y = h/2): smooth dilutes it (~0.18), trails & hybrid keep it bright (~0.90).
        let trailIdx = ((h / 2) * w + 21) * 3
        let trailSmooth = Float(smooth.pixels[trailIdx]) / 65535.0
        let trailMax = Float(trails.pixels[trailIdx]) / 65535.0
        let trailHybrid = Float(hybrid.pixels[trailIdx]) / 65535.0
        XCTAssertLessThan(trailSmooth, 0.30)
        XCTAssertEqual(trailMax, 0.90, accuracy: 0.005)
        XCTAssertGreaterThan(trailHybrid, 0.85)
    }

    func testHdrValuesPreserveHeadroomViaBaselineExposureAndLinearDng() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        defer { acc.release() }

        let w = 32, h = 32
        let tex = try makeHalfTexture(device: device, width: w, height: h) { x, _ in
            x < w / 2 ? (2.5, 1.25, 0.5) : (0.18, 0.18, 0.18)
        }
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        acc.encodeAccumulate(commandBuffer: cmd, input: tex)
        cmd.commit()
        cmd.waitUntilCompleted()

        let out = try acc.readbackLinear16(look: .smooth)
        XCTAssertEqual(out.baselineExposure, log2(Float(2.5)), accuracy: 0.02)

        if RawImage.hasDngSdk {
            let dng = try LinearDngWriter.write(
                pixels: out.pixels,
                width: out.width,
                height: out.height,
                baselineExposure: out.baselineExposure
            )
            let img = try RawImage.open(data: dng)
            defer { img.close() }
            var hdrPx = [UInt16](repeating: 0, count: 3)
            XCTAssertTrue(hdrPx.withUnsafeMutableBufferPointer { img.copyTile(x: w / 4, y: h / 2, w: 1, h: 1, out: $0.baseAddress!) })
            XCTAssertEqual(Float(Float16(bitPattern: hdrPx[0])), 2.5, accuracy: 0.03)
            XCTAssertEqual(Float(Float16(bitPattern: hdrPx[1])), 1.25, accuracy: 0.02)
            XCTAssertEqual(Float(Float16(bitPattern: hdrPx[2])), 0.5, accuracy: 0.01)
        }
    }

    func testAppleLogDecodeKernelMatchesTransferMath() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        let w = 16, h = 16
        let logMid = Float(VideoTransferMath.appleLogEncode(0.18))
        let logHigh = Float(VideoTransferMath.appleLogEncode(1.0))
        let src = try makeHalfTexture(device: device, width: w, height: h) { x, _ in
            x < w / 2 ? (logMid, logMid, logMid) : (logHigh, logHigh, logHigh)
        }
        let dst = try makeHalfTexture(device: device, width: w, height: h) { _, _ in (0, 0, 0) }
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        acc.encodeAppleLogDecode(commandBuffer: cmd, source: src, destination: dst)
        cmd.commit()
        cmd.waitUntilCompleted()

        var rgba = [UInt16](repeating: 0, count: w * h * 4)
        dst.getBytes(&rgba, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let gotMid = Float(Float16(bitPattern: rgba[(h / 2 * w + w / 4) * 4]))
        let gotHigh = Float(Float16(bitPattern: rgba[(h / 2 * w + 3 * w / 4) * 4]))
        XCTAssertEqual(gotMid, Float(VideoTransferMath.appleLogToRawUnits(Double(logMid))), accuracy: 0.003)
        XCTAssertEqual(gotHigh, Float(VideoTransferMath.appleLogToRawUnits(Double(logHigh))), accuracy: 0.005)
    }

    func testPingPongFallbackMatchesInPlaceMeanAndTrails() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator(forcePingPong: true)
        defer { acc.release() }

        let w = 24, h = 16
        let values: [Float] = [0.20, 0.40, 0.80, 0.60]
        for v in values {
            let tex = try makeHalfTexture(device: device, width: w, height: h) { _, _ in (v, v * 0.5, 0.1) }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            acc.encodeAccumulate(commandBuffer: cmd, input: tex)
            cmd.commit()
            cmd.waitUntilCompleted()
        }

        let smooth = try acc.readbackLinear16(look: .smooth)
        let trails = try acc.readbackLinear16(look: .trails)
        let mid = (h / 2 * w + w / 2) * 3
        XCTAssertEqual(Float(smooth.pixels[mid]) / 65535.0, 0.50, accuracy: 0.002)
        XCTAssertEqual(Float(trails.pixels[mid]) / 65535.0, 0.80, accuracy: 0.002)
    }
}
