import RawBoyEngine
import SwiftUI

/** The right-hand panel: the settings of the selected clip, title, picture above or sound, else of the whole video. */
struct VideoInspector: View {
    @ObservedObject var model: VideoEditorModel
    @State private var browsing = false

    var body: some View {
        VideoColumn(spacing: 4) {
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
            VideoRow {
                Text(model.version == nil ? "Left out of the video." : "Left out of \(model.version?.name ?? "").").font(.callout)
                Button("Show Again") { model.toggleHidden() }.controlSize(.small)
            }
        }
        if clip.isPhoto { photo(clip) }
        look(clip)
        colour(clip)
        if !clip.isPhoto { skin(clip) }
        framing(clip)
        VideoCoversSection(model: model, clip: clip)
        if clip.hold != nil {
            VideoSection("Held frame") {
                VideoSlider("Held for", bind("hold", clip.hold ?? 2) { $0.hold = $1 }, 0.2...15, reset: 2, format: VideoSlider.seconds)
            }
        } else if !clip.isPhoto {
            speed(clip)
            dropped(clip)
            sound(clip)
        }
        transition(clip)
        if !clip.isPhoto, clip.hold == nil { file(clip) }
    }

    private func photo(_ clip: VideoClip) -> some View {
        VideoSection("Photo") {
            VideoSlider("Shown for", bind("photo-length", clip.sourceOut - clip.sourceIn) { $0.sourceOut = $0.sourceIn + $1 }, 0.5...15, reset: 3,
                        format: VideoSlider.seconds)
            VideoRow {
                Toggle("Slow move across it", isOn: Binding(get: { clip.motion != nil }, set: { _ in model.toggleKenBurns() }))
                if clip.motion != nil { Button("Another") { model.toggleKenBurns(); model.toggleKenBurns() }.controlSize(.small) }
            }
        }
    }

