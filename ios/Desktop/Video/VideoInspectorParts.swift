import RawBoyEngine
import SwiftUI

/** A labelled slider with its value, in the app's own style; double-click it to reset. */
struct VideoSlider: View {
    let label: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let reset: Double
    let onCommit: ((Double) -> Void)?
    let format: (Double) -> String

    init(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, reset: Double,
         onCommit: ((Double) -> Void)? = nil, format: @escaping (Double) -> String) {
        self.label = label
        self.value = value
        self.range = range
        self.reset = reset
        self.onCommit = onCommit
        self.format = format
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(label).onTapGesture(count: 2) {
                    value.wrappedValue = reset
                    onCommit?(reset)
                }
                Spacer()
                Text(format(value.wrappedValue)).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(abs(value.wrappedValue - reset) < 1e-4 ? Color.secondary : Color.primary)
            }
            .font(.callout)
            MacSlider(value: Float(value.wrappedValue), range: Float(range.lowerBound)...Float(range.upperBound),
                      defaultValue: Float(reset), onCommit: onCommit.map { commit in { commit(Double($0)) } }) {
                value.wrappedValue = Double($0)
            }
            .frame(height: 20)
            .accessibilityLabel(label)
            .accessibilityValue(format(value.wrappedValue))
        }
    }

    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }
    static func number(_ v: Double) -> String { "\(Int(v.rounded()))" }
    static func signed(_ v: Double) -> String { v.rounded() == 0 ? "0" : String(format: "%+d", Int(v.rounded())) }
    static func seconds(_ v: Double) -> String { String(format: "%.1f s", v) }
}

/**
 * A menu of choices, its label beside it or, where the two don't fit, above it. A system pop-up button is always as wide as
 * its longest choice, and one long name made the whole side panel wider than its place; this one shortens the name it shows.
 */
struct VideoChoice<Value: Hashable>: View {
    let label: String
    var labelShown = true
    let choices: [(Value, String)]
    let selection: Binding<Value>

    /** [first] is a choice before the others, such as "None". */
    init(_ label: String, _ selection: Binding<Value>, _ choices: [(Value, String)], first: (Value, String)? = nil, labelShown: Bool = true) {
        self.label = label
        self.labelShown = labelShown
        self.choices = (first.map { [$0] } ?? []) + choices
        self.selection = selection
    }

    private var name: String { choices.first { $0.0 == selection.wrappedValue }?.1 ?? "" }

    var body: some View {
        if labelShown {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(label).font(.callout).fixedSize()
                    Spacer(minLength: 0)
                    menu(whole: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.callout)
                    menu(whole: false)
                }
            }
        } else {
            menu(whole: false)
        }
    }

    private func menu(whole: Bool) -> some View {
        Menu {
            Picker(label, selection: selection) {
                ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(name).font(.callout).lineLimit(1).truncationMode(.tail).fixedSize(horizontal: whole, vertical: false)
                if !whole { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help(name)
        .accessibilityLabel(label).accessibilityValue(name)
    }
}

extension VideoChoice where Value: CaseIterable {
    /** Every case, by [name]. */
    init(_ label: String, _ selection: Binding<Value>, name: (Value) -> String, labelShown: Bool = true) {
        self.init(label, selection, Value.allCases.map { ($0, name($0)) }, labelShown: labelShown)
    }
}

/** A length that can be typed: "4", "4.5" or "1:20". */
struct VideoLengthField: View {
    let label: String
    let seconds: Double
    let set: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var now: String { String(format: "%.2f", seconds) }

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.callout)
            Spacer(minLength: 0)
            TextField(label, text: $text).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .font(.system(.caption, design: .monospaced)).frame(width: 72).focused($focused)
                .onSubmit(write)
                .onChange(of: focused) { _, on in if !on { write() } }
            Text("s").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { text = now }
        .onChange(of: now) { _, new in text = new }
    }

    private func write() {
        if text != now, let s = Self.read(text) { set(s) }
        text = now
    }

    static func read(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Double($0) }
        guard !numbers.isEmpty, numbers.count == parts.count, numbers.count <= 3, numbers.allSatisfy({ $0 >= 0 && $0.isFinite }) else { return nil }
        let s = numbers.reduce(0) { $0 * 60 + $1 }
        return s > 0 ? s : nil
    }
}

