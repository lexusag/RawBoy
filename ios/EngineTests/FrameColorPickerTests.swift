import XCTest
@testable import RawBoyEngine

/// Same cases as FrameColorPickerTest.kt and frameColorPicker.test.ts.
final class FrameColorPickerTests: XCTestCase {
    private func field(_ w: Int, _ h: Int, _ fn: (Int, Int) -> [Float]) -> [Float] {
        var a = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w { let c = fn(x, y); for k in 0..<3 { a[(y * w + x) * 3 + k] = c[k] } } }
        return a
    }

    private func pick(_ c: [Float]) -> [Float]? {
        FrameColorPicker.pick(rgb: field(64, 48) { _, _ in c }, width: 64, height: 48)
    }

    func testMatchingKeepsHue() {
        func match(_ c: [Float]) -> [Float]? {
            FrameColorPicker.pick(rgb: field(64, 48) { _, _ in c }, width: 64, height: 48, match: true)
        }
        let blue = match([0.15, 0.35, 0.9])!
        XCTAssertGreaterThan(blue[2], blue[0])
        let green = match([0.2, 0.7, 0.2])!
        XCTAssertGreaterThan(green[1], green[0])
        let orange = match([0.95, 0.5, 0.1])!
        XCTAssertGreaterThan(orange[0], orange[2])
        XCTAssertNil(match([0.5, 0.5, 0.5]))
    }

    func testBlueGivesWarm() {
        let led = pick([0.15, 0.35, 0.9])
        XCTAssertNotNil(led)
        XCTAssertGreaterThan(led![0], led![2])
    }

    func testGreenGivesRedMagenta() {
        let led = pick([0.2, 0.7, 0.2])
        XCTAssertNotNil(led)
        XCTAssertGreaterThan(led![0], led![1])
    }

    func testOrangeGivesCool() {
        let led = pick([0.95, 0.5, 0.1])
        XCTAssertNotNil(led)
        XCTAssertGreaterThan(led![2], led![0])
    }

    func testGreyBlackWhiteAndFaintTintFallBack() {
        for c in [[0.5, 0.5, 0.5], [0.02, 0.02, 0.02], [0.99, 0.99, 0.99], [0.52, 0.5, 0.5]] as [[Float]] {
            XCTAssertNil(pick(c))
        }
    }

    func testLargerAreaWins() {
        let a = field(64, 48) { x, _ in x < 48 ? [0.15, 0.35, 0.9] : [0.2, 0.7, 0.2] }
        let led = FrameColorPicker.pick(rgb: a, width: 64, height: 48)
        XCTAssertNotNil(led)
        XCTAssertGreaterThan(led![0], led![2])
    }

    func testLedColoursAreValidAndHueWraps() {
        for h in stride(from: 0, to: 360, by: 15) {
            let led = FrameColorPicker.ledColor(hueDeg: Float(h))
            XCTAssertEqual(led.max()!, 1, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(led.min()!, 0)
        }
        let a = FrameColorPicker.ledColor(hueDeg: 0), b = FrameColorPicker.ledColor(hueDeg: 360)
        for i in 0..<3 { XCTAssertEqual(a[i], b[i], accuracy: 1e-4) }
    }
}
