import RawBoyEngine
import SwiftUI
import UIKit

/** Colours and sizes of the Levels and Curve controls (design page 40). */
private enum ToneStyle {
    static func color(_ c: ToneChannel) -> Color {
        switch c {
        case .rgb, .luma, .labA, .labB: .white
        case .red: Color(red: 1, green: 0x59 / 255, blue: 0x59 / 255)
        case .green: Color(red: 0x59 / 255, green: 0xD4 / 255, blue: 0x6B / 255)
        case .blue: Color(red: 0x5B / 255, green: 0x9B / 255, blue: 1)
        }
    }

    static func short(_ c: ToneChannel) -> String {
        switch c {
        case .rgb: "RGB"
        case .luma: "L"
        case .labA: "a"
        case .labB: "b"
        case .red: "R"
        case .green: "G"
        case .blue: "B"
        }
    }

    static func name(_ c: ToneChannel) -> String {
        switch c {
        case .rgb: "RGB"
        case .luma: tr("Lightness")
        case .labA: tr("Green to magenta")
        case .labB: tr("Blue to yellow")
        case .red: tr("Red")
        case .green: tr("Green")
        case .blue: tr("Blue")
        }
    }
}

/** The channels of Levels or of the curve in one line, with the dropper or Auto, and Reset. */
struct ToneChannels: View {
    @ObservedObject var tone: ToneEditor
    /** Has the values: the dots follow them. */
    @ObservedObject var model: PhotoEditorModel
    /** Over the photo, beside which the controls stand. */
    var onPhoto = false

