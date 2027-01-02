import Foundation

/** Generate Music's form, running job and take, kept on the model so that they outlast the sheet's redraws. */
struct VideoMusicState {
    var description = ""
    var tempo = ""
    var seconds = 30.0
    var seed = UInt64.random(in: 0..<1 << 32)
    /** The job that runs: the model's download, or the music itself. */
    var work: VideoWork?
    /** Made and not added yet: a file in the temporary folder, and its length. */
    var take: (url: URL, seconds: Double)?
    /** The take's loudness along its length, 0 to 1, for its timeline. */
    var peaks: [Float] = []
    var error: String?
}

extension VideoEditorModel {
    var musicInstalled: Bool { musicModel.isInstalled(in: musicFolder) }

    /** Opens Generate Music, offering the video's own length. */
    func showMusic() {
        guard musicMaker != nil else { return }
        player.pause()
        if music.work == nil {
            music.seconds = VideoMusicRules.length(forVideo: shown.duration)
            music.error = nil
        }
        showingMusic = true
    }

    /** Fetches the model if it isn't here yet, then makes a take from the form. */
    func generateMusic() {
        guard let maker = musicMaker, music.work == nil else { return }
        if let why = maker.unavailable { music.error = why; return }
        let description = music.description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { music.error = "Describe the music first."; return }
        dropMusicTake()
        music.error = nil
        let seconds = min(VideoMusicRules.lengths.upperBound, max(VideoMusicRules.lengths.lowerBound, music.seconds))
        let request = VideoMusicRequest(prompt: VideoMusicRules.prompt(description, bpm: VideoMusicRules.tempo(music.tempo)),
                                        seconds: seconds + VideoMusicRules.spare, seed: music.seed)
        let model = musicModel, folder = musicFolder
        let first = VideoWork()
        music.work = first
        Task {
            defer { music.work = nil }
            if !model.isInstalled(in: folder) {
                let got: Result<Void, Error>? = await perform("Downloading the music model", work: first) { work in
                    do {
                        try await VideoMusicDownload.run(model, to: folder, work: work)
                        return .success(())
                    } catch where !(error is CancellationError) && !work.isCancelled {
                        return .failure(error)
                    }
                }
                guard let got, !first.isCancelled else { return }
                if case .failure(let error) = got { music.error = "The download failed: \(error.localizedDescription)"; return }
            }
            let work = VideoWork()
            music.work = work
            let made: Result<(URL, Double, [Float]), Error>? = await perform("Making music", work: work) { work in
                do {
                    let audio = try await maker.make(request, models: folder, work: work)
                    let track = VideoMusicFinish.track(audio, seconds: seconds)
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-music-\(UUID().uuidString).wav")
                    try VideoMusicFinish.wav(track).write(to: url)
                    try work.check()
                    return .success((url, track.seconds, VideoMusicFinish.peaks(track)))
                } catch where !(error is CancellationError) {
                    return .failure(error)
                }
            }
            switch made {
            case .success(let take) where !work.isCancelled:
                music.peaks = take.2
                music.take = (take.0, take.1)
            case .success(let take): try? FileManager.default.removeItem(at: take.0)
            case .failure(let error): music.error = error.localizedDescription
            case nil: break
            }
        }
    }

    /** The same description with other noise. */
    func generateAnotherMusic() {
        music.seed = UInt64.random(in: 0..<1 << 32)
        generateMusic()
    }

    func cancelMusic() { music.work?.cancel() }

    private func dropMusicTake() {
        if let url = music.take?.url { try? FileManager.default.removeItem(at: url) }
        music.take = nil
    }

    /** Closes the sheet: a running job stops and a take not added is thrown away. */
    func closeMusic() {
        cancelMusic()
        dropMusicTake()
        showingMusic = false
    }

    /** Keeps the take beside the voice-overs, under a new name, and adds it as a music track (one step to undo). */
    func addMusicTake() {
        guard let take = music.take else { return }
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

    func removeMusicModel() {
        guard music.work == nil else { return }
        do {
            try musicModel.remove(from: musicFolder)
            objectWillChange.send()
        } catch {
            music.error = "Cannot remove the model: \(error.localizedDescription)"
        }
    }
}
