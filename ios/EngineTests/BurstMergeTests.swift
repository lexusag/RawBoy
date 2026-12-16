import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * Verifies the iOS/macOS `BurstMerger` and `LongExposureStacker` Swift wrappers over `RawBoyNative` (backlog T2.1):
 * - Static noisy 8-frame Bayer burst achieves ~sqrt(N) noise reduction while preserving mean signal,
 * - Highlight-extend mode recovers clipped reference highlights from `-2 EV` frames and reports `outputLevels`,
 * - `LongExposureStacker` average and lighten modes match exact expected arithmetic.
 */
final class BurstMergeTests: XCTestCase {
    /** Deterministic PRNG (xorshift64*) for reproducible synthetic sensor noise. */
    private struct Rng {
        var state: UInt64
        mutating func nextDouble() -> Double {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let v = state &* 0x2545F4914F6CDD1D
            return Double(v >> 11) * (1.0 / Double(1 << 53))
        }
        mutating func nextGaussian() -> Double {
            let u1 = max(nextDouble(), 1e-12)
            let u2 = nextDouble()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
        }
    }

    func testStaticBurstLowersNoiseBySqrtN() throws {
        let w = 160
        let h = 120
        let black: [Float] = [64, 64, 64, 64]
        let white: Float = 1023
        let truth: Double = 320
        let sigma: Double = 10.0

        let merger = try XCTUnwrap(BurstMerger(width: w, height: h, black: black, white: white))
        var rng = Rng(state: 0xC0FFEE123456789)
        var refFrame = [UInt16](repeating: 0, count: w * h)

        for i in 0..<8 {
            var frame = [UInt16](repeating: 0, count: w * h)
            for p in 0..<(w * h) {
                let v = (truth + rng.nextGaussian() * sigma).rounded()
                frame[p] = UInt16(min(max(v, 0), Double(white)))
            }
            if i == 0 { refFrame = frame }
            let idx = merger.addFrame(samples: frame, gain: 1.0)
            XCTAssertEqual(idx, i)
        }

        let merged = try XCTUnwrap(merger.finish())
        XCTAssertEqual(merged.count, w * h)
        XCTAssertEqual(merger.frames, 8)
        XCTAssertEqual(merger.frameWeights().count, 7)
        for weight in merger.frameWeights() {
            XCTAssertGreaterThan(weight, 0.5, "static frame should contribute with high weight")
        }

        // Measure interior RMSE (skipping outer 16 px border).
        var refErrSq = 0.0
        var mergedErrSq = 0.0
        var mergedSum = 0.0
        var count = 0
        for y in 16..<(h - 16) {
            for x in 16..<(w - 16) {
                let p = y * w + x
                let re = Double(refFrame[p]) - truth
                let me = Double(merged[p]) - truth
                refErrSq += re * re
                mergedErrSq += me * me
                mergedSum += Double(merged[p])
                count += 1
            }
        }
        let refRmse = sqrt(refErrSq / Double(count))
        let mergedRmse = sqrt(mergedErrSq / Double(count))
        let reduction = refRmse / mergedRmse
        XCTAssertGreaterThan(reduction, 2.0, "8-frame static burst should cut noise by >2x (near sqrt(8))")
        XCTAssertEqual(mergedSum / Double(count), truth, accuracy: 1.0, "mean level must be preserved")

        let levels = merger.outputLevels()
        XCTAssertEqual(levels.white, white, accuracy: 0.5)
        XCTAssertEqual(levels.extraBaselineEv, 0, accuracy: 1e-4)
    }

    func testHighlightExtendRecoversClippedHighlightsAndReportsOutputLevels() throws {
        let w = 160
        let h = 120
        let black: [Float] = [64, 64, 64, 64]
        let white: Float = 1023
        let range = Double(white - black[0])

        let merger = try XCTUnwrap(
            BurstMerger(width: w, height: h, black: black, white: white, levelsKnown: true, extendHighlights: true)
        )
        merger.setColor(cfa: [0, 1, 1, 2], neutral: [1.0, 1.0, 1.0])

        // Left half: midtone (0.20 * range). Right half: bright cloud (2.5 * range, clips in 0 EV frames).
        var rng = Rng(state: 0xBEEF987654321)
        func makeFrame(relExposure: Double) -> [UInt16] {
            var frame = [UInt16](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let scene = x < w / 2 ? 0.20 : 2.50
                    let dn = Double(black[0]) + scene * relExposure * range + rng.nextGaussian() * 3.0
                    frame[y * w + x] = UInt16(min(max(dn.rounded(), 0), Double(white)))
                }
            }
            return frame
        }

        // 4 normal 0 EV frames + 2 darker -2 EV frames (exposure 0.25x).
        for _ in 0..<4 {
            merger.addFrame(samples: makeFrame(relExposure: 1.0), gain: 1.0)
        }
        for _ in 0..<2 {
            merger.addFrame(samples: makeFrame(relExposure: 0.25), gain: 0.25)
        }

        let merged = try XCTUnwrap(merger.finish())
        let levels = merger.outputLevels()
        XCTAssertGreaterThan(levels.extraBaselineEv, 1.8, "highlight bracket should extend headroom ~+2 EV")
        XCTAssertEqual(levels.white, 65535, accuracy: 1.0)

