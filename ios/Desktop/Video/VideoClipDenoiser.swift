import CoreVideo
import Foundation
import Metal

/** Which frame a layer is, for the denoise to know the one before it. */
struct VideoDenoiseFrame: Equatable, Sendable {
    /** The clip's file: the two halves of a split clip follow on from each other. */
    var source: String
    /** Seconds into the file. */
    var time: Double
}

/**
 * Denoises a decoded video frame before its grade, in the signal the file holds: an edge-keeping mean of the brightness, a
 * wider one of the colour, and where the picture holds still a share of the last denoised frame. Every threshold is in
 * units of the frame's own noise, so a clean clip is left nearly as it is. Not thread-safe: the renderer's lock holds it.
 */
final class VideoClipDenoiser {
    /** Matches `VDUniforms` in [source]. */
    private struct Uniforms {
        var sigmaL: Float, sigmaC: Float
        var luma: Float, color: Float, temporal: Float
        var history: Float
    }

    private struct History {
        /** The player or export the frame is for: each follows its own frames. */
        var stream: UUID?
        var source: String
        /** The last output and the one to write next. */
        var textures: [MTLTexture]
        var last = 0
        var time = -Double.infinity
        var settings: VideoClipDenoise
        /** The decoded frame behind the last output. Held, so its pool can't fill it anew: the same one is the same picture. */
        var buffer: CVPixelBuffer?
        var used = 0

        func made(from other: CVPixelBuffer) -> Bool {
            guard let buffer else { return false }
            if buffer === other { return true }
            guard let a = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue(),
                  let b = CVPixelBufferGetIOSurface(other)?.takeUnretainedValue() else { return false }
            return IOSurfaceGetID(a) == IOSurfaceGetID(b)
        }
    }

    /** A later frame than this (seconds of the file) starts afresh: a jump, not the next frame. */
    static let follows = 0.25
    /** What the kept frames may take; two are kept whatever their size. */
    private static let budget = 560_000_000

    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private var histories: [History] = []
    private var uses = 0

