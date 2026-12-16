import Foundation
import Metal

/** Post-capture / live preview look for 30 fps video long exposures (T5.2 & T5.3). */
public enum LongExposureLook: Int, CaseIterable, Equatable, Sendable, Identifiable {
    /** Running arithmetic mean (silky water, smooth clouds, clean noise). */
    case smooth = 0
    /** Running per-pixel maximum (bright light trails / star trails). */
    case trails = 1
    /** Motion-masked blend: clean averaged background (`mean`) with bright moving trails (`max`). */
    case hybrid = 2

    public var id: Int { rawValue }
}

/** Packed 16-bit linear Rec.2020 RGB output ready for `LinearDngWriter.write`. */
public struct LongExposureLinear16: Sendable {
    public let width: Int
    public let height: Int
    /** Interleaved `width * height * 3` `UInt16` samples in `[0...65535]`. */
    public let pixels: [UInt16]
    /** DNG `BaselineExposure` in EV (`log2(headroom)`, `0` when all pixels <= 1.0). */
    public let baselineExposure: Float
}

/**
 * Live Metal GPU accumulator for 30 fps video Long Exposure (Wave 6 / T5.2).
 *
 * Accumulates incoming linear Rec.2020 `rgba16Float` frames into three GPU textures:
 * - `meanTex` (`rgba32Float`): exact 32-bit running mean (no half-float drift over 300–900 frames)
 * - `maxTex` (`rgba16Float`): running per-channel maximum
 * - `diffTex` (`r16Float`): running peak positive luma excess over the mean (motion mask)
 *
 * Uses Tier-2 in-place `read_write` textures when supported (~54 MB at 1080p) and falls back cleanly to ping-pong
 * textures on GPUs without Tier-2 read-write texture support. Call `release()` immediately after reading back or
 * discarding so GPU memory is reclaimed right away.
 */
public final class LongExposureAccumulator: @unchecked Sendable {
    private struct AccumParams {
        var frameIndex: UInt32
    }

    private struct ComposeParams {
        var look: UInt32
        var gain: Float
    }

    private struct AppleLogParams {
        var scale: Float
    }

    private let ctx: MetalContext
    private let lock = NSLock()
    private let useInPlace: Bool

    private let accumInPlacePipeline: MTLComputePipelineState?
    private let accumPingPongPipeline: MTLComputePipelineState
    private let composePipeline: MTLComputePipelineState
    private let findPeakPipeline: MTLComputePipelineState
    private let packLinear16Pipeline: MTLComputePipelineState
    private let appleLogDecodePipeline: MTLComputePipelineState

    private var meanTex: [MTLTexture] = []
    private var maxTex: [MTLTexture] = []
    private var diffTex: [MTLTexture] = []
    private var currentSlot = 0
    private var widthValue = 0
    private var heightValue = 0
    private var frameCountValue = 0

    public var width: Int { lock.withLock { widthValue } }
    public var height: Int { lock.withLock { heightValue } }
    public var frameCount: Int { lock.withLock { frameCountValue } }
    public var hasTextures: Bool { lock.withLock { !meanTex.isEmpty } }

    public init(forcePingPong: Bool = false) throws {
        let ctx = MetalContext.shared
        self.ctx = ctx
        let tier2 = !forcePingPong && ctx.device.readWriteTextureSupport == .tier2
        self.useInPlace = tier2

        func makeCompute(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = ctx.library.makeFunction(name: name) else {
                throw MetalError(message: "missing Metal compute function \(name)")
            }
            return try ctx.device.makeComputePipelineState(function: fn)
        }

        self.accumInPlacePipeline = tier2 ? try makeCompute("leAccumulateInPlace") : nil
        self.accumPingPongPipeline = try makeCompute("leAccumulatePingPong")
        self.composePipeline = try makeCompute("leComposeKernel")
        self.findPeakPipeline = try makeCompute("leFindPeakKernel")
        self.packLinear16Pipeline = try makeCompute("lePackLinear16Kernel")
        self.appleLogDecodePipeline = try makeCompute("leAppleLogDecodeKernel")
    }

