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
            abs: [14.707683, 14.250472, 11.129533],
            pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.244238, 0.253462, 0.202409, -0.029810, -0.028626, -0.026375, -0.003400, -0.003543, -0.003592]
        ),
        Case(
            name: "skinEven",
            weights: PortraitWeights(skinEven: 60),
            abs: [136.572219, 136.563983, 136.550918],
            pts: [0.048255, 0.048252, 0.048247, 0.019408, 0.019407, 0.019405, -0.003145, -0.003145, -0.003145, 0.013754, 0.013753, 0.013752, -0.006443, -0.006443, -0.006443, 0.141560, 0.141553, 0.141540, -0.087152, -0.087146, -0.087138, -0.064584, -0.064580, -0.064574]
        ),
        Case(
            name: "redness",
            weights: PortraitWeights(redness: 60),
            abs: [36.465697, 20.633407, 43.144306],
            pts: [-0.001541, 0.003511, -0.035513, -0.019464, 0.015859, 0.007431, -0.004275, 0.001616, 0.009483, -0.003185, 0.001496, 0.005231, 0.001312, -0.000609, -0.002076, -0.006262, 0.006858, -0.041394, -0.006103, 0.002182, 0.015452, 0.002883, -0.001472, -0.000275]
        ),
        Case(
            name: "underEye",
            weights: PortraitWeights(underEye: 60),
            abs: [46.051416, 49.469401, 43.259661],
            pts: [0.324579, 0.331907, 0.278773, -0.031499, 0.050675, 0.012204, 0.000651, 0.001673, 0.001305, 0.002550, 0.003495, 0.003135, 0.000203, -0.000019, -0.001449, 0.216448, 0.227602, 0.183184, -0.000819, 0.000437, -0.000015, 0.000000, 0.000000, 0.000000]
        ),
        Case(
            name: "lines",
            weights: PortraitWeights(lines: 60),
            abs: [7.070292, 7.069877, 7.069235],
            pts: [0.043566, 0.043563, 0.043559, 0.009005, 0.009004, 0.009004, 0.000000, 0.000000, 0.000000, 0.003938, 0.003938, 0.003937, 0.000000, 0.000000, 0.000000, 0.084606, 0.084601, 0.084593, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000]
        ),
        Case(
            name: "shine",
            weights: PortraitWeights(shine: 60),
            abs: [8.560991, 8.530439, 8.242706],
            pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.087813, -0.085723, -0.080549, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, -0.097291, -0.094854, -0.089046, -0.129844, -0.131438, -0.129529]
        ),
        Case(
            name: "all",
            weights: PortraitWeights(blemishes: 80, skinEven: 50, redness: 40, underEye: 70, lines: 30, shine: 90),
            abs: [182.921121, 207.471602, 212.116047],
            pts: [0.439775, 0.451187, 0.367059, -0.028957, 0.089450, 0.039844, -0.136577, -0.128124, -0.115331, 0.014294, 0.018500, 0.020562, -0.004257, -0.005797, -0.008447, 0.636223, 0.666870, 0.529131, -0.263835, -0.250937, -0.229946, -0.251031, -0.256770, -0.253038]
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
