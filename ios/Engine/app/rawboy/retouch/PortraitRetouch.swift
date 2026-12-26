import Foundation

/**
 * Independent Portrait Retouch controls (each 0..100), matching web's `PortraitWeights`.
 * Composed synchronously (< 5 ms) from a single cached per-photo [PortraitBasis], with zero threshold snapping
 * and zero extra GPU texture units (packed into RGBA16F `DevelopTextures.skinMask`: R = skin mask, GBA = log2 RGB gains).
 */
public struct PortraitWeights: Equatable, Sendable {
    /** Small dark/red/light skin blemishes (preserves micro-pores, sharp moles, and tattoo ink). */
    public var blemishes: Float
    /** Mid-scale luminance evening (Dodge & Burn), preserving pores and macro 3D facial form. */
    public var skinEven: Float
    /** Dedicated CIE Lab a* / b* chromatic evening: clears redness, magenta cheeks, and blotchy colour. */
    public var redness: Float
    /** Dark-circle softening + subtle cool-tint neutralization below the lower eyelids (head-roll aware). */
    public var underEye: Float
    /** Softening of anatomical lines (glabella, forehead, nasolabial, crow's feet, marionette; head-roll aware). */
    public var lines: Float
    /** Oily specular hot-spot reduction on forehead/nose/cheeks with surrounding skin chroma restoration. */
    public var shine: Float

    public init(blemishes: Float = 0, skinEven: Float = 0, redness: Float = 0,
                underEye: Float = 0, lines: Float = 0, shine: Float = 0) {
        self.blemishes = blemishes
        self.skinEven = skinEven
        self.redness = redness
        self.underEye = underEye
        self.lines = lines
        self.shine = shine
    }

    public static let zero = PortraitWeights()

    /** Each slider's share of the one Retouch slider (Auto, masks). At 40 they add up to about Reblum's Natural 40. */
    private static let master = PortraitWeights(blemishes: 1.25, skinEven: 0.9, redness: 1.1, underEye: 0.3, lines: 0.6)

    public var isActive: Bool {
        blemishes > 0 || skinEven > 0 || redness > 0 || underEye > 0 || lines > 0 || shine > 0
    }

    public static func fromMaster(_ strength: Float) -> PortraitWeights {
        let s = min(100, max(0, strength))
        return PortraitWeights(
            blemishes: min(100, s * master.blemishes),
            skinEven: s * master.skinEven,
            redness: s * master.redness,
            underEye: s * master.underEye,
            lines: s * master.lines,
            shine: 0
        )
    }

    /** Effective modular weights from [p] (combines legacy/Auto master `portraitRetouch` with independent Pro sliders). */
    public static func of(_ p: DevelopParams) -> PortraitWeights {
        let m = min(100, max(0, p.portraitRetouch))
        func c(_ v: Float) -> Float { min(100, max(0, v)) }
        return PortraitWeights(
            blemishes: c(m * master.blemishes + p.retouchBlemishes),
            skinEven: c(m * master.skinEven + p.retouchSkinEven),
            redness: c(m * master.redness + p.retouchRedness),
            underEye: c(m * master.underEye + p.retouchUnderEye),
            lines: c(m * master.lines + p.retouchLines),
            shine: c(p.retouchShine)
        )
    }
}

/**
 * Packed GPU retouch map uploaded into unit 6 (`DevelopTextures.skinMask`).
 * RGBA per pixel: r = skin mask, g/b/a = log2 gain of linear Rec.2020 R, G, B.
 */
public struct RetouchMap: @unchecked Sendable {
    public let width: Int
    public let height: Int
    /** RGBA per pixel: r = the skin mask (as SkinMask.data, resampled), g, b, a = log2 gain of linear R, G, B. */
    public let data: [Float]
    /** Effective reference strength (100 for composed modular maps; >0 for legacy `skinFix` scaling). */
    public let strength: Float
    /** The same four values as they go to the GPU, for a map made of single faces (FaceRetouchMap); [data] is empty then. */
    public let halves: [Float16]?

    public init(width: Int, height: Int, data: [Float], strength: Float) {
        self.width = width
        self.height = height
        self.data = data
        self.strength = strength
        halves = nil
    }

    /** A map used as it is, whatever the portrait sliders and mask layers say. */
    public init(width: Int, height: Int, halves: [Float16]) {
        self.width = width
        self.height = height
        self.halves = halves
        data = []
        strength = 0
    }
}

/**
 * Cached per-photo multi-band portrait analysis. Built once per photo (off the main thread), then linearly
 * composed via [PortraitRetouch.compose] in < 5 ms whenever any Portrait slider moves.
 */
public struct PortraitBasis: @unchecked Sendable {
    public let mapW: Int
    public let mapH: Int
    let x0: Int
    let y0: Int
    let w: Int
    let h: Int
    let fullMask: [Float]
    let k: Float
    let scene: [Float]
    let lin: [Float]
    let coreKeep: [Float]
    // Orthogonal full-strength (100) deltas in (log2 L, Lab a*, Lab b*) inside the skin bounding box:
    /** Where the spots are (0..1, soft edge) and how clearly each stands out (0 faint .. 1 obvious). */
    let spotMask: [Float]
    let spotRank: [Float]
    let spotL: [Float]
    let spotA: [Float]
    let spotB: [Float]
    let evenL: [Float]
    let redA: [Float]
    let redB: [Float]
    let underEyeL: [Float]
    let underEyeA: [Float]
    let underEyeB: [Float]
    let linesL: [Float]
    let shineL: [Float]
    let shineA: [Float]
    let shineB: [Float]
}

public enum PortraitRetouch {
    /** Detail bands: band k lies between Gaussians of these sigmas (fractions of the face width). */
    private static let bands: [Float] = [0.0025, 0.0055, 0.012, 0.024, 0.048, 0.09]
    /**
     * What Skin even takes of each band at 100 (half on body skin): mostly 0.25-1.2% of the face, hardly any of its shape.
     * What is finer than the first band (pores, fine hair, grain) always stays.
     */
    private static let evenGain: [Float] = [0.8, 0.8, 0.4, 0.14, 0.03]
    /** The same for Redness, in colour bands between Gaussians of these sigmas (fractions of the face width). */
    private static let colourBands: [Float] = [0.0025, 0.006, 0.028, 0.06]
    private static let colourGain: [Float] = [1, 0.4, 0.15]
    /** Where the kept core of the skin is no more than this nothing is retouched, so nothing is worked out. */
    private static let keepMin: Float = 1e-4
    /** Blurs this wide or wider are made at half size. */
    private static let halfSizeSigma: Float = 3
    /** What Under-eyes takes of the dark side of the two finest bands at 100: creases. */
    private static let creaseGain: [Float] = [0.35, 0.5]
    /** How far Under-eyes brings hollows, bulges and colour to the cheek's at 100, and how wide it looks for the cheek (face widths). */
    private static let bagHollow: Float = 0.7
    private static let bagBulge: Float = 0.35
    private static let bagColour: Float = 0.7
    private static let bagReach: Float = 0.06
    /** Spot sizes Blemishes looks for (inner and outer Gaussian, fractions of the face width). */
    private static let spotScales: [(Float, Float)] = [(0.0022, 0.0085), (0.0045, 0.018)]
    /** A spot stands out by this many local spreads; at spotObvious it is healed first. */
    private static let spotMin: Float = 2.6
    private static let spotObvious: Float = 5
    /** Larger spots (side of a square, of the face width) and ones longer than this times their width are left alone. */
    private static let spotMaxSize: Float = 0.02
    private static let spotMaxLength: Double = 3
    /** Higher work resolution (1000 px per face vs old 600 px) keeps spots & fine details crisp at 100%. */
    private static let maxFacePx: Float = 1000

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /** The shader's `uSkinFix` for legacy Portrait retouch [strength] 0..100 with [map]. */
    public static func skinFix(strength: Float, map: RetouchMap?) -> Float {
        guard let map, strength > 0, map.strength > 0 else { return 0 }
        return min(2.5, strength / map.strength)
    }

    /** Whether any of Pro's modular sliders is set (else only the master `portraitRetouch` counts). */
    public static func hasModular(_ p: DevelopParams) -> Bool {
        p.retouchBlemishes > 0 || p.retouchSkinEven > 0 || p.retouchRedness > 0
            || p.retouchUnderEye > 0 || p.retouchLines > 0 || p.retouchShine > 0
    }

    /**
     * The shader's `uSkinFix` for [p] with [map]: 1.0 when modular weights are baked into [map]; with the master slider
     * only, the map is made at max(master, strongest mask layer) (its `strength`) and the master scales it, as before.
     */
    public static func skinFix(params p: DevelopParams, map: RetouchMap?) -> Float {
        if map?.halves != nil { return 1 }
        guard let map, map.strength > 0 else { return 0 }
        guard PortraitWeights.of(p).isActive else { return 0 }
        if hasModular(p) { return 1.0 }
        return min(2.5, p.portraitRetouch / map.strength)
    }

