import AVFoundation
import CoreGraphics
import Foundation
import MLX
import MLXLMCommon
import MLXVLM
import UniformTypeIdentifiers

/**
 * Debug probe for the local frame description model, parallel to `MusicProbe`.
 * Runs before the app touches settings or windows when `RAWBOY_DESCRIBE_PROBE` is set, and exits when done.
 *
 * Usage:
 *   RAWBOY_DESCRIBE_PROBE=<video/photo file or folder> [RAWBOY_DESCRIBE_MODELS=<folder>]
 *     [RAWBOY_DESCRIBE_EVERY=4] [RAWBOY_DESCRIBE_FREELY=1]
 *     "…/RawBoy Desktop.app/Contents/MacOS/RawBoy Desktop"
 *
 * Also supports `RAWBOY_DESCRIBE_CHECK_METADATA=<folder>` to verify `config.json`, `preprocessor_config.json`,
 * `tokenizer_config.json`, `tokenizer.json`, and `chat_template.jinja` against `VLMModelFactory` and
 * `TransformersTokenizerLoader` without loading safetensors weights.
 *
 * Writes NO pictures and logs NO raw model text.
 */
enum DescribeProbe {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        if let metaDir = env["RAWBOY_DESCRIBE_CHECK_METADATA"] {
            setbuf(stdout, nil)
            Task.detached {
                do {
                    try await checkMetadata(URL(fileURLWithPath: metaDir, isDirectory: true))
                } catch {
                    print("DESCRIBE_CHECK failed: \(error.localizedDescription)")
                    exit(1)
                }
                exit(0)
            }
            RunLoop.main.run()
        }

        guard let targetPath = env["RAWBOY_DESCRIBE_PROBE"] else { return }
        setbuf(stdout, nil)
        let models = env["RAWBOY_DESCRIBE_MODELS"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? DescribeModelSpec.folder
        let every = env["RAWBOY_DESCRIBE_EVERY"].flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil } ?? DescribeModelSpec.defaultEverySeconds
        let freely = env["RAWBOY_DESCRIBE_FREELY"] == "1"

