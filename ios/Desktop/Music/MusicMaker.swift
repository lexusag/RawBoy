import Foundation
import Metal
import MLX

/** The music model at work: one job at a time, each stage's weights gone before the next, nothing kept afterwards. */
final class MusicMaker: VideoMusicMaking, @unchecked Sendable {
    /** MLX's state is the process's own: two jobs would also hold two models. */
    private static let one = NSLock()

    let unavailable: String? = MTLCreateSystemDefaultDevice() == nil ? "Making music needs a Mac with Apple silicon." : nil

    /** What the stages made, for checking against the reference. */
    struct Trace {
        var tokens: [Int] = []
        var embeds: MLXArray?
        var cross: MLXArray?
        var latents: MLXArray?
    }

    func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio {
        var trace = Trace()
        return try run(request, models: models, work: work, trace: &trace)
    }

    func run(_ request: VideoMusicRequest, models: URL, work: VideoWork, trace: inout Trace) throws -> VideoMusicAudio {
        if let unavailable { throw VideoMusicFailure(message: unavailable) }
        guard Self.one.try() else { throw VideoMusicFailure(message: "Music is already being made.") }
        defer {
            Self.one.unlock()
            Memory.clearCache()
        }
        // Freed weights aren't kept for the next stage.
        let cache = Memory.cacheLimit
        Memory.cacheLimit = 256 << 20
        defer { Memory.cacheLimit = cache }
        // MLX reports its errors (out of memory, a bad shape) through this, instead of ending the app.
        return try withError {
            try generate(request, models: models, work: work, trace: &trace)
        }
    }

    private func npz(_ name: String, _ models: URL) throws -> VideoMusicNpz {
        try VideoMusicNpz(url: models.appendingPathComponent(name))
    }

    private func generate(_ request: VideoMusicRequest, models: URL, work: VideoWork, trace: inout Trace) throws -> VideoMusicAudio {
        let length = MusicSampler.latentLength(seconds: request.seconds)

        // 1. The words.
        let (embeds, mask) = try autoreleasepool { () -> (MLXArray, MLXArray) in
            let file = try npz("t5gemma_f16.npz", models)
            let tokens = try VideoMusicTokenizer(model: try file.array("TOKENIZER_MODEL").data).encode(request.prompt)
            trace.tokens = tokens
            try work.check()
            let weights = try MusicWeights(file)
            return try MusicTextEncoder.run(tokens, weights: weights, check: work.check)
        }
        trace.embeds = embeds
        Memory.clearCache()
        work.progress = 0.15

        // 2 and 3. The conditioning and the transformer, both from one file.
        let latents = try autoreleasepool { () -> MLXArray in
            let file = try npz("dit_sm-music_f16.npz", models)
            let conditioner = try MusicWeights(file) { $0.hasPrefix("cond.") }
            let (cross, global) = try MusicConditioning.make(embeds: embeds, mask: mask, seconds: request.seconds, weights: conditioner)
            trace.cross = cross
            try work.check()
            let weights = try MusicWeights(file, type: .float16) { !$0.hasPrefix("cond.") }
            weights.evaluate()
            let model = MusicDiT(weights: weights)
            return try MusicSampler.sample(MusicSampler.noise(length: length, seed: request.seed), seed: request.seed,
                                           model: { try model($0, t: $1, cross: cross, global: global) }) { done in
                try work.check()
                work.progress = 0.2 + 0.55 * Double(done) / Double(MusicSampler.steps)
            }
        }
        trace.latents = latents
        Memory.clearCache()

        // 4. The sound.
        return try autoreleasepool { () -> VideoMusicAudio in
            let weights = try MusicWeights(try npz("same_s_decoder_f32.npz", models), type: .float32)
            weights.evaluate()
            let decoder = try MusicDecoder(weights: weights)
            let patches = try decoder.decode(latents.asType(.float32)) { done in
                try work.check()
                work.progress = 0.75 + 0.25 * done
            }
            eval(patches)
            let audio = MusicDecoder.unpatch(patches)
            let wanted = min(audio.dim(2), Int((request.seconds * Double(VideoMusicRules.sampleRate)).rounded()))
            let samples = audio[0, 0..., 0..<wanted].asType(.float32)
            eval(samples)
            let left = samples[0].asArray(Float.self), right = samples[1].asArray(Float.self)
            try work.check()
            work.progress = 1
            return VideoMusicAudio(left: left, right: right)
        }
    }
}
