import Foundation

/**
 * The colour of Censor's comic stripes and sticky tape as AgX can show it. They are painted into the photo before the
 * develop, and AgX can't make every display colour from light: a picked pure yellow came out as peach. `reachable` finds
 * the nearest colour it can make, counting a wrong hue double, and censor.frag then works back from that. AgX's numbers
 * are develop.glsl's: keep them in step. Port of web's InkColour.ts.
 */
enum InkColour {
    // Rows; develop.glsl's are columns.
    static let inset: [Double] = [
        0.856627153315983, 0.0951212405381588, 0.0482516061458583,
        0.137318972929847, 0.761241990602591, 0.101439036467562,
        0.11189821299995, 0.0767994186031903, 0.811302368396859,
    ]
    static let outset: [Double] = [
        1.1271005818144368, -0.11060664309660323, -0.016493938717834573,
        -0.1413297634984383, 1.157823702216272, -0.016493938717834257,
        -0.14132976349843826, -0.11060664309660294, 1.2519364065950405,
    ]
    private static let toRec709: [Double] = [
        1.6604910021, -0.5876411388, -0.0728498633,
        -0.1245504745, 1.1328998971, -0.0083494226,
        -0.0181507634, -0.100578898, 1.1187296614,
    ]
    private static let insetInverse = Mat3.inverse(inset)
    private static let outsetInverse = Mat3.inverse(outset)
    private static let toRec2020 = Mat3.inverse(toRec709)
    private static let minEv = -12.47393
    private static let maxEv = 4.026069
    // compressGamut's.
    private static let threshold = [0.8, 0.85, 0.85]
    private static let limit = [1.6, 1.1, 1.15]
    private static let power = 1.2

    static func mul(_ m: [Double], _ c: [Double]) -> [Double] {
        (0..<3).map { r in
            let a = m[r * 3] * c[0]
            let b = m[r * 3 + 1] * c[1]
            return a + b + m[r * 3 + 2] * c[2]
        }
    }

    private static func curve(_ x: Double) -> Double {
        let x2 = x * x
        let x4 = x2 * x2
        let high = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4
        return high - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
    }

    private static func uncurve(_ y: Double) -> Double {
        var (lo, hi) = (0.0, 1.0)
        for _ in 0..<24 {
            let m = (lo + hi) / 2
            if curve(m) < y { lo = m } else { hi = m }
        }
        return (lo + hi) / 2
    }

    /** The scene light (log2) that develops to linear Rec.709 `lin`, where that takes none below zero. */
    private static func light(of lin: [Double]) -> [Double] {
        let d = mul(toRec2020, lin).map { pow(max($0, 0), 1 / 2.2) }
        let x = mul(outsetInverse, d).map { exp2(uncurve($0) * (maxEv - minEv) + minEv) }
        return mul(insetInverse, x).map { log2(max($0, 1e-3)) }
    }

    /** The linear Rec.709 colour that scene light 2^`ev` (Rec.2020) develops to at the defaults. */
    private static func developed(_ ev: [Double]) -> [Double] {
        let c = mul(inset, ev.map { exp2($0) })
        let d = mul(outset, c.map { v in
            let x = (log2(max(v, 1e-10)) - minEv) / (maxEv - minEv)
            return curve(min(1, max(0, x)))
        })
        let lin = mul(toRec709, d.map { pow(max($0, 0), 2.2) })
        let top = max(lin[0], lin[1], lin[2])
        if top <= 0 { return [0, 0, 0] }
        return (0..<3).map { i in
            var away = (top - lin[i]) / top
            if away > threshold[i] {
                let room = limit[i] - threshold[i]
                let scale = room / pow(pow((1 - threshold[i]) / room, -power) - 1, 1 / power)
                let n = (away - threshold[i]) / scale
                away = threshold[i] + scale * n / pow(1 + pow(n, power), 1 / power)
            }
            return min(1, max(0, top - away * top))
        }
    }

    /** Oklab: equal distances look about equally far apart. */
    private static func oklab(_ c: [Double]) -> [Double] {
        let lms = mul([0.4122214708, 0.5363325363, 0.0514459929, 0.2119034982, 0.6806995451, 0.1073969566,
                       0.0883024619, 0.2817188376, 0.6299787005], c).map { cbrt($0) }
        return mul([0.2104542553, 0.793617785, -0.0040720468, 1.9779984951, -2.428592205, 0.4505937099,
                    0.0259040371, 0.7827717662, -0.808675766], lms)
    }

    private static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static func encoded(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    /** Colours nearer than this (Oklab) are the same to the eye. */
    private static let same = 0.005
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: (colour: [Float], out: [Float])?

    /** The display colour (sRGB, 0...1) nearest to `srgb` that the develop can make of light. */
    static func reachable(_ srgb: [Float]) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.colour == srgb { return last.out }
        let goal = srgb.map { linear(Double($0)) }
        let want = oklab(goal)
        let chroma = hypot(want[1], want[2])
        let hue = chroma > 1e-4 ? [want[1] / chroma, want[2] / chroma] : [1, 0]
        func miss(_ ev: [Double]) -> Double {
            let lab = oklab(developed(ev))
            let (a, b) = (lab[1] - want[1], lab[2] - want[2])
            let light = lab[0] - want[0]
            let along = a * hue[0] + b * hue[1]
            let across = lab[1] * hue[1] - lab[2] * hue[0]
            return light * light + along * along + 4 * across * across
        }
        // Exact where AgX can make the colour; else a pattern search from there, in 27 directions.
        var at = light(of: goal)
        var best = miss(at)
        var step: Double = best < same * same ? 0 : 2
        while step > 0.005 {
            var moved = true
            while moved {
                moved = false
                for k in 0..<27 {
                    let next = [at[0] + Double(k % 3 - 1) * step, at[1] + Double(k / 3 % 3 - 1) * step, at[2] + Double(k / 9 - 1) * step]
                    let m = miss(next)
                    if m < best - 1e-9 {
                        (best, at, moved) = (m, next, true)
                    }
                }
            }
            step /= 2
        }
        let out = best < same * same ? srgb : developed(at).map { Float(encoded($0)) }
        last = (srgb, out)
        return out
    }
}
