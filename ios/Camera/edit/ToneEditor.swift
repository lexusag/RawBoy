import RawBoyEngine
import SwiftUI
import UIKit

/**
 * Levels and Curve of the editor, of the whole photo or a part of it, and the curve of the effects' Tone: which channel and value are picked, what fingers on the graph do, and the histogram
 * under it. The values themselves are the photo's params (DevelopParams.tone, finish.tone), which stay with PhotoEditorModel.
 */
@MainActor
final class ToneEditor: ObservableObject {
    weak var owner: PhotoEditorModel?

    @Published private var lightSection: LightSection = .basic
    @Published private(set) var levelsChannel: ToneChannel = .rgb
    /** What is picked of the curves, of the photo and of Tone each. */
    private struct CurvePick {
        var rgb = ToneChannel.rgb, labChannel = ToneChannel.luma
        /** The graph shows the curves of Lab instead of those of RGB. Both sets work, whichever is shown. */
        var lab = false
        /** Of a and b: grey may be moved. A curve that has moved it is open as well. */
        var open: Set<ToneChannel> = []

        var channel: ToneChannel {
            get { lab ? labChannel : rgb }
            set { if lab { labChannel = newValue } else { rgb = newValue } }
        }
    }

    @Published private var lightCurve = CurvePick()
    @Published private var finishCurve = CurvePick()
    /** Lab's a or b as a whole, not enlarged around grey. */
    @Published private(set) var wholeRange = false
    @Published private var levelsDial: ToneDial = .black
    @Published private var curveDial: ToneDial = .output
    /** nil: the one a curve starts with, its dark end, or grey in the middle of the graph of a and b. */
    @Published private var picked: Int?
    @Published private(set) var histogram: ToneHistogram?
    /** The dropper is on: the next tap on the photo puts its tone on the curve. */
    @Published var picking = false
    /** A finger is on the graph: its grid and histogram fade. */
    @Published private(set) var touching = false

    private var picture: TonePicture?
    private var madeOf: (key: EditKey, params: DevelopParams)?
    private var task: Task<Void, Never>?

    /** The effects' Tone is open: its curve is the one worked on. */
    var inFinish: Bool { owner?.tab == .look && owner?.film.page == .tone }
    /** Tone has no levels. */
    var section: LightSection { inFinish && lightSection == .levels ? .curve : lightSection }
    /** Levels or Curve is on screen. */
    var active: Bool { section != .basic && (inFinish || owner?.tab == .adjust) && owner?.layers.onMask != true }
    private var pick: CurvePick {
        get { inFinish ? finishCurve : lightCurve }
        set { if inFinish { finishCurve = newValue } else { lightCurve = newValue } }
    }
    private(set) var curveChannel: ToneChannel {
        get { pick.channel }
        set { pick.channel = newValue }
    }
    private(set) var lab: Bool {
        get { pick.lab }
        set { pick.lab = newValue }
    }
    private var open: Set<ToneChannel> {
        get { pick.open }
        set { pick.open = newValue }
    }
    /** The channels to pick from. Lightness is a level, and among the curves one of Lab's. */
    var channels: [ToneChannel] { section == .curve ? Self.curves(lab: lab) : ToneChannel.levels }
    private static func curves(lab: Bool) -> [ToneChannel] { lab ? ToneChannel.labCurves : ToneChannel.rgbCurves }
    var unit: CurveUnit { CurveUnit(channel, lab: section == .curve && lab) }
    var scale: any RulerScale { section == .curve ? CurveScale(dial: dial, unit: unit) : dial }
    var window: CurveWindow { section == .curve && channel.isColor && !wholeRange ? .near : .whole }
    var channel: ToneChannel { section == .curve ? curveChannel : levelsChannel }
    var dials: [ToneDial] { section == .curve ? ToneDial.curve : ToneDial.levels }
    var dial: ToneDial { section == .curve ? curveDial : levelsDial }

    /** The photo's, that of the part being edited, or Tone's. */
    private var tone: Tone {
        guard let owner else { return .none }
        return inFinish ? owner.params.finish.tone : owner.layers.layer?.adjust.tone ?? owner.params.tone
    }
    var levels: LevelsSetting { tone[levels: levelsChannel] }
    var points: [CurvePoint] { tone[curve: curveChannel] }
    /** The picked point; undo may have taken it away. */
    var point: Int { min(picked ?? grey ?? 0, points.count - 1) }
    var canRemove: Bool { point > 0 && point < points.count - 1 && point != grey }

