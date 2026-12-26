import Foundation

/**
 * What the skin values of RawBoy Camera's Retouch tab do to one face. Blemishes and Under-eyes are PortraitRetouch's, as every
 * app has them. Skin even, Redness, Lines and Shine are made here, for sliders that show: 100 is plain to see, 50 looks natural,
 * and pores (the finest band) are left alone.
 *
 * They are worked out on the skin with its spots healed already, so a healed spot has no pale ring left from evening out the skin
 * around it. Values that meet in one place follow each other, each taking its share of what the one before left: together they
 * never take out more than there is.
 */
struct FaceSkin: Sendable {
    /** Numbers found on test portraits (PhotoRetouchTests.testEveryValue). */
    struct Tuning: Sendable {
        /** Shares of the bands between `sigmas` that Skin even takes out, and how far from the usual a band still counts as a patch. */
        var even: [Float] = [0, 0.55, 0.75, 0.75, 0.45]
        var evenCalm: [Float] = [3.5, 8]
        var lines: [Float] = [0.35, 0.9, 0.95, 0.75, 0]
        var lineGate: [Float] = [0.5, 2.2]
        var red: Float = 0.9
        var tint: Float = 0.6
        var shine: Float = 0.75
    }

    /** Fractions of the face's width. */
    private static let sigmas: [Float] = [0.0025, 0.0055, 0.012, 0.024, 0.048, 0.09]
    /** What Under-eyes brings to the cheek's light (PortraitRetouch.bagHollow): that much of the evening out isn't needed there. */
    private static let underEye: Float = 0.7
    /** The most the skin gets lighter or darker, in EV, and its Lab a* and b* move. */
    private static let maxEv: Float = 1
    private static let maxAb: Float = 24

    let mapW: Int
    let mapH: Int
    let x0: Int
    let y0: Int
    let w: Int
    let h: Int
    private let k: Float
    private let scene: [Float]
    private let lin: [Float]
    // PortraitRetouch's part.
    private let spotKeep: [Float]
    private let spotMask: [Float]
    private let spotRank: [Float]
    private let spotL: [Float]
    private let spotA: [Float]
    private let spotB: [Float]
    private let underL: [Float]
    private let underA: [Float]
    private let underB: [Float]
    private let underShare: [Float]
    // This one's.
    private let keep: [Float]
    private let evenL: [Float]
    private let linesL: [Float]
    /** What Skin even and Lines would both take out. */
    private let bothL: [Float]
    private let redA: [Float]
    private let redB: [Float]
    private let shineL: [Float]
    private let shineA: [Float]
    private let shineB: [Float]
    private let shineShare: [Float]
    /** Where a value has taken out all there is. */
    private let most: PortraitWeights

