import Foundation
import MLX

/*
 * Stable Audio 3 Small (music) in MLX, text to audio only: a Swift port of Stability AI's MLX code (MIT,
 * github.com/Stability-AI/stable-audio-3, optimized/mlx: t5gemma_mlx.py, sa3_pipeline.py, dit_mlx.py,
 * same_s_decoder.py, sa3_mlx.py): 8 ping-pong steps at cfg 1, no LoRA, no encoder. The dtypes are the reference's, so the
 * numbers come out the same: fp16 weights for the text encoder and the transformer, fp32 for the decoder.
 *
 * Each stage's weights live only inside the function that runs it, so they are gone before the next is read.
 */

/** A model file's arrays as MLX arrays. */
struct MusicWeights {
    private var arrays: [String: MLXArray] = [:]

    /** [keep] picks the arrays; [type] casts the floating point ones. */
    init(_ npz: VideoMusicNpz, type: DType? = nil, keep: (String) -> Bool = { _ in true }) throws {
        for name in npz.names where keep(name) {
            let a = try npz.array(name)
            let stored: DType
            switch a.type {
            case "<f2": stored = .float16
            case "<f4": stored = .float32
            default: continue
            }
            var x = MLXArray(a.data, a.shape, dtype: stored)
            if let type, type != stored { x = x.asType(type) }
            arrays[name] = x
        }
    }

    func callAsFunction(_ name: String) throws -> MLXArray {
        guard let a = arrays[name] else { throw VideoMusicFailure(message: "Model file damaged: \(name) is missing.") }
        return a
    }

    mutating func set(_ name: String, _ value: MLXArray) { arrays[name] = value }

    func evaluate() { eval(Array(arrays.values)) }

    /** x · Wᵀ (+ b): PyTorch's linear layer. */
    func linear(_ x: MLXArray, _ name: String, bias: Bool = false) throws -> MLXArray {
        let out = matmul(x, try self("\(name).weight").transposed())
        return bias ? out + (try self("\(name).bias")) : out
    }
}

/** [x] (batch, length, heads × size) as (batch, heads, length, size). */
private func heads(_ x: MLXArray, _ count: Int) -> MLXArray {
    x.reshaped([x.dim(0), x.dim(1), count, x.dim(2) / count]).transposed(0, 2, 1, 3)
}

private func joined(_ x: MLXArray) -> MLXArray {
    let y = x.transposed(0, 2, 1, 3)
    return y.reshaped([y.dim(0), y.dim(1), y.dim(2) * y.dim(3)])
}

private func silu(_ x: MLXArray) -> MLXArray { x * sigmoid(x) }

private func rope(_ x: MLXArray) -> MLXArray {
    MLXFast.RoPE(x, dimensions: 32, traditional: false, base: 10_000, scale: 1, offset: 0)
}

// MARK: The text encoder

/** T5Gemma's encoder, Gemma 2 style: 12 layers of 768. */
enum MusicTextEncoder {
    static let length = 256
    private static let layers = 12
    private static let headCount = 12
    private static let eps: Float = 1e-6

