import Foundation

/**
 * The camera makers' log curves, as their data sheets give them: Sony's "Technical Summary for S-Gamut3.Cine/S-Log3",
 * Fujifilm's F-Log and F-Log2 data sheets, Nikon's N-Log specification. Values are signals 0..1 (10-bit code / 1023) and
 * scene light with 0.18 = middle grey. The grade's shader has the same formulas ([VideoGradeRenderer.source]); this copy
 * is what the tests check them against, and what matching two clips works with.
 */
enum VideoLogCurve {
    static func decode(_ y: Double, _ format: VideoSourceFormat) -> Double {
        switch format {
        case .sLog3, .sLog3Cine:
            let code = y * 1023
            return code >= 171.2102946929 ? pow(10, (code - 420) / 261.5) * 0.19 - 0.01 : (code - 95) * 0.01125 / (171.2102946929 - 95)
        case .fLog:
            return y >= 0.100537775223865 ? (pow(10, (y - 0.790453) / 0.344676) - 0.009468) / 0.555556 : (y - 0.092864) / 8.735631
        case .fLog2:
            return y >= 0.100686685370811 ? (pow(10, (y - 0.384316) / 0.245281) - 0.064829) / 5.555556 : (y - 0.092864) / 8.799461
        case .nLog:
            let code = y * 1023
            return code < 452 ? pow(code / 650, 3) - 0.0075 : exp((code - 619) / 150)
        case .appleLog:
            let r0 = -0.05641088, c = 47.28711236
            return y >= c * pow(0.01 - r0, 2) ? exp2((y - 0.69336945) / 0.08550479) - 0.00964052 : (max(y, 0) / c).squareRoot() + r0
        case .hlg:
            return (y >= 0.5 ? (exp((y - 0.55991073) / 0.17883277) + 0.28466892) / 12 : y * y / 3) * 3.75
        case .auto, .rec709:
            return y >= 0.04045 ? pow((y + 0.055) / 1.055, 2.4) : y / 12.92
        }
    }

    static func encode(_ x: Double, _ format: VideoSourceFormat) -> Double {
        switch format {
        case .sLog3, .sLog3Cine:
            return (x >= 0.01125 ? 420 + log10((x + 0.01) / 0.19) * 261.5 : x * (171.2102946929 - 95) / 0.01125 + 95) / 1023
        case .fLog:
            return x >= 0.00089 ? 0.344676 * log10(0.555556 * x + 0.009468) + 0.790453 : 8.735631 * x + 0.092864
        case .fLog2:
            return x >= 0.000889 ? 0.245281 * log10(5.555556 * x + 0.064829) + 0.384316 : 8.799461 * x + 0.092864
        case .nLog:
            return (x < 0.328 ? 650 * cbrt(max(0, x + 0.0075)) : 150 * log(x) + 619) / 1023
        case .appleLog:
            let r0 = -0.05641088
            if x >= 0.01 { return 0.08550479 * log2(x + 0.00964052) + 0.69336945 }
            return x >= r0 ? 47.28711236 * pow(x - r0, 2) : 0
        case .hlg:
            let e = x / 3.75
            return e > 1.0 / 12 ? 0.17883277 * log(12 * e - 0.28466892) + 0.55991073 : (3 * max(0, e)).squareRoot()
        case .auto, .rec709:
            return x >= 0.0031308 ? 1.055 * pow(x, 1 / 2.4) - 0.055 : 12.92 * max(0, x)
        }
    }

