import XCTest

final class ShakeMeterTests: XCTestCase {
    private func run(_ m: inout ShakeMeter, seconds: Double, gyro: (Double) -> Double, accel: Double = 0) {
        var t = 0.0
        while t < seconds {
            _ = m.update(time: t, rx: gyro(t), ry: 0, rz: 0, ax: accel, ay: 0, az: 0)
            t += 0.01
        }
    }

    func testSteadyHandIsZero() {
        var m = ShakeMeter()
        run(&m, seconds: 1) { _ in 0.01 }
        XCTAssertEqual(m.level, 0)
    }

    func testSteadyPanIsNotShake() {
        var m = ShakeMeter()
        run(&m, seconds: 1) { _ in 0.8 }
        XCTAssertEqual(m.level, 0)
    }

    func testShakeRaisesLevelAndSettlesBack() {
        var m = ShakeMeter()
        run(&m, seconds: 1) { 0.5 * sin($0 * 40) }
        XCTAssertEqual(m.level, 1)
        // Steady for longer than the window: closed again.
        var t = 1.0
        while t < 1.6 { _ = m.update(time: t, rx: 0, ry: 0, rz: 0, ax: 0, ay: 0, az: 0); t += 0.01 }
        XCTAssertEqual(m.level, 0)
    }

    func testLevelsAreEighths() {
        var m = ShakeMeter()
        run(&m, seconds: 1) { 0.1 * sin($0 * 40) }
        XCTAssertEqual(m.level * 8, (m.level * 8).rounded())
        XCTAssertGreaterThan(m.level, 0)
        XCTAssertLessThan(m.level, 1)
    }

    func testBadSamplesAreIgnored() {
        var m = ShakeMeter()
        XCTAssertNil(m.update(time: .nan, rx: 0, ry: 0, rz: 0, ax: 0, ay: 0, az: 0))
    }

    func testSteadyArcsAreAClosedCircle() {
        let a = ShakeMeter.arcs(level: 0, time: 3)
        XCTAssertEqual(a.gapDegrees, 0)
        XCTAssertTrue(a.offsets.allSatisfy { $0.x == 0 && $0.y == 0 })
    }

    func testArcsOpenAndMoveWithLevel() {
        let lo = ShakeMeter.arcs(level: 0.25, time: 1.3)
        let hi = ShakeMeter.arcs(level: 1, time: 1.3)
        XCTAssertGreaterThan(hi.gapDegrees, lo.gapDegrees)
        XCTAssertLessThanOrEqual(hi.offsets.map { max(abs($0.x), abs($0.y)) }.max()!, 6.0001)
        XCTAssertEqual(ShakeMeter.arcs(level: 1, time: 1.3).offsets[0].x, hi.offsets[0].x)
    }
}