    init?(_ preview: PreviewImage, _ skin: SkinMask, _ t: Tuning = Tuning()) {
        guard let p = PortraitRetouch.analyze(preview, skin), !Task.isCancelled else { return nil }
        let w = p.w, h = p.h, n = w * h
        (mapW, mapH, x0, y0, self.w, self.h, k, scene, lin) = (p.mapW, p.mapH, p.x0, p.y0, w, h, p.k, p.scene, p.lin)
        (spotKeep, spotMask, spotRank, spotL, spotA, spotB) = (p.coreKeep, p.spotMask, p.spotRank, p.spotL, p.spotA, p.spotB)
        (underL, underA, underB) = (p.underEyeL, p.underEyeA, p.underEyeB)
        most = PortraitWeights(blemishes: 150, skinEven: 100 / (t.even.max() ?? 1), redness: 100 / t.red, underEye: 150,
                               lines: 100 / (t.lines.max() ?? 1), shine: 100 / t.shine)

        let mesh = skin.meshes.first { $0.count >= 478 * 2 }
        var fw = mesh.map { PortraitRetouch.meshExtentPx($0, Float(p.mapW), Float(p.mapH)) } ?? 0
        if fw <= 0 { fw = skin.faces.map { PortraitRetouch.faceExtentPx($0, Float(p.mapW), Float(p.mapH)) }.max() ?? 0 }
        if fw <= 0 { fw = skin.faceDiameterPx * Float(p.mapW) / Float(preview.fullWidth) }
        let mask = PortraitRetouch.resizeRegion(skin.data, skin.width, skin.height, Float(p.mapW), Float(p.mapH), x0, y0, w, h)

        // The skin with its spots healed.
        var L = [Float](repeating: 0, count: n), A = L, B = L
        Self.rows(h, &L, &A, &B) { y, L, A, B in
            for i in (y * w)..<((y + 1) * w) {
                let (r, g, b) = (p.lin[i * 3], p.lin[i * 3 + 1], p.lin[i * 3 + 2]), lab = PortraitRetouch.toLab(r, g, b), on = p.spotMask[i] * p.coreKeep[i]
                L[i] = log2(0.2126 * r + 0.7152 * g + 0.0722 * b + 1e-3) + on * p.spotL[i]
                A[i] = lab.1 + on * p.spotA[i]
                B[i] = lab.2 + on * p.spotB[i]
            }
        }
        let S = mask.map { PortraitRetouch.smoothstep(0.35, 0.75, $0) }
        let weight = S.map { max($0, 1e-3) }
        /** Gaussians over the skin alone, all at once. */
        func blurs(_ jobs: [([Float], Float)], by weight: [Float]) -> [[Float]] {
            Self.all(jobs.count) { j in
                let (x, s) = jobs[j]
                var num = x
                for i in 0..<n { num[i] *= weight[i] }
                num = PortraitRetouch.gauss(num, w, h, s * fw)
                let below = PortraitRetouch.gauss(weight, w, h, s * fw)
                for i in 0..<n { num[i] /= max(below[i], 1e-4) }
                return num
            }
        }
        let b = blurs(Self.sigmas.map { (L, $0) } + [(A, 0.0025), (A, 0.012), (B, 0.012), (A, 0.028)], by: weight)
        if Task.isCancelled { return nil }
        let bands = Self.all(5) { PortraitRetouch.sub(b[$0], b[$0 + 1]) }
        let (aFine, aMid, bMid, aSpot) = (b[6], b[7], b[8], b[9])

        // The face's plain skin: what is usual is measured there. A crease judged against its own surroundings raises the bar for itself.
        let solid = S.map { $0 > 0.5 ? Float(1) : 0 }
        let made = Self.all(3) { j -> [Float] in
            switch j {
            case 0: return PortraitRetouch.gauss(PortraitRetouch.minFilter(solid, w, h, Int(0.03 * fw)), w, h, 0.03 * fw)
            case 1: return PortraitRetouch.gauss(PortraitRetouch.minFilter(S, w, h, max(1, Int(0.009 * fw))), w, h, 0.01 * fw)
            default:
                var dark = [Float](repeating: 0, count: n)
                for i in 0..<n {
                    // Dark and brown; a scab or a pimple is red.
                    dark[i] = PortraitRetouch.smoothstep(0.5, 0.85, -(b[0][i] - b[2][i])) * (1 - PortraitRetouch.smoothstep(5, 10, aFine[i] - aSpot[i]))
                }
                return PortraitRetouch.gauss(dark, w, h, 0.006 * fw)
            }
        }
        let (inner, core, mole) = (made[0], made[1], made[2])
        var plain = (0..<n).filter { inner[$0] > 0.9 }
        if plain.count < 64 { plain = (0..<n).filter { S[$0] > 0.5 } }
        guard !plain.isEmpty else { return nil }
        plain = stride(from: 0, to: plain.count, by: max(plain.count / 20_000, 1)).map { plain[$0] }
        func median(_ of: (Int) -> Float) -> Float { plain.map(of).sorted()[plain.count / 2] }

        var keep = [Float](repeating: 0, count: n)
        for i in 0..<n {
            // Ink isn't skin, and a sharp dark mole is the person's own.
            let ink = PortraitRetouch.smoothstep(3, 8, aSpot[i] - aFine[i])
            keep[i] = min(1, max(0, core[i])) * (1 - ink) * (1 - min(1, max(0, mole[i] * 2)))
        }

        var under = [Float](repeating: 0, count: n), creases = under
        if let mesh {
            func pt(_ i: Int) -> (Float, Float) { (mesh[i * 2] * Float(p.mapW) - Float(p.x0), mesh[i * 2 + 1] * Float(p.mapH) - Float(p.y0)) }
            let f = PortraitRetouch.meshFrame(pt, fw)
            under = PortraitRetouch.meshBelowEyesMask(pt, f, 0.032, 0.14, w, h)
            creases = PortraitRetouch.meshLinesMask(pt, f, w, h)
            // The whole forehead: its creases run from temple to temple.
            var forehead = [Float](repeating: 0, count: n)
            let c = (pt(151).0 - f.dx * 0.06 * fw, pt(151).1 - f.dy * 0.06 * fw)
            PortraitRetouch.fillCapsule(&forehead, w, h, (c.0 - f.rx * 0.25 * fw, c.1 - f.ry * 0.25 * fw), (c.0 + f.rx * 0.25 * fw, c.1 + f.ry * 0.25 * fw), 0.17 * fw)
            PortraitRetouch.maxInto(&creases, PortraitRetouch.gauss(forehead, w, h, 0.04 * fw))
        }
        if Task.isCancelled { return nil }

        let spreads = bands.map { band in max(median { abs(band[$0]) } / 0.6745, 0.006) }
        var evenL = [Float](repeating: 0, count: n), linesL = evenL, bothL = evenL
        // Where light turns to shadow, half the change stays: taking it out would bend the light.
        var turn = [Float](repeating: 0, count: n)
        for i in 0..<n { turn[i] = PortraitRetouch.smoothstep(3, 7, max(abs(bands[4][i]) / spreads[4], abs(bands[3][i]) / spreads[3])) }
        turn = PortraitRetouch.gauss(turn, w, h, 0.02 * fw)
        for j in 0..<5 {
            // On a small face the first bands are all the detail there is.
            let seen = PortraitRetouch.smoothstep(0.5, 1.5, Self.sigmas[j] * fw)
            for i in 0..<n {
                let d = bands[j][i], z = d / spreads[j]
                // The light on a face and the edge of a shadow are its shape, not patches.
                let e = t.even[j] * seen * (1 - PortraitRetouch.smoothstep(t.evenCalm[0], t.evenCalm[1], abs(z))) * inner[i] * (1 - 0.7 * turn[i])
                evenL[i] -= d * e
                guard creases[i] > 0 else { continue }
                let gate = PortraitRetouch.smoothstep(t.lineGate[0], t.lineGate[1], -z) + 0.5 * PortraitRetouch.smoothstep(t.lineGate[0], t.lineGate[1], z)
                let l = t.lines[j] * seen * creases[i] * (1 - 0.6 * turn[i]) * gate
                linesL[i] -= d * l
                bothL[i] -= d * e * l
            }
        }

        // The colour of the face as a whole, as it would be in the same light: the edge of a shadow is no redness.
        let level = b[2].map { exp2($0 / 3) }
        let evenA = (0..<n).map { aMid[$0] / level[$0] }, evenB = (0..<n).map { bMid[$0] / level[$0] }
        let around = blurs([(evenA, 0.12), (evenB, 0.12)], by: weight)
        let faceA = median { evenA[$0] }
        var redA = [Float](repeating: 0, count: n), redB = redA
        for i in 0..<n {
            let da = (evenA[i] - 0.5 * (around[0][i] + faceA)) * level[i], db = (evenB[i] - around[1][i]) * level[i]
            redA[i] = -da * (da > 0 ? t.red : t.red * 0.5) * (0.35 + 0.65 * inner[i])
            redB[i] = -db * t.tint * (0.35 + 0.65 * inner[i])
        }

        // Skin's colour grows with its light; where it doesn't, that is the lamp's reflection. As a whole, not pore by pore.
        let faceC = median { hypot(evenA[$0], evenB[$0]) }
        var glare = [Float](repeating: 0, count: n), clean = weight
        for i in 0..<n { glare[i] = 1 - PortraitRetouch.smoothstep(0.68, 0.95, hypot(evenA[i], evenB[i]) / max(faceC, 1e-3)) }
        glare = PortraitRetouch.gauss(glare, w, h, 0.01 * fw)
        for i in 0..<n { clean[i] *= max(1 - glare[i], 1e-3) }
        let dull = blurs([(b[1], 0.12), (aMid, 0.12), (bMid, 0.12)], by: clean)
        var shineL = [Float](repeating: 0, count: n), shineA = shineL, shineB = shineL, shineShare = shineL, underShare = shineL
        for i in 0..<n {
            underShare[i] = under[i] * Self.underEye
            let over = b[1][i] - dull[0][i]
            guard over > 0, glare[i] > 0 else { continue }
            let on = glare[i] * PortraitRetouch.smoothstep(0.05, 0.3, over) * t.shine
            shineShare[i] = on
            shineL[i] = -over * on
            shineA[i] = (dull[1][i] - aMid[i]) * on * 0.6
            shineB[i] = (dull[2][i] - bMid[i]) * on * 0.6
        }
        (self.keep, self.evenL, self.linesL, self.bothL, self.redA, self.redB) = (keep, evenL, linesL, bothL, redA, redB)
        (self.shineL, self.shineA, self.shineB, self.shineShare, self.underShare) = (shineL, shineA, shineB, shineShare, underShare)
    }

