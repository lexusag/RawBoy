import AppKit
import Combine
import RawBoyEngine
import SwiftUI
import UniformTypeIdentifiers

/** The timeline (see [VideoTimelineCanvas]) in a scroll view. */
struct VideoTimelineStrip: NSViewRepresentable {
    @ObservedObject var model: VideoEditorModel

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = VideoTimelineScroll()
        let canvas = VideoTimelineCanvas(model: model)
        scroll.documentView = canvas
        canvas.watch(scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) { (scroll.documentView as? VideoTimelineCanvas)?.reload() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) { (scroll.documentView as? VideoTimelineCanvas)?.stop() }
}

/**
 * Scroll bars that stay while there is something to scroll to, whatever the Mac's own setting: the ones that fade away
 * can't be taken hold of with a mouse. The canvas says when they are needed.
 */
final class VideoTimelineScroll: NSScrollView {
    // A scroller lies or stands by the shape it is made with.
    private let acrossBar = VideoTimelineScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 15))
    private let downBar = VideoTimelineScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100))

    init() {
        super.init(frame: .zero)
        super.scrollerStyle = .legacy
        autohidesScrollers = false
        drawsBackground = true
        backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 1)
        contentView.postsBoundsChangedNotifications = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    /** AppKit sets the Mac's own style here again whenever that changes. */
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .legacy }
    }

    /** True when that changed something, and with it the room for the timeline. */
    func showBars(across: Bool, down: Bool) -> Bool {
        guard hasHorizontalScroller != across || hasVerticalScroller != down else { return false }
        if across { horizontalScroller = acrossBar }
        if down { verticalScroller = downBar }
        hasHorizontalScroller = across
        hasVerticalScroller = down
        tile()
        reflectScrolledClipView(contentView)
        return true
    }
}

/** A scroll bar in the timeline's own greys: always drawn, lighter while it is held. */
final class VideoTimelineScroller: NSScroller {
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        NSColor(calibratedWhite: 0.15, alpha: 1).setFill()
        bounds.fill()
    }

    override func drawKnob() {
        let r = rect(for: .knob).insetBy(dx: 3, dy: 3)
        guard r.width > 0, r.height > 0 else { return }
        NSColor(calibratedWhite: hitPart == .knob ? 0.62 : 0.45, alpha: 1).setFill()
        let round = min(r.width, r.height) / 2
        NSBezierPath(roundedRect: r, xRadius: round, yRadius: round).fill()
    }
}

/** Where everything on the timeline is, worked out from the project alone. */
struct VideoTimelineLayout {
    enum Kind: Equatable {
        case clip(Int), title, overlay, caption(Int), sound
    }

    struct Item: Identifiable {
        var id: UUID
        var kind: Kind
        var rect: CGRect
        var start: Double
        var end: Double
        var hidden = false
    }

    static let ruler: CGFloat = 34, above: CGFloat = 24, captions: CGFloat = 18, clip: CGFloat = 66, sound: CGFloat = 30, gap: CGFloat = 4
    /** Room before 0, so its edge can be grabbed. */
    static let lead: CGFloat = 14
    /** Room after the end, for the same reason. */
    static let tail: CGFloat = 40

    var items: [Item] = []
    var clipRow = CGRect.zero
    var height: CGFloat = 0
    var width: CGFloat = 0
    let pps: Double

    init(_ p: VideoProject, captions: [VideoCaption], pps: Double, soundLength: (VideoAudio) -> Double) {
        self.pps = pps
        let total = p.duration
        func x(_ t: Double) -> CGFloat { Self.lead + CGFloat(t * pps) }
        func rect(_ a: Double, _ b: Double, _ y: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x(a), y: y, width: max(2, x(b) - x(a)), height: h) }
        var y = Self.ruler + Self.gap
        // Titles and pictures share the rows above; the ones drawn last are on top, as in the picture.
        let spans = p.overlays.map { ($0.start, $0.start + $0.duration) } + p.titles.map { ($0.start, $0.start + $0.duration) }
        let rows = VideoDrag.rows(spans.map { (start: $0.0, end: $0.1) })
        let count = (rows.max() ?? -1) + 1
        for k in spans.indices {
            let title = k >= p.overlays.count
            let row = CGFloat(count - 1 - rows[k])
            let id = title ? p.titles[k - p.overlays.count].id : p.overlays[k].id
            items.append(Item(id: id, kind: title ? .title : .overlay, rect: rect(spans[k].0, spans[k].1, y + row * (Self.above + Self.gap), Self.above),
                              start: spans[k].0, end: spans[k].1, hidden: title ? p.titles[k - p.overlays.count].hidden : p.overlays[k].hidden))
        }
        y += CGFloat(count) * (Self.above + Self.gap)
        if !p.transcripts.isEmpty {
            for (i, c) in captions.enumerated() {
                items.append(Item(id: UUID(), kind: .caption(i), rect: rect(c.from, c.to, y, Self.captions), start: c.from, end: c.to, hidden: !p.captions.burnIn))
            }
            y += Self.captions + Self.gap
        }
        clipRow = CGRect(x: 0, y: y, width: x(total), height: Self.clip)
        let starts = p.starts
        for (i, c) in p.clips.enumerated() {
            // A clip left out takes no time; a tab at its place keeps it at hand.
            let r = c.hidden ? CGRect(x: x(starts[i]) - 7, y: y - 3, width: 14, height: 18) : rect(starts[i], starts[i] + c.duration, y, Self.clip)
            items.append(Item(id: c.id, kind: .clip(i), rect: r, start: starts[i], end: starts[i] + (c.hidden ? 0 : c.duration), hidden: c.hidden))
        }
        y += Self.clip + Self.gap
        for a in p.audio {
            let end = a.loop ? total : min(max(total, a.start + 0.2), a.start + soundLength(a))
            items.append(Item(id: a.id, kind: .sound, rect: rect(a.start, max(a.start + 0.05, end), y, Self.sound), start: a.start, end: end))
            y += Self.sound + Self.gap
        }
        height = y + 6
        width = max(x(total), items.map(\.rect.maxX).max() ?? 0) + Self.tail
    }

    func time(_ x: CGFloat) -> Double { max(0, Double(x - Self.lead) / pps) }

    /** The item at [p]; the one drawn on top wins. */
    func item(at p: CGPoint) -> Item? {
        items.last { $0.hidden && $0.rect.contains(p) } ?? items.last { $0.rect.contains(p) }
    }
}

