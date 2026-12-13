import XCTest

final class ThermalPolicyTests: XCTestCase {
    private func run(_ p: inout ThermalPolicy, thermal: ThermalLevel = .nominal, pressure: ThermalLevel = .nominal,
                     at t: TimeInterval, recording: Bool = false) -> [ThermalEvent] {
        p.set(thermal: thermal, pressure: pressure)
        return p.evaluate(now: t, recording: recording)
    }

    func testFairChangesNothing() {
        var p = ThermalPolicy()
        XCTAssertEqual(run(&p, pressure: .fair, at: 0), [.raised(.fair)])
        let a = p.actions
        XCTAssertFalse(a.throttleFps24 || a.lightPreview || a.indicator || a.pauseDevelop || a.blocksRecording)
    }

    func testSeriousShowsTheIndicatorAndSlowsDown() {
        var p = ThermalPolicy()
        XCTAssertEqual(run(&p, pressure: .serious, at: 0), [.raised(.serious)])
        let a = p.actions
        XCTAssertTrue(a.indicator && a.throttleFps24)
        XCTAssertFalse(a.lightPreview || a.pauseDevelop)
    }

    func testCriticalPausesTheDevelop() {
        var p = ThermalPolicy()
        _ = run(&p, thermal: .critical, at: 0)
        XCTAssertTrue(p.actions.pauseDevelop && p.actions.throttleFps24 && p.actions.lightPreview)
        XCTAssertFalse(p.actions.blocksRecording)
    }

    func testPowerPressureIsNotHeat() {
        XCTAssertEqual(ThermalLevel.serious.asHeat(factors: 2), .fair)
        XCTAssertEqual(ThermalLevel.critical.asHeat(factors: 2), .fair)
        XCTAssertEqual(ThermalLevel.shutdown.asHeat(factors: 2), .shutdown)
        XCTAssertEqual(ThermalLevel.critical.asHeat(factors: 2 | 1), .critical)
        XCTAssertEqual(ThermalLevel.serious.asHeat(factors: 8), .serious)
    }

    func testBatteryStressKeepsTheProtection() {
        XCTAssertEqual(ThermalLevel.serious.asHeat(factors: 16), .fair)
        XCTAssertEqual(ThermalLevel.critical.asHeat(factors: 16), .critical)
        XCTAssertEqual(ThermalLevel.critical.asHeat(factors: 2 | 16), .critical)
    }

    func testPowerStrainOnlySlowsDownAndLetsGoAfterTheCooldown() {
        var p = ThermalPolicy()
        p.set(thermal: .nominal, pressure: .fair, cameraStrain: true)
        _ = p.evaluate(now: 0, recording: false)
        let a = p.actions
        XCTAssertTrue(a.throttleFps24)
        XCTAssertFalse(a.lightPreview || a.indicator || a.pauseDevelop || a.blocksRecording)
        p.set(thermal: .nominal, pressure: .nominal)
        _ = p.evaluate(now: 1, recording: false)
        XCTAssertTrue(p.actions.throttleFps24 && p.needsTicks)
        _ = p.evaluate(now: 12, recording: false)
        XCTAssertFalse(p.actions.throttleFps24 || p.needsTicks)
    }

    func testTheHotterReadingWins() {
        var p = ThermalPolicy()
        _ = run(&p, thermal: .fair, pressure: .serious, at: 0)
        XCTAssertEqual(p.level, .serious)
        _ = run(&p, thermal: .critical, pressure: .nominal, at: 1)
        XCTAssertEqual(p.level, .critical)
    }

    func testLevelComesDownOnlyAfterTheCooldown() {
        var p = ThermalPolicy()
        _ = run(&p, pressure: .serious, at: 0)
        XCTAssertTrue(run(&p, pressure: .nominal, at: 1).isEmpty)
        XCTAssertEqual(p.level, .serious)
        XCTAssertTrue(run(&p, pressure: .nominal, at: 10.9).isEmpty)
        XCTAssertEqual(run(&p, pressure: .nominal, at: 11.1), [.cooled(.nominal)])
        XCTAssertFalse(p.actions.indicator)
    }