    /** The point grey stands at on the curve of a or b. */
    var grey: Int? { section == .curve && channel.isColor ? points.firstIndex { $0.x == Tone.grey } : nil }
    var greyLocked: Bool { grey.map { points[$0].y == Tone.grey && !open.contains(channel) } ?? false }
    /** The picked point is grey, and grey is locked: there is nothing to turn. */
    var stuck: Bool { greyLocked && point == grey }

    func isEdited(_ c: ToneChannel) -> Bool {
        section == .curve ? !ToneCurves.isIdentity(tone[curve: c]) : tone[levels: c] != .none
    }

    /** Any curve of RGB, or of Lab: the other set works while it is out of sight. */
    func hasCurves(lab: Bool) -> Bool { Self.curves(lab: lab).contains { !ToneCurves.isIdentity(tone[curve: $0]) } }

    /** Anything of what is behind "Curve" in the row of names. */
    var isEdited: Bool { !tone.isIdentity }

    var canReset: Bool { isEdited(channel) || (section == .curve && open.contains(channel)) }

    // MARK: - Picking

    func show(_ s: LightSection) {
        guard s != lightSection, owner?.dragging != true else { return }
        lightSection = s
        opened()
    }

    /** Another part, or another tab, is on screen. */
    func opened() {
        picking = false
        picked = nil
        owner?.sectionChanged()
        refresh()
    }

    /** The curves of Lab instead of those of RGB, or back, each at the channel it was left on. */
    func show(lab on: Bool) {
        guard on != lab, owner?.dragging != true else { return }
        lab = on
        opened()
    }

    func pick(_ c: ToneChannel) {
        guard owner?.dragging != true else { return }
        if section == .curve {
            curveChannel = c
            picked = nil
        } else {
            levelsChannel = c
        }
        owner?.sectionChanged()
        refresh()
    }

    func toggleRange() {
        guard owner?.dragging != true else { return }
        wholeRange.toggle()
        if !window.shows(points[point].x) || !window.shows(points[point].y) { picked = nil }
    }

    func unlockGrey() {
        guard greyLocked, let grey else { return }
        open.insert(channel)
        picked = grey
        curveDial = .output
        UISelectionFeedbackGenerator().selectionChanged()
        owner?.notices.post(Notice(tr("Grey can shift now"), key: "grey"))
    }

    /** Grey is grey again, and stays it. */
    func lockGrey() {
        guard !greyLocked, let grey else { return }
        open.remove(channel)
        if points[grey].y != Tone.grey { step(params { $0[curve: curveChannel][grey].y = Tone.grey }) }
    }

    func pick(_ d: ToneDial) {
        guard owner?.dragging != true else { return }
        if section == .curve { curveDial = d } else { levelsDial = d }
    }

    // MARK: - Values

    func value(_ d: ToneDial) -> Float { section == .curve ? d.value(points[point], unit) : d.value(levels) }
    func text(_ d: ToneDial, turning: Bool = false) -> String { d.text(value(d), turning: turning, unit) }
    var range: ClosedRange<Float> { section == .curve ? dial.range(points, point, unit) : dial.range(levels) }

    /** What a double tap goes back to: a point goes onto the diagonal, the curve's ends into their corners. */
    func home(_ d: ToneDial) -> Float {
        guard section == .curve else { return d.home }
        let p = points[point]
        if d == .output { return ToneDial.input.value(p, unit) }
        if point == grey { return 0 }
        return point == 0 ? unit.shown(0) : point == points.count - 1 ? unit.shown(1) : ToneDial.output.value(p, unit)
    }

    func isHome(_ d: ToneDial) -> Bool { value(d) == home(d) }

    private func params(_ change: (inout Tone) -> Void) -> DevelopParams? {
        guard let owner, owner.photo != nil else { return nil }
        var p = owner.params
        if inFinish {
            change(&p.finish.tone)
            p.finish.on = true
            p.finish = p.finish.tidy
        } else if let id = owner.layers.layer?.id, let i = p.masks.firstIndex(where: { $0.id == id }) {
            change(&p.masks[i].adjust.tone)
        } else {
            change(&p.tone)
        }
        return p
    }

    private func with(_ d: ToneDial, _ v: Float, stepped: Bool = true) -> DevelopParams? {
        if stuck { return nil }
        return params {
            if section == .curve {
                $0[curve: curveChannel] = d.set(v, on: points, point, stepped: stepped, unit)
            } else {
                d.set(v, on: &$0[levels: levelsChannel], stepped: stepped)
            }
        }
    }

    func drag(to v: Float) { if let p = with(dial, v) { owner?.change(p, shown: with(dial, v, stepped: false)) } }
    func nudge(up: Bool) { step(with(dial, value(dial) + (up ? dial.nudge : -dial.nudge))) }
    func reset(_ d: ToneDial) { if point == grey { lockGrey() } else { step(with(d, home(d))) } }

