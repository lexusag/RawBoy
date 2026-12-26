import CoreGraphics
import Foundation
import RawBoyEngine

/** A small 8-bit mask and the part of the picture it covers (fractions of the decoded picture, y down). */
struct MaskPatch: Equatable, Sendable {
    let rect: CGRect
    let width: Int
    let height: Int
    var data: [UInt8]
}

/** What one face's settings act on. A part that can't be told in the photo is nil, and its sliders have nothing to do. */
struct FaceMasks: Sendable {
    struct Eye: Equatable, Sendable {
        var whites: MaskPatch
        var iris: MaskPatch
    }

    let id: Int
    /**
     * This face's skin only: no neck, no other faces; eyes, brows, lips and nostrils are left out. Without a `mesh` that
     * is only a guess from the pixels (FaceParts.careful).
     */
    let skin: MaskPatch
    /** Up to two: a closed, covered or turned away eye is missing. */
    let eyes: [Eye]
    /** nil: the mouth is closed. */
    let teeth: MaskPatch?
    /** MediaPipe's 478 points, x and y in fractions of the picture; empty when it found none (a profile). */
    let mesh: [Float]
    /** The skin's middle colour, linear. */
    let tone: SIMD3<Float>
    /** Smoothing scale and size of the face in full-resolution pixels, as SkinMask has them. */
    let sigmaPx: Float
    let faceDiameterPx: Float

    var byteCount: Int {
        let patches = [skin] + eyes.flatMap { [$0.whites, $0.iris] } + (teeth.map { [$0] } ?? [])
        return patches.reduce(0) { $0 + $1.data.count } + mesh.count * 4
    }

    /**
     * This face as the engine's SkinMask over `skin.rect` alone, for PortraitRetouch.analyze with the same cut of the
     * preview (FaceCrop.cut): blemishes, skin even, redness and the rest are the engine's, one face at a time.
     */
    func engineMask() -> SkinMask {
        let data = skin.data.map { Float($0) / 255 }
        let r = skin.rect
        var points = mesh
        for i in stride(from: 0, to: points.count, by: 2) {
            points[i] = (points[i] - Float(r.minX)) / Float(r.width)
            points[i + 1] = (points[i + 1] - Float(r.minY)) / Float(r.height)
        }
        return SkinMask(width: skin.width, height: skin.height, data: data, sigmaPx: sigmaPx,
                        hasSkin: skin.data.contains { $0 > 127 }, faceDiameterPx: faceDiameterPx, face: data,
                        faces: FaceShape(mesh: points).map { [$0] } ?? [], meshes: points.isEmpty ? [] : [points])
    }
}

/** Cutting a face out of the preview. */
enum FaceCrop {
    /** Side of the cut / long side of the detector's box: the model wants some hair and neck around the face. */
    static let margin: CGFloat = 2.15

    /** The square around a face in pixels of a [w] x [h] picture, moved, never squeezed, to stay inside it. */
    static func square(_ place: FacePlace, _ w: Int, _ h: Int) -> PixelRect {
        let box = place.box, up = place.up
        let bw = box.width * CGFloat(w), bh = box.height * CGFloat(h)
        let span = max(bw, bh)
        let side = min(max(Int((span * margin).rounded()), 16), min(w, h))
        // A little higher than the box, which starts at the brows: the forehead belongs to the face.
        let x = box.midX * CGFloat(w) + 0.08 * span * CGFloat(up.x) - CGFloat(side) / 2
        let y = box.midY * CGFloat(h) + 0.08 * span * CGFloat(up.y) - CGFloat(side) / 2
        return PixelRect(x: min(max(Int(x.rounded()), 0), w - side), y: min(max(Int(y.rounded()), 0), h - side),
                         width: side, height: side)
    }

    static func fractions(_ r: PixelRect, _ w: Int, _ h: Int) -> CGRect {
        CGRect(x: CGFloat(r.x) / CGFloat(w), y: CGFloat(r.y) / CGFloat(h),
               width: CGFloat(r.width) / CGFloat(w), height: CGFloat(r.height) / CGFloat(h))
    }

