import XCTest
import Metal
@testable import RawBoyEngine

/** Local tone's gain map (CPU) and its Metal pre-pass (`metal/LocalTone.swift`). */
final class LocalToneTests: XCTestCase {
    /** A 128x96 half-float RGB preview from a luminance function of (x, y) in 0...1. */
    private func preview(_ f: (Float, Float) -> Float) -> PreviewImage {
        let w = 128, h = 96
        var px = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let v = Float16(f(Float(x) / Float(w), Float(y) / Float(h))).bitPattern
                for c in 0..<3 { px[(y * w + x) * 3 + c] = v }
            }
        }
        return PreviewImage(width: w, height: h, pixels: px, fullWidth: w * 40, fullHeight: h * 40)
    }

    func testStrengthFollowsDrAndSceneRange() {
        XCTAssertEqual(LocalToneMap.strength(drEv: 0, rangeEv: 10), 0)
        XCTAssertEqual(LocalToneMap.strength(drEv: 2, rangeEv: 5), 0, "flat scene: nothing to open")
        XCTAssertEqual(LocalToneMap.strength(drEv: 2, rangeEv: 9), 1, accuracy: 1e-6)
        XCTAssertEqual(LocalToneMap.strength(drEv: 1, rangeEv: 9), 0.5, accuracy: 1e-6)
        XCTAssertEqual(LocalToneMap.strength(drEv: 2, rangeEv: 7.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(LocalToneMap.strength(drEv: .nan, rangeEv: 9), 0)
    }

    func testSpotLetsASmallLampOpenAFlatRangeScene() {
        XCTAssertEqual(LocalToneMap.strength(drEv: 2, rangeEv: 4, spot: 1), 1, accuracy: 1e-6)
        XCTAssertEqual(LocalToneMap.strength(drEv: 1, rangeEv: 4, spot: 1), 0.5, accuracy: 1e-6)
        XCTAssertEqual(LocalToneMap.strength(drEv: 0, rangeEv: 4, spot: 1), 0, "no DR applied, no local tone")
        XCTAssertEqual(LocalToneMap.strength(drEv: 2, rangeEv: 4, spot: 0), 0)
    }

    func testSpotFactorNeedsBothAFewBrightPixelsAndADarkFrame() {
        XCTAssertEqual(LocalToneMap.spotFactor(bright: 0.0005, dim: 0.9), 1, accuracy: 1e-6)
        XCTAssertEqual(LocalToneMap.spotFactor(bright: 0.00003, dim: 0.9), 0, "a few pixels")
        XCTAssertEqual(LocalToneMap.spotFactor(bright: 0.0005, dim: 0.5), 0, "bright frame overall")
        let mid = LocalToneMap.spotFactor(bright: 0.00015, dim: 0.9)
        XCTAssertGreaterThan(mid, 0.3); XCTAssertLessThan(mid, 0.7)
    }

    func testAllowedOnlyWhenCoolWithMemory() {
        XCTAssertTrue(LocalToneMap.allowed(hot: false, availableMB: 300))
        XCTAssertFalse(LocalToneMap.allowed(hot: true, availableMB: 2000))
        XCTAssertFalse(LocalToneMap.allowed(hot: false, availableMB: 299))
    }

    func testFlatSceneAndZeroStrengthGiveNoMap() {
        XCTAssertNil(LocalToneMap.build(base: preview { _, _ in 0.1 }, strength: 1))
        XCTAssertNil(LocalToneMap.build(base: preview { x, _ in x < 0.5 ? 0.01 : 0.5 }, strength: 0))
    }

    func testDarkSideLiftedBrightSideEasedAndBounded() throws {
        // Left half dark, right half 5 EV brighter.
        let map = try XCTUnwrap(LocalToneMap.build(base: preview { x, _ in x < 0.5 ? 0.01 : 0.32 }, strength: 1))
        func at(_ fx: Float, _ fy: Float) -> Float {
            map.gainEv[Int(fy * Float(map.height - 1)) * map.width + Int(fx * Float(map.width - 1))]
        }
        XCTAssertGreaterThan(at(0.1, 0.5), 0.3, "dark side lifted")
        XCTAssertLessThan(at(0.9, 0.5), -0.05, "bright side eased")
        XCTAssertLessThanOrEqual(map.gainEv.max()!, LocalToneMap.maxLiftEv + 1e-5)
        XCTAssertGreaterThanOrEqual(map.gainEv.min()!, -LocalToneMap.maxCutEv - 1e-5)
    }

    func testStrengthScalesTheGain() throws {
        let img = preview { x, _ in x < 0.5 ? 0.01 : 0.32 }
        let full = try XCTUnwrap(LocalToneMap.build(base: img, strength: 1))
        let half = try XCTUnwrap(LocalToneMap.build(base: img, strength: 0.5))
        XCTAssertEqual(half.gainEv.max()!, full.gainEv.max()! * 0.5, accuracy: 1e-4)
    }

    func testEdgeAwareSoANarrowBrightLightDoesNotLiftItsNeighbourhood() throws {
        // A dark frame with a small very bright patch: the dark cells right beside it must be lifted like the rest.
        let map = try XCTUnwrap(LocalToneMap.build(base: preview { x, y in
            abs(x - 0.5) < 0.04 && abs(y - 0.5) < 0.05 ? 1.0 : 0.02
        }, strength: 1))
        func at(_ fx: Float, _ fy: Float) -> Float {
            map.gainEv[Int(fy * Float(map.height - 1)) * map.width + Int(fx * Float(map.width - 1))]
        }
        XCTAssertEqual(at(0.62, 0.5), at(0.1, 0.1), accuracy: 0.15, "beside the light vs far away")
    }

    func testMetalPassMultipliesByTheMapInImageFractions() throws {
        // Map: left half +1 EV (x2), right half 0. A 64x4 tile starting at image x = 64 of a 128 px wide image.
        let w = 8, h = 4
        let gain: [Float] = (0..<(w * h)).map { ($0 % w) < w / 2 ? 1 : 0 }
        let map = LocalToneMap(width: w, height: h, gainEv: gain)
        let ctx = MetalContext.shared
        let src = try XCTUnwrap(ctx.makeTexture(.rgba16Float, 64, 4, usage: [.shaderRead]))
        let ones = [Float16](repeating: 0.25, count: 64 * 4 * 4)
        ones.withUnsafeBytes { src.replace(region: MTLRegionMake2D(0, 0, 64, 4), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 64 * 8) }
        let pass = LocalTonePass()
        let cb = try XCTUnwrap(ctx.queue.makeCommandBuffer())
        // The tile covers image x 0..63 of 128: all in the map's left half (+1 EV) except near its centre.
        let outLeft = pass.encode(cb, src: src, map: map, origin: (0, 0), imageWidth: 128, imageHeight: 4)
        cb.commit(); cb.waitUntilCompleted()
        var px = [Float16](repeating: 0, count: 64 * 4 * 4)
        px.withUnsafeMutableBytes { outLeft.getBytes($0.baseAddress!, bytesPerRow: 64 * 8, from: MTLRegionMake2D(0, 0, 64, 4), mipmapLevel: 0) }
        XCTAssertEqual(Float(px[0]), 0.5, accuracy: 0.02, "image x ~0: +1 EV doubles 0.25")
        // Same tile placed in the right half of the image: unlifted.
        let cb2 = try XCTUnwrap(ctx.queue.makeCommandBuffer())
        let outRight = pass.encode(cb2, src: src, map: map, origin: (64, 0), imageWidth: 128, imageHeight: 4)
        cb2.commit(); cb2.waitUntilCompleted()
        outRight.getBytes(&px, bytesPerRow: 64 * 8, from: MTLRegionMake2D(0, 0, 64, 4), mipmapLevel: 0)
        let last = (3 * 64 + 63) * 4
        XCTAssertEqual(Float(px[last]), 0.25, accuracy: 0.02, "image x ~127: gain 1")
    }
}
