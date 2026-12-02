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
            abs: [3.972889, 3.637195, 2.529062],
            pts: [0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.226948, 0.234985, 0.185975, -0.001415, -0.001354, -0.001243, 0.000000, 0.000000, 0.000000]
        ),
        Case(
            name: "skinEven",
            weights: PortraitWeights(skinEven: 60),
            abs: [35.204742, 35.202658, 35.199395],
            pts: [0.000754, 0.000754, 0.000754, 0.004251, 0.004250, 0.004251, -0.001444, -0.001444, -0.001444, 0.002989, 0.002989, 0.002988, -0.001495, -0.001495, -0.001496, 0.019654, 0.019653, 0.019651, -0.044615, -0.044612, -0.044608, -0.020995, -0.020994, -0.020992]
        ),
        Case(
            name: "redness",
            weights: PortraitWeights(redness: 60),
            abs: [38.039216, 23.893583, 27.822006],
            pts: [-0.005162, 0.007237, -0.056689, -0.064210, 0.052590, 0.001403, -0.004208, 0.001303, 0.013523, -0.000874, 0.000385, 0.001831, 0.000968, -0.000481, -0.001051, -0.004744, 0.004682, -0.023874, -0.002873, 0.000849, 0.009923, -0.000116, -0.000472, 0.007543]
        ),
        Case(
            name: "underEye",
            weights: PortraitWeights(underEye: 60),
            abs: [38.245264, 39.520479, 36.816667],
            pts: [0.374264, 0.374601, 0.325440, -0.016217, 0.024653, 0.005374, -0.000227, 0.000121, -0.000005, 0.000801, 0.000930, 0.000881, 0.000113, -0.000010, -0.000806, 0.163512, 0.165244, 0.143160, -0.000156, 0.000083, -0.000003, 0.000000, 0.000000, 0.000000]
        ),
        Case(
            name: "lines",
            weights: PortraitWeights(lines: 60),
            abs: [2.412994, 2.412848, 2.412605],
            pts: [0.040939, 0.040937, 0.040933, 0.003234, 0.003233, 0.003233, 0.000000, 0.000000, 0.000000, 0.000844, 0.000844, 0.000843, 0.000000, 0.000000, 0.000000, 0.044868, 0.044865, 0.044861, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000, 0.000000]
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
            abs: [94.078196, 103.881118, 100.553710],
            pts: [0.454516, 0.462427, 0.367394, -0.056652, 0.068326, 0.012368, -0.136121, -0.128741, -0.112669, 0.003265, 0.004255, 0.005160, -0.000469, -0.001579, -0.002887, 0.529550, 0.547031, 0.445084, -0.187259, -0.180554, -0.165319, -0.212331, -0.215019, -0.206485]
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