    /** The embeddings (1, 256, 768) of the tokens [ids], and which positions are words (1, 256). */
    static func run(_ ids: [Int], weights w: MusicWeights, check: () throws -> Void) throws -> (embeds: MLXArray, mask: MLXArray) {
        var tokens = [Int32](repeating: 0, count: length)
        var mask = [Int32](repeating: 0, count: length)
        for (i, id) in ids.prefix(length).enumerated() {
            tokens[i] = Int32(id)
            mask[i] = 1
        }
        var seen = mask
        if ids.isEmpty { seen[0] = 1 }
        var x = try w("embed_tokens.weight")[MLXArray(tokens)].reshaped([1, length, 768]).asType(.float16)
        x = x * MLXArray(Float(768).squareRoot()).asType(.float16)
        let position = MLXArray((0..<length).map(Float.init))
        let freqs = outer(position, try w("rope_inv_freq").asType(.float32))
        let angle = concatenated([freqs, freqs], axis: -1)
        let cosine = cos(angle).reshaped([1, 1, length, 64]), sine = sin(angle).reshaped([1, 1, length, 64])
        let keep = MLXArray(seen).reshaped([1, length]).asType(.float32)
        let hidden = ((1 - keep) * Float(-1e9)).reshaped([1, 1, 1, length]).asType(.float16)

        func norm(_ x: MLXArray, _ name: String) throws -> MLXArray {
            let x32 = x.asType(.float32)
            let n = x32 * rsqrt((x32 * x32).mean(axis: -1, keepDims: true) + eps)
            return (n * (1 + (try w("\(name).weight")).asType(.float32))).asType(x.dtype)
        }
        func rotate(_ x: MLXArray) -> MLXArray {
            let half = split(x, parts: 2, axis: -1)
            return concatenated([-half[1], half[0]], axis: -1)
        }
        for i in 0..<layers {
            try check()
            let layer = "layers.\(i)."
            var h = try norm(x, layer + "pre_self_attn_layernorm")
            var q = heads(try w.linear(h, layer + "self_attn.q_proj"), headCount)
            var k = heads(try w.linear(h, layer + "self_attn.k_proj"), headCount)
            let v = heads(try w.linear(h, layer + "self_attn.v_proj"), headCount)
            q = q * cosine.asType(q.dtype) + rotate(q) * sine.asType(q.dtype)
            k = k * cosine.asType(k.dtype) + rotate(k) * sine.asType(k.dtype)
            var qk = matmul(q, k.transposed(0, 1, 3, 2)) * Float(0.125)
            qk = tanh(qk / Float(50)) * Float(50)
            qk = qk + hidden
            let p = softmax(qk.asType(.float32), axis: -1).asType(v.dtype)
            h = try w.linear(joined(matmul(p, v)), layer + "self_attn.o_proj")
            x = x + (try norm(h, layer + "post_self_attn_layernorm"))

            h = try norm(x, layer + "pre_feedforward_layernorm")
            let g = try w.linear(h, layer + "mlp.gate_proj")
            // GELU, the tanh approximation.
            let curve: MLXArray = g + Float(0.044715) * pow(g, 3)
            let gate: MLXArray = g * Float(0.5) * (1 + tanh(Float(0.7978845608028654) * curve))
            h = try w.linear(gate * (try w.linear(h, layer + "mlp.up_proj")), layer + "mlp.down_proj")
            x = x + (try norm(h, layer + "post_feedforward_layernorm"))
            eval(x)
        }
        let out = try norm(x, "norm")
        eval(out)
        return (out, MLXArray(mask).reshaped([1, length]))
    }
}

// MARK: Conditioning

enum MusicConditioning {
    /** (1, 1, 768): the length of the music as the transformer is told it. [w] holds the DiT file's "cond." arrays. */
    static func seconds(_ seconds: Double, weights w: MusicWeights) throws -> MLXArray {
        let s = Float(min(384, max(0, seconds)))
        let t = MLXArray([s / 384]).reshaped([1, 1])
        let ramp = MLXArray((0..<128).map(Float.init)) / Float(127)
        let low = Float(log(0.5)), high = Float(log(10_000.0))
        let freqs = exp(ramp * (high - low) + low)
        let args = t * freqs * Float(2) * Float.pi
        let features = concatenated([cos(args), sin(args)], axis: -1)
        let out = matmul(features, try w("cond.seconds_total_weight").transposed()) + (try w("cond.seconds_total_bias"))
        return out.reshaped([1, 1, 768])
    }

    /** What the transformer attends to (1, 257, 768), and the length's embedding (1, 768). */
    static func make(embeds: MLXArray, mask: MLXArray, seconds: Double, weights w: MusicWeights) throws -> (cross: MLXArray, global: MLXArray) {
        let m = mask.asType(.float16).reshaped([1, mask.dim(1), 1])
        let padding = try w("cond.padding_embedding").asType(.float16).reshaped([1, 1, 768])
        let padded = embeds.asType(.float16) * m + padding * (1 - m)
        let length = try self.seconds(seconds, weights: w).asType(.float16)
        let cross = concatenated([padded, length], axis: 1)
        let global = length.reshaped([1, 768])
        eval(cross, global)
        return (cross, global)
    }
}

// MARK: The transformer

/** The diffusion transformer: 20 blocks of 1024 with 64 memory tokens. */
struct MusicDiT {
    private static let depth = 20
    private static let memory = 64
    private static let headCount = 16
    private static let normEps: Float = 1e-5
    private static let qkEps: Float = 1e-6
    let weights: MusicWeights

