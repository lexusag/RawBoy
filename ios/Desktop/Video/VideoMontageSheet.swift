import AppKit
import SwiftUI
import UniformTypeIdentifiers

/**
 * New Montage…: photos and clips, an optional song, pace, transitions and frame; the web Montage page's planner lays them
 * out on the song's beats into a new, ordinary project.
 */
struct VideoMontageSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var files: [URL] = []
    @State private var music: URL?
    @State private var pace: MontagePace = .medium
    @State private var style: MontageStyle = .mixed
    @State private var size = VideoFrameSize.presets[0]
    @State private var fps = 30.0
    @State private var clipSound = false
    @State private var seed = UInt32.random(in: 1...UInt32.max)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Montage").font(.headline)
            Text("Cuts land on the song's beats, longer shots on bar lines; photos get slow Ken Burns moves, clips show their middle. The result is an ordinary timeline you can change.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose Photos and Clips…") { chooseFiles() }
                Text(files.isEmpty ? "None yet" : "\(files.count) chosen (in name order)").foregroundStyle(.secondary)
            }
            HStack {
                Button("Choose Song…") { chooseMusic() }
                Text(music?.lastPathComponent ?? "None: a steady 120 BPM").foregroundStyle(.secondary).lineLimit(1)
                if music != nil { Button("Remove") { music = nil }.controlSize(.small) }
            }
            Picker("Pace", selection: $pace) {
                ForEach(MontagePace.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).neutralSegments()
            Picker("Transitions", selection: $style) {
                ForEach(MontageStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Frame", selection: $size) {
                ForEach(VideoFrameSize.presets, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Frame rate", selection: $fps) {
                ForEach(VideoProject.frameRates, id: \.self) { Text("\(VideoRate.label($0)) fps").tag($0) }
            }
            Toggle("Keep the clips' own sound under the song", isOn: $clipSound)
            HStack {
                Text("Moves and transitions are picked at random").font(.caption).foregroundStyle(.secondary)
                Button("Shuffle") { seed = UInt32.random(in: 1...UInt32.max) }.controlSize(.small)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.showingMontage = false }.keyboardShortcut(.cancelAction)
                Button("Make Montage") {
                    model.makeMontage(files: files, music: music, pace: pace, style: style, size: size, fps: fps, seed: seed,
                                      clipSound: clipSound)
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary)
                .disabled(files.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie]
        panel.message = "Choose the photos and clips for the montage"
        guard panel.runModal() == .OK else { return }
        files = panel.urls
    }

    private func chooseMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Choose the song the montage is cut to"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        music = url
    }
}