/**
 * What stands under each other in the side panel. A VStack takes the width of its widest row and gives that to all the others,
 * so one row that asked for too much (a system control grown wider in a new macOS) cut every slider off at the window's edge.
 * This one keeps to the width it is given.
 */
struct VideoColumn: SwiftUI.Layout {
    var spacing: CGFloat = 9

    #if DEBUG
    /** Debug only: hears of every row that needs more than the column has (the tests listen). */
    nonisolated(unsafe) static var tooWide: ((_ needs: Double, _ has: Double) -> Void)?
    #endif

    static var layoutProperties: LayoutProperties {
        var p = LayoutProperties()
        p.stackOrientation = .vertical  // dividers lie flat
        return p
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var width: CGFloat = proposal.width ?? .infinity
        if !width.isFinite { width = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).width }.max() ?? 0 }
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        #if DEBUG
        // A width of 0 only asks how narrow it could be.
        if width > 0 { for s in sizes where s.width > width + 0.5 { Self.tooWide?(s.width, width) } }
        #endif
        var height = spacing * CGFloat(max(0, sizes.count - 1))
        for s in sizes { height += s.height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let own = ProposedViewSize(width: bounds.width, height: nil)
        var y = bounds.minY
        for v in subviews {
            v.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: own)
            y += v.sizeThatFits(own).height + spacing
        }
    }
}

/** Buttons beside each other or, where they don't fit, under each other. */
struct VideoRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { content }
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }
}

/** A part of the side panel that folds away; which ones are closed is kept. */
struct VideoSection<Content: View>: View {
    let title: String
    var edited = false
    var onReset: (() -> Void)?
    let content: Content
    @AppStorage("desktop.video.closedSections") private var closed = ""

    init(_ title: String, edited: Bool = false, onReset: (() -> Void)? = nil, @ViewBuilder _ content: () -> Content) {
        self.title = title
        self.edited = edited
        self.onReset = onReset
        self.content = content()
    }

    var body: some View {
        InspectorSection(title, open: !InspectorSections.closed(closed).contains(title), edited: edited,
                         onToggle: { closed = InspectorSections.toggled(closed, title) }, onReset: onReset) {
            VideoColumn { content }
        }
        .id(title)
    }
}

/** The settings of one of a clip's parts, which its tab names already; what is changed in it can be put back at the end. */
struct VideoPart<Content: View>: View {
    let name: String
    var edited = false
    var onReset: (() -> Void)?
    let content: Content

    init(_ name: String = "", edited: Bool = false, onReset: (() -> Void)? = nil, @ViewBuilder _ content: () -> Content) {
        self.name = name
        self.edited = edited
        self.onReset = onReset
        self.content = content()
    }

    var body: some View {
        VideoColumn {
            content
            if let onReset { Button("Reset \(name)", systemImage: "arrow.counterclockwise", action: onReset).controlSize(.small).disabled(!edited) }
        }
        .padding(.top, 4).padding(.bottom, 10)
    }
}

/** A grey line of explanation. */
struct VideoHint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/** How something is done, told until it was done once; after that the tooltips are enough. */
struct VideoTip: View {
    let text: String
    let about: String
    let used: Bool
    /** What was done before, with commas between. */
    @AppStorage("desktop.video.known") private var known = ""

    init(_ text: String, about: String, used: Bool) {
        self.text = text
        self.about = about
        self.used = used
    }

    private var isKnown: Bool { known.split(separator: ",").contains { $0 == about } }

    var body: some View {
        Group {
            if isKnown { Color.clear.frame(height: 0) } else { VideoHint(text) }
        }
        .onChange(of: used, initial: true) { _, now in
            if now, !isKnown { known = known.isEmpty ? about : known + "," + about }
        }
    }
}

