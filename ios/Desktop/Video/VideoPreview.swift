import AVKit
import RawBoyEngine
import SwiftUI

/** AVKit's player view without controls: the tools over it, the bar under it and the keys do that. */
struct VideoPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/** The video alone on the whole screen (F); Esc, F or a click ends it. */
@MainActor
final class VideoFullScreen {
    private final class Screen: NSWindow {
        var close_: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func mouseDown(with event: NSEvent) { close_() }
        override func cancelOperation(_ sender: Any?) { close_() }
    }

    private var window: Screen?
    private var before: NSApplication.PresentationOptions = []
    var isShown: Bool { window != nil }

    func toggle(_ player: AVPlayer) {
        if let w = window {
            window = nil
            w.orderOut(nil)
            NSApp.presentationOptions = before
            return
        }
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let w = Screen(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        w.contentView = view
        w.close_ = { [weak self] in self?.toggle(player) }
        window = w
        before = NSApp.presentationOptions
        NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
        w.setFrame(screen.frame, display: true)
        w.makeKeyAndOrderFront(nil)
    }
}

/**
 * The picture and what can be done on it: dragging and pinching frame the clip, titles, pictures, captions and covers are
 * moved where they are, and over it come the picture of an edge being trimmed, the choice of whom to follow or cover, and
 * notes on what is running or missing.
 */
struct VideoPreview: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        GeometryReader { geo in
            let r = Self.frame(model.shown, in: geo.size)
            ZStack(alignment: .topLeading) {
                Color(white: 0.07)
                if !model.shown.playing.clips.isEmpty {
                    ZStack {
                        VideoPlayerSurface(player: model.player)
                        VideoPreviewTools(model: model, clock: model.clock, size: r.size)
                    }
                    .frame(width: r.width, height: r.height)
                    .clipped()
                    .offset(x: r.minX, y: r.minY)
                }
                if let peek = model.peek {
                    // Exactly over the player's picture, which it stands in for.
                    Image(decorative: peek.image, scale: 1).resizable()
                        .overlay(alignment: .bottomLeading) { note(peek.note) }
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
                if model.picking != nil { VideoPickView(model: model) }
                if model.project.clips.isEmpty { VideoStartView(model: model) }
                VideoNotes(model: model)
            }
        }
        .clipped()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption.monospacedDigit()).padding(6).background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6)).padding(8)
    }

    /** Where the frame lies in a view of [size]. */
    static func frame(_ p: VideoProject, in size: CGSize) -> CGRect {
        let w = Double(max(1, p.width)), h = Double(max(1, p.height))
        let k = min(size.width / w, size.height / h)
        return CGRect(x: (size.width - w * k) / 2, y: (size.height - h * k) / 2, width: max(1, w * k), height: max(1, h * k))
    }
}

/** An empty project: how to begin. */
private struct VideoStartView: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Drop clips, photos or RAW takes here").font(.title3)
            HStack {
                Button("Add Clips…") { model.addClipsPanel() }
                Button("Open Project…") { model.openPanel() }
                Button("New Montage…") { model.showingMontage = true }
            }
            Text("MOV and MP4 (H.264, HEVC, ProRes), flat log and HLG clips, RawBoy Video takes (take.rbraw), photos; MKV, WebM, MPG and others through ffmpeg.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/** What is running, what was left by a crash, which files are missing. */
private struct VideoNotes: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let r = model.recovery {
                row {
                    Text("RawBoy ended before “\(r.name)” was saved.")
                    Button("Open It") { model.openRecovery() }
                    Button("Forget It") { model.forgetRecovery() }
                }
            }
            if !model.missing.isEmpty {
                row {
                    Text(model.missing.count == 1 ? "\((model.missing[0] as NSString).lastPathComponent) isn't where it was."
                        : "\(model.missing.count) files aren't where they were.")
                    Button("Locate…") { model.locatePanel() }
                }
            }
            if let busy = model.busy {
                row {
                    ProgressView().controlSize(.small)
                    Text(busy)
                    Button("Cancel") { model.cancelImport() }
                }
            }
            ForEach(model.works) { w in
                row {
                    ProgressView(value: w.progress).frame(width: 60)
                    Text(w.name).lineLimit(1)
                    Button("Cancel") { w.work.cancel() }
                }
            }
            if model.recordingFrom != nil { VideoRecordingNote(model: model) }
        }
        .controlSize(.small)
        .font(.caption)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8, content: content).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 6))
    }
}

