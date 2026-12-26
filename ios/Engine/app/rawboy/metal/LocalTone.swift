import Foundation
import Metal

/**
 * Local tone (iOS Camera, experimental): lifts dark regions and eases bright ones by a smooth, edge-aware gain, so a
 * wide scene (DR) reads with open shadows without a global shadows slider flattening it. A small gain map is worked
 * out once per shot on the CPU from the 512 px whole-image copy (so every export tile and the preview agree, no
 * seams, like bloom's and the skin mask's whole-image textures); a Metal pre-pass then multiplies the develop's input by
 * it before the develop shader (like WaveletDenoise's pre-pass, no shader change).
 *
 * Method (RawBoy's own): log2 luminance on a coarse grid, an edge-aware blur (bilateral: a bright window does not
 * pull the dark wall beside it up or down), gain = how far the local level sits from the scene's mean level, limited
 * to a lift of `maxLiftEv` and a cut of `maxCutEv`. The gain is smooth over about 1/20 of the frame, so it moves
 * regions, not edges.
 */
public struct LocalToneMap: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /** Gain in EV per cell, row-major, top row first (positive = lifted). */
    public let gainEv: [Float]

    public static let gridWidth = 96
    public static let maxLiftEv: Float = 1.0
    public static let maxCutEv: Float = 0.5
    /** EV of lift per EV a region sits under the scene's mean, and of cut per EV over it (cut is gentler). */
    static let liftSlope: Float = 0.5
    static let cutSlope: Float = 0.25
    /** The bilateral's spatial sigma in cells and range sigma in EV. */
    static let spatialSigma: Float = 5
    static let rangeSigmaEv: Float = 1.0
    /** A map this flat does nothing: the shot skips the pass. */
    static let minUsefulEv: Float = 0.03

    /**
     * How strong the pass is for a shot: follows the DR level that really reached the raw and fades in with the scene's
     * range (p99 - p1 of the 512 px copy, EV): a flat scene has nothing to open. 0 = off.
     */
    public static func strength(drEv: Float, rangeEv: Float, spot: Float = 0) -> Float {
        guard drEv.isFinite, drEv > 0, rangeEv.isFinite else { return 0 }
        let t = min(max((rangeEv - 6) / 3, 0), 1)
        return min(drEv / 2, 1) * max(t * t * (3 - 2 * t), min(max(spot, 0), 1))
    }

    /**
     * 0...1 for a small, very bright spot in a dark scene (a lamp in a dark room): p99 - p1 does not see it, so the
     * range gate alone leaves local tone off exactly there. The same idea as `DrAuto`'s spot rule, on the shot's
     * 512 px copy in decoded units (1.0 = sensor clip): at least ~0.005..0.025% (13..65 px of the 512 px copy) of the pixels near clip while three quarters
     * of the frame is more than 3 EV under that.
     */
    public static func spotFactor(_ stats: SceneStats) -> Float {
        let nearClip = log2f(0.7)
        return spotFactor(bright: stats.fractionAbove(nearClip), dim: 1 - stats.fractionAbove(nearClip - 3))
    }

    /** `spotFactor(_:)` from the two shares (near clip, and more than 3 EV under it). */
    public static func spotFactor(bright: Float, dim: Float) -> Float {
        guard dim >= 0.75 else { return 0 }
        let t = min(max((bright - 0.00005) / 0.0002, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /** Skipped on a hot phone or when app memory is short: the pass is an extra full-size texture per tile. */
    public static func allowed(hot: Bool, availableMB: Double) -> Bool { !hot && availableMB >= 300 }

    /** nil when [strength] is 0 or the scene is too even for the gain to matter. */
    public static func build(base: PreviewImage, strength: Float) -> LocalToneMap? {
        guard strength > 0, base.width >= 8, base.height >= 8, base.pixels.count >= base.width * base.height * 3 else { return nil }
        let gw = min(gridWidth, base.width)
        let gh = max(4, Int((Float(gw) * Float(base.height) / Float(base.width)).rounded()))
        let logL = gridLogLuminance(base, gw, gh)
        let smooth = bilateral(logL, gw, gh)
        // The scene's level: the mean of the grid's log luminance.
        let ref = logL.reduce(0, +) / Float(logL.count)
        var gain = [Float](repeating: 0, count: gw * gh)
        var peak: Float = 0
        for i in 0..<gain.count {
            let d = smooth[i] - ref
            let ev = d < 0 ? min(-d * liftSlope, maxLiftEv) : -min(d * cutSlope, maxCutEv)
            gain[i] = ev * min(strength, 1)
            peak = max(peak, abs(gain[i]))
        }
        guard peak >= minUsefulEv else { return nil }
        return LocalToneMap(width: gw, height: gh, gainEv: gain)
    }

    /** Linear multipliers (2^ev), the map as the pass uploads it. */
    var multipliers: [Float] { gainEv.map { exp2($0) } }

    private static func gridLogLuminance(_ img: PreviewImage, _ gw: Int, _ gh: Int) -> [Float] {
        var out = [Float](repeating: 0, count: gw * gh)
        for gy in 0..<gh {
            let y0 = gy * img.height / gh, y1 = max(y0 + 1, (gy + 1) * img.height / gh)
            for gx in 0..<gw {
                let x0 = gx * img.width / gw, x1 = max(x0 + 1, (gx + 1) * img.width / gw)
                var sum: Float = 0
                var n: Float = 0
                for y in y0..<min(y1, img.height) {
                    for x in x0..<min(x1, img.width) {
                        let i = (y * img.width + x) * 3
                        let r = Float(Float16(bitPattern: img.pixels[i])), g = Float(Float16(bitPattern: img.pixels[i + 1]))
                        let b = Float(Float16(bitPattern: img.pixels[i + 2]))
                        sum += max(0.2627 * r + 0.6780 * g + 0.0593 * b, 0)
                        n += 1
                    }
                }
                out[gy * gw + gx] = log2(max(sum / max(n, 1), 1e-5))
            }
        }
        return out
    }

    private static func bilateral(_ v: [Float], _ w: Int, _ h: Int) -> [Float] {
        let radius = Int((spatialSigma * 2).rounded(.up))
        let inv2s = 1 / (2 * spatialSigma * spatialSigma)
        let inv2r = 1 / (2 * rangeSigmaEv * rangeSigmaEv)
        var out = v
        for y in 0..<h {
            for x in 0..<w {
                let c = v[y * w + x]
                // The centre goes in first at weight 1 (never divide by a sum that can be 0).
                var sum = c
                var wsum: Float = 1
                for dy in -radius...radius {
                    let yy = y + dy
                    guard yy >= 0, yy < h else { continue }
                    for dx in -radius...radius where dx != 0 || dy != 0 {
                        let xx = x + dx
                        guard xx >= 0, xx < w else { continue }
                        let s = v[yy * w + xx]
                        let dr = s - c
                        let wt = exp(-Float(dx * dx + dy * dy) * inv2s - dr * dr * inv2r)
                        sum += wt * s
                        wsum += wt
                    }
                }
                out[y * w + x] = sum / wsum
            }
        }
        return out
    }
}

/**
 * The Metal side: multiplies a develop input texture by a `LocalToneMap`'s gain. One per developer (not thread-safe).
 * Encoded on the caller's command buffer ahead of the develop pass.
 */
final class LocalTonePass {
    private struct Uniforms {
        var origin: SIMD2<Int32>
        var imageSize: SIMD2<Int32>
    }

    private let ctx = MetalContext.shared
    /** nil when the pipeline could not be made: [encode] then hands the input back unchanged. */
    private let pipeline: MTLRenderPipelineState?
    private var gainTexture: MTLTexture?
    private var gainKey: LocalToneMap?
    private var out: MTLTexture?
    /** What [out] was made from, when the caller said (see [encode]'s stamp). */
    private var made: (stamp: [AnyHashable], src: MTLTexture, map: LocalToneMap)?

    init() {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = ctx.library.makeFunction(name: "passVertex")
        d.fragmentFunction = ctx.library.makeFunction(name: "localToneFragment")
        d.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try? ctx.device.makeRenderPipelineState(descriptor: d)
    }

    /**
     * Encodes `src` x gain on [commands]; [origin]: the texture's first pixel in image pixels. Returns the result.
     * [stamp] identifies `src`'s contents: with the same one, texture and map the last result is returned; nil: always encoded.
     */
    func encode(_ commands: MTLCommandBuffer, src: MTLTexture, map: LocalToneMap, origin: (x: Int, y: Int),
                imageWidth: Int, imageHeight: Int, stamp: [AnyHashable]? = nil) -> MTLTexture {
        guard let pipeline else { return src }
        if let made, let stamp, made.stamp == stamp, made.src === src, made.map == map, let out { return out }
        made = nil
        if gainKey != map || gainTexture == nil {
            guard let t = ctx.makeTexture(.r16Float, map.width, map.height) else { return src }
            let halves = map.multipliers.map { Float16($0).bitPattern }
            halves.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(0, 0, map.width, map.height), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: map.width * 2)
            }
            gainTexture = t
            gainKey = map
        }
        if out?.width != src.width || out?.height != src.height {
            out = ctx.makeTexture(.rgba16Float, src.width, src.height, usage: [.shaderRead, .renderTarget])
        }
        guard let out else { return src }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = out
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        var u = Uniforms(origin: SIMD2(Int32(origin.x), Int32(origin.y)), imageSize: SIMD2(Int32(imageWidth), Int32(imageHeight)))
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return src }
        e.setRenderPipelineState(pipeline)
        e.setFragmentTexture(src, index: 0)
        e.setFragmentTexture(gainTexture, index: 1)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
        if let stamp { made = (stamp, src, map) }
        return out
    }
}