    /** log2 gains of linear Rec.2020 for the [w] x [h] pixels of the skin's area, worked out on all cores; nil when there are none. */
    func gains(_ weights: PortraitWeights) -> [SIMD3<Float>]? {
        guard weights.isActive else { return nil }
        func share(_ v: Float, _ most: Float) -> Float { min(most, max(0, v)) / 100 }
        let s = Shares(b: share(weights.blemishes, most.blemishes), e: share(weights.skinEven, most.skinEven), r: share(weights.redness, most.redness),
                       u: share(weights.underEye, most.underEye), l: share(weights.lines, most.lines), s: share(weights.shine, most.shine))
        var out = [SIMD3<Float>](repeating: .zero, count: w * h)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for i in (y * w)..<((y + 1) * w) { out[i] = gain(i, s) }
            }
        }
        return out
    }

    private struct Shares { let b, e, r, u, l, s: Float }

    @inline(__always)
    private func gain(_ i: Int, _ t: Shares) -> SIMD3<Float> {
        let own = keep[i], theirs = spotKeep[i]
        guard own > 1e-4 || theirs > 1e-4 else { return .zero }
        let sp = PortraitRetouch.spotWeight(t.b, spotMask[i], spotRank[i]) * theirs
        // First what is left after the shine is gone, then after the bag under the eye is.
        let dull: Float = 1 - min(1, t.s * shineShare[i]), clear: Float = 1 - min(1, t.u * underShare[i] * theirs)
        let calm: Float = t.e * evenL[i] + t.l * linesL[i] - t.e * t.l * bothL[i]
        let dL: Float = sp * spotL[i] + clear * own * (dull * calm + t.s * shineL[i]) + t.u * theirs * underL[i]
        let dA: Float = sp * spotA[i] + clear * own * (dull * t.r * redA[i] + t.s * shineA[i]) + t.u * theirs * underA[i]
        let dB: Float = sp * spotB[i] + clear * own * (dull * t.r * redB[i] + t.s * shineB[i]) + t.u * theirs * underB[i]
        let el = min(Self.maxEv, max(-Self.maxEv, dL)), ea = min(Self.maxAb, max(-Self.maxAb, dA)), eb = min(Self.maxAb, max(-Self.maxAb, dB))
        if abs(el) < 1e-4 && abs(ea) < 1e-3 && abs(eb) < 1e-3 { return .zero }
        return PortraitRetouch.gains(lin: (lin[i * 3], lin[i * 3 + 1], lin[i * 3 + 2]), scene: (scene[i * 3], scene[i * 3 + 1], scene[i * 3 + 2]), k, el, ea, eb)
    }

    /** [make] for 0..<[count] on all cores. */
    private static func all(_ count: Int, _ make: @Sendable (Int) -> [Float]) -> [[Float]] {
        var out = [[Float]](repeating: [], count: count)
        out.withUnsafeMutableBufferPointer { p in
            nonisolated(unsafe) let to = p.baseAddress!
            DispatchQueue.concurrentPerform(iterations: count) { to[$0] = make($0) }
        }
        return out
    }

    private typealias Plane = UnsafeMutablePointer<Float>

    /** Every row on some core; a row writes only its own pixels. */
    private static func rows(_ h: Int, _ a: inout [Float], _ b: inout [Float], _ c: inout [Float], _ row: @Sendable (Int, Plane, Plane, Plane) -> Void) {
        a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in c.withUnsafeMutableBufferPointer { c in
            nonisolated(unsafe) let (a, b, c) = (a.baseAddress!, b.baseAddress!, c.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { row($0, a, b, c) }
        } } }
    }
}