// MARK: A title

struct VideoTitlePanel: View {
    @ObservedObject var model: VideoEditorModel
    let title: VideoTitle

    private func bind<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoTitle, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.editTitle(title.id, key) { set(&$0, v) } })
    }

    var body: some View {
        VideoSection("Text") {
            TextField("Text", text: bind("text", title.text) { $0.text = $1 }, axis: .vertical).lineLimit(1...5).textFieldStyle(.roundedBorder)
            VideoChoice("Style", bind("style", title.style) { $0.style = $1 }, name: \.label)
            VideoChoice("Font", bind("font", title.font ?? "") { $0.font = $1.isEmpty ? nil : $1 }, Self.fonts, first: ("", "The style's own"))
            VideoSlider("Size", bind("scale", title.scale * 100) { $0.scale = $1 / 100 }, 30...400, reset: 100, format: VideoSlider.percent)
            VideoColourWell("Colour", bind("colour", title.colour) { $0.colour = $1 })
        }
        VideoSection("Movement and time") {
            VideoChoice("Comes in", bind("move", title.move) { $0.move = $1 }, name: \.label)
            VideoSlider("Shown for", bind("duration", title.duration) { $0.duration = $1 }, 0.5...20, reset: 3, format: VideoSlider.seconds)
            VideoTip("Drag the title in the picture to move it, its corner to resize it, and its ends on the timeline to change when it shows.", about: "title",
                     used: title.scale != 1)
        }
    }

    private static let fonts: [(String, String)] = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.map { ($0, $0) }
}

/** A colour kept as `#RRGGBB`. */
struct VideoColourWell: View {
    let label: String
    let value: Binding<String>

    init(_ label: String, _ value: Binding<String>) {
        self.label = label
        self.value = value
    }

    var body: some View {
        ColorPicker(label, selection: Binding(
            get: {
                let c = VideoText.colour(value.wrappedValue)
                return Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
            },
            set: { new in
                guard let c = NSColor(new).usingColorSpace(.sRGB) else { return }
                value.wrappedValue = VideoText.hex(SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)))
            }), supportsOpacity: false)
    }
}

// MARK: Something above the video

struct VideoOverlayPanel: View {
    @ObservedObject var model: VideoEditorModel
    let overlay: VideoOverlay

