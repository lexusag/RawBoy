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
                            Text("Drop clips, photos or RAW takes here, or").foregroundStyle(.secondary)
                            HStack {
                                Button("Add Clips…") { model.addClipsPanel() }
                                Button("New Montage…") { model.showingMontage = true }
                            }
                            Text("MOV and MP4 (H.264, HEVC, ProRes), flat Log and HLG clips, RawBoy Video takes (take.rbraw), photos; MKV, WebM, MPG and others through ffmpeg")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                        }
                    }
                    if let busy = model.busy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(busy).font(.caption)
                            Button("Cancel") { model.cancelImport() }.controlSize(.small)
                        }
                        .padding(8)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
                VideoEditBar(model: model)
                VideoTimelineStrip(model: model).frame(height: 128 + CGFloat(model.project.audio.count) * 22)
            }
            Divider()
            ScrollView {
                VideoInspector(model: model).padding(14)
            }
            .frame(width: 300)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .sheet(isPresented: $model.showingExport) { VideoExportSheet(model: model) }
        .sheet(isPresented: $model.showingMontage) { VideoMontageSheet(model: model) }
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
            Button { model.newProject() } label: { Label("New", systemImage: "doc") }
                .help("Start a new empty project (⌘N); asks first if there are unsaved changes")
            Button { model.addClipsPanel() } label: { Label("Add", systemImage: "plus") }
                .help("Add clips, photos, RAW takes or sound files")
            Button { model.addSoundPanel() } label: { Label("Sound", systemImage: "music.note") }
                .help("Add a sound track (music, voice-over) at the playhead")
            Button { model.showingMontage = true } label: { Label("Montage", systemImage: "wand.and.stars") }
                .help("Make a montage cut to the beat of a song from photos and clips")
            Divider().frame(height: 18)
            Button { model.shuttle(-1) } label: { Image(systemName: "backward.fill") }.help("Play backwards, faster each press (J)")
            Button { model.togglePlay() } label: { Image(systemName: "playpause.fill") }
                .help("Play or pause (Space; K stops)")
            Button { model.shuttle(1) } label: { Image(systemName: "forward.fill") }.help("Play forwards, faster each press (L)")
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
            Divider().frame(height: 18)
            Button { model.toggleMarker() } label: { Image(systemName: "bookmark") }.help("Add or remove a marker at the playhead (M)")
            Button { model.markIn() } label: { Image(systemName: "chevron.left.to.line") }.help("Export from here (I)")
            Button { model.markOut() } label: { Image(systemName: "chevron.right.to.line") }.help("Export up to here (O)")
            Button { model.grabFrame() } label: { Image(systemName: "camera") }.help("Save this frame as a picture (G)")
            Spacer()
            Text("\(Self.clock(model.currentTime)) / \(Self.clock(model.project.duration))")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            if let p = model.exportProgress {
                ProgressView(value: p.progress).frame(width: 60).help("Exporting, pass \(p.pass)")
            }
            Button("Export…") { model.showingExport = true }
                .disabled(model.project.clips.isEmpty)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /** m:ss.ff (hundredths). */
    static func clock(_ t: Double) -> String {
        let s = max(0, t)
        let m = Int(s) / 60
        let rest = s - Double(m * 60)
        return String(format: "%d:%05.2f", m, rest)
    }
}

/**
 * The timeline: clips in two lanes (alternating, so a transition shows as the overlap between them), sound tracks
 * under them, markers and the export range on the ruler, the playhead over all.
 */
struct VideoTimelineStrip: View {
    @ObservedObject var model: VideoEditorModel
    @State private var zoom: Double = 1