    /**
     * Encodes one incoming linear Rec.2020 `rgba16Float` frame into `commandBuffer`.
     * Allocates the running GPU textures lazily on the first frame; ignores mismatched dimensions.
     * Returns the new 1-based frame count (or `0` if skipped).
     */
    @discardableResult
    public func encodeAccumulate(commandBuffer: MTLCommandBuffer, input: MTLTexture) -> Int {
        lock.withLock {
            let w = input.width
            let h = input.height
            guard w >= 2, h >= 2 else { return 0 }
            if meanTex.isEmpty {
                guard allocateTexturesLocked(width: w, height: h) else { return 0 }
            }
            guard w == widthValue, h == heightValue else { return 0 }

            frameCountValue += 1
            var params = AccumParams(frameIndex: UInt32(frameCountValue))

            guard let enc = commandBuffer.makeComputeCommandEncoder() else { return frameCountValue }
            if useInPlace, let pipe = accumInPlacePipeline {
                enc.setComputePipelineState(pipe)
                enc.setTexture(input, index: 0)
                enc.setTexture(meanTex[0], index: 1)
                enc.setTexture(maxTex[0], index: 2)
                enc.setTexture(diffTex[0], index: 3)
                enc.setBytes(&params, length: MemoryLayout<AccumParams>.stride, index: 0)
                dispatch2D(enc, width: w, height: h)
            } else {
                let prev = currentSlot
                let next = 1 - currentSlot
                enc.setComputePipelineState(accumPingPongPipeline)
                enc.setTexture(input, index: 0)
                enc.setTexture(meanTex[prev], index: 1)
                enc.setTexture(maxTex[prev], index: 2)
                enc.setTexture(diffTex[prev], index: 3)
                enc.setTexture(meanTex[next], index: 4)
                enc.setTexture(maxTex[next], index: 5)
                enc.setTexture(diffTex[next], index: 6)
                enc.setBytes(&params, length: MemoryLayout<AccumParams>.stride, index: 0)
                dispatch2D(enc, width: w, height: h)
                currentSlot = next
            }
            enc.endEncoding()
            return frameCountValue
        }
    }

    /**
     * Composes the running `mean` / `max` / `diff` textures into `destination` (`rgba16Float`, `.shaderWrite`) for
     * live viewfinder preview. No-op before the first frame is accumulated.
     */
    public func encodeCompose(
        commandBuffer: MTLCommandBuffer,
        into destination: MTLTexture,
        look: LongExposureLook,
        gain: Float = 1.0
    ) {
        lock.withLock {
            guard frameCountValue > 0, !meanTex.isEmpty,
                  destination.width == widthValue, destination.height == heightValue else { return }
            let slot = useInPlace ? 0 : currentSlot
            var params = ComposeParams(look: UInt32(look.rawValue), gain: gain)
            guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
            enc.setComputePipelineState(composePipeline)
            enc.setTexture(meanTex[slot], index: 0)
            enc.setTexture(maxTex[slot], index: 1)
            enc.setTexture(diffTex[slot], index: 2)
            enc.setTexture(destination, index: 3)
            enc.setBytes(&params, length: MemoryLayout<ComposeParams>.stride, index: 0)
            dispatch2D(enc, width: widthValue, height: heightValue)
            enc.endEncoding()
        }
    }

    /**
     * Decodes an Apple Log RGB texture (`src`) into a linear Rec.2020 `rgba16Float` texture (`dst`) on the GPU
     * (matching `Helpers.metal`'s `appleLogDecode`).
     */
    public func encodeAppleLogDecode(
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        destination: MTLTexture,
        scale: Float = pow(2.0, -0.7)
    ) {
        guard source.width == destination.width, source.height == destination.height else { return }
        var params = AppleLogParams(scale: scale)
        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(appleLogDecodePipeline)
        enc.setTexture(source, index: 0)
        enc.setTexture(destination, index: 1)
        enc.setBytes(&params, length: MemoryLayout<AppleLogParams>.stride, index: 0)
        dispatch2D(enc, width: destination.width, height: destination.height)
        enc.endEncoding()
    }

