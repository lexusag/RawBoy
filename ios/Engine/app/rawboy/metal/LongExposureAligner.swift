import Foundation
import Metal

/**
 * Lines each frame of a handheld video long exposure up with the first (on the GPU, no readback), so what holds still
 * stays sharp while water and lights blur. Three steps: ±40 px in 4 px steps on a sparse grid, then ±4 px in 1 px
 * steps around that (a truncated difference, so movers and water don't pull the fit), then a sub-pixel homography
 * (8 parameters: shift, rotation, scale, shear, perspective) refined from the whole-pixel result by a robust
 * Gauss-Newton fit (`leLk*` kernels) and applied with a Catmull-Rom resample. The whole-pixel result is the floor: the
 * lowest-cost iterate wins, so the fit never ends worse than a plain shift. A homography fit that moves the frame
 * centre past 120 px (a different scene) is refused and the frame stays as it is. (The whole-pixel search itself only
 * spans ±44 px, so its own `maxShift` test in the pick kernel is a safeguard that cannot fire.) Water and anything else that moves is averaged out by the accumulation
 * itself (what holds still adds up sharp, the rest blurs), and the fit's weights keep it from steering by them.
 */
final class LongExposureAligner: @unchecked Sendable {
    static let coarseHalf = 10
    static let coarseStep = 4
    static let fineHalf = 4
    static let maxShift = 120
    static let lkIterations = 6
    static let lkGroups = 64
    static let lkValues = 46
    static let lkMargin = 8
    static let lkStride = 4

    private struct LkParams {
        var delta: Float
        var cap: Float
        var stride: Int32
        var margin: Int32
    }

    private struct LkSolveParams {
        var minCount: Float
        var finalPass: UInt32
        var scale: Float
        var maxShift: Float
    }

    private struct AlignParams {
        var step: Int32
        var half: Int32
        var stride: Int32
        var cap: Float
        var useCenter: UInt32
    }

    private struct PickParams {
        var step: Int32
        var half: Int32
        var lambda: Float
        var useCenter: UInt32
        var maxShift: Int32
    }

    private let ctx: MetalContext
    private let refPipeline: MTLComputePipelineState
    private let costPipeline: MTLComputePipelineState
    private let pickPipeline: MTLComputePipelineState
    private let applyPipeline: MTLComputePipelineState
    private let lkInitPipeline: MTLComputePipelineState
    private let lkAccumPipeline: MTLComputePipelineState
    private let lkSolvePipeline: MTLComputePipelineState
    private let lkApplyPipeline: MTLComputePipelineState
    private let lkState: MTLBuffer
    private let lkPartials: MTLBuffer
    private var refTex: MTLTexture?
    private var alignedTex: MTLTexture?
    /** Set when the reference could not be made: no later frame may become the reference (frame 1 stayed unaligned). */
    private var disabled = false
    private let coarseCosts: MTLBuffer
    private let fineCosts: MTLBuffer
    private let coarseShift: MTLBuffer
    private let fineShift: MTLBuffer
    /** The last frame's shift as the GPU found it: read only for tests and logs, after the command buffer ran. */
    var lastShift: SIMD2<Int32> {
        fineShift.contents().bindMemory(to: SIMD2<Int32>.self, capacity: 1).pointee
    }

    /** The last frame's homography: `I + P` read as (a b c d e f g h) in frame-centred coordinates / half the long
     *  side, and the cost it reached; read only for tests and logs, after the command buffer ran. */
    var lastHomography: (p: [Float], cost: Float) {
        let f = lkState.contents().bindMemory(to: Float.self, capacity: 17)
        return (Array(UnsafeBufferPointer(start: f + 8, count: 8)), f[16])
    }

    init() throws {
        let ctx = MetalContext.shared
        self.ctx = ctx
        func make(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = ctx.library.makeFunction(name: name) else {
                throw MetalError(message: "missing Metal compute function \(name)")
            }
            return try ctx.device.makeComputePipelineState(function: fn)
        }
        refPipeline = try make("leAlignRefKernel")
        costPipeline = try make("leAlignCostKernel")
        pickPipeline = try make("leAlignPickKernel")
        applyPipeline = try make("leAlignApplyKernel")
        lkInitPipeline = try make("leLkInitKernel")
        lkAccumPipeline = try make("leLkAccumKernel")
        lkSolvePipeline = try make("leLkSolveKernel")
        lkApplyPipeline = try make("leLkApplyKernel")
        let coarseN = (2 * Self.coarseHalf + 1) * (2 * Self.coarseHalf + 1)
        let fineN = (2 * Self.fineHalf + 1) * (2 * Self.fineHalf + 1)
        guard let a = ctx.device.makeBuffer(length: coarseN * 4, options: .storageModePrivate),
              let b = ctx.device.makeBuffer(length: fineN * 4, options: .storageModePrivate),
              let c = ctx.device.makeBuffer(length: 8, options: .storageModeShared),
              let d = ctx.device.makeBuffer(length: 8, options: .storageModeShared),
              let e = ctx.device.makeBuffer(length: 17 * 4, options: .storageModeShared),
              let f = ctx.device.makeBuffer(length: Self.lkGroups * Self.lkValues * 4, options: .storageModePrivate) else {
            throw MetalError(message: "failed to allocate alignment buffers")
        }
        coarseCosts = a
        fineCosts = b
        coarseShift = c
        fineShift = d
        lkState = e
        lkPartials = f
        memset(e.contents(), 0, 17 * 4)
        memset(c.contents(), 0, 8)
        memset(d.contents(), 0, 8)
    }