/** The microphone's level while a voice-over is recorded. */
private struct VideoRecordingNote: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                Text("Recording")
                ProgressView(value: min(1, model.recorder.level)).frame(width: 90)
                Button("Stop") { model.toggleVoiceOver() }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/**
 * Choosing whom to follow or what to cover: the clip's whole picture (its frame may crop the very person to pick), people
 * and faces outlined; a click takes one, a drag draws a box around anything else.
 */
struct VideoPickView: View {
    @ObservedObject var model: VideoEditorModel
    @State private var drawn: CGRect?

    var body: some View {
        GeometryReader { geo in
            let size = model.pickPicture.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 16, height: 9)
            let k = min(geo.size.width / size.width, geo.size.height / size.height)
            let w = size.width * k, h = size.height * k
            ZStack {
                Color.black
                ZStack(alignment: .topLeading) {
                    if let p = model.pickPicture { Image(decorative: p, scale: 1).resizable() } else { ProgressView().frame(width: w, height: h) }
                    ForEach(model.found) { f in
                        RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white, lineWidth: 2)
                            .shadow(color: .black, radius: 1)
                            .frame(width: f.rect.w * w, height: f.rect.h * h)
                            .contentShape(Rectangle())
                            .onTapGesture { model.picked(f.rect, f.subject) }
                            .help(f.subject.label)
                            .accessibilityLabel(f.subject.label).accessibilityAddTraits(.isButton)
                            .offset(x: f.rect.x * w, y: f.rect.y * h)
                    }
                    if let d = drawn {
                        Rectangle().strokeBorder(RawBoyColors.amber, lineWidth: 2).frame(width: d.width, height: d.height).offset(x: d.minX, y: d.minY)
                    }
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6)
                    .onChanged { g in drawn = Self.box(g.startLocation, g.location, w, h) }
                    .onEnded { g in
                        drawn = nil
                        let b = Self.box(g.startLocation, g.location, w, h)
                        if b.width > 8, b.height > 8 { model.picked(VideoRect(x: b.minX / w, y: b.minY / h, w: b.width / w, h: b.height / h), .thing) }
                    })
                HStack {
                    Text(model.picking == .follow ? "Click who to follow, or draw a box around it" : "Click what to cover, or draw a box around it")
                    Button("Cancel") { model.picking = nil }.controlSize(.small)
                }
                .padding(8)
                .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 6))
                .padding(10)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }

    private static func box(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).intersection(CGRect(x: 0, y: 0, width: w, height: h))
    }
}

/** The handles over the picture, exactly as large as the frame. */
struct VideoPreviewTools: View {
    @ObservedObject var model: VideoEditorModel
    @ObservedObject var clock: VideoClock
    let size: CGSize

    /** What the drag under way began on. */
    private enum Grip {
        case picture(UUID, VideoPlacement, follows: Bool, at: Double)
        case none
    }

    @State private var grip: Grip?
    @State private var zoomFrom: Double?
    @State private var middleX = false
    @State private var middleY = false
    @FocusState private var typing: Bool