    private func step(_ p: DevelopParams?) { if let p { owner?.apply(p) } }

    func resetChannel() {
        step(params {
            if section == .curve { $0[curve: curveChannel] = curveChannel.identity } else { $0[levels: levelsChannel] = .none }
        })
        if section == .curve { open.remove(curveChannel) }
        picked = nil
    }

    func removePoint() {
        guard canRemove else { return }
        let i = point
        step(params { $0[curve: curveChannel] = ToneCurves.remove(points, i) })
        picked = i - 1
    }

    func auto() {
        guard let found = histogram?.auto(levelsChannel) else { return say("There is nothing to stretch here") }
        var l = levels
        l.black = found.black
        l.white = found.white
        l.mid = 1
        guard l != levels else { return say("The levels already fill the range") }
        step(params { $0[levels: levelsChannel] = l })
    }

    private func say(_ text: String) { owner?.notices.post(Notice(tr(text), key: "auto")) }

    /** The graph for VoiceOver: from handle to handle of the levels. */
    func pickHandle(next: Bool) {
        let all = ToneDial.levels, i = all.firstIndex(of: levelsDial) ?? 0
        pick(all[min(max(i + (next ? 1 : -1), 0), all.count - 1)])
    }

    /** The same for the curve: from point to point, and a new one in the widest gap. */
    func pickPoint(next: Bool) { picked = min(max(point + (next ? 1 : -1), 0), points.count - 1) }

    func addPoint() {
        let p = points
        guard let i = (1..<p.count).max(by: { p[$0].x - p[$0 - 1].x < p[$1].x - p[$1 - 1].x }) else { return }
        let x = (p[i].x + p[i - 1].x) / 2
        guard let new = ToneCurves.add(p, x, ToneCurves.evaluate(p, x)) else { return }
        step(params { $0[curve: curveChannel] = new.points })
        picked = new.index
    }

    // MARK: - Fingers on the graph

    func grabs(x: Float, y: Float, width: Float, height: Float) -> Bool {
        guard !picking, owner?.photo != nil else { return false }
        let w = window, (x, y, width, height) = (w.at(x), w.at(y), width * w.zoom, height * w.zoom)
        return section == .curve ? ToneTouch.curve(points, x: x, y: y, width: width, height: height) != nil
            : ToneTouch.levels(levels, x: x, y: y, width: width) != nil
    }

    /** What a finger holds, where it took it, and the value it had there: the finger rarely lands on the very point. */
    private var held: (at: (x: Float, y: Float), from: (x: Float, y: Float))?
    private var tap: (index: Int, time: TimeInterval)?
    private var again = false
    private var moved = false
    private var fresh = false
    /** A finger is on the lock of grey, and where it came down: a tap opens it. */
    private var knock: (x: Float, y: Float)?

    /** A finger came down at a place of the graph (fractions, y upwards) that is [width] x [height] points. */
    func touch(x: Float, y: Float, width: Float, height: Float) {
        guard let owner, owner.photo != nil, !owner.dragging else { return }
        let w = window, (x, y, width, height) = (w.at(x), w.at(y), width * w.zoom, height * w.zoom)
        moved = false
        again = false
        fresh = false
        if section == .levels {
            guard let d = ToneTouch.levels(levels, x: x, y: y, width: width) else { return }
            levelsDial = d
            held = ((x, y), ((d == .mid ? levels.middle : d.value(levels)) / 255, 0))
        } else {
            guard let grab = ToneTouch.curve(points, x: x, y: y, width: width, height: height) else { return }
            var added: DevelopParams?
            switch grab {
            case let .point(i):
                picked = i
                if greyLocked, i == grey {
                    knock = (x, y)
                    return
                }
                again = tap.map { $0.index == i && ProcessInfo.processInfo.systemUptime - $0.time < 0.35 } ?? false
            case .line:
                guard let new = ToneCurves.add(points, x, ToneCurves.evaluate(points, x)) else { return }
                picked = new.index
                fresh = true
                added = params { $0[curve: curveChannel] = new.points }
            }
            owner.beginDrag()
            if let added { owner.change(added) }
            let p = points[point]
            held = ((x, y), (p.x, p.y))
        }
        if section == .levels { owner.beginDrag() }
        touching = true
    }

