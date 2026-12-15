import Foundation

#if canImport(CoreML)
import CoreML
#endif

/**
 * AI denoise (RawNIND Linear Rec.2020 U-Net, CC-BY-4.0 weights, FP32 compute; port of web's AiDenoiser.ts, keep in
 * step). It runs on a region's pixels after RawBoy's wavelet (Luma/Colour) denoise (alone, on the raw decode, it looked
 * bad): the 100% view's detail tile or an export tile, each fetched with the wavelet's and `margin` more source pixels.
 * The result is blended with the wavelet output by Strength and developed with the shader's own chroma stages
 * (uDenoisePre), so Strength 0 is exactly the render without AI.
 *
 * The output is a fixed per-channel affine function of the network's raw output (`outScale`/`outBias`): no per-call
 * gain matching, so a pixel's result doesn't depend on how the image was cut into tiles.
 * Only RawBoy Desktop bundles `RawNindLinear.mlpackage` (`RawBoyEngineMac`); elsewhere `isAvailable` is false.
 */
public enum AiDenoiser {
    public static var isAvailable: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    public static let tileSize = 512
    /** Pixels thrown away at a tile's inner edges: the network's padding shows up to ~80 px in (< 0.03% at 64). */
    public static let border = 64
    /** Linear cross-fade between neighbouring tiles, after their discarded borders. */
    public static let ramp = 32
    /** Least overlap between neighbouring tiles. */
    public static let overlap = 2 * border + ramp
    /** Source pixels a region needs around it so the AI result inside it equals the whole image's. */
    public static let margin = 96
    /**
     * The network's output is its input times about -3.2e9 plus a small per-channel offset (measured per channel on
     * low-passed tiles of two GFX RAFs and a black frame; see tools/ai_denoise/README.md). Same numbers as the web.
     */
    public static let outScale: [Float] = [-3.15272e9, -3.16258e9, -3.18667e9]
    public static let outBias: [Float] = [-2.93917e5, -2.67516e5, -1.36206e5]

    /** Evenly spaced tile start coordinates covering [0, size) with tiles of [tile] px and at least [overlap] px overlap. */
    public static func tileStarts(size: Int, tile: Int = tileSize, overlap: Int = overlap) -> [Int] {
        if size <= tile { return [0] }
        let stride = max(1, tile - overlap)
        let count = max(2, Int(ceil(Double(size - overlap) / Double(stride))) + 1)
        let span = size - tile
        return (0..<count).map { i in Int((Double(i * span) / Double(count - 1)).rounded()) }
    }

    /** 1D weights: inner edges (a neighbour overlaps) are 0 for [border] px, then ramp over [ramp] px; image edges stay 1. */
    public static func tileWeights1D(valid: Int, inLeft: Bool, inRight: Bool, border: Int = border, ramp: Int = ramp) -> [Float] {
        (0..<valid).map { i in
            var v: Float = 1
            if inLeft { v = min(v, max(0, (Float(i - border) + 0.5) / Float(ramp))) }
            if inRight { v = min(v, max(0, (Float(valid - 1 - i - border) + 0.5) / Float(ramp))) }
            return v
        }
    }

    /** Reflect index into [0, size - 1]. */
    public static func reflectIndex(_ i: Int, size: Int) -> Int {
        if size <= 1 { return 0 }
        var idx = i
        while idx < 0 || idx >= size {
            if idx < 0 { idx = -idx }
            if idx >= size { idx = 2 * size - 2 - idx }
        }
        return idx
    }

    /** Blends original and 100%-AI half-float linear RGB buffers by [strength] (0..100). */
    public static func blendHalfRgb(_ orig: [UInt16], _ ai: [UInt16], strength: Float) -> [UInt16] {
        let t = min(1, max(0, strength / 100))
        if t <= 0 { return orig }
        if t >= 1 { return ai }
        let inv = 1 - t
        var out = [UInt16](repeating: 0, count: orig.count)
        for i in 0..<orig.count {
            let a = Float(Float16(bitPattern: orig[i]))
            let b = Float(Float16(bitPattern: ai[i]))
            out[i] = Float16(max(0, min(65504, a * inv + b * t))).bitPattern
        }
        return out
    }