    /**
     * Stage 1: Computes the cached orthogonal [PortraitBasis] for [preview] + [skin].
     * Expensive multi-scale blurs run ONCE here; slider drags only call [compose].
     */
    public static func analyze(_ preview: PreviewImage, _ skin: SkinMask) -> PortraitBasis? {
        guard skin.hasSkin else { return nil }
        // MediaPipe's own 478-point meshes when the segmenter kept them (web's maths exactly), else the FaceShapes.
        let meshes = skin.meshes.filter { $0.count >= 478 * 2 }
        var fwPreview: Float = 0
        if !meshes.isEmpty {
            for m in meshes { fwPreview = max(fwPreview, meshExtentPx(m, Float(preview.width), Float(preview.height))) }
        } else {
            for f in skin.faces {
                fwPreview = max(fwPreview, faceExtentPx(f, Float(preview.width), Float(preview.height)))
            }
        }
        if fwPreview <= 0 { fwPreview = skin.faceDiameterPx * Float(preview.width) / Float(preview.fullWidth) }
        guard fwPreview > 8 else { return nil }

        let step = max(1, Int((fwPreview / maxFacePx).rounded(.up)))
        let fw = fwPreview / Float(step)
        let fullW = preview.width / step
        let fullH = preview.height / step
        guard fullW > 0, fullH > 0 else { return nil }
        guard let (x0, y0, w, h) = skinBox(skin, Float(fullW), Float(fullH), 0.3 * fw) else { return nil }
        let n = w * h

        var scene = [Float](repeating: 0, count: n * 3)
        downscale(preview, step, x0, y0, w, h, &scene)
        let mask = resizeRegion(skin.data, skin.width, skin.height, Float(fullW), Float(fullH), x0, y0, w, h)

        var logSum = 0.0
        var wSum = 0.0
        for i in 0..<n {
            let y = 0.2627 * scene[i * 3] + 0.678 * scene[i * 3 + 1] + 0.0593 * scene[i * 3 + 2]
            let m: Double = mask[i] > 0.5 ? 1 : 0
            logSum += m * Double(log(max(y, 1e-6)))
            wSum += m
        }
        guard wSum >= 16 else { return nil }

        let k = Float(0.35 / exp(logSum / wSum))
        var lin = [Float](repeating: 0, count: n * 3)
        var L = [Float](repeating: 0, count: n)
        var A = [Float](repeating: 0, count: n)
        var B = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let r = scene[i * 3] * k, g = scene[i * 3 + 1] * k, b = scene[i * 3 + 2] * k
            let lr = max(0, 1.6605 * r - 0.5876 * g - 0.0728 * b)
            let lg = max(0, -0.1246 * r + 1.1329 * g - 0.0083 * b)
            let lb = max(0, -0.0182 * r - 0.1006 * g + 1.1187 * b)
            lin[i * 3] = lr
            lin[i * 3 + 1] = lg
            lin[i * 3 + 2] = lb
            L[i] = log2(0.2126 * lr + 0.7152 * lg + 0.0722 * lb + 1e-3)
            let lab = toLab(lr, lg, lb)
            A[i] = lab.1
            B[i] = lab.2
        }

        let S = mask.map { smoothstep(0.35, 0.75, $0) }
        let blur = Blur(w, h, S.map { max($0, 1e-3) })

        let bl = bands.map { blur.masked(L, $0 * fw) }
        let d = (0..<(bl.count - 1)).map { sub(bl[$0], bl[$0 + 1]) }
        let spread: [[Float]] = d.enumerated().map { j, x in
            blur.masked(x, 4 * bands[j] * fw, squared: true).map { sqrt(max(0, $0)) + 0.012 }
        }

        let faceConf = skin.face.map {
            resize($0, skin.width, skin.height, w, h, x0: x0, y0: y0, fullW: Float(fullW), fullH: Float(fullH))
        } ?? S
        let isFace = gauss(faceConf, w, h, 0.02 * fw).map { min(1, max(0, $0)) }
        let solid = S.map { $0 > 0.5 ? Float(1) : 0 }
        let inner = gauss(minFilter(solid, w, h, (Int(0.06 * fw) | 1) / 2), w, h, 0.03 * fw)

        // Per-face head-roll-aware anatomical masks.
        var underEye = [Float](repeating: 0, count: n)
        var cheek = [Float](repeating: 0, count: n)
        var lines = [Float](repeating: 0, count: n)
        for mesh in meshes {
            func pt(_ i: Int) -> (Float, Float) {
                (mesh[i * 2] * Float(fullW) - Float(x0), mesh[i * 2 + 1] * Float(fullH) - Float(y0))
            }
            let frame = meshFrame(pt, meshExtentPx(mesh, Float(fullW), Float(fullH)))
            maxInto(&underEye, meshBelowEyesMask(pt, frame, 0.032, 0.14, w, h))
            maxInto(&cheek, meshBelowEyesMask(pt, frame, 0.15, 0.25, w, h))
            maxInto(&lines, meshLinesMask(pt, frame, w, h))
        }
        if meshes.isEmpty {
            for f in skin.faces {
                func pt(_ p: FaceShape.Point) -> (Float, Float) {
                    (p.x * Float(fullW) - Float(x0), p.y * Float(fullH) - Float(y0))
                }
                let frame = faceFrame(f, pt, faceExtentPx(f, Float(fullW), Float(fullH)))
                maxInto(&underEye, belowEyesMask(f, pt, frame, 0.032, 0.14, w, h))
                maxInto(&cheek, belowEyesMask(f, pt, frame, 0.15, 0.25, w, h))
                maxInto(&lines, linesMaskRotated(f, pt, frame, w, h))
            }
        }

