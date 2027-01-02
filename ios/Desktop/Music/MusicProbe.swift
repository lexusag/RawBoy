import Foundation
import MLX
import RawBoyEngine

/**
 * Debug only by an environment variable, and it quits before the app touches any setting or window:
 * `RAWBOY_MUSIC_PROBE=<folder> RAWBOY_MUSIC_MODELS=<folder> "…/RawBoy Desktop.app/Contents/MacOS/RawBoy Desktop"`.
 * With `RAWBOY_MUSIC_PARITY=<folder of tokens.json and reference.npz>` it compares each stage with the Python reference's.
 * Otherwise it makes tracks of `RAWBOY_MUSIC_SECONDS` (default 5,30,60,120) into the folder, as the app does, printing
 * time and memory; `RAWBOY_MUSIC_DOWNLOAD=1` fetches the model first, `RAWBOY_MUSIC_CANCEL=1` cancels a job half way.
 * `RAWBOY_MUSIC_ENGINE=aceStep` does the same with ACE-Step (its memory is its programs', not in the footprint).
 */
enum MusicProbe {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["RAWBOY_MUSIC_PROBE"] else { return }
        setbuf(stdout, nil)
        let standard = env["RAWBOY_MUSIC_ENGINE"] == "aceStep" ? VideoMusicModel.aceStepFolder : VideoMusicModel.folder
        let models = env["RAWBOY_MUSIC_MODELS"].map { URL(fileURLWithPath: $0) } ?? standard
        Task.detached {
            do {
                if let parity = env["RAWBOY_MUSIC_PARITY"] {
                    try compare(URL(fileURLWithPath: parity), models)
                } else if let clip = env["RAWBOY_MUSIC_CLIP"] {
                    try await inVideo(URL(fileURLWithPath: clip), URL(fileURLWithPath: out), models)
                } else {
                    try await make(URL(fileURLWithPath: out), models, env)
                }
            } catch {
                print("MUSIC failed: \(error.localizedDescription)")
                exit(1)
            }
            exit(0)
        }
        // The video's model works on the main actor, so the main thread keeps serving it until the probe quits.
        RunLoop.main.run()
    }

    /**
     * `RAWBOY_MUSIC_CLIP=<video>`: the sheet's own steps on a model with settings and autosaves of its own: the clip,
     * a take of the clip's length, Add to Video, undo, redo, and an export with the music.
     */
    @MainActor
    private static func inVideo(_ clip: URL, _ out: URL, _ models: URL) async throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let suite = "rawboy-music-probe-\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { store.removePersistentDomain(forName: suite) }
        let video = VideoEditorModel(store: store, recovery: out.appendingPathComponent("Autosave"))
        video.musicMaker = MusicMaker()
        video.musicFolder = models
        video.projectURL = out.appendingPathComponent("probe.rbvideo")
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<2400 {
                if done() { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw VideoMusicFailure(message: "Gave up waiting for \(what). \(video.message ?? "")")
        }
        video.addFiles([clip])
        try await wait("the clip") { !video.project.clips.isEmpty }
        video.showMusic()
        video.music.description = VideoMusicRules.starts[0].text
        print("MUSIC video is \(video.shown.duration) s, offered length \(video.music.seconds) s")
        video.generateMusic()
        try await wait("the take") { video.music.work == nil }
        if let error = video.music.error { throw VideoMusicFailure(message: error) }
        video.addMusicTake()
        try await wait("the track") { !video.project.audio.isEmpty }
        let a = video.project.audio[0]
        print("MUSIC added \(URL(fileURLWithPath: a.path).lastPathComponent) at \(a.start) s, repeats \(a.loop), fade out \(a.fadeOut) s")
        video.undo()
        print("MUSIC after one undo: \(video.project.audio.count) sound tracks, \(video.project.clips.count) clips")
        video.redo()
        print("MUSIC after redo: \(video.project.audio.count) sound tracks")
        var choice = VideoSiteChoice()
        choice.sites = ["youtube"]
        video.exportForSites(choice, to: out)
        video.runQueue()
        try await wait("the export") { !video.exporting }
        let files = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).filter { $0.pathExtension == "mp4" }
        print("MUSIC exported \(files.map(\.lastPathComponent))")
    }

    private static func footprint() -> (now: Double, peak: Double) {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return (Double(info.ri_phys_footprint) / 1e9, Double(info.ri_lifetime_max_phys_footprint) / 1e9)
    }

    private static func make(_ out: URL, _ models: URL, _ env: [String: String]) async throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let ace = env["RAWBOY_MUSIC_ENGINE"] == "aceStep"
        let model = ace ? VideoMusicModel.aceStep : VideoMusicModel.standard
        print("MUSIC models \(models.path), installed \(model.isInstalled(in: models)), missing \(model.missing(in: models)) bytes")
        if env["RAWBOY_MUSIC_DOWNLOAD"] != nil {
            let work = VideoWork()
            let stop = env["RAWBOY_MUSIC_STOP_AT"].flatMap(Double.init)
            let watch = Task.detached {
                var last = 0.0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    if work.progress - last >= 0.1 { last = work.progress; print(String(format: "MUSIC download %.0f %%", last * 100)) }
                    if let stop, work.progress >= stop { work.cancel(); return }
                }
            }
            let from = Date()
            do {
                try await VideoMusicDownload.run(model, to: models, work: work)
                print(String(format: "MUSIC downloaded and checked in %.0f s", -from.timeIntervalSinceNow))
            } catch is CancellationError {
                print("MUSIC download cancelled; installed \(model.isInstalled(in: models)), missing \(model.missing(in: models)) bytes")
                watch.cancel()
                return
            }
            watch.cancel()
        }
        let maker: VideoMusicMaking = ace ? AceStepMaker() : MusicMaker()
        let prompt = VideoMusicRules.prompt(VideoMusicRules.starts[1].text, bpm: 85)
        for seconds in (env["RAWBOY_MUSIC_SECONDS"] ?? "5,30,60,120").split(separator: ",").compactMap({ Double($0) }) {
            let from = Date()
            let work = VideoWork()
            let audio = try await maker.make(VideoMusicRequest(prompt: prompt, seconds: seconds + VideoMusicRules.spare, seed: 42), models: models, work: work)
            let took = -from.timeIntervalSinceNow
            let track = VideoMusicFinish.track(audio, seconds: seconds)
            let url = out.appendingPathComponent("swift-\(Int(seconds))s.wav")
            try VideoMusicFinish.wav(track).write(to: url)
            let raw = audio.left.reduce(0) { max($0, abs($1)) }, kept = track.left.reduce(0) { max($0, abs($1)) }
            let m = footprint()
            print(String(format: "MUSIC %.0f s: %.1f s to make, %.3f s of audio, peak %.3f → %.3f, footprint now %.2f GB, highest %.2f GB, MLX active %d MB cache %d MB",
                         seconds, took, track.seconds, raw, kept, m.now, m.peak, Memory.activeMemory >> 20, Memory.cacheMemory >> 20))
        }
        if env["RAWBOY_MUSIC_CANCEL"] != nil {
            let work = VideoWork()
            let watch = Task.detached {
                while work.progress < 0.5 { try? await Task.sleep(nanoseconds: 20_000_000) }
                work.cancel()
                return Date()
            }
            do {
                _ = try await maker.make(VideoMusicRequest(prompt: prompt, seconds: 122, seed: 1), models: models, work: work)
                print("MUSIC cancel: the job finished instead")
            } catch is CancellationError {
                let asked = await watch.value
                print(String(format: "MUSIC cancelled at %.0f %%, stopped %.2f s later, MLX active %d MB, footprint %.2f GB",
                             work.progress * 100, -asked.timeIntervalSinceNow, Memory.activeMemory >> 20, footprint().now))
            }
        }
    }

    // MARK: Against the reference

    private struct Tokens: Decodable {
        let texts: [String]
        let ids: [[Int]]
        let prompt: String
        let seconds: Double
        let seed: UInt64
    }

    private static func compare(_ folder: URL, _ models: URL) throws {
        let t = try JSONDecoder().decode(Tokens.self, from: Data(contentsOf: folder.appendingPathComponent("tokens.json")))
        let reference = try MusicWeights(try VideoMusicNpz(url: folder.appendingPathComponent("reference.npz")))
        let t5 = try VideoMusicNpz(url: models.appendingPathComponent("t5gemma_f16.npz"))
        let from = Date()
        let tokenizer = try VideoMusicTokenizer(model: try t5.array("TOKENIZER_MODEL").data)
        print(String(format: "MUSIC tokenizer read in %.2f s", -from.timeIntervalSinceNow))
        var same = 0
        for (i, text) in t.texts.enumerated() {
            let ids = tokenizer.encode(text)
            if ids == t.ids[i] { same += 1 } else { print("MUSIC tokens differ for \(text.debugDescription): \(ids.prefix(40)) / \(t.ids[i].prefix(40))") }
        }
        print("MUSIC tokens: \(same) of \(t.texts.count) texts identical")

        func report(_ name: String, _ mine: MLXArray, against: String? = nil) throws {
            let want = try reference(against ?? name).asType(.float32)
            guard mine.shape == want.shape else { print("MUSIC \(name): shape \(mine.shape) / \(want.shape)"); return }
            let diff = abs(mine.asType(.float32) - want)
            let worst = diff.max().item(Float.self), mean = diff.mean().item(Float.self), size = abs(want).max().item(Float.self)
            let error = (diff * diff).sum().item(Float.self), power = (want * want).sum().item(Float.self)
            print("MUSIC \(name): max |diff| \(worst), mean \(mean), largest value \(size), SNR \(error == 0 ? "exact" : String(format: "%.1f dB", 10 * log10(power / error)))")
        }
        let maker = MusicMaker()
        var trace = MusicMaker.Trace()
        let audio = try maker.run(VideoMusicRequest(prompt: t.prompt, seconds: t.seconds, seed: t.seed), models: models, work: VideoWork(), trace: &trace)
        try report("schedule", MusicSampler.schedule())
        try report("noise", MusicSampler.noise(length: MusicSampler.latentLength(seconds: t.seconds), seed: t.seed))
        try report("embeds", trace.embeds!)
        try report("cross", trace.cross!)
        // One forward on the reference's own inputs.
        let dit = try VideoMusicNpz(url: models.appendingPathComponent("dit_sm-music_f16.npz"))
        let model = MusicDiT(weights: try MusicWeights(dit, type: .float16) { !$0.hasPrefix("cond.") })
        let cross = try reference("cross").asType(.float16)
        try report("velocity", try model(try reference("noise").asType(.float16), t: MLXArray([Float(1)]), cross: cross, global: cross[0..., 256, 0...]))
        try report("latents", trace.latents!)
        // The sampler and the transformer from the reference's own conditioning.
        let fed = try MusicSampler.sample(try reference("noise").asType(.float16), seed: t.seed,
                                          model: { try model($0, t: $1, cross: cross, global: cross[0..., 256, 0...]) }) { _ in }
        try report("latents from the reference's conditioning", fed, against: "latents")
        let decoder = try MusicDecoder(weights: try MusicWeights(try VideoMusicNpz(url: models.appendingPathComponent("same_s_decoder_f32.npz")), type: .float32))
        try report("patches", try decoder.decode(try reference("latents")) { _ in })
        try report("audio", stacked([MLXArray(audio.left), MLXArray(audio.right)]))
    }
}
