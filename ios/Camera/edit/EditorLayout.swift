import SwiftUI
import UIKit

/** How the editor's parts lie on the screen (design page 40): the controls under the photo, or beside it when the phone lies on its side. */
struct EditorShape: Equatable {
    let wide: Bool
    /** A small screen held upright: less room for the panel. */
    let small: Bool
    /** What the parts lie in: held sideways all of the screen, for the rail stands beside the island. */
    let size: CGSize
    /** From the middle of the safe area to the middle of [size]. */
    let offset: CGSize
    /** Kept free at the right edge, where the island is when the phone lies the other way round. */
    let trailing: CGFloat

    init(_ geo: GeometryProxy, facing: EditorFacing.Side) {
        self.init(room: geo.size, insets: geo.safeAreaInsets, islandRight: facing == .islandRight)
    }

    init(room: CGSize, insets i: EdgeInsets, islandRight: Bool) {
        wide = room.width > room.height
        small = !wide && room.height < 700
        size = wide ? CGSize(width: room.width + i.leading + i.trailing, height: room.height + i.top + i.bottom) : room
        offset = wide ? CGSize(width: (i.trailing - i.leading) / 2, height: (i.bottom - i.top) / 2) : .zero
        trailing = wide ? (islandRight ? max(i.trailing, Self.edge) : Self.edge) : 0
    }

    private static let edge: CGFloat = 8
    static let rail: CGFloat = 62
    /** The tabs beside the photo. */
    static let wideTabs: CGFloat = 72

    /** Under the photo in every tab: the row of names with the air around it, the ruler, and the tabs. */
    var names: CGFloat { small ? 60 : 84 }
    var ruler: CGFloat { small ? 54 : 72 }
    var tab: CGFloat { small ? 48 : 56 }
    var panel: CGFloat { names + ruler + 4 + tab }

    /** What stays free under a panel that ends above the ruler: beside the photo the ruler, the buttons and the air around them. */
    var underPanel: CGFloat { wide ? ruler + 8 + 44 + 14 : ruler }

    /** The values and the tabs beside the photo; on an iPad there is more to give. */
    var side: CGFloat { (size.height > 600 ? 300 : 212) + 10 + Self.wideTabs }

    var photo: CGRect {
        if wide { return CGRect(x: Self.rail, y: 0, width: max(size.width - Self.rail - 12 - side - trailing, 1), height: size.height) }
        return CGRect(x: 4, y: 48, width: max(size.width - 8, 1), height: max(size.height - 48 - panel, 1))
    }
}

/**
 * The photo, the bar and the controls, in this order. The photo never moves while it is edited: its place comes from the screen
 * alone. The panel under it may be of any height, a tall one grows up over the photo's bottom.
 */
struct EditorLayout: Layout {
    let shape: EditorShape

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { shape.size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let o = bounds.origin, s = shape.size, photo = shape.photo
        subviews[0].place(at: CGPoint(x: o.x + photo.minX, y: o.y + photo.minY), proposal: .init(photo.size))
        if shape.wide {
            subviews[1].place(at: CGPoint(x: o.x + EditorShape.rail / 2, y: o.y), anchor: .top, proposal: .init(width: EditorShape.rail, height: s.height))
            subviews[2].place(at: CGPoint(x: o.x + s.width - shape.trailing, y: o.y), anchor: .topTrailing,
                              proposal: .init(width: shape.side, height: s.height))
        } else {
            subviews[1].place(at: o, proposal: .init(width: s.width, height: 44))
            subviews[2].place(at: CGPoint(x: o.x, y: o.y + s.height), anchor: .bottomLeading, proposal: .init(width: s.width, height: nil))
        }
    }
}

/** At which side the island is: turning the phone from one side to the other changes no size. */
@MainActor
final class EditorFacing: ObservableObject {
    enum Side { case other, islandRight }

    @Published private(set) var side: Side = .other
    private var watch: NSKeyValueObservation?

    init() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        update(scene)
        watch = scene.observe(\.effectiveGeometry) { [weak self] scene, _ in
            Task { @MainActor in self?.update(scene) }
        }
    }

    private func update(_ scene: UIWindowScene) {
        let now: Side = scene.effectiveGeometry.interfaceOrientation == .landscapeLeft ? .islandRight : .other
        if side != now { side = now }
    }
}