        // Protection mask: preserve sharp dark moles and non-skin-hue tattoo ink.
        let aWide = blur.masked(A, colourBands[3] * fw)
        let aFine = gauss(A, w, h, 0.004 * fw)
        var moleRaw = [Float](repeating: 0, count: n)
        for i in 0..<n { moleRaw[i] = smoothstep(0.5, 0.85, -(bl[0][i] - bl[2][i])) }
        let mole = gauss(moleRaw, w, h, 0.006 * fw)
        let core = gauss(minFilter(S, w, h, (max(3, Int(0.018 * fw)) | 1) / 2), w, h, 0.01 * fw)
        var coreKeep = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let ink = smoothstep(3.0, 8.0, aWide[i] - aFine[i])
            let keep = (1 - ink) * (1 - min(1, max(0, mole[i] * 2)))
            coreKeep[i] = min(1, max(0, core[i])) * keep
        }

        // Lines and edges, against round spots and texture: an outline of an arm, a crease, a strap, a strand of hair
        let fine = structure(blur.masked(L, 0.004 * fw), w, h, 0.012 * fw)
        let wide = structure(bl[2], w, h, 0.03 * fw)

        // 1. Blemishes: dark, red or raised spots that stand out of the skin around them, looked for at two sizes. Each one
        // is taken as a whole and filled from the skin around it, except moles; how clearly it stands out says how early
        // the slider reaches it.
        var spotHit = [Float](repeating: 0, count: n)
        for (f0, f1) in spotScales {
            let D = sub(blur.masked(L, f0 * fw), blur.masked(L, f1 * fw))
            let DA = sub(blur.masked(A, f0 * fw), blur.masked(A, f1 * fw))
            let spD = blur.masked(D, 6.5 * f1 * fw, squared: true)
            let spA = blur.masked(DA, 9.5 * f1 * fw, squared: true)
            for i in 0..<n {
                if S[i] < 0.5 { continue }
                let z: Float = D[i] / (sqrt(max(0, spD[i])) + 0.01)
                let zr: Float = DA[i] / (sqrt(max(0, spA[i])) + 0.3)
                let round: Float = 1 - smoothstep(0.65, 0.92, fine.coherence[i])
                let raised: Float = 0.87 * z
                let out: Float = max(max(-z, zr), raised)
                spotHit[i] = max(spotHit[i], out * round)
            }
        }
        let spots = findSpots(spotHit, w, h, fw)
        let filled = fillFromAround([L, A, B], spots.found, S, w, h, fw)
        let spotL = filled[0], spotA = filled[1], spotB = filled[2]
        let (spotMask, spotRank) = chooseSpots(spots, spotL, spotA, S, isFace, w, h, fw)

        // 2. Skin even: every detail band loses a share of its unevenness. What stands far out of its surroundings
        // (features, the edge of a hard shadow) is form and stays.
        var evenL = [Float](repeating: 0, count: n)
        for i in 0..<n where coreKeep[i] > keepMin {
            let pattern = smoothstep(0.1, 0.22, min(spread[0][i], spread[1][i])) // fishnet, stubble, hair: not skin
            let edgeFine: Float = smoothstep(0.4, 0.75, fine.coherence[i]) * smoothstep(0.1, 0.3, fine.amount[i])
            let edgeWide: Float = smoothstep(0.4, 0.75, wide.coherence[i]) * smoothstep(0.1, 0.3, wide.amount[i])
            var sum: Float = 0
            for j in 0..<d.count {
                let x = d[j][i]
                let a = abs(x)
                let near: Float = (1 - smoothstep(2.2, 4.5, a / spread[j][i])) * (1 - smoothstep(0.15, 0.45, a))
                let calm: Float = near * (1 - (j < 2 ? edgeFine : edgeWide)) * (1 - pattern)
                let inside: Float = j < 2 ? 0.35 + 0.65 * inner[i] : inner[i]
                sum -= x * calm * inside * evenGain[j]
            }
            evenL[i] = sum * (0.5 + 0.5 * isFace[i])
        }

        // 3. Redness / colour: patches of colour go, the broad colour of a face (blush, contour, a warm light) stays
        let aBand = colourBands[0..<3].map { blur.masked(A, $0 * fw) } + [aWide]
        let bBand = colourBands.map { blur.masked(B, $0 * fw) }
        let bWide = bBand[3]
        let devA = sub(aBand[0], aWide)
        let devB = sub(bBand[0], bWide)
        let spDevA = blur.masked(devA, 0.1 * fw, squared: true)
        let spDevB = blur.masked(devB, 0.1 * fw, squared: true)
        var redA = [Float](repeating: 0, count: n)
        var redB = [Float](repeating: 0, count: n)
        for i in 0..<n where coreKeep[i] > keepMin {
            let za: Float = abs(devA[i]) / (sqrt(max(0, spDevA[i])) + 1.2)
            let zb: Float = abs(devB[i]) / (sqrt(max(0, spDevB[i])) + 1.2)
            let inside: Float = (0.35 + 0.65 * inner[i]) * (0.4 + 0.6 * isFace[i])
            let calmA: Float = (1 - smoothstep(3.2, 6.0, za)) * inside
            let calmB: Float = (1 - smoothstep(2.6, 5.0, zb)) * inside
            for j in 0..<colourGain.count {
                let da = aBand[j][i] - aBand[j + 1][i]
                let db = bBand[j][i] - bBand[j + 1][i]
                redA[i] -= da * calmA * colourGain[j] * (da > 0 ? 1 : 0.7)
                redB[i] -= db * calmB * colourGain[j] * 0.7
            }
        }

        // 4. Under-eyes: a bag is a dark or tinted hollow below a bulge, wider than any detail band. The whole of it goes
        // towards the skin of the cheek right below it, the bulge less than the hollow; the fine creases in it are softened as well.
        var underEyeL = [Float](repeating: 0, count: n)
        var underEyeA = [Float](repeating: 0, count: n)
        var underEyeB = [Float](repeating: 0, count: n)
        var ref = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let clear: Float = 1 - underEye[i]
            ref[i] = S[i] * cheek[i] * clear * clear
        }
        let refAt = gauss(ref, w, h, bagReach * fw)
        // Two scales, the smaller step of both: by the wide one alone light skin beside a mole or lashes was lifted too, and glowed.
        func toCheek(_ x: [Float], _ near: [Float]) -> [Float] {
            var val = [Float](repeating: 0, count: n)
            for i in 0..<n { val[i] = x[i] * ref[i] }
            var sum = gauss(val, w, h, bagReach * fw)
            for i in 0..<n {
                let to: Float = refAt[i] > 1e-3 ? sum[i] / refAt[i] : 0
                sum[i] = refAt[i] > 1e-3 ? smallerStep(to - x[i], to - near[i]) : 0
            }
            return sum
        }
        let lowA = blur.masked(A, 0.012 * fw)
        let lowB = blur.masked(B, 0.012 * fw)
        let cheekL = toCheek(bl[2], bl[1])
        let cheekA = toCheek(lowA, aBand[1])
        let cheekB = toCheek(lowB, bBand[1])
        for i in 0..<n where underEye[i] > 0 && coreKeep[i] > keepMin {
            var lift: Float = 0
            for j in 0..<creaseGain.count { lift -= min(d[j][i], 0) * underEye[i] * creaseGain[j] }
            let l: Float = cheekL[i]
            // Not a deep cast shadow, nor make-up; and only where there is cheek to go by
            let paint: Float = smoothstep(14, 26, hypot(cheekA[i], cheekB[i]))
            let sure: Float = smoothstep(0.004, 0.03, refAt[i])
            let share: Float = underEye[i] * (1 - paint) * sure
            let near: Float = 1 - smoothstep(1.1, 2.2, abs(l))
            lift += l * share * (l > 0 ? bagHollow : bagBulge) * near
            underEyeL[i] = lift
            // Lightened skin gets more colourful with it (a and b grow with the cube root of the light): half of that is taken back
            let grown: Float = 0.5 * (pow(2, lift / 3) - 1)
            underEyeA[i] = cheekA[i] * share * bagColour - lowA[i] * grown
            underEyeB[i] = cheekB[i] * share * bagColour - lowB[i] * grown
        }

        // 5. Anatomical Lines & Wrinkles
        var linesL = [Float](repeating: 0, count: n)
        for j in 0...3 {
            for i in 0..<n where lines[i] > 0 {
                let z = d[j][i] / spread[j][i]
                let share: Float = smoothstep(0.2, 1.8, -z) + 0.6 * smoothstep(0.2, 1.8, z)
                linesL[i] -= d[j][i] * share * lines[i] * 0.9
            }
        }

        // 6. Shine / Oily Hot-Spots
        var shineL = [Float](repeating: 0, count: n)
        var shineA = [Float](repeating: 0, count: n)
        var shineB = [Float](repeating: 0, count: n)
        let lWide = bl[4]
        let lFine = bl[1]
        for i in 0..<n where coreKeep[i] > keepMin {
            let excessL = lFine[i] - lWide[i]
            if excessL <= 0.14 { continue }
            let chromaLocal = hypot(A[i], B[i])
            let chromaSurround = hypot(aWide[i], bWide[i])
            let desatRatio = chromaLocal / max(chromaSurround, 2.0)
            let lGate = smoothstep(0.16, 0.55, excessL)
            let cGate = 1 - smoothstep(0.65, 1.05, desatRatio)
            let wt = lGate * (0.35 + 0.65 * cGate) * (0.4 + 0.6 * inner[i])
            if wt <= 1e-3 { continue }
            shineL[i] = -excessL * wt * 0.72
            shineA[i] = (aWide[i] - A[i]) * wt * 0.55
            shineB[i] = (bWide[i] - B[i]) * wt * 0.55
        }

        let fullMask = resize(skin.data, skin.width, skin.height, fullW, fullH)
        return PortraitBasis(
            mapW: fullW, mapH: fullH, x0: x0, y0: y0, w: w, h: h,
            fullMask: fullMask, k: k, scene: scene, lin: lin, coreKeep: coreKeep,
            spotMask: spotMask, spotRank: spotRank,
            spotL: spotL, spotA: spotA, spotB: spotB,
            evenL: evenL, redA: redA, redB: redB,
            underEyeL: underEyeL, underEyeA: underEyeA, underEyeB: underEyeB,
            linesL: linesL, shineL: shineL, shineA: shineA, shineB: shineB
        )
    }

    /**
     * Stage 2: Fast synchronous composition (< 5 ms) of [basis] at modular [weights] into a GPU-ready [RetouchMap].
     */
    public static func compose(_ basis: PortraitBasis, weights: PortraitWeights) -> RetouchMap {
        let mapW = basis.mapW, mapH = basis.mapH
        var out = [Float](repeating: 0, count: mapW * mapH * 4)
        for i in 0..<(mapW * mapH) { out[i * 4] = basis.fullMask[i] }

        let t = Shares(weights)
        if t.isZero { return RetouchMap(width: mapW, height: mapH, data: out, strength: 100) }
        for i in 0..<(basis.w * basis.h) {
            guard let g = gain(basis, i, t) else { continue }
            let o = ((basis.y0 + i / basis.w) * mapW + basis.x0 + (i % basis.w)) * 4
            out[o + 1] = g.x
            out[o + 2] = g.y
            out[o + 3] = g.z
        }
        return RetouchMap(width: mapW, height: mapH, data: out, strength: 100)
    }

    private struct Shares {
        let b, e, r, u, l, s: Float

        init(_ w: PortraitWeights) {
            func share(_ v: Float) -> Float { min(1.5, max(0, v / 100)) }
            b = share(w.blemishes)
            e = share(w.skinEven)
            r = share(w.redness)
            u = share(w.underEye)
            l = share(w.lines)
            s = share(w.shine)
        }

        var isZero: Bool { b == 0 && e == 0 && r == 0 && u == 0 && l == 0 && s == 0 }
    }

    /** log2 gain of linear Rec.2020 for pixel [i] of the skin's area; nil where nothing changes. */
    @inline(__always)
    private static func gain(_ basis: PortraitBasis, _ i: Int, _ t: Shares) -> SIMD3<Float>? {
        let maxEv: Float = 0.85
        let c = basis.coreKeep[i], k = basis.k
        if c <= keepMin { return nil }
        let sp = spotWeight(t.b, basis.spotMask[i], basis.spotRank[i])
        let rest: Float = 1 - sp // a healed spot has no unevenness of its own left
        let calmL: Float = t.e * basis.evenL[i] + t.l * basis.linesL[i]
        let calmA: Float = rest * t.r * basis.redA[i]
        let calmB: Float = rest * t.r * basis.redB[i]
        let dL: Float = sp * basis.spotL[i] + rest * calmL + t.u * basis.underEyeL[i] + t.s * basis.shineL[i]
        let dA: Float = sp * basis.spotA[i] + calmA + t.u * basis.underEyeA[i] + t.s * basis.shineA[i]
        let dB: Float = sp * basis.spotB[i] + calmB + t.u * basis.underEyeB[i] + t.s * basis.shineB[i]
        let el = min(maxEv, max(-maxEv, dL * c))
        let ea = min(18, max(-18, dA * c))
        let eb = min(18, max(-18, dB * c))
        if abs(el) < 1e-4 && abs(ea) < 1e-3 && abs(eb) < 1e-3 { return nil }

        return gains(lin: (basis.lin[i * 3], basis.lin[i * 3 + 1], basis.lin[i * 3 + 2]),
                     scene: (basis.scene[i * 3], basis.scene[i * 3 + 1], basis.scene[i * 3 + 2]), k, el, ea, eb)
    }

    /** What a pixel's light [el] (EV) and colour [ea], [eb] (Lab) moved by that much are in log2 gains of its [scene] value. */
    @inline(__always)
    static func gains(lin: (Float, Float, Float), scene: (Float, Float, Float), _ k: Float, _ el: Float, _ ea: Float, _ eb: Float) -> SIMD3<Float> {
        let gain = exp2(el)
        let (r0, g0, b0) = lin
        let lab = toLab(r0 * gain, g0 * gain, b0 * gain)
        let (r1, g1, b1) = fromLab(lab.0, lab.1 + ea, lab.2 + eb)
        let dr = r1 - r0, dg = g1 - g0, db = b1 - b0
        let (R, G, Bc) = scene
        let nr = R + (0.6274 * dr + 0.3293 * dg + 0.0433 * db) / k
        let ng = G + (0.0691 * dr + 0.9195 * dg + 0.0114 * db) / k
        let nb = Bc + (0.0164 * dr + 0.088 * dg + 0.8956 * db) / k
        return SIMD3(logRatio(nr, R), logRatio(ng, G), logRatio(nb, Bc))
    }

    /** Convenience one-shot builder for modular [weights]. */
    public static func buildMap(_ preview: PreviewImage, _ skin: SkinMask, weights: PortraitWeights) -> RetouchMap? {
        guard weights.isActive, skin.hasSkin, let basis = analyze(preview, skin) else { return nil }
        return compose(basis, weights: weights)
    }

    /** Legacy one-shot builder for a single master [strength] 1..100 (used by Auto & existing tests). */
    public static func buildMap(_ preview: PreviewImage, _ skin: SkinMask, strength: Float) -> RetouchMap? {
        let weights = PortraitWeights.fromMaster(strength)
        guard weights.isActive, skin.hasSkin, let basis = analyze(preview, skin) else { return nil }
        let m = compose(basis, weights: weights)
        return RetouchMap(width: m.width, height: m.height, data: m.data, strength: strength)
    }

    /** How far a spot of [rank] is healed at Blemishes [wb] (0..1): the obvious ones from the start, faint ones last, all at 1. */
    static func spotWeight(_ wb: Float, _ mask: Float, _ rank: Float) -> Float {
        if wb <= 0 || mask <= 0 { return 0 }
        let reach: Float = 1.35 * wb - (1 - rank)
        return min(1, mask * wb * smoothstep(0, 0.35, reach))
    }

    /**
     * Spot k is order[from[k]] ..< order[from[k + 1]], pixels; `found` has all spots (0..1), a little larger than found and
     * with a soft edge.
     */
    private struct Spots {
        let order: [Int]
        let from: [Int]
        let peak: [Float]
        let found: [Float]
    }

    /**
     * The spots in [hit] (how far each pixel stands out, in local spreads): connected pixels over spotMin that are neither
     * too large nor long and thin.
     */
    private static func findSpots(_ hit: [Float], _ w: Int, _ h: Int, _ fw: Float) -> Spots {
        let n = w * h
        var found = [Float](repeating: 0, count: n)
        var seen = [Bool](repeating: false, count: n)
        var order = [Int](repeating: 0, count: n)
        var from = [0]
        var peaks: [Float] = []
        let maxArea: Float = (spotMaxSize * fw) * (spotMaxSize * fw)
        var first = 0
        for start in 0..<n {
            if seen[start] || hit[start] < spotMin { continue }
            var next = first
            var end = first + 1
            order[first] = start
            seen[start] = true
            var peak: Float = 0
            var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
            let x0 = start % w
            let y0 = start / w
            while next < end {
                let i = order[next]
                next += 1
                let xi = i % w
                let yi = i / w
                let x = Double(xi - x0)
                let y = Double(yi - y0)
                peak = max(peak, hit[i])
                sx += x
                sy += y
                sxx += x * x
                syy += y * y
                sxy += x * y
                for k in 0..<4 {
                    let nx = xi + (k == 0 ? -1 : (k == 1 ? 1 : 0))
                    let ny = yi + (k == 2 ? -1 : (k == 3 ? 1 : 0))
                    if nx < 0 || ny < 0 || nx >= w || ny >= h { continue }
                    let j = ny * w + nx
                    if seen[j] || hit[j] < spotMin { continue }
                    seen[j] = true
                    order[end] = j
                    end += 1
                }
            }
            let count = end - first
            if Float(count) > maxArea { continue }
            let c = Double(count)
            let mx = sx / c
            let my = sy / c
            // 1/12: a pixel's own extent, so that a spot of one or two pixels isn't "long"
            let cxx: Double = sxx / c - mx * mx + 1.0 / 12.0
            let cyy: Double = syy / c - my * my + 1.0 / 12.0
            let cxy: Double = sxy / c - mx * my
            let diff: Double = cxx - cyy
            let root: Double = (diff * diff + 4 * cxy * cxy).squareRoot()
            let long: Double = cxx + cyy + root
            let short: Double = cxx + cyy - root
            if long > spotMaxLength * spotMaxLength * short { continue }
            for q in first..<end { found[order[q]] = 1 }
            peaks.append(peak)
            from.append(end)
            first = end
        }
        return Spots(order: order, from: from, peak: peaks, found: growSoft(found, w, h, fw))
    }

    /**
     * Which of the spots Blemishes takes, judged by what healing each would change: not moles, nothing that touches the edge
     * of the skin (nostrils, corners of the eyes, hair), and less off the face. Returns the mask and each spot's rank.
     */
    private static func chooseSpots(_ s: Spots, _ dL: [Float], _ dA: [Float], _ skin: [Float], _ isFace: [Float],
                                    _ w: Int, _ h: Int, _ fw: Float) -> (mask: [Float], rank: [Float]) {
        var mask = [Float](repeating: 0, count: w * h)
        var rank = [Float](repeating: 0, count: w * h)
        for k in 0..<s.peak.count {
            var l: Float = 0
            var a: Float = 0
            var face: Float = 0
            var inside: Float = 1
            let pixels = s.from[k]..<s.from[k + 1]
            let count = Float(pixels.count)
            for q in pixels {
                let i = s.order[q]
                l += dL[i]
                a += dA[i]
                face += isFace[i]
                inside = min(inside, skin[i])
            }
            // A mole is very dark, or dark and brown; a pimple is less dark, and red (healing it takes a* down)
            let dark: Float = l / count
            let brown: Float = smoothstep(-2.5, -0.5, a / count)
            let mole: Float = max(smoothstep(0.35, 0.6, dark), smoothstep(0.15, 0.3, dark) * brown)
            let place: Float = 0.4 + 0.6 * face / count
            let take: Float = (1 - mole) * smoothstep(0.6, 0.85, inside) * place
            let p: Float = smoothstep(spotMin, spotObvious, s.peak[k])
            for q in pixels {
                mask[s.order[q]] = take
                rank[s.order[q]] = take * p
            }
        }
        let soft = growSoft(mask, w, h, fw)
        var ranks = growSoft(rank, w, h, fw)
        for i in 0..<ranks.count { ranks[i] = soft[i] > 1e-3 ? ranks[i] / soft[i] : 0 }
        return (soft, ranks)
    }

    private static func growSoft(_ x: [Float], _ w: Int, _ h: Int, _ fw: Float) -> [Float] {
        let r = max(1, Int((0.0035 * fw).rounded()))
        return gauss(maxFilter(x, w, h, r), w, h, 0.002 * fw)
    }

    /** What brings each of [xs] to the skin around the spots in [mask], keeping the finest texture; 0 away from them. */
    private static func fillFromAround(_ xs: [[Float]], _ mask: [Float], _ skin: [Float], _ w: Int, _ h: Int,
                                       _ fw: Float) -> [[Float]] {
        let n = mask.count
        var clean = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let away: Float = 1 - mask[i]
            clean[i] = max(1e-4, skin[i] * away * away)
        }
        let weight = gauss(clean, w, h, 0.01 * fw)
        return xs.map { x in
            let sum = gauss(mul(x, clean), w, h, 0.01 * fw)
            let now = gauss(x, w, h, 0.0015 * fw)
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n where mask[i] > 1e-3 { out[i] = sum[i] / weight[i] - now[i] }
            return out
        }
    }

    private static func maxFilter(_ src: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        minFilter(src.map { -$0 }, w, h, r).map { -$0 }
    }

    /**
     * What the detail of [x] looks like within about [sigma]: coherence 0 (a round spot, texture) .. 1 (a line, an edge),
     * from the structure tensor, and its amount, about how much [x] changes over one sigma.
     */
    private static func structure(_ x: [Float], _ w: Int, _ h: Int, _ sigma: Float) -> (coherence: [Float], amount: [Float]) {
        let n = w * h
        var xx = [Float](repeating: 0, count: n)
        var yy = [Float](repeating: 0, count: n)
        var xy = [Float](repeating: 0, count: n)
        for y in 0..<h {
            let row = y * w
            let up = max(0, y - 1) * w
            let down = min(h - 1, y + 1) * w
            for c in 0..<w {
                let gx = (x[row + min(w - 1, c + 1)] - x[row + max(0, c - 1)]) / 2
                let gy = (x[down + c] - x[up + c]) / 2
                xx[row + c] = gx * gx
                yy[row + c] = gy * gy
                xy[row + c] = gx * gy
            }
        }
        let jxx = gauss(xx, w, h, sigma)
        let jyy = gauss(yy, w, h, sigma)
        let jxy = gauss(xy, w, h, sigma)
        var coherence = [Float](repeating: 0, count: n)
        var amount = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let trace = max(0, jxx[i] + jyy[i])
            coherence[i] = hypot(jxx[i] - jyy[i], 2 * jxy[i]) / (trace + 1e-9)
            amount[i] = sqrt(trace) * sigma
        }
        return (coherence, amount)
    }

    /** log2(to / from), limited to ±1 EV; 0 where the pixel is (near) black. */
    static func logRatio(_ to: Float, _ from: Float) -> Float {
        guard from > 1e-6 else { return 0 }
        return min(1, max(-1, log2(max(to, from / 2) / from)))
    }

    // MARK: - Head-roll-aware face coordinate frames & anatomical regions (work pixels)

    struct FaceFrame {
        var rx: Float
        var ry: Float
        var dx: Float
        var dy: Float
        var fw: Float
    }

    static func faceExtentPx(_ f: FaceShape, _ w: Float, _ h: Float) -> Float {
        var span = f.width * w
        if let rOut = f.lowerLidRight.first, let lOut = f.lowerLidLeft.first {
            let eyeSpan = hypot((lOut.x - rOut.x) * w, (lOut.y - rOut.y) * h)
            span = max(span, eyeSpan * 1.65)
        }
        return span
    }

    private static func faceFrame(_ f: FaceShape, _ pt: (FaceShape.Point) -> (Float, Float), _ fw: Float) -> FaceFrame {
        let rOut = pt(f.lowerLidRight.first ?? f.glabella)
        let lOut = pt(f.lowerLidLeft.first ?? f.glabella)
        let ex = lOut.0 - rOut.0
        let ey = lOut.1 - rOut.1
        let eLen = hypot(ex, ey)
        let rx: Float = eLen > 1e-3 ? ex / eLen : 1
        let ry: Float = eLen > 1e-3 ? ey / eLen : 0
        var dx = -ry
        var dy = rx
        let g = pt(f.glabella)
        let mR = pt(f.marionetteRight), mL = pt(f.marionetteLeft)
        let chinApprox = ((mR.0 + mL.0) * 0.5, (mR.1 + mL.1) * 0.5)
        if (chinApprox.0 - g.0) * dx + (chinApprox.1 - g.1) * dy < 0 {
            dx = -dx
            dy = -dy
        }
        return FaceFrame(rx: rx, ry: ry, dx: dx, dy: dy, fw: fw)
    }

    /** The smaller of two steps in the same direction; none where they disagree. */
    private static func smallerStep(_ a: Float, _ b: Float) -> Float {
        a * b <= 0 ? 0 : a > 0 ? min(a, b) : max(a, b)
    }

    /** The skin below both eyes from `from` to `to` face widths under the lower lids, with soft edges. */
    private static func belowEyesMask(_ f: FaceShape, _ pt: (FaceShape.Point) -> (Float, Float), _ frame: FaceFrame,
                                      _ from: Float, _ to: Float, _ w: Int, _ h: Int) -> [Float] {
        var m = [Float](repeating: 0, count: w * h)
        let fw = frame.fw
        for lid in [f.lowerLidRight, f.lowerLidLeft] where !lid.isEmpty {
            let pts = lid.map(pt)
            let cx = pts.reduce(0) { $0 + $1.0 } / Float(pts.count)
            let cy = pts.reduce(0) { $0 + $1.1 } / Float(pts.count)
            let top = pts.map { ($0.0 + frame.dx * from * fw, $0.1 + frame.dy * from * fw) }
            let bottom = pts.map {
                (cx + ($0.0 - cx) * 1.15 + frame.dx * to * fw,
                 cy + ($0.1 - cy) * 1.15 + frame.dy * to * fw)
            }.reversed()
            fillPolygon(&m, w, h, top + bottom)
        }
        return gauss(m, w, h, 0.02 * fw)
    }

    private static func linesMaskRotated(_ f: FaceShape, _ pt: (FaceShape.Point) -> (Float, Float),
                                         _ frame: FaceFrame, _ w: Int, _ h: Int) -> [Float] {
        var m = [Float](repeating: 0, count: w * h)
        let rx = frame.rx, ry = frame.ry, dx = frame.dx, dy = frame.dy, fw = frame.fw
        // Glabella (between brows)
        fillCircle(&m, w, h, pt(f.glabella), 0.075 * fw)
        // Forehead: rotated horizontal capsule
        let fh = pt(f.forehead)
        fillCapsule(&m, w, h,
                    (fh.0 - rx * 0.22 * fw, fh.1 - ry * 0.22 * fw),
                    (fh.0 + rx * 0.22 * fw, fh.1 + ry * 0.22 * fw), 0.085 * fw)
        // Nasolabial folds: anatomical angled capsules
        let nR = pt(f.nasolabialRight), nL = pt(f.nasolabialLeft)
        fillCapsule(&m, w, h,
                    (nR.0 + rx * 0.02 * fw - dx * 0.045 * fw, nR.1 + ry * 0.02 * fw - dy * 0.045 * fw),
                    (nR.0 - rx * 0.02 * fw + dx * 0.045 * fw, nR.1 - ry * 0.02 * fw + dy * 0.045 * fw), 0.048 * fw)
        fillCapsule(&m, w, h,
                    (nL.0 - rx * 0.02 * fw - dx * 0.045 * fw, nL.1 - ry * 0.02 * fw - dy * 0.045 * fw),
                    (nL.0 + rx * 0.02 * fw + dx * 0.045 * fw, nL.1 + ry * 0.02 * fw + dy * 0.045 * fw), 0.048 * fw)
        // Crow's feet: outer eye corners swept outward along ±right
        if let rOutPt = f.lowerLidRight.first {
            let rOut = pt(rOutPt)
            fillCapsule(&m, w, h,
                        (rOut.0 - rx * 0.03 * fw, rOut.1 - ry * 0.03 * fw),
                        (rOut.0 - rx * 0.11 * fw, rOut.1 - ry * 0.11 * fw), 0.042 * fw)
        }
        if let lOutPt = f.lowerLidLeft.first {
            let lOut = pt(lOutPt)
            fillCapsule(&m, w, h,
                        (lOut.0 + rx * 0.03 * fw, lOut.1 + ry * 0.03 * fw),
                        (lOut.0 + rx * 0.11 * fw, lOut.1 + ry * 0.11 * fw), 0.042 * fw)
        }
        // Marionette lines: capsules oriented along face down
        let mR = pt(f.marionetteRight), mL = pt(f.marionetteLeft)
        fillCapsule(&m, w, h,
                    (mR.0 - dx * 0.045 * fw, mR.1 - dy * 0.045 * fw),
                    (mR.0 + dx * 0.045 * fw, mR.1 + dy * 0.045 * fw), 0.045 * fw)
        fillCapsule(&m, w, h,
                    (mL.0 - dx * 0.045 * fw, mL.1 - dy * 0.045 * fw),
                    (mL.0 + dx * 0.045 * fw, mL.1 + dy * 0.045 * fw), 0.045 * fw)
        return gauss(m, w, h, 0.026 * fw)
    }

    // The same regions from MediaPipe's full mesh: a line-for-line port of web's PortraitRetouch.ts (faceExtentPx,
    // faceFrameFromMesh, belowEyesMask, linesMaskRotated), so iOS matches Web & Android (PortraitRetouchParityTests).

    private static let rightLowerLid = [33, 7, 163, 144, 145, 153, 154, 155, 133]
    private static let leftLowerLid = [263, 249, 390, 373, 374, 380, 381, 382, 362]

    /** Face width in pixels of a [w] x [h] image: cheekbone to cheekbone, the mesh's width, or 3/4 of its height. */
    static func meshExtentPx(_ f: [Float], _ w: Float, _ h: Float) -> Float {
        let dCheek = hypot((f[454 * 2] - f[234 * 2]) * w, (f[454 * 2 + 1] - f[234 * 2 + 1]) * h)
        var minX = Float.infinity, maxX = -Float.infinity
        var minY = Float.infinity, maxY = -Float.infinity
        var i = 0
        while i + 1 < f.count {
            minX = min(minX, f[i] * w)
            maxX = max(maxX, f[i] * w)
            minY = min(minY, f[i + 1] * h)
            maxY = max(maxY, f[i + 1] * h)
            i += 2
        }
        return max(dCheek, max(maxX - minX, (maxY - minY) * 0.75))
    }

    static func meshFrame(_ pt: (Int) -> (Float, Float), _ fw: Float) -> FaceFrame {
        let rOuter = pt(33)
        let lOuter = pt(263)
        let ex = lOuter.0 - rOuter.0
        let ey = lOuter.1 - rOuter.1
        let eLen = hypot(ex, ey)
        let rx: Float = eLen > 1e-3 ? ex / eLen : 1
        let ry: Float = eLen > 1e-3 ? ey / eLen : 0
        var dx = -ry
        var dy = rx
        let glab = pt(9)
        let chin = pt(152)
        if (chin.0 - glab.0) * dx + (chin.1 - glab.1) * dy < 0 {
            dx = -dx
            dy = -dy
        }
        return FaceFrame(rx: rx, ry: ry, dx: dx, dy: dy, fw: fw)
    }

    static func meshBelowEyesMask(_ pt: (Int) -> (Float, Float), _ frame: FaceFrame,
                                          _ from: Float, _ to: Float, _ w: Int, _ h: Int) -> [Float] {
        var m = [Float](repeating: 0, count: w * h)
        let fw = frame.fw
        for lid in [rightLowerLid, leftLowerLid] {
            let pts = lid.map(pt)
            let cx = pts.reduce(0) { $0 + $1.0 } / Float(pts.count)
            let cy = pts.reduce(0) { $0 + $1.1 } / Float(pts.count)
            let top = pts.map { ($0.0 + frame.dx * from * fw, $0.1 + frame.dy * from * fw) }
            let bottom = pts.map {
                (cx + ($0.0 - cx) * 1.15 + frame.dx * to * fw,
                 cy + ($0.1 - cy) * 1.15 + frame.dy * to * fw)
            }.reversed()
            fillPolygon(&m, w, h, top + bottom)
        }
        return gauss(m, w, h, 0.02 * fw)
    }

    static func meshLinesMask(_ pt: (Int) -> (Float, Float), _ frame: FaceFrame, _ w: Int, _ h: Int) -> [Float] {
        var m = [Float](repeating: 0, count: w * h)
        let rx = frame.rx, ry = frame.ry, dx = frame.dx, dy = frame.dy, fw = frame.fw
        func mid(_ a: Int, _ b: Int) -> (Float, Float) {
            let pa = pt(a), pb = pt(b)
            return ((pa.0 + pb.0) / 2, (pa.1 + pb.1) / 2)
        }
        func toward(_ a: Int, _ b: Int, _ t: Float) -> (Float, Float) {
            let pa = pt(a), pb = pt(b)
            return (pa.0 + (pb.0 - pa.0) * t, pa.1 + (pb.1 - pa.1) * t)
        }
        // Glabella (between the brows)
        fillCircle(&m, w, h, mid(9, 8), 0.075 * fw)
        // Forehead: a capsule above the brows along the face's right vector
        let fh = toward(151, 9, -0.25)
        fillCapsule(&m, w, h,
                    (fh.0 - rx * 0.22 * fw, fh.1 - ry * 0.22 * fw),
                    (fh.0 + rx * 0.22 * fw, fh.1 + ry * 0.22 * fw), 0.085 * fw)
        // Nasolabial folds: nose wing to mouth corner
        fillCapsule(&m, w, h, pt(205), pt(216), 0.048 * fw)
        fillCapsule(&m, w, h, pt(425), pt(436), 0.048 * fw)
        // Crow's feet: outward from the outer eye corners
        let rOut = pt(33)
        let lOut = pt(263)
        fillCapsule(&m, w, h,
                    (rOut.0 - rx * 0.03 * fw, rOut.1 - ry * 0.03 * fw),
                    (rOut.0 - rx * 0.11 * fw, rOut.1 - ry * 0.11 * fw), 0.042 * fw)
        fillCapsule(&m, w, h,
                    (lOut.0 + rx * 0.03 * fw, lOut.1 + ry * 0.03 * fw),
                    (lOut.0 + rx * 0.11 * fw, lOut.1 + ry * 0.11 * fw), 0.042 * fw)
        // Marionette lines: down from the mouth corners
        let mR = pt(57)
        let mL = pt(287)
        fillCapsule(&m, w, h,
                    (mR.0 + dx * 0.02 * fw, mR.1 + dy * 0.02 * fw),
                    (mR.0 + dx * 0.11 * fw, mR.1 + dy * 0.11 * fw), 0.045 * fw)
        fillCapsule(&m, w, h,
                    (mL.0 + dx * 0.02 * fw, mL.1 + dy * 0.02 * fw),
                    (mL.0 + dx * 0.11 * fw, mL.1 + dy * 0.11 * fw), 0.045 * fw)
        return gauss(m, w, h, 0.026 * fw)
    }

    static func fillCapsule(_ m: inout [Float], _ w: Int, _ h: Int,
                                    _ a: (Float, Float), _ b: (Float, Float), _ r: Float) {
        guard h > 0, w > 0 else { return }
        let vx = b.0 - a.0, vy = b.1 - a.1
        let len2 = vx * vx + vy * vy
        let r2 = r * r
        let x0 = max(0, Int((min(a.0, b.0) - r).rounded(.down)))
        let x1 = min(w - 1, Int((max(a.0, b.0) + r).rounded(.up)))
        let y0 = max(0, Int((min(a.1, b.1) - r).rounded(.down)))
        let y1 = min(h - 1, Int((max(a.1, b.1) + r).rounded(.up)))
        guard y0 <= y1, x0 <= x1 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let fx = Float(x), fy = Float(y)
                let t = len2 > 1e-6 ? min(1, max(0, ((fx - a.0) * vx + (fy - a.1) * vy) / len2)) : 0
                let ex = fx - (a.0 + t * vx), ey = fy - (a.1 + t * vy)
                if ex * ex + ey * ey <= r2 { m[y * w + x] = 1 }
            }
        }
    }

    private static func fillCircle(_ m: inout [Float], _ w: Int, _ h: Int, _ c: (Float, Float), _ r: Float) {
        let r2 = r * r
        guard h > 0, w > 0 else { return }
        let y0 = max(0, Int((c.1 - r).rounded(.down))), y1 = min(h - 1, Int((c.1 + r).rounded(.up)))
        let x0 = max(0, Int((c.0 - r).rounded(.down))), x1 = min(w - 1, Int((c.0 + r).rounded(.up)))
        guard y0 <= y1, x0 <= x1 else { return }
        for y in y0...y1 {
            for x in x0...x1 where (Float(x) - c.0) * (Float(x) - c.0) + (Float(y) - c.1) * (Float(y) - c.1) <= r2 {
                m[y * w + x] = 1
            }
        }
    }

    /** Even-odd scanline fill of a closed polygon, at pixel centres. */
    static func fillPolygon(_ m: inout [Float], _ w: Int, _ h: Int, _ pts: [(Float, Float)], value: Float = 1) {
        guard let minY = pts.map(\.1).min(), let maxY = pts.map(\.1).max() else { return }
        let y0 = max(0, Int(minY.rounded(.down))), y1 = min(h - 1, Int(maxY.rounded(.up)))
        guard y0 <= y1 else { return }
        for y in y0...y1 {
            let py = Float(y) + 0.5
            var xs: [Float] = []
            for i in 0..<pts.count {
                let (ax, ay) = pts[i]
                let (bx, by) = pts[(i + 1) % pts.count]
                if (ay <= py) != (by <= py) { xs.append(ax + (py - ay) / (by - ay) * (bx - ax)) }
            }
            xs.sort()
            var i = 0
            while i + 1 < xs.count {
                let from = max(0, Int((xs[i] - 0.5).rounded(.up))), to = min(w - 1, Int((xs[i + 1] - 0.5).rounded(.down)))
                if from <= to { for x in from...to { m[y * w + x] = value } }
                i += 2
            }
        }
    }

    static func maxInto(_ a: inout [Float], _ b: [Float]) {
        for i in a.indices where b[i] > a[i] { a[i] = b[i] }
    }

    static func sub(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = a
        for i in out.indices { out[i] -= b[i] }
        return out
    }

    private static func mul(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = a
        for i in out.indices { out[i] *= b[i] }
        return out
    }

    // MARK: - Colour

    private static let xn: Float = 0.950456
    private static let zn: Float = 1.088754
    private static func labF(_ t: Float) -> Float { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
    private static func labFInv(_ f: Float) -> Float { f > 0.206893 ? f * f * f : (f - 16 / 116) / 7.787 }

    /** Linear sRGB -> CIE Lab (D65), as OpenCV's float RGB2Lab after its gamma step. */
    static func toLab(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        let x = (0.412453 * r + 0.35758 * g + 0.180423 * b) / xn
        let y = 0.212671 * r + 0.71516 * g + 0.072169 * b
        let z = (0.019334 * r + 0.119193 * g + 0.950227 * b) / zn
        let fy = labF(y)
        return (y > 0.008856 ? 116 * fy - 16 : 903.3 * y, 500 * (labF(x) - fy), 200 * (fy - labF(z)))
    }

    /** CIE Lab (D65) -> linear sRGB. */
    static func fromLab(_ l: Float, _ a: Float, _ bb: Float) -> (Float, Float, Float) {
        let fy = (l + 16) / 116
        let x = labFInv(fy + a / 500) * xn
        let y = l > 7.9996 ? fy * fy * fy : l / 903.3
        let z = labFInv(fy - bb / 200) * zn
        return (3.240479 * x - 1.53715 * y - 0.498535 * z,
                -0.969256 * x + 1.875991 * y + 0.041556 * z,
                0.055648 * x - 0.204043 * y + 1.057311 * z)
    }

    // MARK: - Image helpers

    /** The work region (x0, y0, w, h) (pixels of a [mapW] x [mapH] map): where [skin] has any skin, grown by [margin], or nil. */
    private static func skinBox(_ skin: SkinMask, _ mapW: Float, _ mapH: Float, _ margin: Float) -> (Int, Int, Int, Int)? {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for y in 0..<skin.height {
            for x in 0..<skin.width where skin.data[y * skin.width + x] >= 0.05 {
                minX = min(minX, x)
                maxX = max(maxX, x + 1)
                minY = min(minY, y)
                maxY = max(maxY, y + 1)
            }
        }
        if minX > maxX { return nil }
        let W = Int(mapW), H = Int(mapH)
        let sx = mapW / Float(skin.width), sy = mapH / Float(skin.height)
        let x0 = max(0, Int((Float(minX) * sx - margin).rounded(.down)))
        let y0 = max(0, Int((Float(minY) * sy - margin).rounded(.down)))
        let x1 = min(W, Int((Float(maxX) * sx + margin).rounded(.up)))
        let y1 = min(H, Int((Float(maxY) * sy + margin).rounded(.up)))
        return x1 > x0 && y1 > y0 ? (x0, y0, x1 - x0, y1 - y0) : nil
    }

    /** The (x0, y0, w, h) part of [src] (sw x sh) resized bilinearly to [fullW] x [fullH]. */
    static func resized(_ src: [Float], _ sw: Int, _ sh: Int, _ w: Int, _ h: Int) -> [Float] {
        resizeRegion(src, sw, sh, Float(w), Float(h), 0, 0, w, h)
    }

    static func resizeRegion(_ src: [Float], _ sw: Int, _ sh: Int, _ fullW: Float, _ fullH: Float, _ x0: Int, _ y0: Int,
                                     _ w: Int, _ h: Int) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        let W = Float(Int(fullW)), H = Float(Int(fullH))
        for y in 0..<h {
            let fy = min(Float(sh - 1), max(0, (Float(y0 + y) + 0.5) * Float(sh) / H - 0.5))
            let ya = Int(fy), yb = min(ya + 1, sh - 1)
            let ty = fy - Float(ya)
            for x in 0..<w {
                let fx = min(Float(sw - 1), max(0, (Float(x0 + x) + 0.5) * Float(sw) / W - 0.5))
                let xa = Int(fx), xb = min(xa + 1, sw - 1)
                let tx = fx - Float(xa)
                let top = src[ya * sw + xa] * (1 - tx) + src[ya * sw + xb] * tx
                let bottom = src[yb * sw + xa] * (1 - tx) + src[yb * sw + xb] * tx
                out[y * w + x] = top * (1 - ty) + bottom * ty
            }
        }
        return out
    }

    /** [step] x [step] block averages of [image] from (x0, y0) of the downscaled grid into [out] (RGB floats, w x h). */
    private static func downscale(_ image: PreviewImage, _ step: Int, _ x0: Int, _ y0: Int, _ w: Int, _ h: Int, _ out: inout [Float]) {
        let sw = image.width
        let inv = 1 / Float(step * step)
        image.pixels.withUnsafeBufferPointer { px in
            for y in 0..<h {
                for x in 0..<w {
                    var r: Float = 0, g: Float = 0, b: Float = 0
                    for j in 0..<step {
                        for i in 0..<step {
                            let s = (((y0 + y) * step + j) * sw + (x0 + x) * step + i) * 3
                            r += Float(Float16(bitPattern: px[s]))
                            g += Float(Float16(bitPattern: px[s + 1]))
                            b += Float(Float16(bitPattern: px[s + 2]))
                        }
                    }
                    let o = (y * w + x) * 3
                    out[o] = max(0, r * inv)
                    out[o + 1] = max(0, g * inv)
                    out[o + 2] = max(0, b * inv)
                }
            }
        }
    }

    /** Bilinear resize of a single-channel map (pixel centres aligned). */
    static func resize(_ src: [Float], _ sw: Int, _ sh: Int, _ dw: Int, _ dh: Int) -> [Float] {
        var out = [Float](repeating: 0, count: dw * dh)
        for y in 0..<dh {
            let fy = min(Float(sh - 1), max(0, (Float(y) + 0.5) * Float(sh) / Float(dh) - 0.5))
            let y0 = Int(fy), y1 = min(y0 + 1, sh - 1)
            let ty = fy - Float(y0)
            for x in 0..<dw {
                let fx = min(Float(sw - 1), max(0, (Float(x) + 0.5) * Float(sw) / Float(dw) - 0.5))
                let x0 = Int(fx), x1 = min(x0 + 1, sw - 1)
                let tx = fx - Float(x0)
                let top = src[y0 * sw + x0] * (1 - tx) + src[y0 * sw + x1] * tx
                let bottom = src[y1 * sw + x0] * (1 - tx) + src[y1 * sw + x1] * tx
                out[y * dw + x] = top * (1 - ty) + bottom * ty
            }
        }
        return out
    }

    /** The region (x0, y0, w, h) of [src] resized to a [fullW] x [fullH] grid (as `resizeRegion`). */
    private static func resize(_ src: [Float], _ sw: Int, _ sh: Int, _ w: Int, _ h: Int, x0: Int, y0: Int, fullW: Float,
                               fullH: Float) -> [Float] {
        resizeRegion(src, sw, sh, fullW, fullH, x0, y0, w, h)
    }

    /**
     * Gaussian blurs normalised by a weight map (skin only), caching the blurred weights per sigma: at half size for the
     * sigmas that are blurred there.
     */
    private final class Blur {
        private var weights: [Float: [Float]] = [:]
        private let w: Int, h: Int
        private let weight: [Float]
        /** The weights at half size: they come from a small skin mask, so blurring them there loses nothing. */
        private let half: [Float]
        private let hw: Int, hh: Int

        init(_ w: Int, _ h: Int, _ weight: [Float]) {
            self.w = w
            self.h = h
            self.weight = weight
            half = PortraitRetouch.down2(weight, w, h)
            hw = (w + 1) / 2
            hh = (h + 1) / 2
        }

        /** [x] blurred by [sigma], or its square with [squared]. */
        func masked(_ x: [Float], _ sigma: Float, squared: Bool = false) -> [Float] {
            var num = [Float](repeating: 0, count: x.count)
            if squared {
                for i in num.indices { num[i] = x[i] * x[i] * weight[i] }
            } else {
                for i in num.indices { num[i] = x[i] * weight[i] }
            }
            if sigma >= PortraitRetouch.halfSizeSigma && w >= 32 && h >= 32 {
                var small = PortraitRetouch.gauss(PortraitRetouch.down2(num, w, h), hw, hh, PortraitRetouch.halfSigma(sigma))
                divide(&small, by: weightAt(sigma, atHalf: true))
                return PortraitRetouch.up2(small, hw, hh, w, h)
            }
            var out = PortraitRetouch.gauss(num, w, h, sigma)
            divide(&out, by: weightAt(sigma, atHalf: false))
            return out
        }

        private func weightAt(_ sigma: Float, atHalf: Bool) -> [Float] {
            if let known = weights[sigma] { return known }
            var out = PortraitRetouch.gauss(half, hw, hh, PortraitRetouch.halfSigma(sigma))
            if !atHalf { out = PortraitRetouch.up2(out, hw, hh, w, h) }
            weights[sigma] = out
            return out
        }

        private func divide(_ x: inout [Float], by: [Float]) {
            for i in x.indices { x[i] /= max(by[i], 1e-4) }
        }
    }

    /** What is left of [sigma] to blur at half size, after the averaging down. */
    private static func halfSigma(_ sigma: Float) -> Float {
        max(0, sigma * sigma - 1).squareRoot() / 2
    }

    /**
     * Gaussian blur, edges clamped: an exact kernel for small sigmas, three box passes (each axis) for larger ones,
     * whose cost doesn't grow with the radius. Wide blurs run at half size.
     */
    static func gauss(_ src: [Float], _ w: Int, _ h: Int, _ sigma: Float) -> [Float] {
        let s = max(0.4, sigma)
        if s >= halfSizeSigma && w >= 32 && h >= 32 {
            // Wide blurs at half size: the 2x2 averaging and the bilinear way back add about one full-size pixel of blur.
            let hw = (w + 1) / 2, hh = (h + 1) / 2
            return up2(gauss(down2(src, w, h), hw, hh, halfSigma(s)), hw, hh, w, h)
        }
        var a = [Float](repeating: 0, count: src.count)
        var b = [Float](repeating: 0, count: src.count)
        if s < 1.6 {
            let r = Int((3 * s).rounded(.up))
            var kernel = [Float](repeating: 0, count: 2 * r + 1)
            var sum: Float = 0
            for i in -r...r {
                kernel[i + r] = exp(-0.5 * Float(i * i) / (s * s))
                sum += kernel[i + r]
            }
            for i in kernel.indices { kernel[i] /= sum }
            convolveH(src, &b, w, h, kernel)
            convolveV(b, &a, w, h, kernel)
            return a
        }
        var acc = [Double](repeating: 0, count: w)
        var from = src
        for size in boxSizes(s, 3) {
            let r = (size - 1) / 2
            boxH(from, &b, w, h, r)
            boxV(b, &a, w, h, r, &acc)
            from = a
        }
        return a
    }

    /** 2x2 block means (a last odd row or column averages with itself). */
    private static func down2(_ src: [Float], _ w: Int, _ h: Int) -> [Float] {
        let hw = (w + 1) / 2, hh = (h + 1) / 2
        var out = [Float](repeating: 0, count: hw * hh)
        for y in 0..<hh {
            let r0 = 2 * y * w
            let r1 = min(2 * y + 1, h - 1) * w
            for x in 0..<hw {
                let c0 = 2 * x
                let c1 = min(2 * x + 1, w - 1)
                out[y * hw + x] = 0.25 * (src[r0 + c0] + src[r0 + c1] + src[r1 + c0] + src[r1 + c1])
            }
        }
        return out
    }

    /** Bilinear 2x upsampling of `down2`'s grid back to w x h (pixel centres aligned, edges clamped). */
    private static func up2(_ half: [Float], _ hw: Int, _ hh: Int, _ w: Int, _ h: Int) -> [Float] {
        var rows = [Float](repeating: 0, count: hh * w)
        for y in 0..<hh {
            let o = y * hw
            for x in 0..<w {
                let i = x >> 1
                let j = x & 1 != 0 ? min(i + 1, hw - 1) : max(i - 1, 0)
                rows[y * w + x] = 0.75 * half[o + i] + 0.25 * half[o + j]
            }
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let i = y >> 1
            let j = y & 1 != 0 ? min(i + 1, hh - 1) : max(i - 1, 0)
            let a = i * w, b = j * w, o = y * w
            for x in 0..<w { out[o + x] = 0.75 * rows[a + x] + 0.25 * rows[b + x] }
        }
        return out
    }

    /** Widths of [n] box filters whose sum approximates a Gaussian of [sigma]. */
    private static func boxSizes(_ sigma: Float, _ n: Int) -> [Int] {
        var wl = Int((12 * sigma * sigma / Float(n) + 1).squareRoot().rounded(.down))
        if wl % 2 == 0 { wl -= 1 }
        let wu = wl + 2
        let m = Int(((12 * sigma * sigma - Float(n * wl * wl) - Float(4 * n * wl) - Float(3 * n)) / Float(-4 * wl - 4)).rounded())
        return (0..<n).map { $0 < m ? wl : wu }
    }

    private static func convolveH(_ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ kernel: [Float]) {
        let r = (kernel.count - 1) / 2
        for y in 0..<h {
            let o = y * w
            for x in 0..<w {
                var acc: Float = 0
                if x >= r && x + r < w {
                    for k in 0..<kernel.count { acc += kernel[k] * src[o + x - r + k] }
                } else {
                    for k in 0..<kernel.count {
                        let i = x - r + k
                        acc += kernel[k] * src[o + (i < 0 ? 0 : i >= w ? w - 1 : i)]
                    }
                }
                dst[o + x] = acc
            }
        }
    }

    private static func convolveV(_ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ kernel: [Float]) {
        let r = (kernel.count - 1) / 2
        for y in 0..<h {
            let o = y * w
            for x in 0..<w { dst[o + x] = 0 }
            for k in 0..<kernel.count {
                let yy = y - r + k
                let so = (yy < 0 ? 0 : yy >= h ? h - 1 : yy) * w
                let kv = kernel[k]
                for x in 0..<w { dst[o + x] += kv * src[so + x] }
            }
        }
    }

    /** Running box mean of radius [r] along rows, edges clamped. */
    private static func boxH(_ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ r: Int) {
        let inv = 1 / Float(2 * r + 1)
        let last = w - 1
        for y in 0..<h {
            let o = y * w
            var acc = Float(r + 1) * src[o]
            if r >= 1 { for i in 1...r { acc += src[o + (i > last ? last : i)] } }
            for x in 0..<w {
                dst[o + x] = acc * inv
                let add = x + r + 1, rem = x - r
                acc += src[o + (add > last ? last : add)] - src[o + (rem < 0 ? 0 : rem)]
            }
        }
    }

    /** Running box mean of radius [r] down the columns, all columns at once ([acc]: w doubles of scratch). */
    private static func boxV(_ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ r: Int, _ acc: inout [Double]) {
        let inv = 1 / Double(2 * r + 1)
        let last = h - 1
        for x in 0..<w { acc[x] = Double(r + 1) * Double(src[x]) }
        if r >= 1 {
            for j in 1...r {
                let so = (j > last ? last : j) * w
                for x in 0..<w { acc[x] += Double(src[so + x]) }
            }
        }
        for y in 0..<h {
            let o = y * w
            let add = (y + r + 1 > last ? last : y + r + 1) * w
            let rem = (y - r < 0 ? 0 : y - r) * w
            for x in 0..<w {
                dst[o + x] = Float(acc[x] * inv)
                acc[x] += Double(src[add + x]) - Double(src[rem + x])
            }
        }
    }

    /** Grey erosion with a (2r+1)^2 square (separable running minimum; outside the image doesn't count). */
    static func minFilter(_ src: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        if r <= 0 { return src }
        var tmp = [Float](repeating: 0, count: src.count)
        var out = [Float](repeating: 0, count: src.count)
        minPass(src, &tmp, w, h, r, 1, w)
        minPass(tmp, &out, h, w, r, w, 1)
        return out
    }

    /** van Herk / Gil-Werman running minimum along lines. */
    private static func minPass(_ src: [Float], _ dst: inout [Float], _ len: Int, _ lines: Int, _ r: Int, _ step: Int,
                                _ lineStep: Int) {
        let k = 2 * r + 1
        let padded = len + 2 * r
        let n = (padded + k - 1) / k * k
        var v = [Float](repeating: .infinity, count: n)
        var g = [Float](repeating: 0, count: n)
        var hh = [Float](repeating: 0, count: n)
        for l in 0..<lines {
            let o = l * lineStep
            for i in 0..<n { v[i] = .infinity }
            for i in 0..<len { v[i + r] = src[o + i * step] }
            var s = 0
            while s < n {
                g[s] = v[s]
                if s + 1 < s + k { for i in (s + 1)..<(s + k) { g[i] = min(g[i - 1], v[i]) } }
                hh[s + k - 1] = v[s + k - 1]
                if s + k - 2 >= s { for i in stride(from: s + k - 2, through: s, by: -1) { hh[i] = min(hh[i + 1], v[i]) } }
                s += k
            }
            // Window [i, i + 2r] in padded coordinates = source pixels i - r .. i + r.
            for i in 0..<len { dst[o + i * step] = min(hh[i], g[i + 2 * r]) }
        }
    }
}
