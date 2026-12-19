import RawBoyEngine
import SwiftUI

/** The right-hand panel: the selected clip's source format, grade, framing, sound and trims, or the sequence and music. */
struct VideoInspector: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let clip = model.selectedClip {
                clipSections(clip)
            } else {
                sequenceSections
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Clip

    @ViewBuilder
    private func clipSections(_ clip: VideoClip) -> some View {
        Text(clip.name).font(.headline).lineLimit(2)
        section("Source") {
            Picker("Recorded as", selection: clipBinding("source", clip.grade.source) { $0.grade.source = $1 }) {
                ForEach(VideoSourceFormat.allCases, id: \.self) { f in
                    Text(f == .auto ? "Automatic: \(model.resolvedSource(clip).label)" : f.label).tag(f)
                }
            }
            if let size = model.pictureSize(clip) {
                Text("\(Int(size.width)) × \(Int(size.height)), \(VideoEditBar.clock(clip.sourceDuration)) long")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        section("Grade") {
            Picker("Type", selection: clipBinding("kind", clip.grade.kind) { c, k in
                c.grade.kind = k
                // A new type starts on its first choice, so the change shows at once.
                if k == .look, !model.looks.contains(where: { $0.id == c.grade.choice }) { c.grade.choice = model.looks.first?.id }
                if k == .film, !model.filmStocks.contains(where: { $0.id == c.grade.choice }) { c.grade.choice = model.filmStocks.first?.id }
            }) {
                ForEach(VideoLookKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if clip.grade.kind == .look {
                Picker("Look", selection: clipBinding("choice", clip.grade.choice ?? "") { $0.grade.choice = $1 }) {
                    ForEach(model.looks, id: \.id) { Text($0.name).tag($0.id) }
                }
            } else if clip.grade.kind == .film {
                Picker("Stock", selection: clipBinding("choice", clip.grade.choice ?? "") { $0.grade.choice = $1 }) {
                    ForEach(model.filmStocks, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            slider("Strength", clipBinding("strength", clip.grade.strength * 100) { $0.grade.strength = $1 / 100 }, 0...100,
                   reset: 100) { "\(Int($0.rounded()))" }
            slider("Exposure", clipBinding("ev", clip.grade.exposureEv) { $0.grade.exposureEv = $1 }, -3...3, reset: 0) {
                String(format: "%+.1f EV", $0)
            }
            slider("Contrast", clipBinding("contrast", clip.grade.contrast * 100) { $0.grade.contrast = $1 / 100 }, 60...160,
                   reset: 100) { "\(Int($0.rounded()))" }
            slider("Grain", clipBinding("grain", clip.grade.grain * 100) { $0.grade.grain = $1 / 100 }, 0...100, reset: 0) {
                "\(Int($0.rounded()))"
            }
            HStack {
                Button("Reset Grade") {
                    model.editSelected { c in
                        let source = c.grade.source
                        c.grade = VideoGrade()
                        c.grade.source = source
                    }
                }
                Button("Grade All Clips Alike") { model.applyGradeToAll() }
                    .help("Give every clip this grade (each keeps its own source format)")
            }
            .controlSize(.small)
        }
        section("Frame") {
            slider("Zoom", clipBinding("zoom", clip.crop.zoom * 100) { $0.crop.zoom = $1 / 100 }, 100...400, reset: 100) {
                "\(Int($0.rounded()))%"
            }
            slider("Across", clipBinding("cx", clip.crop.centerX * 100) { $0.crop.centerX = $1 / 100 }, 0...100, reset: 50) {
                "\(Int($0.rounded()))"
            }
            slider("Up and down", clipBinding("cy", clip.crop.centerY * 100) { $0.crop.centerY = $1 / 100 }, 0...100, reset: 50) {
                "\(Int($0.rounded()))"
            }
            Text("The clip always fills the \(model.project.width) × \(model.project.height) frame; zoom in and move to reframe.")
                .font(.caption).foregroundStyle(.secondary)
        }
        section("Sound") {
            slider("Clip sound", clipBinding("volume", clip.volume * 100) { $0.volume = $1 / 100 }, 0...150, reset: 100) {
                $0 == 0 ? "Muted" : "\(Int($0.rounded()))%"
            }
        }
        section("Trim") {
            Text("Uses \(VideoEditBar.clock(clip.sourceIn)) to \(VideoEditBar.clock(clip.sourceOut)) of the file")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Start at Playhead") { model.trimStartAtPlayhead() }
                Button("End at Playhead") { model.trimEndAtPlayhead() }
            }
            .controlSize(.small)
            Button("Whole File") { model.editSelected { $0.sourceIn = 0; $0.sourceOut = $0.sourceDuration } }.controlSize(.small)
        }
        Button("Show Sequence Settings") { model.selected = nil }.controlSize(.small)
    }

    // MARK: Sequence

    @ViewBuilder
    private var sequenceSections: some View {
        Text(model.title).font(.headline)
        section("Sequence") {
            Picker("Size", selection: Binding(
                get: { VideoFrameSize.presets.first { $0.width == model.project.width && $0.height == model.project.height } },
                set: { if let s = $0 { model.setFrameSize(s) } })) {
                if !VideoFrameSize.presets.contains(where: { $0.width == model.project.width && $0.height == model.project.height }) {
                    Text("\(model.project.width) × \(model.project.height) (first clip)").tag(VideoFrameSize?.none)
                }
                ForEach(VideoFrameSize.presets, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            Picker("Frame rate", selection: Binding(get: { model.project.fps }, set: { model.setFps($0) })) {
                ForEach(VideoProject.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
            }
            Text("\(model.project.clips.count) clips, \(VideoEditBar.clock(model.project.duration)). SDR Rec.709.")
                .font(.caption).foregroundStyle(.secondary)
        }
        section("Music") {
            if let music = model.project.music {
                Text((music.path as NSString).lastPathComponent).lineLimit(2)
                slider("Volume", Binding(get: { music.volume * 100 }, set: { v in model.edit("music-volume") { $0.music?.volume = v / 100 } }),
                       0...150, reset: 100) { "\(Int($0.rounded()))%" }
                slider("Fade out", Binding(get: { music.fadeOut }, set: { v in model.edit("music-fade") { $0.music?.fadeOut = v } }),
                       0...10, reset: 2) { String(format: "%.1f s", $0) }
                HStack {
                    Button("Replace…") { model.addMusicPanel() }
                    Button("Remove") { model.removeMusic() }
                }
                .controlSize(.small)
            } else {
                Text("Loops under the whole video when shorter, fades out at the end.").font(.caption).foregroundStyle(.secondary)
                Button("Add Music…") { model.addMusicPanel() }.controlSize(.small)
            }
        }
        section("Project") {
            HStack {
                Button("Open…") { model.openPanel() }
                Button("Save") { model.save() }
                Button("New") { model.newProject() }
            }
            .controlSize(.small)
            Text("Saved as .rbvideo next to the clips.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Pieces

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    /** A labelled slider with its value; double-click the label to reset. */
    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, reset: Double,
                        format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).onTapGesture(count: 2) { value.wrappedValue = reset }
                Spacer()
                Text(format(value.wrappedValue)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range).controlSize(.small)
        }
    }

    /** A binding to one value of the selected clip; drags of one control merge into one undo step ([key]). */
    private func clipBinding<T>(_ key: String, _ current: T, _ set: @escaping (inout VideoClip, T) -> Void) -> Binding<T> {
        Binding(get: { current }, set: { v in model.editSelected(key) { set(&$0, v) } })
    }
}