    private func rms(_ x: MLXArray, _ name: String, _ eps: Float) throws -> MLXArray {
        MLXFast.rmsNorm(x, weight: try weights("\(name).weight"), eps: eps)
    }

    /** linear → SiLU → linear, the reference's "name.0" and "name.2". */
    private func mlp(_ x: MLXArray, _ name: String, bias: Bool = false) throws -> MLXArray {
        try weights.linear(silu(try weights.linear(x, "\(name).0", bias: bias)), "\(name).2", bias: bias)
    }

    private func selfAttention(_ x: MLXArray, _ name: String) throws -> MLXArray {
        let parts = split(try weights.linear(x, "\(name).to_qkv"), parts: 3, axis: -1)
        let q = rope(try rms(heads(parts[0], Self.headCount), "\(name).q_norm", Self.qkEps))
        let k = rope(try rms(heads(parts[1], Self.headCount), "\(name).k_norm", Self.qkEps))
        let out = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: heads(parts[2], Self.headCount), scale: 0.125, mask: nil)
        return try weights.linear(joined(out), "\(name).to_out")
    }

    private func crossAttention(_ x: MLXArray, _ context: MLXArray, _ name: String) throws -> MLXArray {
        let parts = split(try weights.linear(context, "\(name).to_kv"), parts: 2, axis: -1)
        let q = try rms(heads(try weights.linear(x, "\(name).to_q"), Self.headCount), "\(name).q_norm", Self.qkEps)
        let k = try rms(heads(parts[0], Self.headCount), "\(name).k_norm", Self.qkEps)
        let out = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: heads(parts[1], Self.headCount), scale: 0.125, mask: nil)
        return try weights.linear(joined(out), "\(name).to_out")
    }

    /** The velocity for latents [x] (1, 256, length) at time [t] (1). */
    func callAsFunction(_ x: MLXArray, t: MLXArray, cross: MLXArray, global: MLXArray) throws -> MLXArray {
        let w = weights
        let context = try mlp(cross, "to_cond_embed")
        let globalPre = try mlp(global, "to_global_embed")
        let ramp = linspace(Float(0), Float(1), count: 128)
        let low = Float(log(0.5)), high = Float(log(10_000.0))
        let freqs = exp(ramp * (high - low) + low) * (2 * Float.pi)
        let args = t.reshaped([t.dim(0), 1]) * freqs
        let embedded = globalPre + (try mlp(concatenated([cos(args), sin(args)], axis: -1), "to_timestep_embed", bias: true))

        let channelsLast = x.transposed(0, 2, 1)
        let length = channelsLast.dim(1)
        var h = conv1d(channelsLast, try w("preprocess_conv.weight")) + channelsLast
        h = try w.linear(h, "transformer.project_in")
        let tokens = try w("transformer.memory_tokens").reshaped([1, Self.memory, 1024])
        h = concatenated([tokens, h], axis: 1)
        let g = try mlp(embedded, "transformer.global_cond_embedder", bias: true)
        // Text to audio has nothing to keep: the local conditioning is all zeros.
        let local = MLXArray.zeros([1, length, 257], type: Float.self)
        let pad = MLXArray.zeros([1, Self.memory, 1024], type: Float.self)
        for i in 0..<Self.depth {
            let layer = "transformer.layers.\(i)."
            let localEmbed = try w.linear(silu(try w.linear(local, layer + "to_local_embed.seq.0", bias: true)), layer + "to_local_embed.seq.2", bias: true)
            let added = concatenated([pad.asType(localEmbed.dtype), localEmbed], axis: 1)
            let ss = (try w(layer + "to_scale_shift_gate") + g).reshaped([g.dim(0), 1, g.dim(1)])
            let p = split(ss, parts: 6, axis: -1)
            var y = try rms(h, layer + "pre_norm", Self.normEps)
            y = y * (1 + p[0]) + p[1]
            y = try selfAttention(y, layer + "self_attn")
            y = y * sigmoid(1 - p[2])
            h = y + h
            h = h + (try crossAttention(try rms(h, layer + "cross_attend_norm", Self.normEps), context, layer + "cross_attn"))
            h = h + added
            y = try rms(h, layer + "ff_norm", Self.normEps)
            y = y * (1 + p[3]) + p[4]
            let both = split(try w.linear(y, layer + "ff.ff.0.proj", bias: true), parts: 2, axis: -1)
            y = try w.linear(both[0] * silu(both[1]), layer + "ff.ff.2", bias: true)
            y = y * sigmoid(1 - p[5])
            h = y + h
        }
        h = h[0..., Self.memory..., 0...]
        h = try w.linear(h, "transformer.project_out")
        let out = conv1d(h, try w("postprocess_conv.weight")) + h
        return out.transposed(0, 2, 1)
    }
}

