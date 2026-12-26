import RawBoyEngine
import SwiftUI

/** The Crop tab of the open photo: its frame, angle and tilts. The values stay with PhotoEditorModel, as ToneEditor's do. */
@MainActor
final class CropEditor: ObservableObject {
    weak var owner: PhotoEditorModel?

    @Published private(set) var dial: CropDial = .straighten
    /** The shape the frame is held to; free, any. */
    @Published private(set) var aspect: CropAspect = .free
    /** The shape stands on its short side. */
    @Published private(set) var portrait = true
    @Published private(set) var touching = false

    static let aspects: [CropAspect] = [.free, .original, .square, .r5x4, .r4x3, .r3x2, .r16x9]

    /** The whole picture the frame lies on, in pixels. */
    var frame: (width: Int, height: Int) {
        guard let owner, let photo = owner.photo else { return (0, 0) }
        let lens = photo.copy.lensFor(owner.params.withoutCrop())
        return (lens.outputWidth, lens.outputHeight)
    }

    var crop: CropRect { owner?.params.crop ?? CropMath.full }
    private var ratio: Double? {
        let f = frame
        return f.height > 0 ? aspect.ratio(frameWidth: f.width, frameHeight: f.height, portrait: portrait) : nil
    }

    /** The change is this tab's own. */
    private var changing = false

    private func apply(_ p: DevelopParams) {
        changing = true
        owner?.apply(p)
        changing = false
    }

    /** The photo was turned or cut by undo, a paste or a revert: the shape follows, or lets go. */
    func geometryChanged() {
        guard !changing, aspect != .free else { return }
        let f = frame
        if let standing = CropDial.standing(crop, aspect, frameWidth: f.width, frameHeight: f.height) { portrait = standing } else { aspect = .free }
    }

    // MARK: - Values

    func pick(_ d: CropDial) {
        if owner?.dragging != true { dial = d }
    }

    func value(_ d: CropDial) -> Float { owner?.params[keyPath: d.path] ?? 0 }

    private func with(_ d: CropDial, _ v: Float, stepped: Bool = true) -> DevelopParams? {
        guard let owner, owner.photo != nil else { return nil }
        var p = owner.params
        d.set(v, on: &p, stepped: stepped)
        return p
    }

    func turn(to v: Float) { if let p = with(dial, v) { owner?.change(p, shown: with(dial, v, stepped: false)) } }
    func set(_ d: CropDial, to v: Float) { if let p = with(d, v) { apply(p) } }

    // MARK: - Buttons

    /** The frame [f] times as big around its middle, in its shape, inside the picture (VoiceOver's way to set it). */
    func scale(by f: Float) {
        guard let owner, owner.photo != nil else { return }
        apply(owner.params.withCrop(Self.scaled(owner.params.crop, by: f)))
    }

    static func scaled(_ c: CropRect, by f: Float) -> CropRect {
        var w = (c.right - c.left) * f, h = (c.bottom - c.top) * f
        // Neither side past the picture, nor under a tenth of it: both by the same factor, so the shape stays.
        let k = min(1 / w, 1 / h, 1) * max(0.1 / min(w, h), 1)
        w = min(w * k, 1)
        h = min(h * k, 1)
        let left = min(max((c.left + c.right) / 2 - w / 2, 0), 1 - w)
        let top = min(max((c.top + c.bottom) / 2 - h / 2, 0), 1 - h)
        return CropRect(left, top, left + w, top + h)
    }

    func rotate() {
        guard let owner, owner.photo != nil else { return }
        var p = CropMath.rotatePerspective(owner.params, quarterTurns: 1)
        p.rotation = (p.rotation + 1) % 4
        portrait.toggle()
        apply(p.withCrop(CropMath.rotate(p.crop, quarterTurns: 1)))
    }

    func flip() {
        guard let owner, owner.photo != nil else { return }
        apply(CropMath.flip(owner.params, vertical: false))
    }

    /** The shape the photo has, or had when it was picked. */
    func set(_ a: CropAspect) {
        if aspect == .free || a == .original { portrait = frame.height >= frame.width }
        aspect = a
        reshape()
    }

    func turnShape() {
        portrait.toggle()
        reshape()
    }

    private func reshape() {
        guard let owner, owner.photo != nil else { return }
        let f = frame
        // Original is the whole picture again, not the largest piece as large as the last one.
        let from = aspect == .original && portrait == (f.height >= f.width) ? CropMath.full : crop
        apply(owner.params.withCrop(CropMath.withAspect(from, ratio: ratio, frameWidth: f.width, frameHeight: f.height)))
    }

    // MARK: - Fingers on the frame

    private var held: (handle: CropMath.Handle, from: CropRect)?
    /** How near a finger has to come to an edge, in points. */
    static let reach: CGFloat = 26