    var body: some View {
        // Every channel is in sight: the pills beside them give up their words first, long ones in some languages.
        ViewThatFits(in: .horizontal) {
            row
            row.environment(\.pillIcons, true)
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .buttonStyle(.plain)
    }

    private var row: some View {
        HStack(spacing: 4) {
            if onPhoto {
                if tone.section == .curve { dropper }
            } else if let back = model.back {
                RowPill(item: back).fixedSize()
            }
            channels.frame(maxWidth: onPhoto ? nil : .infinity)
            Group {
                if !onPhoto {
                    if tone.section == .curve { dropper } else if let auto = Self.auto(tone, model) { RowPill(item: auto) }
                }
                RowPill(item: RowAction(id: "editor.tone.reset", title: tr("Reset"), icon: "arrow.counterclockwise", enabled: tone.canReset, action: tone.resetChannel))
            }
            .fixedSize()
        }
    }

    /** The levels of a part have none: the histogram is the whole photo's. */
    static func auto(_ tone: ToneEditor, _ model: PhotoEditorModel) -> RowAction? {
        guard tone.section == .levels, model.layers.onPhoto else { return nil }
        return RowAction(id: "editor.auto", title: tr("Auto"), spoken: tr("Auto levels"), icon: "wand.and.stars", action: tone.auto)
    }

    private var dropper: some View {
        RoundButton(icon: "eyedropper", label: tr("Pick a tone in the photo"), on: tone.picking, size: 40) { tone.picking.toggle() }
            .accessibilityAddTraits(tone.picking ? .isSelected : [])
            .accessibilityIdentifier("editor.dropper")
    }

    private var channels: some View {
        HStack(spacing: 0) { ForEach(tone.channels, id: \.self) { channel($0) } }
            .padding(.horizontal, 2)
            .background { Capsule().fill(onPhoto ? .black.opacity(0.8) : EditorStyle.bar).frame(height: 36) }
    }

    private func channel(_ c: ToneChannel) -> some View {
        let on = c == tone.channel, edited = tone.isEdited(c)
        return Button { tone.pick(c) } label: {
            Text(ToneStyle.short(c)).font(.system(size: tone.section == .curve && tone.lab ? 15 : 12, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(on ? .black : ToneStyle.color(c))
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(on ? EditorStyle.thumb : .clear, in: Capsule())
                .overlay(alignment: .top) {
                    Circle().fill(on ? .black : .white).frame(width: 4, height: 4).padding(.top, 2.5).opacity(edited ? 1 : 0)
                }
                .padding(.horizontal, 2)
                .frame(minWidth: 32, idealWidth: onPhoto ? 44 : 38, maxWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(ToneStyle.name(c))
        .accessibilityValue(edited ? tr("Edited") : "")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("editor.channel.\(c.rawValue)")
    }
}

/** Levels and Curve: the channels and the ruler under the photo, or the values beside it, where the channels lie on the photo. */
struct ToneControls: View {
    @ObservedObject var tone: ToneEditor
    @ObservedObject var model: PhotoEditorModel
    @Environment(\.editorWide) private var wide
    @Environment(\.editorNames) private var names

    var body: some View {
        if wide {
            ControlPanel(layers: model.layers, parts: tone.dials.map { d in
                let on = d == tone.dial
                return .value(ValueItem(id: "editor.tone.\(d.rawValue)", title: d.label, text: tone.text(d, turning: on && model.dragging),
                                        spoken: tone.text(d), selected: on, home: tone.isHome(d), pick: { tone.pick(d) }, reset: { tone.reset(d) }))
            } + (ToneChannels.auto(tone, model).map { [.action($0)] } ?? []), enabled: model.canTurn) {
                ruler
            } right: { right }
        } else {
            VStack(spacing: 0) {
                ToneChannels(tone: tone, model: model)
                    .padding(.bottom, names > 70 ? 14 : 6)
                    .frame(height: names, alignment: .bottom)
                RulerRow(layers: model.layers) { ruler } right: { right }
            }
            .opacity(model.canTurn ? 1 : 0.4)
            // What goes in is set by moving the point: only what comes out of the curve is on the ruler here.
            .onChange(of: tone.section, initial: true) { _, s in if s == .curve { tone.pick(ToneDial.output) } }
        }
    }

    private var ruler: some View {
        let d = tone.dial
        return ValueRuler(title: d == .output ? tr("Out") : d.label, spoken: tone.text(d), named: !wide, scale: tone.scale, value: tone.value(d), home: tone.home(d), range: tone.range,
                          enabled: model.photo != nil && !tone.stuck, begin: model.beginDrag, move: tone.drag(to:), end: model.endDrag,
                          reset: { tone.reset(d) }, nudge: { tone.nudge(up: $0) })
            .id("\(d.rawValue).\(tone.channel.rawValue).\(tone.unit).\(tone.point).\(model.layers.layer?.id ?? "")")
    }

    @ViewBuilder private var right: some View {
        if tone.section == .curve, tone.canRemove {
            RoundButton(icon: "trash", label: tr("Remove point"), size: 36, action: tone.removePoint)
                .accessibilityIdentifier("editor.curve.remove")
        } else {
            ResetValue(shown: !tone.isHome(tone.dial)) { tone.reset(tone.dial) }
        }
    }
}

/**
 * Levels or the curve over the lower part of the photo: the histogram of the channel, and handles for a finger. A touch that
 * isn't near a handle or the line goes to the photo under it.
 */
struct ToneGraph: View {
    @ObservedObject var tone: ToneEditor
    /** Has the values: the graph is drawn again with each of them. */
    @ObservedObject var model: PhotoEditorModel

    static func height(_ s: LightSection) -> CGFloat { s == .curve ? 172 : 150 }
    /** The strips over and under the histogram of Levels, where the handles stand. */
    private static let top: CGFloat = 26, bottom: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.4))
            HistogramShape(bins: (tone.histogram?[tone.channel]).map(tone.window.bins))
                .fill(Color(white: 0.93).opacity(0.38))
                .padding(.top, tone.section == .curve ? 0 : Self.top)
                .padding(.bottom, tone.section == .curve ? 0 : Self.bottom)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .opacity(tone.touching ? 0.4 : 1)
            if tone.section == .curve {
                if tone.channel.isColor { colors }
                curve
            } else {
                levels
            }
        }
        .animation(.easeOut(duration: 0.15), value: tone.touching)
        // The dropper picks the photo's tones through the graph.
        .allowsHitTesting(!tone.picking)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr(tone.section == .curve ? "Curve" : "Levels"))
        .accessibilityValue(tone.section == .curve ? "\(tr("Point %s of %s", String(tone.point + 1), String(tone.points.count))), \(ToneDial.input.label) \(tone.text(.input)), \(ToneDial.output.label) \(tone.text(.output))" : "\(tone.dial.label) \(tone.text(tone.dial))")
        .accessibilityAdjustableAction { if tone.section == .curve { tone.pickPoint(next: $0 == .increment) } else { tone.pickHandle(next: $0 == .increment) } }
        .accessibilityAction(named: tr("Add point")) { if tone.section == .curve { tone.addPoint() } }
        .accessibilityActions {
            if tone.grey != nil {
                Button(tr(tone.greyLocked ? "Unlock grey" : "Lock grey")) { if tone.greyLocked { tone.unlockGrey() } else { tone.lockGrey() } }
            }
        }
        .accessibilityIdentifier("editor.graph")
        // Last: its margin is for fingers, not a part of the graph.
        .overlay { ToneTouches(tone: tone).padding(-ToneTouches.margin).accessibilityHidden(true) }
        .overlay(alignment: .topLeading) { if tone.section == .curve, tone.channel.isColor { zoom } }
        .overlay { if model.dragging { tag } }
    }

