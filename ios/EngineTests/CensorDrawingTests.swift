import XCTest
@testable import RawBoyEngine

/** Drawing Censor covers on the photo: the shapes' handles and the brush's stabiliser (the web's CensorOverlay rules). */
final class CensorDrawingTests: XCTestCase {
    private let w: CGFloat = 3000
    private let h: CGFloat = 2000

    private func drag(_ s: CensorShape, _ handle: CensorShape.Handle, _ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat),
                      even: Bool = false) -> CensorShape {
        s.dragged(handle, from: CGPoint(x: from.0, y: from.1), to: CGPoint(x: to.0, y: to.1), even: even, w, h)
    }

    private func new(_ kind: CensorShape.Kind, angle: Float = 0) -> CensorShape {
        CensorShape(kind: kind, cx: 0.5, cy: 0.5, rx: CensorShape.minRadius, ry: CensorShape.minRadius, angle: angle)
    }

    func testANewEllipseGrowsFromItsMiddle() {
        let s = drag(new(.ellipse), .new, (1500, 1000), (1800, 850))
        XCTAssertEqual(s.cx, 0.5)
        XCTAssertEqual(s.cy, 0.5)
        XCTAssertEqual(s.rx, 0.1, accuracy: 1e-5)
        XCTAssertEqual(s.ry, 0.05, accuracy: 1e-5)
        let circle = drag(new(.ellipse), .new, (1500, 1000), (1800, 850), even: true)
        XCTAssertEqual(circle.rx, circle.ry)
    }

    func testANewRectangleGrowsFromTheCornerPressed() {
        // Up and to the left; on a photo turned a quarter the shape's own axes are swapped, the corners stay.
        for angle: Float in [0, 90] {
            let s = drag(new(.rect, angle: angle), .new, (1500, 1000), (900, 700))
            XCTAssertEqual(s.cx, 0.4, accuracy: 1e-5)
            XCTAssertEqual(s.cy, 0.425, accuracy: 1e-5)
            let (across, down) = angle == 0 ? (s.rx, s.ry) : (s.ry, s.rx)
            XCTAssertEqual(across, 0.1, accuracy: 1e-5)
            XCTAssertEqual(down, 0.05, accuracy: 1e-5)
        }
        let square = drag(new(.rect), .new, (1500, 1000), (900, 700), even: true)
        XCTAssertEqual(square.rx, square.ry)
        XCTAssertEqual(square.cy, 0.35, accuracy: 1e-5)
    }

    func testHandlesMoveSizeAndTurn() {
        let s = CensorShape(cx: 0.5, cy: 0.5, rx: 0.1, ry: 0.05, angle: 30)
        let moved = drag(s, .move, (1490, 1010), (1790, 810))
        XCTAssertEqual(moved.cx, 0.6, accuracy: 1e-5)
        XCTAssertEqual(moved.cy, 0.4, accuracy: 1e-5)
        // A handle dragged to where it lies changes nothing, and further out only its own radius.
        let end = s.point(1.5, 0, w, h)
        let longer = drag(s, .rx, (0, 0), (end.x, end.y))
        XCTAssertEqual(longer.rx, 0.15, accuracy: 1e-5)
        XCTAssertEqual(longer.ry, s.ry)
        let side = s.point(0, 1, w, h)
        XCTAssertEqual(drag(s, .ry, (0, 0), (side.x, side.y)).ry, s.ry, accuracy: 1e-5)
        XCTAssertEqual(drag(s, .turn, (0, 0), (1500, 1400)).angle, 90, accuracy: 1e-3)
        XCTAssertEqual(drag(s, .turn, (0, 0), (1900, 1090), even: true).angle, 15)
        XCTAssertEqual(drag(s, .ry, (0, 0), (1500, 1000)).ry, CensorShape.minRadius)
    }

    func testAStripeIsDrawnFromEndToEndAndBent() {
        let start = CensorShape(kind: .stripe, cx: 0.5, cy: 0.5, rx: CensorShape.minRadius)
        let s = drag(start, .new, (1500, 1000), (1500, 1600))
        XCTAssertEqual(s.angle, 90, accuracy: 1e-3)
        XCTAssertEqual(s.cy, 0.65, accuracy: 1e-5)
        XCTAssertEqual(s.rx, 0.1, accuracy: 1e-5)
        XCTAssertEqual(s.ry, 0.05)
        XCTAssertEqual(drag(start, .new, (1500, 1000), (2100, 1140), even: true).angle, 15)
        // Its square halfway to the end bends it, and lies on the middle line it draws.
        let flat = CensorShape(kind: .stripe, cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.05)
        let half = CensorShape(kind: .stripe, cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.05, bend: 50)
        let to = half.along(0.5, w, h)
        let bent = drag(flat, .bend, (1800, 1000), (to.x, to.y))
        XCTAssertEqual(bent.bend, 50, accuracy: 0.05)
        XCTAssertEqual(drag(bent, .bend, (1800, 1075), (1510, 1000)).bend, bent.bend)
        // At 100 it is a half circle: its ends lie straight across from its middle.
        let round = CensorShape(kind: .stripe, cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.05, bend: 100).along(1, w, h)
        XCTAssertEqual(round.x - 1500, round.y - 1000, accuracy: 0.01)
        // Its end pulled further out keeps the bend.
        let far = CensorShape(kind: .stripe, cx: 0.5, cy: 0.5, rx: 0.3, ry: 0.05, bend: 50).along(1, w, h)
        XCTAssertEqual(drag(half, .rx, (0, 0), (far.x, far.y)).rx, 0.3, accuracy: 1e-4)
        // Picked up by its knob it doesn't jump.
        let knob = bent.along(1.1, w, h)
        XCTAssertEqual(drag(bent, .turn, (knob.x, knob.y), (knob.x, knob.y)).angle, 0, accuracy: 1e-3)
        XCTAssertEqual(half.outline(w, h).map(\.y).max()!, 1000 + 0.10347 * 3000, accuracy: 1)
        XCTAssertEqual(half.outline(w, h, grow: 0.03).map(\.y).min()!, 1000 - 0.08 * 3000, accuracy: 0.01)
    }

    func testOutlinesLieOnTheShape() {
        let box = CensorShape(kind: .rect, cx: 0.5, cy: 0.5, rx: 0.1, ry: 0.05).outline(w, h)
        XCTAssertEqual(box.map(\.x).max()!, 1800, accuracy: 0.01)
        XCTAssertEqual(box.map(\.y).min()!, 850, accuracy: 0.01)
        // The corners are rounded: none of the points is the box's own corner.
        XCTAssertFalse(box.contains { $0.x > 1795 && $0.y < 855 })
        let circle = CensorShape(cx: 0.5, cy: 0.5, rx: 0.1, ry: 0.1).outline(w, h)
        XCTAssertTrue(circle.allSatisfy { abs(hypot($0.x - 1500, $0.y - 1000) - 300) < 0.01 })
    }

    func testTheStabiliserTrailsAndCatchesUp() {
        // Radius 1% of 3000 px: a point every 4.5 px.
        var plain = CensorStabiliser(at: .init(x: 0, y: 0), radius: 0.01, smoothing: 0, long: w)
        XCTAssertNil(plain.move(to: .init(x: 4, y: 0)))
        XCTAssertEqual(plain.move(to: .init(x: 10, y: 0))?.x, 10)
        XCTAssertNil(plain.end())
        var steady = CensorStabiliser(at: .init(x: 0, y: 0), radius: 0.01, smoothing: 100, long: w)
        let first = steady.move(to: .init(x: 100, y: 0))
        XCTAssertEqual(first?.x ?? 0, 12, accuracy: 1e-9)
        XCTAssertEqual(steady.end()?.x, 100)
    }
}
