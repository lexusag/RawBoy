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
        HStack(alignment: .firstTextBaseline) {
            Text(clip.name).font(.headline).lineLimit(2)
            Spacer(minLength: 8)
            Button("Done") { model.selected = nil }
                .controlSize(.small)
                .help("Deselect the clip and show the sequence settings (Esc, or click an empty part of the timeline)")
        }
        if clip.isPhoto {
            section("Photo") {
                slider("Shown for", clipBinding("photo-length", clip.sourceOut - clip.sourceIn) { c, v in c.sourceOut = c.sourceIn + v },
                       0.5...15, reset: 3) { String(format: "%.1f s", $0) }
                Toggle("Ken Burns move", isOn: Binding(get: { clip.motion != nil }, set: { _ in model.toggleKenBurns() }))
                if clip.motion != nil {
                    Button("Another Move") { model.toggleKenBurns(); model.toggleKenBurns() }.controlSize(.small)
                    Text("The frame drifts across the photo; Frame below applies without a move.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let size = model.pictureSize(clip) {
                    Text("\(Int(size.width)) × \(Int(size.height)) photo").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        section("Transition in") {
            Picker("Into this clip", selection: Binding(get: { clip.transition?.kind ?? .cut }, set: { model.setTransition($0) })) {
                ForEach(VideoTransitionKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(model.selectedIndex == 0)
            if let t = clip.transition {
                slider("Length", clipBinding("transition", t.duration) { c, v in c.transition?.duration = v }, 0.1...3, reset: 0.5) {
                    String(format: "%.1f s", $0)
                }
            }
            if model.selectedIndex == 0 {
                Text("The first clip has nothing to come in over; use the sequence's fade from black.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !clip.isPhoto {
        section("Source") {
            Picker("Recorded as", selection: clipBinding("source", clip.grade.source) { $0.grade.source = $1 }) {
                ForEach(VideoSourceFormat.allCases, id: \.self) { f in
                    Text(f == .auto ? "Automatic: \(model.resolvedSource(clip).label)" : f.label).tag(f)
                }
            }
            if let size = model.pictureSize(clip) {
                let fps = model.sourceFps(clip)
                Text("\(Int(size.width)) × \(Int(size.height)), \(fps > 0 ? "\(Int(fps.rounded())) fps, " : "")\(VideoEditBar.clock(clip.sourceDuration)) long")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
                Button("Copy Grade") { model.copyGrade() }.help("⌘C")
                Button("Paste Grade") { model.pasteGrade() }.disabled(model.copiedGrade == nil).help("⌘V")
            }
            .controlSize(.small)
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
            HStack {
                Button { model.rotateSelected(-1) } label: { Image(systemName: "rotate.left") }.help("Turn left")
                Button { model.rotateSelected(1) } label: { Image(systemName: "rotate.right") }.help("Turn right")
                Button { model.flipSelected() } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    .help("Mirror left to right")
                if clip.turns != 0 || clip.flip {
                    Text("\(clip.turns * 90)°\(clip.flip ? ", mirrored" : "")").font(.caption).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            Text("The clip always fills the \(model.project.width) × \(model.project.height) frame; zoom in and move to reframe.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !clip.isPhoto {
        section("Speed") {
            slider("Speed", clipBinding("speed", clip.speed * 100) { $0.speed = $1 / 100 }, 25...400, reset: 100) {
                "\(Int($0.rounded()))%"
            }
            let fps = model.sourceFps(clip)
            if fps > Double(model.project.fps) * 1.2 {
                Button("Conform to Slow Motion (\(Int(fps.rounded()))→\(model.project.fps) fps)") { model.conformSelected() }
                    .controlSize(.small)
                    .help("Show every recorded frame at the sequence's rate: \(Int((Double(model.project.fps) / fps * 100).rounded()))% speed, sound muted")
            }
        }
        section("Sound") {
            slider("Clip sound", clipBinding("volume", clip.volume * 100) { $0.volume = $1 / 100 }, 0...150, reset: 100) {
                $0 == 0 ? "Muted" : "\(Int($0.rounded()))%"
            }
            slider("Fade in", clipBinding("fade-in", clip.fadeIn) { $0.fadeIn = $1 }, 0...5, reset: 0) { String(format: "%.1f s", $0) }
            slider("Fade out", clipBinding("fade-out", clip.fadeOut) { $0.fadeOut = $1 }, 0...5, reset: 0) { String(format: "%.1f s", $0) }
            Text("Transitions crossfade the sound too.").font(.caption).foregroundStyle(.secondary)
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
        }
        Button("Done: Show Sequence Settings") { model.selected = nil }.controlSize(.small)
    }

    // MARK: Sequence

    @ViewBuilder
    private var sequenceSections: some View {
        Text(model.title).font(.headline)
        section("Sequence") {
            Picker("Size", selection: Binding<VideoFrameSize?>(
                get: {
                    model.project.automaticSize ? nil : VideoFrameSize.presets.first {
                        $0.width == model.project.width && $0.height == model.project.height
                    }
                },
                set: { if let s = $0 { model.setFrameSize(s) } else { model.setAutomaticSize() } })) {
                Text("Automatic, first clip (\(model.project.width) × \(model.project.height))").tag(VideoFrameSize?.none)
                ForEach(VideoFrameSize.presets, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            Picker("Frame rate", selection: Binding(get: { model.project.fps }, set: { model.setFps($0) })) {
                ForEach(VideoProject.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
            }
            Text("\(model.project.clips.count) clips, \(VideoEditBar.clock(model.project.duration)). SDR Rec.709.")
                .font(.caption).foregroundStyle(.secondary)
        }
        section("Picture") {
            slider("Fade from black", Binding(get: { model.project.fadeIn }, set: { v in model.edit("fade-in") { $0.fadeIn = v } }),
                   0...5, reset: 0) { String(format: "%.1f s", $0) }
            slider("Fade to black", Binding(get: { model.project.fadeOut }, set: { v in model.edit("fade-out") { $0.fadeOut = v } }),
                   0...5, reset: 0) { String(format: "%.1f s", $0) }
            if model.project.rangeIn != nil || model.project.rangeOut != nil {
                let r = model.project.exportRange
                HStack {
                    Text("Exports \(VideoEditBar.clock(r.start))–\(VideoEditBar.clock(r.end))").font(.caption)
                    Button("Whole Timeline") { model.clearRange() }.controlSize(.small)
                }
            }
        }
        section("Sound tracks") {
            ForEach(model.project.audio) { a in
                soundTrack(a)
                Divider()
            }
            Button("Add Sound…") { model.addSoundPanel() }.controlSize(.small)
            Text("Music, voice-over or ambience: MP3, AAC, WAV, AIFF, FLAC. A track starts at the playhead; the first loops under the whole video.")
                .font(.caption).foregroundStyle(.secondary)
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

    private func soundTrack(_ a: VideoAudio) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "music.note")
                Text(a.name).lineLimit(1)
                Spacer()
                Button { model.removeAudio(a.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                    .help("Remove this sound track")
            }
            HStack {
                Text("Starts at \(VideoEditBar.clock(a.start))").font(.caption)
                Button("Move to Playhead") {
                    let t = model.currentTime
                    model.editAudio(a.id) { $0.start = t }
                }
                .controlSize(.small)
            }
            Toggle("Loop to the end", isOn: Binding(get: { a.loop }, set: { v in model.editAudio(a.id) { $0.loop = v } }))
            slider("Volume", Binding(get: { a.volume * 100 }, set: { v in model.editAudio(a.id, "volume") { $0.volume = v / 100 } }),
                   0...150, reset: 100) { "\(Int($0.rounded()))%" }
            slider("Fade in", Binding(get: { a.fadeIn }, set: { v in model.editAudio(a.id, "fade-in") { $0.fadeIn = v } }),
                   0...10, reset: 0) { String(format: "%.1f s", $0) }
            slider("Fade out", Binding(get: { a.fadeOut }, set: { v in model.editAudio(a.id, "fade-out") { $0.fadeOut = v } }),
                   0...10, reset: 2) { String(format: "%.1f s", $0) }
            slider("Under clip sound", Binding(get: { a.duck * 100 }, set: { v in model.editAudio(a.id, "duck") { $0.duck = v / 100 } }),
                   0...100, reset: 100) { $0 >= 100 ? "No ducking" : "\(Int($0.rounded()))%" }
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