/**
 * The timeline: a ruler with markers and the export range, rows for titles and pictures above the video, the captions, the
 * one row of clips that closes its own gaps, and the sounds. Everything is moved and trimmed by the mouse: an edge trims,
 * the middle moves, ⌥ slips a clip's content; edges stick to cuts, markers, beats and the playhead. Files drop between
 * clips, above them or (with ⌥) in a clip's place. Pinch or ⌘ and the wheel zoom.
 */
final class VideoTimelineCanvas: NSView {
    private enum Drag {
        case scrub
        case marker(Double)
        case trim(VideoTimelineLayout.Item, left: Bool)
        case move(VideoTimelineLayout.Item)
        case slip(VideoTimelineLayout.Item)
        /** An end pulled with ⌥: the clip keeps what it shows and changes its speed. */
        case stretch(VideoTimelineLayout.Item, left: Bool)
    }

    /** Where a dragged clip or file would go. */
    private enum Target: Equatable {
        case gap(Int, x: CGFloat)
        case above(Double)
        case replace(UUID)
    }

    let model: VideoEditorModel
    private(set) var layout: VideoTimelineLayout
    /** Points for a second; nil = the whole video fits. */
    private(set) var pps: Double?
    private var drag: Drag?
    private var from = CGPoint.zero
    private var moved = false
    /** The playhead when the drag began: edges stick to that place, not to the playhead that goes along with them. */
    private var playheadBefore = 0.0
    /** Where everything was drawn when the drag began. */
    private var before: VideoTimelineLayout?
    /** Seconds the clip whose start is being pulled is drawn later than it is, so its start stays under the mouse. */
    private var heldBack = 0.0
    /** Seconds the rest makes room for a first clip that gets longer at its start: there is nothing left of 0 to grow into. */
    private var pushed = 0.0
    private var target: Target?
    private var snapLine: Double?
    private var hint: String?
    private var pointer = CGPoint.zero
    private var subscriptions: Set<AnyCancellable> = []
    private let playhead = PlayheadView()
    fileprivate static let accent = NSColor(RawBoyColors.amber)

