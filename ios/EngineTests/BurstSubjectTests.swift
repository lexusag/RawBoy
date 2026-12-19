import CoreGraphics
import Foundation
import XCTest
@testable import RawBoyEngine

/** The tracking-aware parts of Camera's Bayer burst merge, on synthetic planes (no people, no native merger). */
final class BurstSubjectTests: XCTestCase {
    private let w = 128, h = 96
    private var layout: BurstSubject.Layout {
        BurstSubject.Layout(width: w, height: h, black: [64, 64, 64, 64], white: 4095, cfa: [0, 1, 1, 2],
                            neutral: [0.5, 1, 0.6])
    }

    /** A plane of fine deterministic texture, `amp` DN around 1500. */
    private func texture(amp: Double = 500) -> [UInt16] {
        (0..<(w * h)).map { i in
            var v = UInt32(truncatingIfNeeded: i) &* 2_654_435_761
            v ^= v >> 15
            let unit = Double(v % 1000) / 1000 - 0.5
            return UInt16(1500 + unit * amp * 2)
        }
    }

    private func box3(_ p: [UInt16], x0: Int = 0, x1: Int? = nil) -> [UInt16] {
        var out = p
        let x1 = x1 ?? w
        for y in 1..<(h - 1) {
            for x in max(1, x0)..<min(w - 1, x1) {
                var s = 0
                for j in -1...1 { for i in -1...1 { s += Int(p[(y + j) * w + x + i]) } }
                out[y * w + x] = UInt16(s / 9)
            }
        }
        return out
    }

    private func sharpness(_ p: [UInt16], region: CGRect? = nil) -> Double {
        p.withUnsafeBufferPointer {
            BurstSubject.sharpness($0, width: w, height: h, black: [64, 64, 64, 64], white: 4095, region: region)
        }
    }

    // MARK: Coordinates

    func testOrientationRoundTripsForAllEight() {
        let p = CGPoint(x: 0.2, y: 0.7)
        for o in 1...8 {
            let d = BurstSubject.toDisplay(p, orientation: o)
            let back = BurstSubject.toSensor(d, orientation: o)
            XCTAssertEqual(back.x, p.x, accuracy: 1e-12, "orientation \(o)")
            XCTAssertEqual(back.y, p.y, accuracy: 1e-12, "orientation \(o)")
        }
        // Rotated clockwise (6): the sensor's top left lands top right.
        let corner = BurstSubject.toDisplay(CGPoint(x: 0, y: 0), orientation: 6)
        XCTAssertEqual(corner.x, 1, accuracy: 1e-12)
        XCTAssertEqual(corner.y, 0, accuracy: 1e-12)
        XCTAssertTrue(BurstSubject.swapsAxes(6))
        XCTAssertFalse(BurstSubject.swapsAxes(3))
    }