// MARK: Sampling

enum MusicSampler {
    static let steps = 8
    static let latentChannels = 256
    static let samplesPerLatent = 4096

    static func latentLength(seconds: Double) -> Int {
        max(1, Int((seconds * Double(VideoMusicRules.sampleRate) / Double(samplesPerLatent)).rounded(.up)))
    }

    /** The times of the 8 steps, 1 → 0, warped by the log-SNR shift. */
    static func schedule() -> MLXArray {
        let t = linspace(Float(1), Float(0), count: steps + 1)
        let logsnr = Float(2) - t * (Float(2) - Float(-6.2))
        var out = sigmoid(-logsnr)
        out = which(t .<= 0, MLXArray.zeros(like: out), out)
        out = which(t .>= 1, MLXArray.ones(like: out), out)
        out = concatenated([MLXArray([Float(1)]), out[1...]], axis: 0)
        eval(out)
        return out
    }

    /** The noise a run starts from. */
    static func noise(length: Int, seed: UInt64) -> MLXArray {
        normal([1, latentChannels, length], dtype: .float16, key: key(seed))
    }

    /** Ping-pong sampling: denoise, then noise again to the next time. [step] is told how far it is; it may throw to stop. */
    static func sample(_ start: MLXArray, seed: UInt64, model: (MLXArray, MLXArray) throws -> MLXArray,
                       step: (Int) throws -> Void) throws -> MLXArray {
        let times = schedule().asArray(Float.self)
        var x = start
        var state = key(seed &+ 1)
        for i in 0..<steps {
            try step(i)
            let now = MLXArray(times[i]), next = MLXArray(times[i + 1])
            // The reference's promotions: the time is fp32, and from the second step so are the latents.
            let t = now * MLXArray.ones([x.dim(0)], type: Float.self).asType(x.dtype)
            let v = try model(x, t)
            let denoised = x - now.asType(x.dtype) * v
            if i < steps - 1, times[i + 1] > 0 {
                let (rest, sub) = split(key: state)
                state = rest
                let fresh = normal(x.shape, dtype: x.dtype, key: sub)
                x = (1 - next).asType(x.dtype) * denoised + next.asType(x.dtype) * fresh
            } else {
                x = denoised
            }
            eval(x)
        }
        try step(steps)
        return x
    }
}

// MARK: The decoder

/** SAME-S: latents (1, 256, length) → audio patches (1, 512, length × 16), in overlapping windows. */
struct MusicDecoder {
    private static let dim = 768
    private static let headCount = 12
    /** 17 positions a latent: the slot itself and 16 new ones; attention runs in chunks of 34, shifted half way through. */
    private static let chunk = 34
    private static let shift = 17
    static let window = 8
    static let overlap = 2
    let weights: MusicWeights

    init(weights: MusicWeights) throws {
        var w = weights
        // PyTorch's (out, in, k) → MLX's (out, k, in).
        let mapping = try w("mapping.weight")
        if mapping.ndim == 3, mapping.dim(1) == Self.dim, mapping.dim(2) == 3 { w.set("mapping.weight", mapping.transposed(0, 2, 1)) }
        self.weights = w
    }

    private func dyt(_ x: MLXArray, _ name: String) throws -> MLXArray {
        try weights("\(name).gamma") * tanh(try weights("\(name).alpha") * x) + (try weights("\(name).beta"))
    }

