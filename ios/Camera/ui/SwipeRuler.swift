import RawBoyEngine
import SwiftUI

/** What the viewfinder's vertical swipe changes, and where it stands (design page 17). */
struct SwipeValue: Equatable {
    enum Kind: Equatable { case ev, shutter }
    let kind: Kind
    /** EV in thirds, or an index into the shutter stops. */
    var index: Int
    let range: ClosedRange<Int>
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
 * The swipe's ruler at the viewfinder's right edge (design page 17): the whole range as third-stop ticks spread over its
 * height (higher values above), whole stops written beside the long ones, and a yellow mark with the value that moves
 * along it with the finger. It has no backing, only a shadow that keeps it readable on a bright picture. It takes no
 * touches.
 */
struct SwipeRuler: View {
    let value: SwipeValue
    /** The value as the yellow bubble writes it. */
    let text: String
    /** A whole stop's number; nil writes none (landscape). */
    var label: ((Int) -> String)?

    private static let width: CGFloat = 60
    private static let longTick: CGFloat = 14
    private static let shortTick: CGFloat = 8
    private static let markWidth: CGFloat = 20
    /** Clear above the first tick and below the last: half the bubble. */
    private static let inset: CGFloat = 16

    /** Points between two steps on a ruler `height` tall, which is also the finger's travel for one step. */
    static func step(height: CGFloat, range: ClosedRange<Int>) -> Double {
        Double(max(height - 2 * inset, 1)) / Double(max(range.count - 1, 1))
    }

    var body: some View {
        GeometryReader { geo in
            let gap = CGFloat(Self.step(height: geo.size.height, range: value.range))
            let y = { (i: Int) in Self.inset + CGFloat(value.range.upperBound - i) * gap }
            ZStack(alignment: .topTrailing) {
                Canvas { context, size in
                    for i in value.range {
                        // Full stops are every third one, in both scales.
                        let major = i % 3 == 0
                        let length = major ? Self.longTick : Self.shortTick
                        let tick = CGRect(x: size.width - length, y: y(i) - 0.75, width: length, height: 1.5)
                        context.fill(Path(tick), with: .color(.white.opacity(major ? 1 : 0.75)))
                        // The number under the bubble is the bubble's.
                        if major, let label, abs(y(i) - y(value.index)) > 16 {
                            context.draw(Text(label(i)).font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundColor(.white), at: CGPoint(x: size.width - Self.longTick - 4, y: y(i)),
                                         anchor: .trailing)
                        }
                    }
                }
                .frame(width: Self.width)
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
                .frame(height: 26)
                .offset(y: y(value.index) - 13)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
        }
        .frame(width: 140)
    }
}