        let outRange = Double(levels.white - levels.black[0])
        let headroom = exp2(Double(levels.extraBaselineEv))

        // Check midtone (left) and recovered highlight (right) in normalized 0 EV scene units.
        var midSum = 0.0
        var midCount = 0
        var hlSum = 0.0
        var hlCount = 0
        for y in 24..<(h - 24) {
            for x in 24..<(w / 2 - 24) {
                midSum += (Double(merged[y * w + x]) - Double(levels.black[0])) / outRange * headroom
                midCount += 1
            }
            for x in (w / 2 + 24)..<(w - 24) {
                hlSum += (Double(merged[y * w + x]) - Double(levels.black[0])) / outRange * headroom
                hlCount += 1
            }
        }
        XCTAssertEqual(midSum / Double(midCount), 0.20, accuracy: 0.02, "midtones stay at 0.20")
        XCTAssertEqual(hlSum / Double(hlCount), 2.50, accuracy: 0.15, "clipped highlight recovered to ~2.50")
    }

    func testLongExposureAverageAndLighten() throws {
        let w = 32
        let h = 24
        let n = w * h

        // Average mode: mean of [100, 200, 300, 400] == 250.
        let avg = try XCTUnwrap(LongExposureStacker(width: w, height: h, lighten: false))
        for val: UInt16 in [100, 200, 300, 400] {
            XCTAssertGreaterThan(avg.addFrame(samples: [UInt16](repeating: val, count: n)), 0)
        }
        XCTAssertEqual(avg.frames, 4)
        let avgOut = try XCTUnwrap(avg.finish())
        XCTAssertEqual(avgOut.count, n)
        XCTAssertEqual(avgOut[0], 250)
        XCTAssertEqual(avgOut[n - 1], 250)

        // Lighten mode: per-pixel maximum across frames.
        let lighten = try XCTUnwrap(LongExposureStacker(width: w, height: h, lighten: true))
        var f1 = [UInt16](repeating: 100, count: n)
        f1[5] = 900
        var f2 = [UInt16](repeating: 150, count: n)
        f2[10] = 1200
        lighten.addFrame(samples: f1)
        lighten.addFrame(samples: f2)
        let lightOut = try XCTUnwrap(lighten.finish())
        XCTAssertEqual(lightOut[0], 150)
        XCTAssertEqual(lightOut[5], 900)
        XCTAssertEqual(lightOut[10], 1200)
    }

    func testLongExposureSigmaClipTripleAndHighlights() throws {
        let w = 32
        let h = 24
        let n = w * h
        let black: [Float] = [64, 64, 64, 64]
        let white: Float = 1023

        // SigmaClip: 20 frames, mover occupies frames 0..3 (first 20%) on pixel 10; majority static 300 wins.
        let sc = try XCTUnwrap(LongExposureStacker(
            width: w, height: h, mode: .sigmaClip,
            black: black, white: white, noiseScale: 0, noiseOffset: 1e-4
        ))
        for f in 0..<20 {
            var frame = [UInt16](repeating: 300, count: n)
            if f < 4 { frame[10] = 850 }
            XCTAssertEqual(sc.addFrame(samples: frame), f + 1)
        }
        let scOut = try XCTUnwrap(sc.finish())
        XCTAssertEqual(scOut[10], 300)
        XCTAssertEqual(scOut[0], 300)

        // Triple: mean, max, and diff (= max - mean).
        let tri = try XCTUnwrap(LongExposureStacker(width: w, height: h, mode: .triple))
        for f in 0..<10 {
            var frame = [UInt16](repeating: 100, count: n)
            if f == 3 { frame[7] = 900 }
            tri.addFrame(samples: frame)
        }
        let mean = try XCTUnwrap(tri.finish())
        let mx = try XCTUnwrap(tri.finishMax())
        let diff = try XCTUnwrap(tri.finishDiff())
        XCTAssertEqual(mean[7], 180)
        XCTAssertEqual(mx[7], 900)
        XCTAssertEqual(diff[7], 720)
        XCTAssertEqual(diff[0], 0)

        // Static highlight protection: clipped 0 EV + -2 EV tail extends outputLevels to +2 EV.
        let hl = try XCTUnwrap(LongExposureStacker(
            width: w, height: h, mode: .average,
            black: black, white: white, extendHighlights: true
        ))
        let baseFrame = [UInt16](repeating: 1023, count: n)
        hl.addFrame(samples: baseFrame)
        hl.addFrame(samples: baseFrame)
        // -2 EV reading of 2.5x clip = 64 + 0.625 * 959 = 663.
        let darkFrame = [UInt16](repeating: 663, count: n)
        XCTAssertEqual(hl.addHighlightFrame(samples: darkFrame, relGain: 4.0), 1)
        XCTAssertEqual(hl.highlightFrames, 1)
        _ = try XCTUnwrap(hl.finish())
        let levels = hl.outputLevels()
        XCTAssertEqual(levels.white, 65535, accuracy: 0.5)
        XCTAssertEqual(levels.extraBaselineEv, 2.0, accuracy: 0.05)
    }
}