    private func bind<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoOverlay, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.editOverlay(overlay.id, key) { set(&$0, v) } })
    }

    var body: some View {
        if let light = overlay.light {
            VideoSection("Light") {
                VideoChoice("Kind", bind("light", light) { $0.light = $1 }, name: \.label)
                Button("Another One") { model.editOverlay(overlay.id) { $0.seed = Int.random(in: 1...9999) } }.controlSize(.small)
                strength
                VideoSlider("Lasts", bind("length", overlay.clip.sourceOut) { $0.clip.sourceOut = $1; $0.fade = $1 / 2 }, 0.3...6, reset: 1.2,
                            format: VideoSlider.seconds)
                VideoHint("It swells and fades over its length. Lay it over a cut to hide the cut.")
            }
        } else {
            VideoSection("Picture") {
                VideoSlider("Size", Binding(get: { overlay.place.width * 100 }, set: { v in
                    model.edit("place-\(overlay.id)") { p in
                        var place = overlay.place
                        place.width = v / 100
                        p.setPlace(overlay.id, in: model.versionID, place)
                    }
                }), 3...150, reset: 35, format: VideoSlider.percent)
                strength
                VideoChoice("Blend", bind("blend", overlay.blend) { $0.blend = $1 }, name: \.label)
                VideoSlider("Fades over", bind("fade", overlay.fade) { $0.fade = $1 }, 0...3, reset: 0.2, format: VideoSlider.seconds)
                if overlay.clip.isPhoto {
                    VideoSlider("Shown for", bind("length", overlay.clip.sourceOut) { $0.clip.sourceOut = $1 }, 0.5...60, reset: 3, format: VideoSlider.seconds)
                } else {
                    VideoSlider("Its sound", bind("volume", overlay.clip.volume * 100) { $0.clip.volume = $1 / 100 }, 0...150, reset: 0) {
                        $0 == 0 ? "Muted" : VideoSlider.percent($0)
                    }
                }
                VideoRow {
                    Button("Corner") { corner() }.help("Into the next corner of the frame")
                    Button("Move Between the Clips") { model.dropSelected() }
                }
                .controlSize(.small)
            }
            if !overlay.clip.isPhoto {
                VideoDenoiseSection(model: model, denoise: overlay.clip.denoise) { key, change in
                    model.editOverlay(overlay.id, key) { change(&$0.clip.denoise) }
                }
            }
            VideoCoversSection(model: model, clip: overlay.clip, above: true)
        }
    }

    private var strength: some View {
        VideoSlider(overlay.light == nil ? "Opacity" : "Strength", bind("opacity", overlay.opacity * 100) { $0.opacity = $1 / 100 }, 0...100, reset: 100,
                    format: VideoSlider.percent)
    }

    /** Clockwise from corner to corner, a twentieth of the short side from the edges. */
    private func corner() {
        guard let s = model.pictureSize(overlay.clip) else { return }
        let w = Double(model.shown.width), h = Double(model.shown.height), m = min(w, h) * 0.05
        let bw = overlay.place.width, bh = bw * w / h * s.height / max(1, s.width)
        let x0 = m / w + bw / 2, y0 = m / h + bh / 2
        let corners = [(1 - x0, y0), (1 - x0, 1 - y0), (x0, 1 - y0), (x0, y0)]
        let now = corners.firstIndex { abs($0.0 - overlay.place.x) < 0.01 && abs($0.1 - overlay.place.y) < 0.01 } ?? -1
        let next = corners[(now + 1) % 4]
        model.edit { $0.setPlace(overlay.id, in: model.versionID, VideoPlace(x: next.0, y: next.1, width: bw)) }
    }
}

// MARK: A sound

struct VideoSoundPanel: View {
    @ObservedObject var model: VideoEditorModel
    let sound: VideoAudio

    private func bind<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoAudio, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.editAudio(sound.id, key) { set(&$0, v) } })
    }

    var body: some View {
        VideoSection("Sound") {
            Picker("It is", selection: bind("voice", sound.isVoice) { $0.isVoice = $1; if $1 { $0.loop = false; $0.duck = 1 } }) {
                Text("Music").tag(false)
                Text("Voice-over").tag(true)
            }
            .pickerStyle(.segmented).neutralSegments()
            VideoSlider("Volume", bind("volume", sound.volume * 100) { $0.volume = $1 / 100 }, 0...150, reset: 100, format: VideoSlider.percent)
            VideoSlider("Fade in", bind("fade-in", sound.fadeIn) { $0.fadeIn = $1 }, 0...10, reset: 0, format: VideoSlider.seconds)
            VideoSlider("Fade out", bind("fade-out", sound.fadeOut) { $0.fadeOut = $1 }, 0...10, reset: sound.isVoice ? 0 : 2, format: VideoSlider.seconds)
            if !sound.isVoice {
                VideoSlider("While someone speaks", bind("duck", sound.duck * 100) { $0.duck = $1 / 100 }, 0...100, reset: 100) {
                    $0 >= 100 ? "As loud" : VideoSlider.percent($0)
                }
                Toggle("Repeat to the end", isOn: bind("loop", sound.loop) { $0.loop = $1 })
                VideoRow {
                    Button("Markers on the Beats") { model.markBeats() }
                        .disabled(model.beatTimes.isEmpty)
                    Button("Align Cuts to Beat") { model.alignCutsToBeat(using: sound.id) }
                        .disabled(!model.canAlignBeats(for: sound))
                        .help(model.alignBeatsHelp(for: sound))
                }
                .controlSize(.small)
                if model.beats[sound.path]?.isEmpty == true { VideoHint("No beats were found in this track.") }
                VideoHint("The music only goes down where speech is heard in the clips or the voice-over.")
            }
            VideoTip("Drag it on the timeline to move it, its ends to trim it.", about: "sound", used: sound.start > 0 || sound.length != nil)
        }
    }
}

