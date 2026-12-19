import AVKit
import RawBoyEngine
import SwiftUI

/**
 * Video mode's window content: the preview (AVPlayerView over the graded composition), the edit bar, the timeline strip
 * and, on the right, the inspector for the selected clip or the sequence.
 */
struct VideoEditorView: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    VideoPlayerSurface(player: model.player)
                    if model.project.clips.isEmpty {
                        VStack(spacing: 10) {
                            Text("Drop video clips here, or").foregroundStyle(.secondary)
                            Button("Add Clips…") { model.addClipsPanel() }
                            Text("MOV and MP4 (H.264, HEVC, ProRes), flat Log and HLG clips from RawBoy Camera and RawBoy Video")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if model.loading { ProgressView().controlSize(.small).padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
                }
                VideoEditBar(model: model)
                VideoTimelineStrip(model: model).frame(height: 132)
            }
            Divider()
            ScrollView {
                VideoInspector(model: model).padding(14)
            }
            .frame(width: 300)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .sheet(isPresented: $model.showingExport) { VideoExportSheet(model: model) }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        }
    }
}

/** AVKit's player view: play, pause and scrub with the system controls. */
struct VideoPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/** The row under the preview: adding media, cutting at the playhead, the selected clip's order, export. */
struct VideoEditBar: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        HStack(spacing: 8) {
            Button { model.addClipsPanel() } label: { Label("Add Clips", systemImage: "plus") }
            Button { model.addMusicPanel() } label: { Label("Music", systemImage: "music.note") }
            Divider().frame(height: 18)
            Button { model.togglePlay() } label: { Image(systemName: "playpause.fill") }
                .help("Play or pause (Space)")
            Button { model.splitAtPlayhead() } label: { Label("Split", systemImage: "scissors") }
                .help("Cut the clip under the playhead in two (S)")
            Button { model.trimStartAtPlayhead() } label: { Image(systemName: "arrow.right.to.line") }
                .help("Start the clip under the playhead here (Q)")
            Button { model.trimEndAtPlayhead() } label: { Image(systemName: "arrow.left.to.line") }
                .help("End the clip under the playhead here (W)")
            Divider().frame(height: 18)
            Button { model.moveSelected(-1) } label: { Image(systemName: "chevron.left") }
                .help("Move the selected clip earlier").disabled(model.selectedIndex == nil)
            Button { model.moveSelected(1) } label: { Image(systemName: "chevron.right") }
                .help("Move the selected clip later").disabled(model.selectedIndex == nil)
            Button { model.deleteSelected() } label: { Image(systemName: "trash") }
                .help("Remove the selected clip from the timeline (⌫)").disabled(model.selectedIndex == nil)
            Spacer()
            Text("\(Self.clock(model.currentTime)) / \(Self.clock(model.project.duration))")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            Button("Export…") { model.showingExport = true }
                .disabled(model.project.clips.isEmpty || model.exporting)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .disabled(model.exporting)
    }

    /** m:ss.ff (hundredths). */
    static func clock(_ t: Double) -> String {
        let s = max(0, t)
        let m = Int(s) / 60
        let rest = s - Double(m * 60)
        return String(format: "%d:%05.2f", m, rest)
    }
}

/** The timeline: one box per clip, as wide as it is long; the music under them; the playhead over all. */
struct VideoTimelineStrip: View {
    @ObservedObject var model: VideoEditorModel
    @State private var zoom: Double = 1

    var body: some View {
        GeometryReader { geo in
            let total = max(model.project.duration, 1)
            let width = max(geo.size.width - 24, 100) * zoom
            let pps = width / total
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        // Ruler: click or drag to move the playhead.
                        Rectangle().fill(Color.white.opacity(0.06)).frame(width: width, height: 18)
                            .overlay(alignment: .leading) {
                                Text("Click here to move the playhead").font(.caption2).foregroundStyle(.tertiary).padding(.leading, 6)
                            }
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek(to: $0.location.x / pps) })
                        HStack(spacing: 0) {
                            ForEach(model.project.clips) { clip in
                                clipBox(clip, width: clip.duration * pps)
                            }
                        }
                        .frame(height: 56)
                        if let music = model.project.music {
                            RoundedRectangle(cornerRadius: 4).fill(Color.green.opacity(0.25))
                                .frame(width: width, height: 20)
                                .overlay(alignment: .leading) {
                                    Label((music.path as NSString).lastPathComponent, systemImage: "music.note")
                                        .font(.caption).lineLimit(1).padding(.leading, 6)
                                }
                                .onTapGesture { model.selected = nil }
                        }
                    }
                    Rectangle().fill(Color.accentColor).frame(width: 2, height: 110)
                        .offset(x: model.currentTime * pps - 1)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 4) {
                Image(systemName: "minus.magnifyingglass").font(.caption)
                Slider(value: $zoom, in: 1...20).frame(width: 110).controlSize(.mini)
                Image(systemName: "plus.magnifyingglass").font(.caption)
            }
            .padding(6)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func clipBox(_ clip: VideoClip, width: Double) -> some View {
        let selected = clip.id == model.selected
        return RoundedRectangle(cornerRadius: 4)
            .fill(Color.white.opacity(selected ? 0.22 : 0.12))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.25),
                                                                    lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.name).font(.caption).lineLimit(1)
                    Text(gradeLabel(clip)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(5)
            }
            .frame(width: max(2, width), height: 56)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                model.selected = clip.id
                if let i = model.project.clips.firstIndex(where: { $0.id == clip.id }) {
                    let start = model.project.starts[i]
                    let now = model.currentTime
                    if now < start || now >= start + clip.duration { model.seek(to: start) }
                }
            }
            .help("\(clip.name): \(VideoEditBar.clock(clip.sourceIn))–\(VideoEditBar.clock(clip.sourceOut)) of the file")
    }

    private func gradeLabel(_ clip: VideoClip) -> String {
        switch clip.grade.kind {
        case .original: return "Original"
        case .look: return model.looks.first { $0.id == clip.grade.choice }?.name ?? "Look"
        case .film: return model.filmStocks.first { $0.id == clip.grade.choice }?.name ?? "Film stock"
        }
    }
}