    func testUprightToSensorFollowsTheFocusRule() {
        // CameraController.focusAt: back (y, 1 - x), selfie (y, x).
        XCTAssertEqual(BurstSubject.sensorPoint(upright: CGPoint(x: 0.3, y: 0.2), front: false), CGPoint(x: 0.2, y: 0.7))
        XCTAssertEqual(BurstSubject.sensorPoint(upright: CGPoint(x: 0.3, y: 0.2), front: true), CGPoint(x: 0.2, y: 0.3))
        let r = BurstSubject.sensorRect(upright: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), front: false)
        XCTAssertEqual(r.minX, 0.2, accuracy: 1e-12)
        XCTAssertEqual(r.minY, 0.6, accuracy: 1e-12)
        XCTAssertEqual(r.width, 0.4, accuracy: 1e-12)
        XCTAssertEqual(r.height, 0.3, accuracy: 1e-12)
    }

    // MARK: Reference choice

    func testWindowSizeFollowsFreeMemory() {
        XCTAssertEqual(BurstSubject.windowSize(width: 4032, height: 3024, availableMB: 3000), 3)
        XCTAssertEqual(BurstSubject.windowSize(width: 4032, height: 3024, availableMB: 600), 2)
        XCTAssertEqual(BurstSubject.windowSize(width: 4032, height: 3024, availableMB: 520), 1)
        XCTAssertEqual(BurstSubject.windowSize(width: 4032, height: 3024, availableMB: 100), 1)
    }

    func testPickReferenceKeepsFrameZeroUnlessClearlySharper() {
        XCTAssertEqual(BurstSubject.pickReference(scores: [1.0, 1.02, 0.9], gains: [1, 1, 1]), 0, "a tie is noise")
        XCTAssertEqual(BurstSubject.pickReference(scores: [1.0, 1.4, 1.2], gains: [1, 1, 1]), 1)
        XCTAssertEqual(BurstSubject.pickReference(scores: [1.0, 0.5, 2.0], gains: [1, 1, 1]), 2)
        XCTAssertEqual(BurstSubject.pickReference(scores: [1.0], gains: [1]), 0)
        XCTAssertEqual(BurstSubject.pickReference(scores: [], gains: []), 0)
    }

    func testPickReferenceNeverTakesAnUnderexposedFrame() {
        // The -2 EV highlight frame (a quarter of the gain) is sharper but is not a base.
        XCTAssertEqual(BurstSubject.pickReference(scores: [1.0, 5.0, 1.02], gains: [1, 0.25, 1]), 0)
        XCTAssertEqual(BurstSubject.pickReference(scores: [1.0, 5.0, 1.5], gains: [1, 0.25, 1]), 2)
    }

    func testSharpnessFallsWithBlurAndFollowsTheRegion() {
        let sharp = texture()
        let blurred = box3(sharp)
        XCTAssertGreaterThan(sharpness(sharp), sharpness(blurred) * 2)

        // Blurred only on the right half: the left-half region sees both frames alike, the right half does not.
        let rightBlurred = box3(sharp, x0: w / 2)
        let left = CGRect(x: 0.05, y: 0.1, width: 0.4, height: 0.8)
        let right = CGRect(x: 0.55, y: 0.1, width: 0.4, height: 0.8)
        XCTAssertEqual(sharpness(rightBlurred, region: left), sharpness(sharp, region: left), accuracy: 1e-6)
        XCTAssertGreaterThan(sharpness(sharp, region: right), sharpness(rightBlurred, region: right) * 2)
    }

    func testWindowChoosesTheFrameSharpestOnTheSubject() {
        let sharp = texture()
        let seed = BurstSubject.Seed(centre: CGPoint(x: 0.5, y: 0.5), size: CGSize(width: 0.4, height: 0.4))
        // Frame 0 and 2 blurred where the subject is (upright centre = sensor centre), frame 1 sharp.
        let window = BurstReferenceWindow(capacity: 3, layout: layout, front: false)
        window.add(pixels: box3(sharp), gain: 1, seed: seed)
        window.add(pixels: sharp, gain: 1, seed: seed)
        window.add(pixels: box3(box3(sharp)), gain: 1, seed: nil)
        XCTAssertTrue(window.isFull)
        let resolved = window.resolve()
        XCTAssertEqual(resolved.chosen, 1)
        XCTAssertEqual(resolved.frames.count, 3)
        XCTAssertEqual(resolved.frames[0].pixels, sharp, "the chosen frame goes to the merger first")
        XCTAssertEqual(resolved.frames[1].pixels, box3(sharp), "the others keep capture order")
        XCTAssertEqual(window.count, 0, "resolving empties the window")
    }

    func testWindowKeepsFrameZeroWhenAllAreAlike() {
        let sharp = texture()
        let window = BurstReferenceWindow(capacity: 2, layout: layout, front: false)
        window.add(pixels: sharp, gain: 1, seed: nil)
        window.add(pixels: sharp, gain: 1, seed: nil)
        XCTAssertEqual(window.resolve().chosen, 0)
    }

    // MARK: Subject blend

    private func block(_ mask: inout [Float], x0: Int, x1: Int, y0: Int, y1: Int) {
        for y in y0..<y1 { for x in x0..<x1 { mask[y * w + x] = 1 } }
    }

    func testProtectRestoresMoversInsideTheMaskOnly() {
        let reference = texture(amp: 200)
        // The merge differs from the reference by a few DN of noise everywhere, and by a ghost in two places: one
        // inside the mask, one outside it.
        var merged = reference.enumerated().map { i, v in UInt16(Int(v) + (i % 5) - 2) }
        func ghost(x0: Int, x1: Int, y0: Int, y1: Int) {
            for y in y0..<y1 { for x in x0..<x1 { merged[y * w + x] = merged[y * w + x] &+ 600 } }
        }
        ghost(x0: 40, x1: 60, y0: 30, y1: 50)
        ghost(x0: 100, x1: 120, y0: 10, y1: 30)
        var maskValues = [Float](repeating: 0, count: w * h)
        block(&maskValues, x0: 30, x1: 70, y0: 20, y1: 60)
        let mask = BurstSubject.Mask(width: w, height: h, values: maskValues)

        let result = merged.withUnsafeBufferPointer { m in
            reference.withUnsafeBufferPointer { r in
                BurstSubject.protect(merged: m.baseAddress!, reference: r, layout: layout, noiseScale: 4e-4,
                                     noiseOffset: 1e-6, mask: mask)
            }
        }
        XCTAssertGreaterThan(result.blended, 0)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if (40..<60).contains(x) && (30..<50).contains(y) {
                    XCTAssertEqual(result.pixels[i], reference[i], "mover inside the mask takes the reference at \(x),\(y)")
                } else {
                    XCTAssertEqual(result.pixels[i], merged[i], "untouched at \(x),\(y)")
                }
            }
        }
    }

    func testProtectLeavesAStillSubjectsMergedNoise() {
        // Inside the mask but nothing moved: the few-DN merge noise stays, so the subject keeps the merge's denoising.
        let reference = texture(amp: 200)
        let merged = reference.enumerated().map { i, v in UInt16(Int(v) + (i % 7) - 3) }
        let mask = BurstSubject.Mask(width: w, height: h, values: [Float](repeating: 1, count: w * h))
        let result = merged.withUnsafeBufferPointer { m in
            reference.withUnsafeBufferPointer { r in
                BurstSubject.protect(merged: m.baseAddress!, reference: r, layout: layout, noiseScale: 4e-4,
                                     noiseOffset: 1e-6, mask: mask)
            }
        }
        XCTAssertEqual(result.pixels, merged)
        XCTAssertEqual(result.blended, 0, accuracy: 1e-12)
    }

    func testProtectWithAnEmptyMaskIsANoOp() {
        let reference = texture()
        var merged = reference
        for i in stride(from: 0, to: merged.count, by: 3) { merged[i] = merged[i] &+ 900 }
        let mask = BurstSubject.Mask(width: 4, height: 4, values: [Float](repeating: 0, count: 16))
        let result = merged.withUnsafeBufferPointer { m in
            reference.withUnsafeBufferPointer { r in
                BurstSubject.protect(merged: m.baseAddress!, reference: r, layout: layout, noiseScale: 4e-4,
                                     noiseOffset: 1e-6, mask: mask)
            }
        }
        XCTAssertEqual(result.pixels, merged, "byte for byte")
        XCTAssertEqual(result.blended, 0)
    }

    func testProtectSoftEdgeBlendsPartway() {
        let reference = [UInt16](repeating: 1000, count: w * h)
        let merged = [UInt16](repeating: 1800, count: w * h)
        let mask = BurstSubject.Mask(width: w, height: h, values: [Float](repeating: 0.5, count: w * h))
        let result = merged.withUnsafeBufferPointer { m in
            reference.withUnsafeBufferPointer { r in
                BurstSubject.protect(merged: m.baseAddress!, reference: r, layout: layout, noiseScale: 4e-4,
                                     noiseOffset: 1e-6, mask: mask)
            }
        }
        XCTAssertEqual(Int(result.pixels[0]), 1400)
    }

    func testProtectMapsTheReferenceIntoHighlightExtendedLevels() {
        // Black 64, white 1023, 2 EV of headroom packed over a 256 pedestal, as `BurstMerger::finish` writes it.
        let output = BurstSubject.Output(black: [256, 256, 256, 256], white: 65535, extraBaselineEv: 2)
        let scale = (Float(65535) - 256) / ((layout.white - layout.black[0]) * 4)
        func map(_ v: UInt16) -> UInt16 { UInt16((256 + (Float(v) - layout.black[0]) * scale).rounded()) }
        var reference = [UInt16](repeating: 300, count: w * h)
        var merged = reference.map(map)
        // Block (0, 0): a mover. Block (2, 0): the reference clipped, the merge recovered more light there.
        for i in [0, 1, w, w + 1] {
            merged[i] = map(800)
            reference[i + 2] = UInt16(layout.white)
            merged[i + 2] = 40000
        }
        let mask = BurstSubject.Mask(width: w, height: h, values: [Float](repeating: 1, count: w * h))
        let result = merged.withUnsafeBufferPointer { m in
            reference.withUnsafeBufferPointer { r in
                BurstSubject.protect(merged: m.baseAddress!, reference: r, layout: layout, noiseScale: 4e-4,
                                     noiseOffset: 1e-6, mask: mask, output: output)
            }
        }
        var expected = merged
        for i in [0, 1, w, w + 1] { expected[i] = map(300) }
        XCTAssertEqual(result.pixels, expected)
        XCTAssertEqual(result.blended, 1 / Double(w / 2 * (h / 2)), accuracy: 1e-9)
    }

    func testEffectiveFramesFollowsTheBlendedShare() {
        XCTAssertEqual(BurstSubject.effectiveFrames(8, blended: 0), 8, accuracy: 1e-5)
        XCTAssertEqual(BurstSubject.effectiveFrames(8, blended: 1), 1, accuracy: 1e-5)
        XCTAssertEqual(BurstSubject.effectiveFrames(4, blended: 0.5), 1.6, accuracy: 1e-5)
    }

    // MARK: Mask shapes

    func testSensorMaskTurnsBackWithTheOrientation() {
        // A 4 x 2 display picture (orientation 6 = the sensor turned a quarter) with only its top-right pixel set.
        var display = [Float](repeating: 0, count: 8)
        display[3] = 1
        let mask = BurstSubject.sensorMask(display: display, width: 4, height: 2, orientation: 6)
        // Orientation 6 sends the sensor's top left to the display's top right, so the sensor is 2 x 4 with it at (0, 0).
        XCTAssertEqual(mask.width, 2)
        XCTAssertEqual(mask.height, 4)
        XCTAssertEqual(mask.values[0], 1)
        XCTAssertEqual(mask.values.reduce(0, +), 1)
    }

    func testEllipseMaskIsSoftAndCentred() {
        let m = BurstSubject.ellipseMask(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), width: 64, height: 48)
        XCTAssertEqual(m.sample(0.5, 0.5), 1, accuracy: 1e-6)
        XCTAssertEqual(m.sample(0.05, 0.05), 0, accuracy: 1e-6)
        let edge = m.sample(0.5 + 0.22, 0.5)
        XCTAssertGreaterThan(edge, 0)
        XCTAssertLessThan(edge, 1)
    }

    func testDilateAndFeatherGrowAndSoftenAMask() {
        var v = [Float](repeating: 0, count: 20 * 20)
        v[10 * 20 + 10] = 1
        let mask = BurstSubject.Mask(width: 20, height: 20, values: v)
        XCTAssertEqual(mask.dilated(radius: 2).values.reduce(0, +), 25, accuracy: 1e-6)
        let soft = mask.dilated(radius: 2).feathered(radius: 1)
        // The grown 5 x 5 block spans x 8...12: its rim is softened, a step outside it is lit a little, the middle stays 1.
        XCTAssertGreaterThan(soft.values[10 * 20 + 13], 0)
        XCTAssertLessThan(soft.values[10 * 20 + 12], 1)
        XCTAssertEqual(soft.values[10 * 20 + 10], 1, accuracy: 1e-6)
        XCTAssertEqual(mask.dilated(radius: 0).values, mask.values)
    }

    // MARK: Preview

    func testPreviewIsUprightAndBrightened() throws {
        // A plane that is bright in its left half: orientation 6 (clockwise) puts that half at the top of the picture.
        var plane = [UInt16](repeating: 100, count: w * h)
        for y in 0..<h { for x in 0..<(w / 2) { plane[y * w + x] = 600 } }
        let preview = try XCTUnwrap(plane.withUnsafeBufferPointer {
            BurstSubject.preview($0, layout: layout, orientation: 6, maxDimension: 48)
        })
        XCTAssertEqual(preview.width, 36)
        XCTAssertEqual(preview.height, 48)
        XCTAssertEqual(preview.rgba.count, 36 * 48 * 4)
        func luma(_ x: Int, _ y: Int) -> Int { Int(preview.rgba[(y * preview.width + x) * 4 + 1]) }
        XCTAssertGreaterThan(luma(18, 5), luma(18, 42))
    }

    func testCombinedScoreFavoursTheSteadierFrame() {
        XCTAssertGreaterThan(BurstSubject.combinedScore(sharpness: 1, blurPx: 0.5),
                             BurstSubject.combinedScore(sharpness: 1, blurPx: 6))
        XCTAssertEqual(BurstSubject.combinedScore(sharpness: 2, blurPx: nil), 2)
    }
}
