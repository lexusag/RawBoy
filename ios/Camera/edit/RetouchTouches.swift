import RawBoyEngine
import UIKit

/** Fingers on the photo in the Retouch tab: a tap picks a face or a spot, in Heal a finger paints or moves a spot's source. */
@MainActor
final class RetouchTouches: NSObject {
    let paint = UIPanGestureRecognizer()
    var onStart: () -> Void = {}
    private let model: PhotoEditorModel
    private enum Doing { case none, stroke([CGPoint]), source(CGSize) }
    private var doing = Doing.none
    /** How near a finger must be to a spot or its source. */
    static let reach: CGFloat = 26

    init(_ model: PhotoEditorModel) {
        self.model = model
        super.init()
        paint.maximumNumberOfTouches = 1
        paint.addTarget(self, action: #selector(painted))
    }

    @objc private func painted(_ g: UIPanGestureRecognizer) {
        guard let place = model.retouchPlace else { return }
        let at = g.location(in: g.view)
        switch g.state {
        case .began:
            onStart()
            let t = g.translation(in: g.view), from = CGPoint(x: at.x - t.x, y: at.y - t.y)
            if let source = model.retouch.selected?.source, source.count == 2 {
                let p = place.screen(SIMD2(source[0], source[1]))
                if hypot(p.x - from.x, p.y - from.y) < Self.reach {
                    doing = .source(CGSize(width: p.x - from.x, height: p.y - from.y))
                    model.beginDrag()
                    return moved(at, place)
                }
            }
            // Beside the photo there is nothing to heal.
            guard place.image(from) != nil else { return doing = .none }
            doing = .stroke([from])
            moved(at, place)
        case .changed: moved(at, place)
        case .ended:
            moved(at, place)
            if case .stroke = doing { model.retouch.endPaint() }
            if case .source = doing { model.endDrag() }
            doing = .none
        case .cancelled, .failed:
            if case .stroke = doing { model.retouch.paint([]) }
            if case .source = doing { model.endDrag() }
            doing = .none
        default: break
        }
    }

    private func moved(_ at: CGPoint, _ place: RetouchPlace) {
        switch doing {
        case .none: break
        case let .source(off):
            if let p = place.image(CGPoint(x: at.x + off.width, y: at.y + off.height)) { model.retouch.source(to: p) }
        case var .stroke(points):
            guard let last = points.last, hypot(at.x - last.x, at.y - last.y) > 2 || points.count == 1 else { return }
            points.append(at)
            doing = .stroke(points)
            model.retouch.paint(points.compactMap(place.image))
        }
    }
}