    init(model: VideoEditorModel) {
        self.model = model
        layout = VideoTimelineLayout(model.shown, captions: model.captions, pps: 50) { _ in 0 }
        super.init(frame: .zero)
        addSubview(playhead)
        registerForDraggedTypes([.fileURL])
        model.thumbs.onChange = { [weak self] in self?.needsDisplay = true }
        model.clock.$time.sink { [weak self] t in self?.playhead(to: t) }.store(in: &subscriptions)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Timeline")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func watch(_ scroll: NSScrollView) {
        NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: scroll)
            .sink { [weak self] _ in self?.reload() }.store(in: &subscriptions)
        scroll.postsFrameChangedNotifications = true
    }

    func stop() { subscriptions.removeAll() }

    // MARK: Layout

    private var visibleWidth: CGFloat { enclosingScrollView?.contentSize.width ?? 800 }
    private var fitting: Double { Double(max(100, visibleWidth - VideoTimelineLayout.lead - VideoTimelineLayout.tail)) / max(1, model.shown.duration) }
    /** The scale a drag began with: "the whole video fits" would otherwise zoom under the mouse as the video gets shorter. */
    private var dragScale: Double?
    var scale: Double { dragScale ?? pps ?? min(200, fitting) }

    func reload() {
        arrange()
        // A bar takes room, which can call for the other one, and changes the scale at which the whole video fits.
        if let scroll = enclosingScrollView as? VideoTimelineScroll {
            for _ in 0..<3 where scroll.showBars(across: layout.width > scroll.contentSize.width + 0.5, down: layout.height > scroll.contentSize.height + 0.5) {
                arrange()
            }
        }
        let size = NSSize(width: max(layout.width, (before?.width ?? 0) + CGFloat(pushed * scale), visibleWidth), height: max(layout.height, enclosingScrollView?.contentSize.height ?? 0))
        if frame.size != size { setFrameSize(size) }
        playhead(to: model.currentTime)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        model.timelineZoom = { [weak self] in self?.zoom(by: $0) }
    }

    private func arrange() {
        layout = VideoTimelineLayout(model.shown, captions: model.captions, pps: scale) { [model] in model.soundLength($0) }
    }

    /** Zooms by [factor] about [x] (the playhead when nil); nil factor = the whole video. */
    func zoom(by factor: Double?, about x: CGFloat? = nil) {
        guard let factor else {
            pps = nil
            return reload()
        }
        let clip = enclosingScrollView?.contentView
        let at = x ?? VideoTimelineLayout.lead + CGFloat(model.currentTime * scale)
        let t = Double(at - VideoTimelineLayout.lead) / scale
        let onScreen = at - (clip?.bounds.minX ?? 0)
        let next = min(1200, max(fitting, scale * factor))
        pps = next <= fitting * 1.001 ? nil : next
        reload()
        guard let clip else { return }
        let to = VideoTimelineLayout.lead + CGFloat(t * scale) - onScreen
        clip.scroll(to: NSPoint(x: min(max(0, to), max(0, frame.width - clip.bounds.width)), y: clip.bounds.minY))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private func playhead(to t: Double) {
        let x = VideoTimelineLayout.lead + CGFloat((t + heldBack) * scale)
        playhead.frame = NSRect(x: x - 6, y: 0, width: 12, height: bounds.height)
        guard model.player.rate != 0, let clip = enclosingScrollView?.contentView, !clip.bounds.isEmpty else { return }
        // While it plays the view turns the page.
        if x > clip.bounds.maxX - 20 || x < clip.bounds.minX {
            clip.scroll(to: NSPoint(x: min(max(0, x - 40), max(0, frame.width - clip.bounds.width)), y: clip.bounds.minY))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    /** The line and its handle; clicks go through to the timeline. */
    private final class PlayheadView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            VideoTimelineCanvas.accent.setFill()
            NSRect(x: 5, y: 8, width: 2, height: bounds.height).fill()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 0, y: 0))
            p.line(to: NSPoint(x: 12, y: 0))
            p.line(to: NSPoint(x: 6, y: 11))
            p.close()
            p.fill()
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.11, alpha: 1).setFill()
        dirtyRect.fill()
        drawRuler(dirtyRect)
        let p = model.shown
        if let id = pulledStart, let was = before?.items.first(where: { $0.id == id })?.rect, let i = layout.items.first(where: { $0.id == id }) {
            // What the pull has cut off so far; the row closes up when the mouse is let go.
            NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
            NSRect(x: was.minX, y: was.minY, width: max(0, shownRect(i).minX - was.minX), height: was.height).fill()
        }
        for i in layout.items where shownRect(i).insetBy(dx: -3, dy: -3).intersects(dirtyRect) { draw(i, p, dirtyRect) }
        // Its outline once more: in a transition the next clip lies over the selected one's end.
        if let i = layout.items.first(where: { $0.id == model.selected && !$0.hidden }) { outlineSelected(shownRect(i)) }
        if case .gap(_, let x) = target {
            Self.accent.setFill()
            NSRect(x: x - 2, y: layout.clipRow.minY - 3, width: 4, height: layout.clipRow.height + 6).fill()
        } else if case .above(let t) = target {
            Self.accent.setStroke()
            let r = NSBezierPath(roundedRect: NSRect(x: VideoTimelineLayout.lead + t * scale, y: VideoTimelineLayout.ruler + 2, width: 80, height: 20), xRadius: 4, yRadius: 4)
            r.lineWidth = 2
            r.stroke()
        }
        if let snapLine {
            NSColor.white.withAlphaComponent(0.7).setFill()
            NSRect(x: VideoTimelineLayout.lead + snapLine * scale - 0.5, y: 0, width: 1, height: bounds.height).fill()
        }
        if let hint {
            let s = NSAttributedString(string: hint, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
            let size = s.size()
            let visible = enclosingScrollView?.contentView.bounds ?? bounds
            let x = min(max(visible.minX + 4, pointer.x + 12), visible.maxX - size.width - 16)
            let r = NSRect(x: x, y: max(2, pointer.y - 30), width: size.width + 12, height: size.height + 6)
            NSColor(calibratedWhite: 0, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            s.draw(at: NSPoint(x: r.minX + 6, y: r.minY + 3))
        }
    }

    private func label(_ text: String, _ r: NSRect, size: CGFloat = 11, colour: NSColor = .white, weight: NSFont.Weight = .regular) {
        guard r.width > 12 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: colour, .paragraphStyle: style])
            .draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawRuler(_ dirty: NSRect) {
        let p = model.shown
        let h = VideoTimelineLayout.ruler
        NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
        NSRect(x: dirty.minX, y: 0, width: dirty.width, height: h).fill()
        if p.rangeIn != nil || p.rangeOut != nil {
            let r = p.exportRange
            Self.accent.withAlphaComponent(0.28).setFill()
            NSRect(x: VideoTimelineLayout.lead + r.start * scale, y: 0, width: max(2, (r.end - r.start) * scale), height: h).fill()
        }
        let step = VideoDrag.rulerStep(pps: scale)
        var t = max(0, (layout.time(dirty.minX) / step).rounded(.down) * step - step)
        while VideoTimelineLayout.lead + t * scale < dirty.maxX {
            let x = VideoTimelineLayout.lead + t * scale
            NSColor(calibratedWhite: 0.45, alpha: 1).setFill()
            NSRect(x: x, y: 3, width: 1, height: 11).fill()
            let m = Int(t) / 60, s = t - Double(m * 60)
            label(step < 1 ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s)), NSRect(x: x + 4, y: 2, width: 66, height: 13), size: 10,
                  colour: NSColor(calibratedWhite: 0.62, alpha: 1))
            t += step
        }
        for m in p.markers {
            let x = VideoTimelineLayout.lead + m.time * scale
            guard x > dirty.minX - 120, x < dirty.maxX + 4 else { continue }
            NSColor.white.setFill()
            NSRect(x: x - 1, y: 16, width: 2, height: h - 16).fill()
            if !m.name.isEmpty { label(m.name, NSRect(x: x + 4, y: 17, width: 110, height: 13), size: 10) }
        }
    }

    private func draw(_ i: VideoTimelineLayout.Item, _ p: VideoProject, _ dirty: NSRect) {
        let selected = i.id == model.selected
        let r = shownRect(i)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        switch i.kind {
        case .clip(let k):
            guard p.clips.indices.contains(k) else { return }
            if i.hidden {
                (selected ? Self.accent : NSColor(calibratedWhite: 0.4, alpha: 1)).setFill()
                shape.fill()
                NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?.draw(in: r.insetBy(dx: 1.5, dy: 4))
                return
            }
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            drawClip(p.clips[k], r, dirty)
            if k > 0, let t = p.clips[k].transition, p.overlap(k) > 0 {
                let w = p.overlap(k) * scale
                NSColor(calibratedWhite: 0, alpha: 0.45).setFill()
                let wedge = NSBezierPath()
                wedge.move(to: NSPoint(x: r.minX, y: r.minY))
                wedge.line(to: NSPoint(x: r.minX + w, y: r.minY))
                wedge.line(to: NSPoint(x: r.minX, y: r.maxY))
                wedge.close()
                wedge.fill()
                label(t.kind.label, NSRect(x: r.minX + 5, y: r.maxY - 32, width: max(w, 60), height: 12), size: 9)
            }
            NSGraphicsContext.restoreGraphicsState()
        case .title:
            guard let t = p.titles.first(where: { $0.id == i.id }) else { return }
            NSColor(calibratedWhite: i.hidden ? 0.2 : 0.34, alpha: 1).setFill()
            shape.fill()
            label("T  " + t.text.replacingOccurrences(of: "\n", with: " "), r.insetBy(dx: 7, dy: 5), colour: i.hidden ? .gray : .white)
        case .overlay:
            guard let o = p.overlays.first(where: { $0.id == i.id }) else { return }
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSColor(calibratedWhite: 0.26, alpha: 1).setFill()
            shape.fill()
            var x: CGFloat = 7
            if o.light == nil, let picture = model.thumbs.picture(o.clip.path, photo: o.clip.isPhoto, at: o.clip.sourceIn) {
                let w = r.height * CGFloat(picture.width) / CGFloat(max(1, picture.height))
                image(picture, NSRect(x: r.minX, y: r.minY, width: w, height: r.height), alpha: i.hidden ? 0.4 : 1)
                x += w
            }
            NSGraphicsContext.restoreGraphicsState()
            label(o.light?.label ?? o.clip.name, NSRect(x: r.minX + x, y: r.minY + 5, width: r.width - x - 4, height: 14), colour: i.hidden ? .gray : .white)
        case .caption(let k):
            NSColor(calibratedWhite: 0.22, alpha: 1).setFill()
            shape.fill()
            let all = model.captions
            if all.indices.contains(k) { label(all[k].lines.joined(separator: " "), r.insetBy(dx: 4, dy: 3), size: 9, colour: i.hidden ? .gray : .white) }
            return
        case .sound:
            guard let a = p.audio.first(where: { $0.id == i.id }) else { return }
            NSColor(calibratedWhite: 0.2, alpha: 1).setFill()
            shape.fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let used = max(0.1, model.soundLength(a))
            outline(a.path, r.insetBy(dx: 0, dy: 2), dirty, volume: a.volume) { a.sourceIn + $0.truncatingRemainder(dividingBy: used) }
            NSGraphicsContext.restoreGraphicsState()
            label((a.isVoice ? "Voice-over: " : "♪ ") + a.name + (a.duck < 1 ? ", dips under speech" : ""), NSRect(x: r.minX + 6, y: r.minY + 3, width: r.width - 10, height: 14), size: 10)
        }
        if !selected {
            NSColor(calibratedWhite: 1, alpha: 0.22).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }

    /** The clip whose start is being pulled. */
    private var pulledStart: UUID? {
        guard moved else { return nil }
        switch drag {
        case .trim(let i, left: true), .stretch(let i, left: true):
            if case .clip = i.kind { return i.id }
        default: break
        }
        return nil
    }

    /**
     * Where [i] is drawn. A clip being moved is under the mouse. While a clip's start is pulled that end goes with the mouse
     * and everything else stays: the row would otherwise close up from the right, with nothing moving where the mouse is.
     */
    private func shownRect(_ i: VideoTimelineLayout.Item) -> NSRect {
        if let id = pulledStart {
            let later = i.rect.offsetBy(dx: heldBack * scale, dy: 0)
            if i.id == id { return later }
            if let was = before?.items.first(where: { $0.id == i.id }) { return was.rect.offsetBy(dx: pushed * scale, dy: 0) }
            // Captions are laid out anew each time.
            let start = layout.items.first { $0.id == id }?.start ?? 0
            return i.start >= start - 1e-6 ? later : i.rect
        }
        guard case .move(let m) = drag, moved, m.id == i.id, case .clip = i.kind else { return i.rect }
        return i.rect.offsetBy(dx: pointer.x - from.x, dy: 0)
    }

    private func outlineSelected(_ r: NSRect) {
        let shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        Self.accent.setStroke()
        shape.lineWidth = 2
        shape.stroke()
        guard r.width > 24 else { return }
        // Something to take hold of at each end.
        Self.accent.setFill()
        for x in [r.minX, r.maxX - 5] { NSBezierPath(roundedRect: NSRect(x: x, y: r.midY - r.height * 0.28, width: 5, height: r.height * 0.56), xRadius: 2, yRadius: 2).fill() }
    }

    private func image(_ i: CGImage, _ r: NSRect, alpha: CGFloat = 1) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        c.setAlpha(alpha)
        c.translateBy(x: r.minX, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(i, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        c.restoreGState()
    }

    private func drawClip(_ c: VideoClip, _ r: NSRect, _ dirty: NSRect) {
        NSColor(calibratedWhite: 0.18, alpha: 1).setFill()
        r.fill()
        let sound = !c.isPhoto && c.hold == nil && c.volume > 0
        let h = sound ? r.height - 20 : r.height
        // One picture after another, each of the moment it stands at.
        let size = model.pictureSize(c)
        let w = max(12, h * CGFloat(size.map { $0.width / max(1, $0.height) } ?? 1.78))
        var x = r.minX
        while x < r.maxX {
            if x + w >= dirty.minX, x <= dirty.maxX {
                let at = c.sourceTime(at: min(c.duration, Double(x + min(w, r.maxX - x) / 2 - r.minX) / scale))
                if let picture = model.thumbs.picture(c.path, photo: c.isPhoto, at: at) {
                    image(picture, NSRect(x: x, y: r.minY, width: w, height: h))
                }
            }
            x += w
        }
        if sound {
            outline(c.path, NSRect(x: r.minX, y: r.maxY - 20, width: r.width, height: 20), dirty, volume: c.volume) { c.sourceTime(at: $0) }
        }
        var name = c.name
        if c.hold != nil { name = "Held frame" }
        if c.ramp != nil { name = "Speed ramp  " + name } else if c.speed != 1, c.hold == nil { name = String(format: "%.2g×  ", c.speed) + name }
        if model.missing.contains(c.path) { name = "Missing: " + name }
        let strip = NSRect(x: r.minX, y: r.minY, width: r.width, height: 17)
        NSColor(calibratedWhite: 0, alpha: 0.5).setFill()
        strip.fill()
        label(name, NSRect(x: r.minX + 8, y: r.minY + 2, width: r.width - 12, height: 14), size: 10)
        if c.volume <= 0, !c.isPhoto, r.width > 60 { label("Muted", NSRect(x: r.minX + 8, y: r.maxY - 15, width: 50, height: 12), size: 9) }
    }

    /** The loudness of [path] along [r]; [source] gives the file's time for seconds after the left end. */
    private func outline(_ path: String, _ r: NSRect, _ dirty: NSRect, volume: Double, source: (Double) -> Double) {
        guard let peaks = model.thumbs.outline(path), !peaks.isEmpty else { return }
        NSColor(calibratedWhite: 0.72, alpha: 0.8).setFill()
        var x = max(r.minX, dirty.minX.rounded(.down))
        while x < min(r.maxX, dirty.maxX) {
            let a = Int(source(Double(x - r.minX) / scale) * 50), b = Int(source(Double(x + 2 - r.minX) / scale) * 50)
            if a >= 0, a < peaks.count {
                let m = peaks[a...min(peaks.count - 1, max(a, min(b, a + 200)))].max() ?? 0
                // Quiet sound is still seen.
                let h = CGFloat(min(1, pow(Double(m) * volume, 0.6))) * r.height
                NSRect(x: x, y: r.maxY - h, width: 1.5, height: h).fill()
            }
            x += 2
        }
    }

    // MARK: The mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        press(p, option: event.modifierFlags.contains(.option), clicks: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        drag(to: convert(event.locationInWindow, from: nil), snap: model.snapping && !event.modifierFlags.contains(.control))
    }

    override func mouseUp(with event: NSEvent) { release(convert(event.locationInWindow, from: nil)) }

    /** How near an edge the pointer takes hold of it. */
    private func edge(_ i: VideoTimelineLayout.Item, _ p: CGPoint) -> Bool? {
        guard !i.hidden else { return nil }
        if case .caption = i.kind { return nil }
        let reach = min(8, i.rect.width / 4)
        if p.x < i.rect.minX + reach { return true }
        if p.x > i.rect.maxX - reach { return false }
        return nil
    }

    func press(_ p: CGPoint, option: Bool = false, clicks: Int = 1) {
        from = p
        pointer = p
        moved = false
        if p.y < VideoTimelineLayout.ruler {
            if let m = model.shown.markers.first(where: { abs(VideoTimelineLayout.lead + $0.time * scale - p.x) < 5 }) {
                model.seek(to: m.time)
                drag = .marker(m.time)
            } else {
                model.pause()
                model.seek(to: layout.time(p.x))
                drag = .scrub
            }
            return
        }
        guard let item = layout.item(at: p) else {
            model.selected = nil
            drag = .scrub
            model.pause()
            model.seek(to: layout.time(p.x))
            return
        }
        if case .caption(let k) = item.kind {
            model.selected = nil
            let all = model.captions
            if all.indices.contains(k) { model.seek(to: all[k].from + 0.02) }
            return
        }
        model.selected = item.id
        if item.hidden { return }
        if clicks > 1, case .title = item.kind {
            model.seek(to: (item.start + item.end) / 2)
            model.typingTitle = item.id
            return
        }
        if let left = edge(item, p) {
            var stretches = false
            if option, case .clip = item.kind, let c = model.project.clips.first(where: { $0.id == item.id }) { stretches = !c.isPhoto && c.hold == nil }
            drag = stretches ? .stretch(item, left: left) : .trim(item, left: left)
        } else if option, case .clip = item.kind { drag = .slip(item) } else { drag = .move(item) }
    }

    func drag(to p: CGPoint, snap: Bool = true) {
        pointer = p
        guard let drag else { return }
        if case .scrub = drag { return model.seek(to: layout.time(p.x)) }
        if !moved {
            guard hypot(p.x - from.x, p.y - from.y) > 3 else { return }
            moved = true
            dragScale = scale
            before = layout
            playheadBefore = model.currentTime
            model.pause()
            model.beginDrag()
        }
        let d = Double(p.x - from.x) / scale
        let playhead = playheadBefore
        snapLine = nil
        /** [edges] moved by d, held by the nearest thing they can stick to. */
        func held(_ edges: [Double], clips: Bool, id: UUID) -> Double {
            guard snap else { return d }
            let base = model.versionID == nil ? model.beforeDrag : model.beforeDrag.applied(model.versionID)
            var targets = [0, playhead] + model.beatTimes + base.markers.map(\.time)
            if clips { targets = VideoDrag.targets(base, playhead: playhead, beats: model.beatTimes, excluding: id) }
            guard let s = VideoDrag.snap(edges.map { $0 + d }, to: targets, reach: 7 / scale) else { return d }
            snapLine = s.target
            return d + s.shift
        }
        switch drag {
        case .scrub: break
        case .marker(let was):
            let to = max(0, was + held([was], clips: true, id: UUID()))
            let a = model.editTime(was), b = model.editTime(to)
            model.drag { p in
                guard let i = p.markers.firstIndex(where: { abs($0.time - a) < 1e-6 }) else { return }
                p.markers[i].time = b
                p.markers.sort { $0.time < $1.time }
            }
            hint = VideoEditBar.clock(to)
        case .trim(let item, let left): trim(item, left: left, by: held([left ? item.start : item.end], clips: item.kind == .title || item.kind == .overlay || item.kind == .sound, id: item.id))
        case .stretch(let item, let left):
            let by = held([left ? item.start : item.end], clips: false, id: item.id)
            model.drag { p in
                guard let i = p.clips.firstIndex(where: { $0.id == item.id }) else { return }
                p.clips[i].fit(max(p.minimumClip, p.clips[i].duration + (left ? -by : by)))
            }
            if let c = model.project.clips.first(where: { $0.id == item.id }) {
                hint = "\(Int((c.speed * 100).rounded()))%, \(VideoEditBar.clock(c.duration))"
            }
            follow(item, left: left)
        case .slip(let item):
            model.drag { p in
                guard let i = p.clips.firstIndex(where: { $0.id == item.id }) else { return }
                VideoEditorModel.slip(&p.clips[i], by: -d * p.clips[i].speed)
            }
            if let c = model.project.clips.first(where: { $0.id == item.id }) {
                hint = "Shows \(VideoEditBar.clock(c.sourceIn)) to \(VideoEditBar.clock(c.sourceOut)) of the file"
                model.showFrame(ofClip: c.id, start: true)
            }
        case .move(let item): move(item, to: p, by: held([item.start, item.end], clips: true, id: item.id))
        }
        needsDisplay = true
    }

    private func trim(_ item: VideoTimelineLayout.Item, left: Bool, by d: Double) {
        let least = model.project.minimumClip
        switch item.kind {
        case .clip:
            model.drag { p in
                guard let i = p.clips.firstIndex(where: { $0.id == item.id }) else { return }
                let c = p.clips[i]
                if let hold = c.hold {
                    p.clips[i].hold = max(least, hold + (left ? -d : d))
                } else if c.isPhoto {
                    p.clips[i].sourceOut = c.sourceIn + max(least, c.sourceOut - c.sourceIn + (left ? -d : d))
                } else if left {
                    p.trimStart(i, to: d > 0 ? c.sourceTime(at: d) : c.sourceIn + d * (c.segments.first?.speed ?? c.speed))
                } else {
                    p.trimEnd(i, to: d < 0 ? c.sourceTime(at: c.duration + d) : c.sourceOut + d * (c.segments.last?.speed ?? c.speed))
                }
            }
            if let c = model.project.clips.first(where: { $0.id == item.id }) {
                hint = VideoEditBar.clock(c.duration)
            }
        case .title:
            model.drag { p in
                guard let i = p.titles.firstIndex(where: { $0.id == item.id }) else { return }
                let t = p.titles[i]
                if left {
                    let to = min(max(0, t.start + d), t.start + t.duration - 0.2)
                    p.titles[i].start = to
                    p.titles[i].duration = t.start + t.duration - to
                } else {
                    p.titles[i].duration = max(0.2, t.duration + d)
                }
            }
            hint = model.project.titles.first { $0.id == item.id }.map { VideoEditBar.clock($0.duration) }
        case .overlay:
            model.drag { p in
                guard let i = p.overlays.firstIndex(where: { $0.id == item.id }) else { return }
                let o = p.overlays[i], c = o.clip
                let still = o.light != nil || c.isPhoto
                if left {
                    var by = min(d, o.duration - 0.1)
                    by = max(by, -o.start, still ? -1e9 : -c.sourceIn / c.speed)
                    p.overlays[i].start = o.start + by
                    if still { p.overlays[i].clip.sourceOut -= by } else { p.overlays[i].clip.sourceIn += by * c.speed }
                } else {
                    let to = max(c.sourceIn + 0.1, c.sourceOut + d * c.speed)
                    p.overlays[i].clip.sourceOut = still || c.sourceDuration <= 0 ? to : min(to, c.sourceDuration)
                }
            }
            hint = model.project.overlays.first { $0.id == item.id }.map { VideoEditBar.clock($0.duration) }
        case .sound:
            let file = model.material.media[model.project.audio.first { $0.id == item.id }?.path ?? ""]?.duration ?? 0
            model.drag { p in
                guard let i = p.audio.firstIndex(where: { $0.id == item.id }) else { return }
                let a = p.audio[i], used = a.used(of: file)
                if left {
                    let by = max(min(d, used - 0.2), -a.start, -a.sourceIn)
                    p.audio[i].start = a.start + by
                    p.audio[i].sourceIn = a.sourceIn + by
                    p.audio[i].length = used - by
                } else {
                    // A looped sound pulled in ends there.
                    let now = a.loop ? item.end - a.start : used
                    p.audio[i].loop = false
                    p.audio[i].length = min(file - a.sourceIn, max(0.2, now + d))
                }
            }
            hint = model.project.audio.first { $0.id == item.id }.map { VideoEditBar.clock($0.used(of: file)) }
        case .caption: break
        }
        follow(item, left: left)
    }

    /** The playhead goes along with the edge being dragged, and the preview shows the frame there. */
    private func follow(_ item: VideoTimelineLayout.Item, left: Bool) {
        if pulledStart != nil, let i = model.shown.clips.firstIndex(where: { $0.id == item.id }) {
            let start = model.shown.starts[i], still = item.end - start - model.shown.length(i)
            heldBack = max(still, -start)
            pushed = heldBack - still
        }
        model.showEdge(item.id, start: left)
        playhead(to: model.currentTime)
    }

    /** For the tests: where the playhead and [id] are on the screen. */
    var playheadX: CGFloat { playhead.frame.midX }
    func drawn(_ id: UUID) -> CGRect? { layout.items.first { $0.id == id }.map(shownRect) }

    private func move(_ item: VideoTimelineLayout.Item, to p: CGPoint, by d: Double) {
        switch item.kind {
        case .clip:
            snapLine = nil
            if p.y < layout.clipRow.minY - 6, model.shown.clips.count > 1 {
                target = .above(max(0, item.start + d))
                hint = "Above the video"
            } else {
                target = gap(at: layout.time(p.x))
                hint = nil
            }
        case .title, .overlay, .sound:
            if item.kind == .overlay, p.y > layout.clipRow.minY + 10, p.y < layout.clipRow.maxY, model.project.overlays.first(where: { $0.id == item.id })?.light == nil {
                target = gap(at: layout.time(p.x))
                hint = "Between the clips"
                return
            }
            target = nil
            let start = max(0, item.start + d)
            // In a version that leaves clips out, the same moment of the whole edit.
            let to = model.versionID == nil ? start : model.beforeDrag.moved(start, from: model.beforeDrag.applied(model.versionID))
            model.drag { q in
                if let i = q.titles.firstIndex(where: { $0.id == item.id }) { q.titles[i].start = to }
                if let i = q.overlays.firstIndex(where: { $0.id == item.id }) { q.overlays[i].start = to }
                if let i = q.audio.firstIndex(where: { $0.id == item.id }) { q.audio[i].start = to }
            }
            hint = VideoEditBar.clock(start)
        case .caption: break
        }
    }

    private func gap(at t: Double) -> Target {
        let p = model.shown
        let g = VideoDrag.insertion(p, at: t)
        let at = g < p.clips.count ? p.starts[g] : p.duration
        return .gap(g, x: VideoTimelineLayout.lead + at * scale)
    }

    func release(_ p: CGPoint) {
        defer {
            drag = nil
            target = nil
            snapLine = nil
            hint = nil
            moved = false
            dragScale = nil
            before = nil
            heldBack = 0
            pushed = 0
            reload()
        }
        guard let drag else { return }
        if !moved {
            // A click moves the playhead there, too.
            switch drag {
            case .move(let i), .slip(let i), .trim(let i, _), .stretch(let i, _):
                let t = layout.time(p.x)
                model.seek(to: min(max(t, i.start), max(i.start, i.end - model.shown.minimumClip)))
            case .scrub, .marker: break
            }
            return
        }
        model.endDrag()
        guard case .move(let item) = drag, let target else { return }
        switch (item.kind, target) {
        case (.clip(let k), .gap(let g, _)): model.edit { VideoDrag.reorder(&$0, from: k, toGap: g) }
        case (.clip, .above(let t)):
            model.liftSelected()
            if let id = model.selected { model.editOverlay(id) { $0.start = min(t, max(0, self.model.project.duration - 0.2)) } }
        case (.overlay, .gap): model.dropSelected()
        default: break
        }
    }

    /** Esc: what is being dragged goes back. */
    func cancel() {
        guard drag != nil, moved else { return }
        model.clock.time = playheadBefore
        model.cancelDrag()
        moved = false
        before = nil
        heldBack = 0
        pushed = 0
        drag = nil
        target = nil
        snapLine = nil
        hint = nil
        dragScale = nil
        reload()
    }

    override func cancelOperation(_ sender: Any?) { cancel() }

    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification, about: convert(event.locationInWindow, from: nil).x) }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) else { return super.scrollWheel(with: event) }
        zoom(by: pow(1.01, Double(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12)), about: convert(event.locationInWindow, from: nil).x)
    }

    override func resetCursorRects() {
        for i in layout.items where !i.hidden && i.rect.width > 8 {
            if case .caption = i.kind { continue }
            let reach = min(8, i.rect.width / 4)
            addCursorRect(NSRect(x: i.rect.minX, y: i.rect.minY, width: reach, height: i.rect.height), cursor: .resizeLeftRight)
            addCursorRect(NSRect(x: i.rect.maxX - reach, y: i.rect.minY, width: reach, height: i.rect.height), cursor: .resizeLeftRight)
        }
    }

    // MARK: The menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let item = layout.item(at: p) else { return nil }
        if case .caption = item.kind { return nil }
        model.selected = item.id
        return menu(for: item)
    }

    func menu(for item: VideoTimelineLayout.Item) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ enabled: Bool = true, _ run: @escaping () -> Void) {
            let m = MenuLine(title, run)
            m.isEnabled = enabled
            menu.addItem(m)
        }
        menu.autoenablesItems = false
        let model = model
        switch item.kind {
        case .clip:
            let c = model.selectedClip
            add("Split at Playhead") { model.splitAtPlayhead() }
            add("Freeze Frame at Playhead", c?.isPhoto == false && c?.hold == nil) { model.freezeFrame() }
            add("Duplicate") { model.duplicateSelected() }
            add("Replace…") { model.replacePanel() }
            add("Insert at Playhead…") { model.insertPanel() }
            menu.addItem(.separator())
            add(c?.hidden == true ? "Show Again" : model.versionID == nil ? "Leave Out" : "Leave Out of This Version") { model.toggleHidden() }
            add("Move to the Row Above", model.shown.clips.count > 1) { model.liftSelected() }
            menu.addItem(.separator())
            add("Copy Settings") { model.copyGrade() }
            add("Paste Look", model.copiedClip != nil) { model.pasteGrade() }
            add("Paste Settings…", model.copiedClip != nil) { model.showingPaste = true }
        case .overlay:
            add("Move Between the Clips", model.selectedOverlay?.light == nil) { model.dropSelected() }
            add("Duplicate") { model.duplicateSelected() }
            add(item.hidden ? "Show Again" : "Leave Out") { model.toggleHidden() }
        case .title:
            add("Edit Text") {
                model.seek(to: (item.start + item.end) / 2)
                model.typingTitle = item.id
            }
            add("Duplicate") { model.duplicateSelected() }
            add(item.hidden ? "Show Again" : "Leave Out") { model.toggleHidden() }
        case .sound:
            add("Split at Playhead") { model.splitAtPlayhead() }
            add("Markers on the Beats", model.selectedSound?.isVoice == false) { model.markBeats() }
            add("Duplicate") { model.duplicateSelected() }
        case .caption: break
        }
        menu.addItem(.separator())
        add("Delete") { model.deleteSelected() }
        return menu
    }

    private final class MenuLine: NSMenuItem {
        private let run: () -> Void
        init(_ title: String, _ run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(go), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("made in code") }
        @objc private func go() { run() }
    }

    // MARK: Files dropped on it

    private func files(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private func dropTarget(_ p: CGPoint, option: Bool) -> Target {
        if model.shown.clips.isEmpty { return .gap(0, x: VideoTimelineLayout.lead) }
        if option, let i = layout.item(at: p), case .clip = i.kind { return .replace(i.id) }
        if p.y > VideoTimelineLayout.ruler, p.y < layout.clipRow.minY - 4 || p.y < VideoTimelineLayout.ruler + 10 { return .above(layout.time(p.x)) }
        return gap(at: layout.time(p.x))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let p = convert(sender.draggingLocation, from: nil)
        target = dropTarget(p, option: NSEvent.modifierFlags.contains(.option))
        if case .replace(let id) = target { model.selected = id }
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        target = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = convert(sender.draggingLocation, from: nil)
        let urls = files(sender)
        defer {
            target = nil
            needsDisplay = true
        }
        return drop(urls, at: p, option: NSEvent.modifierFlags.contains(.option))
    }

    func drop(_ urls: [URL], at p: CGPoint, option: Bool) -> Bool {
        guard !urls.isEmpty else { return false }
        let t = layout.time(p.x)
        let sounds = urls.filter { UTType(filenameExtension: $0.pathExtension.lowercased())?.conforms(to: .audio) == true }
        for s in sounds { model.addAudio(s, at: model.shown.clips.isEmpty ? nil : model.editTime(t)) }
        let pictures = DesktopVideoFiles.in(urls.filter { !sounds.contains($0) })
        guard !pictures.isEmpty else { return !sounds.isEmpty }
        switch dropTarget(p, option: option) {
        case .gap(let g, _): model.addFiles(pictures, at: g)
        case .above(let at): model.addAbove(pictures, at: at)
        case .replace(let id): model.replace(id, with: pictures[0])
        }
        return true
    }

    // MARK: VoiceOver

    override func accessibilityChildren() -> [Any]? {
        let p = model.shown
        return layout.items.compactMap { i -> Any? in
            let name: String
            switch i.kind {
            case .clip(let k): name = "Clip \(k + 1), \(p.clips[k].name)" + (i.hidden ? ", left out" : "")
            case .title: name = "Title, " + (p.titles.first { $0.id == i.id }?.text ?? "")
            case .overlay: name = "Above, " + (p.overlays.first { $0.id == i.id }.map { $0.light?.label ?? $0.clip.name } ?? "")
            case .sound: name = "Sound, " + (p.audio.first { $0.id == i.id }?.name ?? "")
            case .caption: return nil
            }
            let e = SpokenItem()
            e.setAccessibilityRole(.button)
            e.setAccessibilityParent(self)
            e.setAccessibilityLabel(name)
            e.setAccessibilityValue("\(VideoEditBar.clock(i.start)) to \(VideoEditBar.clock(i.end))")
            e.setAccessibilitySelected(i.id == model.selected)
            e.setAccessibilityFrameInParentSpace(i.rect)
            e.press = { [model] in
                model.selected = i.id
                model.seek(to: i.start)
            }
            return e
        }
    }

    private final class SpokenItem: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool {
            press()
            return true
        }
    }
}

/** The files among dropped ones that can become clips (folders give theirs, in name order). */
enum DesktopVideoFiles {
    static func `in`(_ urls: [URL]) -> [URL] {
        func usable(_ u: URL) -> Bool {
            if u.pathExtension.lowercased() == "rbraw" || VideoConverter.isForeign(u) || VideoStill.isPhoto(u) { return true }
            return UTType(filenameExtension: u.pathExtension.lowercased())?.conforms(to: .audiovisualContent) == true
        }
        return urls.flatMap { u -> [URL] in
            guard (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return usable(u) ? [u] : [] }
            let inside = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            return inside.filter(usable).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }
}