// MARK: Captions

struct VideoCaptionPanel: View {
    @ObservedObject var model: VideoEditorModel
    @AppStorage("desktop.video.captionLanguage") private var language = "uk"

    private var listed: Bool { model.captionsListed }
    private var s: VideoCaptionSettings { model.shown.captions }

    private func bind<T>(_ key: String, _ now: T, _ set: @escaping (inout VideoCaptionSettings, T) -> Void) -> Binding<T> {
        Binding(get: { now }, set: { v in model.edit("captions-" + key) { set(&$0.captions, v) } })
    }

    var body: some View {
        let captions = model.captions
        VideoSection("Captions") {
            VideoChoice("Spoken language", $language, [("uk", "Ukrainian"), ("en", "English"), ("", "Find out")])
            VideoRow {
                Button(captions.isEmpty ? "Write Captions" : "Write Missing Ones") { model.makeCaptions(language: language.isEmpty ? nil : language) }
                    .disabled(model.captioner == nil || model.shown.clips.isEmpty)
                if !captions.isEmpty {
                    Button("Write All Again") { model.makeCaptions(language: language.isEmpty ? nil : language, again: true) }
                        .help("Your corrections are replaced")
                }
            }
            .controlSize(.small)
            if captions.isEmpty {
                VideoHint("The speech is written down on this Mac; the sound goes nowhere. The first time, a speech model of about 0.6 GB is downloaded.")
            } else {
                Toggle("Show them in the picture", isOn: bind("burn", s.burnIn) { $0.burnIn = $1 })
                if s.burnIn {
                    VideoChoice("Style", bind("style", s.style) { $0.style = $1 }, name: \.label)
                    Toggle("Colour the word being said", isOn: bind("highlight", s.highlight) { $0.highlight = $1 })
                    VideoSlider("Size", bind("scale", s.scale * 100) { $0.scale = $1 / 100 }, 50...200, reset: 100, format: VideoSlider.percent)
                    VideoTip("Drag the captions up or down in the picture.", about: "captions", used: s.y != VideoCaptionSettings.wideY && s.y != VideoCaptionSettings.uprightY)
                }
                VideoRow {
                    Button("Save SRT…") { model.saveCaptions(vtt: false) }
                    Button("Save VTT…") { model.saveCaptions(vtt: true) }
                }
                .controlSize(.small)
                Button(listed ? "Hide the Text" : "Correct the Text (\(captions.count))") { model.captionsListed.toggle() }.controlSize(.small)
                if listed {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(captions) { c in VideoCaptionRow(model: model, caption: c) }
                    }
                }
            }
        }
    }
}

/** One caption's text; Return writes the correction into what was said, so every version has it. */
struct VideoCaptionRow: View {
    @ObservedObject var model: VideoEditorModel
    let caption: VideoCaption
    @State private var text = ""
    @FocusState private var focused: Bool

    private var now: String { caption.lines.joined(separator: " ") }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Button(String(VideoEditBar.clock(caption.from).dropLast(3))) { model.seek(to: caption.from + 0.02) }
                .buttonStyle(.borderless).font(.system(.caption, design: .monospaced)).help("Go there")
            TextField("", text: $text, axis: .vertical).textFieldStyle(.plain).font(.callout).focused($focused)
                .onSubmit(write)
                .onChange(of: focused) { _, on in if on { model.seek(to: caption.from + 0.02) } else { write() } }
        }
        .onAppear { text = now }
        .onChange(of: now) { _, new in if !focused { text = new } }
        .onChange(of: model.captionWanted, initial: true) { _, at in
            guard let at, abs(at - caption.from) < 0.001 else { return }
            // Once the panel shows it.
            Task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                focused = true
                model.captionWanted = nil
            }
        }
        .id(Self.place(caption.from))
    }

    static func place(_ from: Double) -> String { "caption-\(from)" }

    private func write() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed != now { model.correct(caption, typed) }
    }
}

