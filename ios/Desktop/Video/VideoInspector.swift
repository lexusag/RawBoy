import RawBoyEngine
import SwiftUI

/** The right-hand panel: the settings of the selected clip, title, picture above or sound, else of the whole video. */
struct VideoInspector: View {
    @ObservedObject var model: VideoEditorModel
    @State private var browsing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let tap = model.aids.tap { VideoScopes(tap: tap).padding(.bottom, 6) }
            if let clip = model.selectedClip {
                clipSections(clip)
            } else if let t = model.selectedTitle {
                VideoTitlePanel(model: model, title: t)
            } else if let o = model.selectedOverlay {
                VideoOverlayPanel(model: model, overlay: o)
            } else if let a = model.selectedSound {
                VideoSoundPanel(model: model, sound: a)
            } else {
                sequenceSections
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Clip

    @ViewBuilder
    private func clipSections(_ clip: VideoClip) -> some View {
        VideoPanelTitle(model: model, text: clip.name)
        if clip.hidden {
            HStack {
                Text(model.version == nil ? "Left out of the video." : "Left out of \(model.version?.name ?? "").").font(.callout)
                Button("Show Again") { model.toggleHidden() }.controlSize(.small)
            }
        }
        if clip.isPhoto { photo(clip) }
        look(clip)
        colour(clip)
        framing(clip)
        covers(clip)
        if clip.hold != nil {
            VideoSection("Held frame") {
                VideoSlider("Held for", bind("hold", clip.hold ?? 2) { $0.hold = $1 }, 0.2...15, reset: 2, format: VideoSlider.seconds)
            }
        } else if !clip.isPhoto {
            speed(clip)
            sound(clip)
        }
        transition(clip)
        if !clip.isPhoto, clip.hold == nil { file(clip) }
    }

    private func photo(_ clip: VideoClip) -> some View {
        VideoSection("Photo") {
            VideoSlider("Shown for", bind("photo-length", clip.sourceOut - clip.sourceIn) { $0.sourceOut = $0.sourceIn + $1 }, 0.5...15, reset: 3,
                        format: VideoSlider.seconds)
            HStack {
                Toggle("Slow move across it", isOn: Binding(get: { clip.motion != nil }, set: { _ in model.toggleKenBurns() }))
                if clip.motion != nil { Button("Another") { model.toggleKenBurns(); model.toggleKenBurns() }.controlSize(.small) }
            }
        }
    }

    private func look(_ clip: VideoClip) -> some View {
        VideoSection("Look", edited: clip.grade.kind != .original) {
            Picker("Type", selection: bind("kind", clip.grade.kind) { c, k in
                c.grade.kind = k
                // A new type starts on its first choice, so the change shows at once.
                if k == .look, !model.looks.contains(where: { $0.id == c.grade.choice }) { c.grade.choice = model.looks.first?.id }
                if k == .film, !model.filmStocks.contains(where: { $0.id == c.grade.choice }) { c.grade.choice = model.filmStocks.first?.id }
            }) {
                ForEach(VideoLookKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().neutralSegments()
            if clip.grade.kind == .look {
                Picker("Look", selection: bind("choice", clip.grade.choice ?? "") { $0.grade.choice = $1 }) {
                    ForEach(model.looks, id: \.id) { Text($0.name).tag($0.id) }
                }
            } else if clip.grade.kind == .film {
                Picker("Stock", selection: bind("choice", clip.grade.choice ?? "") { $0.grade.choice = $1 }) {
                    ForEach(model.filmStocks, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            Button("Choose on This Picture…") { browsing = true }.controlSize(.small)
                .popover(isPresented: $browsing, arrowEdge: .leading) {
                    if let c = model.selectedClip { VideoLookBrowser(model: model, clip: c) }
                }
            if clip.grade.kind == .look || clip.grade.kind == .film {
                VideoSlider("Strength", bind("strength", clip.grade.strength * 100) { $0.grade.strength = $1 / 100 }, 0...100, reset: 100, format: VideoSlider.number)
            }
            HStack {
                Button("Copy") { model.copyGrade() }.help("Copy this clip's look and settings (⌘C)")
                Button("Paste") { model.pasteGrade() }.disabled(model.copiedClip == nil).help("Paste the look (⌘V); ⌥⌘V asks which settings")
                Button("Onto All Clips") { model.applyGradeToAll() }.help("Give every clip this look and colour (each keeps its own source format)")
            }
            .controlSize(.small)
        }
    }

    private func colour(_ clip: VideoClip) -> some View {
        let g = clip.grade
        var plain = VideoGrade()
        plain.source = g.source
        plain.kind = g.kind
        plain.choice = g.choice
        plain.strength = g.strength
        let others = model.shown.clips.enumerated().filter { $0.element.id != clip.id && !$0.element.hidden }
        return VideoSection("Light and colour", edited: g != plain, onReset: { model.editSelected { $0.grade = plain } }) {
            VideoSlider("Exposure", bind("ev", g.exposureEv) { $0.grade.exposureEv = $1 }, -3...3, reset: 0) { String(format: "%+.1f EV", $0) }
            VideoSlider("Contrast", bind("contrast", g.contrast * 100) { $0.grade.contrast = $1 / 100 }, 60...160, reset: 100, format: VideoSlider.number)
            VideoSlider("Highlights", bind("highlights", g.highlights * 100) { $0.grade.highlights = $1 / 100 }, -100...100, reset: 0, format: VideoSlider.signed)
            VideoSlider("Shadows", bind("shadows", g.shadows * 100) { $0.grade.shadows = $1 / 100 }, -100...100, reset: 0, format: VideoSlider.signed)
            VideoSlider("Warmth", bind("temperature", g.temperature * 100) { $0.grade.temperature = $1 / 100 }, -100...100, reset: 0, format: VideoSlider.signed)
            VideoSlider("Tint", bind("tint", g.tint * 100) { $0.grade.tint = $1 / 100 }, -100...100, reset: 0, format: VideoSlider.signed)
            VideoSlider("Saturation", bind("saturation", g.saturation * 100) { $0.grade.saturation = $1 / 100 }, 0...200, reset: 100, format: VideoSlider.number)
            VideoSlider("Grain", bind("grain", g.grain * 100) { $0.grade.grain = $1 / 100 }, 0...100, reset: 0, format: VideoSlider.number)
            if !others.isEmpty {
                Menu("Match to…") {
                    ForEach(others, id: \.element.id) { i, c in Button("\(i + 1). \(c.name)") { model.matchColour(to: c.id) } }
                }
                .controlSize(.small).fixedSize()
                .help("Sets this clip's exposure, warmth and tint so that its middle tones match the other clip's")
            }
        }
    }

    private func framing(_ clip: VideoClip) -> some View {
        VideoSection("Frame", edited: clip.crop != .full || clip.fill != .crop || clip.stabilise || clip.followOn, onReset: {
            model.edit { p in
                p.setFraming(clip.id, in: model.versionID) { $0 = VideoFraming() }
                if let i = p.clips.firstIndex(where: { $0.id == clip.id }) { p.clips[i].stabilise = false }
            }
        }) {
            Picker("Shape", selection: frame("fill", clip.fill) { $0.fill = $1 }) {
                ForEach(VideoFill.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            if clip.fill == .colour {
                VideoColourWell("Colour behind", Binding(get: { model.project.background }, set: { v in model.edit("background") { $0.background = v } }))
            }
            VideoSlider("Zoom", frame("zoom", clip.crop.zoom * 100) { $0.crop.zoom = $1 / 100 }, 100...400, reset: 100, format: VideoSlider.percent)
            if !clip.isPhoto, clip.hold == nil {
                if clip.follow != nil {
                    Toggle("Follow the subject", isOn: frame("follow", clip.followOn) { $0.followOn = $1 })
                    if clip.followOn { VideoHint("Where it goes wrong, stop there and drag the picture: the path is corrected around that moment.") }
                }
                HStack {
                    Button(clip.follow == nil ? "Follow the Subject" : "Follow Again") { model.followSubject(clip.id) }
                        .help("Keeps the largest person, or what draws the eye, in the frame")
                    Button("Choose…") { model.startPicking(.follow) }.help("Click whom to follow, or draw a box around anything")
                }
                .controlSize(.small)
                Toggle("Steady the picture", isOn: Binding(get: { clip.stabilise }, set: { model.setStabilise($0) }))
                    .help("Takes the shake out of hand-held clips; the frame zooms in by a tenth. Turning of the camera isn't corrected")
            }
            HStack {
                Button { model.rotateSelected(-1) } label: { Image(systemName: "rotate.left") }.help("Turn left").accessibilityLabel("Turn left")
                Button { model.rotateSelected(1) } label: { Image(systemName: "rotate.right") }.help("Turn right").accessibilityLabel("Turn right")
                Button { model.flipSelected() } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    .help("Mirror left to right").accessibilityLabel("Mirror")
                if clip.turns != 0 || clip.flip { Text("\(clip.turns * 90)°\(clip.flip ? ", mirrored" : "")").font(.caption).foregroundStyle(.secondary) }
            }
            .controlSize(.small)
            VideoHint("Drag the picture to move it, pinch to zoom." + (model.version == nil ? "" : " This framing is the version's own."))
        }
    }

    private func covers(_ clip: VideoClip) -> some View {
        let doubts = model.shown.coverDoubts.filter { $0.clip == clip.id }
        return VideoSection("Covers", edited: !clip.covers.isEmpty) {
            ForEach(clip.covers) { c in
                HStack {
                    Picker("", selection: Binding(get: { c.kind }, set: { v in model.editCover(clip.id, c.id) { $0.kind = v } })) {
                        ForEach(VideoCoverKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    Button { model.editCover(clip.id, c.id) { $0.seed = Int.random(in: 1...9999) } } label: { Image(systemName: "dice") }
                        .help("Another one").accessibilityLabel("Another one").disabled(c.kind == .blur)
                    Button { model.edit { p in
                        if let i = p.clips.firstIndex(where: { $0.id == clip.id }) { p.clips[i].covers.removeAll { $0.id == c.id } }
                    } } label: { Image(systemName: "xmark.circle") }
                        .help("Remove this cover").accessibilityLabel("Remove this cover")
                }
                .buttonStyle(.borderless)
                VideoSlider("Size", Binding(get: { c.size * 100 }, set: { v in model.editCover(clip.id, c.id, "size") { $0.size = v / 100 } }), 50...400,
                            reset: 140, format: VideoSlider.percent)
            }
            Menu("Cover Something…") {
                ForEach(VideoCoverKind.allCases, id: \.self) { k in Button(k.label) { model.startPicking(.cover(k)) } }
            }
            .controlSize(.small).fixedSize()
            if clip.covers.isEmpty {
                VideoHint("Hides a face, a sign or anything else under a blur, a light leak or a flare that follows it.")
            } else {
                Toggle(model.version.map { "Covers in “\($0.name)”" } ?? "Covers in the main version", isOn: Binding(get: { model.shown.coversShown }, set: { on in
                    if let v = model.versionID { model.editVersion(v) { $0.coversShown = on } } else { model.edit { $0.coversShown = on } }
                }))
                if doubts.isEmpty {
                    VideoHint("The tracker was sure all along. Still, watch the clip through before you publish it.")
                } else {
                    VideoHint("The tracker wasn't sure here. Look, and drag the cover where it is off:")
                    ForEach(doubts) { d in
                        Button("\(VideoEditBar.clock(d.start)) to \(VideoEditBar.clock(d.end))") { model.pause(); model.seek(to: (d.start + d.end) / 2) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
    }

    private func speed(_ clip: VideoClip) -> some View {
        let fps = model.sourceFps(clip), times = model.smoothTimes
        return VideoSection("Speed", edited: clip.speed != 1 || clip.ramp != nil, onReset: { model.editSelected { $0.speed = 1; $0.ramp = nil; $0.smooth?.on = false } }) {
            VideoSlider("Speed", bind("speed", clip.speed * 100) { $0.speed = $1 / 100 }, 10...400, reset: 100, format: VideoSlider.percent)
            Picker("Change along the clip", selection: Binding(get: { clip.ramp?.shape }, set: { s in
                model.editSelected { VideoEditorModel.setRamp(&$0, s, s == .fastMiddle ? 3 : 0.3) }
            })) {
                Text("None").tag(VideoRampShape?.none)
                ForEach(VideoRampShape.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            if let r = clip.ramp {
                VideoSlider("Down or up to", bind("ramp", r.factor * 100) { $0.ramp?.factor = $1 / 100 }, 10...500, reset: r.shape == .fastMiddle ? 300 : 30,
                            format: VideoSlider.percent)
            }
            if times > 1 {
                Toggle("Smooth slow motion", isOn: Binding(get: { clip.smooth?.on == true }, set: { model.setSmooth($0) }))
                    .disabled(!VideoSlowMotion.isAvailable)
                VideoHint(VideoSlowMotion.isAvailable
                    ? "Frames are missing at this speed. The Mac draws the ones in between into a copy of the clip; fast or crossing movement can smear."
                    : "Frames are missing at this speed, so it will step. Drawing them in needs macOS 15.4 on Apple silicon.")
            }
            if fps > model.project.fps * 1.2 {
                Button("Every Recorded Frame (\(VideoRate.label(fps)) as \(VideoRate.label(model.project.fps)))") { model.conformSelected() }.controlSize(.small)
                    .help("Slow motion with nothing made up: \(Int((model.project.fps / fps * 100).rounded()))% speed, sound muted")
            }
        }
    }

    private func sound(_ clip: VideoClip) -> some View {
        VideoSection("Sound", edited: clip.volume != 1 || clip.fadeIn > 0 || clip.fadeOut > 0 || clip.voice != nil) {
            VideoSlider("Clip sound", bind("volume", clip.volume * 100) { $0.volume = $1 / 100 }, 0...150, reset: 100) {
                $0 < 0.5 ? "Muted" : VideoSlider.percent($0)
            }
            VideoSlider("Fade in", bind("fade-in", clip.fadeIn) { $0.fadeIn = $1 }, 0...5, reset: 0, format: VideoSlider.seconds)
            VideoSlider("Fade out", bind("fade-out", clip.fadeOut) { $0.fadeOut = $1 }, 0...5, reset: 0, format: VideoSlider.seconds)
            Toggle("Clean up the voice", isOn: Binding(get: { clip.voice != nil }, set: { model.setVoice($0) }))
                .help("Takes wind, hum and room noise away from speech, on this Mac")
            if let v = clip.voice {
                VideoSlider("How much", bind("voice", v.amount * 100) { $0.voice?.amount = $1 / 100 }, 0...100, reset: 70, format: VideoSlider.percent)
            }
        }
    }

    private func transition(_ clip: VideoClip) -> some View {
        let first = model.selectedIndex.map { model.shown.shownBefore($0) == nil } ?? true
        return VideoSection("Transition in", edited: clip.transition != nil) {
            Picker("Into this clip", selection: Binding(get: { clip.transition?.kind ?? .cut }, set: { model.setTransition($0) })) {
                ForEach(VideoTransitionKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(first)
            if let t = clip.transition {
                VideoSlider("Length", bind("transition", t.duration) { $0.transition?.duration = $1 }, 0.1...3, reset: 0.5, format: VideoSlider.seconds)
            }
            if first { VideoHint("The first clip has nothing to come in over; use the video's fade from black.") }
        }
    }

    private func file(_ clip: VideoClip) -> some View {
        VideoSection("File") {
            Picker("Recorded as", selection: bind("source", clip.grade.source) { $0.grade.source = $1 }) {
                ForEach(VideoSourceFormat.allCases, id: \.self) { f in
                    Text(f == .auto ? "Automatic: " + String(model.resolvedSource(clip).label.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces) : f.label).tag(f)
                }
            }
            if let size = model.pictureSize(clip) {
                let fps = model.sourceFps(clip)
                VideoHint("\(Int(size.width)) × \(Int(size.height)), \(fps > 0 ? VideoRate.label(fps) + " fps, " : "")\(VideoEditBar.clock(clip.sourceDuration)) long; uses \(VideoEditBar.clock(clip.sourceIn)) to \(VideoEditBar.clock(clip.sourceOut))")
            }
            HStack {
                Button("Use the Whole File") { model.editSelected { $0.sourceIn = 0; $0.sourceOut = $0.sourceDuration } }
                Button("Replace…") { model.replacePanel() }.help("Another file in this clip's place; look, framing and length stay")
            }
            .controlSize(.small)
        }
    }

    // MARK: The whole video

    @ViewBuilder
    private var sequenceSections: some View {
        Text(model.title).font(.headline).padding(.vertical, 4)
        VideoSection("Video") {
            if let v = model.version {
                Picker("Size", selection: Binding(get: { "\(v.width)x\(v.height)" }, set: { s in
                    let n = s.split(separator: "x").compactMap { Int($0) }
                    if n.count == 2 { model.editVersion(v.id) { $0.width = n[0]; $0.height = n[1] } }
                })) {
                    let known = VideoFrameSize.presets.contains { $0.width == v.width && $0.height == v.height }
                    if !known { Text("\(v.width) × \(v.height)").tag("\(v.width)x\(v.height)") }
                    ForEach(VideoFrameSize.presets, id: \.self) { Text($0.label).tag("\($0.width)x\($0.height)") }
                }
            } else {
                Picker("Size", selection: Binding<VideoFrameSize?>(
                    get: { model.project.automaticSize ? nil : VideoFrameSize.presets.first { $0.width == model.project.width && $0.height == model.project.height } },
                    set: { if let s = $0 { model.setFrameSize(s) } else { model.setAutomaticSize() } })) {
                    Text("Automatic, first clip (\(model.project.width) × \(model.project.height))").tag(VideoFrameSize?.none)
                    ForEach(VideoFrameSize.presets, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
            }
            Picker("Frame rate", selection: Binding(get: { model.project.fps }, set: { model.setFps($0) })) {
                ForEach(VideoProject.frameRates, id: \.self) { Text("\(VideoRate.label($0)) fps").tag($0) }
            }
            VideoSlider("Fade from black", all("fade-in", model.project.fadeIn) { $0.fadeIn = $1 }, 0...5, reset: 0, format: VideoSlider.seconds)
            VideoSlider("Fade to black", all("fade-out", model.project.fadeOut) { $0.fadeOut = $1 }, 0...5, reset: 0, format: VideoSlider.seconds)
            VideoHint("\(model.shown.clips.filter { !$0.hidden }.count) clips, \(VideoEditBar.clock(model.shown.duration)).")
            if model.project.rangeIn != nil || model.project.rangeOut != nil {
                let r = model.shown.exportRange
                HStack {
                    Text("Exports \(VideoEditBar.clock(r.start)) to \(VideoEditBar.clock(r.end))").font(.caption)
                    Button("All of It") { model.clearRange() }.controlSize(.small)
                }
            }
        }
        VideoCaptionPanel(model: model)
        VideoSection("Music and voice") {
            ForEach(model.project.audio) { a in
                HStack {
                    Image(systemName: a.isVoice ? "mic" : "music.note").frame(width: 16)
                    Button(a.name) { model.selected = a.id }.buttonStyle(.plain).lineLimit(1).help("Its settings")
                    Spacer()
                    Button { model.removeAudio(a.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                        .help("Remove this sound").accessibilityLabel("Remove \(a.name)")
                }
            }
            HStack {
                Button("Add Music…") { model.addSoundPanel() }
                Button(model.recordingFrom == nil ? "Record a Voice-over" : "Stop Recording") { model.toggleVoiceOver() }.disabled(model.shown.clips.isEmpty)
            }
            .controlSize(.small)
            Toggle("Even loudness", isOn: all("loud", model.project.evenLoudness) { $0.evenLoudness = $1 })
                .help("The exported file is brought to -14 LUFS, what YouTube plays, with no peak above -1 dB. The preview stays as mixed")
        }
        if !model.project.markers.isEmpty {
            VideoSection("Markers and chapters") {
                ForEach(model.shown.markers, id: \.time) { m in VideoMarkerRow(model: model, marker: m) }
                VideoHint("Markers with a name become YouTube chapters when you export for sites.")
            }
        }
        VideoSection("Project") {
            HStack {
                Button("Open…") { model.openPanel() }
                Button("Save") { model.save() }.disabled(model.project.clips.isEmpty)
                Button("New") { model.newProject() }
            }
            .controlSize(.small)
            Toggle("Save changes by itself", isOn: Binding(get: { model.autosaves }, set: { model.autosaves = $0 }))
            VideoHint(model.projectURL == nil ? "Saved as .rbvideo next to the clips. Until then a copy is kept, in case RawBoy ends unexpectedly."
                : "Saved next to the clips.")
        }
    }

    // MARK: Pieces

    /** A binding to one value of the selected clip; drags of one control merge into one undo step ([key]). */
    private func bind<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoClip, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.editSelected(key) { set(&$0, v) } })
    }

    /** The same for the clip's framing, which each version has its own of. */
    private func frame<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoFraming, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.frameSelected(key) { set(&$0, v) } })
    }

    private func all<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoProject, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.edit(key) { set(&$0, v) } })
    }
}

private struct VideoMarkerRow: View {
    @ObservedObject var model: VideoEditorModel
    let marker: VideoMarker

    var body: some View {
        HStack(spacing: 6) {
            Button(VideoEditBar.clock(marker.time)) { model.seek(to: marker.time) }
                .buttonStyle(.borderless).font(.system(.caption, design: .monospaced)).help("Go there")
            TextField("Name", text: Binding(get: { marker.name }, set: { model.renameMarker(at: model.editTime(marker.time), to: $0) })).textFieldStyle(.roundedBorder)
        }
    }
}