    private let laneHeight: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            let total = max(model.project.duration, 1)
            let width = max(geo.size.width - 24, 100) * zoom
            let pps = width / total
            let starts = model.project.starts
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        ruler(width: width, pps: pps)
                        ZStack(alignment: .topLeading) {
                            Color.clear.frame(width: width, height: laneHeight * 2 + 4)
                            ForEach(Array(model.project.clips.enumerated()), id: \.element.id) { i, clip in
                                clipBox(clip, index: i, width: clip.duration * pps)
                                    .offset(x: (starts.indices.contains(i) ? starts[i] : 0) * pps,
                                            y: CGFloat(i % 2) * (laneHeight + 4))
                            }
                        }
                        ForEach(model.project.audio) { a in
                            soundRow(a, width: width, pps: pps)
                        }
                    }
                    Rectangle().fill(Color.accentColor).frame(width: 2, height: 110 + CGFloat(model.project.audio.count) * 22)
                        .offset(x: model.currentTime * pps - 1)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                // Empty timeline: deselect (clips and the ruler take their own taps first).
                .onTapGesture { model.selected = nil }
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

    /** Click or drag to move the playhead; the export range is shaded, markers are ticks. */
    private func ruler(width: Double, pps: Double) -> some View {
        let range = model.project.exportRange
        let ranged = model.project.rangeIn != nil || model.project.rangeOut != nil
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(width: width, height: 18)
            if ranged {
                Rectangle().fill(Color.accentColor.opacity(0.3))
                    .frame(width: max(1, (range.end - range.start) * pps), height: 18)
                    .offset(x: range.start * pps)
            }
            ForEach(Array(model.project.markers.enumerated()), id: \.offset) { _, t in
                Rectangle().fill(Color.yellow).frame(width: 2, height: 18).offset(x: t * pps - 1)
            }
            Text(ranged ? "Exports the shaded part (I and O; X clears)" : "Click here to move the playhead")
                .font(.caption2).foregroundStyle(.tertiary).padding(.leading, 6).padding(.top, 2)
        }
        .frame(width: width, height: 18, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek(to: $0.location.x / pps) })
    }

    private func clipBox(_ clip: VideoClip, index: Int, width: Double) -> some View {
        let selected = clip.id == model.selected
        let tint = clip.isPhoto ? Color.blue : Color.white
        return RoundedRectangle(cornerRadius: 4)
            .fill(tint.opacity(selected ? 0.3 : 0.15))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.25),
                                                                    lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3) {
                        if clip.isPhoto { Image(systemName: "photo").font(.caption2) }
                        if clip.transition != nil { Image(systemName: "square.on.square").font(.caption2) }
                        if clip.speed != 1 { Text(String(format: "%.2g×", clip.speed)).font(.caption2) }
                        Text(clip.name).font(.caption).lineLimit(1)
                    }
                    Text(gradeLabel(clip)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(4)
            }
            .frame(width: max(2, width), height: laneHeight)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                model.selected = clip.id
                let starts = model.project.starts
                guard starts.indices.contains(index) else { return }
                let start = starts[index]
                let now = model.currentTime
                if now < start || now >= start + clip.duration { model.seek(to: start) }
            }
            .help(clip.isPhoto ? "\(clip.name): \(VideoEditBar.clock(clip.duration))"
                               : "\(clip.name): \(VideoEditBar.clock(clip.sourceIn))–\(VideoEditBar.clock(clip.sourceOut)) of the file")
    }

    private func soundRow(_ a: VideoAudio, width: Double, pps: Double) -> some View {
        let total = model.project.duration
        let length = a.loop ? max(0, total - a.start) : min(max(0, total - a.start), model.soundLength(a))
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width, height: 18)
            RoundedRectangle(cornerRadius: 4).fill(Color.green.opacity(0.25))
                .frame(width: max(2, length * pps), height: 18)
                .overlay(alignment: .leading) {
                    Label(a.name + (a.duck < 1 ? " · ducks" : ""), systemImage: "music.note")
                        .font(.caption).lineLimit(1).padding(.leading, 6)
                }
                .offset(x: a.start * pps)
        }
        .frame(width: width, height: 18, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { model.selected = nil }
        .help("\(a.name): from \(VideoEditBar.clock(a.start))\(a.loop ? ", looped to the end" : ""). Its settings are in the sequence panel.")
    }

    private func gradeLabel(_ clip: VideoClip) -> String {
        switch clip.grade.kind {
        case .original: return clip.motion != nil ? "Original · Ken Burns" : "Original"
        case .look: return model.looks.first { $0.id == clip.grade.choice }?.name ?? "Look"
        case .film: return model.filmStocks.first { $0.id == clip.grade.choice }?.name ?? "Film stock"
        }
    }
}
