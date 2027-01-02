import Foundation

/** One take: made and not added yet, a file in the temporary folder. */
struct VideoMusicTake: Equatable {
    var engine: VideoMusicEngine
    var url: URL
    var seconds: Double
    /** Its loudness along its length, 0 to 1, for its timeline. */
    var peaks: [Float]
}

/** Generate Music's form, running job and takes, kept on the model so that they outlast the sheet's redraws. */
struct VideoMusicState {
    var description = ""
    var tempo = ""
    var seconds = 30.0
    var seed = UInt64.random(in: 0..<1 << 32)
    var choice = VideoMusicChoice.stableAudio
    /** The job that runs: a model's download, or the music itself. */
    var work: VideoWork?
    /** One, or one from each model. */
    var takes: [VideoMusicTake] = []
    var error: String?
}

extension VideoEditorModel {
    private static let musicChoiceKey = "desktop.video.musicModel"

    /** The models this build has. */
    var musicEngines: [VideoMusicEngine] { VideoMusicEngine.allCases.filter { maker(for: $0) != nil } }

    func maker(for engine: VideoMusicEngine) -> VideoMusicMaking? { engine == .stableAudio ? musicMaker : aceMaker }
    func model(for engine: VideoMusicEngine) -> VideoMusicModel { engine == .stableAudio ? musicModel : aceModel }
    func folder(for engine: VideoMusicEngine) -> URL { engine == .stableAudio ? musicFolder : aceFolder }
    func installed(_ engine: VideoMusicEngine) -> Bool { model(for: engine).isInstalled(in: folder(for: engine)) }

    /** The models the form's choice asks for, of those this build has. */
    var chosenEngines: [VideoMusicEngine] {
        let have = musicEngines, asked = music.choice.engines.filter { have.contains($0) }
        return asked.isEmpty ? have : asked
    }

    var musicInstalled: Bool { chosenEngines.allSatisfy { installed($0) } }

    /** Opens Generate Music, offering the video's own length and the model asked for last. */
    func showMusic() {
        guard musicMaker != nil else { return }
        player.pause()
        if music.work == nil {
            music.seconds = VideoMusicRules.length(forVideo: shown.duration)
            music.error = nil
            music.choice = store.string(forKey: Self.musicChoiceKey).flatMap(VideoMusicChoice.init) ?? music.choice
        }
        showingMusic = true
    }

    /** Fetches what isn't here yet, then makes a take from the form with each model asked for. */
    func generateMusic() {
        guard musicMaker != nil, music.work == nil else { return }
        let engines = chosenEngines
        if let why = engines.compactMap({ maker(for: $0)?.unavailable }).first { music.error = why; return }
        let description = music.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { music.error = "Describe the music first."; return }
        dropMusicTakes()
        music.error = nil
        store.set(music.choice.rawValue, forKey: Self.musicChoiceKey)
        let seconds = min(VideoMusicRules.lengths.upperBound, max(VideoMusicRules.lengths.lowerBound, music.seconds))
        let bpm = VideoMusicRules.tempo(music.tempo)
        let request = VideoMusicRequest(prompt: VideoMusicRules.prompt(description, bpm: bpm),
                                        seconds: seconds + VideoMusicRules.spare, seed: music.seed, bpm: bpm)
        var cancel = VideoWork()
        music.work = cancel
        Task {
            defer { music.work = nil }
            // Everything is downloaded before anything is made: nobody has to come back for a second download.
            for engine in engines where !installed(engine) {
                let model = model(for: engine), folder = folder(for: engine)
                cancel = VideoWork()
                music.work = cancel
                let got: Result<Void, Error>? = await perform("Downloading \(engine.name)", work: cancel) { work in
                    do {
                        try await VideoMusicDownload.run(model, to: folder, work: work)
                        return .success(())
                    } catch where !(error is CancellationError) && !work.isCancelled {
                        return .failure(error)
                    }
                }
                guard let got, !cancel.isCancelled else { return }
                if case .failure(let error) = got { music.error = "The download failed: \(error.localizedDescription)"; return }
            }
            for engine in engines {
                guard let maker = maker(for: engine), !cancel.isCancelled else { return }
                let folder = folder(for: engine)
                let work = VideoWork()
                cancel = work
                music.work = work
                let made: Result<VideoMusicTake, Error>? = await perform("Making music with \(engine.name)", work: work) { work in
                    do {
                        let audio = try await maker.make(request, models: folder, work: work)
                        let track = VideoMusicFinish.track(audio, seconds: seconds)
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-music-\(UUID().uuidString).wav")
                        try VideoMusicFinish.wav(track).write(to: url)
                        try work.check()
                        return .success(VideoMusicTake(engine: engine, url: url, seconds: track.seconds, peaks: VideoMusicFinish.peaks(track)))
                    } catch where !(error is CancellationError) {
                        return .failure(error)
                    }
                }
                switch made {
                case .success(let take) where !work.isCancelled: music.takes.append(take)
                case .success(let take): try? FileManager.default.removeItem(at: take.url)
                // One model failing leaves the other its turn.
                case .failure(let error): music.error = engines.count > 1 ? "\(engine.name): \(error.localizedDescription)" : error.localizedDescription
                case nil: return
                }
            }
        }
    }

    /** The same description with other noise. */
    func generateAnotherMusic() {
        music.seed = UInt64.random(in: 0..<1 << 32)
        generateMusic()
    }

    func cancelMusic() { music.work?.cancel() }

    private func dropMusicTakes() {
        for take in music.takes { try? FileManager.default.removeItem(at: take.url) }
        music.takes = []
    }

    /** Closes the sheet: a running job stops and takes not added are thrown away. */
    func closeMusic() {
        cancelMusic()
        dropMusicTakes()
        showingMusic = false
    }

    /** Keeps [take] (the first, if none is named) beside the voice-overs, under a new name, and adds it as a music track (one step to undo). */
    func addMusicTake(_ take: VideoMusicTake? = nil) {
        guard let take = take ?? music.takes.first else { return }
        let url = VideoMusicFinish.free(in: recordingFolder)
        do {
            try FileManager.default.copyItem(at: take.url, to: url)
        } catch {
            music.error = "Cannot save the music in \(recordingFolder.lastPathComponent): \(error.localizedDescription)"
            return
        }
        let place = VideoMusicRules.placement(track: take.seconds, video: shown.duration)
        addAudio(url, at: place.at, loop: place.loop)
        closeMusic()
    }

    func removeMusicModel(_ engine: VideoMusicEngine = .stableAudio) {
        guard music.work == nil else { return }
        do {
            try model(for: engine).remove(from: folder(for: engine))
            objectWillChange.send()
        } catch {
            music.error = "Cannot remove the model: \(error.localizedDescription)"
        }
    }
}