    func testAReadingBackAtTheLevelRestartsTheCooldown() {
        var p = ThermalPolicy()
        _ = run(&p, pressure: .serious, at: 0)
        _ = run(&p, pressure: .fair, at: 1)
        _ = run(&p, pressure: .serious, at: 5)
        // The cool-down timed from t=1 would be over; the reading went back up, so it starts again.
        _ = run(&p, pressure: .fair, at: 12)
        XCTAssertEqual(p.level, .serious)
        XCTAssertEqual(run(&p, pressure: .fair, at: 22.5), [.cooled(.fair)])
    }

    func testRisingIsImmediateEvenDuringACooldown() {
        var p = ThermalPolicy()
        _ = run(&p, pressure: .serious, at: 0)
        _ = run(&p, pressure: .fair, at: 1)
        XCTAssertEqual(run(&p, pressure: .critical, at: 2), [.raised(.critical)])
    }

    func testShutdownStopsARecordingAtOnceAndOnlyOnce() {
        var p = ThermalPolicy()
        XCTAssertEqual(run(&p, pressure: .shutdown, at: 0, recording: true), [.raised(.shutdown), .stopRecording(shutdown: true)])
        XCTAssertTrue(run(&p, pressure: .shutdown, at: 1, recording: true).isEmpty)
        XCTAssertTrue(p.actions.blocksRecording)
    }

    func testShutdownWithoutARecordingStopsNothing() {
        var p = ThermalPolicy()
        XCTAssertEqual(run(&p, pressure: .shutdown, at: 0), [.raised(.shutdown)])
    }

    func testCriticalStopsARecordingAfterTheGrace() {
        var p = ThermalPolicy()
        XCTAssertEqual(run(&p, pressure: .critical, at: 0, recording: true), [.raised(.critical)])
        XCTAssertTrue(run(&p, pressure: .critical, at: 19, recording: true).isEmpty)
        XCTAssertEqual(run(&p, pressure: .critical, at: 20.1, recording: true), [.stopRecording(shutdown: false)])
        XCTAssertTrue(run(&p, pressure: .critical, at: 30, recording: true).isEmpty)
    }

    func testTheGraceRunsFromTheRecordingStart_NotFromWhenCriticalBegan() {
        var p = ThermalPolicy()
        _ = run(&p, pressure: .critical, at: 0)
        // Recording starts long after the phone got critical: not stopped under the finger that started it.
        XCTAssertTrue(run(&p, pressure: .critical, at: 25, recording: true).isEmpty)
        XCTAssertTrue(run(&p, pressure: .critical, at: 44, recording: true).isEmpty)
        XCTAssertEqual(run(&p, pressure: .critical, at: 45.1, recording: true), [.stopRecording(shutdown: false)])
    }

    func testCoolingBelowCriticalResetsTheGrace() {
        var p = ThermalPolicy()
        _ = run(&p, pressure: .critical, at: 0, recording: true)
        _ = run(&p, pressure: .serious, at: 5, recording: true)
        _ = run(&p, pressure: .serious, at: 16, recording: true)
        XCTAssertEqual(p.level, .serious)
        _ = run(&p, pressure: .critical, at: 17, recording: true)
        XCTAssertTrue(run(&p, pressure: .critical, at: 36, recording: true).isEmpty)
        XCTAssertEqual(run(&p, pressure: .critical, at: 37.5, recording: true), [.stopRecording(shutdown: false)])
    }

    func testANewRecordingCanBeStoppedAgain() {
        var p = ThermalPolicy()
        _ = run(&p, pressure: .shutdown, at: 0, recording: true)
        _ = run(&p, pressure: .shutdown, at: 1, recording: false)
        XCTAssertEqual(run(&p, pressure: .shutdown, at: 2, recording: true), [.stopRecording(shutdown: true)])
    }

    func testTicksAreNeededWhileWarmAndNotWhenCool() {
        var p = ThermalPolicy()
        XCTAssertFalse(p.needsTicks)
        _ = run(&p, pressure: .fair, at: 0)
        XCTAssertTrue(p.needsTicks)
        _ = run(&p, pressure: .nominal, at: 1)
        XCTAssertTrue(p.needsTicks)
        _ = run(&p, pressure: .nominal, at: 12)
        XCTAssertEqual(p.level, .nominal)
        XCTAssertFalse(p.needsTicks)
    }
}
