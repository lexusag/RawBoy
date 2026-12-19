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

    /** Feeds 10 frames of a square moving right over a dim background, 1/8 s apart. */
    private func run(_ accumulator: LongExposureAccumulator, device: MTLDevice, queue: MTLCommandQueue) throws {
        for f in 0..<10 {
            let x0 = 4 + f * 4
            let tex = try makeHalfTexture(device: device, width: 48, height: 24) { x, y in
                (x0..<(x0 + 4)).contains(x) && (10..<14).contains(y) ? (3.0, 1.5, 0.75) : (0.1, 0.1, 0.1)
            }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            accumulator.encodeAccumulate(commandBuffer: cmd, input: tex, time: 100 + Double(f) * 0.125)
            cmd.commit()
            cmd.waitUntilCompleted()
        }
    }

    func testSharpSubjectCompositesSnapshotOverLook() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let plain = try LongExposureAccumulator()
        let acc = try LongExposureAccumulator()
        defer {
            plain.release()
            acc.release()
        }
        let snapshots = LongExposureSnapshots(duration: 1.25, slots: 5)
        snapshots.setPoint(CGPoint(x: 0.5, y: 0.5))
        acc.snapshots = snapshots
        try run(plain, device: device, queue: queue)
        try run(acc, device: device, queue: queue)

        // Slots every 1/4 s from 1/8 s are frames 1, 3, 5, 7 and 9; the recent copy is frame 0's, older.
        let taken = snapshots.snapshots()
        XCTAssertEqual(taken.count, 5)
        XCTAssertEqual(taken.map { Int(($0.seconds * 8).rounded()) }, [1, 3, 5, 7, 9])

        // Each kept frame has its own small luma and the next frame's: frame 1's square at x 8..<12 has moved on.
        XCTAssertEqual(taken[0].luma.width, 12)
        let own = LongExposureSubjectImage.luma(taken[0].luma)
        let next = LongExposureSubjectImage.luma(try XCTUnwrap(taken[0].nextLuma))
        XCTAssertGreaterThan(own[2 * 12 + 2], 0.5)
        XCTAssertEqual(next[2 * 12 + 2], 0.1, accuracy: 0.01)
        XCTAssertGreaterThan(next[2 * 12 + 3], 0.5)
        // Nothing followed the last frame.
        XCTAssertNil(taken[4].nextLuma)

        // Keeping frames must not change the plain result.
        for look in LongExposureLook.allCases {
            XCTAssertEqual(try acc.readbackLinear16(look: look).pixels, try plain.readbackLinear16(look: look).pixels)
        }

        // Frame 5's square is at x 24..<28; the mask covers it.
        var mask = [UInt8](repeating: 0, count: 48 * 24)
        for y in 10..<14 {
            for x in 24..<28 { mask[y * 48 + x] = 255 }
        }
        let moment = try XCTUnwrap(LongExposureSubjectMoment(
            snapshot: taken[2], mask: mask, width: 48, height: 24, sharpness: 1, faceVisible: false))
        let plainOut = try plain.readbackLinear16(look: .smooth)
        XCTAssertEqual(plainOut.baselineExposure, 0, accuracy: 1e-4)
        let out = try acc.readbackLinear16(look: .smooth, subject: moment)
        // The frozen person sets the peak: 3.0, where the mean alone stays below 1.
        XCTAssertEqual(out.baselineExposure, log2(3.0), accuracy: 0.01)

        let inside = (12 * 48 + 26) * 3
        XCTAssertEqual(Float(out.pixels[inside]) / 65535 * 3, 3.0, accuracy: 0.01)
        XCTAssertEqual(Float(out.pixels[inside + 1]) / 65535 * 3, 1.5, accuracy: 0.01)
        for at in [(2, 2), (8, 12), (40, 12)] {
            let i = (at.1 * 48 + at.0) * 3
            XCTAssertEqual(Float(out.pixels[i]) / 65535 * 3, Float(plainOut.pixels[i]) / 65535, accuracy: 0.001)
        }

        let preview = try acc.makePreviewImage(look: .smooth, subject: moment)
        XCTAssertEqual(Float(Float16(bitPattern: preview.pixels[inside])), 3.0, accuracy: 0.01)
        XCTAssertEqual(Float(Float16(bitPattern: preview.pixels[(2 * 48 + 2) * 3])), 0.1, accuracy: 0.002)

        acc.release()
        XCTAssertNil(acc.snapshots)
        XCTAssertTrue(snapshots.snapshots().isEmpty)
    }

    func testSnapshotsKeepOnlyKnownPointsAndARecentFrame() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        defer { acc.release() }
        // A 30 s plan stopped after 1 s: no slot is due yet, the recent frame stands in.
        let early = LongExposureSnapshots(duration: 30, slots: 5)
        early.setPoint(CGPoint(x: 0.5, y: 0.5))
        acc.snapshots = early
        try run(acc, device: device, queue: queue)
        XCTAssertEqual(early.snapshots().count, 1)

        // No subject seen, nothing kept.
        acc.release()
        let none = LongExposureSnapshots(duration: 1, slots: 5)
        acc.snapshots = none
        try run(acc, device: device, queue: queue)
        XCTAssertTrue(none.snapshots().isEmpty)
    }

    func testSubjectMemoryGate() {
        func slots(_ mb: Double, _ width: Int = 1080) -> Int? {
            LongExposureSnapshots.slots(availableMB: mb, width: width, height: 1920)
        }
        XCTAssertNil(slots(500))
        XCTAssertEqual(slots(500 + 16 * 4), 0)
        XCTAssertEqual(slots(4000), LongExposureSnapshots.maxSlots)
        // A 4:3 frame is a third larger: fewer fit.
        XCTAssertEqual(slots(500 + 80 * 4), 4)
        XCTAssertEqual(slots(500 + 80 * 4, 1440), 2)
        XCTAssertNil(LongExposureSnapshots(duration: 5, availableMB: 500 + 16 * 4))
        XCTAssertNotNil(LongExposureSnapshots(duration: 5, availableMB: 4000))
    }

    func testSubjectSoftEdgeStaysInsideThePersonAndScales() {
        // A person 40% of the frame wide, down to its bottom edge, and the same frame at twice the size.
        for scale in [1, 2] {
            let w = 300 * scale, h = 600 * scale
            let left = 90 * scale, right = 210 * scale
            var mask = [Float](repeating: 0, count: w * h)
            for y in (150 * scale)..<h {
                for x in left..<right { mask[y * w + x] = 1 }
            }
            let soft = LongExposureSubjectImage.softEdge(mask, width: w, height: h)
            let row = Array(soft[(400 * scale * w)..<(400 * scale * w + w)])
            XCTAssertEqual(row[..<left].max(), 0, "no background of the single frame outside the person")
            XCTAssertLessThan(row[left], 16)
            XCTAssertEqual(row[w / 2], 255)
            let ramp = row[left..<(w / 2)].filter { $0 > 12 && $0 < 243 }.count
            XCTAssertGreaterThanOrEqual(ramp, h / 100, "a wide edge, growing with the frame")
            XCTAssertLessThan(ramp, h / 40)
            XCTAssertEqual(soft[(h - 1) * w + w / 2], 255, "the frame's edge doesn't cut the person")
        }
        // An arm a 24th of the frame's height wide is still there.
        let w = 300, h = 600
        var arm = [Float](repeating: 0, count: w * h)
        for y in 100..<500 {
            for x in 140..<165 { arm[y * w + x] = 1 }
        }
        XCTAssertGreaterThan(LongExposureSubjectImage.softEdge(arm, width: w, height: h)[300 * w + 152], 230)
    }

    func testKeepingFramesLeavesEveryLookAsWithout() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let plain = try LongExposureAccumulator()
        let tracked = try LongExposureAccumulator()
        defer {
            plain.release()
            tracked.release()
        }
        let snapshots = LongExposureSnapshots(duration: 1.25, slots: 5)
        snapshots.setPoint(CGPoint(x: 0.5, y: 0.5))
        tracked.snapshots = snapshots
        try run(plain, device: device, queue: queue)
        try run(tracked, device: device, queue: queue)
        XCTAssertFalse(snapshots.snapshots().isEmpty)
        for look in LongExposureLook.allCases {
            XCTAssertEqual(try plain.readbackLinear16(look: look).pixels,
                           try tracked.readbackLinear16(look: look).pixels)
            XCTAssertEqual(try plain.makePreviewImage(look: look).pixels,
                           try tracked.makePreviewImage(look: look).pixels)
        }
    }

    func testSubjectPickerPrefersSharpFaces() {
        XCTAssertNil(LongExposureSubjectImage.best([]))
        XCTAssertEqual(LongExposureSubjectImage.best([(10, false), (40, false), (20, false)]), 1)
        XCTAssertEqual(LongExposureSubjectImage.best([(40, false), (25, true), (30, true)]), 2)
        // A face much blurrier than the sharpest frame doesn't win.
        XCTAssertEqual(LongExposureSubjectImage.best([(100, false), (20, true)]), 0)
    }

    func testSubjectImageOrientationFeatherAndSharpness() {
        let p = CGPoint(x: 0.2, y: 0.3)
        for orientation in 1...8 {
            let back = LongExposureSubjectImage.stored(
                LongExposureSubjectImage.upright(p, orientation: orientation), orientation: orientation)
            XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
            XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
        }
        // EXIF 6 turns the stored picture clockwise: its top left ends up top right.
        XCTAssertEqual(LongExposureSubjectImage.upright(.zero, orientation: 6), CGPoint(x: 1, y: 0))

        // A 4 x 2 upright mask with its top left set, back onto the 2 x 4 stored picture (EXIF 6): bottom left.
        var mask = [Float](repeating: 0, count: 8)
        mask[0] = 1
        let stored = LongExposureSubjectImage.restore(
            mask: mask, maskWidth: 4, maskHeight: 2, orientation: 6, width: 2, height: 4)
        XCTAssertEqual(stored, [0, 0, 0, 0, 0, 0, 1, 0])

        let step: [Float] = (0..<64).map { $0 % 8 < 4 ? 0 : 1 }
        let soft = LongExposureSubjectImage.feather(step, width: 8, height: 8, radius: 1)
        XCTAssertEqual(soft[0], 0)
        XCTAssertEqual(soft[7], 255)
        XCTAssertTrue(soft[3] > 0 && soft[3] < 128 && soft[4] > 127 && soft[4] < 255)

        let checks: [UInt8] = (0..<400).map { ($0 % 20 + $0 / 20) % 2 == 0 ? 200 : 50 }
        let ramp: [UInt8] = (0..<400).map { UInt8($0 % 20 * 10) }
        let all = [Bool](repeating: true, count: 400)
        XCTAssertGreaterThan(LongExposureSubjectImage.sharpness(grey: checks, mask: all, width: 20, height: 20),
                             LongExposureSubjectImage.sharpness(grey: ramp, mask: all, width: 20, height: 20))
    }

    func testStillMaskDropsMovingPartsButKeepsTheFace() {
        let w = 40, h = 40
        // The person fills x 8..<32. A patch at the bottom and one at the face change between the frames.
        var person = [Float](repeating: 0, count: w * h)
        var current = [Float](repeating: 0.1, count: w * h)
        var next = current
        for y in 0..<h {
            for x in 8..<32 { person[y * w + x] = 1 }
        }
        for y in 28..<34 {
            for x in 14..<20 { next[y * w + x] = 0.6 }
        }
        for y in 6..<12 {
            for x in 16..<22 { current[y * w + x] = 0.6 }
        }
        let motion = LongExposureSubjectImage.motion(
            current: current, next: next, person: person, width: w, height: h, gain: 1)
        XCTAssertEqual(motion[31 * w + 17], 1, accuracy: 1e-3)
        XCTAssertEqual(motion[20 * w + 20], 0, accuracy: 1e-3)

        let whole = person.map { UInt8($0 * 255) }
        let face = CGRect(x: 0.4, y: 0.15, width: 0.15, height: 0.15)
        let still = LongExposureSubjectImage.still(
            whole: whole, width: w, height: h, motion: motion, motionWidth: w, motionHeight: h, faces: [face])
        XCTAssertEqual(still[31 * w + 17], 0, "the moving part goes to the long exposure")
        XCTAssertEqual(still[20 * w + 20], 255, "the still torso stays")
        XCTAssertEqual(still[9 * w + 19], 255, "the face stays although it moved")
        XCTAssertEqual(still[31 * w + 2], 0, "outside the person nothing is frozen")
    }

    func testStillPartsChoiceUsesItsMaskAndFallsBackToTheWholePerson() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        defer { acc.release() }
        let snapshots = LongExposureSnapshots(duration: 1.25, slots: 5)
        snapshots.setPoint(CGPoint(x: 0.5, y: 0.5))
        acc.snapshots = snapshots
        try run(acc, device: device, queue: queue)
        let snapshot = try XCTUnwrap(snapshots.snapshots().first)
        let mask = [UInt8](repeating: 255, count: 48 * 24)
        let none = [UInt8](repeating: 0, count: 48 * 24)
        let both = try XCTUnwrap(LongExposureSubjectMoment(
            snapshot: snapshot, mask: mask, stillMask: none, width: 48, height: 24, sharpness: 1, faceVisible: false))
        XCTAssertTrue(both.keeping(stillParts: false).mask === both.mask)
        XCTAssertTrue(both.keeping(stillParts: true).mask === both.stillMask)
        let wholeOnly = try XCTUnwrap(LongExposureSubjectMoment(
            snapshot: snapshot, mask: mask, width: 48, height: 24, sharpness: 1, faceVisible: false))
        XCTAssertNil(wholeOnly.stillMask)
        XCTAssertTrue(wholeOnly.keeping(stillParts: true).mask === wholeOnly.mask)
    }

    func testVisionExposureComesFromAroundThePoint() {
        // A dim picture with a very bright band far from the point: the band must not set the exposure.
        let w = 100, h = 100
        var halves = [UInt16](repeating: Float16(0.02).bitPattern, count: w * h * 4)
        for i in 0..<(w * 10 * 4) { halves[i] = Float16(8).bitPattern }
        let gain = LongExposureSubjectImage.gain(halves: halves, width: w, height: h, around: CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(gain, 40, accuracy: 0.5)
        let picture = LongExposureSubjectImage.displayPicture(
            halves: halves, width: w, height: h, orientation: 1, gain: gain)
        XCTAssertGreaterThan(picture.pixels[(50 * w + 50) * 4], 200)
    }

    func testAlignmentFollowsAHandheldShiftAndKeepsTheStaticPartSharp() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        acc.aligns = true
        defer { acc.release() }
        let w = 320, h = 240
        func pattern(_ x: Int, _ y: Int) -> Float {
            let fx = Float(x), fy = Float(y)
            return 0.3 + 0.15 * sin(fx * 0.21) * cos(fy * 0.17) + 0.1 * sin(fx * 0.07 + fy * 0.05)
        }
        // Three frames of the same scene, the camera moved by (0,0), (7,-5) and (-9,3) pixels.
        let moves = [(0, 0), (7, -5), (-9, 3)]
        var shifts: [(Int, Int)] = []
        for (dx, dy) in moves {
            let tex = try makeHalfTexture(device: device, width: w, height: h) { x, y in
                let v = pattern(x + dx, y + dy)
                return (v, v, v)
            }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            acc.encodeAccumulate(commandBuffer: cmd, input: tex)
            cmd.commit()
            cmd.waitUntilCompleted()
            shifts.append((acc.lastAlignShift.x, acc.lastAlignShift.y))
        }
        XCTAssertEqual(shifts[1].0, -7); XCTAssertEqual(shifts[1].1, 5)
        XCTAssertEqual(shifts[2].0, 9); XCTAssertEqual(shifts[2].1, -3)
        let out = try acc.readbackLinear16(look: .smooth)
        // A row well inside the frame equals the first frame's: sharp, not blurred by the three positions.
        for x in stride(from: 100, to: 200, by: 7) {
            let got = Float(out.pixels[(h / 2 * w + x) * 3]) / 65535.0
            XCTAssertEqual(got, pattern(x, h / 2), accuracy: 0.004)
        }
    }

    func testAlignmentLeavesAStillSceneAlone() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        acc.aligns = true
        defer { acc.release() }
        for _ in 0..<3 {
            let tex = try makeHalfTexture(device: device, width: 320, height: 240) { x, y in
                let v = 0.4 + 0.1 * sin(Float(x) * 0.13) * cos(Float(y) * 0.19)
                return (v, v, v)
            }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            acc.encodeAccumulate(commandBuffer: cmd, input: tex)
            cmd.commit()
            cmd.waitUntilCompleted()
        }
        XCTAssertEqual(acc.lastAlignShift.x, 0)
        XCTAssertEqual(acc.lastAlignShift.y, 0)
    }

    /** Frames of one smooth scene seen through a similarity (shift + turn + scale), as a handheld camera would. */
    private func alignedMeanError(moves: [(dx: Float, dy: Float, turn: Float, zoom: Float)]) throws -> Float {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let acc = try LongExposureAccumulator()
        acc.aligns = true
        defer { acc.release() }
        let w = 320, h = 240
        // Smooth value noise (two octaves, 24 and 12 px cells): textured everywhere and never periodic, so the
        // whole-pixel search has one answer.
        func lattice(_ ix: Int, _ iy: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: ix &* 374761393 &+ iy &* 668265263)
            h = (h ^ (h >> 13)) &* 1274126177
            return Float(h >> 8) / Float(1 << 24)
        }
        func noise(_ fx: Float, _ fy: Float, _ cell: Float) -> Float {
            let x = fx / cell, y = fy / cell
            let ix = Int(x.rounded(.down)), iy = Int(y.rounded(.down))
            var tx = x - Float(ix), ty = y - Float(iy)
            tx = tx * tx * (3 - 2 * tx)
            ty = ty * ty * (3 - 2 * ty)
            let a = lattice(ix, iy) * (1 - tx) + lattice(ix + 1, iy) * tx
            let b = lattice(ix, iy + 1) * (1 - tx) + lattice(ix + 1, iy + 1) * tx
            return a * (1 - ty) + b * ty
        }
        func pattern(_ fx: Float, _ fy: Float) -> Float {
            0.15 + 0.3 * noise(fx, fy, 24) + 0.15 * noise(fx + 500, fy + 300, 12)
        }
        for m in moves {
            let tex = try makeHalfTexture(device: device, width: w, height: h) { x, y in
                let u = Float(x) - 160, v = Float(y) - 120
                let c = cos(m.turn), s = sin(m.turn)
                let v0 = pattern((c * u - s * v) * m.zoom + 160 + m.dx, (s * u + c * v) * m.zoom + 120 + m.dy)
                return (v0, v0, v0)
            }
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            acc.encodeAccumulate(commandBuffer: cmd, input: tex)
            cmd.commit()
            cmd.waitUntilCompleted()
        }
        let out = try acc.readbackLinear16(look: .smooth)
        var sq: Float = 0
        var n: Float = 0
        for y in stride(from: 40, to: 200, by: 3) {
            for x in stride(from: 40, to: 280, by: 3) {
                let got = Float(out.pixels[(y * w + x) * 3]) / 65535.0
                let d = got - pattern(Float(x), Float(y))
                sq += d * d
                n += 1
            }
        }
        return (sq / n).squareRoot()
    }

    func testAlignmentFollowsASubPixelShift() throws {
        let err = try alignedMeanError(moves: [(0, 0, 0, 1), (3.4, -2.6, 0, 1), (-5.7, 4.3, 0, 1)])
        XCTAssertLessThan(err, 0.004)
    }

    func testAlignmentFollowsATurnAndAZoom() throws {
        let err = try alignedMeanError(moves: [(0, 0, 0, 1), (2.3, -1.6, 0.012, 1.008), (-3.1, 2.2, -0.009, 0.994)])
        XCTAssertLessThan(err, 0.006)
    }
}
