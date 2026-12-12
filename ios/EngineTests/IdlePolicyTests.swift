import XCTest

final class IdlePolicyTests: XCTestCase {
    private func inputs(_ edit: (inout IdleInputs) -> Void = { _ in }) -> IdleInputs {
        var i = IdleInputs()
        edit(&i)
        return i
    }

    private func stages(at times: [TimeInterval], _ i: IdleInputs) -> [IdleStage] {
        var policy = IdlePolicy(now: 0)
        return times.map { policy.evaluate(now: $0, i).stage }
    }

    func testSlowsAt30DimsAt60SleepsAt90() {
        XCTAssertEqual(stages(at: [29, 30, 59, 60, 89, 90, 900], inputs()),
                       [.awake, .slow, .slow, .dimmed, .dimmed, .asleep, .asleep])
    }

    func testHalfTheTimeWhenWarmOrInLowPowerMode() {
        for i in [inputs { $0.thermal = .fair }, inputs { $0.thermal = .serious }, inputs { $0.lowPower = true }] {
            XCTAssertEqual(stages(at: [14, 15, 30, 45], i), [.awake, .slow, .dimmed, .asleep])
        }
    }

    func testSomethingGoingOnStartsTheClockOver() {
        var policy = IdlePolicy(now: 0)
        XCTAssertEqual(policy.evaluate(now: 70, inputs()).stage, .dimmed)
        XCTAssertEqual(policy.evaluate(now: 71, inputs { $0.busy = true }).stage, .awake)
        XCTAssertEqual(policy.evaluate(now: 100, inputs()).stage, .awake)
        XCTAssertEqual(policy.evaluate(now: 101, inputs()).stage, .slow)
    }

    func testActivityWakes() {
        var policy = IdlePolicy(now: 0)
        XCTAssertEqual(policy.evaluate(now: 95, inputs()).stage, .asleep)
        policy.activity(now: 96)
        XCTAssertEqual(policy.stage, .awake)
        XCTAssertEqual(policy.evaluate(now: 125, inputs()).stage, .awake)
        XCTAssertEqual(policy.evaluate(now: 126, inputs()).stage, .slow)
    }

    func testTripodHasNoStages() {
        XCTAssertEqual(stages(at: [30, 90, 900], inputs { $0.tripod = true; $0.thermal = .serious }),
                       [.awake, .awake, .awake])
    }

    func testTheChargerKeepsItAwakeUnlessTheSettingIsOff() {
        XCTAssertEqual(stages(at: [30, 90, 900], inputs { $0.charging = true }), [.awake, .awake, .awake])
        XCTAssertEqual(stages(at: [30, 90], inputs { $0.charging = true; $0.noSavingOnCharger = false }), [.slow, .asleep])
    }

    func testHeatOnTheChargerWarnsOnceThenStepsDownFromThere() {
        var policy = IdlePolicy(now: 0)
        let cool = inputs { $0.charging = true }
        let warm = inputs { $0.charging = true; $0.thermal = .fair }
        XCTAssertEqual(policy.evaluate(now: 600, cool).stage, .awake)
        // Idle for ten minutes: the warning first, not straight to sleep.
        let first = policy.evaluate(now: 601, warm)
        XCTAssertTrue(first.warnHeat)
        XCTAssertEqual(first.stage, .awake)
        let rest = [615, 616, 631, 646].map { policy.evaluate(now: $0, warm) }
        XCTAssertEqual(rest.map(\.stage), [.awake, .slow, .dimmed, .asleep])
        XCTAssertEqual(rest.map(\.warnHeat), [false, false, false, false])
        // Cooling doesn't wake it; a touch does, and the charger holds again.
        XCTAssertEqual(policy.evaluate(now: 700, cool).stage, .asleep)
        policy.activity(now: 701)
        XCTAssertEqual(policy.evaluate(now: 900, cool).stage, .awake)
    }

