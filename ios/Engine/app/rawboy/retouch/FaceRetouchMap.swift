import CoreGraphics
import Foundation

/** log2 gains of linear Rec.2020 for a part of the picture: what the retouch does to one face, or to an eye of it. */
public struct RetouchGains: Sendable {
    /** In fractions of the decoded picture, y down. */
    public let rect: CGRect
    public let width: Int
    public let height: Int
    public var data: [SIMD3<Float>]
    /** On top of what is there already (an eye on its face); else, where two parts meet, the stronger one counts. */
    public let adds: Bool

    public init(rect: CGRect, width: Int, height: Int, data: [SIMD3<Float>], adds: Bool = false) {
        self.rect = rect
        self.width = width
        self.height = height
        self.data = data
        self.adds = adds
    }
}

/** What was learned of one face's skin (FaceSkin), from a cut around it: made once, then cheap at any strength. */
public struct FaceBasis: Sendable {
    /** The cut, in fractions of the picture. */
    public let rect: CGRect
    private let skin: FaceSkin

    /** [mask] is the face's alone, over [cut]; nil when there is no skin to work on. */
    public init?(_ cut: PreviewImage, _ mask: SkinMask, rect: CGRect) {
        guard let s = FaceSkin(cut, mask) else { return nil }
        skin = s
        self.rect = rect
    }

    public func gains(_ weights: PortraitWeights) -> RetouchGains? {
        guard let data = skin.gains(weights) else { return nil }
        let sx = rect.width / CGFloat(skin.mapW), sy = rect.height / CGFloat(skin.mapH)
        return RetouchGains(rect: CGRect(x: rect.minX + CGFloat(skin.x0) * sx, y: rect.minY + CGFloat(skin.y0) * sy,
                                         width: CGFloat(skin.w) * sx, height: CGFloat(skin.h) * sy),
                            width: skin.w, height: skin.h, data: data)
    }
}

/**
 * The retouch of single faces put together into the one map the develop shader takes (`uSkinMask`: the photo's skin mask,
 * then the gains). Many faces, each with its own strength, cost the shader no more than one.
 */
public struct FaceRetouchMap: Sendable {
    public let width: Int
    public let height: Int
    /** The map without gains. Its first channel stays the photo's own mask, which skin smoothing goes by. */
    private let ground: [Float16]

    /** [width] x [height]: the preview's. */
    public init(width: Int, height: Int, skin: SkinMask?) {
        self.width = width
        self.height = height
        var g = [Float16](repeating: 0, count: width * height * 4)
        if let skin, skin.width > 0, skin.height > 0 {
            let mask = PortraitRetouch.resized(skin.data, skin.width, skin.height, width, height)
            for i in 0..<(width * height) { g[i * 4] = Float16(mask[i]) }
        }
        ground = g
    }

    /** nil without gains: the picture is then exactly the one without retouch. */
    public func map(_ parts: [RetouchGains]) -> RetouchMap? {
        guard !parts.isEmpty else { return nil }
        var out = ground
        out.withUnsafeMutableBufferPointer { buffer in
            for p in parts { put(p, buffer.baseAddress!) }
        }
        return RetouchMap(width: width, height: height, halves: out)
    }

    private func put(_ p: RetouchGains, _ target: UnsafeMutablePointer<Float16>) {
        // From a pixel of the map to one of the part, by their centres.
        let sx = Float(p.width) / Float(p.rect.width * CGFloat(width)), sy = Float(p.height) / Float(p.rect.height * CGFloat(height))
        let ox = Float(p.rect.minX * CGFloat(width)), oy = Float(p.rect.minY * CGFloat(height))
        let x0 = max(Int(ox.rounded(.down)), 0), x1 = min(Int((ox + Float(p.width) / sx).rounded(.up)), width)
        let y0 = max(Int(oy.rounded(.down)), 0), y1 = min(Int((oy + Float(p.height) / sy).rounded(.up)), height)
        guard x0 < x1, y0 < y1 else { return }
        nonisolated(unsafe) let out = target
        p.data.withUnsafeBufferPointer { data in
            nonisolated(unsafe) let src = data.baseAddress!
            DispatchQueue.concurrentPerform(iterations: y1 - y0) { line in
                let y = y0 + line
                let v = min(max((Float(y) + 0.5 - oy) * sy - 0.5, 0), Float(p.height - 1))
                let ya = Int(v), yb = min(ya + 1, p.height - 1), ty = v - Float(ya)
                for x in x0..<x1 {
                    let u = min(max((Float(x) + 0.5 - ox) * sx - 0.5, 0), Float(p.width - 1))
                    let xa = Int(u), xb = min(xa + 1, p.width - 1), tx = u - Float(xa)
                    let top = src[ya * p.width + xa] * (1 - tx) + src[ya * p.width + xb] * tx
                    let bottom = src[yb * p.width + xa] * (1 - tx) + src[yb * p.width + xb] * tx
                    var g = top * (1 - ty) + bottom * ty
                    let o = (y * width + x) * 4
                    if p.adds { g += SIMD3(Float(out[o + 1]), Float(out[o + 2]), Float(out[o + 3])) }
                    // Where two faces' cuts overlap, the one that has more to do there: their skins don't.
                    let was = abs(Float(out[o + 1])) + abs(Float(out[o + 2])) + abs(Float(out[o + 3]))
                    guard p.adds || abs(g.x) + abs(g.y) + abs(g.z) > was else { continue }
                    out[o + 1] = Float16(g.x)
                    out[o + 2] = Float16(g.y)
                    out[o + 3] = Float16(g.z)
                }
            }
        }
    }
}