// MARK: Scopes

/** Histogram and waveform of the picture the preview shows, read about ten times a second. */
struct VideoScopes: View {
    let tap: VideoScopeTap
    @State private var levels: VideoLevels?

    var body: some View {
        VStack(spacing: 6) {
            HistogramView(histogram: levels?.histogram).frame(height: 64)
            ZStack {
                Color.black.opacity(0.45)
                if let w = levels?.waveform { Image(decorative: w, scale: 1).resizable().interpolation(.medium) }
                VStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { _ in
                        Spacer()
                        Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                    }
                    Spacer()
                }
            }
            .frame(height: 90).clipShape(RoundedRectangle(cornerRadius: 6))
            .help("Brightness from bottom (black) to top (white), left to right as in the picture")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Histogram and waveform")
        .task {
            while !Task.isCancelled {
                if let frame = tap.take() {
                    let read = await Task.detached(priority: .utility) { VideoLevels(frame) }.value
                    levels = read ?? levels
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }
}

struct VideoLevels: @unchecked Sendable {
    let histogram: Histogram
    let waveform: CGImage?

    /** From a drawn 8-bit BGRA frame, every few pixels of it. */
    init?(_ frame: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
        let step = max(1, max(w, h) / 480), sw = w / step, sh = h / step
        guard sw > 0, sh > 0 else { return nil }
        var small = [UInt8](repeating: 255, count: sw * sh * 4)
        let columns = 256, rows = 100
        var count = [Int32](repeating: 0, count: columns * rows)
        for y in 0..<sh {
            let line = base.advanced(by: y * step * row).assumingMemoryBound(to: UInt8.self)
            for x in 0..<sw {
                let i = x * step * 4, o = (y * sw + x) * 4
                let r = line[i + 2], g = line[i + 1], b = line[i]
                small[o] = r
                small[o + 1] = g
                small[o + 2] = b
                let luma = (Int(r) * 2126 + Int(g) * 7152 + Int(b) * 722) / 10_000
                count[(rows - 1 - luma * (rows - 1) / 255) * columns + x * columns / sw] += 1
            }
        }
        histogram = small.withUnsafeBytes { Histogram(pixels: $0, width: sw, height: sh, bytesPerRow: sw * 4) }
        // How many pixels of a column have a brightness, against an even spread, as opacity.
        let even = Double(sw * sh) / Double(columns * rows)
        var image = [UInt8](repeating: 0, count: columns * rows * 4)
        for i in count.indices where count[i] > 0 {
            let v = UInt8(min(235, 60 + 60 * Double(count[i]) / max(0.5, even)))
            for k in 0..<4 { image[i * 4 + k] = v }
        }
        waveform = image.withUnsafeMutableBytes { raw -> CGImage? in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            return CGContext(data: raw.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }
}

// MARK: Looks on the clip's own picture

/**
 * The look: every one of them on the clip's own picture, at full strength and with the clip's light and colour, so that it is
 * seen before it is chosen.
 */
struct VideoLooks: View {
    @ObservedObject var model: VideoEditorModel
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared
    let clip: VideoClip
    @State private var frame: CVPixelBuffer?
    @State private var films = false
    /** The picture looks like a flat recording that nobody said it is. */
    @State private var flat = false

    var body: some View {
        let g = clip.grade, chosen = g.kind == .look || g.kind == .film
        VideoColumn(spacing: 10) {
            if flat, g.source == .auto { question }
            FittedSegments("Looks", [(false, "Looks"), (true, "Film stocks")], selection: films) { films = $0 }.frame(height: 24)
            VideoSlider("Strength", Binding(get: { g.strength * 100 }, set: { v in model.editSelected("strength") { $0.grade.strength = v / 100 } }), 0...100, reset: 100,
                        format: VideoSlider.number)
                .disabled(!chosen).opacity(chosen ? 1 : 0.4)
            VideoRow {
                Button("Onto All Clips") { model.applyGradeToAll() }.help("Give every clip this look, light and colour (each keeps how it was recorded)")
                Button("Copy") { model.copyGrade() }.help("Copy this clip's look and settings\(hotkey("video.copyLook"))")
                Button("Paste") { model.pasteGrade() }.disabled(model.copiedClip == nil).help("Paste the look\(hotkey("video.pasteLook")), or choose which settings\(hotkey("video.pasteSettings"))")
            }
            .controlSize(.small)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                cell("As recorded", .original, nil)
                cell("Plain", .plain, nil)
                if films {
                    ForEach(model.filmStocks, id: \.id) { s in cell(s.name, .film, s.id) }
                } else {
                    ForEach(model.looks, id: \.id) { l in cell(l.name, .look, l.id) }
                }
            }
        }
        .padding(.top, 4).padding(.bottom, 10)
        .task(id: clip.path) {
            films = clip.grade.kind == .film
            let i = model.shown.clips.firstIndex { $0.id == clip.id }
            let start = i.map { model.shown.starts[$0] } ?? 0
            let at = model.currentTime >= start && model.currentTime < start + clip.duration ? model.currentTime - start : clip.duration / 2
            frame = await model.ownFrame(clip, at: clip.sourceTime(at: at), longSide: 480)
            // Untagged log is taken for normal video, and every look on it comes out grey.
            if let frame, !clip.isPhoto, clip.grade.source == .auto, model.resolvedSource(clip) == .rec709 { flat = VideoColour.looksFlat(frame) }
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This looks like a flat (log) recording. What was it recorded as?").font(.callout).fixedSize(horizontal: false, vertical: true)
            VideoRow {
                Menu("Choose…") {
                    ForEach(VideoSourceFormat.allCases.filter { $0 != .auto && $0 != .rec709 }, id: \.self) { f in
                        Button(f.label) { model.editSelected { $0.grade.source = f } }
                    }
                }
                .fixedSize()
                Button("It Is Normal") { model.editSelected { $0.grade.source = .rec709 } }
            }
            .controlSize(.small)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
    }

    private func cell(_ name: String, _ kind: VideoLookKind, _ choice: String?) -> some View {
        let on = clip.grade.kind == kind && (choice == nil || clip.grade.choice == choice)
        var grade = clip.grade
        grade.kind = kind
        grade.choice = choice
        grade.strength = 1
        return Button {
            model.editSelected {
                $0.grade.kind = kind
                $0.grade.choice = choice
                if $0.grade.strength < 0.05 { $0.grade.strength = 1 }
            }
        } label: {
            VStack(spacing: 4) {
                VideoLookPicture(model: model, clip: clip, grade: grade, frame: frame)
                    .frame(height: 78).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? RawBoyColors.amber : .clear, lineWidth: 2))
                Text(name).font(.system(size: 12)).lineLimit(1).foregroundStyle(on ? Color.primary : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct VideoLookPicture: View {
    let model: VideoEditorModel
    let clip: VideoClip
    let grade: VideoGrade
    let frame: CVPixelBuffer?
    @State private var image: CGImage?

    /** What the picture is made from; a new one is made when any of it changes. */
    private struct Made: Equatable {
        let grade: VideoGrade
        let turns: Int
        let flip: Bool
        let there: Bool
    }

    var body: some View {
        // An overlay: a picture that fills would make the cell itself wider than its column.
        Color(white: 0.12)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .clipped()
            .task(id: Made(grade: grade, turns: clip.turns, flip: clip.flip, there: frame != nil)) {
                guard let frame else { return }
                // A slider under way: once it rests.
                if image != nil {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    if Task.isCancelled { return }
                }
                let made = await model.graded(frame, clip, grade, height: 160)
                if !Task.isCancelled { image = made }
            }
    }
}
