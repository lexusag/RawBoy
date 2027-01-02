import Foundation

/**
 * The censor brush's eyedropper: a colour of the photo, as it develops, picked from the session preview (scene-linear
 * Rec.2020) and taken through the develop's white balance, exposure, contrast and AgX curve to display sRGB. It is the
 * forward of censor.frag's `displayToScene` (per channel, no AgX matrices, LUTs or film), so a picked colour painted back
 * reads as the same colour; with `agxMatrices`, of its `inkToScene` (the stripes' and the tape's colour). Port of web's CensorColour.ts.
 */
public enum CensorColour {
    private static let minEv: Float = -12.47393
    private static let maxEv: Float = 4.026069
    private static let pivot: Float = (-2.4739311883324122 - minEv) / (maxEv - minEv)

    /** AgX's display curve (develop.glsl's polynomial), as in censor.frag. */
    static func agxCurve(_ x: Float) -> Float {
        let x2 = x * x
        let x4 = x2 * x2
        let high = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4
        return high - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
    }

    private static let toRec709: [[Float]] = [
        [1.660491, -0.587641, -0.072850],
        [-0.124550, 1.132900, -0.008349],
        [-0.018151, -0.100579, 1.118730],
    ]

    private static func encode(_ v: Float) -> Float {
        let c = min(1, max(0, v))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    /** Scene-linear Rec.2020 `rgb` -> display sRGB 0..1 through `whiteBalance` (column-major 3x3), `exposure` and `contrast`. */
    public static func sceneToDisplay(_ rgb: [Float], whiteBalance wb: [Float], exposure: Float, contrast: Float,
                                      agxMatrices: Bool = false) -> [Float] {
        var bal: [Float] = (0..<3).map { r in wb[r] * rgb[0] + wb[3 + r] * rgb[1] + wb[6 + r] * rgb[2] }
        if agxMatrices { bal = InkColour.mul(InkColour.inset, bal.map { Double($0) }).map { Float($0) } }
        var disp: [Float] = bal.map { v in
            let ev = log2(max(v * exposure, 1e-10))
            let x = ((ev - minEv) / (maxEv - minEv) - pivot) * max(contrast, 0.05) + pivot
            return agxCurve(min(1, max(0, x)))
        }
        if agxMatrices { disp = InkColour.mul(InkColour.outset, disp.map { Double($0) }).map { Float($0) } }
        disp = disp.map { pow(max(0, $0), 2.2) }
        return toRec709.map { encode($0[0] * disp[0] + $0[1] * disp[1] + $0[2] * disp[2]) }
    }

    /** The mean scene colour of `preview` in a box of `radius` (fraction of the long side) around image fractions (x, y). */
    public static func sample(_ preview: PreviewImage, x: Float, y: Float, radius: Float = 0.004) -> [Float] {
        let (w, h) = (preview.width, preview.height)
        let r = max(0, Int((radius * Float(max(w, h))).rounded()))
        let cx = Int((x * Float(w - 1)).rounded()), cy = Int((y * Float(h - 1)).rounded())
        var sum: [Float] = [0, 0, 0]
        var n: Float = 0
        for py in stride(from: max(0, cy - r), through: min(h - 1, cy + r), by: 1) {
            for px in stride(from: max(0, cx - r), through: min(w - 1, cx + r), by: 1) {
                let i = (py * w + px) * 3
                for c in 0..<3 { sum[c] += Float(Float16(bitPattern: preview.pixels[i + c])) }
                n += 1
            }
        }
        return n > 0 ? sum.map { $0 / n } : sum
    }
}
