import RawBoyEngine
import SwiftUI

/** One cover in the side panel: its look and size, and folded away, the look's own settings as Pro's Censor has them. */
struct VideoCoverPanel: View {
    @ObservedObject var model: VideoEditorModel
    let clip: UUID
    let cover: VideoCover
    /** The clip has no other covers. */
    let alone: Bool
    @State private var open = false

    var body: some View {
        VideoColumn(spacing: 7) {
            HStack {
                VideoChoice(cover.found?.label ?? "Cover", Binding(get: { cover.kind }, set: { v in
                    model.editCover(clip, cover.id) { $0.kind = v }
                    model.coverKind = v
                }), name: \.label, labelShown: cover.found != nil)
                VideoCoverMore(open: $open)
                Button { model.removeCover(clip, cover.id) } label: { Image(systemName: "xmark.circle") }
                    .help("Remove this cover").accessibilityLabel("Remove this cover")
            }
            .buttonStyle(.borderless)
            VideoSlider("Size throughout", Binding(get: { cover.size * 100 }, set: { v in model.editCover(clip, cover.id, "size") { $0.size = v / 100 } }),
                        VideoCover.sizes.lowerBound * 100...VideoCover.sizes.upperBound * 100,
                        reset: (cover.found?.coverSize ?? 1.4) * 100, format: VideoSlider.percent)
                .help("How large the cover is all along. To change it at one moment, drag it or its corner on the picture")
            if open {
                VideoCoverLookPanel(cover: cover) { key, f in model.editCover(clip, cover.id, key, f) }
                if !alone { Button("Use This Look for All Covers") { model.useLookForAll(clip, cover.id) }.controlSize(.small) }
            }
        }
        .padding(.bottom, 4)
    }
}

/** Shows or folds away the settings of a cover's look. */
struct VideoCoverMore: View {
    @Binding var open: Bool

    var body: some View {
        Button { open.toggle() } label: { Image(systemName: "slider.horizontal.3").foregroundStyle(open ? RawBoyColors.amber : Color.primary) }
            .buttonStyle(.borderless)
            .help("The look's settings").accessibilityLabel("The look's settings").accessibilityValue(open ? "shown" : "hidden")
    }
}

/** The clip's covers: what hides something in it, more of them, and where to look before publishing. */
struct VideoCoversSection: View {
    @ObservedObject var model: VideoEditorModel
    let clip: VideoClip
    /** The clip lies above the others, where nothing can be picked on the picture. */
    var above = false

    private var auto: VideoAutoCover? { model.project.autoCover }

    var body: some View {
        if above {
            VideoSection("Covers", edited: !clip.covers.isEmpty, onReset: { model.removeCovers(clip.id) }) { content }
        } else {
            VideoPart("Covers", edited: !clip.covers.isEmpty, onReset: { model.removeCovers(clip.id) }) { content }
        }
    }

