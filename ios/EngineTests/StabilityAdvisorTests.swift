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

    // MARK: - "Hold still" (ShakeDetector, HoldStillHint)

    /** Feeds 20 Hz samples; the gyro flips sign each sample (shake) unless `pan`. Returns the times reported. */
    private func shake(
        _ detector: inout ShakeDetector, from start: Double = 0, duration: Double,
        gyro: Double = 0, accel: Double = 0, pan: Bool = false
    ) -> [Double] {
        var reports: [Double] = []
        for i in 0...Int((duration * 20).rounded()) {
            let t = start + Double(i) / 20
            let sign: Double = pan || i % 2 == 0 ? 1 : -1
            if detector.update(time: t, rx: gyro * sign, ry: 0, rz: 0, ax: accel, ay: 0, az: 0) { reports.append(t) }
        }
        return reports
    }

    func testShakeThresholds() {
        var detector = ShakeDetector()
        XCTAssertTrue(shake(&detector, duration: 3, gyro: 0.12, accel: 0.05).isEmpty)
        detector.reset()
        XCTAssertFalse(shake(&detector, duration: 3, gyro: 0.2).isEmpty)
        detector.reset()
        XCTAssertFalse(shake(&detector, duration: 3, accel: 0.08).isEmpty)
    }

    func testSteadyPanIsNotShake() {
        var detector = ShakeDetector()
        XCTAssertTrue(shake(&detector, duration: 4, gyro: 0.8, pan: true).isEmpty)
    }

    func testShakeMustLastASecondThenRepeatsOncePerSecond() {
        var detector = ShakeDetector()
        XCTAssertTrue(shake(&detector, duration: 0.9, gyro: 0.3).isEmpty)
        detector.reset()
        let reports = shake(&detector, duration: 4, gyro: 0.3)
        XCTAssertEqual(reports.count, 3)
        XCTAssertGreaterThanOrEqual(reports[0], 1.0)
        XCTAssertGreaterThanOrEqual(reports[1] - reports[0], 1.0 - 1e-9)
    }

    func testOneJoltDoesNotCount() {
        var detector = ShakeDetector()
        XCTAssertTrue(shake(&detector, duration: 1, gyro: 0.02).isEmpty)
        XCTAssertTrue(shake(&detector, from: 1.05, duration: 0.1, gyro: 1.5, accel: 0.4).isEmpty)
        XCTAssertTrue(shake(&detector, from: 1.2, duration: 2, gyro: 0.02).isEmpty)
    }

    func testGapInSamplesStartsAfresh() {
        var detector = ShakeDetector()
        XCTAssertTrue(shake(&detector, duration: 0.9, gyro: 0.3).isEmpty)
        XCTAssertTrue(shake(&detector, from: 5, duration: 0.9, gyro: 0.3).isEmpty)
    }

    private func conditions(_ change: (inout HoldStillHint.Conditions) -> Void = { _ in }) -> HoldStillHint.Conditions {
        var c = HoldStillHint.Conditions(
            burstComing: true, capturing: false, stabilityAvailable: true,
            manualPanelOpen: false, screenAway: false, noticeUp: false)
        change(&c)
        return c
    }

    func testHoldStillGates() {
        let closed: [HoldStillHint.Conditions] = [
            conditions { $0.burstComing = false }, conditions { $0.capturing = true },
            conditions { $0.stabilityAvailable = false }, conditions { $0.manualPanelOpen = true },
            conditions { $0.screenAway = true }, conditions { $0.noticeUp = true },
        ]
        var hint = HoldStillHint()
        for c in closed { XCTAssertFalse(hint.offer(at: 10, c)) }
        // A refused offer costs neither a show nor the cooldown.
        XCTAssertEqual(hint.shows, 0)
        XCTAssertTrue(hint.offer(at: 11, conditions()))
    }

    func testHoldStillCooldownAndMaxShows() {
        var hint = HoldStillHint()
        XCTAssertTrue(hint.offer(at: 100, conditions()))
        XCTAssertFalse(hint.offer(at: 159.9, conditions()))
        XCTAssertTrue(hint.offer(at: 160, conditions()))
        XCTAssertTrue(hint.offer(at: 220, conditions()))
        XCTAssertFalse(hint.offer(at: 1000, conditions()))
        XCTAssertEqual(hint.shows, HoldStillHint.maxShows)
    }

    func testHoldStillDismissedStaysAway() {
        var hint = HoldStillHint()
        XCTAssertTrue(hint.offer(at: 0, conditions()))
        hint.dismiss()
        XCTAssertFalse(hint.offer(at: 500, conditions()))
    }

    // MARK: - Long Exposure's sharp subject note (SharpSubjectNote)

    func testSharpSubjectNoteOnEnteringOnly() {
        var note = SharpSubjectNote()
        XCTAssertFalse(note.update(applies: false, at: 0))
        XCTAssertTrue(note.update(applies: true, at: 1))
        XCTAssertFalse(note.update(applies: true, at: 100))
        XCTAssertFalse(note.update(applies: false, at: 101))
        XCTAssertTrue(note.update(applies: true, at: 102))
        XCTAssertFalse(note.update(applies: false, at: 103))
        // Back within the minute: quiet.
        XCTAssertFalse(note.update(applies: true, at: 104))
    }

    // MARK: - Long Exposure's hand-held note (HandheldHint)

    private func handheld(_ change: (inout HandheldHint.Conditions) -> Void = { _ in }) -> HandheldHint.Conditions {
        var c = HandheldHint.Conditions(
            longExposure: true, state: .handheld, stabilityAvailable: true, capturing: false,
            manualPanelOpen: false, screenAway: false, noticeUp: false)
        change(&c)
        return c
    }

    func testHandheldHintGates() {
        let closed: [HandheldHint.Conditions] = [
            handheld { $0.longExposure = false }, handheld { $0.state = .braced }, handheld { $0.state = .tripod },
            handheld { $0.stabilityAvailable = false }, handheld { $0.capturing = true },
            handheld { $0.manualPanelOpen = true }, handheld { $0.screenAway = true }, handheld { $0.noticeUp = true },
        ]
        var hint = HandheldHint()
        for c in closed { XCTAssertFalse(hint.offer(at: 10, c)) }
        XCTAssertEqual(hint.shows, 0)
        XCTAssertTrue(hint.offer(at: 11, handheld()))
    }

    func testHandheldHintIsRare() {
        var hint = HandheldHint()
        XCTAssertTrue(hint.offer(at: 100, handheld()))
        XCTAssertFalse(hint.offer(at: 159.9, handheld()))
        XCTAssertTrue(hint.offer(at: 160, handheld()))
        XCTAssertTrue(hint.offer(at: 220, handheld()))
        XCTAssertFalse(hint.offer(at: 1000, handheld()))
        var tapped = HandheldHint()
        XCTAssertTrue(tapped.offer(at: 0, handheld()))
        tapped.dismiss()
        XCTAssertFalse(tapped.offer(at: 500, handheld()))
    }
}
