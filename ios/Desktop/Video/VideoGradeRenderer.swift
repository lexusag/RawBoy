import CoreGraphics
import CoreVideo
import Foundation
import Metal
import RawBoyEngine

/** A clip's grade as the shader takes it: [VideoGrade] with its source format resolved and its LUTs named. */
struct ResolvedVideoGrade: Equatable, Sendable {
    var mode: Int32 = 0
    var input: Int32 = 0
    var exposureEv: Float = 0
    var contrast: Float = 1
    var strength: Float = 1
    var grain: Float = 0
    var temperature: Float = 0
    var tint: Float = 0
    var saturation: Float = 1
    var shadows: Float = 0
    var highlights: Float = 0
    /** A look's LUT id (mode 1). */
    var lookId: String?
    /** A film stock id (mode 2). */
    var filmId: String?

    init(_ g: VideoGrade, source: VideoSourceFormat) {
        mode = g.kind.shaderMode
        input = source.shaderInput
        exposureEv = Float(g.exposureEv)
        contrast = Float(g.contrast)
        strength = Float(g.strength)
        grain = Float(g.grain)
        temperature = Float(g.temperature)
        tint = Float(g.tint)
        saturation = Float(g.saturation)
        shadows = Float(g.shadows)
        highlights = Float(g.highlights)
        if g.kind == .look { lookId = g.choice }
        if g.kind == .film { filmId = g.choice }
        // A look or stock with nothing picked shows the source as it is.
        if (g.kind == .look && lookId == nil) || (g.kind == .film && filmId == nil) { mode = 0 }
    }

    /** The same clip before its grade: a flat one as a normal picture (the divider's left side). */
    var ungraded: ResolvedVideoGrade {
        var g = ResolvedVideoGrade(VideoGrade(), source: .rec709)
        g.input = input
        g.mode = input == 0 ? 0 : 3
        return g
    }
}

/** The shader's uniform block; the layout matches `VGUniforms` in [VideoGradeRenderer.source]. */
private struct VGUniforms {
    var rect: SIMD4<Float>
    var ev: Float, contrast: Float, strength: Float, grain: Float
    var frame: Float, lookSize: Float, filmSize: Float, printSize: Float
    var mode: Int32, input: Int32, turns: Int32, flip: Int32
    var dMin: SIMD4<Float>
    var dMax: SIMD4<Float>
    /** x: opacity (blended over what is drawn), y: gain (towards black), z: towards white, w: a wipe's edge (> 1 = none). */
    var extra: SIMD4<Float>
    /** Where the layer lies in the frame: x, y, w, h. */
    var place: SIMD4<Float>
    /** x: temperature, y: tint, z: saturation, w: shadows. */
    var tone: SIMD4<Float>
    /** x: highlights, y: a light's progress 0..1, z: its seed, w: the frame's width / height. */
    var more: SIMD4<Float>
    /** x: what is drawn ([VideoLayerDraw.Kind]), y: covers, z: 1 = the blurred copy, w: bit 0 dither, bit 1 clipping marks. */
    var kind: SIMD4<Int32>
    /** Camera primaries to BT.2020, columns. */
    var gamut0: SIMD4<Float>, gamut1: SIMD4<Float>, gamut2: SIMD4<Float>
    /** The displayed picture's size over its long side, the ground copy's pixels on that side, and the turn of [rect] (radians). */
    var picture: SIMD4<Float>
    /** Covers ([VideoCover.most]): centre and radii in the displayed picture; then what [VideoCoverGround] says. */
    var boxes: (Eight, Eight)
    var looks: (Eight, Eight)
    /** Skin retouch: x: faces, y: how much, z: the stored frame's long side in pixels, w: the ground copy's. */
    var retouch: SIMD4<Float>
    /** Five for each face ([VideoGradeRenderer.uniforms(of:)]). */
    var faces: (Four, Four, Four, Four, Four)

    typealias Four = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    typealias Eight = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

    static func sixteen(_ v: [SIMD4<Float>]) -> (Eight, Eight) {
        func at(_ i: Int) -> SIMD4<Float> { i < v.count ? v[i] : .zero }
        func eight(_ i: Int) -> Eight { (at(i), at(i + 1), at(i + 2), at(i + 3), at(i + 4), at(i + 5), at(i + 6), at(i + 7)) }
        return (eight(0), eight(8))
    }

    static func twenty(_ v: [SIMD4<Float>]) -> (Four, Four, Four, Four, Four) {
        func at(_ i: Int) -> SIMD4<Float> { i < v.count ? v[i] : .zero }
        func four(_ i: Int) -> Four { (at(i), at(i + 1), at(i + 2), at(i + 3)) }
        return (four(0), four(4), four(8), four(12), four(16))
    }
}

/** Where one layer of an output frame comes from. */
enum VideoLayerSource {
    /** A decoded video frame. */
    case frame(CVPixelBuffer)
    case photo(MTLTexture)
    /** A title or caption: drawn as it is, premultiplied. */
    case picture(MTLTexture)
    case colour(SIMD3<Float>)
    /** A light, [progress] 0..1 through its time. */
    case light(VideoLightKind, progress: Float, seed: Int)
}

/** One layer of an output frame: its picture, grade, turn, mirror and framing, how opaque and how dark, and its place. */
struct VideoLayerDraw {
    var source: VideoLayerSource
    var grade: ResolvedVideoGrade
    var turns: Int
    var flip: Bool
    var rect: SIMD4<Float>
    /** Turns [rect] round its own middle: radians, clockwise in the picture as shown. */
    var tilt: Float = 0
    var opacity: Float = 1
    var gain: Float = 1
    /** Towards white, 0..1 (a dip to white). */
    var white: Float = 0
    /** x, y, w, h in fractions of the frame. */
    var place = SIMD4<Float>(0, 0, 1, 1)
    /** A wipe shows the layer left of this (fraction of the frame); above 1 = all of it. */
    var wipe: Float = 2
    var screen = false
    /** Draws the picture's blurred copy (behind one that doesn't fill the frame). */
    var blurred = false
    var covers: [VideoCoverDraw] = []
    /** Faces whose skin is smoothed, by [retouch] (0..1). */
    var faces: [VideoFaceDraw] = []
    var retouch: Float = 0
    var denoise = VideoClipDenoise()
    /** Which frame this is, for the denoise over time; nil = a still picture, denoised by itself. */
    var denoiseFrame: VideoDenoiseFrame?

    init(source: VideoLayerSource, grade: ResolvedVideoGrade = ResolvedVideoGrade(VideoGrade(), source: .rec709), turns: Int = 0,
         flip: Bool = false, rect: SIMD4<Float> = SIMD4(0, 0, 1, 1)) {
        self.source = source
        self.grade = grade
        self.turns = turns
        self.flip = flip
        self.rect = rect
    }
}

/** What only the preview shows. */
struct VideoPreviewAids: Equatable, Sendable {
    /** Left of this (fraction of the frame) the clips are ungraded; 0 = off. */
    var divider: Double = 0
    /** Marks burnt-out and blocked-up parts. */
    var clipping = false
    /** Is handed each finished frame (the scopes). */
    var tap: VideoScopeTap?
}

/** Keeps the last frame the preview drew, for the scopes to read when they like. */
final class VideoScopeTap: Equatable, @unchecked Sendable {
    private let lock = NSLock()
    private var frame: CVPixelBuffer?

    static func == (a: VideoScopeTap, b: VideoScopeTap) -> Bool { a === b }

    func put(_ f: CVPixelBuffer) { lock.withLock { frame = f } }