    private func block(_ x: MLXArray, _ i: Int) throws -> MLXArray {
        let layer = "blocks.\(i)."
        let parts = split(try weights.linear(try dyt(x, layer + "pre_norm"), layer + "attn.to_qkv"), parts: 5, axis: -1)
        func prepared(_ part: MLXArray, _ norm: String) throws -> MLXArray { rope(try dyt(heads(part, Self.headCount), layer + "attn." + norm)) }
        let q = try prepared(parts[0], "q_norm"), k = try prepared(parts[1], "k_norm")
        let v = heads(parts[2], Self.headCount)
        let qd = try prepared(parts[3], "q_norm"), kd = try prepared(parts[4], "k_norm")
        let main = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: v, scale: 0.125, mask: nil)
        let diff = MLXFast.scaledDotProductAttention(queries: qd, keys: kd, values: v, scale: 0.125, mask: nil)
        var y = x + (try weights.linear(joined(main - diff), layer + "attn.to_out"))
        let both = split(try weights.linear(try dyt(y, layer + "ff_norm"), layer + "ff.glu_proj", bias: true), parts: 2, axis: -1)
        y = y + (try weights.linear(both[0] * silu(both[1]), layer + "ff.proj_out", bias: true))
        return y
    }

    /** One window of latents of an even length. */
    func callAsFunction(_ latents: MLXArray) throws -> MLXArray {
        let batch = latents.dim(0), length = latents.dim(2)
        var x = latents * (try weights("running_std"))
        x = try weights.linear(x.transposed(0, 2, 1), "project_in", bias: true)
        let new = broadcast(try weights("new_tokens").reshaped([1, 1, 1, Self.dim]), to: [batch, length, 16, Self.dim])
        x = concatenated([x.reshaped([batch, length, 1, Self.dim]), new], axis: 2)
        let inner = length * 17
        x = x.reshaped([batch * inner / Self.chunk, Self.chunk, Self.dim])
        for i in 0..<3 { x = try block(x, i) }
        x = x.reshaped([batch, inner, Self.dim])
        x = concatenated([x[0..., 0..<Self.shift, 0...], x, x[0..., (inner - Self.shift)..<inner, 0...]], axis: 1)
        x = x.reshaped([batch * (inner + Self.chunk) / Self.chunk, Self.chunk, Self.dim])
        for i in 3..<6 { x = try block(x, i) }
        x = x.reshaped([batch, inner + Self.chunk, Self.dim])
        x = x[0..., Self.shift..<(Self.shift + inner), 0...]
        x = x.reshaped([batch * length, 17, Self.dim])
        x = x[0..., 1..., 0...]
        x = x.reshaped([batch, length * 16, Self.dim])
        let out = conv1d(x, try weights("mapping.weight"), padding: 1) + (try weights("mapping.bias"))
        return out.transposed(0, 2, 1)
    }

    /** All of [latents], window by window; every call sees real latents only. [progress] is 0…1 and may throw to stop. */
    func decode(_ latents: MLXArray, progress: (Double) throws -> Void) throws -> MLXArray {
        let total = latents.dim(2)
        let kernel = Self.window + 2 * Self.overlap
        guard total > kernel else { return try self(latents) }
        func part(_ x: MLXArray, _ from: Int, _ to: Int) -> MLXArray { x[0..., 0..., from..<to] }
        func run(_ from: Int, _ to: Int) throws -> MLXArray {
            try progress(Double(from) / Double(total))
            let out = try self(part(latents, from, to))
            eval(out)
            return out
        }
        var pieces: [MLXArray] = []
        var at = Self.window + Self.overlap
        pieces.append(part(try run(0, kernel), 0, at * 16))
        while at + Self.window + Self.overlap <= total {
            pieces.append(part(try run(at - Self.overlap, at + Self.window + Self.overlap), Self.overlap * 16, (Self.overlap + Self.window) * 16))
            at += Self.window
        }
        let left = total - at
        if left > 0 { pieces.append(part(try run(total - kernel, total), (kernel - left) * 16, kernel * 16)) }
        return concatenated(pieces, axis: 2)
    }

    /** Patches (1, 512, n) → stereo samples (1, 2, n × 256). */
    static func unpatch(_ patches: MLXArray) -> MLXArray {
        let length = patches.dim(2)
        return patches.reshaped([1, 2, 256, length]).transposed(0, 1, 3, 2).reshaped([1, 2, length * 256])
    }
}