    /** A square map of [side] with [channels] values a pixel, turned clockwise by [turns] quarters. */
    static func turned<T>(_ v: [T], _ side: Int, channels: Int = 1, _ turns: Int) -> [T] {
        guard turns % 4 != 0 else { return v }
        let end = side - 1
        var out = v
        for y in 0..<side {
            for x in 0..<side {
                let (sx, sy) = turns % 4 == 1 ? (y, end - x) : turns % 4 == 2 ? (end - x, end - y) : (end - y, x)
                for c in 0..<channels { out[(y * side + x) * channels + c] = v[(sy * side + sx) * channels + c] }
            }
        }
        return out
    }

    /** The same turn for points: x and y in fractions of the square. */
    static func turned(points: [Float], _ turns: Int) -> [Float] {
        var out = points
        for i in stride(from: 0, to: points.count, by: 2) {
            let x = points[i], y = points[i + 1]
            (out[i], out[i + 1]) = turns % 4 == 0 ? (x, y) : turns % 4 == 1 ? (1 - y, x) : turns % 4 == 2 ? (1 - x, 1 - y) : (y, 1 - x)
        }
        return out
    }

    /** [rect] of [image] resampled to [width] x [height] (a tent as wide as the step, so smaller copies don't alias). */
    static func cut(_ image: PreviewImage, _ rect: PixelRect, width: Int, height: Int) -> PreviewImage {
        let xs = weights(rect.width, width), ys = weights(rect.height, height)
        var rows = [Float](repeating: 0, count: width * rect.height * 3)
        var out = [UInt16](repeating: 0, count: width * height * 3)
        image.pixels.withUnsafeBufferPointer { src in
            rows.withUnsafeMutableBufferPointer { rows in
                for y in 0..<rect.height {
                    let line = ((rect.y + y) * image.width + rect.x) * 3
                    for x in 0..<width {
                        var r: Float = 0, g: Float = 0, b: Float = 0
                        for (k, w) in xs[x].weights.enumerated() {
                            let i = line + (xs[x].first + k) * 3
                            r += w * Float(Float16(bitPattern: src[i]))
                            g += w * Float(Float16(bitPattern: src[i + 1]))
                            b += w * Float(Float16(bitPattern: src[i + 2]))
                        }
                        let o = (y * width + x) * 3
                        rows[o] = r
                        rows[o + 1] = g
                        rows[o + 2] = b
                    }
                }
                out.withUnsafeMutableBufferPointer { out in
                    for y in 0..<height {
                        for x in 0..<(width * 3) {
                            var v: Float = 0
                            for (k, w) in ys[y].weights.enumerated() { v += w * rows[(ys[y].first + k) * width * 3 + x] }
                            out[y * width * 3 + x] = Float16(v).bitPattern
                        }
                    }
                }
            }
        }
        let scale = Double(image.fullWidth) / Double(image.width)
        return PreviewImage(width: width, height: height, pixels: out, fullWidth: Int((Double(rect.width) * scale).rounded()),
                            fullHeight: Int((Double(rect.height) * scale).rounded()))
    }

    private static func weights(_ from: Int, _ to: Int) -> [(first: Int, weights: [Float])] {
        let step = Float(from) / Float(to), reach = max(step, 1)
        return (0..<to).map { i in
            let c = (Float(i) + 0.5) * step - 0.5
            let first = max(Int((c - reach).rounded(.up)), 0), last = min(Int((c + reach).rounded(.down)), from - 1)
            var w = (first...max(first, last)).map { max(1 - abs(Float($0) - c) / reach, 0) }
            let sum = w.reduce(0, +)
            if sum > 0 { for k in w.indices { w[k] /= sum } } else { w[0] = 1 }
            return (first, w)
        }
    }
}