    private var p: VideoProject { model.shown }
    private var t: Double { clock.time }
    private var w: Double { size.width }
    private var h: Double { size.height }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { model.selected = model.clipAtPlayhead?.id }
                .gesture(framing)
                .simultaneousGesture(pinch)
                .accessibilityLabel("Preview").accessibilityHint("Drag to frame the clip, pinch to zoom")
            if model.player.rate == 0 || model.isDragging { items }
            if middleX { Rectangle().fill(Color.white.opacity(0.7)).frame(width: 1, height: h).offset(x: w / 2).allowsHitTesting(false) }
            if middleY { Rectangle().fill(Color.white.opacity(0.7)).frame(width: w, height: 1).offset(y: h / 2).allowsHitTesting(false) }
            safeArea
            if model.aids.divider > 0 { divider }
        }
        .frame(width: w, height: h)
        .coordinateSpace(name: "frame")
        .contextMenu {
            Button("Fit the Frame Again") { model.frameSelected { $0.crop = .full } }.disabled(model.selectedClip == nil)
            Button("Follow Someone…") { model.startPicking(.follow) }.disabled(model.selectedClip?.isPhoto != false)
            Menu("Cover…") {
                ForEach(VideoCoverKind.allCases, id: \.self) { k in Button(k.label) { model.startPicking(.cover(k)) } }
                Divider()
                ForEach(VideoBodySearch.allCases, id: \.self) { s in
                    Button("Find \(s.label)") { if let id = model.selected { model.coverFound(s, in: id) } }
                }
            }
            .disabled(model.selectedClip.map { $0.covers.count >= VideoCover.most } ?? true)
            Divider()
            Button("Save This Frame…") { model.grabFrame() }
        }
    }

    // MARK: The picture

    /** The selected clip where the playhead is in it, else the clip under the playhead. */
    private var framed: (clip: VideoClip, start: Double)? {
        let starts = p.starts
        if let i = model.selectedIndex, !p.clips[i].hidden, t >= starts[i] - 0.01, t <= starts[i] + p.clips[i].duration + 0.01 { return (p.clips[i], starts[i]) }
        return p.locate(t).map { (p.clips[$0.index], starts[$0.index]) }
    }

    private func placement(_ clip: VideoClip, _ start: Double) -> VideoPlacement {
        VideoTimeline.layer(clip, p, model.material, track: 1, start: start).placement(at: t, outW: Double(p.width), outH: Double(p.height))
    }

    private var framing: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("frame"))
            .onChanged { g in
                if grip == nil {
                    guard let (clip, start) = framed, !(clip.isPhoto && clip.motion != nil) else {
                        grip = Grip.none
                        return
                    }
                    model.pause()
                    model.selected = clip.id
                    grip = .picture(clip.id, placement(clip, start), follows: clip.followOn && clip.follow != nil, at: clip.sourceTime(at: t - start))
                    model.beginDrag()
                }
                guard case .picture(let id, let place, let follows, let at) = grip else { return }
                let s = place.source
                let dx = -g.translation.width / (place.frame.w * w) * s.w, dy = -g.translation.height / (place.frame.h * h) * s.h
                model.drag(live: true) { p in
                    if follows, let i = p.clips.firstIndex(where: { $0.id == id }) {
                        // The path is smoothed after this, so the correction has to reach further than the smoothing.
                        p.clips[i].follow?.nudge(at: at, dx: dx, dy: dy, reach: 2)
                    } else {
                        p.setFraming(id, in: model.versionID) { f in
                            f.crop.centerX = min(1 - s.w / 2, max(s.w / 2, s.midX + dx))
                            f.crop.centerY = min(1 - s.h / 2, max(s.h / 2, s.midY + dy))
                        }
                    }
                }
            }
            .onEnded { _ in
                if case .picture = grip { model.endDrag() }
                grip = nil
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { g in
                if zoomFrom == nil {
                    guard let (clip, _) = framed else { return }
                    model.selected = clip.id
                    zoomFrom = clip.crop.zoom
                    model.beginDrag()
                }
                guard let from = zoomFrom, let id = model.selected else { return }
                model.drag(live: true) { $0.setFraming(id, in: model.versionID) { $0.crop.zoom = min(4, max(1, from * g.magnification)) } }
            }
            .onEnded { _ in
                if zoomFrom != nil { model.endDrag() }
                zoomFrom = nil
            }
    }

    // MARK: Things on the picture

    @ViewBuilder
    private var items: some View {
        if let (clip, start) = framed, clip.id == model.selected, p.coversShown, !clip.covers.isEmpty {
            let place = placement(clip, start), at = clip.sourceTime(at: t - start)
            ForEach(clip.covers) { c in
                if let b = c.at(at), !b.isAbsent {
                    cover(clip, c, b, place, at)
                }
            }
        }
        ForEach(p.overlays.filter { $0.light == nil && !$0.hidden && t >= $0.start - 0.01 && t <= $0.start + $0.duration + 0.01 }) { o in
            if let s = model.pictureSize(o.clip) {
                let bw = o.place.width * w
                VideoBox(rect: rect(o.place, bw, bw * s.height / max(1, s.width)), selected: o.id == model.selected, name: o.clip.name,
                         tap: { model.selected = o.id }, double: {},
                         move: { move(o.id, o.place, $0, $1) },
                         scale: { k, done in resize(done) { model.drag(live: true) { p in
                             // [p] is the project as the drag began.
                             guard var q = p.applied(model.versionID).overlays.first(where: { $0.id == o.id })?.place else { return }
                             q.width = min(2, max(0.03, q.width * k))
                             p.setPlace(o.id, in: model.versionID, q)
                         } } })
            }
        }
        ForEach(p.titles.filter { !$0.hidden && t >= $0.start - 0.01 && t <= $0.start + $0.duration + 0.01 }) { title in
            let s = measure(title)
            let r = rect(title.place, s.width, s.height)
            if model.typingTitle == title.id {
                editor(title, r)
            } else {
                VideoBox(rect: r, selected: title.id == model.selected, name: title.text,
                         tap: { model.selected = title.id }, double: { model.typingTitle = title.id },
                         move: { move(title.id, title.place, $0, $1) },
                         scale: { k, done in resize(done) { model.drag(live: true) { p in
                             guard let i = p.titles.firstIndex(where: { $0.id == title.id }) else { return }
                             p.titles[i].scale = min(6, max(0.3, p.titles[i].scale * k))
                         } } })
            }
        }
        if p.captions.burnIn, let c = model.captions.first(where: { t >= $0.from && t < $0.to }) { caption(c) }
    }

    private func rect(_ place: VideoPlace, _ bw: Double, _ bh: Double) -> CGRect {
        CGRect(x: place.x * w - bw / 2, y: place.y * h - bh / 2, width: max(8, bw), height: max(8, bh))
    }

    private func measure(_ title: VideoTitle) -> CGSize {
        guard let r = VideoGradeRenderer.shared,
              let pic = VideoText.title(title, letters: title.text.count, width: Double(p.width), height: Double(p.height), renderer: r)
        else { return CGSize(width: 120, height: 30) }
        return CGSize(width: pic.width * w, height: pic.height * h)
    }

    /** Moves [id] from [place] by [by]; the middle of the frame holds it. */
    private func move(_ id: UUID, _ place: VideoPlace, _ by: CGSize?, _ done: Bool) {
        if done {
            model.endDrag()
            middleX = false
            middleY = false
            return
        }
        guard let by else { return }
        if !model.isDragging {
            model.pause()
            model.selected = id
            model.beginDrag()
        }
        let was = model.beforeDrag.applied(model.versionID)
        guard var q = was.titles.first(where: { $0.id == id })?.place ?? was.overlays.first(where: { $0.id == id })?.place else { return }
        q.x += by.width / w
        q.y += by.height / h
        middleX = model.snapping && abs(q.x - 0.5) * w < 6
        middleY = model.snapping && abs(q.y - 0.5) * h < 6
        if middleX { q.x = 0.5 }
        if middleY { q.y = 0.5 }
        model.drag(live: true) { $0.setPlace(id, in: model.versionID, q) }
    }

    private func resize(_ done: Bool, _ change: () -> Void) {
        if done { return model.endDrag() }
        model.beginDrag()
        change()
    }

    private func editor(_ title: VideoTitle, _ r: CGRect) -> some View {
        let bw: CGFloat = min(w, max(260, r.width + 40))
        let bh: CGFloat = min(h, max(70, r.height + 30))
        let x: CGFloat = min(max(0, r.midX - bw / 2), w - bw)
        let y: CGFloat = min(max(0, r.midY - bh / 2), max(0, h - bh - 24))
        let text = Binding<String>(get: { title.text }, set: { v in model.editTitle(title.id, "text") { $0.text = v } })
        return VStack(alignment: .trailing, spacing: 4) {
            TextEditor(text: text)
                .font(.system(size: 16)).scrollContentBackground(.hidden).focused($typing)
                .onExitCommand { model.typingTitle = nil }
            Button("Done") { model.typingTitle = nil }.controlSize(.small).keyboardShortcut(.return, modifiers: .command)
        }
        .padding(8)
        .frame(width: bw, height: bh + 24)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(RawBoyColors.amber))
        .offset(x: x, y: y)
        .onAppear { typing = true }
    }

    /** The captions move up and down together. */
    @ViewBuilder
    private func caption(_ c: VideoCaption) -> some View {
        if let r = VideoGradeRenderer.shared,
           let pic = VideoText.caption(c, word: nil, settings: p.captions, width: Double(p.width), height: Double(p.height), renderer: r) {
            VideoBox(rect: rect(VideoPlace(x: 0.5, y: p.captions.y, width: 0), pic.width * w, pic.height * h), selected: false, name: "Captions",
                     tap: {}, double: {},
                     move: { by, done in
                         if done { return model.endDrag() }
                         guard let by else { return }
                         model.beginDrag()
                         let y = min(0.97, max(0.03, model.beforeDrag.applied(model.versionID).captions.y + by.height / h))
                         model.drag(live: true) { $0.setCaptionY(y, in: model.versionID) }
                     }, scale: nil)
        }
    }

    private func cover(_ clip: VideoClip, _ c: VideoCover, _ b: VideoTrackPoint, _ place: VideoPlacement, _ at: Double) -> some View {
        let s = place.source, f = place.frame
        func x(_ v: Double) -> Double { (f.x + (v - s.x) / s.w * f.w) * w }
        func y(_ v: Double) -> Double { (f.y + (v - s.y) / s.h * f.h) * h }
        let bw = b.w * c.size / s.w * f.w * w, bh = b.h * c.size / s.h * f.h * h
        // As long on the screen whatever the clip's speed.
        let reach = VideoCoverChange.seconds * clip.rate(ofSource: at)
        return VideoBox(rect: CGRect(x: x(b.x) - bw / 2, y: y(b.y) - bh / 2, width: bw, height: bh), selected: true, name: c.kind.label, round: true,
                        tap: {}, double: {},
                        move: { by, done in
                            if done { return model.endDrag() }
                            guard let by else { return }
                            model.beginDrag()
                            let dx = by.width / (f.w * w) * s.w, dy = by.height / (f.h * h) * s.h
                            model.drag(live: true) { p in
                                p.changeCover(clip.id, c.id) { $0.change(at: at, dx: dx, dy: dy, reach: reach) }
                            }
                        },
                        scale: { k, done in resize(done) { model.drag(live: true) { p in
                            p.changeCover(clip.id, c.id) { $0.change(at: at, scale: k, reach: reach) }
                        } } })
            .contextMenu {
                if c.change(at: at).weight > 0 { Button("Undo My Changes Here") { model.editCover(clip.id, c.id) { $0.unchange(at: at) } } }
                if c.track.isBroken { Button("Remove Only Here") { model.editCover(clip.id, c.id) { $0.track = $0.track.without(stretchAt: at) } } }
                Button("Remove This Cover") { model.removeCover(clip.id, c.id) }
            }
    }

    // MARK: Aids

    @ViewBuilder
    private var safeArea: some View {
        if let site = VideoDestination.all.first(where: { $0.id == model.safeAreaOf }), let s = site.safe {
            ZStack(alignment: .topLeading) {
                Path { q in
                    q.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                    q.addRect(CGRect(x: s.left * w, y: s.top * h, width: (1 - s.left - s.right) * w, height: (1 - s.top - s.bottom) * h))
                }
                .fill(Color.black.opacity(0.4), style: FillStyle(eoFill: true))
                Text("\(site.name) draws over the dark part").font(.caption2).foregroundStyle(.white)
                    .padding(4).offset(x: s.left * w, y: max(0, s.top * h - 20))
            }
            .allowsHitTesting(false)
        }
    }

    private var divider: some View {
        let x = model.aids.divider * w
        return ZStack {
            Rectangle().fill(Color.white).frame(width: 1.5, height: h)
            Circle().fill(Color.white).frame(width: 14, height: 14).shadow(radius: 1)
        }
        .frame(width: 24, height: h)
        .contentShape(Rectangle())
        .offset(x: x - 12)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("frame")).onChanged { g in model.aids.divider = min(1, max(0.002, g.location.x / w)) })
        .help("Left: the clip as recorded. Right: with its grade")
    }
}

