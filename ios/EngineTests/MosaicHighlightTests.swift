import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * Blown highlights in the clip of a Bayer raw timelapse (MosaicFrame, on the GPU) are neutral, as the full decode has them. An
 * iPhone's sensor clips below the file's WhiteLevel (3567 of 4095): measured against WhiteLevel nothing counts as blown, and the
 * white balance then turns a white window magenta.
 */
final class MosaicHighlightTests: XCTestCase {
    private let w = 512, h = 384

    /**
     * Upper half: light far over the clip on the left, a wall under it on the right. Lower half: grey on the left, saturated red, its
     * own channel alone near the clip, on the right. With sensor noise, cut at [clip]; a few greens end a little over it, as an iPhone's do.
     */
    private func frame(clip: Int, window: Double = 9000, tail: Bool = true) -> Data {
        let neutral = [0.5, 1.0, 0.75], black = 528.0
        var random = SystemRandomNumberGenerator()
        var pixels = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let c = [0, 1, 1, 2][(y & 1) * 2 + (x & 1)]
                let light: Double = switch (y < h / 2, x < w / 2) {
                case (true, true): window * neutral[c]
                case (true, false): 1800 * neutral[c]
                case (false, true): 500 * neutral[c]
                case (false, false): [2300.0, 300, 200][c]
                }
                let u = Double.random(in: 1e-9..<1, using: &random), v = Double.random(in: 0..<1, using: &random)
                let noise = (-2 * log(u)).squareRoot() * cos(2 * .pi * v) * (0.4 * light + 16).squareRoot()
                var value = min(Double(clip), max(0, (black + light + noise).rounded()))
                if tail, c == 1, clip < 4095, value == Double(clip), Int.random(in: 0..<100, using: &random) == 0 { value += Double(Int.random(in: 1...(Bool.random(using: &random) ? 4 : 90), using: &random)) }
                pixels[y * w + x] = UInt16(value)
            }
        }
        return SyntheticBayerDng.build(width: w, height: h, pixels: pixels, black: [528, 528, 528, 528], white: 4095,
                                       asShotNeutral: [(500, 1000), (1000, 1000), (750, 1000)], baselineExposure: 0, orientation: 1)
    }

    /** The mean light of the middle of a quarter of the picture. */
    private func mean(_ base: PreviewImage, right: Bool, low: Bool) -> [Float] {
        var sum = [Float](repeating: 0, count: 3), n: Float = 0
        let bw = base.width, bh = base.height
        for y in (bh / 8 + (low ? bh / 2 : 0))..<(bh * 3 / 8 + (low ? bh / 2 : 0)) {
            for x in (bw / 8 + (right ? bw / 2 : 0))..<(bw * 3 / 8 + (right ? bw / 2 : 0)) {
                for c in 0..<3 { sum[c] += Float(Float16(bitPattern: base.pixels[(y * bw + x) * 3 + c])) }
                n += 1
            }
        }
        return sum.map { $0 / n }
    }

    private func gpu(_ dng: Data) throws -> (base: PreviewImage, clipLevel: Float) {
        let develop = try MosaicDevelop()
        let frame = try XCTUnwrap(MosaicFrame(dng, exactBlack: true, blackPedestal: -1, buffers: develop.pool))
        defer { frame.image.close() }
        return (try develop.picture(frame, width: w, height: h, grey: (0, 0)).base, frame.image.clipLevel)
    }

    private func assertNeutral(_ c: [Float], _ what: String) {
        XCTAssertEqual(c[0], c[1], accuracy: 0.03 * c[1], "\(what): \(c)")
        XCTAssertEqual(c[2], c[1], accuracy: 0.03 * c[1], "\(what): \(c)")
    }

    func testBlownWindowIsNeutralBelowWhiteLevel() throws {
        let dng = frame(clip: 3567)
        let (base, clipLevel) = try gpu(dng)
        let window = mean(base, right: false, low: false)
        assertNeutral(window, "window")
        assertNeutral(mean(base, right: true, low: false), "wall")
        assertNeutral(mean(base, right: false, low: true), "grey")
        // What the develop takes for blown light (balanceWhite) is the window's.
        XCTAssertEqual(clipLevel, window[1], accuracy: 0.02 * window[1])

        // The photo's own decode, which the cover and the editor show, says so too.
        let image = try RawImage.open(data: frame(clip: 3567, tail: false), exactBlack: true, blackPedestal: -1)
        defer { image.close() }
        assertNeutral(mean(image.createPreview(maxDimension: 512), right: false, low: false), "full decode's window")
    }

    /** Light that only the greens are too much for: the largest part of a window's edge. */
    func testOnlyGreenBlown() throws {
        let c = mean(try gpu(frame(clip: 3567, window: 3300)).base, right: false, low: false)
        XCTAssertLessThan(max(c[0], c[2]) / c[1], 1.03, "\(c)")
    }

    /** A frame compressed after its series is as neutral, and as light, as it was, also where only the greens are blown. */
    func testCompressedFrame() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        for window in [9000.0, 3300] {
            let dng = frame(clip: 3567, window: window)
            let small = try XCTUnwrap(DngPreview.rewrite(dng: dng, compress: true))
            let a = try gpu(dng), b = try gpu(small)
            XCTAssertLessThan(a.clipLevel, 0.9 * (try gpu(frame(clip: 3567, window: 900)).clipLevel), "\(window)")
            XCTAssertEqual(b.clipLevel, a.clipLevel, accuracy: 0.01 * a.clipLevel, "\(window)")
            for (right, low) in [(false, false), (true, false), (false, true), (true, true)] {
                let before = mean(a.base, right: right, low: low), after = mean(b.base, right: right, low: low)
                for c in 0..<3 { XCTAssertEqual(after[c], before[c], accuracy: 0.02 * before.max()!, "\(window) \(right) \(low) \(c)") }
            }
        }
    }

    /** Neither the level of what isn't blown nor coloured light changes with the window. */
    func testTheRestStaysAsItIs() throws {
        let blown = try gpu(frame(clip: 3567)), dark = try gpu(frame(clip: 3567, window: 900))
        for (right, low) in [(true, false), (false, true), (true, true)] {
            let a = mean(blown.base, right: right, low: low), b = mean(dark.base, right: right, low: low)
            for c in 0..<3 { XCTAssertEqual(a[c], b[c], accuracy: 0.01 * max(a[0], a[1], a[2]), "\(right) \(low) \(c)") }
        }
        let red = mean(blown.base, right: true, low: true)
        XCTAssertGreaterThan(red[0], 3 * red[1])
    }

    /** A sensor that clips at the file's WhiteLevel. */
    func testClipAtWhiteLevel() throws {
        assertNeutral(mean(try gpu(frame(clip: 4095)).base, right: false, low: false), "window")
    }
}