    /**
     * Encodes the alignment of `input` and returns the moved frame, or `input` itself for the first frame (which
     * becomes the reference) and when a texture can't be made.
     */
    func encode(commandBuffer: MTLCommandBuffer, input: MTLTexture) -> MTLTexture {
        let w = input.width
        let h = input.height
        if disabled { return input }
        if let ref = refTex, ref.width != w || ref.height != h { return input }
        func make(_ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return ctx.device.makeTexture(descriptor: d)
        }
        guard let ref = refTex else {
            guard let tex = make(.r16Float), let aligned = make(.rgba16Float),
                  let enc = commandBuffer.makeComputeCommandEncoder() else {
                // Adopting a later frame as the reference would align the rest to it and leave the first one off.
                disabled = true
                return input
            }
            refTex = tex
            alignedTex = aligned
            enc.setComputePipelineState(refPipeline)
            enc.setTexture(input, index: 0)
            enc.setTexture(tex, index: 1)
            dispatch2D(enc, width: w, height: h)
            enc.endEncoding()
            return input
        }
        guard let aligned = alignedTex, let enc = commandBuffer.makeComputeCommandEncoder() else { return input }

        var coarse = AlignParams(step: Int32(Self.coarseStep), half: Int32(Self.coarseHalf), stride: 8, cap: 0.06, useCenter: 0)
        var fine = AlignParams(step: 1, half: Int32(Self.fineHalf), stride: 4, cap: 0.06, useCenter: 1)
        var pickCoarse = PickParams(step: Int32(Self.coarseStep), half: Int32(Self.coarseHalf), lambda: 0.00004,
                                    useCenter: 0, maxShift: Int32(Self.maxShift))
        var pickFine = PickParams(step: 1, half: Int32(Self.fineHalf), lambda: 0.00004, useCenter: 1,
                                  maxShift: Int32(Self.maxShift))
        let coarseN = (2 * Self.coarseHalf + 1) * (2 * Self.coarseHalf + 1)
        let fineN = (2 * Self.fineHalf + 1) * (2 * Self.fineHalf + 1)

        func cost(_ p: inout AlignParams, centre: MTLBuffer, into buffer: MTLBuffer, count: Int) {
            enc.setComputePipelineState(costPipeline)
            enc.setTexture(ref, index: 0)
            enc.setTexture(input, index: 1)
            enc.setBuffer(centre, offset: 0, index: 0)
            enc.setBuffer(buffer, offset: 0, index: 1)
            enc.setBytes(&p, length: MemoryLayout<AlignParams>.stride, index: 2)
            enc.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        }
        func pick(_ p: inout PickParams, costs: MTLBuffer, centre: MTLBuffer, into out: MTLBuffer) {
            enc.setComputePipelineState(pickPipeline)
            enc.setBuffer(costs, offset: 0, index: 0)
            enc.setBuffer(centre, offset: 0, index: 1)
            enc.setBuffer(out, offset: 0, index: 2)
            enc.setBytes(&p, length: MemoryLayout<PickParams>.stride, index: 3)
            enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        }
        cost(&coarse, centre: coarseShift, into: coarseCosts, count: coarseN)
        pick(&pickCoarse, costs: coarseCosts, centre: coarseShift, into: coarseShift)
        cost(&fine, centre: coarseShift, into: fineCosts, count: fineN)
        pick(&pickFine, costs: fineCosts, centre: coarseShift, into: fineShift)

        // Sub-pixel homography from the whole-pixel shift.
        var scale = 0.5 * Float(max(w, h))
        enc.setComputePipelineState(lkInitPipeline)
        enc.setBuffer(fineShift, offset: 0, index: 0)
        enc.setBuffer(lkState, offset: 0, index: 1)
        enc.setBytes(&scale, length: 4, index: 2)
        enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        let gw = max(1, (w - 2 * Self.lkMargin) / Self.lkStride)
        let gh = max(1, (h - 2 * Self.lkMargin) / Self.lkStride)
        let minCount = Float(gw * gh) * 0.5
        for it in 0...Self.lkIterations {
            // Wide gradients first (a basin of a couple of pixels), then fine ones.
            var lk = LkParams(delta: it < 3 ? 2.0 : 1.0, cap: 0.03, stride: Int32(Self.lkStride), margin: Int32(Self.lkMargin))
            var solve = LkSolveParams(minCount: minCount, finalPass: it == Self.lkIterations ? 1 : 0, scale: scale,
                                      maxShift: Float(Self.maxShift))
            enc.setComputePipelineState(lkAccumPipeline)
            enc.setTexture(ref, index: 0)
            enc.setTexture(input, index: 1)
            enc.setBuffer(lkState, offset: 0, index: 0)
            enc.setBuffer(lkPartials, offset: 0, index: 1)
            enc.setBytes(&lk, length: MemoryLayout<LkParams>.stride, index: 2)
            enc.dispatchThreadgroups(MTLSize(width: Self.lkGroups, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            enc.setComputePipelineState(lkSolvePipeline)
            enc.setBuffer(lkPartials, offset: 0, index: 0)
            enc.setBuffer(lkState, offset: 0, index: 1)
            enc.setBytes(&solve, length: MemoryLayout<LkSolveParams>.stride, index: 2)
            enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        }
        enc.setComputePipelineState(lkApplyPipeline)
        enc.setTexture(input, index: 0)
        enc.setTexture(aligned, index: 1)
        enc.setBuffer(lkState, offset: 0, index: 0)
        dispatch2D(enc, width: w, height: h)
        enc.endEncoding()
        return aligned
    }

    func release() {
        refTex = nil
        alignedTex = nil
    }

    private func dispatch2D(_ encoder: MTLComputeCommandEncoder, width: Int, height: Int) {
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        encoder.dispatchThreadgroups(
            MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1), threadsPerThreadgroup: tg)
    }
}