/** A thing on the picture: click to select, drag to move, its corner to resize. */
private struct VideoBox: View {
    let rect: CGRect
    let selected: Bool
    let name: String
    var round = false
    let tap: () -> Void
    let double: () -> Void
    /** The way dragged so far (nil at the end), and whether that was all. */
    let move: (CGSize?, Bool) -> Void
    /** The size against the start of the drag, and whether that was all. */
    let scale: ((Double, Bool) -> Void)?
    @State private var hovering = false
    @State private var from: CGFloat?
    @State private var middle = CGPoint.zero

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if round {
                    Ellipse().strokeBorder(line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                } else {
                    Rectangle().strokeBorder(line, lineWidth: 1.5)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: double)
            .onTapGesture(perform: tap)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("frame"))
                .onChanged { move($0.translation, false) }
                .onEnded { _ in move(nil, true) })
            .onHover { hovering = $0 }
            if selected, let scale {
                Circle().fill(RawBoyColors.amber).frame(width: 11, height: 11)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.6)))
                    .padding(4).contentShape(Rectangle()).offset(x: 9, y: 9)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("frame"))
                        .onChanged { g in
                            // Against the middle, which stays where it is.
                            if from == nil {
                                from = max(6, hypot(g.startLocation.x - rect.midX, g.startLocation.y - rect.midY))
                                middle = CGPoint(x: rect.midX, y: rect.midY)
                            }
                            scale(hypot(g.location.x - middle.x, g.location.y - middle.y) / (from ?? 6), false)
                        }
                        .onEnded { _ in
                            from = nil
                            scale(1, true)
                        })
            }
        }
        .offset(x: rect.minX, y: rect.minY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tap() }
    }

    private var line: Color { selected ? RawBoyColors.amber : hovering ? .white.opacity(0.8) : .clear }
}
