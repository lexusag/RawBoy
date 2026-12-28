import AVFoundation
import RawBoyEngine
import SwiftUI

/**
 * Generate Music…: a description, a length and a tempo; the take is listened to here and only then added to the video.
 * The model (Stable Audio 3 Small) is downloaded the first time somebody asks for music.
 */
struct VideoMusicSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var listening: AVAudioPlayer?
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
                Button(running ? "Cancel" : "Close") { stop(); if running { model.cancelMusic() } else { model.closeMusic() } }
                    .keyboardShortcut(.cancelAction)
                if unavailable == nil && model.music.take == nil {
                    Button(installed ? "Generate" : "Download and Generate") { stop(); model.generateMusic() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary)
                        .disabled(running || model.music.description.trimmingCharacters(in: .whitespaces).isEmpty)
                } else if unavailable == nil {
                    Button("Another") { stop(); model.generateAnotherMusic() }.disabled(running)
                        .help("Makes it again from other noise")
                    Button("Add to Video") { stop(); model.addMusicTake() }
                        .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary).disabled(running)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: model.music.take?.url) { stop() }
        .onDisappear { stop() }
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
                Text(line.name).font(.caption)
                ProgressView(value: line.progress)
            }
        }
    }

    private func listen(_ take: (url: URL, seconds: Double)) -> some View {
        HStack {
            Button {
                if listening != nil {
                    stop()
                } else {
                    listening = try? AVAudioPlayer(contentsOf: take.url)
                    listening?.play()
                }
            } label: {
                Label(listening == nil ? "Listen" : "Stop", systemImage: listening == nil ? "play.fill" : "stop.fill")
            }
            Text("\(Int(take.seconds.rounded())) s ready").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Link("Powered by Stability AI", destination: Self.stability)
            Text("· Made on this Mac; nothing you type leaves it.").foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func stop() {
        listening?.stop()
        listening = nil
    }
}