        Task.detached {
            do {
                try await runProbe(target: URL(fileURLWithPath: targetPath), models: models, every: every, allowNote: freely)
            } catch {
                print("DESCRIBE failed: \(error.localizedDescription)")
                exit(1)
            }
            exit(0)
        }
        RunLoop.main.run()
    }

    private static func footprint() -> (nowGB: Double, peakGB: Double) {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return (Double(info.ri_phys_footprint) / 1e9, Double(info.ri_lifetime_max_phys_footprint) / 1e9)
    }

    /**
     * Proves what can be verified without weights: `config.json` against `VLMTypeRegistry`,
     * `preprocessor_config.json` against `VLMProcessorTypeRegistry`, `TransformersTokenizerLoader`
     * against the real tokenizer files, and rendering `chat_template.jinja` with `enable_thinking: false`.
     */
    private static func checkMetadata(_ dir: URL) async throws {
        let configData = try Data(contentsOf: dir.appendingPathComponent("config.json"))
        let baseConfig = try JSONDecoder.json5().decode(BaseConfiguration.self, from: configData)
        print("DESCRIBE_CHECK config.model_type = \(baseConfig.modelType)")
        let model = try await VLMTypeRegistry.shared.createModel(configuration: configData, modelType: baseConfig.modelType)
        print("DESCRIBE_CHECK VLMTypeRegistry created = \(type(of: model))")

        let loader = TransformersTokenizerLoader()
        let tokenizer = try await loader.load(from: dir)
        print("DESCRIBE_CHECK tokenizer loaded; eosToken = \(tokenizer.eosToken ?? "nil"), eosTokenId = \(tokenizer.eosTokenId.map(String.init) ?? "nil")")
        print("DESCRIBE_CHECK <|image_pad|> = \(tokenizer.convertTokenToId("<|image_pad|>") ?? -1), <|vision_start|> = \(tokenizer.convertTokenToId("<|vision_start|>") ?? -1), <|vision_end|> = \(tokenizer.convertTokenToId("<|vision_end|>") ?? -1)")

        let procData = try Data(contentsOf: dir.appendingPathComponent("preprocessor_config.json"))
        let baseProc = try JSONDecoder.json5().decode(BaseProcessorConfiguration.self, from: procData)
        print("DESCRIBE_CHECK processor_class = \(baseProc.processorClass)")
        let processor = try await VLMProcessorTypeRegistry.shared.createModel(
            configuration: procData,
            processorType: baseProc.processorClass,
            tokenizer: tokenizer
        )
        print("DESCRIBE_CHECK VLMProcessorTypeRegistry created = \(type(of: processor))")

        let messages: [[String: any Sendable]] = [
            ["role": "system", "content": FrameDescriptionPrompt.systemPrompt],
            ["role": "user", "content": [
                ["type": "image"],
                ["type": "text", "text": FrameDescriptionPrompt.userPrompt(includeNote: true, retry: false)],
            ]],
        ]
        let tokensNoThink = try tokenizer.applyChatTemplate(
            messages: messages,
            tools: nil,
            additionalContext: ["enable_thinking": false]
        )
        let rendered = tokenizer.decode(tokenIds: tokensNoThink, skipSpecialTokens: false)
        print("DESCRIBE_CHECK chat_template token count = \(tokensNoThink.count)")
        print("DESCRIBE_CHECK contains <|vision_start|><|image_pad|><|vision_end|>: \(rendered.contains("<|vision_start|><|image_pad|><|vision_end|>"))")
        print("DESCRIBE_CHECK contains empty think block (<think>\\n\\n</think>): \(rendered.contains("<think>\n\n</think>"))")

        guard rendered.contains("<|vision_start|><|image_pad|><|vision_end|>"),
              rendered.contains("<think>\n\n</think>")
        else {
            throw AssistantError(code: .failed, message: "Chat template verification failed.")
        }
        print("DESCRIBE_CHECK OK")
    }

    private static func runProbe(target: URL, models: URL, every: Double, allowNote: Bool) async throws {
        let engine = DescribeEngine(model: DescribeModelSpec.standard, folder: models)
        if let reason = engine.unavailableReason {
            throw AssistantError(code: .unavailable, message: reason)
        }
        guard engine.isModelInstalled else {
            throw AssistantError(code: .unavailable, message: "Model is not installed in \(models.path).")
        }

        let files = collectFiles(at: target)
        guard !files.isEmpty else {
            throw AssistantError(code: .not_found, message: "No readable photo or video files at \(target.path).")
        }

        let startMem = footprint()
        print(String(format: "DESCRIBE starting: %d file(s), baseline footprint %.2f GB", files.count, startMem.nowGB))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        let work = VideoWork()
        var frameCount = 0
        var readableCount = 0
        let totalStart = Date()

        for file in files {
            if VideoStill.isPhoto(file) {
                guard let image = VideoStill.image(file, maxSide: DescribeModelSpec.maxLongSide) else {
                    print("DESCRIBE \(file.lastPathComponent) @ 0.000s: unreadable (could not decode photo)")
                    continue
                }
                let t0 = Date()
                let desc = try await FrameDescriberRunner.describe(image: image, using: engine, allowNote: allowNote, work: work)
                let dt = -t0.timeIntervalSinceNow
                frameCount += 1
                if let desc {
                    readableCount += 1
                    let json = (try? encoder.encode(desc.toJSON(includeNote: allowNote))).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    print(String(format: "DESCRIBE %@ @ 0.000s: %.2fs readable %@", file.lastPathComponent, dt, json))
                } else {
                    print(String(format: "DESCRIBE %@ @ 0.000s: %.2fs unreadable", file.lastPathComponent, dt))
                }
                continue
            }

            let media = try await VideoMedia.load(file)
            guard media.video != nil, media.duration > 0 else { continue }
            var sampleTimes: [Double] = []
            if files.count == 1 {
                var t = 0.0
                while t <= media.duration && sampleTimes.count < DescribeModelSpec.maxFramesPerCall {
                    sampleTimes.append(t)
                    t += every
                }
            } else {
                sampleTimes = [media.duration / 2]
            }

            var project = VideoProject()
            project.width = Int(media.width)
            project.height = Int(media.height)
            project.clips = [VideoClip(path: file.path, sourceDuration: media.duration)]
            for t in sampleTimes {
                // Drawn the way `video_describe` does it: upright, and with the file's own curve and colours undone.
                guard let image = try? await VideoEditorModel.renderFrame(project: project, material: VideoMaterial(media: [file.path: media]), at: t,
                                                                          maxLongSide: DescribeModelSpec.maxLongSide, work: work)
                else {
                    print(String(format: "DESCRIBE %@ @ %.3fs: unreadable (could not extract frame)", file.lastPathComponent, t))
                    continue
                }
                let t0 = Date()
                let desc = try await FrameDescriberRunner.describe(image: image, using: engine, allowNote: allowNote, work: work)
                let dt = -t0.timeIntervalSinceNow
                frameCount += 1
                if let desc {
                    readableCount += 1
                    let json = (try? encoder.encode(desc.toJSON(includeNote: allowNote))).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    print(String(format: "DESCRIBE %@ @ %.3fs: %.2fs readable %@", file.lastPathComponent, t, dt, json))
                } else {
                    print(String(format: "DESCRIBE %@ @ %.3fs: %.2fs unreadable", file.lastPathComponent, t, dt))
                }
            }
        }

        let afterRun = footprint()
        let activeMB = Memory.activeMemory >> 20
        let cacheMB = Memory.cacheMemory >> 20
        // As when an export begins in the middle of a frame: stopped, the memory free, and the frame described afterwards.
        if let file = files.first(where: { VideoStill.isPhoto($0) }), let image = VideoStill.image(file, maxSide: DescribeModelSpec.maxLongSide) {
            let frame = Task { try await FrameDescriberRunner.describe(image: image, using: engine, allowNote: allowNote, work: work) }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            let began = Date()
            await engine.hold()
            print(String(format: "DESCRIBE hold: %.2fs, footprint %.2f GB, MLX active %d MB", -began.timeIntervalSinceNow, footprint().nowGB, Memory.activeMemory >> 20))
            engine.resume()
            print("DESCRIBE after the hold: \(try await frame.value == nil ? "unreadable" : "readable")")
        }
        engine.unloadSynchronously()
        print("DESCRIBE unloaded: MLX active \(Memory.activeMemory >> 20) MB, cache \(Memory.cacheMemory >> 20) MB")
        for _ in 0..<4 {
            print(String(format: "DESCRIBE footprint %.2f GB", footprint().nowGB))
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        let afterUnload = footprint()
        print(String(
            format: "DESCRIBE done: %d/%d readable in %.1fs | footprint now %.2f GB, after unload %.2f GB, highest %.2f GB | MLX active %d MB cache %d MB",
            readableCount, frameCount, -totalStart.timeIntervalSinceNow,
            afterRun.nowGB, afterUnload.nowGB, afterRun.peakGB, activeMB, cacheMB
        ))
    }

    private static func collectFiles(at url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue { return [url] }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { u in
            if VideoStill.isPhoto(u) { return true }
            return UTType(filenameExtension: u.pathExtension.lowercased())?.conforms(to: .movie) == true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
