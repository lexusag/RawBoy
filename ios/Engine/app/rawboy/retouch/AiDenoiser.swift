import Foundation

#if canImport(CoreML)
import CoreML
#endif

/**
 * AI denoise (RawNIND Linear Rec.2020 UtNet2, CC-BY-4.0 weights, FP32 compute): runs tiled 512x512 inference with
 * 48 px overlap feathering on linear Rec.2020 half-float RGB buffers, stacked on top of RawBoy's wavelet denoise.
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
    public static let overlap = 48

    /** Evenly spaced tile start coordinates covering [0, size) with tiles of [tile] px and at least [overlap] px overlap. */
    public static func tileStarts(size: Int, tile: Int = tileSize, overlap: Int = overlap) -> [Int] {
        if size <= tile { return [0] }
        let stride = max(1, tile - overlap)
        let count = max(2, Int(ceil(Double(size - overlap) / Double(stride))) + 1)
        let span = size - tile
        return (0..<count).map { i in Int((Double(i * span) / Double(count - 1)).rounded()) }
    }

    /** 1D feather weight across a tile of length [valid] with optional left/right overlap ramps of [overlap] px. */
    public static func feather1D(valid: Int, overlap: Int = overlap, rampLeft: Bool, rampRight: Bool) -> [Float] {
        var w = [Float](repeating: 1, count: valid)
        let r = min(overlap, valid / 2)
        guard r > 0 else { return w }
        if rampLeft {
            for i in 0..<r { w[i] *= (Float(i) + 0.5) / Float(r) }
        }
        if rampRight {
            for i in 0..<r { w[valid - 1 - i] *= (Float(i) + 0.5) / Float(r) }
        }
        return w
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
            let v = max(0, min(65504, a * inv + b * t))
            out[i] = Float16(v).bitPattern
        }
        return out
    }

    #if canImport(CoreML)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: MLModel?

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

    /**
     * Runs tiled RawNIND Linear Rec.2020 denoising on [pixels] (linear Rec.2020 half-float RGB, [width] x [height]).
     * Call off the main thread. Polls `Task.isCancelled` between tiles.
     */
    public static func denoise(_ pixels: [UInt16], width: Int, height: Int,
                               onProgress: ((Int, Int) -> Void)? = nil) throws -> [UInt16] {
        let m = try model()
        let xs = tileStarts(size: width)
        let ys = tileStarts(size: height)
        let total = xs.count * ys.count
        let nPx = width * height
        var srcLin = [Float](repeating: 0, count: nPx * 3)
        for i in 0..<(nPx * 3) {
            let v = Float(Float16(bitPattern: pixels[i]))
            srcLin[i] = v.isFinite && v > 0 ? v : 0
        }

        let tile = tileSize
        let tilePx = tile * tile
        let inputArray = try MLMultiArray(shape: [1, 3, NSNumber(value: tile), NSNumber(value: tile)], dataType: .float32)
        let inPtr = inputArray.dataPointer.bindMemory(to: Float.self, capacity: 3 * tilePx)

        var acc = [Float](repeating: 0, count: nPx * 3)
        var wAcc = [Float](repeating: 0, count: nPx)
        var done = 0
        onProgress?(0, total)

        for (iy, y0) in ys.enumerated() {
            let validH = min(tile, height - y0)
            let wy = feather1D(valid: validH, rampLeft: iy > 0, rampRight: iy < ys.count - 1)
            for (ix, x0) in xs.enumerated() {
                if Task.isCancelled { throw CancellationError() }
                let validW = min(tile, width - x0)
                let wx = feather1D(valid: validW, rampLeft: ix > 0, rampRight: ix < xs.count - 1)

                for ty in 0..<tile {
                    let sy = y0 + (ty < validH ? ty : reflectIndex(ty, size: validH))
                    let rowOff = ty * tile
                    for tx in 0..<tile {
                        let sx = x0 + (tx < validW ? tx : reflectIndex(tx, size: validW))
                        let si = (sy * width + sx) * 3
                        let ti = rowOff + tx
                        inPtr[ti] = srcLin[si]
                        inPtr[tilePx + ti] = srcLin[si + 1]
                        inPtr[2 * tilePx + ti] = srcLin[si + 2]
                    }
                }

                let provider = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: inputArray)])
                let outFeat = try m.prediction(from: provider)
                guard let outArray = outFeat.featureValue(for: "output")?.multiArrayValue else {
                    throw RawImageError(message: "AI denoise model returned no output")
                }
                let outPtr = outArray.dataPointer.bindMemory(to: Float.self, capacity: 3 * tilePx)

                // RawNIND UtNet2 outputs at an arbitrary signed learned scale; accumulate signed until global gain match.
                for ty in 0..<validH {
                    let wRow = wy[ty]
                    let sy = y0 + ty
                    let tRow = ty * tile
                    for tx in 0..<validW {
                        let w = wRow * wx[tx]
                        let di = sy * width + (x0 + tx)
                        let ti = tRow + tx
                        acc[di * 3] += outPtr[ti] * w
                        acc[di * 3 + 1] += outPtr[tilePx + ti] * w
                        acc[di * 3 + 2] += outPtr[2 * tilePx + ti] * w
                        wAcc[di] += w
                    }
                }
                done += 1
                onProgress?(done, total)
            }
        }

        for i in 0..<nPx {
            let inv: Float = wAcc[i] > 0 ? 1 / wAcc[i] : 1
            acc[i * 3] *= inv
            acc[i * 3 + 1] *= inv
            acc[i * 3 + 2] *= inv
        }

        var inSum = 0.0
        var outSum = 0.0
        for i in 0..<(nPx * 3) {
            inSum += Double(srcLin[i])
            outSum += Double(acc[i])
        }
        let scale = abs(outSum) > 1e-12 ? Float(inSum / outSum) : 1
        var outHalf = [UInt16](repeating: 0, count: nPx * 3)
        for i in 0..<(nPx * 3) {
            let v = max(0, min(65504, acc[i] * scale))
            outHalf[i] = Float16(v).bitPattern
        }
        return outHalf
    }

    /**
     * Runs RawBoy's Metal WaveletDenoise (with [denoise]/[colorDenoise] 0..1) followed by RawNIND AI denoise,
     * returning both the wavelet base and the 100%-AI pixels so the caller can blend by AI strength instantly.
     */
    public static func denoiseAfterWavelet(_ pixels: [UInt16], width: Int, height: Int, pixelScale: Float,
                                           denoise: Float, colorDenoise: Float,
                                           onProgress: ((Int, Int) -> Void)? = nil) throws -> (base: [UInt16], ai: [UInt16]) {
        let base = WaveletDenoise.denoiseHalfRgb(pixels, width: width, height: height, pixelScale: pixelScale,
                                                 denoise: denoise, colorDenoise: colorDenoise)
        let ai = try self.denoise(base, width: width, height: height, onProgress: onProgress)
        return (base, ai)
    }
    #else
    public static func denoise(_ pixels: [UInt16], width: Int, height: Int,
                               onProgress: ((Int, Int) -> Void)? = nil) throws -> [UInt16] {
        throw RawImageError(message: "AI denoise is not available on this platform")
    }

    public static func denoiseAfterWavelet(_ pixels: [UInt16], width: Int, height: Int, pixelScale: Float,
                                           denoise: Float, colorDenoise: Float,
                                           onProgress: ((Int, Int) -> Void)? = nil) throws -> (base: [UInt16], ai: [UInt16]) {
        throw RawImageError(message: "AI denoise is not available on this platform")
    }
    #endif
}
