import CoreGraphics
import RawBoyEngine
import SwiftUI

/** The tabs of a series' editor. */
enum SeriesTab: String, CaseIterable {
    case look, adjust, clip, crop

    var title: String {
        switch self {
        case .look: "Look"
        case .adjust: "Adjust"
        case .clip: "Clip"
        case .crop: "Crop"
        }
    }

    var icon: String {
        switch self {
        case .look: "camera.filters"
        case .adjust: "slider.horizontal.3"
        case .clip: "play"
        case .crop: "crop"
        }
    }
}

/**
 * The editor of a RAW series: one develop for all its frames, the piece of it that is kept and how fast it plays. Everything is
 * saved in the package's manifest as it is changed; the frames are never written to. What it shows is developed from light
 * copies of some of the frames; the video is made from the originals (`SeriesExports`).
 */
@MainActor
final class SeriesEditorModel: ObservableObject {
    /** What Undo goes through. */
    private struct State: Equatable {
        var params: DevelopParams
        var series: TimelapseManifest.Series
    }

    @Published private(set) var manifest: TimelapseManifest
    @Published private(set) var picture: CGImage?
    /** Nil until the first frame is decoded. */
    @Published private(set) var params: DevelopParams?
    @Published private(set) var strip: [CGImage] = []
    @Published private(set) var missing = false
    @Published private(set) var playing = false
    /** The frame shown, of all of them. */
    @Published private(set) var index = 0
    @Published var tab = SeriesTab.adjust
    @Published var dial = EditDial.exposure
    @Published private(set) var dragging = false
    @Published var notices: [Notice] = []

    private(set) var source: SeriesSource?
    private var defaults = DevelopParams()
    private(set) var shot: DevelopParams?
    private var undone: [State] = []
    private var done: [State] = []
    private var atDrag: State?
    private var dragValue: Float?
    private var loading: Task<Void, Never>?
    private var drawing: Task<Void, Never>?
    private var again = false
    private var player: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    /** The original develop is held up for comparison. */
    @Published var comparing = false { didSet { if comparing != oldValue { draw() } } }

    /** Long side of the picture under the finger. */
    private static let side = 1600
    private static let stripFrames = 10
    /** Pictures a second while the preview plays. */
    private static let playRate = 12.0

    init(_ given: TimelapseManifest) {
        // The package may know more by now than the screen that opens it.
        let manifest = TimelapseStore.load(given.id) ?? given
        self.manifest = manifest
        source = SeriesSource(manifest)
        missing = source == nil
    }

    var series: TimelapseManifest.Series { manifest.series ?? .init(interval: 1, planned: 0, format: .compressed) }
    var count: Int { source?.count ?? manifest.frameCount }
    var picked: [Int] { series.picked(count: count) }
    var clipSeconds: Double { Double(picked.count) / Double(max(1, series.fps)) }
    /** Where in the clip the frame shown is. */
    var clock: Double {
        let first = picked.first ?? 0
        return Double(max(0, index - first) / max(1, series.every)) / Double(max(1, series.fps))
    }
    var canUndo: Bool { !done.isEmpty && !dragging }
    var canRedo: Bool { !undone.isEmpty && !dragging }
    var edited: Bool { params != shot }

    // MARK: - Opening

    func open() {
        guard source != nil, loading == nil else { return }
        loading = Task {
            await waitForShot()
            guard !Task.isCancelled, let source else { return }
            do {
                let (defaults, shot, params, width, height) = try await Task.detached(priority: .userInitiated) { [edited = series.edited] in
                    let copy = try source.firstCopy()
                    let shot = try SeriesSource.decode(source.shot(), copy.defaults)
                    return (copy.defaults, shot, try edited.map { try SeriesSource.decode($0, copy.defaults) } ?? shot,
                            copy.preview.fullWidth, copy.preview.fullHeight)
                }.value
                self.defaults = defaults
                self.shot = shot
                self.params = params
                if manifest.width == 0 || manifest.height == 0 { sized(width, height) }
                index = picked.first ?? 0
                draw()
            } catch {
                missing = true
                return
            }
            await makeStrip()
        }
    }

