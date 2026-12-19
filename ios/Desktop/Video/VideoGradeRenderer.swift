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
        if g.kind == .look { lookId = g.choice }
        if g.kind == .film { filmId = g.choice }
        // A look or stock with nothing picked shows the source as it is.
        if (g.kind == .look && lookId == nil) || (g.kind == .film && filmId == nil) { mode = 0 }
    }
}

/** The shader's uniform block; the layout matches `VGUniforms` in [VideoGradeRenderer.source]. */
private struct VGUniforms {
    var rect: SIMD4<Float>
    var ev: Float, contrast: Float, strength: Float, grain: Float
    var frame: Float, lookSize: Float, filmSize: Float, printSize: Float
    var mode: Int32, input: Int32, turns: Int32, pad: Int32
    var dMin: SIMD4<Float>
    var dMax: SIMD4<Float>
}

/**
 * Grades video frames on the GPU: the web Video page's grade (`web/src/video/render.ts`, FRAG: Rec.709 / Apple Log /
 * HLG in, exposure, contrast, a look LUT or a film stock's film + print LUTs, strength, grain) ported to Metal, plus the
 * clip's turn (the track's preferred transform) and its reframing. Keep the maths in step with `render.ts`.
 * Used by the playback / export compositor from AVFoundation's threads: encoding is serialised by a lock.
 */
