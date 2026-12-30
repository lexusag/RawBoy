import Accelerate
import Foundation
import Metal
import RawBoyNative

/**
 * The first half of FrameDeveloper: a frame's file to a scene-linear picture on the GPU, upright and no larger than the video needs,
 * and the small copies the develop reads. Thread-safe: reading a file runs on the caller's thread, the GPU part one frame at a time
 * (its working textures, ~150 MB at 12 MP, are there once).
 */
final class MosaicDevelop: @unchecked Sendable {
    /** Matches MosaicDevelop.metal's MosaicUniforms. */
    private struct Uniforms {
        var size: SIMD2<Int32>
        var origin: SIMD2<Int32>
        var stride: Int32
        var colour: SIMD4<Int32>
        var black: SIMD4<Float>
        var gain: SIMD4<Float>
        var clip: SIMD4<Float>
        var blown: SIMD4<Float>
        var red: SIMD4<Float>
        var green: SIMD4<Float>
        var blue: SIMD4<Float>
        var keepBelow: Float
        var nearBlack: Float
        var noiseScale: Float
        var noiseOffset: Float
        var grid: SIMD4<Float>
        var points: SIMD2<Int32>
    }

    private struct Copy {
        var size: SIMD2<Int32>
        var boost: Int32
        var unit: Float
    }

    /** As far as a finished photo's white counts as light to scatter: color_math's kDisplayScatterWhite. */
    private static let displayScatterWhite: Float = 2.5

    struct Result {
        let texture: MTLTexture
        let base: PreviewImage
        let bloom: BloomSources
    }

    private let ctx = MetalContext.shared
    let pool = MetalPool()
    private let balance: MTLComputePipelineState
    private let greens: MTLComputePipelineState
    private let colours: MTLComputePipelineState
    private let copies: MTLComputePipelineState
    private let blocks: MTLComputePipelineState
    private let greying: MTLComputePipelineState
    private let display: MTLComputePipelineState
    private let turn: MTLRenderPipelineState
    private let lock = NSLock()
    private var cfa: MTLTexture?
    private var green: MTLTexture?
    private var picture: MTLTexture?

    init() throws {
        let context = ctx
        func compute(_ name: String) throws -> MTLComputePipelineState {
            guard let f = context.library.makeFunction(name: name) else { throw MetalError(message: "no \(name)") }
            return try context.device.makeComputePipelineState(function: f)
        }
        balance = try compute("mosaicBalance")
        greens = try compute("mosaicGreen")
        colours = try compute("mosaicColours")
        copies = try compute("mosaicCopy")
        blocks = try compute("mosaicBlocks")
        greying = try compute("mosaicGrey")
        display = try compute("mosaicDisplay")
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = context.library.makeFunction(name: "passVertex")
        d.fragmentFunction = context.library.makeFunction(name: "mosaicTurnFragment")
        d.colorAttachments[0].pixelFormat = .rgba16Float
        turn = try context.device.makeRenderPipelineState(descriptor: d)
    }

    private func texture(_ old: MTLTexture?, _ format: MTLPixelFormat, _ w: Int, _ h: Int) throws -> MTLTexture {
        if let old, old.width == w, old.height == h, old.pixelFormat == format { return old }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        guard let t = ctx.device.makeTexture(descriptor: d) else { throw MetalError(message: "not enough memory for a frame") }
        return t
    }

