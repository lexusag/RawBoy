import Metal

/**
 * The light of Video mode's covers (shaders/cover_light.glsl): film leaks and lens flares, the same as a photo's, drawn over
 * what a render pass has drawn so far. The caller keeps the pass and its scissor.
 */
public final class CoverLight {
    private let pipelines: [MTLPixelFormat: MTLRenderPipelineState]

    /** For targets of [formats]; throws where the shaders can't be made on [device]. */
    public init(device: MTLDevice, formats: [MTLPixelFormat]) throws {
        let library = try device.makeDefaultLibrary(bundle: Bundle(for: CoverLight.self))
        var made: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for format in formats {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "passVertex")
            d.fragmentFunction = library.makeFunction(name: "coverLightFragment")
            let c = d.colorAttachments[0]!
            c.pixelFormat = format
            // Screen: 1 - (1 - picture)(1 - light).
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceColor
            c.sourceAlphaBlendFactor = .zero
            c.destinationAlphaBlendFactor = .one
            made[format] = try device.makeRenderPipelineState(descriptor: d)
        }
        pipelines = made
    }

    /** Where the picture lies in the target and how much of the light shows. */
    public struct Place {
        /** The picture's pixel at the target's pixel (0, 0), and picture pixels per target pixel. */
        public var x: Float
        public var y: Float
        public var scaleX: Float
        public var scaleY: Float
        public var show: Float = 1
        /** It ends at this target column, over [wipeSoft] pixels either side. */
        public var wipe: Float = .greatestFiniteMagnitude
        public var wipeSoft: Float = 1
        /** For targets of 8 bits: anything but 0 dithers, differently for each number. */
        public var dither: Float = 0

        public init(x: Float, y: Float, scaleX: Float, scaleY: Float) {
            (self.x, self.y, self.scaleX, self.scaleY) = (x, y, scaleX, scaleY)
        }
    }

    /**
     * Draws [leaks] (placed as [Censor.fitLeak] places them: free-standing) and [flares] of a picture of [width] × [height]
     * pixels. False when the target's format isn't one of ours.
     */
    @discardableResult
    public func draw(_ encoder: MTLRenderCommandEncoder, format: MTLPixelFormat, leaks: [FilmLeak], flares: [LensFlare],
                     width: Int, height: Int, at place: Place) -> Bool {
        guard let pipeline = pipelines[format] else { return false }
        encoder.setRenderPipelineState(pipeline)
        let free = Set(leaks.map(\.id))
        // As many at once as the shaders take; Screen makes the order and the grouping the same.
        for from in stride(from: 0, to: max(leaks.count, flares.count), by: FilmLeaks.maxLeaks) {
            let l = FilmLeaks.pack(Array(leaks.dropFirst(from).prefix(FilmLeaks.maxLeaks)), imageWidth: width, imageHeight: height, free: free)
            let f = LensFlares.pack(Array(flares.dropFirst(from).prefix(LensFlares.maxFlares)), imageWidth: width, imageHeight: height)
            guard l.count + f.count > 0 else { continue }
            var u = UniformBlock(size: DevelopLayout.coverLightBlockSize, layout: DevelopLayout.coverLightUniforms)
            u.vec4("uCoverAt", place.x, place.y, place.scaleX, place.scaleY)
            u.vec4("uCoverShow", place.show, min(place.wipe, 1e6), max(place.wipeSoft, 1e-3), place.dither)
            DevelopProgram.bindFilmLeaks(&u, l)
            DevelopProgram.bindFlares(&u, f)
            u.bytes.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: DevelopLayout.coverLightBufferIndex) }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        return true
    }
}
