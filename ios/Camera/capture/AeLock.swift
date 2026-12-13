import Foundation

/**
 * The exposure-only lock (AE LOCK): auto exposure holds, white balance stays automatic. The Exposure slider off 0 and a
 * long press on the viewfinder or the lock button under EV turn it on; the slider back at 0, the lock chip, the readout's yellow values, the
 * lock button and the camera stopping turn it off. Only the state lives here; CameraViewModel applies it to the camera.
 */
struct AeLock {
    /** Shortest wait after a camera (re)start before locking, so AE has converged on the scene (s). */
    static let minSettle: TimeInterval = 1
    /** A scene AE never settles on (flicker, motion) is locked anyway after this long (s). */
    static let maxSettle: TimeInterval = 4

    private(set) var isOn = false
    /** The lock (held or still settling) came from a press and hold on the picture: a tap there takes it off. */
    private(set) var fromPress = false
    /** What the chip and the lock button show: a press and hold reads as locked at once, while AE still settles. */
    var isShown: Bool { isOn || (fromPress && isWaiting) }
    /** Since when a lock has been waiting for AE to settle; nil when none is. */
    private var waitingSince: TimeInterval?
    var isWaiting: Bool { waitingSince != nil }
    /** The lock was on when the camera began to restart: `cameraStarted` puts it on again. */
    private var relock = false

    /** A long press on the viewfinder: hold the exposure as it is now. */
    mutating func longPress(buttonLocked: Bool, ready: Bool) {
        guard ready, !buttonLocked else { return }
        waitingSince = nil
        fromPress = false
        isOn = true
    }

    /** The camera (re)started (launch, lens or mode switch, back to the app): a lock held before goes on once AE settles. */
    mutating func cameraStarted(now: TimeInterval) {
        let again = relock
        relock = false
        guard !isOn else { return }
        waitingSince = again ? now : nil
    }

    /**
     * A press and hold at a point: an older lock comes off, so auto exposure meters there, and the new one goes on once
     * it has settled.
     */
    mutating func meterThenLock(now: TimeInterval) {
        release()
        fromPress = true
        waitingSince = now
    }

    /** A viewfinder frame arrived while waiting; `adjusting`: auto exposure is still moving. */
    mutating func frame(adjusting: Bool, now: TimeInterval) {
        guard let since = waitingSince else { return }
        let waited = now - since
        guard waited >= Self.minSettle && (!adjusting || waited >= Self.maxSettle) else { return }
        waitingSince = nil
        isOn = true
    }

    mutating func release() {
        isOn = false
        waitingSince = nil
        relock = false
        fromPress = false
    }

    /**
     * The camera restarts for another lens, format or mode: the lock comes off the old one and, if it was on (or about
     * to be), goes on again once the new one has settled.
     */
    mutating func cameraRestarts() {
        let keep = relock || isOn || isWaiting
        let pressed = fromPress
        release()
        relock = keep
        fromPress = keep && pressed
    }
}