    /** What is being turned, beside its handle: the ruler is far from it, and shows only one of a point's two numbers. */
    private var tag: some View {
        GeometryReader { geo in
            let curve = tone.section == .curve, d = tone.dial
            let text = curve ? "\(tone.text(.input)) → \(tone.text(.output))" : "\(d.label) \(tone.text(d))"
            let p = tone.points[curve ? tone.point : 0], l = tone.levels
            let x = curve ? CGFloat(tone.window.seen(p.x)) : CGFloat((d == .mid ? l.middle : d.value(l)) / 255)
            let y = curve ? CGFloat(1 - tone.window.seen(p.y)) * geo.size.height : d == .outBlack || d == .outWhite ? Self.top : geo.size.height - Self.bottom
            Text(text).font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(.black.opacity(0.8), in: Capsule())
                .position(x: min(max(x * geo.size.width, 44), geo.size.width - 44),
                          y: d == .outBlack || d == .outWhite || curve && y < 40 ? y + 26 : y - 26)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /** How much the graph of a or b is enlarged; a tap shows the whole range, or grey's surroundings again. */
    private var zoom: some View {
        Button(action: tone.toggleRange) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 9, weight: .bold))
                Text(tone.wholeRange ? "1×" : "2.5×").font(.system(size: 11, weight: .semibold))
            }
                .foregroundStyle(.white)
                .frame(width: 58, height: 24)
                .background(.black.opacity(0.8), in: Capsule())
                .padding(.init(top: 8, leading: 14, bottom: 12, trailing: 10))
                .contentShape(Rectangle())
        }
        .opacity(tone.touching ? 0.4 : 1)
        // The dropper's tap is the photo's.
        .allowsHitTesting(!tone.picking)
        .accessibilityLabel(tr("Magnification"))
        .accessibilityValue(tone.wholeRange ? "1×" : "2.5×")
        .accessibilityIdentifier("editor.curve.zoom")
    }

    private static let bar: CGFloat = 6

    /** What a or b is at each edge: along the bottom what goes in, up the side what comes out. */
    private var colors: some View {
        let a = tone.channel == .labA
        let low = a ? Color(red: 0.09, green: 0.72, blue: 0.53) : Color(red: 0.33, green: 0.53, blue: 0.93)
        let high = a ? Color(red: 0.92, green: 0.36, blue: 0.67) : Color(red: 0.95, green: 0.77, blue: 0.22)
        let stops = [low, Color(white: 0.63), high]
        return ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: stops, startPoint: .bottom, endPoint: .top).frame(width: Self.bar)
            LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing).frame(height: Self.bar).padding(.leading, Self.bar)
            HStack {
                Text(tr(a ? "Green" : "Blue"))
                Spacer()
                Text(tr(a ? "Magenta" : "Yellow"))
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 2)
            .padding(.init(top: 0, leading: 72, bottom: 11, trailing: 6))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var curve: some View {
        let points = tone.points, picked = tone.point, color = ToneStyle.color(tone.channel), window = tone.window, grey = tone.grey, locked = tone.greyLocked
        return ZStack {
            Path { p in
                for i in 1..<4 {
                    let t = CGFloat(i) / 4
                    p.move(to: CGPoint(x: t, y: 0))
                    p.addLine(to: CGPoint(x: t, y: 1))
                    p.move(to: CGPoint(x: 0, y: t))
                    p.addLine(to: CGPoint(x: 1, y: t))
                }
            }
            .stretched().stroke(.white.opacity(0.3), lineWidth: 1)
            .opacity(tone.touching ? 0.4 : 1)
            Path { p in
                p.move(to: CGPoint(x: 0, y: 1))
                p.addLine(to: CGPoint(x: 1, y: 0))
            }
            .stretched().stroke(.white.opacity(0.45), lineWidth: 1)
            Canvas { context, size in
                // Room around the graph: the end points stand on its corners.
                let m = Self.edge, w = size.width - 2 * m, h = size.height - 2 * m
                func at(_ x: Float, _ y: Float) -> CGPoint { CGPoint(x: m + CGFloat(window.seen(x)) * w, y: m + CGFloat(1 - window.seen(y)) * h) }
                let n = 96
                var line = Path()
                for (i, y) in ToneCurves.sample(points, count: n + 1, from: window.at(0), to: window.at(1)).enumerated() {
                    let p = at(window.at(Float(i) / Float(n)), y)
                    if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                context.drawLayer { inside in
                    // Enlarged, a steep curve leaves through the top.
                    if window != .whole { inside.clip(to: Path(CGRect(x: m, y: m, width: w, height: h))) }
                    inside.stroke(line, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 4, lineJoin: .round))
                    inside.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
                for (i, p) in points.enumerated() where window.shows(p.x) && window.shows(p.y) {
                    let c = at(p.x, p.y), r: CGFloat = i == grey ? 12 : i == picked ? 9 : 6, shut = i == grey && locked
                    let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                    context.fill(dot, with: .color(shut ? Color(white: 0.2) : i == picked ? NoticeColors.lock : .white))
                    context.stroke(dot, with: .color(.black), lineWidth: 1.5)
                    if i == grey {
                        context.draw(Text(Image(systemName: shut ? "lock.fill" : "lock.open.fill")).font(.system(size: 9, weight: .semibold))
                            .foregroundColor(shut ? .white : .black), at: c)
                    }
                }
            }
            .padding(-Self.edge)
        }
    }

    private static let edge: CGFloat = 12

    private var levels: some View {
        let l = tone.levels, picked = tone.dial
        return Canvas { context, size in
            let m = Self.edge, w = size.width - 2 * m, bottom = size.height - Self.bottom
            func x(_ v: Float) -> CGFloat { m + CGFloat(v / 255) * w }
            func line(_ a: CGPoint, _ b: CGPoint, _ alpha: Double) {
                context.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(.white.opacity(alpha)), lineWidth: 1)
            }
            line(CGPoint(x: m, y: Self.top), CGPoint(x: size.width - m, y: Self.top), 0.45)
            line(CGPoint(x: m, y: bottom), CGPoint(x: size.width - m, y: bottom), 0.45)
            line(CGPoint(x: x(l.outBlack), y: Self.top), CGPoint(x: x(l.black), y: bottom), 0.8)
            line(CGPoint(x: x(l.outWhite), y: Self.top), CGPoint(x: x(l.white), y: bottom), 0.8)
            func handle(_ d: ToneDial, _ at: Float, up: Bool, _ fill: Color) {
                let c = x(at), tip = up ? bottom + 4 : Self.top - 4, base = up ? tip + 14 : tip - 14
                let shape = Path { p in
                    p.move(to: CGPoint(x: c, y: tip))
                    p.addLine(to: CGPoint(x: c + 8, y: base))
                    p.addLine(to: CGPoint(x: c - 8, y: base))
                    p.closeSubpath()
                }
                context.fill(shape, with: .color(d == picked ? NoticeColors.lock : fill))
                context.stroke(shape, with: .color(fill == .black ? .white : .black), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
            handle(.outBlack, l.outBlack, up: false, .black)
            handle(.outWhite, l.outWhite, up: false, .white)
            handle(.black, l.black, up: true, .black)
            handle(.mid, l.middle, up: true, .gray)
            handle(.white, l.white, up: true, .white)
        }
        .padding(.horizontal, -Self.edge)
    }
}

private extension Path {
    /** A path in fractions of whatever it is drawn into. */
    func stretched() -> some Shape { Stretched(path: self) }
}

private struct Stretched: Shape {
    let path: Path
    func path(in r: CGRect) -> Path { path.applying(CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(x: r.width, y: r.height)) }
}

private struct HistogramShape: Shape {
    let bins: [Int]?

    func path(in r: CGRect) -> Path {
        guard let bins, bins.count > 2 else { return Path() }
        // Clipped black or white would flatten all the rest.
        let sorted = bins[1..<bins.count - 1].sorted()
        let top = CGFloat(max(sorted[sorted.count * 97 / 100], 1)) * 1.6
        return Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            for i in bins.indices {
                // A mean of three: an 8-bit picture stretched by a look has gaps.
                let near = bins[max(i - 1, 0)...min(i + 1, bins.count - 1)]
                let v = CGFloat(near.reduce(0, +)) / CGFloat(near.count)
                p.addLine(to: CGPoint(x: r.minX + r.width * CGFloat(i) / CGFloat(bins.count - 1), y: r.maxY - min(v / top, 1) * r.height))
            }
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

/** UIKit, so that a touch near no handle goes on to the photo under the graph (hold, double tap, pinch). */
private struct ToneTouches: UIViewRepresentable {
    /** Around the graph, for the points on its edges. */
    static let margin: CGFloat = 22
    let tone: ToneEditor

    func makeUIView(context: Context) -> Surface { Surface(tone) }
    func updateUIView(_ view: Surface, context: Context) {}

    final class Surface: UIView {
        private let tone: ToneEditor
        private var finger: UITouch?

        init(_ tone: ToneEditor) {
            self.tone = tone
            super.init(frame: .zero)
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("not from a nib") }

        private var graph: CGRect { bounds.insetBy(dx: ToneTouches.margin, dy: ToneTouches.margin) }

        private func place(_ p: CGPoint) -> (x: Float, y: Float, width: Float, height: Float) {
            let g = graph
            return (Float((p.x - g.minX) / g.width), Float((g.maxY - p.y) / g.height), Float(g.width), Float(g.height))
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard bounds.contains(point), graph.width > 0, graph.height > 0 else { return false }
            let p = place(point)
            return MainActor.assumeIsolated { tone.grabs(x: p.x, y: p.y, width: p.width, height: p.height) }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard finger == nil, let t = touches.first else { return }
            finger = t
            let p = place(t.location(in: self))
            tone.touch(x: p.x, y: p.y, width: p.width, height: p.height)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            let p = place(finger.location(in: self))
            tone.move(x: p.x, y: p.y, width: p.width, height: p.height)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            self.finger = nil
            tone.lift()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            self.finger = nil
            tone.lift(cancelled: true)
        }

        /** The graph goes away under the finger (compare, another section): the drag must end all the same. */
        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            if window == nil, finger != nil {
                finger = nil
                tone.lift(cancelled: true)
            }
        }
    }
}
