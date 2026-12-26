import CoreGraphics
import Foundation
import RawBoyEngine

/**
 * What the values of Eyes & teeth do to an eye or a mouth, as gains for the retouch map. Everything is held back where it would
 * show: glints and pupils stay, whites never get brighter than the light on the face, and nothing becomes pure grey.
 */
enum EyeRetouch {
    /** Values in 0...1; all the picture's own colours are linear. [skin]: the face's skin (FaceParts.tone). */
    static func gains(_ eye: FaceMasks.Eye, _ image: PreviewImage, skin: SIMD3<Float>, whites: Float, light: Float, colour: Float, sharp: Float) -> RetouchGains? {
        guard max(whites, light, colour, sharp) > 0 else { return nil }
        let m = eye.iris, w = m.width, h = m.height, n = w * h
        let c = colours(image, m)
        let y = c.map { max(FaceParts.luminance($0), 1e-6) }
        let iris = m.data.map { Float($0) / 255 }, white = eye.whites.data.map { Float($0) / 255 }
        var out = [SIMD3<Float>](repeating: .zero, count: n)
        if light > 0 || colour > 0 {
            let inside = (0..<n).filter { iris[$0] > 0.7 }.map { y[$0] }.sorted()
            // The upper half is the coloured ring: the lower one has the pupil and the lid's shadow.
            let ring = inside.isEmpty ? 1 : inside[inside.count * 5 / 8]
            // Fades inwards from its edge: a disc of light would look like a lens.
            let inner = FaceParts.blurred(iris, w, h, max(w / 24, 1))
            for i in 0..<n where iris[i] > 0 {
                let r = y[i] / ring
                let on = iris[i] * FaceParts.smoothstep(0.35, 0.95, inner[i]) * FaceParts.smoothstep(0.3, 0.8, r) * (1 - FaceParts.smoothstep(2, 4, r))
                // Brown is strong already: more of it soon glows red.
                let strong = 1 - c[i].min() / max(c[i].max(), 1e-6)
                out[i] += change(c[i], y[i], .one, saturation: 1 + 0.8 * colour * on * (1 - min(max(strong, 0), 1)), ev: 0.6 * light * on)
            }
        }
        if whites > 0 {
            let white0 = paper(skin)
            for i in 0..<n where white[i] > 0 {
                out[i] += pale(c[i], y[i], whites * white[i], skin, white0, grey: 0.55, ev: 0.42)
            }
        }
        if sharp > 0 {
            let logs = y.map { log2($0 + 0.002) }
            // About a fourteenth of the iris: lashes and the iris's threads, not the shape of the eye.
            let base = FaceParts.blurred(logs, w, h, max(w / 40, 1))
            let whole = (0..<n).map { min(iris[$0] + white[$0] * 1.5, 1) }
            // What is no larger than the noise of this eye stays as it is: sharpened, a dim eye would turn to grain.
            let fine = FaceParts.blurred(logs, w, h, 1)
            let small = (0..<n).filter { whole[$0] > 0.7 }.map { abs(logs[$0] - fine[$0]) }.sorted()
            let noise = small.isEmpty ? 0 : min(small[small.count / 2] / 0.6745 * 2.5, 0.12)
            let around = FaceParts.blurred(whole, w, h, max(w / 20, 1))
            for i in 0..<n {
                let u = Float(i % w) + 0.5, v = Float(i / w) + 0.5
                let edge = FaceParts.smoothstep(0, Float(w) * 0.08, min(u, Float(w) - u)) * FaceParts.smoothstep(0, Float(h) * 0.12, min(v, Float(h) - v))
                let detail = logs[i] - base[i], real = detail - min(max(detail, -noise), noise)
                let d = min(max(real * 1.6 * sharp, -0.5), 0.35)
                out[i] += SIMD3(repeating: d * FaceParts.smoothstep(0.1, 0.6, around[i]) * edge)
            }
        }
        return RetouchGains(rect: m.rect, width: w, height: h, data: out, adds: true)
    }

    static func teeth(_ m: MaskPatch, _ image: PreviewImage, skin: SIMD3<Float>, _ value: Float) -> RetouchGains? {
        guard value > 0 else { return nil }
        let c = colours(image, m), white = paper(skin)
        let out = c.indices.map { i -> SIMD3<Float> in
            m.data[i] == 0 ? .zero : pale(c[i], max(FaceParts.luminance(c[i]), 1e-6), value * Float(m.data[i]) / 255, skin, white, grey: 0.55, ev: 0.35)
        }
        return RetouchGains(rect: m.rect, width: m.width, height: m.height, data: out, adds: true)
    }

    /** Paler and a little lighter, the less so the lighter it is already beside the skin. */
    private static func pale(_ c: SIMD3<Float>, _ y: Float, _ on: Float, _ skin: SIMD3<Float>, _ white: SIMD3<Float>, grey: Float, ev: Float) -> SIMD3<Float> {
        let room = 1 - FaceParts.smoothstep(1.2, 3, y / max(FaceParts.luminance(skin), 1e-6))
        return change(c, y, white, saturation: 1 - grey * on, ev: ev * on * room)
    }

    /** [white]: what has no colour here, at the light 1. */
    private static func change(_ c: SIMD3<Float>, _ y: Float, _ white: SIMD3<Float>, saturation s: Float, ev: Float) -> SIMD3<Float> {
        let floor = y * 0.02
        func gain(_ v: Float, _ w: Float) -> Float { log2(max(y * w + (v - y * w) * s, floor) / max(v, floor)) + ev }
        return SIMD3(gain(c.x, white.x), gain(c.y, white.y), gain(c.z, white.z))
    }

    /** White paper in the light on this face, judged by its skin: under a stage's orange lamp a grey eye would look blue. */
    static func paper(_ skin: SIMD3<Float>) -> SIMD3<Float> {
        // Skin in plain light, whoever's: its colour differs far less than its lightness.
        let plain = SIMD3<Float>(1.33, 0.9, 0.7)
        let t = (skin / max(FaceParts.luminance(skin), 1e-6)) / plain
        let near = SIMD3<Float>(repeating: 1) + (t - 1) * 0.7
        // Only ever warmer than grey: fair skin says little about cold light.
        let w = near.clamped(lowerBound: SIMD3(repeating: 0.35), upperBound: SIMD3(1.8, 1.2, 1))
        return w / FaceParts.luminance(w)
    }

    /** The picture under a mask, in the mask's own pixels. */
    private static func colours(_ image: PreviewImage, _ m: MaskPatch) -> [SIMD3<Float>] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let area = PixelRect(x: Int((m.rect.minX * w).rounded()), y: Int((m.rect.minY * h).rounded()),
                             width: max(Int((m.rect.width * w).rounded()), 1), height: max(Int((m.rect.height * h).rounded()), 1))
        return FaceParts.colours(FaceCrop.cut(image, area, width: m.width, height: m.height))
    }
}
