import RawBoyEngine
import SwiftUI

/** What the viewfinder's vertical swipe changes, and where it stands (design page 17). */
struct SwipeValue: Equatable {
    enum Kind: Equatable { case ev, shutter }
    let kind: Kind
    /** EV in thirds, or an index into the shutter stops. */
    var index: Int
    let range: ClosedRange<Int>
    /** Where the ticks stand while the finger holds them, between two steps too; nil = at `index`. */
    var position: Double?
}

/** A viewfinder drag in progress: its locked direction and, for a vertical one, the value it moves. */
struct SwipeDrag {
    /** nil once the drag is given up (a pinch, a recording…): it does nothing until the finger lifts. */
    var axis: ViewfinderSwipe.Axis?
    var value: SwipeValue?
    /** Points down the screen the finger had moved when the direction locked. */
    var travelAtLock = 0.0
    /** The value when the drag began, to go back to if two fingers turn it into a pinch. */
    var startIndex = 0
}

/**
 * The swipe's ruler at the viewfinder's right edge (design page 17): a yellow mark and its value stay at the middle, and
 * the third-stop ticks move past them with the finger (up = higher values, which wait below), whole stops written beside
 * the long ones. The ticks fade to nothing towards the top and the bottom. It has no backing, only a shadow that keeps
 * it readable on a bright picture. It takes no touches.
 */
struct SwipeRuler: View {
    let value: SwipeValue
    /** The value as the yellow bubble writes it. */
    let text: String
    /** A whole stop's number. */
    let label: (Int) -> String

    private static let width: CGFloat = 60
    private static let longTick: CGFloat = 14
    private static let shortTick: CGFloat = 8
    private static let markWidth: CGFloat = 20

    var body: some View {
        ZStack(alignment: .trailing) {
            Canvas { context, size in
                let spacing = ViewfinderSwipe.pointsPerStep
                let position = value.position ?? Double(value.index)
                let middle = size.height / 2
                guard let shown = DialMath.visible(position: position, spacing: spacing, reach: middle + 12,
                                                   range: value.range) else { return }
                for i in shown {
                    let y = middle + CGFloat(DialMath.offset(of: i, position: position, spacing: spacing))
                    // Full stops are every third one, in both scales.
                    let major = i % 3 == 0
                    let length = major ? Self.longTick : Self.shortTick
                    let tick = CGRect(x: size.width - length, y: y - 0.75, width: length, height: 1.5)
                    context.fill(Path(tick), with: .color(.white.opacity(major ? 1 : 0.75)))
                    // The number beside the bubble is the bubble's.
                    if major, abs(y - middle) > 18 {
                        context.draw(Text(label(i)).font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundColor(.white), at: CGPoint(x: size.width - Self.longTick - 4, y: y),
                                     anchor: .trailing)
                    }
                }
            }
            .frame(width: Self.width)
            // The column is fixed: larger type would clip "1/8000".
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            // Over the whole height: full only at the middle.
            .mask(LinearGradient(colors: [.clear, .black, .clear], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.9), radius: 1)
            .shadow(color: .black.opacity(0.6), radius: 3)
            HStack(spacing: 6) {
                Text(text)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(NoticeColors.lock))
                Rectangle().fill(NoticeColors.lock).frame(width: Self.markWidth, height: 2.5)
            }
            .shadow(color: .black.opacity(0.5), radius: 2)
        }
        .frame(width: 140, alignment: .trailing)
    }
}