    private func look(_ clip: VideoClip) -> some View {
        VideoSection("Look", edited: clip.grade.kind != .original) {
            let kind = bind("kind", clip.grade.kind) { c, k in
                c.grade.kind = k
                // A new type starts on its first choice, so the change shows at once.
                if k == .look, !model.looks.contains(where: { $0.id == c.grade.choice }) { c.grade.choice = model.looks.first?.id }
                if k == .film, !model.filmStocks.contains(where: { $0.id == c.grade.choice }) { c.grade.choice = model.filmStocks.first?.id }
            }
            FittedSegments("Type", VideoLookKind.allCases.map { ($0, $0.label) }, selection: clip.grade.kind) { kind.wrappedValue = $0 }
            if clip.grade.kind == .look {
                VideoChoice("Look", bind("choice", clip.grade.choice ?? "") { $0.grade.choice = $1 }, model.looks.map { ($0.id, $0.name) })
            } else if clip.grade.kind == .film {
                VideoChoice("Stock", bind("choice", clip.grade.choice ?? "") { $0.grade.choice = $1 }, model.filmStocks.map { ($0.id, $0.name) })
            }
            Button("Choose on This Picture…") { browsing = true }.controlSize(.small)
                .popover(isPresented: $browsing, arrowEdge: .leading) {
                    if let c = model.selectedClip { VideoLookBrowser(model: model, clip: c) }
                }
            if clip.grade.kind == .look || clip.grade.kind == .film {
                VideoSlider("Strength", bind("strength", clip.grade.strength * 100) { $0.grade.strength = $1 / 100 }, 0...100, reset: 100, format: VideoSlider.number)
            }
            VideoRow {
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

    private func skin(_ clip: VideoClip) -> some View {
        VideoSection("Skin retouch", edited: clip.retouch > 0, onReset: { model.editSelected { $0.retouch = 0 } }) {
            VideoSlider("Smooth skin", bind("retouch", clip.retouch * 100) { $0.retouch = $1 / 100 }, 0...100, reset: 0) {
                $0 < 0.5 ? "Off" : VideoSlider.number($0)
            }
            .help("Finds the faces in the clip and smooths their skin; pores, eyes, brows and lips stay")
            if clip.retouch > 0 {
                switch model.hasFaces(clip) {
                case nil: VideoHint("Looking for faces.")
                case false?: VideoHint("No face was found in this clip.")
                case true?: VideoHint("Smooths the skin of the faces. Eyes, brows and lips stay as recorded.")
                }
                if model.project.clips.contains(where: { !$0.isPhoto && $0.retouch != clip.retouch }) {
                    Button("In All Clips") { model.retouchAll(clip.retouch) }.controlSize(.small).help("Retouches every clip this much")
                }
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
            VideoChoice("Shape", frame("fill", clip.fill) { $0.fill = $1 }, name: \.label, labelShown: false)
            if clip.fill == .colour {
                VideoColourWell("Colour behind", Binding(get: { model.project.background }, set: { v in model.edit("background") { $0.background = v } }))
            }
            VideoSlider("Zoom", frame("zoom", clip.crop.zoom * 100) { $0.crop.zoom = $1 / 100 }, 100...400, reset: 100, format: VideoSlider.percent)
            if !clip.isPhoto, clip.hold == nil {
                if clip.follow != nil {
                    Toggle("Follow the subject", isOn: frame("follow", clip.followOn) { $0.followOn = $1 })
                    if clip.followOn { VideoHint("Where it goes wrong, stop there and drag the picture: the path is corrected around that moment.") }
                }
                VideoRow {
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

    private func speed(_ clip: VideoClip) -> some View {
        let fps = model.sourceFps(clip), changed = clip.speed != 1 || clip.ramp != nil
        let range = clip.framesPerShown(sourceFps: fps, fps: model.project.fps) ?? 1...1
        return VideoSection("Speed", edited: changed || clip.between != .recorded || !clip.keepPitch, onReset: { model.editSelected {
            $0.speed = 1
            $0.ramp = nil
            $0.between = .recorded
            $0.keepPitch = true
        } }) {
            // Twice as slow is as far from the middle as twice as fast.
            VideoSlider("Speed", bind("speed", log2(clip.speed)) { $0.speed = (exp2($1) * 100).rounded() / 100 },
                        log2(VideoClip.speeds.lowerBound)...log2(VideoClip.speeds.upperBound), reset: 0) { VideoSlider.percent(exp2($0) * 100) }
            HStack(spacing: 4) {
                ForEach([0.25, 0.5, 1, 2, 4, 8], id: \.self) { s in
                    let on = abs(clip.speed - s) < 0.005
                    Button { model.editSelected { $0.speed = s } } label: {
                        Text(VideoSlider.percent(s * 100)).font(.caption).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(on ? 0.2 : 0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            VideoLengthField(label: "Lasts", seconds: clip.duration) { model.setLength($0) }
                .help("Type how long the clip should last; its speed follows. On the timeline: ⌥-drag one of its ends")
            VideoChoice("Change along the clip", Binding<VideoRampShape?>(get: { clip.ramp?.shape }, set: { s in
                model.editSelected { VideoEditorModel.setRamp(&$0, s, s == .fastMiddle ? 3 : 0.3) }
            }), VideoRampShape.allCases.map { ($0, $0.label) }, first: (nil, "None"))
            if let r = clip.ramp {
                VideoSlider("Down or up to", bind("ramp", r.factor * 100) { $0.ramp?.factor = $1 / 100 }, 10...500, reset: r.shape == .fastMiddle ? 300 : 30,
                            format: VideoSlider.percent)
            }
            if clip.between != .recorded || model.speedGains(clip, from: .blend) {
                VideoChoice("Frames in between", bind("between", clip.between) { $0.between = $1 },
                            VideoBetween.allCases.filter { $0 != .drawn || VideoRetime.canDraw || clip.between == .drawn }.map { ($0, $0.label) })
                VideoHint(hint(clip, range))
            }
            if fps > model.project.fps * 1.2 {
                Button { model.conformSelected() } label: {
                    ViewThatFits(in: .horizontal) {
                        Text("Every Recorded Frame (\(VideoRate.label(fps)) as \(VideoRate.label(model.project.fps)))")
                        Text("Every Recorded Frame")
                    }
                }
                .controlSize(.small)
                    .help("Slow motion with nothing made up: \(Int((model.project.fps / fps * 100).rounded()))% speed, sound muted")
            }
            if changed, clip.volume > 0 {
                Toggle("Keep the sound's pitch", isOn: bind("pitch", clip.keepPitch) { $0.keepPitch = $1 })
                    .help("Off: slowed sound goes deep and hurried sound goes high, as on a tape")
            }
        }
    }

    private func dropped(_ clip: VideoClip) -> some View {
        let known = model.knownDrops(in: clip), looked = model.drops[clip.path] != nil
        let here = known?.holes(from: clip.sourceIn, to: clip.sourceOut) ?? []
        return VideoSection("Dropped frames", edited: clip.patches, onReset: { model.editSelected { $0.patches = false } }) {
            Toggle("Patch dropped frames", isOn: bind("patches", clip.patches) { $0.patches = $1 })
                .help("Finds frames the camera left out or repeated and puts new ones there; all others stay as recorded")
            if clip.patches, !looked {
                VideoHint("Looking through the clip.")
            } else if let known {
                VideoHint(known.says(from: clip.sourceIn, to: clip.sourceOut, patched: clip.patches ? model.hasPatch(clip) || clip.between != .recorded : nil, drawn: VideoRetime.canDraw))
            } else {
                VideoHint("Looks for frames the camera left out or repeated.")
            }
            HStack {
                if !here.isEmpty {
                    Button { model.goToDrop(in: clip, forward: false) } label: { Image(systemName: "chevron.left") }
                        .help("The place before").accessibilityLabel("Dropped frames before")
                    Button { model.goToDrop(in: clip, forward: true) } label: { Image(systemName: "chevron.right") }
                        .help("The next place").accessibilityLabel("Next dropped frames")
                }
                if clip.patches, model.project.clips.contains(where: { !$0.isPhoto && !$0.patches }) {
                    Button("In All Clips") { model.patchAll() }.help("Looks through every clip for dropped frames")
                }
            }
            .controlSize(.small)
        }
    }

    /** What the choice of frames in between does at the clip's speed; [range] is recorded frames for each shown one. */
    private func hint(_ clip: VideoClip, _ range: ClosedRange<Double>) -> String {
        let slow = range.lowerBound < 0.95
        switch clip.between {
        case .recorded:
            if slow { return "About \(Int((max(0, 1 - range.lowerBound) * 100).rounded()))% of the frames are missing at this speed: the recorded ones repeat, and movement steps." }
            return "Some recorded frames are left out at this speed, and movement may stutter."
        case .blend:
            return slow ? "Recorded frames are mixed. Nothing is made up, but what moves shows double." : "The frames left out are mixed in, like motion blur."
        case .drawn:
            guard VideoRetime.canDraw else { return "Drawing frames in needs macOS 15.4 or later on Apple silicon; the recorded ones are shown." }
            if !model.speedGains(clip, from: .drawn) { return "Every frame this speed needs was recorded." }
            return "New frames are drawn between the recorded ones. Hands, water and things that cross each other can smear"
                + (range.lowerBound < 0.24 ? ", more so this slow: look it through." : ".")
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
            VideoChoice("Into this clip", Binding(get: { clip.transition?.kind ?? .cut }, set: { model.setTransition($0) }), name: \.label)
                .disabled(first)
            if let t = clip.transition {
                VideoSlider("Length", bind("transition", t.duration) { $0.transition?.duration = $1 }, 0.1...3, reset: 0.5, format: VideoSlider.seconds)
            }
            if first { VideoHint("The first clip has nothing to come in over; use the video's fade from black.") }
        }
    }

    private func file(_ clip: VideoClip) -> some View {
        VideoSection("File") {
            VideoChoice("Recorded as", bind("source", clip.grade.source) { $0.grade.source = $1 }, name: { f in
                f == .auto ? "Automatic: " + String(model.resolvedSource(clip).label.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces) : f.label
            })
            if let size = model.pictureSize(clip) {
                let fps = model.sourceFps(clip)
                VideoHint("\(Int(size.width)) × \(Int(size.height)), \(fps > 0 ? VideoRate.label(fps) + " fps, " : "")\(VideoEditBar.clock(clip.sourceDuration)) long; uses \(VideoEditBar.clock(clip.sourceIn)) to \(VideoEditBar.clock(clip.sourceOut))")
            }
            VideoRow {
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
                let known = VideoFrameSize.presets.contains { $0.width == v.width && $0.height == v.height }
                VideoChoice("Size", Binding(get: { "\(v.width)x\(v.height)" }, set: { s in
                    let n = s.split(separator: "x").compactMap { Int($0) }
                    if n.count == 2 { model.editVersion(v.id) { $0.width = n[0]; $0.height = n[1] } }
                }), VideoFrameSize.presets.map { ("\($0.width)x\($0.height)", $0.label) },
                    first: known ? nil : ("\(v.width)x\(v.height)", "\(v.width) × \(v.height)"))
            } else {
                VideoChoice("Size", Binding<VideoFrameSize?>(
                    get: { model.project.automaticSize ? nil : VideoFrameSize.presets.first { $0.width == model.project.width && $0.height == model.project.height } },
                    set: { if let s = $0 { model.setFrameSize(s) } else { model.setAutomaticSize() } }),
                    VideoFrameSize.presets.map { ($0, $0.label) },
                    first: (nil, "Automatic, first clip (\(model.project.width) × \(model.project.height))"))
            }
            VideoChoice("Frame rate", Binding(get: { model.project.fps }, set: { model.setFps($0) }), VideoProject.frameRates.map { ($0, "\(VideoRate.label($0)) fps") })
            VideoSlider("Fade from black", all("fade-in", model.project.fadeIn) { $0.fadeIn = $1 }, 0...5, reset: 0, format: VideoSlider.seconds)
            VideoSlider("Fade to black", all("fade-out", model.project.fadeOut) { $0.fadeOut = $1 }, 0...5, reset: 0, format: VideoSlider.seconds)
            VideoHint("\(model.shown.clips.filter { !$0.hidden }.count) clips, \(VideoEditBar.clock(model.shown.duration)).")
            if model.project.rangeIn != nil || model.project.rangeOut != nil {
                let r = model.shown.exportRange
                VideoRow {
                    Text("Exports \(VideoEditBar.clock(r.start)) to \(VideoEditBar.clock(r.end))").font(.caption)
                    Button("All of It") { model.clearRange() }.controlSize(.small)
                }
            }
        }
        VideoAutoCoverSection(model: model)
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
            VideoRow {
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
            VideoRow {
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
