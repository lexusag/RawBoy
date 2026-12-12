import XCTest

/** The exposure-only lock of the Exposure slider and the long press (`Camera/capture/AeLock.swift`). */
final class AeLockTests: XCTestCase {
    private var lock = AeLock()

    func testLeavingZeroLocksAndZeroReleases() {
        lock.sliderChanged(-1, buttonLocked: false, ready: true, now: 0)
        XCTAssertTrue(lock.isOn)
        lock.sliderChanged(-2, buttonLocked: false, ready: true, now: 1)
        XCTAssertTrue(lock.isOn)
        lock.sliderChanged(0, buttonLocked: false, ready: true, now: 2)
        XCTAssertFalse(lock.isOn)
    }

    func testUnderTheButtonsLockTheSliderTakesNoneOfItsOwn() {
        lock.sliderChanged(-1, buttonLocked: true, ready: true, now: 0)
        XCTAssertFalse(lock.isOn)
        lock.longPress(buttonLocked: true, ready: true)
        XCTAssertFalse(lock.isOn)
    }

    func testLongPressLocksAtZeroAndTheNextSliderZeroReleases() {
        lock.longPress(buttonLocked: false, ready: true)
        XCTAssertTrue(lock.isOn)
        lock.sliderChanged(1, buttonLocked: false, ready: true, now: 0)
        lock.sliderChanged(0, buttonLocked: false, ready: true, now: 1)
        XCTAssertFalse(lock.isOn)
    }

    func testAfterTheBadgeReleasesTheNextSliderMoveLocksAgain() {
        lock.sliderChanged(-1, buttonLocked: false, ready: true, now: 0)
        lock.release()
        XCTAssertFalse(lock.isOn)
        lock.sliderChanged(-2, buttonLocked: false, ready: true, now: 1)
        XCTAssertTrue(lock.isOn)
    }

    func testAfterARestartTheLockWaitsForAutoExposure() {
        lock.cameraStarted(-1, now: 10)
        lock.frame(adjusting: false, now: 10.5)
        XCTAssertFalse(lock.isOn)
        lock.frame(adjusting: true, now: 11.5)
        XCTAssertFalse(lock.isOn)
        lock.frame(adjusting: false, now: 11.6)
        XCTAssertTrue(lock.isOn)
        XCTAssertFalse(lock.isWaiting)
    }

    func testAnUnsettledSceneLocksAfterTheLongestWait() {
        lock.cameraStarted(1, now: 0)
        lock.frame(adjusting: true, now: AeLock.maxSettle)
        XCTAssertTrue(lock.isOn)
    }

    func testMovingTheSliderWhileWaitingStartsTheWaitAgain() {
        lock.cameraStarted(-1, now: 0)
        lock.sliderChanged(-2, buttonLocked: false, ready: true, now: 0.9)
        lock.frame(adjusting: false, now: 1.5)
        XCTAssertFalse(lock.isOn)
        lock.frame(adjusting: false, now: 2)
        XCTAssertTrue(lock.isOn)
    }

    func testBackToZeroWhileWaitingCancelsTheLock() {
        lock.cameraStarted(-1, now: 0)
        lock.sliderChanged(0, buttonLocked: false, ready: true, now: 0.5)
        lock.frame(adjusting: false, now: 5)
        XCTAssertFalse(lock.isOn)
    }

    func testNothingLocksAtZeroOrBeforeTheCameraRuns() {
        lock.cameraStarted(0, now: 0)
        lock.frame(adjusting: false, now: 5)
        lock.sliderChanged(-1, buttonLocked: false, ready: false, now: 6)
        lock.longPress(buttonLocked: false, ready: false)
        XCTAssertFalse(lock.isOn)
    }
}