    /** A series that was cut short before its first frame was looked at doesn't know its size, and couldn't be cropped. */
    private func sized(_ width: Int, _ height: Int) {
        (manifest.width, manifest.height) = (width, height)
        guard var kept = TimelapseStore.load(manifest.id), kept.width == 0 || kept.height == 0 else { return }
        (kept.width, kept.height) = (width, height)
        try? TimelapseStore.save(kept)
    }

    /** A series just shot gets its develop as soon as its first frame is through the camera's queue: a second or two. */
    private func waitForShot() async {
        for _ in 0..<20 where series.shot == nil && Date().timeIntervalSince(manifest.created) < 60 {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let kept = TimelapseStore.load(manifest.id) else { return }
            if kept.series?.shot != nil {
                manifest = kept
                source = SeriesSource(kept)
            }
        }
    }

    func close() {
        stop()
        loading?.cancel()
        drawing?.cancel()
        save(now: true)
    }

    /** The frames of the strip and of the playing preview: decoded once, as light copies. */
    private func makeStrip() async {
        guard let source, let state else { return }
        var out: [CGImage] = []
        for n in 0..<min(Self.stripFrames, count) {
            guard !Task.isCancelled else { return }
            let at = count <= 1 ? 0 : n * (count - 1) / max(1, min(Self.stripFrames, count) - 1)
            guard let image = await Task.detached(priority: .utility, operation: { try? await source.thumb(at, state) }).value else { continue }
            out.append(image)
            strip = out
        }
    }

    // MARK: - The picture

    private var state: String? { (comparing ? shot : params).flatMap(SeriesSource.encode) }

    /** Draws the frame shown; while one is being drawn only the last wish is kept. */
    private func draw() {
        again = true
        guard drawing == nil else { return }
        drawing = Task {
            while again, !Task.isCancelled {
                again = false
                guard let source, let state else { break }
                let at = index, light = playing || scrubbing
                let made = await Task.detached(priority: .userInitiated) {
                    light ? try? await source.thumb(at, state) : try? await source.image(at, state, side: Self.side)
                }.value
                if let made, !Task.isCancelled { picture = made }
            }
            drawing = nil
        }
    }

    private(set) var scrubbing = false

    /** Shows the frame at [fraction] of the series; [resting] when the finger is up. */
    func scrub(to fraction: Double, resting: Bool = false) {
        stop()
        scrubbing = !resting
        index = nearest(min(max(Int(fraction * Double(count)), 0), count - 1), light: !resting)
        draw()
    }

    /** While it moves, only frames with a light copy are shown: decoding each one takes most of a second. */
    private func nearest(_ i: Int, light: Bool) -> Int {
        guard light, let have = source?.lightFrames, !have.isEmpty else { return i }
        return have.min { abs($0 - i) < abs($1 - i) } ?? i
    }

    func togglePlay() { playing ? stop() : play() }

    private func play() {
        guard let source, params != nil, picked.count > 1 else { return }
        playing = true
        let clip = picked, rate = Self.playRate
        // As many pictures as the clip has seconds for, up to what fits in memory; the clip's own speed is kept.
        let n = min(SeriesSource.lightKept, clip.count, max(2, Int(clipSeconds * rate)))
        let frames = (0..<n).map { clip[$0 * (clip.count - 1) / (n - 1)] }
        let step = max(1 / rate, clipSeconds / Double(n))
        player = Task {
            while !Task.isCancelled {
                for at in frames {
                    let start = Date()
                    guard let state, !Task.isCancelled else { return }
                    let made = await Task.detached(priority: .userInitiated) { try? await source.thumb(at, state) }.value
                    guard !Task.isCancelled else { return }
                    index = at
                    if let made { picture = made }
                    let rest = min(step, 0.5) - Date().timeIntervalSince(start)
                    if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
                }
            }
        }
    }

    func stop() {
        guard playing else { return }
        player?.cancel()
        player = nil
        playing = false
        draw()
    }