    func testHeatOnTheChargerNeedsSomeIdleTimeFirst() {
        var policy = IdlePolicy(now: 0)
        let warm = inputs { $0.charging = true; $0.thermal = .serious }
        XCTAssertFalse(policy.evaluate(now: 14, warm).warnHeat)
        XCTAssertTrue(policy.evaluate(now: 15, warm).warnHeat)
    }

    func testATouchDoesNotBringTheHeatWarningBack() {
        var policy = IdlePolicy(now: 0)
        let warm = inputs { $0.charging = true; $0.thermal = .fair }
        XCTAssertTrue(policy.evaluate(now: 15, warm).warnHeat)
        policy.activity(now: 16)
        // No second warning, but the stages still step down.
        let after = [31.0, 46, 61, 76].map { policy.evaluate(now: $0, warm) }
        XCTAssertEqual(after.map(\.warnHeat), [false, false, false, false])
        XCTAssertEqual(after.map(\.stage), [.awake, .slow, .dimmed, .asleep])
    }

    func testANewWarmSpellOnTheChargerWarnsAgain() {
        let warm = inputs { $0.charging = true; $0.thermal = .fair }
        for over in [inputs { $0.charging = true }, inputs { $0.thermal = .fair },
                     inputs { $0.charging = true; $0.thermal = .fair; $0.noSavingOnCharger = false }] {
            var policy = IdlePolicy(now: 0)
            XCTAssertTrue(policy.evaluate(now: 15, warm).warnHeat)
            _ = policy.evaluate(now: 16, over)
            policy.activity(now: 17)
            XCTAssertTrue(policy.evaluate(now: 32, warm).warnHeat)
        }
    }

    func testCoolingDownDoesNotWake() {
        var policy = IdlePolicy(now: 0)
        XCTAssertEqual(policy.evaluate(now: 30, inputs { $0.thermal = .fair }).stage, .dimmed)
        XCTAssertEqual(policy.evaluate(now: 31, inputs()).stage, .dimmed)
    }

    func testVoiceOverNeverDimsOrSleeps() {
        XCTAssertEqual(stages(at: [30, 90, 900], inputs { $0.assistive = true }), [.slow, .slow, .slow])
    }

    func testStageRatesAndDimming() {
        XCTAssertEqual([IdleStage.awake, .slow, .dimmed, .asleep].map(\.fps), [nil, 15, 10, nil])
        XCTAssertEqual([IdleStage.awake, .slow, .dimmed, .asleep].map(\.dim), [0, 0, 0.6, 0.75])
    }

    func testWhenThePhoneMayNotLock() {
        func keeps(recording: Bool = false, saving: Bool = false, active: Bool = true, viewfinder: Bool = true,
                   charging: Bool = false, noSaving: Bool = true, keepOn: Bool = false) -> Bool {
            IdlePolicy.keepsScreenOn(recording: recording, saving: saving, active: active, viewfinder: viewfinder,
                                     charging: charging, noSavingOnCharger: noSaving, keepScreenOn: keepOn)
        }
        XCTAssertTrue(keeps(recording: true, active: false, viewfinder: false))
        XCTAssertTrue(keeps(saving: true))
        XCTAssertTrue(keeps(charging: true))
        XCTAssertFalse(keeps(charging: true, noSaving: false))
        XCTAssertTrue(keeps(keepOn: true))
        XCTAssertFalse(keeps())
        // The gallery left open, or no camera access: the system's Auto-Lock.
        XCTAssertFalse(keeps(viewfinder: false, charging: true, keepOn: true))
        XCTAssertFalse(keeps(active: false, keepOn: true))
    }

    func testAMoveIsThreeDegreesOfGravity() {
        let down = (x: 0.0, y: -1.0, z: 0.0)
        func tilted(_ degrees: Double) -> (x: Double, y: Double, z: Double) {
            (x: sin(degrees * .pi / 180), y: -cos(degrees * .pi / 180), z: 0)
        }
        XCTAssertFalse(IdlePolicy.moved(from: down, to: tilted(2.9)))
        XCTAssertTrue(IdlePolicy.moved(from: down, to: tilted(3.1)))
        XCTAssertFalse(IdlePolicy.moved(from: down, to: (0, 0, 0)))
    }
}
