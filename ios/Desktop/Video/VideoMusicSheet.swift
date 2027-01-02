import AVFoundation
import RawBoyEngine
import SwiftUI

/**
 * Generate Music…: a description, a length and a tempo; the take is listened to here and only then added to the video.
 * The model (Stable Audio 3 Small) is downloaded the first time somebody asks for music.
 */
struct VideoMusicSheet: View {
    @ObservedObject var model: VideoEditorModel
    /** The take's player, kept while the take is, so that a pause or a click on the timeline stays where it was. */
    @State private var listening: AVAudioPlayer?
    @State private var playing = false
    /** Where the take is, in seconds. */
    @State private var at = 0.0
    @State private var removing = false

    private static let stability = URL(string: "https://stability.ai")!
    private static let stabilityLicence = URL(string: "https://stability.ai/community-license-agreement")!
    private static let gemmaTerms = URL(string: "https://ai.google.dev/gemma/terms")!

    var body: some View {
        let unavailable = model.musicMaker?.unavailable
        let running = model.music.work != nil
        let installed = model.musicInstalled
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
                if let take = model.music.take, !running { listen(take) }
            }
            footer
            HStack {
                if installed && !running {
                    Button("Remove Model") { removing = true }.controlSize(.small)
                        .help("Deletes the downloaded music model (\(VideoMusicDownload.text(model.musicModel.size)))")
                }
                Spacer()
                Button(running ? "Cancel" : "Close") { forget(); if running { model.cancelMusic() } else { model.closeMusic() } }
                    .keyboardShortcut(.cancelAction)
                if unavailable == nil && model.music.take == nil {
                    Button(installed ? "Generate" : "Download and Generate") { forget(); model.generateMusic() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary)
                        .disabled(running || model.music.description.trimmingCharacters(in: .whitespaces).isEmpty)
                } else if unavailable == nil {
                    Button("Another") { forget(); model.generateAnotherMusic() }.disabled(running)
                        .help("Makes it again from other noise")
                    Button("Add to Video") { forget(); model.addMusicTake() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary).disabled(running)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: model.music.take?.url) { forget() }
        .onDisappear { forget() }
        .task(id: playing) {
            while playing, !Task.isCancelled, let player = listening {
                // At its end the player stops and goes back to the start by itself.
                at = player.currentTime
                if !player.isPlaying { playing = false }
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        .confirmationDialog("Remove the music model?", isPresented: $removing) {
            Button("Remove Model", role: .destructive) { model.removeMusicModel() }
        } message: {
            Text("It frees \(VideoMusicDownload.text(model.musicModel.size)). Making music again downloads it again. Music already in your videos stays.")
        }
    }

    @ViewBuilder
    private var form: some View {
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
        VStack(alignment: .leading, spacing: 4) {
            Text("The first time, RawBoy downloads the music model, \(VideoMusicDownload.text(model.musicModel.size)), from Hugging Face. Downloading it means you accept its terms:")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Link("Stability AI Community License", destination: Self.stabilityLicence)
                Link("Gemma Terms of Use", destination: Self.gemmaTerms)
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

    private func listen(_ take: (url: URL, seconds: Double)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoTrackTimeline(peaks: model.music.peaks, seconds: take.seconds, at: at) { seek(take.url, to: $0) }
                .frame(height: 48)
            HStack {
                Button {
                    if playing { pause() } else { play(take.url) }
                } label: {
                    Label(playing ? "Pause" : "Listen", systemImage: playing ? "pause.fill" : "play.fill")
                }
                Text("\(VideoTrackTimeline.clock(at)) / \(VideoTrackTimeline.clock(take.seconds))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Text("Click the track to hear it from there").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Link("Powered by Stability AI", destination: Self.stability)
            Text("· Made on this Mac; nothing you type leaves it.").foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func opened(_ url: URL) -> AVAudioPlayer? {
        if listening == nil { listening = try? AVAudioPlayer(contentsOf: url) }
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