    private func run(_ commands: MTLCommandBuffer, _ pipeline: MTLComputePipelineState, _ textures: [Int: MTLTexture], _ w: Int, _ h: Int,
                     _ bind: (MTLComputeCommandEncoder) -> Void) throws {
        guard let e = commands.makeComputeCommandEncoder() else { throw MetalError(message: "cannot encode a frame") }
        e.setComputePipelineState(pipeline)
        for (i, t) in textures { e.setTexture(t, index: i) }
        bind(e)
        e.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth)), depth: 1))
        e.endEncoding()
    }

    /**
     * [mosaic] as a picture of [width] x [height] (upright). [grey]: RawImage.desaturateShadows' range in noise sigmas, high 0 = off;
     * the full decode has it done already.
     */
    func picture(_ mosaic: MosaicFrame, width: Int, height: Int, grey: (low: Float, high: Float)) throws -> Result {
        let m = mosaic.info, w = Int(m.width), h = Int(m.height)
        let raw = mosaic.samples
        guard let shading = ctx.makeTexture(.rgba32Float, Int(m.pointsH), Int(m.pointsV)) else { throw MetalError(message: "not enough memory for a frame") }
        var rgba = [Float](repeating: 1, count: Int(m.pointsH * m.pointsV) * 4)
        for i in 0..<Int(m.pointsH * m.pointsV) { for c in 0..<3 { rgba[i * 4 + c] = mosaic.gains[i * 3 + c] } }
        shading.replace(region: MTLRegionMake2D(0, 0, shading.width, shading.height), mipmapLevel: 0, withBytes: rgba, bytesPerRow: shading.width * 16)
        let r = m.toRec2020
        var u = Uniforms(size: SIMD2(m.width, m.height), origin: SIMD2(m.left, m.top), stride: Int32(mosaic.stride),
                         colour: SIMD4(m.colour.0, m.colour.1, m.colour.2, m.colour.3),
                         black: SIMD4(m.black.0, m.black.1, m.black.2, 0), gain: SIMD4(m.gain.0, m.gain.1, m.gain.2, 0),
                         clip: SIMD4(m.clip.0, m.clip.1, m.clip.2, 0),
                         blown: SIMD4(m.blown.0, m.blown.1, m.blown.2, 0), red: SIMD4(r.0, r.1, r.2, 0), green: SIMD4(r.3, r.4, r.5, 0),
                         blue: SIMD4(r.6, r.7, r.8, 0), keepBelow: m.keepBelow, nearBlack: m.nearBlack,
                         noiseScale: mosaic.noise.scale, noiseOffset: mosaic.noise.offset,
                         grid: SIMD4(m.spacingH, m.spacingV, m.originH, m.originV), points: SIMD2(m.pointsH, m.pointsV))
        return try finish(width, height, orientation: mosaic.image.lens.orientation, fullWidth: mosaic.image.width, fullHeight: mosaic.image.height, grey: grey) { commands in
            let size = MemoryLayout<Uniforms>.stride
            cfa = try texture(cfa, .r16Float, w, h)
            try run(commands, balance, [0: cfa!], w, h) { e in
                e.setBuffer(raw, offset: 0, index: 0)
                e.setBytes(&u, length: size, index: 1)
            }
            green = try texture(green, .rg16Float, w, h)
            picture = try texture(picture, .rgba16Float, w, h)
            try run(commands, greens, [0: cfa!, 1: green!], w, h) { $0.setBytes(&u, length: size, index: 0) }
            try run(commands, colours, [1: green!, 2: shading, 3: picture!], w, h) { $0.setBytes(&u, length: size, index: 0) }
            return picture!
        }
    }

    /** A finished photo as a picture of [width] x [height] (upright). */
    func picture(_ photo: PictureFrame, width: Int, height: Int) throws -> Result {
        guard let curve = PictureFrame.toScene else { throw MetalError(message: "no way back to light") }
        let pixels = try photo.pixels(across: width, pool)
        defer { pool.recycle(pixels.buffer) }
        var size = SIMD2(Int32(pixels.width), Int32(pixels.height)), points = Int32(curve.count)
        return try finish(width, height, orientation: photo.lens.orientation, fullWidth: photo.width, fullHeight: photo.height, display: true) { commands in
            picture = try texture(picture, .rgba16Float, pixels.width, pixels.height)
            try run(commands, display, [0: picture!], pixels.width, pixels.height) { e in
                e.setBuffer(pixels.buffer, offset: 0, index: 0)
                e.setBytes(&size, length: 8, index: 1)
                e.setBytes(curve, length: curve.count * 4, index: 2)
                e.setBytes(&points, length: 4, index: 3)
            }
            return picture!
        }
    }

    /** A decoded [image] (already upright) as a picture of [width] x [height]. */
    func picture(_ image: RawImage, width: Int, height: Int) throws -> Result {
        let w = image.width, h = image.height
        guard let buffer = pool.buffer(w * h * 8) else {
            throw MetalError(message: "not enough memory for a frame")
        }
        defer { pool.recycle(buffer) }
        let rgb = UnsafeMutablePointer<UInt16>.allocate(capacity: w * h * 3)
        defer { rgb.deallocate() }
        guard image.copyTile(x: 0, y: 0, w: w, h: h, out: rgb) else { throw MetalError(message: "the frame was closed") }
        var from = vImage_Buffer(data: rgb, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 6)
        var to = vImage_Buffer(data: buffer.contents(), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 8)
        // Half floats carried as they are; alpha 1.
        guard vImageConvert_RGB16UtoRGBA16U(&from, nil, 0x3C00, &to, false, vImage_Flags(kvImageDoNotTile)) == kvImageNoError else {
            throw MetalError(message: "cannot copy the frame")
        }
        return try finish(width, height, orientation: 1, fullWidth: w, fullHeight: h, grey: (0, 0), display: image.displayReferred) { commands in
            picture = try texture(picture, .rgba16Float, w, h)
            guard let e = commands.makeBlitCommandEncoder() else { throw MetalError(message: "cannot encode a frame") }
            e.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: w * 8, sourceBytesPerImage: w * h * 8,
                   sourceSize: MTLSize(width: w, height: h, depth: 1), to: picture!, destinationSlice: 0, destinationLevel: 0,
                   destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            e.endEncoding()
            return picture!
        }
    }

    private func wait(_ commands: MTLCommandBuffer) throws {
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw MetalError(message: "a frame failed: \(error.localizedDescription)") }
    }

    /** What is left of a neighbour-to-neighbour difference in the full decode, whose demosaic is softer in noise. */
    private static let softness: Float = 1.12

    /** The noise of the darkest fifth of the blocks (mosaicBlocks), as rb_shadow_desaturate measures it. */
    static func shadowSigma(_ blocks: UnsafeBufferPointer<SIMD4<Float>>) -> Float {
        let dark = blocks.filter { $0.x.isFinite && $0.z.isFinite }.sorted { $0.x < $1.x }.prefix(blocks.count / 5)
        guard blocks.count >= 10 else { return 0 }
        var s1 = 0.0, s2 = 0.0, n = 0.0
        for b in dark {
            s1 += Double(b.y)
            s2 += Double(b.z)
            n += Double(b.w)
        }
        return n < 100 ? 0 : Float((max(0, s2 / n - (s1 / n) * (s1 / n)) / 2).squareRoot())
    }

    /** Runs [make], turns and scales what it made into a texture of the frame's own, and takes the small copies of that. */
    private func finish(_ width: Int, _ height: Int, orientation: Int, fullWidth: Int, fullHeight: Int,
                        grey: (low: Float, high: Float) = (0, 0), display: Bool = false,
                        _ make: (MTLCommandBuffer) throws -> MTLTexture) throws -> Result {
        guard let out = pool.texture(width, height) else { throw MetalError(message: "not enough memory for a frame") }
        func small(_ side: Int) -> (w: Int, h: Int) {
            let scale = min(1, Double(side) / Double(max(fullWidth, fullHeight)))
            return (max(1, Int((Double(fullWidth) * scale).rounded())), max(1, Int((Double(fullHeight) * scale).rounded())))
        }
        let base = small(PhotoSession.baseMaxDimension), tail = small(PhotoSession.bloomTailMaxDimension)
        let sizes = [(base, false), (base, true), (tail, true)]
        let buffers = try sizes.map { size, _ in
            guard let b = ctx.device.makeBuffer(length: size.w * size.h * 6, options: .storageModeShared) else { throw MetalError(message: "not enough memory for a frame") }
            return b
        }
        try lock.withLock {
            guard var commands = ctx.queue.makeCommandBuffer() else { throw MetalError(message: "cannot encode a frame") }
            let source = try make(commands)
            var o = Int32(orientation)
            if grey.high > grey.low, grey.low > 0 {
                let across = source.width / 16, down = source.height / 16
                guard let sums = ctx.device.makeBuffer(length: max(1, across * down) * 16, options: .storageModeShared) else {
                    throw MetalError(message: "not enough memory for a frame")
                }
                var n = Int32(across)
                try run(commands, blocks, [0: source], across, down) { e in
                    e.setBuffer(sums, offset: 0, index: 0)
                    e.setBytes(&n, length: 4, index: 1)
                }
                try wait(commands)
                let sigma = Self.softness * Self.shadowSigma(UnsafeBufferPointer(start: sums.contents().bindMemory(to: SIMD4<Float>.self, capacity: across * down),
                                                                              count: across * down))
                var range = SIMD2(grey.low * sigma, grey.high * sigma)
                guard let next = ctx.queue.makeCommandBuffer() else { throw MetalError(message: "cannot encode a frame") }
                commands = next
                if sigma > 0 {
                    try run(commands, greying, [0: source], source.width, source.height) { $0.setBytes(&range, length: 8, index: 0) }
                }
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = out
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { throw MetalError(message: "cannot encode a frame") }
            e.setRenderPipelineState(turn)
            e.setFragmentTexture(source, index: 0)
            e.setFragmentBytes(&o, length: 4, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
            for ((size, boost), buffer) in zip(sizes, buffers) {
                var c = Copy(size: SIMD2(Int32(size.w), Int32(size.h)), boost: boost ? 1 : 0,
                             unit: display ? Self.displayScatterWhite : 1)
                try run(commands, copies, [0: out], size.w, size.h) { e in
                    e.setBuffer(buffer, offset: 0, index: 0)
                    e.setBytes(&c, length: MemoryLayout<Copy>.stride, index: 1)
                }
            }
            try wait(commands)
        }
        func preview(_ i: Int) -> PreviewImage {
            let (w, h) = sizes[i].0
            let p = buffers[i].contents().bindMemory(to: UInt16.self, capacity: w * h * 3)
            return PreviewImage(width: w, height: h, pixels: Array(UnsafeBufferPointer(start: p, count: w * h * 3)), fullWidth: fullWidth, fullHeight: fullHeight)
        }
        return Result(texture: out, base: preview(0), bloom: BloomSources(halo: preview(1), tail: BloomTail.scatter(preview(2))))
    }
}
