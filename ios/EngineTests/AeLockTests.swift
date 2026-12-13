import XCTest

/** The exposure-only lock of the long press and the lock button (`Camera/capture/AeLock.swift`). */
final class AeLockTests: XCTestCase {
    private var lock = AeLock()

    func testNothingLocksByItself() {
        lock.cameraStarted(now: 0)
        lock.frame(adjusting: false, now: 5)
        XCTAssertFalse(lock.isOn)
        XCTAssertFalse(lock.isWaiting)
    }

    func testLongPressLocksUntilReleased() {
        lock.longPress(buttonLocked: false, ready: true)
        XCTAssertTrue(lock.isOn)
        lock.release()
        XCTAssertFalse(lock.isOn)
    }

    func testNothingLocksUnderTheButtonOrBeforeTheCameraRuns() {
        lock.longPress(buttonLocked: true, ready: true)
        lock.longPress(buttonLocked: false, ready: false)
        XCTAssertFalse(lock.isOn)
    }

    /** A lens switch takes the lock off the old camera and puts it on the new one once AE has settled. */
    func testARestartedLockWaitsForAutoExposure() {
        lock.longPress(buttonLocked: false, ready: true)
        lock.cameraRestarts()
        lock.cameraStarted(now: 10)
        lock.frame(adjusting: false, now: 10.5)
        XCTAssertFalse(lock.isOn)
        lock.frame(adjusting: true, now: 11.5)
        XCTAssertFalse(lock.isOn)
        lock.frame(adjusting: false, now: 11.6)
        XCTAssertTrue(lock.isOn)
        XCTAssertFalse(lock.isWaiting)
    }

    func testAnUnsettledSceneLocksAfterTheLongestWait() {
        lock.longPress(buttonLocked: false, ready: true)
        lock.cameraRestarts()
        lock.cameraStarted(now: 0)
        lock.frame(adjusting: true, now: AeLock.maxSettle)
        XCTAssertTrue(lock.isOn)
    }

    /** Without a restart, a lock that holds stays as it was: it never waits for new metering. */
    func testALockHeldWithoutARestartDoesNotWait() {
        lock.longPress(buttonLocked: false, ready: true)
        lock.cameraStarted(now: 20)
        XCTAssertFalse(lock.isWaiting)
        XCTAssertTrue(lock.isOn)
    }

    /** A second press and hold lets auto exposure meter the new point before locking again. */
    func testAPressAtAPointReleasesAndLocksAgainOnceSettled() {
        lock.longPress(buttonLocked: false, ready: true)
        lock.meterThenLock(now: 0)
        XCTAssertFalse(lock.isOn)
        XCTAssertTrue(lock.isWaiting)
        lock.frame(adjusting: false, now: AeLock.minSettle)
        XCTAssertTrue(lock.isOn)
    }

    /** A press and hold shows as locked at once; only it is taken off by a tap, over a restart too. */
    func testAPressShowsAtOnceAndIsMarked() {
        lock.meterThenLock(now: 0)
        XCTAssertTrue(lock.isShown)
        XCTAssertTrue(lock.fromPress)
        lock.cameraRestarts()
        XCTAssertFalse(lock.isShown)
        lock.cameraStarted(now: 10)
        XCTAssertTrue(lock.isShown)
        XCTAssertTrue(lock.fromPress)
        lock.release()
        XCTAssertFalse(lock.fromPress)
        lock.longPress(buttonLocked: false, ready: true)
        XCTAssertFalse(lock.fromPress, "the lock button's")
    }
}