    // MARK: - Changes

    private var now: State? { params.map { State(params: $0, series: series) } }

    private func remember(_ s: State) {
        done.append(s)
        if done.count > 100 { done.removeFirst() }
        undone = []
    }

    private func put(_ s: State) {
        params = s.params
        manifest.series = s.series
        draw()
        save()
    }

    func undo() {
        guard let now, let last = done.popLast() else { return }
        undone.append(now)
        put(last)
    }

    func redo() {
        guard let now, let next = undone.popLast() else { return }
        done.append(now)
        put(next)
    }

    /** One step for Undo. */
    func apply(_ change: (inout DevelopParams) -> Void) {
        guard let now, var p = params else { return }
        change(&p)
        guard p != now.params else { return }
        remember(now)
        params = p
        draw()
        save()
    }

    func applySeries(_ change: (inout TimelapseManifest.Series) -> Void) {
        guard let now else { return }
        var s = series
        change(&s)
        guard s != now.series else { return }
        remember(now)
        manifest.series = s
        save()
    }

    func resetAll() {
        guard let shot else { return }
        apply { $0 = shot }
    }

    // MARK: - Adjust

    var dials: [EditDial] {
        EditDial.main(raw: true, shot: shot) + [.whites, .blacks, .tint, .localContrast] + EditDial.detail + [EditDial.grain(params), .bloom]
    }

    /** Where the dials stand at 0: as shot, or as the film picked since develops it. */
    private var home: DevelopParams? { params.flatMap { base($0.lookPick) } }

    func value(_ d: EditDial) -> Float {
        guard let params, let home else { return 0 }
        return d == dial && dragging ? dragValue ?? d.value(params, from: home) : d.value(params, from: home)
    }
    func homeValue(_ d: EditDial) -> Float { home.map(d.home) ?? 0 }
    func range(_ d: EditDial) -> ClosedRange<Float> { home.map(d.range) ?? d.limits }
    func isHome(_ d: EditDial) -> Bool { params.flatMap { p in home.map { d.isHome(p, $0) } } ?? true }
    var adjusted: Bool { dials.contains { !isHome($0) } }

    func beginDrag() {
        guard !dragging, let now else { return }
        stop()
        atDrag = now
        dragging = true
    }

    func drag(to v: Float) {
        guard dragging, var p = params, let home else { return }
        dial.set(v, on: &p, from: home)
        dragValue = v
        params = p
        draw()
    }

    func endDrag() {
        guard dragging else { return }
        dragging = false
        dragValue = nil
        if let atDrag, atDrag.params != params { remember(atDrag) }
        atDrag = nil
        save()
    }

    func set(_ d: EditDial, _ v: Float) {
        guard let home else { return }
        apply { d.set(v, on: &$0, from: home) }
    }

    func reset(_ d: EditDial) { set(d, homeValue(d)) }
    func nudge(_ d: EditDial, up: Bool) { set(d, value(d) + (up ? d.nudge : -d.nudge)) }

    // MARK: - Look

    private var shotLook: LookPick? { LookPick(series.look) }
    var look: LookPick? { params.flatMap { LookPick($0.lookPick) } ?? shotLook }

    func isPicked(_ c: LookCard) -> Bool {
        guard let look else { return c.pick == nil }
        return look.same(look: shotLook) ? c.pick == nil : look.same(look: c.pick)
    }

    /** The series as shot, with another film: the difference between the two looks laid over it, as the photo editor does. */
    private func base(_ text: String?) -> DevelopParams? {
        guard let shot else { return nil }
        guard let pick = LookPick(text), let shotLook else { return shot }
        func developed(_ l: LookPick) -> DevelopParams {
            var p = LookApplier.apply(defaults, look: l.look, strength: l.strength, adjust: .none, hasFace: false)
            p.monoFx = l.kind == .mono
            return p
        }
        return LookBase.with(shot, old: developed(shotLook), new: developed(pick), pick: pick, hasSkin: false)
    }