final class VideoGradeRenderer: @unchecked Sendable {
    static let shared: VideoGradeRenderer? = try? VideoGradeRenderer()

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let lutSampler: MTLSamplerState
    private var cache: CVMetalTextureCache?
    private let empty3D: MTLTexture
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
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "vgVertex")
        d.fragmentFunction = library.makeFunction(name: "vgFragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        s.rAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s), let lutSampler = device.makeSamplerState(descriptor: s) else {
            throw Failure(message: "No Metal sampler")
        }
        self.sampler = sampler
        self.lutSampler = lutSampler
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let e = Self.lutTexture(device, LutData(id: "identity", size: 2, data: [0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0,
                                                                                     0, 0, 1, 1, 0, 1, 0, 1, 1, 1, 1, 1]))
        else { throw Failure(message: "No 3D texture") }
        empty3D = e
    }

    /** Loads the LUTs [grade] needs now, so the first frame that uses them doesn't wait (call off the main thread). */
    func preload(_ grade: ResolvedVideoGrade) {
        lock.lock()
        defer { lock.unlock() }
        if let id = grade.lookId { _ = look(id) }
        if let id = grade.filmId { _ = film(id) }
    }

    /**
     * Draws [source] (a frame as decoded: 64RGBAHalf or 32BGRA) graded into [destination] (32BGRA, the output frame):
     * [turns] clockwise quarter turns make the frame upright, [rect] (x, y, w, h in upright fractions) is the part that
     * fills the output, [frame] seeds the grain. Calls [done] once the GPU has finished (nil error = drawn).
     */
    func render(source: CVPixelBuffer, into destination: CVPixelBuffer, grade: ResolvedVideoGrade, turns: Int,
                rect: SIMD4<Float>, frame: Int, done: @escaping @Sendable (Error?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard let cache else { return done(Failure(message: "No texture cache")) }
        let srcFormat: MTLPixelFormat
        switch CVPixelBufferGetPixelFormatType(source) {
        case kCVPixelFormatType_64RGBAHalf: srcFormat = .rgba16Float
        case kCVPixelFormatType_32BGRA: srcFormat = .bgra8Unorm
        default: return done(Failure(message: "Unexpected frame format"))
        }
        var cvSrc: CVMetalTexture?, cvDst: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, source, nil, srcFormat, CVPixelBufferGetWidth(source),
                                                  CVPixelBufferGetHeight(source), 0, &cvSrc)
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, destination, nil, .bgra8Unorm, CVPixelBufferGetWidth(destination),
                                                  CVPixelBufferGetHeight(destination), 0, &cvDst)
        guard let cvSrc, let cvDst, let src = CVMetalTextureGetTexture(cvSrc), let dst = CVMetalTextureGetTexture(cvDst),
              let commands = queue.makeCommandBuffer()
        else { return done(Failure(message: "Cannot map the frame for Metal")) }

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
        var u = VGUniforms(
            rect: rect, ev: grade.exposureEv, contrast: grade.contrast, strength: grade.strength, grain: grade.grain,
            frame: Float(frame % 100_000), lookSize: Float(lookTex.width), filmSize: Float(filmTex.width),
            printSize: Float(printTex.width), mode: mode, input: grade.input, turns: Int32(((turns % 4) + 4) % 4), pad: 0,
            dMin: SIMD4(dMin[0], dMin[1], dMin[2], 0), dMax: SIMD4(dMax[0], dMax[1], dMax[2], 1))

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dst
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            return done(Failure(message: "Cannot encode the grade"))
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<VGUniforms>.stride, index: 0)
        encoder.setFragmentTexture(src, index: 0)
        encoder.setFragmentTexture(lookTex, index: 1)
        encoder.setFragmentTexture(filmTex, index: 2)
        encoder.setFragmentTexture(printTex, index: 3)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.setFragmentSamplerState(lutSampler, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        // The CoreVideo textures must live until the GPU is done with them.
        let keep = [cvSrc, cvDst]
        commands.addCompletedHandler { buffer in
            _ = keep
            done(buffer.error)
        }
        commands.commit()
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
        int mode, input, turns, pad;
        float4 dMin;
        float4 dMax;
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
    float3 srgbDecode(float3 c) {
        return select(c / 12.92, pow((max(c, 0.0) + 0.055) / 1.055, float3(2.4)), c >= 0.04045);
    }
    float3 srgbEncode(float3 l) {
        l = max(l, 0.0);
        return select(l * 12.92, 1.055 * pow(l, float3(1.0 / 2.4)) - 0.055, l >= 0.0031308);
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

    fragment float4 vgFragment(VOut in [[stage_in]], constant VGUniforms& u [[buffer(0)]],
                               texture2d<float> video [[texture(0)]], texture3d<float> look [[texture(1)]],
                               texture3d<float> film [[texture(2)]], texture3d<float> print [[texture(3)]],
                               sampler s [[sampler(0)]], sampler s3 [[sampler(1)]]) {
        // Output pixel -> upright source (the reframing) -> the stored frame (its quarter turns).
        float2 up = u.rect.xy + in.uv * u.rect.zw;
        float2 b;
        if (u.turns == 1) b = float2(up.y, 1.0 - up.x);
        else if (u.turns == 2) b = float2(1.0 - up.x, 1.0 - up.y);
        else if (u.turns == 3) b = float2(1.0 - up.y, up.x);
        else b = up;
        float3 src = clamp(video.sample(s, b).rgb, 0.0, 1.0);
        if (u.mode == 0) {
            // Original: the clip as recorded, only the exposure (in its own light) applied.
            if (u.ev == 0.0) return float4(src, 1.0);
            float3 l;
            if (u.input == 1) return float4(appleLogEncode(appleLogDecode(src) * exp2(u.ev)), 1.0);
            if (u.input == 2) { l = hlgDecode(src) * exp2(u.ev); return float4(shoulder(l), 1.0); }
            return float4(srgbEncode(srgbDecode(src) * exp2(u.ev)), 1.0);
        }
        // Scene-linear BT.2020, 0.18 = middle grey.
        float3 lin;
        if (u.input == 1) lin = appleLogDecode(src);
        else if (u.input == 2) lin = hlgDecode(src);
        else lin = REC709_TO_2020 * srgbDecode(src);
        lin *= exp2(u.ev);
        lin *= pow(max(dot(lin, float3(0.2627, 0.6780, 0.0593)), 1e-8) / 0.18, u.contrast - 1.0);
        float3 graded;
        if (u.mode == 2) {
            float3 span = u.dMax.rgb - u.dMin.rgb;
            float3 d = lut3(film, s3, u.filmSize, appleLogEncode(lin)) * span + u.dMin.rgb;
            graded = lut3(print, s3, u.printSize, (d - u.dMin.rgb) / span);
        } else {
            // A plain Rec.709 picture goes to the look as it is; log and HLG get a soft shoulder first.
            float3 disp = u.input == 0 ? srgbEncode(srgbDecode(src) * exp2(u.ev)) : shoulder(lin);
            graded = lut3(look, s3, u.lookSize, disp);
        }
        // Grain: luma noise that moves with the frames, strongest in the midtones.
        float luma = dot(graded, float3(0.2126, 0.7152, 0.0722));
        float n = vgHash(in.pos.xy, u.frame) + vgHash(in.pos.xy + 17.0, u.frame) - 1.0;
        graded += n * u.grain * 0.12 * (0.35 + 1.3 * luma * (1.0 - luma));
        // For a log or HLG clip, "strength 0" is the soft-shouldered picture, not the flat one.
        float3 base = u.input == 0 ? src : shoulder(lin);
        return float4(mix(base, clamp(graded, 0.0, 1.0), u.strength), 1.0);
    }
    """
}
