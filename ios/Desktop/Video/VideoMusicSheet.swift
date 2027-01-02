import AVFoundation
import RawBoyEngine
import SwiftUI

/**
 * Generate Music…: a model (or both), a description, a length and a tempo; a take is listened to here and only then added
 * to the video. A model is downloaded the first time somebody asks it for music.
 */
struct VideoMusicSheet: View {
    @ObservedObject var model: VideoEditorModel
    /** The player of the take listened to last, kept so that a pause or a click on the timeline stays where it was. */
    @State private var listening: AVAudioPlayer?
    @State private var playing = false
    /** Where the take is, in seconds. */
    @State private var at = 0.0
    @State private var removing: VideoMusicEngine?

    private static let stability = URL(string: "https://stability.ai")!
    private static let stabilityLicence = URL(string: "https://stability.ai/community-license-agreement")!
    private static let gemmaTerms = URL(string: "https://ai.google.dev/gemma/terms")!
    private static let aceStepLicence = URL(string: "https://huggingface.co/ACE-Step/Ace-Step1.5")!
    private static let qwenLicence = URL(string: "https://huggingface.co/Qwen/Qwen3-Embedding-0.6B")!

    var body: some View {
        let unavailable = model.musicMaker?.unavailable
        let running = model.music.work != nil
        let installed = model.musicInstalled
        let takes = model.music.takes
        let have = model.musicEngines.filter { model.installed($0) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Generate Music").font(.headline)
            if let unavailable {
                Text(unavailable).foregroundStyle(.secondary)
            } else {
                form.disabled(running)
                if !installed { download }
                if running { progress }
                if let error = model.music.error {
                    Text(error).font(.caption).foregroundStyle(RawBoyColors.danger).fixedSize(horizontal: false, vertical: true)
                }
                if !running { ForEach(takes, id: \.url) { listen($0, among: takes.count) } }
            }
            footer
            HStack {
                if !have.isEmpty && !running {
                    if have.count == 1 {
                        Button("Remove Model") { removing = have[0] }.controlSize(.small)
                            .help("Deletes the downloaded \(have[0].name) model (\(VideoMusicDownload.text(model.model(for: have[0]).size)))")
                    } else {
                        Menu("Remove Model") {
                            ForEach(have, id: \.self) { engine in Button("\(engine.name)…") { removing = engine } }
                        }
                        .controlSize(.small).fixedSize()
                    }
                }
                Spacer()
                Button(running ? "Cancel" : "Close") { forget(); if running { model.cancelMusic() } else { model.closeMusic() } }
                    .keyboardShortcut(.cancelAction)
                if unavailable == nil && takes.isEmpty {
                    Button(installed ? "Generate" : "Download and Generate") { forget(); model.generateMusic() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary)
                        .disabled(running || model.music.description.trimmingCharacters(in: .whitespaces).isEmpty)
                } else if unavailable == nil {
                    Button("Another") { forget(); model.generateAnotherMusic() }.disabled(running)
                        .help("Makes it again from other noise")
                    if takes.count == 1 {
                        Button("Add to Video") { forget(); model.addMusicTake() }
                            .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary).disabled(running)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: takes.map(\.url)) { forget() }
        .onDisappear { forget() }
        .task(id: playing) {
            while playing, !Task.isCancelled, let player = listening {
                // At its end the player stops and goes back to the start by itself.
                at = player.currentTime
                if !player.isPlaying { playing = false }
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        .confirmationDialog("Remove the \(removing?.name ?? "") model?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { engine in
            Button("Remove Model", role: .destructive) { model.removeMusicModel(engine) }
        } message: { engine in
            Text("It frees \(VideoMusicDownload.text(model.model(for: engine).size)). Making music again downloads it again. Music already in your videos stays.")
        }
    }

    @ViewBuilder
    private var form: some View {
        if model.musicEngines.count > 1 {
            Picker("Model", selection: $model.music.choice) {
                Text("Stable Audio 3").tag(VideoMusicChoice.stableAudio)
                Text("ACE-Step 1.5").tag(VideoMusicChoice.aceStep)
                Text("Both").tag(VideoMusicChoice.both)
            }
            // No "Model" before it: the segments are as wide as the widest name, and must fit the sheet.
            .pickerStyle(.segmented).labelsHidden()
            .help("Stable Audio 3 is the lighter model. Both makes one take with each, to compare")
        }
        TextField("Describe the music, in English", text: $model.music.description, axis: .vertical)
            .lineLimit(2...4).textFieldStyle(.roundedBorder).accessibilityLabel("Description of the music")
        HStack(spacing: 6) {
            ForEach(VideoMusicRules.starts, id: \.name) { s in
                Button(s.name) { model.music.description = s.text }.controlSize(.small)
            }
        }
        HStack {
            Text("Length")
            Slider(value: $model.music.seconds, in: VideoMusicRules.lengths).accessibilityLabel("Length in seconds")
            Text("\(Int(model.music.seconds.rounded())) s").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        if model.shown.duration > VideoMusicRules.lengths.upperBound {
            Text("The video is longer than the longest track: add it and it repeats to the end.").font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Text("Tempo")
            TextField("any", text: $model.music.tempo).textFieldStyle(.roundedBorder).frame(width: 60).accessibilityLabel("Tempo in beats a minute")
            Text("BPM, if you want one").foregroundStyle(.secondary)
        }
        Text("The music is always instrumental.").font(.caption).foregroundStyle(.secondary)
    }

    private var download: some View {
        let missing = model.chosenEngines.filter { !model.installed($0) }
        let size = missing.reduce(0) { $0 + model.model(for: $1).size }
        return VStack(alignment: .leading, spacing: 4) {
            Text("The first time, RawBoy downloads \(missing.count > 1 ? "both models" : "the \(missing.first?.name ?? "") model"), \(VideoMusicDownload.text(size)), from Hugging Face. Downloading means you accept the terms:")
                .fixedSize(horizontal: false, vertical: true)
            if missing.contains(.stableAudio) {
                HStack(spacing: 14) {
                    Link("Stability AI Community License", destination: Self.stabilityLicence)
                    Link("Gemma Terms of Use", destination: Self.gemmaTerms)
                }
            }
            if missing.contains(.aceStep) {
                HStack(spacing: 14) {
                    Link("ACE-Step (MIT)", destination: Self.aceStepLicence)
                    Link("Qwen (Apache 2.0)", destination: Self.qwenLicence)
                }
            }
        }
        .font(.caption)
    }

    @ViewBuilder
    private var progress: some View {
        if let line = model.works.first(where: { $0.work === model.music.work }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.waiting ? "\(line.name): waiting for other jobs" : line.name).font(.caption)
                ProgressView(value: line.progress)
            }
        }
    }

    private func listen(_ take: VideoMusicTake, among count: Int) -> some View {
        // Only the take listened to has a position and plays.
        let mine = listening?.url == take.url
        return VStack(alignment: .leading, spacing: 6) {
            if count > 1 || model.music.choice == .both { Text(take.engine.name).font(.subheadline) }
            VideoTrackTimeline(peaks: take.peaks, seconds: take.seconds, at: mine ? at : 0) { seek(take.url, to: $0) }
                .frame(height: 48)
            HStack {
                Button {
                    if mine && playing { pause() } else { play(take.url) }
                } label: {
                    Label(mine && playing ? "Pause" : "Listen", systemImage: mine && playing ? "pause.fill" : "play.fill")
                }
                Text("\(VideoTrackTimeline.clock(mine ? at : 0)) / \(VideoTrackTimeline.clock(take.seconds))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if count > 1 {
                    Button("Add to Video") { forget(); model.addMusicTake(take) }
                } else {
                    Text("Click the track to hear it from there").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            // Stability's licence asks for this wherever its model is used.
            if model.chosenEngines.contains(.stableAudio) {
                Link("Powered by Stability AI", destination: Self.stability)
                Text("·").foregroundStyle(.secondary)
            }
            Text("Made on this Mac; nothing you type leaves it.").foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func opened(_ url: URL) -> AVAudioPlayer? {
        if listening?.url != url {
            forget()
            listening = try? AVAudioPlayer(contentsOf: url)
        }
        return listening
    }

    private func play(_ url: URL) {
        playing = opened(url)?.play() ?? false
    }

    private func pause() {
        listening?.pause()
        playing = false
    }

    private func seek(_ url: URL, to seconds: Double) {
        guard let player = opened(url) else { return }
        // The very end would count as finished and jump back to the start.
        player.currentTime = min(max(0, seconds), max(0, player.duration - 0.05))
        at = player.currentTime
        if !playing { play(url) }
    }

    /** Drops the take's player, before the take changes or goes. */
    private func forget() {
        listening?.stop()
        listening = nil
        playing = false
        at = 0
    }
}

/** A track as loudness bars with the part already passed and a playhead; a click or a drag goes there. */
struct VideoTrackTimeline: View {
    let peaks: [Float]
    let seconds: Double
    let at: Double
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width, done = seconds > 0 ? min(1, max(0, at / seconds)) : 0
            Canvas { context, size in
                let step = size.width / CGFloat(max(1, peaks.count))
                for (i, peak) in peaks.enumerated() {
                    let h = max(2, CGFloat(peak) * size.height)
                    let bar = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: max(1, step - 1), height: h)
                    context.fill(Path(bar), with: .color(Double(i) + 0.5 < done * Double(peaks.count) ? RawBoyColors.amber : Color.secondary.opacity(0.55)))
                }
                context.fill(Path(CGRect(x: min(size.width - 2, CGFloat(done) * size.width), y: 0, width: 2, height: size.height)), with: .color(.primary))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard width > 0 else { return }
                seek(Double(min(1, max(0, drag.location.x / width))) * seconds)
            })
        }
        .accessibilityElement()
        .accessibilityLabel("Track timeline")
        .accessibilityValue("\(Int(at.rounded())) of \(Int(seconds.rounded())) seconds")
        .accessibilityAdjustableAction { direction in
            seek(at + (direction == .increment ? 5 : -5))
        }
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
