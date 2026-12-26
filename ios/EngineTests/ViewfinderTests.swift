import CoreMedia
import CoreVideo
import ImageIO
import MetalKit
import XCTest
@testable import RawBoyEngine

/**
 * The viewfinder's GPU side without a camera: a JPEG export stands in for a camera frame (BGRA, sRGB), goes through
 * pass 1 (linearise), the small copies and the 512 px readback, which must undo the sRGB curve: its mean luminance
 * ≈ scale × the JPEG's linear luminance. Also verifies the camera-driven 10-bit x420 Apple Log video pipeline end to end.
 */
final class ViewfinderTests: XCTestCase {
    func testLinearizeAndReadback() throws {
        let jpeg = RenderTests.outDir.appendingPathComponent("IMG_0805-ios-small.jpg")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: jpeg.path), "run ExportTests first")
        let src = CGImageSourceCreateWithURL(jpeg as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let w = image.width
        let h = image.height
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                            &buffer)
        let pb = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The JPEG's own mean linear luminance (sRGB primaries), from the same pixels.
        let bytes = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        func lin(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var expected = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let p = bytes + y * stride + x * 4  // B, G, R, A
                expected += 0.2126 * lin(p[2]) + 0.7152 * lin(p[1]) + 0.0722 * lin(p[0])
            }
        }
        expected /= Double(w * h)
        CVPixelBufferUnlockBaseAddress(pb, [])

        let scale: Float = 0.35
        let renderer = ViewfinderRenderer()
        renderer.frame = ViewfinderRenderer.Frame(fullWidth: 4032, fullHeight: 3024, scale: scale)
        let got = expectation(description: "base")
        var base: PreviewImage?
        var baseTime = CMTime.invalid
        renderer.onBase = { b, t, _ in
            base = b
            baseTime = t
            got.fulfill()
        }
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        renderer.attach(view)
        view.isPaused = true
        // The copy comes back with its frame's presentation time: the camera's per-frame ISO and time are looked up by it.
        let frameTime = CMTime(value: 123_456, timescale: 1_000_000)
        renderer.enqueue(pb, time: frameTime)
        renderer.draw(in: view)
        wait(for: [got], timeout: 10)

        XCTAssertEqual(CMTimeCompare(baseTime, frameTime), 0)
        let b = try XCTUnwrap(base)
        XCTAssertEqual(max(b.width, b.height), 512)
        var mean = 0.0
        for i in 0..<(b.width * b.height) {
            let r = Double(Float(Float16(bitPattern: b.pixels[i * 3])))
            let g = Double(Float(Float16(bitPattern: b.pixels[i * 3 + 1])))
            let bl = Double(Float(Float16(bitPattern: b.pixels[i * 3 + 2])))
            mean += 0.2627 * r + 0.6780 * g + 0.0593 * bl  // Rec.2020 luminance: the same light as above
        }
        mean /= Double(b.width * b.height)
        print("viewfinder base \(b.width)x\(b.height): mean luminance \(mean), expected \(expected * Double(scale))")
        XCTAssertEqual(mean, expected * Double(scale), accuracy: expected * Double(scale) * 0.02)
    }

    /** DOUBLE mode's held first shot is blended into pass 1 as the merge lays the raws: Mix, Lighten, Screen, Darken. */
    func testHeldFrameBlendsAsTheMerge() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                            &buffer)
        let pb = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        memset(CVPixelBufferGetBaseAddress(pb)!, 80, CVPixelBufferGetBytesPerRow(pb) * 48)
        CVPixelBufferUnlockBaseAddress(pb, [])

        let renderer = ViewfinderRenderer()
        renderer.baseInterval = 0
        renderer.frame = ViewfinderRenderer.Frame(fullWidth: 4032, fullHeight: 3024, scale: 1)
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        renderer.attach(view)
        view.isPaused = true
        /** The next base copy's mean green and whether it says it is blended. */
        func base() -> (Float, Bool) {
            let got = expectation(description: "base")
            var result: (Float, Bool) = (0, false)
            renderer.onBase = { b, _, blended in
                var sum: Float = 0
                for i in 0..<(b.width * b.height) { sum += Float(Float16(bitPattern: b.pixels[i * 3 + 1])) }
                result = (sum / Float(b.width * b.height), blended)
                got.fulfill()
            }
            renderer.enqueue(pb, time: .invalid)
            renderer.draw(in: view)
            wait(for: [got], timeout: 10)
            renderer.onBase = nil
            return result
        }
        let (live, liveBlended) = base()
        XCTAssertFalse(liveBlended)
        XCTAssertGreaterThan(live, 0)
        let held = live * 3
        let image = PreviewImage(width: 8, height: 6, pixels: [UInt16](repeating: Float16(held).bitPattern, count: 8 * 6 * 3),
                                 fullWidth: 4032, fullHeight: 3024)
        let identity: [Float] = [0, 0, 1, 0, 0, 1]
        for blend in HeldBlend.allCases {
            renderer.heldFrame = .init(image: image, imageId: 1, blend: blend, uvMap: identity)
            let (value, isBlended) = base()
            XCTAssertTrue(isBlended, "blend \(blend)")
            let expected = blend.apply(live, held)
            XCTAssertEqual(value, expected, accuracy: max(held, expected) * 0.015, "blend \(blend)")
        }
        // Held frame pushed half off the live picture (the phone turned between the shots): that half stays live.
        renderer.heldFrame = .init(image: image, imageId: 1, blend: .lighten, uvMap: [0.5, 0, 1, 0, 0, 1])
        XCTAssertEqual(base().0, (live + held) / 2, accuracy: held * 0.03)
        renderer.heldFrame = nil
        let (after, afterBlended) = base()
        XCTAssertFalse(afterBlended)
        XCTAssertEqual(after, live, accuracy: live * 0.01)
    }

    func testPausedSkipsRenderAndPausesView() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                            &buffer)
        let pb = try XCTUnwrap(buffer)

        let renderer = ViewfinderRenderer()
        renderer.frame = ViewfinderRenderer.Frame(fullWidth: 4032, fullHeight: 3024, scale: 1)
        var baseCalls = 0
        renderer.onBase = { _, _, _ in baseCalls += 1 }

        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        renderer.attach(view)
        XCTAssertFalse(view.isPaused)

        renderer.paused = true
        XCTAssertTrue(view.isPaused)
        XCTAssertTrue(renderer.isRenderingPaused)

        renderer.enqueue(pb)
        renderer.draw(in: view)
        XCTAssertEqual(baseCalls, 0)

        // While recording video, pausing screen render still keeps the view unpaused for video encoding.
        let sink = VideoSink(width: 64, height: 64)
        renderer.videoSink = sink
        XCTAssertFalse(view.isPaused)
        XCTAssertFalse(renderer.isRenderingPaused)

        // Ending video while still paused pauses the view again.
        renderer.videoSink = nil
        XCTAssertTrue(view.isPaused)
        XCTAssertTrue(renderer.isRenderingPaused)

        renderer.paused = false
        XCTAssertFalse(view.isPaused)
        XCTAssertFalse(renderer.isRenderingPaused)
    }

    /**
     * End-to-end GPU verification of the camera-driven 10-bit video pipeline: feeds a synthetic 10-bit `x420` Apple Log
     * 18% middle-grey frame into `ViewfinderRenderer(videoPipeline: true)` without calling `MTKView.draw`, and checks
     * both the linear Rec.2020 readback (~0.1108 = 0.18 * 2^-0.7) and the delivered 10-bit `x420` `VideoSink` frame.
     */
    func testVideoPipelineAppleLogYuv10EndToEnd() throws {
        let w = 64
        let h = 64
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil, w, h, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let pb = try XCTUnwrap(buffer)

        // Fill with exact Apple Log 18% grey (p ≈ 0.488272 -> 10-bit video-range Y = 64 + 876 * p ≈ 492, Cb=Cr=512).
        let greyLog = VideoTransferMath.appleLogEncode(0.18)
        let yCode = UInt16((64.0 + 876.0 * greyLog).rounded()) << 6
        let cCode = UInt16(512) << 6
        CVPixelBufferLockBaseAddress(pb, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            for row in 0..<CVPixelBufferGetHeightOfPlane(pb, 0) {
                let p = yBase.advanced(by: row * yStride).assumingMemoryBound(to: UInt16.self)
                for col in 0..<CVPixelBufferGetWidthOfPlane(pb, 0) { p[col] = yCode }
            }
        }
        if let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            let cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
            for row in 0..<CVPixelBufferGetHeightOfPlane(pb, 1) {
                let p = cBase.advanced(by: row * cStride).assumingMemoryBound(to: UInt16.self)
                for col in 0..<(CVPixelBufferGetWidthOfPlane(pb, 1) * 2) { p[col] = cCode }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        let renderer = ViewfinderRenderer()
        renderer.frame = ViewfinderRenderer.Frame(
            fullWidth: w, fullHeight: h,
            scale: Float(VideoTransferMath.rawUnitScale),
            rotation: 0, mirror: false, toneCurve: false, saturation: 1, displayP3: false,
            transfer: .appleLog, videoPipeline: true)
        let defaults = DevelopParams()
        let lens = LensTransform(info: LensInfo.none(width: w, height: h), params: defaults)
        renderer.params = ShaderParams.from(defaults, asShot: defaults, lut: nil, lens: lens, base: nil,
                                            bloomSources: nil, skinMask: nil)

        let gotBase = expectation(description: "appleLog base")
        let gotVideo = expectation(description: "x420 video")
        var base: PreviewImage?
        var baseTime = CMTime.invalid
        var outTime = CMTime.invalid
        var outFormat: OSType = 0

        renderer.onBase = { b, t, _ in
            base = b
            baseTime = t
            gotBase.fulfill()
        }
        let sink = VideoSink(width: w, height: h, turns: 0, tenBit: true)
        sink.onFrame = { outBuf, t in
            outTime = t
            outFormat = CVPixelBufferGetPixelFormatType(outBuf)
            gotVideo.fulfill()
        }
        renderer.videoSink = sink

        // Enqueue directly (no MTKView.draw call!) to prove video recording is decoupled from MTKView.
        let pts = CMTime(value: 1, timescale: 24)
        renderer.enqueue(pb, time: pts)
        wait(for: [gotBase, gotVideo], timeout: 10)

        let b = try XCTUnwrap(base)
        let mid = (b.width * b.height / 2) * 3
        let r = Double(Float(Float16(bitPattern: b.pixels[mid])))
        let g = Double(Float(Float16(bitPattern: b.pixels[mid + 1])))
        let bl = Double(Float(Float16(bitPattern: b.pixels[mid + 2])))
        let expectedRaw = 0.18 * VideoTransferMath.rawUnitScale  // ~0.1108
        XCTAssertEqual(r, expectedRaw, accuracy: 0.005)
        XCTAssertEqual(g, expectedRaw, accuracy: 0.005)
        XCTAssertEqual(bl, expectedRaw, accuracy: 0.005)
        XCTAssertEqual(outTime, pts)
        XCTAssertEqual(baseTime, pts)  // the copy carries its frame's time (per-frame ISO and shutter lookup)
        XCTAssertEqual(outFormat, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        XCTAssertEqual(sink.framesSent, 1)
        XCTAssertEqual(sink.framesDropped, 0)
    }

    /**
     * Video with a film look, through the renderer's own passes: the first frames come from the whole shader, later ones from
     * the smaller version made meanwhile (LivePipelines), with the halation gathered once per frame. The file must not show
     * the change.
     */
    func testVideoLooksTheSameOnceTheSmallerShaderIsThere() throws {
        let (w, h) = (320, 240)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                            &buffer)
        let pb = try XCTUnwrap(buffer)
        /** Rows of a plane of a 10-bit frame, as 16-bit samples. */
        func plane(_ b: CVPixelBuffer, _ index: Int) -> (base: UnsafeMutablePointer<UInt16>, stride: Int) {
            (CVPixelBufferGetBaseAddressOfPlane(b, index)!.assumingMemoryBound(to: UInt16.self), CVPixelBufferGetBytesPerRowOfPlane(b, index) / 2)
        }
        // A ramp with a bright light in it, grey.
        CVPixelBufferLockBaseAddress(pb, [])
        let (luma, lumaStride) = plane(pb, 0)
        for y in 0..<h {
            for x in 0..<w {
                let isLight = abs(x - 200) < 4 && abs(y - 80) < 4
                let code: Double = isLight ? 1 : 0.2 + 0.4 * Double(x) / Double(w)
                luma[y * lumaStride + x] = UInt16((64 + 876 * code).rounded()) << 6
            }
        }
        let (chroma, chromaStride) = plane(pb, 1)
        for y in 0..<(h / 2) { for x in 0..<w { chroma[y * chromaStride + x] = 512 << 6 } }
        CVPixelBufferUnlockBaseAddress(pb, [])

        let renderer = ViewfinderRenderer()
        renderer.frame = ViewfinderRenderer.Frame(fullWidth: w, fullHeight: h, scale: Float(VideoTransferMath.rawUnitScale),
                                                  transfer: .appleLog, videoPipeline: true)
        let film = try FilmStocks.load(FilmStocks.all().max { $0.formation.halation[0] < $1.formation.halation[0] }!)
        var develop = DevelopParams()
        develop.film = film.stock.id
        develop.filmGrain = 0  // it moves with every frame of a recording
        let lens = LensTransform(info: LensInfo.none(width: w, height: h), params: develop)
        let p = ShaderParams.from(develop, asShot: DevelopParams(), lut: nil, lens: lens, base: nil, bloomSources: nil,
                                  skinMask: nil, film: film)
        XCTAssertTrue(HalationPrepass.applies(p))
        renderer.params = p

        let sink = VideoSink(width: w, height: h, turns: 0, tenBit: true)
        var frames = 0
        /** The luma codes (0...1023) of the next recorded frame. */
        func record() -> [Int] {
            let got = expectation(description: "frame \(frames)")
            var out: [Int] = []
            sink.onFrame = { b, _ in
                CVPixelBufferLockBaseAddress(b, .readOnly)
                let (base, stride) = plane(b, 0)
                for y in 0..<h { for x in 0..<w { out.append(Int(base[y * stride + x] >> 6)) } }
                CVPixelBufferUnlockBaseAddress(b, .readOnly)
                got.fulfill()
            }
            frames += 1
            renderer.enqueue(pb, time: CMTime(value: CMTimeValue(frames), timescale: 24))
            wait(for: [got], timeout: 20)
            return out
        }
        renderer.videoSink = sink
        let first = record()
        let end = Date().addingTimeInterval(60)
        while !renderer.videoPipelines.isReady(for: p) && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(renderer.videoPipelines.isReady(for: p))
        let later = record()
        XCTAssertEqual(first.count, w * h)
        XCTAssertGreaterThan((first.max() ?? 0) - (first.min() ?? 0), 200, "there is a picture")
        let worst = zip(first, later).map { abs($0 - $1) }.max() ?? .max
        XCTAssertLessThanOrEqual(worst, 2, "10-bit codes")
    }
}