/** From a face's points and pixels to its masks. Pure, so that it can be tested without a model. */
enum FaceParts {
    // Points of MediaPipe's face mesh, each outline in order around the shape.
    static let rightEye = [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246]
    static let leftEye = [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466]
    static let innerLips = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95]
    /** Centre and four points on the rim of each iris. */
    static let irises = [[468, 469, 470, 471, 472], [473, 474, 475, 476, 477]]

    /** Below these gaps (of the shape's width) an eye or a mouth counts as closed. */
    static let closedEye: Float = 0.12
    static let closedMouth: Float = 0.085
    /** Smaller than this in the preview there is nothing to work on. */
    static let smallestEye: Float = 6

    typealias Point = SIMD2<Float>

    // MARK: - Whose skin

    /** How far [p] is from a face, 1 at about its outline; both in the same pixels. */
    static func distance(_ p: Point, _ face: FacePlace) -> Float {
        // The detector's box ends at the brows; the face goes on above it.
        let box = face.box, size = Point(Float(box.width), Float(box.height))
        let half = size * (face.turns % 2 == 0 ? Point(0.5, 0.65) : Point(0.65, 0.5))
        let centre = Point(Float(box.midX), Float(box.midY)) + face.up * size * 0.12
        let d = (p - centre) / half
        return (d * d).sum().squareRoot()
    }

    /** 1 on the skin of [face], 0 on that of [others]; between two faces the shares add up to 1. */
    static func share(_ p: Point, _ face: FacePlace, others: [FacePlace]) -> Float {
        let own = distance(p, face)
        var share = 1 - smoothstep(1.5, 1.8, own)
        for o in others where share > 0 { share *= smoothstep(-0.08, 0.08, distance(p, o) - own) }
        return share
    }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: - Shapes

    static func points(_ mesh: [Float], _ indices: [Int], _ w: Int, _ h: Int) -> [Point] {
        indices.map { Point(mesh[$0 * 2] * Float(w), mesh[$0 * 2 + 1] * Float(h)) }
    }

    /** The gap between the lids or lips of a closed [outline] in its middle, as a share of its width. */
    static func openness(_ outline: [Point]) -> Float {
        let n = outline.count, half = n / 2, width = length(outline[half] - outline[0])
        guard width > 0 else { return 0 }
        let middle = (half / 2 - 1)...(half / 2 + 1)
        var sum: Float = 0
        for i in middle { sum += length(outline[i] - outline[n - i]) }
        return sum / Float(middle.count) / width
    }

    /** Coverage (smooth edges) of the closed [outline] in a [w] x [h] map laid over [area]. */
    static func fill(_ outline: [Point], in area: CGRect, _ w: Int, _ h: Int) -> [UInt8] {
        draw(in: area, w, h) { $0.addLines(between: outline.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }); $0.closePath() }
    }

    static func disc(_ centre: Point, _ radius: Float, in area: CGRect, _ w: Int, _ h: Int) -> [UInt8] {
        draw(in: area, w, h) {
            $0.addEllipse(in: CGRect(x: CGFloat(centre.x - radius), y: CGFloat(centre.y - radius),
                                     width: CGFloat(2 * radius), height: CGFloat(2 * radius)))
        }
    }

    private static func draw(in area: CGRect, _ w: Int, _ h: Int, _ path: (CGContext) -> Void) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: w * h)
        data.withUnsafeMutableBytes { bytes in
            guard let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            // Row 0 is the top of the picture.
            c.translateBy(x: 0, y: CGFloat(h))
            c.scaleBy(x: CGFloat(w) / area.width, y: -CGFloat(h) / area.height)
            c.translateBy(x: -area.minX, y: -area.minY)
            c.setFillColor(gray: 1, alpha: 1)
            path(c)
            c.fillPath()
        }
        return data
    }

    // MARK: - The face in its cut

    /** Of the [meshes] (fractions of a [side] px cut) the one that lies on [box] (pixels): a neighbour may be in the cut too. */
    static func mesh(of box: CGRect, in meshes: [[Float]], _ side: Int) -> [Float]? {
        let span = Float(max(box.width, box.height)), centre = Point(Float(box.midX), Float(box.midY))
        let near = meshes.filter { $0.count >= 478 * 2 }.map { m -> (mesh: [Float], off: Float) in
            let p = points(m, Array(0..<468), side, side)
            let lo = Point(p.map(\.x).min()!, p.map(\.y).min()!), hi = Point(p.map(\.x).max()!, p.map(\.y).max()!)
            return (m, length((lo + hi) / 2 - centre) / span)
        }.min { $0.off < $1.off }
        return near.flatMap { $0.off < 0.4 ? $0.mesh : nil }
    }

    /** The median linear colour under [mask]. */
    static func tone(_ mask: [UInt8], _ cut: PreviewImage) -> SIMD3<Float> {
        let c = colours(cut)
        let on = mask.indices.filter { mask[$0] > 200 }
        guard !on.isEmpty else { return .one }
        func median(_ v: [Float]) -> Float { v.sorted()[v.count / 2] }
        return SIMD3(median(on.map { c[$0].x }), median(on.map { c[$0].y }), median(on.map { c[$0].z }))
    }

    /**
     * The model's own exposure puts the average of the cut at middle grey, so a lit face on a dark stage burns out. There
     * the dark is lifted until the face at [box] (pixels) comes out right; other cuts stay as they are.
     */
    static func balanced(_ cut: PreviewImage, _ box: CGRect) -> PreviewImage {
        let c = colours(cut)
        let light = c.map { max(luminance($0), 1e-5) }
        let inside = box.insetBy(dx: box.width * 0.2, dy: box.height * 0.2)
        let face = light.indices.filter { inside.contains(CGPoint(x: $0 % cut.width, y: $0 / cut.width)) }.map { light[$0] }.sorted()
        guard !face.isEmpty else { return cut }
        let key = face[face.count / 2]
        let mean = Float(exp(light.reduce(0.0) { $0 + Double(logf($1)) } / Double(light.count)))
        guard key > 4 * mean else { return cut }
        var pixels = cut.pixels
        for i in light.indices where light[i] < key / 4 {
            for ch in 0..<3 { pixels[i * 3 + ch] = Float16(c[i][ch] + key / 4 - light[i]).bitPattern }
        }
        return PreviewImage(width: cut.width, height: cut.height, pixels: pixels, fullWidth: cut.fullWidth, fullHeight: cut.fullHeight)
    }

    /**
     * [mask] of a face nobody could give points for (a profile), without what isn't plain skin: lashes, brows, nostrils and
     * hair edges stand out from the skin around them far more than any blemish, lips are redder. Retouch fades out before
     * them. [size]: the face's in pixels of the cut.
     */
    static func careful(_ mask: [UInt8], _ cut: PreviewImage, tone: SIMD3<Float>, size: Float) -> [UInt8] {
        let w = cut.width, h = cut.height, c = colours(cut)
        let light = c.map { log2(max(luminance($0), 1e-5)) }
        let fine = blurred(light, w, h, max(Int(size * 0.012), 1)), wide = blurred(light, w, h, max(Int(size * 0.07), 2))
        let skinRed = tone.x / max(tone.y, 1e-5)
        var other = [Float](repeating: 0, count: w * h)
        for i in other.indices {
            let red = c[i].x / max(c[i].y, 1e-5) / max(skinRed, 1e-5)
            other[i] = max(smoothstep(0.3, 0.7, abs(fine[i] - wide[i])), smoothstep(1.12, 1.3, red))
        }
        // Spread and softened, so that the retouch ends before the lid and not on it.
        let spread = blurred(other, w, h, max(Int(size * 0.035), 1))
        return mask.indices.map { UInt8(Float(mask[$0]) * (1 - smoothstep(0.1, 0.4, spread[$0])) + 0.5) }
    }

    /**
     * How much of a beard is at each pixel of [cut], 0...1; nil for a face without one. The model takes a beard for skin. Hair is
     * full of fine light and dark and mostly darker than the cheeks: both are measured against the upper face, and looked for only
     * where beards grow. [mesh]: fractions of the cut, [mask]: the face's skin.
     */
    static func beard(_ mask: [UInt8], _ cut: PreviewImage, mesh: [Float]) -> [Float]? {
        guard mesh.count >= 478 * 2 else { return nil }
        let w = cut.width, h = cut.height
        func at(_ i: Int) -> Point { Point(mesh[i * 2] * Float(w), mesh[i * 2 + 1] * Float(h)) }
        // Across the eyes and down to the chin, in face widths.
        let size = max(length(at(454) - at(234)), length(at(152) - at(10)) * 0.75)
        guard size >= 60 else { return nil }
        let across = (at(263) - at(33)) / max(length(at(263) - at(33)), 1e-3)
        var down = Point(-across.y, across.x)
        if (down * (at(152) - at(9))).sum() < 0 { down = -down }
        let nose = at(2), eyes = (at(33) + at(263)) / 2, middle = (at(234) + at(454)) / 2, half = max(length(at(454) - at(234)) / 2, size * 0.3)
        let light = colours(cut).map { log2(max(luminance($0), 1e-5)) }
        func soft(_ v: [Float], _ s: Float) -> [Float] { blurred(v, w, h, max(Int((size * s).rounded()), 1)) }
        // A small face has no more than its own pixels to tell the hair by.
        let near = Int((size * 0.003).rounded()), far = max(Int((size * 0.012).rounded()), near + 1)
        let fine = near > 0 ? blurred(light, w, h, near) : light, wide = blurred(light, w, h, far), on = mask.map { Float($0) / 255 }
        // Only within the skin: its edge is no hair.
        let inside = soft(on, 0.018).map { max($0, 1e-3) }
        let e = soft(light.indices.map { abs(fine[$0] - wide[$0]) * on[$0] }, 0.018), l = soft(light.indices.map { light[$0] * on[$0] }, 0.018)
        var grows = [Float](repeating: 0, count: w * h)
        var plainRough: [Float] = [], plainLight: [Float] = []
        for i in light.indices where mask[i] > 25 {
            let p = Point(Float(i % w) + 0.5, Float(i / w) + 0.5)
            let below = ((p - nose) * down).sum() / size, side = abs(((p - middle) * across).sum()) / half, underEyes = ((p - eyes) * down).sum() / size
            grows[i] = max(smoothstep(-0.02, 0.03, below), smoothstep(0.72, 0.85, side) * smoothstep(0, 0.08, underEyes))
            if mask[i] > 200, inside[i] > 0.85, below < -0.05, side < 0.7 {
                plainRough.append(e[i] / inside[i])
                plainLight.append(l[i] / inside[i])
            }
        }
        guard plainRough.count > 200 else { return nil }
        let usual = max(plainRough.sorted()[plainRough.count / 2], 0.008), lit = plainLight.sorted()[plainLight.count / 2]
        var hair = [Float](repeating: 0, count: w * h), room: Float = 0, sum: Float = 0
        for i in light.indices where grows[i] > 0 {
            let r = e[i] / inside[i] / usual, dark = lit - l[i] / inside[i]
            hair[i] = grows[i] * max(smoothstep(2.3, 4, r), smoothstep(1.3, 2.2, r) * smoothstep(0.3, 0.9, dark))
            room += grows[i] * on[i]
            sum += hair[i] * on[i]
        }
        // A crease or the edge of a shadow is rough too, but not a good part of the lower face.
        let there = smoothstep(0.16, 0.28, sum / max(room, 1))
        guard there > 0 else { return nil }
        let spread = soft(hair, 0.02)
        return spread.map { smoothstep(0.2, 0.6, $0) * there }
    }

    /** Two box means of [r] pixels to each side, close to a Gaussian; the edge repeats. */
    static func blurred(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        func pass(_ v: [Float], step: Int, line: Int, _ n: Int, _ lines: Int) -> [Float] {
            var out = v
            for l in 0..<lines {
                func at(_ i: Int) -> Float { v[l * line + min(max(i, 0), n - 1) * step] }
                var sum: Float = 0
                for i in -r...r { sum += at(i) }
                for i in 0..<n {
                    out[l * line + i * step] = sum / Float(2 * r + 1)
                    sum += at(i + r + 1) - at(i - r)
                }
            }
            return out
        }
        var out = v
        for _ in 0..<2 { out = pass(pass(out, step: 1, line: w, w, h), step: w, line: 1, h, w) }
        return out
    }

    // MARK: - Eyes and teeth

    /** The open eyes of the face with [mesh]; [tone]: the linear colour of its [skin], to tell the whites from the lids. */
    static func eyes(_ mesh: [Float], _ image: PreviewImage, skin: MaskPatch, tone: SIMD3<Float>) -> [FaceMasks.Eye] {
        guard mesh.count >= 478 * 2 else { return [] }
        let rings = irises.map { points(mesh, $0, image.width, image.height) }
        return [rightEye, leftEye].compactMap { indices in
            let outline = points(mesh, indices, image.width, image.height)
            guard length(outline[8] - outline[0]) >= smallestEye, openness(outline) >= closedEye,
                  !covered(outline, skin, image.width, image.height) else { return nil }
            let middle = outline.reduce(.zero, +) / Float(outline.count)
            let ring = rings.min { length($0[0] - middle) < length($1[0] - middle) }!
            let radius = ring.dropFirst().reduce(0) { $0 + length($1 - ring[0]) } / 4
            let (area, w, h) = field(outline, image)
            let opening = fill(outline, in: area.cgRect, w, h)
            let iris = disc(ring[0], radius, in: area.cgRect, w, h)
            let rim = disc(ring[0], radius * 1.08, in: area.cgRect, w, h)
            let pixels = colours(FaceCrop.cut(image, area, width: w, height: h))
            var whites = [UInt8](repeating: 0, count: w * h), coloured = whites
            let white = soft(pixels.map { whiteness($0, skin: tone) }, w, h)
            for i in opening.indices {
                let o = Float(opening[i]) / 255
                whites[i] = UInt8(o * (1 - Float(rim[i]) / 255) * white[i] * 255 + 0.5)
                coloured[i] = UInt8(o * Float(iris[i]) + 0.5)
            }
            let rect = FaceCrop.fractions(area, image.width, image.height)
            return FaceMasks.Eye(whites: MaskPatch(rect: rect, width: w, height: h, data: whites),
                                 iris: MaskPatch(rect: rect, width: w, height: h, data: coloured))
        }
    }

    static func teeth(_ mesh: [Float], _ image: PreviewImage, tone: SIMD3<Float>) -> MaskPatch? {
        guard mesh.count >= 478 * 2 else { return nil }
        let outline = points(mesh, innerLips, image.width, image.height)
        guard length(outline[10] - outline[0]) >= smallestEye, openness(outline) >= closedMouth else { return nil }
        let (area, w, h) = field(outline, image)
        let mouth = fill(outline, in: area.cgRect, w, h)
        let pixels = colours(FaceCrop.cut(image, area, width: w, height: h))
        var data = mouth
        let white = soft(pixels.map { whiteness($0, skin: tone) }, w, h)
        for i in mouth.indices { data[i] = UInt8(Float(mouth[i]) * white[i] + 0.5) }
        // An open mouth without teeth to see, or something in front of it.
        let teeth: Int = data.reduce(0) { $0 + Int($1) }, open: Int = mouth.reduce(0) { $0 + Int($1) }
        guard teeth * 3 > open else { return nil }
        return MaskPatch(rect: FaceCrop.fractions(area, image.width, image.height), width: w, height: h, data: data)
    }

    /**
     * 1 where a colour in the eye or mouth can be white in the light the [skin] is in: not as red as lips, lids, tongue and
     * gums (measured: whites and teeth 0.8-1.0 of the skin's red to green, lips 1.0-1.2), and not a dark gap or a lash.
     */
    static func whiteness(_ c: SIMD3<Float>, skin: SIMD3<Float>) -> Float {
        let red = (c.x / max(c.y, 1e-5)) / max(skin.x / max(skin.y, 1e-5), 1e-5)
        let light = luminance(c) / max(luminance(skin), 1e-5)
        return (1 - smoothstep(1.02, 1.2, red)) * smoothstep(0.1, 0.3, light)
    }

    /** A mean over a small window, so that noise doesn't make holes. */
    static func soft(_ v: [Float], _ w: Int, _ h: Int) -> [Float] {
        let r = max(max(w, h) / 80, 1)
        func pass(_ v: [Float], step: Int, line: Int, _ n: Int, _ lines: Int) -> [Float] {
            var out = v
            for l in 0..<lines {
                for i in 0..<n {
                    let a = max(i - r, 0), b = min(i + r, n - 1)
                    var sum: Float = 0
                    for k in a...b { sum += v[l * line + k * step] }
                    out[l * line + i * step] = sum / Float(b - a + 1)
                }
            }
            return out
        }
        return pass(pass(v, step: 1, line: w, w, h), step: w, line: 1, h, w)
    }

    static func luminance(_ c: SIMD3<Float>) -> Float { (c * SIMD3(0.2627, 0.6780, 0.0593)).sum() }

    /** Whether there is no skin under the eye with [outline] (pixels of a [w] x [h] picture): sunglasses, hair or a hand. */
    static func covered(_ outline: [Point], _ skin: MaskPatch, _ w: Int, _ h: Int) -> Bool {
        let middle = outline.reduce(.zero, +) / Float(outline.count)
        let along = outline[8] - outline[0]
        var down = Point(-along.y, along.x)
        if (down * (outline[4] - middle)).sum() < 0 { down = -down }
        var sum: Float = 0
        for k in 1...7 {
            for reach: Float in [0.3, 0.4] {
                let p = outline[k] + down * reach
                let x = (CGFloat(p.x) / CGFloat(w) - skin.rect.minX) / skin.rect.width * CGFloat(skin.width)
                let y = (CGFloat(p.y) / CGFloat(h) - skin.rect.minY) / skin.rect.height * CGFloat(skin.height)
                guard x >= 0, y >= 0, Int(x) < skin.width, Int(y) < skin.height else { continue }
                sum += Float(skin.data[Int(y) * skin.width + Int(x)]) / 255
            }
        }
        // Measured: 0.82 and more with eyes in sight, ordinary glasses too; 0.54 and less behind dark ones.
        return sum / 14 < 0.68
    }

    static func length(_ v: Point) -> Float { (v * v).sum().squareRoot() }

    /** The pixels of [image] around a small shape, and the size of a map fine enough for its outline. */
    private static func field(_ outline: [Point], _ image: PreviewImage) -> (PixelRect, Int, Int) {
        let xs = outline.map(\.x), ys = outline.map(\.y)
        let pad = 0.12 * (xs.max()! - xs.min()!) + 1
        let left = Int(xs.min()! - pad), top = Int(ys.min()! - pad), right = Int(xs.max()! + pad) + 1, bottom = Int(ys.max()! + pad) + 1
        let x0 = min(max(left, 0), image.width - 2), y0 = min(max(top, 0), image.height - 2)
        let x1 = min(max(right, x0 + 2), image.width), y1 = min(max(bottom, y0 + 2), image.height)
        let area = PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        let long = max(area.width, area.height)
        let scale = Float(min(max(long * 2, 48), 256)) / Float(long)
        return (area, max(Int(Float(area.width) * scale), 1), max(Int(Float(area.height) * scale), 1))
    }

    static func colours(_ image: PreviewImage) -> [SIMD3<Float>] {
        (0..<(image.width * image.height)).map { i in
            SIMD3(Float(Float16(bitPattern: image.pixels[i * 3])), Float(Float16(bitPattern: image.pixels[i * 3 + 1])),
                  Float(Float16(bitPattern: image.pixels[i * 3 + 2])))
        }
    }
}

private extension PixelRect {
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
