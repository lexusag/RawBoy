import CoreGraphics
import CoreImage
import Foundation
import Metal
import MLX
import MLXLMCommon
import MLXVLM

/**
 * The local model behind `FrameDescribing`, in the app only (the tests build without MLX).
 *
 * `stateLock` owns `loadedContext`, `busy`, `held` and `idleTimer`. The weights are loaded, used and dropped only by
 * whoever has the turn in `MLXShared`. One frame at a time, each in a fresh session; the weights go after a minute
 * without work, before an export, when the system runs short of memory and with Remove Model. Nothing that the model
 * says is written to disk or to a log.
 */
final class DescribeEngine: FrameDescribing, @unchecked Sendable {
    /** An export wants the memory: the frame is described again afterwards. */
    private struct Interrupted: Error {}

    let model: DownloadableModel
    let folder: URL

    private let stateLock = NSLock()
    private var loadedContext: ModelContext?
    /** Has the turn, perhaps still loading. */
    private var busy = false
    /** An export runs: nothing is loaded until it is over. */
    private var held = false
    private var idleTimer: DispatchSourceTimer?
    private let unloadQueue = DispatchQueue(label: "app.rawboy.desktop.describe.unload", qos: .userInitiated)
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    init(model: DownloadableModel = DescribeModelSpec.standard, folder: URL = DescribeModelSpec.folder) {
        self.model = model
        self.folder = folder
        MLXShared.registerUnloader(.describe) { [weak self] in self?.dropModel() }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: unloadQueue)
        source.setEventHandler { [weak self] in self?.unloadSynchronously() }
        source.resume()
        memoryPressureSource = source
    }

    deinit {
        memoryPressureSource?.cancel()
        idleTimer?.cancel()
    }

    var unavailableReason: String? {
        if MTLCreateSystemDefaultDevice() == nil {
            return "Describing frames requires a Mac with Apple silicon."
        }
        return DescribeModelSpec.memoryUnavailableReason()
    }

    var isModelInstalled: Bool {
        model.isInstalled(in: folder)
    }

    func describeRaw(image: CGImage, prompt: String, work: VideoWork) async throws -> String {
        if let reason = unavailableReason {
            throw AssistantError(code: .unavailable, message: reason)
        }
        guard isModelInstalled else {
            throw AssistantError(code: .unavailable, message: DescribeModelSpec.downloadGuidance)
        }
        try work.check()

        // Ensure image long side is <= 768 px before entering MLX.
        let resized = Self.limitLongSide(image, maxLongSide: DescribeModelSpec.maxLongSide)

        while true {
            while stateLock.withLock({ held }) {
                try work.check()
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            do {
                return try await answer(resized, prompt, work)
            } catch is Interrupted {
                continue
            }
        }
    }

    private func answer(_ image: CGImage, _ prompt: String, _ work: VideoWork) async throws -> String {
        try await MLXShared.acquireForDescribing(work)
        // `busy` first, then `held` in `check`: `hold` does it the other way round, so one of the two always sees the other.
        stateLock.withLock { busy = true }
        cancelIdleTimer()
        MLXShared.evictOthers(keeping: .describe)
        let previousCacheLimit = Memory.cacheLimit
        Memory.cacheLimit = MLXShared.cacheLimit
        defer {
            Memory.cacheLimit = previousCacheLimit
            Memory.clearCache()
            stateLock.withLock { busy = false }
            MLXShared.release()
            scheduleIdleUnload()
        }
        do {
            // MLX reports its errors (out of memory, a bad shape) through this, instead of ending the app. Loading too.
            return try await withError { try await self.generate(image, prompt, work) }
        } catch let error where error is CancellationError || error is Interrupted {
            throw error
        } catch {
            // Whatever is left of the model after an error isn't trusted with the next frame.
            dropModel()
            throw error
        }
    }

    private func check(_ work: VideoWork) throws {
        try work.check()
        if stateLock.withLock({ held }) { throw Interrupted() }
    }

    private func generate(_ resized: CGImage, _ prompt: String, _ work: VideoWork) async throws -> String {
        try check(work)
        let context: ModelContext
        if let existing = stateLock.withLock({ loadedContext }) {
            context = existing
        } else {
            context = try await Self.loadContext(from: folder)
            try check(work)
            stateLock.withLock { loadedContext = context }
        }

        // Prepare multimodal input (single frame, fresh chat, thinking disabled).
        // The library's Qwen processor hands a still picture's pixels over in linear light, where the model expects them
        // as they are in the file (sRGB): everything looked several stops too dark, and dim footage was black to it.
        let picture = MediaProcessing.inSRGBToneCurveSpace(CIImage(cgImage: resized))
        let chat: [Chat.Message] = [
            .system(FrameDescriptionPrompt.systemPrompt),
            .user(prompt, images: [.ciImage(picture)]),
        ]
        let userInput = UserInput(
            chat: chat,
            processing: .init(resize: CGSize(width: resized.width, height: resized.height)),
            additionalContext: ["enable_thinking": false]
        )
        let lmInput = try await context.processor.prepare(input: userInput)
        try check(work)

        let params = GenerateParameters(maxTokens: DescribeModelSpec.maxTokens, temperature: 0)
        var stopTokenIds = context.configuration.eosTokenIds
        if let eos = context.tokenizer.eosTokenId { stopTokenIds.insert(eos) }
        for extra in ["<|im_end|>", "<|endoftext|>"] {
            if let id = context.tokenizer.convertTokenToId(extra) { stopTokenIds.insert(id) }
        }
        var iterator = try TokenIterator(input: lmInput, model: context.model,
                                         cache: context.model.newCache(parameters: params), parameters: params)
        var generated: [Int] = []
        // The GPU has to be done with the weights before anybody drops them.
        defer { Stream().synchronize() }
        while let token = iterator.next() {
            try check(work)
            if token == context.tokenizer.unknownTokenId || stopTokenIds.contains(token) { break }
            generated.append(token)
        }
        return context.tokenizer.decode(tokenIds: generated, skipSpecialTokens: true)
    }

    func unload() {
        unloadQueue.async { [weak self] in self?.unloadSynchronously() }
    }

    /**
     * Returns once no weights are loaded; not for the main thread. Without a model it touches nothing of MLX, and it
     * doesn't wait for music, which has dropped the weights itself before it began.
     */
    func unloadSynchronously() {
        while stateLock.withLock({ busy || loadedContext != nil }) {
            if MLXShared.tryAcquire(.describe) {
                dropModel()
                Memory.clearCache()
                MLXShared.release()
                return
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /** Before an export: stops the frame being described and returns once the memory is free. `resume` lets it go on. */
    func hold() async {
        stateLock.withLock { held = true }
        await withCheckedContinuation { done in
            unloadQueue.async {
                self.unloadSynchronously()
                done.resume()
            }
        }
    }

    func resume() {
        stateLock.withLock { held = false }
    }

    /** Only for whoever has the turn in `MLXShared`. */
    private func dropModel() {
        cancelIdleTimer()
        stateLock.withLock { loadedContext = nil }
    }

    private func cancelIdleTimer() {
        stateLock.withLock {
            idleTimer?.cancel()
            idleTimer = nil
        }
    }

    private func scheduleIdleUnload() {
        stateLock.withLock {
            idleTimer?.cancel()
            guard loadedContext != nil else {
                idleTimer = nil
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: unloadQueue)
            timer.schedule(deadline: .now() + DescribeModelSpec.idleUnloadSeconds)
            timer.setEventHandler { [weak self] in
                self?.unloadSynchronously()
            }
            idleTimer = timer
            timer.resume()
        }
    }

    private static func loadContext(from directory: URL) async throws -> ModelContext {
        let loader = TransformersTokenizerLoader()
        var context = try await VLMModelFactory.shared.load(from: directory, using: loader)
        context.configuration.extraEOSTokens.insert("<|im_end|>")
        context.configuration.extraEOSTokens.insert("<|endoftext|>")
        return context
    }

    /** Scales [image] down proportionally if its long side exceeds [maxLongSide]. */
    static func limitLongSide(_ image: CGImage, maxLongSide: Int) -> CGImage {
        let w = image.width, h = image.height
        let longest = max(w, h)
        guard longest > maxLongSide, w > 0, h > 0 else { return image }
        let scale = Double(maxLongSide) / Double(longest)
        let nw = max(16, Int((Double(w) * scale).rounded()))
        let nh = max(16, Int((Double(h) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: nw,
                height: nh,
                bitsPerComponent: 8,
                bytesPerRow: nw * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? image
    }
}
