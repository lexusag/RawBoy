import CoreGraphics
import Foundation

/**
 * Auto frame colour for the Pentax / Contax 645 imprint: the complement of the picture's dominant hue, on the whole
 * spectrum, as the LED's linear RGB. Port of `FrameColorPicker.kt` (keep in step).
 */
public enum FrameColorPicker {
    /** Long side of the developed copy it looks at. */
    public static let side = 128
    private static let bins = 36
    private static let minL: Float = 0.12
    private static let maxL: Float = 0.95
    private static let minChroma: Float = 0.02
    private static let minShare: Float = 0.03
    private static let minConfidence: Float = 0.015
    private static let centreFloor: Float = 0.4
    private static let ledL: Float = 0.75
    private static let ledLBlue: Float = 0.80
    private static let ledC: Float = 0.17

    /** The same from an 8-bit RGBA picture (ThumbnailRenderer's). */
    public static func pick(_ image: CGImage, match: Bool) -> [Float]? {
        guard image.bitsPerPixel == 32, let data = image.dataProvider?.data as Data? else { return nil }
        let w = image.width, h = image.height
        guard data.count >= image.bytesPerRow * h else { return nil }
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 { rgb[(y * w + x) * 3 + c] = Float(data[y * image.bytesPerRow + x * 4 + c]) / 255 }
            }
        }
        return pick(rgb: rgb, width: w, height: h, match: match)
    }

    /**
     * `rgb`: interleaved display-encoded sRGB, 0...1, `width` x `height` (a small developed copy of the photo).
     * `match`: the picture's own dominant hue instead of its complement.
     * Returns the LED's linear RGB (largest channel 1), or nil when the picture has no clear colour.
     */
    public static func pick(rgb: [Float], width: Int, height: Int, match: Bool = false) -> [Float]? {
        let total = width * height
        guard total > 0, rgb.count >= total * 3 else { return nil }
        var hist = [Float](repeating: 0, count: bins)
        var kept = 0
        var chromaSum: Double = 0
        for y in 0..<height {
            let dy = (Float(y) + 0.5) / Float(height) - 0.5
            for x in 0..<width {
                let i = (y * width + x) * 3
                let lab = oklab(rgb[i], rgb[i + 1], rgb[i + 2])
                let c = (lab.1 * lab.1 + lab.2 * lab.2).squareRoot()
                if lab.0 < minL || lab.0 > maxL || c < minChroma { continue }
                let dx = (Float(x) + 0.5) / Float(width) - 0.5
                let r = min(1, (dx * dx + dy * dy).squareRoot() * 1.4142135)
                let cw = cos(r * Float.pi / 2) * cos(r * Float.pi / 2)
                let centre = centreFloor + (1 - centreFloor) * cw
                var hue = atan2(lab.2, lab.1) * 180 / Float.pi
                if hue < 0 { hue += 360 }
                hist[min(bins - 1, Int(hue / (360 / Float(bins))))] += c * c * centre
                kept += 1
                chromaSum += Double(c)
            }
        }
        if Float(kept) < Float(total) * minShare { return nil }

        let smooth = (0..<bins).map { hist[($0 + bins - 1) % bins] + 2 * hist[$0] + hist[($0 + 1) % bins] }
        var peak = 0
        for b in 1..<bins where smooth[b] > smooth[peak] { peak = b }
        let all = hist.reduce(0, +)
        if all <= 0 { return nil }
        var near: Float = 0
        for d in -4...4 { near += hist[(peak + d + bins) % bins] }
        let confidence = near / all * Float(chromaSum / Double(kept))
        if confidence < minConfidence { return nil }

        let prev = smooth[(peak + bins - 1) % bins]
        let next = smooth[(peak + 1) % bins]
        let denom = prev + smooth[peak] + next
        let offset: Float = denom > 0 ? (next - prev) / denom : 0
        let peakHue = (Float(peak) + 0.5 + offset) * (360 / Float(bins))
        return ledColor(hueDeg: (peakHue + (match ? 0 : 180)).truncatingRemainder(dividingBy: 360))
    }

    /// The LED colour for `hueDeg` (Oklch hue): fixed lightness and chroma like the stock LEDs, gamut-clipped, max channel 1.
    public static func ledColor(hueDeg: Float) -> [Float] {
        let l = (hueDeg >= 230 && hueDeg <= 290) ? ledLBlue : ledL
        let h = hueDeg * Float.pi / 180
        var c = ledC
        var lin = fromOklab(l, c * cos(h), c * sin(h))
        var tries = 0
        while lin.min()! < 0 && tries < 40 {
            c *= 0.93
            lin = fromOklab(l, c * cos(h), c * sin(h))
            tries += 1
        }
        let r = max(0, lin[0]), g = max(0, lin[1]), b = max(0, lin[2])
        let m = max(max(r, max(g, b)), 1e-4)
        return [r / m, g / m, b / m]
    }

    private static func toLinear(_ v: Float) -> Float {
        let x = min(1, max(0, v))
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    private static func oklab(_ r8: Float, _ g8: Float, _ b8: Float) -> (Float, Float, Float) {
        let r = toLinear(r8), g = toLinear(g8), b = toLinear(b8)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func fromOklab(_ l: Float, _ a: Float, _ b: Float) -> [Float] {
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let l3 = l_ * l_ * l_, m3 = m_ * m_ * m_, s3 = s_ * s_ * s_
        return [4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
                -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
                -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3]
    }
}
