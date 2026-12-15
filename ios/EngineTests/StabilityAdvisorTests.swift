import XCTest

final class StabilityAdvisorTests: XCTestCase {
    private func feedSteady(
        _ advisor: inout StabilityAdvisor,
        start: Double,
        duration: Double,
        hz: Double = 20,
        gyro: Double,
        accel: Double
    ) -> StabilityState {
        let steps = Int((duration * hz).rounded())
        var last = advisor.state
        for i in 0...steps {
            let t = start + Double(i) / hz
            last = advisor.update(time: t, rx: gyro, ry: 0, rz: 0, ax: accel, ay: 0, az: 0)
        }
        return last
    }

    func testStartsHandheldAndRequiresMinWindowBeforePromotion() {
        var advisor = StabilityAdvisor(windowSeconds: 1.5, minWindowSeconds: 0.8, minSamples: 5)
        XCTAssertEqual(advisor.state, .handheld)
        // Zero motion for only 0.5 s is not enough to promote to tripod yet.
        let early = feedSteady(&advisor, start: 0, duration: 0.5, gyro: 0, accel: 0)
        XCTAssertEqual(early, .handheld)
        // Continuing past minWindowSeconds (0.8 s) promotes to tripod.
        let promoted = feedSteady(&advisor, start: 0.55, duration: 0.4, gyro: 0, accel: 0)
        XCTAssertEqual(promoted, .tripod)
    }

    func testClassifiesHandheldBracedAndTripod() {
        var advisor = StabilityAdvisor()
        // High handheld jitter stays handheld.
        let handheld = feedSteady(&advisor, start: 0, duration: 1.6, gyro: 0.14, accel: 0.05)
        XCTAssertEqual(handheld, .handheld)
        XCTAssertEqual(advisor.advice.maxShutterLabel, "1/30s")
        XCTAssertEqual(advisor.advice.suggestedFrames, 4)

        // Moderate tremor settles into braced once window drains.
        let braced = feedSteady(&advisor, start: 1.65, duration: 1.6, gyro: 0.04, accel: 0.015)
        XCTAssertEqual(braced, .braced)
        XCTAssertEqual(advisor.advice.maxShutterLabel, "1/8s")
        XCTAssertEqual(advisor.advice.suggestedFrames, 8)

        // Very steady surface settles into tripod.
        let tripod = feedSteady(&advisor, start: 3.3, duration: 1.6, gyro: 0.005, accel: 0.002)
        XCTAssertEqual(tripod, .tripod)
        XCTAssertEqual(advisor.advice.maxShutterLabel, "1s")
        XCTAssertEqual(advisor.advice.suggestedFrames, 8)
    }

    func testHysteresisPreventsFlickeringBetweenStates() {
        var advisor = StabilityAdvisor()
        // Enter tripod cleanly.
        XCTAssertEqual(feedSteady(&advisor, start: 0, duration: 1.6, gyro: 0.004, accel: 0.002), .tripod)

        // Noise between tripodEnter (0.015) and tripodExit (0.030) stays tripod.
        XCTAssertEqual(feedSteady(&advisor, start: 1.65, duration: 1.6, gyro: 0.022, accel: 0.011), .tripod)

        // Crossing tripodExit (0.030) drops to braced.
        XCTAssertEqual(feedSteady(&advisor, start: 3.3, duration: 1.6, gyro: 0.045, accel: 0.018), .braced)

        // Noise between bracedEnter (0.065) and bracedExit (0.110) stays braced.
        XCTAssertEqual(feedSteady(&advisor, start: 4.95, duration: 1.6, gyro: 0.085, accel: 0.030), .braced)

        // Crossing bracedExit (0.110) drops to handheld.
        XCTAssertEqual(feedSteady(&advisor, start: 6.6, duration: 1.6, gyro: 0.14, accel: 0.055), .handheld)

        // Returning to 0.085 (above bracedEnter 0.065) stays handheld until below bracedEnter.
        XCTAssertEqual(feedSteady(&advisor, start: 8.25, duration: 1.6, gyro: 0.085, accel: 0.030), .handheld)
    }

    func testSuddenSpikeDropsImmediatelyToHandheld() {
        var advisor = StabilityAdvisor()
        XCTAssertEqual(feedSteady(&advisor, start: 0, duration: 1.6, gyro: 0.003, accel: 0.001), .tripod)

        // Single sharp pickup spike drops to handheld immediately.
        let afterSpike = advisor.update(time: 1.65, rx: 0.45, ry: 0, rz: 0, ax: 0.01, ay: 0, az: 0)
        XCTAssertEqual(afterSpike, .handheld)
    }

    func testNonMonotonicTimeAndReset() {
        var advisor = StabilityAdvisor()
        XCTAssertEqual(feedSteady(&advisor, start: 10.0, duration: 1.2, gyro: 0.002, accel: 0.001), .tripod)

        // Timestamp going backwards resets the window and state safely.
        let afterJump = advisor.update(time: 1.0, rx: 0, ry: 0, rz: 0, ax: 0, ay: 0, az: 0)
        XCTAssertEqual(afterJump, .handheld)

        advisor.reset()
        XCTAssertEqual(advisor.state, .handheld)
    }
}