    func pick(_ c: LookCard) {
        guard let params, !isPicked(c), let old = base(params.lookPick), let new = base(c.pick?.text) else { return }
        apply { $0 = LookBase.carry($0, from: old, to: new) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: - Crop

    /** Read from the crop itself, so that it is right after opening, Undo and Reset too. */
    var shape: FrameAspect? {
        guard let c = params?.crop, let s = shot?.crop, c != s else { return .full }
        let w = s.right - s.left, h = s.bottom - s.top
        return FrameAspect.of(keptWidth: (c.right - c.left) / w, keptHeight: (c.bottom - c.top) / h,
                              width: Int(Float(manifest.width) * w), height: Int(Float(manifest.height) * h))
    }
    private var cropAtDrag: CropRect?

    func setShape(_ a: FrameAspect) {
        guard manifest.width > 0, let shot else { return }
        apply { p in
            if a == .full { return p = p.withCrop(shot.crop) }
            // Inside what was in the frame when it was shot, digital zoom included.
            let s = shot.crop, w = s.right - s.left, h = s.bottom - s.top
            let c = FrameAspect.cropRect(a, width: Int(Float(manifest.width) * w), height: Int(Float(manifest.height) * h))
            p = p.withCrop(CropRect(s.left + c.left * w, s.top + c.top * h, s.left + c.right * w, s.top + c.bottom * h))
        }
    }

    /** Moves the cut over the picture with the finger: [dx], [dy] as fractions of what is shown. */
    func moveCrop(dx: Double, dy: Double) {
        guard var p = params else { return }
        if cropAtDrag == nil {
            beginDrag()
            cropAtDrag = p.crop
        }
        guard let c = cropAtDrag else { return }
        let w = c.right - c.left, h = c.bottom - c.top
        let left = min(max(c.left - Float(dx) * w, 0), 1 - w), top = min(max(c.top - Float(dy) * h, 0), 1 - h)
        p = p.withCrop(CropRect(left, top, left + w, top + h))
        params = p
        draw()
    }

    func endCrop() {
        cropAtDrag = nil
        endDrag()
    }

    var cropped: Bool { params?.crop != shot?.crop }

    // MARK: - Trim

    private var trimAtDrag: State?

    func beginTrim() {
        stop()
        trimAtDrag = now
    }

    /** At least two frames stay. */
    private var gap: Double { min(1, 2 / Double(max(2, count))) }

    func setTrimStart(_ v: Double) {
        manifest.series?.trimStart = min(max(0, v), series.trimEnd - gap)
        scrub(to: series.trimStart)
    }

    func setTrimEnd(_ v: Double) {
        manifest.series?.trimEnd = max(min(1, v), series.trimStart + gap)
        scrub(to: max(0, series.trimEnd - 1 / Double(max(1, count))))
    }

    func endTrim() {
        if let trimAtDrag, trimAtDrag.series != series { remember(trimAtDrag) }
        trimAtDrag = nil
        scrub(to: (Double(index) + 0.5) / Double(max(1, count)), resting: true)
        save()
    }

    // MARK: - Keeping

    /** What the export develops with. */
    var exportState: String? { params.flatMap(SeriesSource.encode) }

    private func save(now: Bool = false) {
        saving?.cancel()
        guard let params else { return }
        var m = manifest
        m.series?.edited = params == shot ? nil : SeriesSource.encode(params)
        m.fps = Double(series.fps)
        m.duration = clipSeconds
        manifest = m
        let write = {
            // The export may have marked the package meanwhile: only what the editor changes is written.
            guard var kept = TimelapseStore.load(m.id), let edits = m.series else { return }
            kept.series?.takeEdits(from: edits)
            kept.fps = m.fps
            kept.duration = m.duration
            try? TimelapseStore.save(kept)
        }
        if now {
            write()
            if let source, let state = m.series?.edited ?? m.series?.shot {
                Task.detached(priority: .utility) {
                    if let jpeg = await source.cover(state) { try? jpeg.write(to: TimelapseStore.coverURL(m.id), options: .atomic) }
                }
            }
        } else {
            saving = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { write() }
            }
        }
    }
}