    /**
     * Tiled denoise of [pixels] (half-float linear Rec.2020 RGB, [width] x [height]) with [runTile], which takes planar
     * RGB [3, tile, tile] and returns the network's raw output in the same layout. Reflect padding past the region's
     * edges; inner tile borders discarded and cross-faded. Checks `Task.isCancelled` between tiles.
     */
    public static func denoiseTiled(_ pixels: [UInt16], width: Int, height: Int, tile: Int = tileSize,
                                    onProgress: ((Int, Int) -> Void)? = nil,
                                    runTile: (UnsafePointer<Float>) throws -> [Float]) throws -> [UInt16] {
        let xs = tileStarts(size: width, tile: tile)
        let ys = tileStarts(size: height, tile: tile)
        let total = xs.count * ys.count
        let nPx = width * height
        var src = [Float](repeating: 0, count: nPx * 3)
        for i in 0..<(nPx * 3) {
            let v = Float(Float16(bitPattern: pixels[i]))
            src[i] = v.isFinite && v > 0 ? v : 0
        }
        let tilePx = tile * tile
        let inBuf = UnsafeMutablePointer<Float>.allocate(capacity: 3 * tilePx)
        defer { inBuf.deallocate() }
        var acc = [Float](repeating: 0, count: nPx * 3)
        var wAcc = [Float](repeating: 0, count: nPx)
        var done = 0
        onProgress?(0, total)
        for (iy, y0) in ys.enumerated() {
            let validH = min(tile, height - y0)
            let wy = tileWeights1D(valid: validH, inLeft: iy > 0, inRight: iy < ys.count - 1)
            for (ix, x0) in xs.enumerated() {
                if Task.isCancelled { throw CancellationError() }
                let validW = min(tile, width - x0)
                let wx = tileWeights1D(valid: validW, inLeft: ix > 0, inRight: ix < xs.count - 1)
                for ty in 0..<tile {
                    let sy = y0 + (ty < validH ? ty : reflectIndex(ty, size: validH))
                    for tx in 0..<tile {
                        let sx = x0 + (tx < validW ? tx : reflectIndex(tx, size: validW))
                        let si = (sy * width + sx) * 3
                        let ti = ty * tile + tx
                        inBuf[ti] = src[si]
                        inBuf[tilePx + ti] = src[si + 1]
                        inBuf[2 * tilePx + ti] = src[si + 2]
                    }
                }
                let out = try runTile(UnsafePointer(inBuf))
                for ty in 0..<validH where wy[ty] > 0 {
                    for tx in 0..<validW {
                        let w = wy[ty] * wx[tx]
                        if w == 0 { continue }
                        let di = (y0 + ty) * width + x0 + tx
                        let ti = ty * tile + tx
                        for c in 0..<3 {
                            acc[di * 3 + c] += (out[c * tilePx + ti] - outBias[c]) / outScale[c] * w
                        }
                        wAcc[di] += w
                    }
                }
                done += 1
                onProgress?(done, total)
            }
        }
        var outHalf = [UInt16](repeating: 0, count: nPx * 3)
        for i in 0..<nPx {
            for c in 0..<3 {
                let v = wAcc[i] > 0 ? acc[i * 3 + c] / wAcc[i] : src[i * 3 + c]
                outHalf[i * 3 + c] = Float16(max(0, min(65504, v))).bitPattern
            }
        }
        return outHalf
    }

    #if canImport(CoreML)
    private static let lock = NSLock()
    private static let predictLock = NSLock()
    nonisolated(unsafe) private static var loaded: MLModel?
    nonisolated(unsafe) private static var activeRuns = 0
    nonisolated(unsafe) private static var releaseWork: DispatchWorkItem?
    /** The Core ML model is kept this long after the last denoise call, then dropped to free RAM. */
    private static let idleSeconds = 30.0

    private static func model() throws -> MLModel {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        guard let url = LutRepository.resourceBundle.url(forResource: "RawNindLinear", withExtension: "mlmodelc") else {
            throw RawImageError(message: "the AI denoise model is missing from the app")
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let m = try MLModel(contentsOf: url, configuration: config)
        loaded = m
        return m
    }

    private static func beginRun() {
        lock.lock()
        releaseWork?.cancel()
        releaseWork = nil
        activeRuns += 1
        lock.unlock()
    }

    private static func endRun() {
        lock.lock()
        activeRuns = max(0, activeRuns - 1)
        if activeRuns == 0 && loaded != nil {
            let work = DispatchWorkItem {
                lock.lock()
                if activeRuns == 0 {
                    loaded = nil
                    releaseWork = nil
                }
                lock.unlock()
            }
            releaseWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + idleSeconds, execute: work)
        }
        lock.unlock()
    }

    /** Drops the cached Core ML model immediately when idle (reloaded on the next call). */
    public static func releaseModel() {
        lock.lock()
        releaseWork?.cancel()
        releaseWork = nil
        if activeRuns == 0 { loaded = nil }
        lock.unlock()
    }

    /**
     * Runs the tiled network on [pixels] (linear Rec.2020 half-float RGB, [width] x [height]): the 100%-AI result,
     * to be blended with [pixels] by Strength. Call off the main thread.
     */
    public static func denoise(_ pixels: [UInt16], width: Int, height: Int,
                               onProgress: ((Int, Int) -> Void)? = nil) throws -> [UInt16] {
        beginRun()
        defer { endRun() }
        let m = try model()
        let tile = tileSize
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: tile), NSNumber(value: tile)], dataType: .float32)
        let inPtr = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * tile * tile)
        return try denoiseTiled(pixels, width: width, height: height, tile: tile, onProgress: onProgress) { buf in
            inPtr.update(from: buf, count: 3 * tile * tile)
            return try autoreleasepool {
                let provider = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)])
                // One prediction at a time: the 100% view's tile and an export may both run.
                predictLock.lock()
                defer { predictLock.unlock() }
                let out = try m.prediction(from: provider)
                guard let array = out.featureValue(for: "output")?.multiArrayValue, array.dataType == .float32,
                      array.shape.count == 4 else {
                    throw RawImageError(message: "AI denoise model returned no usable output")
                }
                // Copy by the array's own strides: Core ML may pad rows.
                let st = array.strides.map(\.intValue)
                let p = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
                var planar = [Float](repeating: 0, count: 3 * tile * tile)
                for c in 0..<3 {
                    for y in 0..<tile {
                        let row = c * st[1] + y * st[2]
                        let dst = (c * tile + y) * tile
                        for x in 0..<tile { planar[dst + x] = p[row + x * st[3]] }
                    }
                }
                return planar
            }
        }
    }
    #else
    public static func releaseModel() {}

    public static func denoise(_ pixels: [UInt16], width: Int, height: Int,
                               onProgress: ((Int, Int) -> Void)? = nil) throws -> [UInt16] {
        throw RawImageError(message: "AI denoise is not available on this platform")
    }
    #endif
}