    @ViewBuilder
    private var content: some View {
        let doubts = model.shown.coverDoubts.filter { $0.clip == clip.id }
        if let auto {
            if VideoCoverDetection(auto.detection).isOff {
                VideoHint("Auto Cover detection is at 0%: nothing is covered automatically.")
            } else if let why = model.coverTrouble[clip.path] {
                VideoHint("Auto Cover can't look through this clip: \(why)")
            } else if !clip.unsearched(auto.search.parts, bareOnly: auto.bareOnly, detection: auto.detection).isEmpty {
                VideoHint("Auto Cover will look through this clip.")
            } else if !clip.covers.contains(where: { $0.found != nil }) {
                VideoHint("Auto Cover looked through this clip and has nothing covered in it.")
            }
        }
        ForEach(clip.covers) { c in VideoCoverPanel(model: model, clip: clip.id, cover: c, alone: clip.covers.count == 1).id(c.id) }
        VideoRow {
            if !above {
                Menu("Cover Something…") {
                    ForEach(VideoCoverKind.allCases, id: \.self) { k in Button(k.label) { model.startPicking(.cover(k)) } }
                }
                .fixedSize()
                .help("Click a face, a body part or a sign on the picture, or draw a box around anything")
            }
            Menu("Find") {
                ForEach(VideoBodySearch.allCases, id: \.self) { s in Button(s.label) { model.coverFound(s, in: clip.id) } }
            }
            .fixedSize()
            .help("Looks through the whole clip and covers every face or private part it finds")
        }
        .controlSize(.small)
        if clip.covers.isEmpty {
            VideoHint("Hides a face, a body part, a sign or anything else under a blur, a light leak or a flare that follows it. "
                + "Find looks for them in this clip, Auto Cover in all of them.")
        } else {
            Toggle(model.version.map { "Covers in “\($0.name)”" } ?? "Covers in the main version", isOn: Binding(get: { model.shown.coversShown }, set: { on in
                if let v = model.versionID { model.editVersion(v) { $0.coversShown = on } } else { model.edit { $0.coversShown = on } }
            }))
            if let note = model.crowdedNote(model.shown) { VideoHint(note + " Until then nothing is exported.") }
            if above {
                VideoHint("Watch the clip through before you publish it.")
            } else if doubts.isEmpty {
                VideoHint("The tracker was sure all along. Still, watch the clip through before you publish it.")
            } else {
                VideoHint("The tracker wasn't sure here. Look, and drag the cover where it is off:")
                ForEach(doubts) { d in
                    Button("\(VideoEditBar.clock(d.start)) to \(VideoEditBar.clock(d.end))") { model.pause(); model.seek(to: (d.start + d.end) / 2) }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
        Divider()
        claudeCheckSection
    }

    @ViewBuilder
    private var claudeCheckSection: some View {
        let vID = model.versionID
        let vName = model.versionName(vID)
        let isOK = model.isClipOKForClaude(clip, in: vID, isOverlay: above)
        let stamp = model.fileStamps[clip.path]
        let ineligible = VideoClaudeCheck.ineligibilityReason(
            for: clip,
            in: model.project,
            versionID: vID,
            coverTrouble: model.coverTrouble,
            stamp: stamp,
            requireStamp: false
        )
        HStack(spacing: 5) {
            Text("OK for Claude").font(.caption.weight(.semibold))
            Spacer()
            if isOK {
                Label("OK", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RawBoyColors.ok)
            } else {
                Text("Not marked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        if let ineligible {
            VideoHint(ineligible)
        } else if isOK {
            VideoHint("Checked in \(vName). Another version needs its own check.")
        } else {
            VideoHint("Check this clip by itself in \(vName) before Claude may see frames from it. Another version needs its own check.")
        }
        VideoRow {
            Button("Check…") {
                model.claudeCheckTarget = VideoClaudeCheckTarget(clipID: clip.id, isOverlay: above, versionID: vID)
            }
            .disabled(ineligible != nil)
            .help("Play this clip by itself in \(vName) and mark it OK for Claude")
            if isOK {
                Button("Take Back") {
                    model.revokeClaudeChecks(for: clip, in: vID, isOverlay: above)
                }
                .help("Remove the OK for Claude mark for this clip in \(vName)")
            }
            Button("Mark Every Clip…") {
                model.prepareMarkAllClaudeChecks()
            }
            .help("Mark every eligible visible clip and overlay in \(vName) OK for Claude")
        }
        .controlSize(.small)
    }
}

/** Auto Cover in the side panel of the whole video: what it looks for, the look, and how far it is. */
struct VideoAutoCoverSection: View {
    @ObservedObject var model: VideoEditorModel
    @State private var open = false
    @State private var draftDetection: Double?

    private var auto: VideoAutoCover? { model.project.autoCover }

    var body: some View {
        VideoSection("Auto Cover", edited: auto != nil) {
            VideoChoice("Cover", Binding(get: { auto?.search }, set: { model.setAutoCover($0) }),
                        VideoAutoCover.searches.map { ($0, $0.label) }, first: (nil, "Off"))
            if let auto {
                if auto.search != .faces {
                    Toggle("Bare skin only", isOn: Binding(get: { auto.bareOnly }, set: { model.setBareOnly($0) }))
                        .help("Leaves chests and hips uncovered while they are dressed")
                }
                VideoSlider("Detection",
                            Binding(get: { draftDetection ?? Double(auto.detection) }, set: { draftDetection = $0.rounded() }),
                            Double(VideoCoverDetection.range.lowerBound)...Double(VideoCoverDetection.range.upperBound),
                            reset: Double(VideoCoverDetection.standard),
                            onCommit: { v in
                                draftDetection = nil
                                model.setAutoCoverDetection(Int(v.rounded()))
                            },
                            format: VideoSlider.percent)
                    .help("How much Auto Cover detects and covers: 0% covers nothing, 70% is the default, higher catches more")
                    .onChange(of: auto.detection) { _, _ in draftDetection = nil }
                HStack {
                    VideoChoice("Look", Binding(get: { auto.look.kind }, set: { v in model.changeAutoLook { $0.kind = v } }), name: \.label)
                    VideoCoverMore(open: $open)
                }
                if auto.look.kind != .blur {
                    Button("Another One", systemImage: "dice") { model.varyAutoLook() }.controlSize(.small).help("The same kind of light, drawn anew")
                }
                if open { VideoCoverLookPanel(cover: auto.look) { key, f in model.changeAutoLook(key, f) } }
                VideoHint(state)
                if let note = model.crowdedNote(model.shown) { VideoHint(note + " Until then nothing is exported.") }
                VideoHint(limits)
            } else {
                VideoHint("Finds private parts or faces in every clip and covers them by itself, on this Mac. Clips you add later too.")
            }
            if !model.shown.clips.isEmpty {
                Divider()
                HStack {
                    Text("OK for Claude").font(.caption.weight(.semibold))
                    Spacer()
                    Button("Mark Every Clip…") { model.prepareMarkAllClaudeChecks() }
                        .controlSize(.small)
                        .help("Mark every eligible visible clip and overlay in \(model.versionName(model.versionID)) OK for Claude")
                }
                VideoHint("Only for \(model.versionName(model.versionID)). Another version needs its own check.")
            }
        }
    }

    private var state: String {
        if !model.shown.coversShown { return "This version shows everything: its covers are switched off." }
        if auto.map({ VideoCoverDetection($0.detection).isOff }) == true { return "Detection is at 0%: Auto Cover covers nothing." }
        let left = model.clipsToCover
        if left > 0 { return "\(left) clip\(left == 1 ? "" : "s") to look through. An export waits until that is done." }
        let shown = model.shown.clips.filter { !$0.hidden } + model.shown.overlays.filter { !$0.hidden && $0.light == nil }.map(\.clip)
        let covered = shown.filter { $0.covers.contains { $0.found != nil } }.count
        return "Looked through every clip: \(covered) of \(shown.count) \(covered == 1 ? "has" : "have") something covered."
    }

    private var limits: String {
        if auto?.search == .faces { return "Watch the video through before you publish it: a face can be missed." }
        if auto?.bareOnly == true {
            return "Whatever isn't clearly dressed is covered, swimwear and low necklines too. Sheer or tight fabric counts as dressed, and a close-up "
                + "that shows little of the body can be missed: watch the video through before you publish it."
        }
        return "Chests and hips are found from how a body stands, dressed or not. A close-up that shows no more of the body can be missed: "
                + "watch the video through before you publish it."
    }
}

/** The settings of a cover's look, as Pro's Censor has them. [change] gets a key for what one drag does, nil for a step of its own. */
struct VideoCoverLookPanel: View {
    let cover: VideoCover
    let change: (String?, @escaping (inout VideoCover) -> Void) -> Void

    /** The blur's slider goes evenly by times, not by sizes. */
    private static let blur = LogSlider(lo: Censor.sizeMin, hi: Censor.sizeMax)

    /** A value of the cover, for a slider: one undo step a drag. */
    private func bind(_ key: String, _ path: WritableKeyPath<VideoCover, Double>) -> Binding<Double> {
        Binding(get: { cover[keyPath: path] }, set: { v in change(key) { $0[keyPath: path] = v } })
    }

    var body: some View {
        switch cover.kind {
        case .blur: blur
        case .leak: leak
        case .flare: flare
        }
        VideoSlider("Edge softness", Binding(get: { cover.softness }, set: { v in change("edge") { $0.edge = v } }), 0...100,
                    reset: cover.kind.softness, format: VideoSlider.number)
    }

    @ViewBuilder
    private var blur: some View {
        VideoSlider("Blur", Binding(get: { Double(Self.blur.to(Float(cover.blur))) }, set: { v in change("blur") { $0.blur = Double(Self.blur.from(Float(v))) } }),
                    0...100, reset: Double(Self.blur.to(0.022)), format: VideoSlider.number)
        VideoChoice("Iris", Binding(get: { cover.blades }, set: { v in change(nil) { $0.blades = v } }),
                    Censor.blades.map { ($0, $0 == 0 ? "Round" : "\($0) blades") })
            .help("The shape of bright lights in the blur: round, or an iris with this many blades")
    }

    @ViewBuilder
    private var leak: some View {
        VideoChoice("Leak", Binding(get: { cover.leak.kind }, set: { t in change(nil) { c in
            let was = c.leak
            c.leak = VideoCoverLeak(Censor.leak(t, seed: was.seed))
            (c.leak.palette, c.leak.angle) = (was.palette, was.angle)
        } }), Censor.leakTypes.map { ($0, $0.label) })
        VideoChoice("Colours", Binding(get: { cover.leak.colours }, set: { v in change(nil) { $0.leak.palette = v.rawValue } }),
                    FilmPalette.allCases.map { ($0, $0.label) })
        again(random: { $0.leak = VideoCoverLeak(Censor.leak()) }, variation: { $0.leak.seed = Double.random(in: 0..<1) })
        VideoSlider("Rotation", bind("leak-angle", \.leak.angle), -180...180, reset: 0) { "\(Int($0.rounded()))°" }
        VideoSlider("Brightness", bind("leak-light", \.leak.brightness), 0...100, reset: 90, format: VideoSlider.percent)
        VideoSlider("Softness", bind("leak-soft", \.leak.softness), 0...100, reset: 50, format: VideoSlider.number)
        VideoSlider("Texture", bind("leak-texture", \.leak.texture), 0...100, reset: 65, format: VideoSlider.number)
    }

    @ViewBuilder
    private var flare: some View {
        VideoChoice("Flare", Binding(get: { cover.flare.kind }, set: { t in change(nil) { c in
            let was = c.flare
            c.flare = VideoCoverFlare(Censor.flare(t, seed: was.seed))
            (c.flare.hue, c.flare.tint, c.flare.angle) = (was.hue, was.tint, was.angle)
        } }), Censor.flareTypes.map { ($0, $0.label) })
        again(random: { $0.flare = VideoCoverFlare(Censor.flare()) }, variation: { $0.flare.seed = Double.random(in: 0..<1) })
        if cover.flare.kind.hasDirection {
            VideoSlider("Direction", bind("flare-angle", \.flare.angle), -180...180, reset: 0) { "\(Int($0.rounded()))°" }
        }
        VideoSlider("Brightness", bind("flare-light", \.flare.brightness), 0...100, reset: Double(LensFlares.defaultIntensity), format: VideoSlider.percent)
        VideoSlider("Softness", bind("flare-soft", \.flare.softness), 0...100, reset: Double(LensFlares.defaultSoftness), format: VideoSlider.number)
        VideoSlider("Colour", Binding(get: { cover.flare.hue }, set: { v in change("flare-hue") {
            $0.flare.hue = v
            if $0.flare.tint == 0 { $0.flare.tint = 60 }  // the colour would do nothing yet
        } }), 0...360, reset: Double(LensFlares.defaultHue)) { hueWheelName(Float($0)) }
        VideoSlider("Colour mix", bind("flare-tint", \.flare.tint), 0...100, reset: 0, format: VideoSlider.number)
    }

    private func again(random: @escaping (inout VideoCover) -> Void, variation: @escaping (inout VideoCover) -> Void) -> some View {
        VideoRow {
            Button("Random", systemImage: "dice") { change(nil, random) }.help("One of any type")
            Button("Another One") { change(nil, variation) }.help("The same type and colours, drawn anew")
        }
        .controlSize(.small)
    }
}
