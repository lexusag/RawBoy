import XCTest
@testable import RawBoyEngine

/** Same cases as web's AiDenoiser.test.ts. */
final class AiDenoiserTests: XCTestCase {
    /**
     * Stands in for the network: a 5x5 box blur (clipped at the tile's edges), written out in the network's raw scale
     * and offset. Separable running sums (rows, then columns) through raw pointers and `while` loops: the plain 25-tap
     * version took ~160 s of the Desktop CI job's unoptimised Debug test run (ranges and Array subscripts aren't
     * inlined there). A clipped box is the same average either way.
     */
    private func fakeNet(_ input: UnsafePointer<Float>, tile: Int) -> [Float] {
        let n = tile * tile
        let rowSum = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let colSum = UnsafeMutablePointer<Float>.allocate(capacity: tile)
        defer {
            rowSum.deallocate()
            colSum.deallocate()
        }
        // Clipped window widths: 3, 4, 5, ..., 5, 4, 3.
        let span = UnsafeMutablePointer<Float>.allocate(capacity: tile)
        defer { span.deallocate() }
        var i = 0
        while i < tile {
            span[i] = Float(min(tile - 1, i + 2) - max(0, i - 2) + 1)
            i += 1
        }
        var out = [Float](repeating: 0, count: 3 * n)
        out.withUnsafeMutableBufferPointer { buffer in
            let o = buffer.baseAddress!
            var c = 0
            while c < 3 {
                let src = input + c * n
                // Horizontal running sums over the clipped window.
                var y = 0
                while y < tile {
                    let line = src + y * tile, dst = rowSum + y * tile
                    var sum: Float = 0
                    var x = 0
                    while x < min(2, tile) { sum += line[x]; x += 1 }
                    x = 0
                    while x < tile {
                        if x + 2 < tile { sum += line[x + 2] }
                        if x - 3 >= 0 { sum -= line[x - 3] }
                        dst[x] = sum
                        x += 1
                    }
                    y += 1
                }
                // Vertical running sums of those, divided by the clipped window's area.
                let scale = AiDenoiser.outScale[c], bias = AiDenoiser.outBias[c]
                var x = 0
                while x < tile { colSum[x] = 0; x += 1 }
                y = 0
                while y < min(2, tile) {
                    x = 0
                    while x < tile { colSum[x] += rowSum[y * tile + x]; x += 1 }
                    y += 1
                }
                y = 0
                while y < tile {
                    let add = y + 2 < tile ? rowSum + (y + 2) * tile : nil
                    let sub = y - 3 >= 0 ? rowSum + (y - 3) * tile : nil
                    let dst = o + c * n + y * tile
                    let sy = span[y]
                    x = 0
                    while x < tile {
                        var sum = colSum[x]
                        if let add { sum += add[x] }
                        if let sub { sum -= sub[x] }
                        colSum[x] = sum
                        dst[x] = sum / (sy * span[x]) * scale + bias
                        x += 1
                    }
                    y += 1
                }
                c += 1
            }
        }
        return out
    }

    func testTileStartsCoverWithMinimumOverlap() {
        XCTAssertEqual(AiDenoiser.tileStarts(size: 400), [0])
        XCTAssertEqual(AiDenoiser.tileStarts(size: 512), [0])
        for size in [513, 1000, 1365, 2048, 2560] {
            let starts = AiDenoiser.tileStarts(size: size)
            XCTAssertEqual(starts.first, 0)
            XCTAssertEqual((starts.last ?? 0) + 512, size)
            for i in 1..<starts.count {
                XCTAssertGreaterThanOrEqual(starts[i - 1] + 512 - starts[i], AiDenoiser.overlap)
            }
        }
    }

    func testTileWeightsDropInnerBordersAndKeepImageEdges() {
        let w = AiDenoiser.tileWeights1D(valid: 512, inLeft: true, inRight: true)
        XCTAssertEqual(w[0], 0)
        XCTAssertEqual(w[63], 0)
        XCTAssertGreaterThan(w[64], 0)
        XCTAssertEqual(w[96], 1)
        XCTAssertEqual(w[511], 0)
        let edge = AiDenoiser.tileWeights1D(valid: 512, inLeft: false, inRight: false)
        XCTAssertEqual(edge[0], 1)
        XCTAssertEqual(edge[511], 1)
        XCTAssertEqual(AiDenoiser.reflectIndex(-1, size: 4), 1)
        XCTAssertEqual(AiDenoiser.reflectIndex(4, size: 4), 2)
    }

    func testUndoesTheNetworkScaleAndOffset() throws {
        let flat = [UInt16](repeating: Float16(0.18).bitPattern, count: 64 * 48 * 3)
        let out = try AiDenoiser.denoiseTiled(flat, width: 64, height: 48) { fakeNet($0, tile: 512) }
        for v in out { XCTAssertEqual(Float(Float16(bitPattern: v)), 0.18, accuracy: 1e-3) }
    }

    func testRegionWithMarginMatchesWholeImage() throws {
        let W = 1300, H = 900
        var seed: UInt32 = 7
        var img = [UInt16](repeating: 0, count: W * H * 3)
        for i in 0..<img.count {
            seed = seed &* 1103515245 &+ 12345
            let channel: Float = 0.1 * Float(i % 3)
            let noise: Float = Float(seed) / 4294967296 * 0.02
            let value: Float = 0.05 + channel + noise
            img[i] = Float16(value).bitPattern
        }
        let whole = try AiDenoiser.denoiseTiled(img, width: W, height: H) { fakeNet($0, tile: 512) }
        let rx = 410, ry = 230, rw = 600, rh = 400, m = AiDenoiser.margin
        let sw = rw + 2 * m, sh = rh + 2 * m
        var sub = [UInt16](repeating: 0, count: sw * sh * 3)
        for y in 0..<sh {
            let from: Int = ((ry - m + y) * W + rx - m) * 3
            let to: Int = y * sw * 3
            for k in 0..<(sw * 3) { sub[to + k] = img[from + k] }
        }
        let part = try AiDenoiser.denoiseTiled(sub, width: sw, height: sh) { fakeNet($0, tile: 512) }
        var maxDiff: Float = 0
        for y in 0..<rh {
            for x in 0..<(rw * 3) {
                let wi: Int = ((ry + y) * W + rx) * 3 + x
                let pi: Int = ((m + y) * sw + m) * 3 + x
                let a = Float(Float16(bitPattern: whole[wi]))
                let b = Float(Float16(bitPattern: part[pi]))
                maxDiff = max(maxDiff, abs(a - b))
            }
        }
        XCTAssertLessThan(maxDiff, 1e-3)
    }

    func testBlendHalfRgb() {
        let a: [UInt16] = [Float16(0.2).bitPattern, Float16(0.4).bitPattern, Float16(0.6).bitPattern]
        let b: [UInt16] = [Float16(0.8).bitPattern, Float16(0.4).bitPattern, Float16(0.0).bitPattern]
        XCTAssertEqual(AiDenoiser.blendHalfRgb(a, b, strength: 0), a)
        XCTAssertEqual(AiDenoiser.blendHalfRgb(a, b, strength: 100), b)
        let mid = AiDenoiser.blendHalfRgb(a, b, strength: 50)
        XCTAssertEqual(Float(Float16(bitPattern: mid[0])), 0.5, accuracy: 0.01)
        XCTAssertEqual(Float(Float16(bitPattern: mid[1])), 0.4, accuracy: 0.01)
        XCTAssertEqual(Float(Float16(bitPattern: mid[2])), 0.3, accuracy: 0.01)
    }
}
