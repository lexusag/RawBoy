import XCTest
@testable import RawBoyEngine

/**
 * Checks the Swift port of Portrait retouch against the web's numbers: the same synthetic portrait as web's
 * `portraitRetouchParity.test.ts` and Android's `PortraitRetouchParityTest.kt` (no randomness or trigonometry, so
 * every port builds it bit for bit) and the gains the web composes for it. When the web's maths changes, update all
 * three files' numbers together.
 */
final class PortraitRetouchParityTests: XCTestCase {
    private struct Case {
        let name: String
        let weights: PortraitWeights
        let abs: [Float]
        let pts: [Float]
    }

    private let points: [(Int, Int)] = [
        (70, 90), (95, 120), (80, 60), (60, 80),
        (100, 140), (70, 93), (84, 62), (77, 58),
    ]

    private let cases: [Case] = [
        Case(
            name: "blemishes",
            weights: PortraitWeights(blemishes: 60),
            abs: [2.990961, 3.559837, 3.894502],
            pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.060218, 0.231155, 0.193391, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.072172, -0.068029, -0.061073, 0.000000, 0.000000, 0.000000]
        ),
        Case(
            name: "skinEven",
            weights: PortraitWeights(skinEven: 60),
            abs: [147.107856, 147.098926, 147.084642],
            pts: [0.036333, 0.036331, 0.036327, 0.022926, 0.022924, 0.022922, 0.001284, 0.001284, 0.001283, 0.081809, 0.081803, 0.081796, -0.007359, -0.007358, -0.007358, 0.149766, 0.149758, 0.149744, -0.061653, -0.061649, -0.061644, -0.044541, -0.044538, -0.044534]
        ),
        Case(
            name: "redness",
            weights: PortraitWeights(redness: 60),
            abs: [24.016877, 13.424599, 28.979867],
            pts: [-0.000866, 0.002082, -0.021346, -0.009750, 0.007912, 0.004784, -0.002688, 0.001031, 0.005778, -0.001907, 0.000394, 0.015007, 0.000760, -0.000347, -0.001284, -0.003925, 0.004476, -0.028248, -0.003858, 0.001393, 0.009615, 0.002004, -0.000982, -0.000777]
        ),
        Case(
            name: "underEye",
            weights: PortraitWeights(underEye: 60),
            abs: [52.512050, 58.504940, 58.318792],
            pts: [0.337872, 0.398812, 0.344166, -0.052588, 0.073386, 0.019049, -0.016740, -0.017979, -0.017773, 0.021984, 0.033834, 0.034777, 0.000687, -0.001933, -0.001744, 0.249354, 0.294860, 0.285139, -0.011001, -0.011914, -0.011922, -0.010747, -0.011778, -0.011971]
        ),
        Case(
            name: "lines",
            weights: PortraitWeights(lines: 60),
            abs: [8.175873, 8.175390, 8.174637],
            pts: [0.044876, 0.044873, 0.044869, 0.009005, 0.009004, 0.009004, 0.000000, 0.000000, 0.000000, 0.116588, 0.116581, 0.116570, 0.000000, 0.000000, 0.000000, 0.086966, 0.086961, 0.086953, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000]
        ),
        Case(
            name: "shine",
            weights: PortraitWeights(shine: 60),
            abs: [9.809795, 9.781208, 9.507895],
            pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.096709, -0.094648, -0.089727, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.100930, -0.098509, -0.092848, -0.136362, -0.137990, -0.136260]
        ),
        Case(
            name: "all",
            weights: PortraitWeights(blemishes: 80, skinEven: 50, redness: 40, underEye: 70, lines: 30, shine: 90),
            abs: [193.230645, 215.865190, 226.418903],
            pts: [0.447465, 0.518388, 0.442335, -0.044037, 0.113361, 0.048979, -0.165392, -0.161169, -0.150146, 0.133686, 0.368733, 0.324056, -0.004821, -0.008620, -0.009024, 0.458458, 0.513898, 0.483759, -0.368601, -0.353238, -0.323270, -0.252754, -0.258659, -0.256089]
        ),
    ]

    /** Float to half by truncation, matching the web and Android fixtures bit for bit. */
    private func half(_ f: Float) -> UInt16 {
        let bits = f.bitPattern
        let sign = (bits >> 16) & 0x8000
        let exp = Int((bits >> 23) & 0xFF) - 127 + 15
        let mant = (bits & 0x007FFFFF) >> 13
        if exp <= 0 { return UInt16(sign) }
        if exp >= 31 { return UInt16(sign | 0x7C00) }
        return UInt16(sign | (UInt32(exp) << 10) | mant)
    }

    private func input() -> (PreviewImage, SkinMask) {
        let w = 160, h = 200
        var px = [UInt16](repeating: 0, count: w * h * 3)
        var mask = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let n = Double(((x &* 73856093) ^ (y &* 19349663)) & 1023) / 1023.0 * 0.02
                var r = 0.30 + n
                var g = 0.20 + n
                var b = 0.15 + n
                if (x - 70) * (x - 70) + (y - 90) * (y - 90) <= 9 { r *= 0.6; g *= 0.55; b *= 0.6 }
                if (x - 95) * (x - 95) + (y - 120) * (y - 120) <= 64 { r *= 1.25; g *= 0.85 }
                if (x - 80) * (x - 80) + (y - 60) * (y - 60) <= 25 { r *= 2.2; g *= 2.4; b *= 2.5 }
                if x == 60 && y == 80 { r *= 0.97; g *= 0.75; b *= 0.78 } // a pimple
                let o = (y * w + x) * 3
                px[o] = half(Float(r))
                px[o + 1] = half(Float(g))
                px[o + 2] = half(Float(b))
                let dx = x - 80, dy = y - 100
                mask[y * w + x] = dx * dx * 6400 + dy * dy * 3136 <= 3136 * 6400 ? 1 : 0
            }
        }
        var mesh = [Float](repeating: 0, count: 478 * 2)
        for i in 0..<478 {
            mesh[i * 2] = Float(0.25 + 0.5 * Double((i * 37) % 100) / 100.0)
            mesh[i * 2 + 1] = Float(0.2 + 0.6 * Double((i * 61) % 100) / 100.0)
        }
        let shape = FaceShape(mesh: mesh)!
        let preview = PreviewImage(width: w, height: h, pixels: px, fullWidth: w * 2, fullHeight: h * 2)
        let skin = SkinMask(width: w, height: h, data: mask, sigmaPx: 12, hasSkin: true, faceDiameterPx: 192,
                            face: mask, faces: [shape], meshes: [mesh])
        return (preview, skin)
    }

    func testComposesTheWebsGainsOnTheSyntheticPortrait() throws {
        let (preview, skin) = input()
        let basis = try XCTUnwrap(PortraitRetouch.analyze(preview, skin))
        XCTAssertEqual(basis.mapW, 160)
        XCTAssertEqual(basis.mapH, 200)
        for c in cases {
            let m = PortraitRetouch.compose(basis, weights: c.weights)
            XCTAssertEqual(m.width, 160, "\(c.name) width")
            XCTAssertEqual(m.height, 200, "\(c.name) height")
            var sums = [Double](repeating: 0, count: 3)
            for i in 0..<(m.width * m.height) {
                for k in 0..<3 { sums[k] += Double(abs(m.data[i * 4 + 1 + k])) }
            }
            for k in 0..<3 {
                XCTAssertEqual(sums[k], Double(c.abs[k]), accuracy: max(0.02 * Double(c.abs[k]), 0.01),
                               "\(c.name) sum |gain| \(k)")
            }
            for (p, (x, y)) in points.enumerated() {
                let i = (y * m.width + x) * 4
                for k in 0..<3 {
                    XCTAssertEqual(m.data[i + 1 + k], c.pts[p * 3 + k], accuracy: 2e-3,
                                   "\(c.name) (\(x), \(y)) \(k)")
                }
            }
        }
    }
}