    init(device: MTLDevice) throws {
        self.device = device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "vdVertex")
        d.fragmentFunction = library.makeFunction(name: "vdFragment")
        d.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try device.makeRenderPipelineState(descriptor: d)
    }

    /** Frees what was kept for a player or export that is gone. */
    func forget(_ stream: UUID) { histories.removeAll { $0.stream == stream } }

    /** [picture] ([buffer]'s texture) denoised, encoded into [commands]; [picture] itself when it can't be. */
    func encode(_ commands: MTLCommandBuffer, picture: MTLTexture, buffer: CVPixelBuffer, frame: VideoDenoiseFrame,
                settings: VideoClipDenoise, stream: UUID?) -> MTLTexture {
        uses += 1
        func mine(_ h: History) -> Bool {
            h.stream == stream && h.source == frame.source && h.textures[0].width == picture.width && h.textures[0].height == picture.height
        }
        // The same decoded frame again: held, slowed down, or the blurred fill behind the picture.
        if let i = histories.firstIndex(where: { mine($0) && $0.made(from: buffer) && $0.settings == settings }) {
            histories[i].time = frame.time
            histories[i].used = uses
            return histories[i].textures[histories[i].last]
        }
        guard let noise = VideoNoiseLevel.estimate(buffer) else { return picture }
        let before = histories.indices
            .filter { mine(histories[$0]) && histories[$0].settings == settings && frame.time > histories[$0].time
                && frame.time - histories[$0].time <= Self.follows }
            .max { histories[$0].time < histories[$1].time }
        let slot: Int
        if let i = before ?? histories.firstIndex(where: { mine($0) && $0.made(from: buffer) }) {
            slot = i
        } else {
            // 8 bytes a pixel, two textures.
            let most = min(6, max(2, Self.budget / max(1, picture.width * picture.height * 16)))
            while histories.count >= most, let oldest = histories.indices.min(by: { histories[$0].used < histories[$1].used }) {
                histories.remove(at: oldest)
            }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: picture.width, height: picture.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d) else { return picture }
            histories.append(History(stream: stream, source: frame.source, textures: [a, b], settings: settings))
            slot = histories.count - 1
        }
        var h = histories[slot]
        let next = 1 - h.last
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = h.textures[next]
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return picture }
        let amounts = settings.amounts
        var u = Uniforms(sigmaL: max(noise.luma, 1e-4), sigmaC: max(noise.chroma, 1e-4), luma: Float(amounts.luma),
                         color: Float(amounts.color), temporal: Float(amounts.temporal), history: before == nil ? 0 : 1)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(picture, index: 0)
        encoder.setFragmentTexture(h.textures[h.last], index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        h.last = next
        h.time = frame.time
        h.settings = settings
        h.buffer = buffer
        h.used = uses
        histories[slot] = h
        return h.textures[next]
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VDUniforms {
        float sigmaL, sigmaC;
        float luma, color, temporal;
        float history;
    };

    vertex float4 vdVertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        return float4(p * 2.0 - 1.0, 0.0, 1.0);
    }

    static float3 vdSplit(float3 c) {
        float y = dot(c, float3(0.2126, 0.7152, 0.0722));
        return float3(y, c.r - y, c.b - y);
    }
    static float3 vdJoin(float3 s) {
        float r = s.x + s.y, b = s.x + s.z;
        return float3(r, (s.x - 0.2126 * r - 0.0722 * b) / 0.7152, b);
    }
    static float3 vdAt(texture2d<float> t, int2 p) {
        int2 hi = int2(t.get_width(), t.get_height()) - 1;
        return vdSplit(t.read(uint2(clamp(p, int2(0), hi))).rgb);
    }

    fragment float4 vdFragment(float4 position [[position]], texture2d<float> cur [[texture(0)]], texture2d<float> prev [[texture(1)]],
                               constant VDUniforms& u [[buffer(0)]]) {
        int2 p = int2(position.xy);
        float3 c = vdAt(cur, p);
        float3 mean = 0.0, lo = c, hi = c;
        for (int j = -1; j <= 1; j++) {
            for (int i = -1; i <= 1; i++) {
                float3 v = vdAt(cur, p + int2(i, j));
                mean += v;
                lo = min(lo, v);
                hi = max(hi, v);
            }
        }
        mean /= 9.0;
        float3 s = c;
        // Brightness: a 5x5 mean of what is like this pixel. Halfway to the 3x3 mean, so a speck doesn't keep itself.
        if (u.luma > 0.0) {
            float ref = mix(c.x, mean.x, 0.5);
            float h = u.sigmaL * (0.6 + 2.4 * u.luma);
            float sum = 0.0, weight = 0.0;
            for (int j = -2; j <= 2; j++) {
                for (int i = -2; i <= 2; i++) {
                    float v = vdAt(cur, p + int2(i, j)).x;
                    float d = (v - ref) / h;
                    float w = exp(-0.5 * d * d - float(i * i + j * j) / 8.0);
                    sum += w * v;
                    weight += w;
                }
            }
            s.x = mix(c.x, sum / max(weight, 1e-6), min(1.0, 2.0 * u.luma));
        }
        // Colour: twice as wide, and only across what has nearly the same brightness.
        if (u.color > 0.0) {
            float hc = u.sigmaC * (1.0 + 3.0 * u.color);
            float hl = u.sigmaL * 4.0;
            float2 sum = mean.yz * 1e-4;
            float weight = 1e-4;
            for (int j = -3; j <= 3; j++) {
                for (int i = -3; i <= 3; i++) {
                    float3 v = vdAt(cur, p + int2(i, j) * 2);
                    float2 dc = (v.yz - mean.yz) / hc;
                    float dl = (v.x - mean.x) / hl;
                    float w = exp(-0.5 * (dot(dc, dc) + dl * dl) - float(i * i + j * j) / 18.0);
                    sum += w * v.yz;
                    weight += w;
                }
            }
            s.yz = mix(c.yz, sum / weight, min(1.0, 2.0 * u.color));
        }
        // Over time: where the 3x3 means of the two frames differ by no more than their noise, nothing moved there.
        if (u.history > 0.5 && u.temporal > 0.0) {
            float3 before = 0.0;
            for (int j = -1; j <= 1; j++) {
                for (int i = -1; i <= 1; i++) before += vdAt(prev, p + int2(i, j));
            }
            before /= 9.0;
            float3 sigma = float3(u.sigmaL, u.sigmaC, u.sigmaC);
            float3 z = (mean - before) / (0.8 * sigma);
            float w = 0.85 * u.temporal * clamp(1.5 - 0.5 * dot(z, z) / 3.0, 0.0, 1.0);
            // The last frame may not leave what this one has around the pixel: no trails behind edges.
            float3 was = clamp(vdAt(prev, p), lo - sigma, hi + sigma);
            s = mix(s, was, w);
        }
        return float4(vdJoin(s), 1.0);
    }
    """
}