    /** The newest frame since the last call, nil when none came. */
    func take() -> CVPixelBuffer? {
        lock.withLock {
            defer { frame = nil }
            return frame
        }
    }
}

/**
 * Grades video frames on the GPU: the web Video page's grade (`web/src/video/render.ts`, FRAG: Rec.709 / Apple Log /
 * HLG in, exposure, contrast, a look LUT or a film stock's film + print LUTs, strength, grain) ported to Metal, plus the
 * clip's turn (the track's preferred transform) and its reframing. Keep the maths in step with `render.ts`: with the
 * Mac's own controls (white balance, saturation, shadows, highlights, the makers' logs, covers, titles, lights) untouched
 * it draws the same pixels.
 * Used by the playback / export compositor from AVFoundation's threads: encoding is serialised by a lock.
 */
final class VideoGradeRenderer: @unchecked Sendable {
    static let shared: VideoGradeRenderer? = try? VideoGradeRenderer()

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    /** By the target's format: 8 bits a channel for the player, half floats for 10-bit exports; normal and screen. */
    private var pipelines: [MTLPixelFormat: (over: MTLRenderPipelineState, screen: MTLRenderPipelineState)] = [:]
    private let smallPipeline: MTLRenderPipelineState
    private let smallSampler: MTLSamplerState
    private let groundPipeline: MTLRenderPipelineState
    private let groundSampler: MTLSamplerState
    private let coverLight: CoverLight
    private let denoiser: VideoClipDenoiser
    /** Small copies are used within one frame; a few turn round. */
    private var smalls = CopyRing()
    private var grounds = CopyRing()
    private let photoLock = NSLock()
    private var photos: [String: MTLTexture] = [:]
    private var photoOrder: [String] = []
    private let sampler: MTLSamplerState
    private let lutSampler: MTLSamplerState
    private var cache: CVMetalTextureCache?
    private let empty3D: MTLTexture
    private let emptyPicture: MTLTexture
    private let lock = NSLock()
    private var luts: [String: MTLTexture] = [:]
    private var films: [String: (film: MTLTexture, print: MTLTexture, dMin: [Float], dMax: [Float])] = [:]

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure(message: "No Metal device")
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.source, options: nil)
        func pipeline(_ fragment: String, _ format: MTLPixelFormat, blend: Bool, screen: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "vgVertex")
            d.fragmentFunction = library.makeFunction(name: fragment)
            let c = d.colorAttachments[0]!
            c.pixelFormat = format
            // Layers are drawn over each other with their opacity (crossfades), over black; lights are added by Screen,
            // whose fragments come already multiplied by their opacity.
            c.isBlendingEnabled = blend
            c.rgbBlendOperation = .add
            c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = screen ? .one : .sourceAlpha
            c.destinationRGBBlendFactor = screen ? .oneMinusSourceColor : .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = screen ? .zero : .one
            c.destinationAlphaBlendFactor = screen ? .one : .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: d)
        }
        for format in [MTLPixelFormat.bgra8Unorm, .rgba16Float] {
            pipelines[format] = (try pipeline("vgFragment", format, blend: true), try pipeline("vgFragment", format, blend: true, screen: true))
        }
        smallPipeline = try pipeline("vgSmall", .rgba16Float, blend: false)
        groundPipeline = try pipeline("vgGround", .rgba16Float, blend: false)
        coverLight = try CoverLight(device: device, formats: [.bgra8Unorm, .rgba16Float])
        denoiser = try VideoClipDenoiser(device: device)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        s.rAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s), let lutSampler = device.makeSamplerState(descriptor: s) else {
            throw Failure(message: "No Metal sampler")
        }
        s.mipFilter = .nearest
        guard let smallSampler = device.makeSamplerState(descriptor: s) else { throw Failure(message: "No Metal sampler") }
        self.smallSampler = smallSampler
        s.mipFilter = .linear
        guard let groundSampler = device.makeSamplerState(descriptor: s) else { throw Failure(message: "No Metal sampler") }
        self.groundSampler = groundSampler
        self.sampler = sampler
        self.lutSampler = lutSampler
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let e = Self.lutTexture(device, LutData(id: "identity", size: 2, data: [0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0,
                                                                                     0, 0, 1, 1, 0, 1, 0, 1, 1, 1, 1, 1]))
        else { throw Failure(message: "No 3D texture") }
        empty3D = e
        let p = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        p.usage = .shaderRead
        p.storageMode = .shared
        guard let blank = device.makeTexture(descriptor: p) else { throw Failure(message: "No texture") }
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 4), bytesPerRow: 4)
        emptyPicture = blank
    }

    /** Frees what was kept for a compositor that is gone. */
    func forget(_ stream: UUID) { lock.withLock { denoiser.forget(stream) } }

    /** Loads the LUTs [grade] needs now, so the first frame that uses them doesn't wait (call off the main thread). */
    func preload(_ grade: ResolvedVideoGrade) {
        lock.lock()
        defer { lock.unlock() }
        if let id = grade.lookId { _ = look(id) }
        if let id = grade.filmId { _ = film(id) }
    }

    /**
     * Draws [layers] in order over black into [destination] (32BGRA, or 64RGBAHalf for more than 8 bits): each graded,
     * turned, mirrored, framed, faded by its opacity over what is under it and darkened by its gain. [frame] seeds the
     * grain. Calls [done] once the GPU has finished (nil error = drawn).
     */
    func render(layers: [VideoLayerDraw], into destination: CVPixelBuffer, frame: Int, aids: VideoPreviewAids = VideoPreviewAids(),
                stream: UUID? = nil, done: @escaping @Sendable (Error?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard let cache else { return done(Failure(message: "No texture cache")) }
        CVMetalTextureCacheFlush(cache, 0)
        var cvDst: CVMetalTexture?
        let outW = CVPixelBufferGetWidth(destination), outH = CVPixelBufferGetHeight(destination)
        let deep = CVPixelBufferGetPixelFormatType(destination) == kCVPixelFormatType_64RGBAHalf
        let format = deep ? MTLPixelFormat.rgba16Float : .bgra8Unorm
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, destination, nil, format, outW, outH, 0, &cvDst)
        guard let cvDst, let dst = CVMetalTextureGetTexture(cvDst), let commands = queue.makeCommandBuffer(), let pipe = pipelines[format] else {
            return done(Failure(message: "Cannot map the frame for Metal"))
        }
        // The CoreVideo textures must live until the GPU is done with them.
        var keep: [CVMetalTexture] = [cvDst]
        // The pictures first, and the small copies that blurs are made from (each a pass of its own).
        var ready: [(layer: VideoLayerDraw, picture: MTLTexture?, small: MTLTexture?, ground: MTLTexture?)] = []
        var smallOf: [ObjectIdentifier: MTLTexture] = [:], groundOf: [ObjectIdentifier: MTLTexture] = [:]
        for given in layers where given.opacity > 0 && given.place.x < 1 && given.place.x + given.place.z > 0 {
            var layer = given
            if layer.retouch <= 0 || layer.blurred { layer.faces = [] }
            var picture: MTLTexture?
            switch layer.source {
            case .photo(let t), .picture(let t): picture = t
            case .colour, .light: break
            case .frame(let buffer):
                let format: MTLPixelFormat
                switch CVPixelBufferGetPixelFormatType(buffer) {
                case kCVPixelFormatType_64RGBAHalf: format = .rgba16Float
                case kCVPixelFormatType_32BGRA: format = .bgra8Unorm
                default: continue
                }
                var cvSrc: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, format, CVPixelBufferGetWidth(buffer),
                                                          CVPixelBufferGetHeight(buffer), 0, &cvSrc)
                guard let cvSrc, let t = CVMetalTextureGetTexture(cvSrc) else { continue }
                keep.append(cvSrc)
                picture = t
                if layer.denoise.isOn {
                    let at = layer.denoiseFrame ?? VideoDenoiseFrame(source: "", time: 0)
                    picture = denoiser.encode(commands, picture: t, buffer: buffer, frame: at, settings: layer.denoise, stream: stream)
                }
            }
            var small: MTLTexture?, ground: MTLTexture?
            if let picture, layer.blurred {
                small = smallOf[ObjectIdentifier(picture)] ?? makeCopy(picture, side: Self.smallSide, smallPipeline, commands, &smalls)
                guard small != nil else { continue }
                smallOf[ObjectIdentifier(picture)] = small
            }
            if let picture, !layer.covers.isEmpty || !layer.faces.isEmpty {
                ground = groundOf[ObjectIdentifier(picture)]
                    ?? makeCopy(picture, side: Self.groundSide, groundPipeline, commands, &grounds, input: layer.grade.input)
                // Without the copy a cover couldn't hide anything: rather no picture.
                guard ground != nil || layer.covers.isEmpty else { continue }
                if ground == nil { layer.faces = [] }
                groundOf[ObjectIdentifier(picture)] = ground
            }
            ready.append((layer, picture, small, ground))
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dst
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            return done(Failure(message: "Cannot encode the grade"))
        }
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.setFragmentSamplerState(lutSampler, index: 1)
        encoder.setFragmentSamplerState(smallSampler, index: 2)
        encoder.setFragmentSamplerState(groundSampler, index: 3)
        for (layer, picture, small, ground) in ready {
            encoder.setRenderPipelineState(layer.screen ? pipe.screen : pipe.over)
            let split = Float(aids.divider)
            var parts: [(grade: ResolvedVideoGrade, x: Int, width: Int, before: Bool)] = [(layer.grade, 0, outW, false)]
            if split > 0, case .picture = layer.source {} else if split > 0 {
                let x = min(outW, max(0, Int((split * Float(outW)).rounded())))
                parts = [(layer.grade.ungraded, 0, x, true), (layer.grade, x, outW - x, false)]
            }
            for part in parts where part.width > 0 {
                encoder.setScissorRect(MTLScissorRect(x: part.x, y: 0, width: part.width, height: outH))
                var layer = layer
                if part.before { layer.faces = [] }
                draw(layer, part.grade, picture: picture, small: small, ground: ground, encoder, frame: frame, aspect: Float(outW) / Float(max(1, outH)),
                     flags: (deep ? 0 : 1) | (aids.clipping ? 2 : 0))
            }
            if let picture, !layer.blurred {
                drawLight(layer, picture, encoder, format: format, width: outW, height: outH, dither: deep ? 0 : Float(frame % 997 + 1))
            }
        }
        encoder.endEncoding()
        let held = keep
        commands.addCompletedHandler { buffer in
            _ = held
            done(buffer.error)
        }
        commands.commit()
    }

    /** The leaks and flares of [layer]'s covers, over the layer just drawn and nothing else. */
    private func drawLight(_ layer: VideoLayerDraw, _ picture: MTLTexture, _ encoder: MTLRenderCommandEncoder, format: MTLPixelFormat,
                           width: Int, height: Int, dither: Float) {
        let (pw, ph) = Self.shownSize(picture, turns: layer.turns)
        let light = VideoCoverGround.lights(layer.covers, width: pw, height: ph)
        guard !light.leaks.isEmpty || !light.flares.isEmpty, layer.place.z > 0, layer.place.w > 0 else { return }
        let w = Float(width), h = Float(height)
        let x0 = max(0, Int((layer.place.x * w).rounded())), x1 = min(width, Int(((layer.place.x + layer.place.z) * w).rounded()))
        let y0 = max(0, Int((layer.place.y * h).rounded())), y1 = min(height, Int(((layer.place.y + layer.place.w) * h).rounded()))
        guard x1 > x0, y1 > y0 else { return }
        encoder.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        // Target pixel -> the layer's place -> the part of the picture it shows -> the picture's pixels.
        let sx = layer.rect.z * Float(pw) / (layer.place.z * w), sy = layer.rect.w * Float(ph) / (layer.place.w * h)
        var at = CoverLight.Place(x: layer.rect.x * Float(pw) - layer.place.x * w * sx, y: layer.rect.y * Float(ph) - layer.place.y * h * sy,
                                  scaleX: sx, scaleY: sy)
        at.show = min(max(layer.opacity, 0), 1) * min(max(layer.gain, 0), 1)
        if layer.wipe <= 1 {
            at.wipe = layer.wipe * w
            at.wipeSoft = 0.02 * w
        }
        at.dither = dither
        coverLight.draw(encoder, format: format, leaks: light.leaks, flares: light.flares, width: pw, height: ph, at: at)
    }

    /** A stored picture's size once it is upright. */
    private static func shownSize(_ picture: MTLTexture?, turns: Int) -> (width: Int, height: Int) {
        let w = picture?.width ?? 1, h = picture?.height ?? 1
        return turns % 2 == 0 ? (w, h) : (h, w)
    }

    /** One layer (called under the lock). */
    private func draw(_ layer: VideoLayerDraw, _ grade: ResolvedVideoGrade, picture: MTLTexture?, small: MTLTexture?, ground: MTLTexture?,
                      _ encoder: MTLRenderCommandEncoder, frame: Int, aspect: Float, flags: Int32) {
        var lookTex = empty3D, filmTex = empty3D, printTex = empty3D
        var dMin: [Float] = [0, 0, 0], dMax: [Float] = [1, 1, 1]
        var mode = grade.mode
        if mode == 1 {
            if let id = grade.lookId, let t = look(id) { lookTex = t } else { mode = 0 }
        } else if mode == 2 {
            if let id = grade.filmId, let f = film(id) {
                filmTex = f.film
                printTex = f.print
                dMin = f.dMin
                dMax = f.dMax
            } else {
                mode = 0
            }
        }
        var kind: Int32 = 0
        var progress: Float = 0, seed = 0
        var colour = SIMD3<Float>(0, 0, 0)
        switch layer.source {
        case .frame, .photo: break
        case .picture: kind = 1
        case .colour(let c):
            kind = 2
            colour = c
        case .light(let light, let p, let s):
            kind = light == .leak ? 3 : 4
            progress = p
            seed = s
        }
        let camera = grade.input == 3 ? VideoSourceFormat.sLog3Cine : grade.input == 4 ? .sLog3 : .appleLog
        let g = Self.gamuts[camera] ?? [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        func column(_ k: Int) -> SIMD4<Float> { SIMD4(Float(g[0][k]), Float(g[1][k]), Float(g[2][k]), 0) }
        let (shownW, shownH) = Self.shownSize(picture, turns: layer.turns)
        let covers = layer.covers.prefix(VideoCover.most)
        let long = Float(max(shownW, shownH)), copy = Float(max(ground?.width ?? 1, ground?.height ?? 1))
        let faces = layer.faces.prefix(VideoFaces.most)
        var u = VGUniforms(
            rect: layer.rect, ev: grade.exposureEv, contrast: grade.contrast, strength: grade.strength, grain: grade.grain,
            frame: Float(frame % 100_000), lookSize: Float(lookTex.width), filmSize: Float(filmTex.width),
            printSize: Float(printTex.width), mode: mode, input: grade.input,
            turns: Int32(((layer.turns % 4) + 4) % 4), flip: layer.flip ? 1 : 0,
            dMin: SIMD4(dMin[0], dMin[1], dMin[2], 0), dMax: SIMD4(dMax[0], dMax[1], dMax[2], 1),
            extra: SIMD4(min(max(layer.opacity, 0), 1), min(max(layer.gain, 0), 1), min(max(layer.white, 0), 1), layer.wipe),
            place: layer.place, tone: SIMD4(grade.temperature, grade.tint, grade.saturation, grade.shadows),
            more: SIMD4(grade.highlights, progress, layer.screen && kind == 0 ? -1 : Float(abs(seed) % 1000), aspect),
            kind: SIMD4(kind, Int32(covers.count), layer.blurred ? 1 : 0, flags),
            gamut0: column(0), gamut1: column(1), gamut2: column(2),
            picture: SIMD4(Float(shownW) / long, Float(shownH) / long, copy, layer.tilt),
            boxes: VGUniforms.sixteen(covers.map { SIMD4($0.x, $0.y, max(1e-3, $0.rx), max(1e-3, $0.ry)) }),
            looks: VGUniforms.sixteen(covers.map { VideoCoverGround.look($0, width: shownW, height: shownH, blurred: layer.blurred) }),
            retouch: SIMD4(Float(faces.count), min(max(layer.retouch, 0), 1), long, copy),
            faces: VGUniforms.twenty(faces.flatMap(Self.uniforms)))
        if kind == 2 { u.dMin = SIMD4(colour, 1) }
        encoder.setFragmentBytes(&u, length: MemoryLayout<VGUniforms>.stride, index: 0)
        encoder.setFragmentTexture(picture ?? emptyPicture, index: 0)
        encoder.setFragmentTexture(lookTex, index: 1)
        encoder.setFragmentTexture(filmTex, index: 2)
        encoder.setFragmentTexture(printTex, index: 3)
        encoder.setFragmentTexture(small ?? emptyPicture, index: 4)
        encoder.setFragmentTexture(ground ?? emptyPicture, index: 5)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /** A face as the shader takes it: its middle and what a step to the side counts; the same for the chin, its weight and half its width; its parts. */
    private static func uniforms(of face: VideoFaceDraw) -> [SIMD4<Float>] {
        func four(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> SIMD4<Float> { SIMD4(Float(a), Float(b), Float(c), Float(d)) }
        let p = face.pose
        let side = p.side / max(1e-9, p.side.x * p.side.x + p.side.y * p.side.y), chin = p.chin / max(1e-9, p.chin.x * p.chin.x + p.chin.y * p.chin.y)
        return [four(p.middle.x, p.middle.y, side.x, side.y), four(chin.x, chin.y, min(max(face.weight, 0), 1), p.halfWidth)]
            + p.parts.map { four($0.x, $0.y, max(1e-3, $0.rx), max(1e-3, $0.ry)) }
    }

    /** The camera primaries the shader needs a matrix for. */
    private static let gamuts: [VideoSourceFormat: [[Double]]] = [
        .sLog3Cine: VideoLogCurve.toRec2020(.sLog3Cine), .sLog3: VideoLogCurve.toRec2020(.sLog3),
    ]

    // MARK: Small copies

    /** Pixels on the long side of the small copy (blurred fills) and of the ground copy (under covers). */
    private static let smallSide = 256, groundSide = 1024

    /** The GPU may still read the last frames' copies, so they take turns. */
    private struct CopyRing {
        var textures: [MTLTexture] = []
        var next = 0

        mutating func texture(_ device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
            next = textures.count < 24 ? textures.count : (next + 1) % textures.count
            if next < textures.count, textures[next].width == width, textures[next].height == height { return textures[next] }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: true)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { return nil }
            if next < textures.count { textures[next] = t } else { textures.append(t) }
            return t
        }
    }

    /**
     * [picture] averaged down to [side] pixels by [pipeline], with ever smaller ones under it (the blurs pick one by their
     * size). [input]: the signal it holds, for the copy in linear light.
     */
    private func makeCopy(_ picture: MTLTexture, side: Int, _ pipeline: MTLRenderPipelineState, _ commands: MTLCommandBuffer,
                          _ ring: inout CopyRing, input: Int32 = 0) -> MTLTexture? {
        let k = Double(side) / Double(max(picture.width, picture.height, 1))
        let w = max(8, Int((Double(picture.width) * k).rounded())), h = max(8, Int((Double(picture.height) * k).rounded()))
        guard let target = ring.texture(device, width: w, height: h) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        e.setRenderPipelineState(pipeline)
        var input = input
        e.setFragmentBytes(&input, length: MemoryLayout<Int32>.stride, index: 0)
        e.setFragmentTexture(picture, index: 0)
        e.setFragmentSamplerState(sampler, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: target)
        blit.endEncoding()
        return target
    }

    /** Draws and waits (stills: looks on the clip's own frame, tests). Off the main thread. */
    func still(_ layers: [VideoLayerDraw], width: Int, height: Int, deep: Bool = false, aids: VideoPreviewAids = VideoPreviewAids()) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, deep ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &out)
        guard let out else { return nil }
        let wait = DispatchSemaphore(value: 0)
        let failed = FailureBox()
        render(layers: layers, into: out, frame: 0, aids: aids) { error in
            failed.error = error
            wait.signal()
        }
        wait.wait()
        return failed.error == nil ? out : nil
    }

    private final class FailureBox: @unchecked Sendable { var error: Error? }

    /** A picture drawn by Core Graphics (titles) as a texture. */
    func texture(of context: CGContext) -> MTLTexture? {
        guard let data = context.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: context.width, height: context.height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, context.width, context.height), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
        return t
    }

    // MARK: Photos

    /**
     * A photo (any format ImageIO reads, raws through their embedded or decoded picture) as an upright sRGB BGRA texture
     * whose long side is at most [maxSide]; the last 12 are kept, a changed file is read again. Blocks while it loads: call it off the main thread.
     */
    func photo(_ path: String, maxSide: Int) -> MTLTexture? {
        var st = stat()
        _ = stat(path, &st)
        let key = "\(path)|\(maxSide)|\(st.st_size)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
        photoLock.lock()
        if let t = photos[key] {
            photoOrder.removeAll { $0 == key }
            photoOrder.append(key)
            photoLock.unlock()
            return t
        }
        photoLock.unlock()
        guard let image = VideoStill.image(URL(fileURLWithPath: path), maxSide: maxSide) else { return nil }
        let w = image.width, h = image.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = context.data
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        photoLock.lock()
        photos[key] = texture
        photoOrder.append(key)
        while photoOrder.count > 12 { photos[photoOrder.removeFirst()] = nil }
        photoLock.unlock()
        return texture
    }

    // MARK: LUTs (called under the lock)

    private func look(_ id: String) -> MTLTexture? {
        if let t = luts[id] { return t }
        guard let data = try? LutLoader.load(id), let t = Self.lutTexture(device, data) else { return nil }
        luts[id] = t
        return t
    }

    private func film(_ id: String) -> (film: MTLTexture, print: MTLTexture, dMin: [Float], dMax: [Float])? {
        if let f = films[id] { return f }
        guard let stock = try? FilmStocks.byId(id), let data = try? FilmStocks.load(stock),
              let film = Self.lutTexture(device, data.film), let print = Self.lutTexture(device, data.print),
              stock.densityMin.count >= 3, stock.densityMax.count >= 3
        else { return nil }
        let f = (film: film, print: print, dMin: stock.densityMin, dMax: stock.densityMax)
        films[id] = f
        return f
    }

    /** A LUT as an RGBA16F 3D texture (as the engine's `DevelopTextures` makes them). */
    private static func lutTexture(_ device: MTLDevice, _ lut: LutData) -> MTLTexture? {
        let n = lut.size
        guard n >= 2, lut.data.count >= n * n * n * 3 else { return nil }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = n
        d.height = n
        d.depth = n
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        var rgba = [Float16](repeating: 1, count: n * n * n * 4)
        for i in 0..<(n * n * n) {
            rgba[i * 4] = Float16(lut.data[i * 3])
            rgba[i * 4 + 1] = Float16(lut.data[i * 3 + 1])
            rgba[i * 4 + 2] = Float16(lut.data[i * 3 + 2])
        }
        tex.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: rgba,
                    bytesPerRow: n * 8, bytesPerImage: n * n * 8)
        return tex
    }

    // MARK: Shader

    /** Metal port of `render.ts`'s FRAG (Apple Log and HLG maths as in `shaders/film_form.glsl`), compiled at run time. */
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 pos [[position]]; float2 uv; };

    vertex VOut vgVertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);  // row 0 of the target = the picture's top
        return o;
    }

    struct VGUniforms {
        float4 rect;
        float ev, contrast, strength, grain;
        float frame, lookSize, filmSize, printSize;
        int mode, input, turns, flip;
        float4 dMin;
        float4 dMax;
        float4 extra;
        float4 place;
        float4 tone;
        float4 more;
        int4 kind;
        float4 gamut0, gamut1, gamut2;
        float4 picture;
        float4 boxes[16];
        float4 looks[16];
        float4 retouch;
        float4 faces[20];
    };

    constant float R0 = -0.05641088, RT = 0.01, LC = 47.28711236, LB = 0.00964052, LG = 0.08550479, BETA = 0.69336945;

    float3 appleLogEncode(float3 x) {
        float3 lo = LC * (x - R0) * (x - R0);
        float3 hi = LG * log2(max(x, RT) + LB) + BETA;
        return select(select(float3(0.0), lo, x >= R0), hi, x >= RT);
    }
    float3 appleLogDecode(float3 p) {
        float pt = LC * (RT - R0) * (RT - R0);
        float3 lo = sqrt(max(p, 0.0) / LC) + R0;
        float3 hi = exp2((p - BETA) / LG) - LB;
        return select(lo, hi, p >= pt);
    }
    float3 hlgDecode(float3 x) {
        const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
        float3 lo = x * x / 3.0;
        float3 hi = (exp((x - c) / a) + b) / 12.0;
        return select(lo, hi, x >= 0.5) * 3.75;  // 18% grey (signal ~0.38) lands on 0.18
    }
    float3 hlgEncode(float3 l) {
        const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
        l = max(l / 3.75, 0.0);
        return select(sqrt(3.0 * l), a * log(max(12.0 * l - b, 1e-6)) + c, l > 1.0 / 12.0);
    }
    float3 srgbDecode(float3 c) {
        return select(c / 12.92, pow((max(c, 0.0) + 0.055) / 1.055, float3(2.4)), c >= 0.04045);
    }
    float3 srgbEncode(float3 l) {
        l = max(l, 0.0);
        return select(l * 12.92, 1.055 * pow(l, float3(1.0 / 2.4)) - 0.055, l >= 0.0031308);
    }
    // The makers' logs (VideoLogCurve.swift has the sources and the tests).
    float3 sLog3Decode(float3 y) {
        float3 c = y * 1023.0;
        return select((c - 95.0) * 0.01125 / (171.2102946929 - 95.0), pow(float3(10.0), (c - 420.0) / 261.5) * 0.19 - 0.01, c >= 171.2102946929);
    }
    float3 sLog3Encode(float3 x) {
        float3 hi = 420.0 + log10(max((x + 0.01) / 0.19, 1e-6)) * 261.5;
        return select(x * (171.2102946929 - 95.0) / 0.01125 + 95.0, hi, x >= 0.01125) / 1023.0;
    }
    float3 fLogDecode(float3 y, float a, float b, float c, float d, float e, float cut) {
        return select((y - 0.092864) / e, (pow(float3(10.0), (y - d) / c) - b) / a, y >= cut);
    }
    float3 fLogEncode(float3 x, float a, float b, float c, float d, float e, float cut) {
        return select(e * x + 0.092864, c * log10(max(a * x + b, 1e-6)) + d, x >= cut);
    }
    float3 nLogDecode(float3 y) {
        float3 c = y * 1023.0;
        float3 t = c / 650.0;
        return select(exp((c - 619.0) / 150.0), t * t * t - 0.0075, c < 452.0);
    }
    float3 nLogEncode(float3 x) {
        return select(150.0 * log(max(x, 1e-6)) + 619.0, 650.0 * pow(max(x + 0.0075, 0.0), float3(1.0 / 3.0)), x < 0.328) / 1023.0;
    }
    /** A log signal to the camera's own scene light. */
    float3 logDecode(float3 y, int input) {
        if (input == 1) return appleLogDecode(y);
        if (input == 2) return hlgDecode(y);
        if (input <= 4) return sLog3Decode(y);
        if (input == 5) return fLogDecode(y, 0.555556, 0.009468, 0.344676, 0.790453, 8.735631, 0.100537775223865);
        if (input == 6) return fLogDecode(y, 5.555556, 0.064829, 0.245281, 0.384316, 8.799461, 0.100686685370811);
        return nLogDecode(y);
    }
    float3 logEncode(float3 x, int input) {
        if (input == 1) return appleLogEncode(x);
        if (input == 2) return hlgEncode(x);
        if (input <= 4) return sLog3Encode(x);
        if (input == 5) return fLogEncode(x, 0.555556, 0.009468, 0.344676, 0.790453, 8.735631, 0.00089);
        if (input == 6) return fLogEncode(x, 5.555556, 0.064829, 0.245281, 0.384316, 8.799461, 0.000889);
        return nLogEncode(x);
    }
    constant float3x3 REC709_TO_2020 = float3x3(float3(0.6274, 0.0691, 0.0164), float3(0.3293, 0.9195, 0.0880),
                                                float3(0.0433, 0.0114, 0.8956));
    constant float3x3 REC2020_TO_709 = float3x3(float3(1.6605, -0.1246, -0.0182), float3(-0.5876, 1.1329, -0.1006),
                                                float3(-0.0728, -0.0083, 1.1187));

    float3 lut3(texture3d<float> t, sampler s, float size, float3 c) {
        return t.sample(s, clamp(c, 0.0, 1.0) * ((size - 1.0) / size) + 0.5 / size).rgb;
    }
    float vgHash(float2 p, float s) {
        float3 q = fract(float3(p.xyx) * 0.1031 + s * 0.0137);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
    float3 shoulder(float3 lin) {
        float3 l = max(REC2020_TO_709 * lin, 0.0);
        return srgbEncode(l * 1.1 / (1.0 + 0.1 * l));
    }

    /** White balance in stops per channel, shadows and highlights by the light's distance from grey, saturation. */
    float3 vgTone(float3 lin, constant VGUniforms& u) {
        float t = u.tone.x, n = u.tone.y;
        lin *= exp2(float3(0.5 * t + 0.25 * n, -0.25 * n, -0.5 * t + 0.25 * n));
        float y = max(dot(lin, float3(0.2627, 0.6780, 0.0593)), 1e-6);
        float x = log2(y / 0.18);
        float s = u.tone.w * 1.5 * (1.0 - smoothstep(-4.0, 0.0, x)) + u.more.x * 1.2 * smoothstep(0.0, 2.5, x);
        lin *= exp2(s);
        return max(mix(float3(y * exp2(s)), lin, u.tone.z), -0.05);
    }
    bool vgToned(constant VGUniforms& u) { return any(u.tone != float4(0.0, 0.0, 1.0, 0.0)) || u.more.x != 0.0; }

    /** A cubic B-spline over the pixels of level [lod]: soft, without the squares a plain enlargement shows. */
    float4 vgSoft(texture2d<float> t, sampler s, float2 uv, float lod) {
        uint l = uint(lod);
        float2 size = float2(t.get_width(l), t.get_height(l));
        float2 p = uv * size - 0.5, f = fract(p), i = floor(p);
        float2 f2 = f * f, f3 = f2 * f;
        float2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0, w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
        float2 w3 = f3 / 6.0, w2 = 1.0 - w0 - w1 - w3;
        float2 g0 = w0 + w1, g1 = w2 + w3;
        float2 a = (i - 0.5 + w1 / g0) / size, b = (i + 1.5 + w3 / g1) / size;
        return (t.sample(s, float2(a.x, a.y), level(lod)) * g0.x + t.sample(s, float2(b.x, a.y), level(lod)) * g1.x) * g0.y
             + (t.sample(s, float2(a.x, b.y), level(lod)) * g0.x + t.sample(s, float2(b.x, b.y), level(lod)) * g1.x) * g1.y;
    }

    /** A place in the picture as shown -> in the stored frame (mirrored when flipped, then its quarter turns). */
    float2 vgStored(float2 up, int turns, int flip) {
        if (flip != 0) up.x = 1.0 - up.x;
        if (turns == 1) return float2(up.y, 1.0 - up.x);
        if (turns == 2) return float2(1.0 - up.x, 1.0 - up.y);
        if (turns == 3) return float2(1.0 - up.y, up.x);
        return up;
    }

    /** The picture in its own linear light, premultiplied, read around places measured in its long side. */
    struct VGGround {
        texture2d<float> t;
        sampler s;
        float2 size;
        float pixels;
        int turns, flip;

        /** Averaged over about [r]. */
        float4 coarse(float2 q, float r) const {
            return t.sample(s, vgStored(q / size, turns, flip), level(log2(max(r * pixels, 1.0))));
        }
        /** The same without the squares a single small copy shows: 3x3 taps, half as coarse. */
        float4 smooth(float2 q, float r) const {
            float4 sum = float4(0.0);
            for (int k = 0; k < 9; k++) {
                float2 o = float2(float(k % 3) - 1.0, float(k / 3) - 1.0);
                sum += coarse(q + o * r * 0.5, r * 0.5) * (o.x == 0.0 ? 2.0 : 1.0) * (o.y == 0.0 ? 2.0 : 1.0);
            }
            return sum / 16.0;
        }
        /**
         * Out of focus, as censor.frag's lensBlur: an even disc (or the iris's polygon) of radius [r], in which bright lights
         * weigh more and show as discs of their own, over a share of the picture averaged as far.
         */
        float4 lens(float2 q, float r, float blades, float2 bright) const {
            float4 sum = float4(0.0);
            float all = 0.0;
            for (int k = 0; k < 80; k++) {
                float a = float(k) * 2.39996323, d = sqrt((float(k) + 0.5) / 80.0) * r;
                if (blades > 2.5) {
                    float s = 2.0 * M_PI_F / blades;
                    d *= cos(0.5 * s) / cos(fmod(a + 0.3, s) - 0.5 * s);
                }
                float4 c = coarse(q + d * float2(cos(a), sin(a)), r * 0.2);
                float w = 1.0 + 9.0 * smoothstep(bright.x, bright.y, max(c.r, max(c.g, c.b)));
                sum += c * w;
                all += w;
            }
            return mix(sum / all, smooth(q, r), 0.25);
        }
    };
    float vgNoise(float2 p, float seed) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(vgHash(i, seed), vgHash(i + float2(1, 0), seed), f.x),
                   mix(vgHash(i + float2(0, 1), seed), vgHash(i + float2(1, 1), seed), f.x), f.y);
    }
    /** Light burnt into film: red fills first, then green, blue last, so it goes red, orange, yellow, white. */
    float3 vgBurn(float e) { return 1.0 - exp(-e * float3(3.0, 1.1, 0.3)); }
    float3 vgLeak(float2 uv, float p, float seed, float aspect) {
        // Two soft bands from one side, drifting across while they last.
        float side = fract(seed * 0.618) < 0.5 ? uv.x : 1.0 - uv.x;
        float drift = (p - 0.5) * 0.9;
        float2 q = float2(uv.x * aspect, uv.y);
        float n = vgNoise(q * 1.7 + float2(seed, p * 1.5), seed) * 0.7 + vgNoise(q * 4.1 + float2(p * 2.0, seed), seed + 3.0) * 0.3;
        float a = side - 0.15 - drift - 0.35 * (n - 0.5), b = side - 0.75 - drift * 1.4 + 0.3 * (n - 0.5);
        float e = 2.6 * exp(-a * a * 9.0) + 1.1 * exp(-b * b * 22.0);
        return vgBurn(e * (0.6 + 0.8 * n));
    }
    float3 vgFlare(float2 uv, float p, float seed, float aspect) {
        // A light crossing the top of the frame; its reflections lie on the line through the middle.
        float2 light = float2(mix(-0.1, 1.1, fract(seed * 0.618) < 0.5 ? p : 1.0 - p), 0.22 + 0.16 * fract(seed * 0.377));
        float2 k = float2(aspect, 1.0);
        float2 d = (uv - light) * k;
        float r = length(d);
        float3 c = float3(1.0, 0.94, 0.85) * (1.6 * exp(-r * r * 90.0) + 0.35 * exp(-r * 5.0));
        c += float3(0.55, 0.7, 1.0) * 0.8 * exp(-abs(d.y) * 60.0) * exp(-abs(d.x) * 1.6);
        c += float3(1.0, 0.6, 0.35) * 0.18 * exp(-pow((r - 0.42) * 14.0, 2.0));
        float2 axis = float2(0.5) - light;
        for (int i = 0; i < 4; i++) {
            float t = 0.6 + 0.45 * float(i) + 0.2 * fract(seed * 0.23 + float(i) * 0.37);
            float size = 0.03 + 0.05 * fract(seed * 0.71 + float(i) * 0.53);
            float g = length((uv - light - axis * t * 1.6) * k);
            float3 tint = i % 2 == 0 ? float3(0.35, 0.75, 0.6) : float3(0.85, 0.5, 0.75);
            c += tint * 0.12 * (1.0 - smoothstep(size * 0.8, size, g));
        }
        return 1.0 - exp(-c);
    }

    /** 1 on the skin of face [f], 0 off it and on its eyes, brows and mouth; [q] is measured in the stored frame's long side. */
    float vgFace(constant float4* f, float2 q) {
        float2 d = q - f[0].xy, p = float2(dot(d, f[0].zw), dot(d, f[1].xy));
        float m = f[1].z * (1.0 - smoothstep(0.85, 1.1, length(p)));
        for (int k = 2; k < 5; k++) m *= smoothstep(0.8, 1.3, length((p - f[k].xy) / f[k].zw));
        return m;
    }
    float3 vgLight(float3 c, int input) { return max(input > 0 ? logDecode(c, input) : srgbDecode(c), 0.0); }

    /**
     * The skin of faces smoothed, in the picture's own light: an average of what is alike around each pixel, so edges stay,
     * with the finest detail (pores) put back and the colour a little evened out. Only what has the colour of the face's own
     * cheeks and forehead changes, so hair, glasses and hands before it don't.
     */
    float3 vgRetouch(float3 raw, float2 b, constant VGUniforms& u, texture2d<float> video, texture2d<float> under, sampler s, sampler su) {
        float2 size = (u.turns % 2) != 0 ? u.picture.yx : u.picture.xy;
        float2 q = b * size;
        float most = 0.0;
        int at = 0;
        for (int k = 0; k < int(u.retouch.x); k++) {
            float m = vgFace(u.faces + k * 5, q);
            if (m > most) { most = m; at = k * 5; }
        }
        most *= u.retouch.y;
        if (most < 0.004) return raw;
        constant float4* f = u.faces + at;
        float width = f[1].w;
        const float3 luma = float3(0.2627, 0.6780, 0.0593);
        // The face's own colour: the middle one of both cheeks and the forehead.
        float2 side = f[0].zw / dot(f[0].zw, f[0].zw), chin = f[1].xy / dot(f[1].xy, f[1].xy);
        float broad = log2(max(0.3 * width * u.retouch.w, 1.0));
        float3 c0 = under.sample(su, (f[0].xy + side * 0.5 + chin * 0.2) / size, level(broad)).rgb;
        float3 c1 = under.sample(su, (f[0].xy - side * 0.5 + chin * 0.2) / size, level(broad)).rgb;
        float3 c2 = under.sample(su, (f[0].xy - chin * 0.55) / size, level(broad)).rgb;
        float3 skin = max(min(c0, c1), min(max(c0, c1), c2));
        // Keeps noise in the darkest channel from counting as a difference.
        float low = 0.03 * max(dot(skin, luma), 1e-4);
        float3 x = vgLight(raw, u.input);
        // One pixel, and the size of a pore.
        float2 px = 1.0 / (size * u.retouch.z);
        float pore = clamp(0.005 * width * u.retouch.z, 1.0, 4.0);
        float3 fine = float3(0.0);
        for (int k = 0; k < 9; k++) {
            float2 o = float2(float(k % 3) - 1.0, float(k / 3) - 1.0);
            fine += vgLight(clamp(video.sample(s, b + o * pore * px).rgb, 0.0, 1.0), u.input) * (o.x == 0.0 ? 2.0 : 1.0) * (o.y == 0.0 ? 2.0 : 1.0);
        }
        fine /= 16.0;
        float3 here = log2(fine + low), off = here - log2(skin + low);
        float lighter = dot(off, luma);
        most *= (1.0 - smoothstep(0.7, 1.4, length(off - lighter))) * smoothstep(-3.2, -2.0, lighter) * (1.0 - smoothstep(1.6, 2.6, lighter));
        if (most < 0.004) return raw;
        float reach = 0.09 * width * u.retouch.z;
        float3 sum = fine;
        float all = 1.0;
        for (int k = 0; k < 40; k++) {
            float a = float(k) * 2.39996323, r = sqrt((float(k) + 0.5) / 40.0);
            float3 c = vgLight(clamp(video.sample(s, b + float2(cos(a), sin(a)) * r * reach * px).rgb, 0.0, 1.0), u.input);
            float3 d = log2(c + low) - here;
            float w = exp(-3.0 * r * r - 4.0 * dot(d, d));
            sum += c * w;
            all += w;
        }
        float3 even = sum / all;
        // Red patches: a third of the way to the colour of the skin around.
        float3 wide = log2(under.sample(su, q / size, level(broad)).rgb + low) - log2(even + low);
        even *= exp2(clamp(0.35 * (wide - dot(wide, luma)), -0.2, 0.2));
        float3 out = mix(x, even * mix(float3(1.0), clamp((x + low) / (fine + low), 0.5, 2.0), 0.9), most);
        return clamp(u.input > 0 ? logEncode(out, u.input) : srgbEncode(out), 0.0, 1.0);
    }

    float3 vgGrade(VOut in, constant VGUniforms& u, texture2d<float> video, texture3d<float> look, texture3d<float> film,
                   texture3d<float> print, texture2d<float> small, texture2d<float> under, sampler s, sampler s3, sampler sm,
                   sampler su, thread float& alpha, thread bool& covered) {
        // Output pixel -> upright source (the reframing; mirrored when flipped) -> the stored frame (its quarter turns).
        float2 up = u.rect.xy + in.uv * u.rect.zw;
        if (u.picture.w != 0.0) {
            float2 m = u.rect.xy + 0.5 * u.rect.zw, d = (up - m) * u.picture.xy;
            float c = cos(u.picture.w), k = sin(u.picture.w);
            up = m + float2(c * d.x - k * d.y, k * d.x + c * d.y) / u.picture.xy;
        }
        float2 b = vgStored(up, u.turns, u.flip);
        float4 raw = u.kind.z != 0 ? vgSoft(small, sm, b, 4.0) : video.sample(s, b);
        if (u.retouch.x > 0.0 && raw.a > 0.99) raw.rgb = vgRetouch(clamp(raw.rgb, 0.0, 1.0), b, u, video, under, s, su);
        if (u.kind.y > 0) {
            // Under a cover there is only an average of the picture, in linear light, whatever is drawn over it.
            VGGround ground = {under, su, u.picture.xy, u.picture.z, u.turns, u.flip};
            float2 q = up * u.picture.xy;
            float4 c = raw;
            float shown[16];
            // Of lens blurs that overlap only the strongest at this place counts: towards its edge one is almost sharp, which
            // drawn over another would bring back what that one hides.
            int lens = -1;
            float r = 0.0;
            for (int k = 0; k < u.kind.y; k++) {
                // All of it inside the outline; it fades out past that.
                shown[k] = 1.0 - smoothstep(1.0, 1.0 + u.looks[k].w, length((up - u.boxes[k].xy) / u.boxes[k].zw));
                if (shown[k] <= 0.002) continue;
                covered = true;
                if (u.looks[k].x == 0.0 && u.looks[k].y * shown[k] > r) {
                    lens = k;
                    r = u.looks[k].y * shown[k];
                }
            }
            if (covered) c = float4((u.input > 0 ? logDecode(raw.rgb / max(raw.a, 1e-3), u.input) : srgbDecode(raw.rgb / max(raw.a, 1e-3))) * raw.a, raw.a);
            if (lens >= 0) {
                // Focus falls off as behind a lens: the disc grows from the edge in, so the sharp picture is never seen
                // through a blurred one. It only mixes in where the disc is smaller than the copy can show.
                float2 bright = u.input > 0 ? float2(0.5, 2.5) / exp2(u.ev) : float2(0.7, 1.0);
                c = mix(c, ground.lens(q, r, u.looks[lens].z, bright), smoothstep(0.0, min(2.0 / u.picture.z, 0.9 * u.looks[lens].y), r));
            }
            // Averages come last: whatever they mix with, they only ever take detail away.
            for (int k = 0; k < u.kind.y; k++) {
                if (u.looks[k].x != 0.0 && shown[k] > 0.002) c = mix(c, ground.smooth(q, u.looks[k].y), shown[k]);
            }
            if (covered) {
                float3 l = c.rgb / max(c.a, 1e-3);
                raw = float4((u.input > 0 ? logEncode(l, u.input) : srgbEncode(l)) * c.a, c.a);
            }
        }
        alpha = raw.a;
        float3 src = clamp(raw.rgb / max(raw.a, 1e-3), 0.0, 1.0);
        if (u.mode == 0) {
            // Original: the clip as recorded, only the exposure (in its own light) applied.
            bool toned = vgToned(u);
            if (u.ev == 0.0 && !toned) return src;
            float3 l;
            if (u.input == 2) { l = hlgDecode(src) * exp2(u.ev); return shoulder(toned ? vgTone(l, u) : l); }
            if (u.input > 0) { l = logDecode(src, u.input) * exp2(u.ev); return logEncode(toned ? vgTone(l, u) : l, u.input); }
            if (!toned) return srgbEncode(srgbDecode(src) * exp2(u.ev));
            return clamp(srgbEncode(REC2020_TO_709 * vgTone(REC709_TO_2020 * srgbDecode(src) * exp2(u.ev), u)), 0.0, 1.0);
        }
        // Scene-linear BT.2020, 0.18 = middle grey.
        float3 lin;
        if (u.input > 0) lin = logDecode(src, u.input);
        else lin = REC709_TO_2020 * srgbDecode(src);
        if (u.input == 3 || u.input == 4) lin = float3x3(u.gamut0.xyz, u.gamut1.xyz, u.gamut2.xyz) * lin;
        lin *= exp2(u.ev);
        if (vgToned(u)) lin = vgTone(lin, u);
        lin *= pow(max(dot(lin, float3(0.2627, 0.6780, 0.0593)), 1e-8) / 0.18, u.contrast - 1.0);
        float3 graded;
        if (u.mode == 2) {
            float3 span = u.dMax.rgb - u.dMin.rgb;
            float3 d = lut3(film, s3, u.filmSize, appleLogEncode(lin)) * span + u.dMin.rgb;
            graded = lut3(print, s3, u.printSize, (d - u.dMin.rgb) / span);
        } else if (u.mode == 3) {
            graded = u.input == 0 ? srgbEncode(REC2020_TO_709 * lin) : shoulder(lin);
        } else {
            // A plain Rec.709 picture goes to the look as it is; log and HLG get a soft shoulder first.
            float3 disp = u.input != 0 ? shoulder(lin)
                : vgToned(u) ? srgbEncode(REC2020_TO_709 * vgTone(REC709_TO_2020 * srgbDecode(src) * exp2(u.ev), u))
                : srgbEncode(srgbDecode(src) * exp2(u.ev));
            graded = lut3(look, s3, u.lookSize, disp);
        }
        // Grain: luma noise that moves with the frames, strongest in the midtones.
        float luma = dot(graded, float3(0.2126, 0.7152, 0.0722));
        float n = vgHash(in.pos.xy, u.frame) + vgHash(in.pos.xy + 17.0, u.frame) - 1.0;
        graded += n * u.grain * 0.12 * (0.35 + 1.3 * luma * (1.0 - luma));
        // For a log or HLG clip, "strength 0" is the soft-shouldered picture, not the flat one.
        // White balance and the like stay when a look is mixed down.
        float3 base = u.input != 0 ? shoulder(lin) : vgToned(u) ? clamp(srgbEncode(REC2020_TO_709 * lin), 0.0, 1.0) : src;
        return mix(base, clamp(graded, 0.0, 1.0), u.strength);
    }

    fragment float4 vgFragment(VOut in [[stage_in]], constant VGUniforms& u [[buffer(0)]],
                               texture2d<float> video [[texture(0)]], texture3d<float> look [[texture(1)]],
                               texture3d<float> film [[texture(2)]], texture3d<float> print [[texture(3)]],
                               texture2d<float> small [[texture(4)]], texture2d<float> under [[texture(5)]],
                               sampler s [[sampler(0)]], sampler s3 [[sampler(1)]], sampler sm [[sampler(2)]],
                               sampler su [[sampler(3)]]) {
        // What falls outside the layer's place shows the layer under it.
        VOut v = in;
        v.uv = (in.uv - u.place.xy) / u.place.zw;
        if (any(v.uv < 0.0) || any(v.uv > 1.0)) discard_fragment();
        float opacity = u.extra.x * (u.extra.w > 1.0 ? 1.0 : 1.0 - smoothstep(u.extra.w - 0.02, u.extra.w + 0.02, in.uv.x));
        if (u.kind.x == 1) {
            float4 t = video.sample(s, u.rect.xy + v.uv * u.rect.zw);
            return float4(t.rgb / max(t.a, 1e-3) * u.extra.y, t.a * opacity);
        }
        if (u.kind.x == 2) return float4(u.dMin.rgb * u.extra.y, opacity);
        if (u.kind.x >= 3) {
            float3 l = u.kind.x == 3 ? vgLeak(v.uv, u.more.y, u.more.z, u.more.w) : vgFlare(v.uv, u.more.y, u.more.z, u.more.w);
            return float4(l * opacity * u.extra.y, opacity);
        }
        float alpha = 1.0;
        bool covered = false;
        float3 c = vgGrade(v, u, video, look, film, print, small, under, s, s3, sm, su, alpha, covered);
        if ((u.kind.w & 2) != 0) {
            if (max(c.r, max(c.g, c.b)) >= 0.998) c = float3(1.0, 0.15, 0.1);
            else if (max(c.r, max(c.g, c.b)) <= 0.004) c = float3(0.1, 0.3, 1.0);
        }
        c = mix(c * u.extra.y, float3(1.0), u.extra.z);
        // In 8 bits a smooth sky steps; half a step of noise hides that. An untouched clip stays untouched.
        if ((u.kind.w & 1) != 0 && (u.mode != 0 || covered)) c += (vgHash(in.pos.xy + 5.0, u.frame) + vgHash(in.pos.xy + 41.0, u.frame) - 1.0) / 255.0;
        opacity *= alpha;
        // The screen pipeline adds what it gets as it is.
        return float4(u.more.z < 0.0 ? c * opacity : c, opacity);
    }

    /** One pixel of a small copy: the mean of the part of the picture it stands for. */
    fragment float4 vgSmall(VOut in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {
        float2 dx = dfdx(in.uv), dy = dfdy(in.uv);
        float4 sum = float4(0.0);
        for (int y = 0; y < 8; y++) {
            for (int x = 0; x < 8; x++) {
                sum += t.sample(s, in.uv + dx * ((float(x) + 0.5) / 8.0 - 0.5) + dy * ((float(y) + 0.5) / 8.0 - 0.5));
            }
        }
        return sum / 64.0;
    }

    /** The same in the picture's own linear light, for what is drawn under covers. */
    fragment float4 vgGround(VOut in [[stage_in]], constant int& input [[buffer(0)]], texture2d<float> t [[texture(0)]],
                             sampler s [[sampler(0)]]) {
        float2 dx = dfdx(in.uv), dy = dfdy(in.uv);
        float4 sum = float4(0.0);
        for (int y = 0; y < 4; y++) {
            for (int x = 0; x < 4; x++) {
                float4 c = t.sample(s, in.uv + dx * ((float(x) + 0.5) / 4.0 - 0.5) + dy * ((float(y) + 0.5) / 4.0 - 0.5));
                float3 v = clamp(c.rgb / max(c.a, 1e-3), 0.0, 1.0);
                sum += float4((input > 0 ? logDecode(v, input) : srgbDecode(v)) * c.a, c.a);
            }
        }
        return sum / 16.0;
    }
    """
}
