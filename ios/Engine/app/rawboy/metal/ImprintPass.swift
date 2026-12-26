import Foundation
import Metal

/** The film frame or date stamp over the photo in the preview (ImprintOverlay), at any zoom. One per renderer; main thread. */
final class ImprintPass {
    /** Asks for another frame once an overlay is ready; without it (tests) a frame waits for its overlay. */
    var onReady: (() -> Void)?

    private struct Made: @unchecked Sendable {
        let overlay: ImprintOverlay
        let mul: MTLTexture
        let add: MTLTexture
    }

    /** Where the overlay lands, in clip space: left, top, width, height (y down). Helpers.metal has it too. */
    private struct Place { var x, y, w, h: Float }

    private static func pipeline(source: MTLBlendFactor, destination: MTLBlendFactor) -> MTLRenderPipelineState? {
        let ctx = MetalContext.shared
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = ctx.library.makeFunction(name: "imprintVertex")
        d.fragmentFunction = ctx.library.makeFunction(name: "imprintFragment")
        let c = d.colorAttachments[0]!
        c.pixelFormat = MetalContext.previewPixelFormat
        c.isBlendingEnabled = true
        c.sourceRGBBlendFactor = source
        c.destinationRGBBlendFactor = destination
        c.sourceAlphaBlendFactor = .zero
        c.destinationAlphaBlendFactor = .one
        return try? ctx.device.makeRenderPipelineState(descriptor: d)
    }

    private static let multiply = pipeline(source: .zero, destination: .sourceColor)
    private static let plus = pipeline(source: .one, destination: .one)
    private static let sampler: MTLSamplerState? = {
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .linear
        return MetalContext.shared.device.makeSamplerState(descriptor: s)
    }()

    private var made: Made?
    /** What [made] is, or was to be: a key that gives nothing isn't tried again and again. */
    private var madeFor: ImprintOverlay.Key?
    private var wanted: ImprintOverlay.Key?
    private var making = false

    /**
     * Draws [params]' imprint over the photo. [rect]: the part of it on screen, in pixels of the [viewWidth] x [viewHeight] view;
     * [shown]: that part in pixels of the picture (x, y, width, height).
     */
    func draw(_ encoder: MTLRenderCommandEncoder, _ params: ShaderParams, rect: [Float], shown: [Float], viewWidth: Int, viewHeight: Int) {
        guard let key = params.imprintKey else {
            wanted = nil
            made = nil
            madeFor = nil
            return
        }
        prepare(key)
        // Of an older look or text, the last one stands in while the new one is made; of another shape it wouldn't fit.
        guard let made, made.overlay.key.width == key.width, made.overlay.key.height == key.height,
              let multiply = Self.multiply, let plus = Self.plus, let sampler = Self.sampler else { return }
        let x0 = max(0, Int(rect[0].rounded(.down))), y0 = max(0, Int(rect[1].rounded(.down)))
        let x1 = min(viewWidth, Int((rect[0] + rect[2]).rounded(.up))), y1 = min(viewHeight, Int((rect[1] + rect[3]).rounded(.up)))
        guard x1 > x0, y1 > y0, shown[2] > 0, shown[3] > 0 else { return }
        // Pixels of the view per pixel of the picture, and per pixel of the overlay.
        let sx = rect[2] / shown[2], sy = rect[3] / shown[3]
        let ox = sx * Float(key.width) / Float(made.overlay.width), oy = sy * Float(key.height) / Float(made.overlay.height)
        let r = made.overlay.rect
        let left = rect[0] - shown[0] * sx + Float(r.x) * ox, top = rect[1] - shown[1] * sy + Float(r.y) * oy
        var place = Place(x: left / Float(viewWidth) * 2 - 1, y: 1 - top / Float(viewHeight) * 2,
                          w: Float(r.width) * ox / Float(viewWidth) * 2, h: Float(r.height) * oy / Float(viewHeight) * 2)
        encoder.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        encoder.setVertexBytes(&place, length: MemoryLayout<Place>.stride, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        for (pipeline, texture) in [(multiply, made.mul), (plus, made.add)] {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: viewWidth, height: viewHeight))
    }

    private func prepare(_ key: ImprintOverlay.Key) {
        wanted = key
        guard madeFor != key, !making else { return }
        guard onReady != nil else {
            made = Self.make(key)
            madeFor = key
            return
        }
        making = true
        DispatchQueue.global(qos: .userInitiated).async {
            let new = Self.make(key)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.making = false
                guard self.wanted != nil else { return }
                self.made = new
                self.madeFor = key
                self.onReady?()
            }
        }
    }

    private static func make(_ key: ImprintOverlay.Key) -> Made? {
        let overlay = ImprintOverlay.of(key)
        guard !overlay.mul.isEmpty, let commands = MetalContext.shared.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return nil }
        func texture(_ px: [UInt8]) -> MTLTexture? {
            let r = overlay.rect
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: r.width, height: r.height, mipmapped: true)
            d.usage = .shaderRead
            d.storageMode = .shared
            guard let t = MetalContext.shared.device.makeTexture(descriptor: d) else { return nil }
            t.replace(region: MTLRegionMake2D(0, 0, r.width, r.height), mipmapLevel: 0, withBytes: px, bytesPerRow: r.width * 4)
            if t.mipmapLevelCount > 1 { blit.generateMipmaps(for: t) }
            return t
        }
        let mul = texture(overlay.mul), add = texture(overlay.add)
        blit.endEncoding()
        commands.commit()
        guard let mul, let add else { return nil }
        return Made(overlay: overlay, mul: mul, add: add)
    }
}