    /** What a finger at a place of the picture (fractions) of [size] points would take; nil: nothing, it goes to the photo. */
    func handle(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> CropMath.Handle? {
        let h = CropMath.handleAt(crop, x: Float(x), y: Float(y), tolX: Float(Self.reach / size.width), tolY: Float(Self.reach / size.height))
        // The whole picture has nowhere to go.
        return h == .move && crop.isFull ? nil : h
    }

    func touch(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) {
        guard let owner, owner.photo != nil, !owner.dragging, let h = handle(x, y, size) else { return }
        held = (h, crop)
        touching = true
        owner.beginDrag()
    }

    /** [dx], [dy]: how far the finger went, in fractions of the picture. */
    func move(_ dx: CGFloat, _ dy: CGFloat) {
        guard let owner, let held else { return }
        let f = frame
        owner.change(owner.params.withCrop(CropMath.drag(held.from, handle: held.handle, dx: Float(dx), dy: Float(dy), ratio: ratio,
                                                         frameWidth: f.width, frameHeight: f.height)))
    }

    func lift() {
        guard held != nil else { return }
        held = nil
        touching = false
        owner?.endDrag()
    }

    /** Another photo. */
    func drop() {
        held = nil
        touching = false
        aspect = .free
        dial = .straighten
    }
}

/** The frame over the whole picture: thirds, corners, and what is cut off darkened. */
struct CropFrame: View {
    @ObservedObject var crop: CropEditor
    /** Has the values: the frame follows them. */
    @ObservedObject var model: PhotoEditorModel

    var body: some View {
        let c = crop.crop
        Canvas { context, size in
            let r = CGRect(x: CGFloat(c.left) * size.width, y: CGFloat(c.top) * size.height,
                           width: CGFloat(c.width) * size.width, height: CGFloat(c.height) * size.height)
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(r)
            context.fill(outside, with: .color(.black.opacity(crop.touching ? 0.45 : 0.6)), style: FillStyle(eoFill: true))
            var thirds = Path()
            for i in 1...2 {
                let t = CGFloat(i) / 3
                thirds.move(to: CGPoint(x: r.minX + r.width * t, y: r.minY))
                thirds.addLine(to: CGPoint(x: r.minX + r.width * t, y: r.maxY))
                thirds.move(to: CGPoint(x: r.minX, y: r.minY + r.height * t))
                thirds.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * t))
            }
            context.stroke(thirds, with: .color(.white.opacity(0.55)), lineWidth: 1)
            context.stroke(Path(r), with: .color(.white.opacity(0.7)), lineWidth: 1)
            let arm = min(26, r.width / 3, r.height / 3), i = r.insetBy(dx: 1.5, dy: 1.5)
            var corners = Path()
            for (x, dx) in [(i.minX, arm), (i.maxX, -arm)] {
                for (y, dy) in [(i.minY, arm), (i.maxY, -arm)] {
                    corners.move(to: CGPoint(x: x + dx, y: y))
                    corners.addLine(to: CGPoint(x: x, y: y))
                    corners.addLine(to: CGPoint(x: x, y: y + dy))
                }
            }
            context.stroke(corners, with: .color(.white), lineWidth: 4)
        }
        .accessibilityElement()
        .accessibilityLabel(tr("Crop frame"))
        .accessibilityValue(tr("%s of the width, %s of the height", "\(Int((c.width * 100).rounded()))%", "\(Int((c.height * 100).rounded()))%"))
        // VoiceOver's swipe up and down: the frame grows and shrinks around its middle, in its shape.
        .accessibilityAdjustableAction { crop.scale(by: $0 == .increment ? 1.1 : 1 / 1.1) }
        .accessibilityIdentifier("editor.cropFrame")
        .overlay { CropTouches(crop: crop).padding(-CropTouches.margin).accessibilityHidden(true) }
    }
}

/** UIKit, so that a touch that takes nothing goes on to the photo under the frame. */
private struct CropTouches: UIViewRepresentable {
    /** Around the picture, for the edges that lie on its own. */
    static let margin: CGFloat = 20
    let crop: CropEditor

    func makeUIView(context: Context) -> Surface { Surface(crop) }
    func updateUIView(_ view: Surface, context: Context) {}

    final class Surface: UIView {
        private let crop: CropEditor
        private var finger: UITouch?
        private var from = CGPoint.zero

        init(_ crop: CropEditor) {
            self.crop = crop
            super.init(frame: .zero)
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("not from a nib") }

        private var picture: CGRect { bounds.insetBy(dx: CropTouches.margin, dy: CropTouches.margin) }

        private func place(_ p: CGPoint) -> CGPoint {
            let r = picture
            return CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard bounds.contains(point), picture.width > 0, picture.height > 0 else { return false }
            let p = place(point), size = picture.size
            return MainActor.assumeIsolated { crop.handle(p.x, p.y, size) != nil }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard finger == nil, let t = touches.first else { return }
            finger = t
            from = place(t.location(in: self))
            crop.touch(from.x, from.y, picture.size)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            let p = place(finger.location(in: self))
            crop.move(p.x - from.x, p.y - from.y)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            self.finger = nil
            crop.lift()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }

        /** The frame goes away under the finger: the drag must end all the same. */
        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            if window == nil, finger != nil {
                finger = nil
                crop.lift()
            }
        }
    }
}