    /** From the camera's primaries to BT.2020, rows (both D65). F-Gamut and N-Gamut are BT.2020 itself. */
    static func toRec2020(_ format: VideoSourceFormat) -> [[Double]] {
        switch format {
        case .sLog3Cine: matrix(red: (0.766, 0.275), green: (0.225, 0.8), blue: (0.089, -0.087))
        case .sLog3: matrix(red: (0.73, 0.28), green: (0.14, 0.855), blue: (0.1, -0.05))
        case .auto, .rec709: matrix(red: (0.64, 0.33), green: (0.3, 0.6), blue: (0.15, 0.06))
        case .appleLog, .hlg, .fLog, .fLog2, .nLog: [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        }
    }

    private static func matrix(red: (Double, Double), green: (Double, Double), blue: (Double, Double)) -> [[Double]] {
        multiply(inverse(xyz((0.708, 0.292), (0.17, 0.797), (0.131, 0.046))), xyz(red, green, blue))
    }

    /** RGB of the given primaries (D65 white) to XYZ. */
    private static func xyz(_ r: (Double, Double), _ g: (Double, Double), _ b: (Double, Double)) -> [[Double]] {
        let columns = [r, g, b].map { [$0.0 / $0.1, 1, (1 - $0.0 - $0.1) / $0.1] }
        let m = (0..<3).map { row in columns.map { $0[row] } }
        let white = [0.3127 / 0.329, 1, (1 - 0.3127 - 0.329) / 0.329]
        let i = inverse(m)
        let s = (0..<3).map { k in i[k][0] * white[0] + i[k][1] * white[1] + i[k][2] * white[2] }
        return m.map { row in (0..<3).map { row[$0] * s[$0] } }
    }

    static func multiply(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
        (0..<3).map { i in (0..<3).map { j in (0..<3).reduce(0) { $0 + a[i][$1] * b[$1][j] } } }
    }

    static func inverse(_ m: [[Double]]) -> [[Double]] {
        func minor(_ r: Int, _ c: Int) -> Double {
            let a = (r + 1) % 3, b = (r + 2) % 3, d = (c + 1) % 3, e = (c + 2) % 3
            return m[a][d] * m[b][e] - m[a][e] * m[b][d]
        }
        let det = (0..<3).reduce(0) { $0 + m[0][$1] * minor(0, $1) }
        return (0..<3).map { r in (0..<3).map { c in minor(c, r) / det } }
    }
}

/** What a picture looks like in three numbers, for matching one clip to another: mean light per channel, in stops. */
struct VideoColourStats: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    /** Each step of the white balance sliders, in stops per channel (the shader's). */
    static let temperatureStops = (red: 0.5, green: 0.0, blue: -0.5)
    static let tintStops = (red: 0.25, green: -0.25, blue: 0.25)

    /**
     * From linear RGB triples: the middle tones only (a window or a black corner says nothing about the light), as the mean
     * of their logarithms.
     */
    init?(linear pixels: [SIMD3<Float>]) {
        let lit = pixels.filter { min($0.x, $0.y, $0.z) > 1e-4 }
        let sorted = lit.map { Double($0.x * 0.2627 + $0.y * 0.678 + $0.z * 0.0593) }.sorted()
        guard sorted.count >= 20 else { return nil }
        let lo = sorted[sorted.count / 10], hi = sorted[sorted.count * 9 / 10]
        var sum = (0.0, 0.0, 0.0), n = 0.0
        for p in lit {
            let l = Double(p.x * 0.2627 + p.y * 0.678 + p.z * 0.0593)
            guard l >= lo, l <= hi else { continue }
            sum.0 += log2(Double(p.x))
            sum.1 += log2(Double(p.y))
            sum.2 += log2(Double(p.z))
            n += 1
        }
        guard n > 0 else { return nil }
        red = sum.0 / n
        green = sum.1 / n
        blue = sum.2 / n
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /** The exposure, temperature and tint that turn a clip that looks like this (ungraded) into [target], within the sliders. */
    func matching(_ target: VideoColourStats) -> (ev: Double, temperature: Double, tint: Double) {
        let r = target.red - red, g = target.green - green, b = target.blue - blue
        // r = ev + t/2 + n/4, g = ev - n/4, b = ev - t/2 + n/4
        let t = r - b
        let n = r + b - 2 * g
        let ev = g + n / 4
        func hold(_ v: Double, _ m: Double) -> Double { min(m, max(-m, v)) }
        return (hold(ev, 3), hold(t, 1), hold(n, 1))
    }
}