    /**
     * Reads back a composed 16-bit Linear Rec.2020 RGB buffer (`[UInt16]`) plus `baselineExposure` EV for HDR
     * headroom (`> 1.0` highlights preserved without clipping). Synchronous GPU wait; run off the main thread.
     */
    public func readbackLinear16(look: LongExposureLook) throws -> LongExposureLinear16 {
        let snapshot: (w: Int, h: Int, mean: MTLTexture, max: MTLTexture, diff: MTLTexture) = try lock.withLock {
            guard frameCountValue > 0, !meanTex.isEmpty else {
                throw MetalError(message: "long exposure accumulator has no frames")
            }
            let slot = useInPlace ? 0 : currentSlot
            return (widthValue, heightValue, meanTex[slot], maxTex[slot], diffTex[slot])
        }

        let w = snapshot.w
        let h = snapshot.h
        let tgW = 16
        let tgH = 16
        let groupsX = (w + tgW - 1) / tgW
        let groupsY = (h + tgH - 1) / tgH
        let groupCount = groupsX * groupsY

        guard let peakBuf = ctx.device.makeBuffer(length: groupCount * MemoryLayout<Float>.stride, options: .storageModeShared),
              let peakCmd = ctx.queue.makeCommandBuffer(),
              let peakEnc = peakCmd.makeComputeCommandEncoder() else {
            throw MetalError(message: "failed to allocate peak reduction buffer")
        }
        var peakParams = ComposeParams(look: UInt32(look.rawValue), gain: 1.0)
        peakEnc.setComputePipelineState(findPeakPipeline)
        peakEnc.setTexture(snapshot.mean, index: 0)
        peakEnc.setTexture(snapshot.max, index: 1)
        peakEnc.setTexture(snapshot.diff, index: 2)
        peakEnc.setBuffer(peakBuf, offset: 0, index: 0)
        peakEnc.setBytes(&peakParams, length: MemoryLayout<ComposeParams>.stride, index: 1)
        peakEnc.dispatchThreadgroups(
            MTLSize(width: groupsX, height: groupsY, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
        )
        peakEnc.endEncoding()
        peakCmd.commit()
        peakCmd.waitUntilCompleted()
        if let err = peakCmd.error { throw err }

        let peakPtr = peakBuf.contents().bindMemory(to: Float.self, capacity: groupCount)
        var peak: Float = 0
        for i in 0..<groupCount {
            let v = peakPtr[i]
            if v.isFinite && v > peak { peak = v }
        }
        let headroom: Float = peak > 1.0 ? min(16.0, peak) : 1.0
        let baselineEv: Float = headroom > 1.0 ? log2(headroom) : 0.0

        let sampleCount = w * h * 3
        guard let outBuf = ctx.device.makeBuffer(length: sampleCount * MemoryLayout<UInt16>.stride, options: .storageModeShared),
              let packCmd = ctx.queue.makeCommandBuffer(),
              let packEnc = packCmd.makeComputeCommandEncoder() else {
            throw MetalError(message: "failed to allocate 16-bit readback buffer")
        }
        var packParams = ComposeParams(look: UInt32(look.rawValue), gain: 1.0 / headroom)
        packEnc.setComputePipelineState(packLinear16Pipeline)
        packEnc.setTexture(snapshot.mean, index: 0)
        packEnc.setTexture(snapshot.max, index: 1)
        packEnc.setTexture(snapshot.diff, index: 2)
        packEnc.setBuffer(outBuf, offset: 0, index: 0)
        packEnc.setBytes(&packParams, length: MemoryLayout<ComposeParams>.stride, index: 1)
        dispatch2D(packEnc, width: w, height: h)
        packEnc.endEncoding()
        packCmd.commit()
        packCmd.waitUntilCompleted()
        if let err = packCmd.error { throw err }

        let ptr = outBuf.contents().bindMemory(to: UInt16.self, capacity: sampleCount)
        let pixels = Array(UnsafeBufferPointer(start: ptr, count: sampleCount))
        return LongExposureLinear16(width: w, height: h, pixels: pixels, baselineExposure: baselineEv)
    }

    /**
     * Composes a half-float `PreviewImage` (`rgba16Float` -> RGB `UInt16` half-floats) for the post-capture look
     * picker so switching between Smooth / Trails / Hybrid renders instantaneously through `OffscreenDeveloper`.
     */
    public func makePreviewImage(look: LongExposureLook) throws -> PreviewImage {
        let snapshot: (w: Int, h: Int, mean: MTLTexture, max: MTLTexture, diff: MTLTexture) = try lock.withLock {
            guard frameCountValue > 0, !meanTex.isEmpty else {
                throw MetalError(message: "long exposure accumulator has no frames")
            }
            let slot = useInPlace ? 0 : currentSlot
            return (widthValue, heightValue, meanTex[slot], maxTex[slot], diffTex[slot])
        }
        let w = snapshot.w
        let h = snapshot.h
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        td.usage = [.shaderWrite, .shaderRead]
        td.storageMode = .shared
        guard let tex = ctx.device.makeTexture(descriptor: td),
              let cmd = ctx.queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else {
            throw MetalError(message: "failed to allocate preview texture")
        }
        var params = ComposeParams(look: UInt32(look.rawValue), gain: 1.0)
        enc.setComputePipelineState(composePipeline)
        enc.setTexture(snapshot.mean, index: 0)
        enc.setTexture(snapshot.max, index: 1)
        enc.setTexture(snapshot.diff, index: 2)
        enc.setTexture(tex, index: 3)
        enc.setBytes(&params, length: MemoryLayout<ComposeParams>.stride, index: 0)
        dispatch2D(enc, width: w, height: h)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw err }

        var rgba = [UInt16](repeating: 0, count: w * h * 4)
        tex.getBytes(&rgba, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        var rgb = [UInt16](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[i * 3 + 0] = rgba[i * 4 + 0] & 0x8000 != 0 ? 0 : rgba[i * 4 + 0]
            rgb[i * 3 + 1] = rgba[i * 4 + 1] & 0x8000 != 0 ? 0 : rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2] & 0x8000 != 0 ? 0 : rgba[i * 4 + 2]
        }
        return PreviewImage(width: w, height: h, pixels: rgb, fullWidth: w, fullHeight: h)
    }