    func move(x: Float, y: Float, width: Float, height: Float) {
        let w = window, (x, y, width, height) = (w.at(x), w.at(y), width * w.zoom, height * w.zoom)
        if let k = knock, hypot((x - k.x) * width, (y - k.y) * height) > 10 { knock = nil }
        guard let held, let owner else { return }
        let dx = x - held.at.x, dy = y - held.at.y
        // A tap's finger is never quite still.
        guard moved || hypot(dx * width, dy * height) > 4 else { return }
        moved = true
        let to = (x: held.from.x + dx, y: held.from.y + dy)
        if section == .curve {
            let i = point, x = i == grey ? Tone.grey : w.kept(to.x), y = w.kept(to.y)
            if let p = params({ $0[curve: curveChannel] = ToneCurves.move(points, i, x, y) }) { owner.change(p) }
        } else {
            let v = to.x * 255
            let d = levelsDial, value = d == .mid ? levels.mid(at: v) : v
            if let p = with(d, value) { owner.change(p, shown: with(d, value, stepped: false)) }
        }
    }

    /** [cancelled]: the system took the finger away, which is no tap. */
    func lift(cancelled: Bool = false) {
        if cancelled { knock = nil }
        if knock != nil {
            knock = nil
            unlockGrey()
        }
        guard held != nil else { return }
        held = nil
        touching = false
        owner?.endDrag()
        guard section == .curve, !moved else {
            tap = nil
            return
        }
        if again {
            tap = nil
            if point == grey { lockGrey() } else { removePoint() }
        } else {
            // A second tap on a point just made isn't meant to take it away.
            tap = fresh ? nil : (point, ProcessInfo.processInfo.systemUptime)
        }
    }

    /** The dropper: a point for the tone at a place of the photo (fractions), on the curve as it is. */
    func pickTone(x: Float, y: Float) {
        picking = false
        guard let picture else { return }
        let v = picture.value(curveChannel, x: x, y: y)
        let p = points
        if let new = ToneCurves.add(p, v, ToneCurves.evaluate(p, v)) {
            picked = new.index
            step(params { $0[curve: curveChannel] = new.points })
        } else {
            picked = p.indices.min { abs(p[$0].x - v) < abs(p[$1].x - v) } ?? 0
        }
        if !window.shows(points[point].x) || !window.shows(points[point].y) { wholeRange = true }
        curveDial = .output
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: - The histogram

    /** What the graph's lower edge stands for: the picture as the channel shown gets it, without the light laid over it. Finish has that light, and all the rest, under it. */
    private func source(_ p: DevelopParams) -> DevelopParams {
        var s = p
        if inFinish {
            s.finish.tone = p.finish.tone.before(channel, inCurves: true)
            s.finish.on = true
            s.finish = s.finish.tidy
            return s
        }
        s.finish = .none
        if let id = owner?.layers.layer?.id, let i = p.masks.firstIndex(where: { $0.id == id }) {
            s.masks[i].adjust.tone = p.masks[i].adjust.tone.before(channel, inCurves: section == .curve)
            for k in s.masks.indices where k > i { s.masks[k].adjust.tone = .none }
        } else {
            s.tone = p.tone.before(channel, inCurves: section == .curve)
            for k in s.masks.indices { s.masks[k].adjust.tone = .none }
        }
        s.leaks = []
        s.filmLeaks = []
        s.imprint = nil
        s.flares = []
        s.fx = []
        return s
    }

    /** Makes the histogram again if what it is made of changed: turning the levels or the curve itself doesn't. */
    func refresh() {
        guard active, let owner, let photo = owner.photo else { return }
        let from = source(owner.params)
        if let madeOf, madeOf.key == photo.key, madeOf.params == from { return }
        task?.cancel()
        task = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled, let image = await owner.small(from), !Task.isCancelled else { return }
            let made = await Task.detached(priority: .userInitiated) {
                TonePicture(image).map { ($0, ToneHistogram($0)) }
            }.value
            guard !Task.isCancelled, let made else { return }
            picture = made.0
            histogram = made.1
            madeOf = (photo.key, from)
        }
    }

    /** Another layer, or the photo again: other levels and curves. */
    func turned() {
        picking = false
        open = []
        picked = nil
        refresh()
    }

    /** Another photo, or the editor closed. */
    func drop() {
        task?.cancel()
        picture = nil
        histogram = nil
        madeOf = nil
        picking = false
        // Of both: another photo's grey is locked wherever this one was left.
        lightCurve.open = []
        finishCurve.open = []
        picked = nil
    }

    // MARK: - Coming back after the app was ended

    /** What an EditSession keeps of them. */
    var kept: (section: String, channel: String) {
        (section.rawValue, channel.rawValue)
    }

    func restore(_ s: EditSession?) {
        let to = s?.section.flatMap(LightSection.init(rawValue:))
        if let c = s?.channel.flatMap(ToneChannel.init(rawValue:)) {
            if to == .curve {
                lab = ToneChannel.labCurves.contains(c)
                curveChannel = c
            } else if !c.isColor {
                levelsChannel = c
            }
        }
        if let to { lightSection = to }
    }
}
