import Foundation

/**
 * The painted masks (BrushRaster) of one photo's layers, at the size of its working copy. While a stroke grows its raster is
 * brought up to it at once; anything else (undo, a mask moved with all its strokes, a photo just opened) is drawn in the
 * background, and the mask as it was stays until then: hundreds of dabs take longer than a frame. Thread-safe.
 */
public final class LayerRasters: @unchecked Sendable {
    /** The photo's features for the auto edge: made the first time they are asked for, ~40 MB, so kept only while someone paints. */
    private final class Guide: @unchecked Sendable {
        let picture: PreviewImage
        private let lock = NSLock()
        private var made: BrushGuide?

        init(_ picture: PreviewImage) { self.picture = picture }

        func get() -> BrushGuide {
            lock.withLock {
                if let made { return made }
                let g = BrushGuide.of(picture)
                made = g
                return g
            }
        }

        func drop() { lock.withLock { made = nil } }
    }

    private let guide: Guide
    private let lock = NSLock()
    private var made: [String: BrushRaster] = [:]
    /** What a layer's raster should show, while it is drawn in the background. */
    private var wanted: [String: [BrushStroke]] = [:]
    /** The layer that is being painted: the others let go of their work planes. */
    private var active: String?
    /** A mask drawn in the background is ready to be shown. Called on the main thread. */
    @MainActor public var onReady: (() -> Void)?

    /** Points of new strokes that are drawn at once. */
    private static let few = 16

    init(_ picture: PreviewImage) { guide = Guide(picture) }

    private func empty() -> BrushRaster {
        let guide = guide
        return BrushRaster(width: guide.picture.width, height: guide.picture.height) { guide.get() }
    }

    /** [layer] is about to be painted (nil: painting is over): what that needs is made ahead, off the main thread. */
    public func paint(_ layer: MaskLayer?) {
        let others = lock.withLock { () -> [BrushRaster] in
            active = layer?.id
            return made.filter { $0.key != layer?.id }.map(\.value)
        }
        for r in others { r.rest() }
        guard let layer else { return guide.drop() }
        Task.detached(priority: .userInitiated) { [self] in
            _ = guide.get()
            if layer.strokes.isEmpty { lock.withLock { if made[layer.id] == nil { made[layer.id] = empty() } } }
        }
    }

    /** For the screen: never waits. nil while a mask has yet to be drawn for the first time. */
    public func live(_ layer: MaskLayer) -> BrushRaster? {
        if let r = lock.withLock({ made[layer.id] }) {
            if r.grow(to: layer.strokes) { return r }
        } else if layer.strokes.reduce(0, { $0 + $1.points.count }) <= Self.few {
            let r = empty()
            r.sync(layer.strokes)
            lock.withLock { made[layer.id] = r }
            return r
        }
        let start = lock.withLock {
            defer { wanted[layer.id] = layer.strokes }
            return wanted[layer.id] == nil
        }
        if start { Task.detached(priority: .userInitiated) { [self] in await draw(layer.id) } }
        return lock.withLock { made[layer.id] }
    }

    private func draw(_ id: String) async {
        while let strokes = lock.withLock({ wanted[id] }) {
            let r = empty()
            r.sync(strokes)
            let done = lock.withLock { () -> Bool in
                guard let now = wanted[id] else { return true }  // dropped meanwhile
                made[id] = r
                if active != id { r.rest() }
                // Moved on while this one was drawn: it is shown, and the next one follows.
                guard now.map(\.id) == strokes.map(\.id) else { return false }
                wanted[id] = nil
                return true
            }
            await MainActor.run { onReady?() }
            if done { return }
        }
    }

    /** For a picture made off the main thread: waits until the mask is as [layer] has it. */
    public func now(_ layer: MaskLayer) -> BrushRaster? {
        guard !layer.strokes.isEmpty else { return nil }
        let kept = lock.withLock { made[layer.id] }
        if let kept, kept.shows(layer.strokes) { return kept }
        let r = empty()
        r.sync(layer.strokes)
        r.rest()
        if kept == nil { lock.withLock { if made[layer.id] == nil, wanted[layer.id] == nil { made[layer.id] = r } } }
        return r
    }

    /** Forgets the masks of layers that aren't in [ids]. */
    public func keep(_ ids: Set<String>) {
        lock.withLock {
            made = made.filter { ids.contains($0.key) }
            wanted = wanted.filter { ids.contains($0.key) }
        }
    }

    /** Another photo took the screen: a mask is drawn again when it is wanted. */
    public func drop() {
        keep([])
        lock.withLock { active = nil }
        guide.drop()
    }
}
