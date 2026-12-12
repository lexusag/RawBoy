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
 * The swipe's ruler at the viewfinder's right edge: the value's name, third-stop ticks that scroll under a fixed yellow
 * cursor (higher values above), a dot at EV 0, and the value in a yellow pill beside the cursor. It takes no touches.
 */
struct SwipeRuler: View {
    let title: String
    let text: String
    let value: SwipeValue

    private static let tickGap: CGFloat = 10
    private static let width: CGFloat = 44
    /** The title and its spacing above the ticks: the pill drops by half of it to stand beside the cursor. */
    private static let titleHeight: CGFloat = 18

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(.black)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(NoticeColors.lock))
                .offset(y: Self.titleHeight / 2)
            VStack(spacing: 4) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(height: Self.titleHeight - 4)
                    .padding(.horizontal, 2)
                ticks
            }
            .padding(.vertical, 8)
            .frame(width: Self.width)
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: Self.width / 2))
        }
        .foregroundStyle(.white)
    }

    private var ticks: some View {
        Canvas { context, size in
            let middle = size.height / 2
            for i in value.range {
                let y = middle - CGFloat(i - value.index) * Self.tickGap
                if y < 1 || y > size.height - 1 { continue }
                // Full stops are every third one, in both scales.
                let major = i % 3 == 0
                let half: CGFloat = major ? 10 : 6
                let fade = 1 - 0.7 * abs(y - middle) / middle
                let tick = CGRect(x: size.width / 2 - half, y: y - 0.75, width: 2 * half, height: 1.5)
                context.fill(Path(tick), with: .color(.white.opacity(fade)))
                if i == 0, value.kind == .ev {
                    let dot = CGRect(x: size.width / 2 - half - 7, y: y - 2, width: 4, height: 4)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(fade)))
                }
            }
            let cursor = CGRect(x: size.width / 2 - 13, y: middle - 1.25, width: 26, height: 2.5)
            context.fill(Path(cursor), with: .color(NoticeColors.lock))
        }
    }
}