    /** Immediately releases all GPU textures (`meanTex`, `maxTex`, `diffTex`) and resets the frame count. */
    public func release() {
        lock.withLock {
            meanTex.removeAll()
            maxTex.removeAll()
            diffTex.removeAll()
            currentSlot = 0
            widthValue = 0
            heightValue = 0
            frameCountValue = 0
        }
    }

    private func allocateTexturesLocked(width: Int, height: Int) -> Bool {
        let count = useInPlace ? 1 : 2
        func makeTex(_ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return ctx.device.makeTexture(descriptor: d)
        }
        var means: [MTLTexture] = []
        var maxes: [MTLTexture] = []
        var diffs: [MTLTexture] = []
        for _ in 0..<count {
            guard let m = makeTex(.rgba32Float), let mx = makeTex(.rgba16Float), let df = makeTex(.r16Float) else {
                return false
            }
            means.append(m)
            maxes.append(mx)
            diffs.append(df)
        }
        meanTex = means
        maxTex = maxes
        diffTex = diffs
        currentSlot = 0
        widthValue = width
        heightValue = height
        frameCountValue = 0
        return true
    }

    private func dispatch2D(_ encoder: MTLComputeCommandEncoder, width: Int, height: Int) {
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        let groups = MTLSize(
            width: (width + tg.width - 1) / tg.width,
            height: (height + tg.height - 1) / tg.height,
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
    }
}
