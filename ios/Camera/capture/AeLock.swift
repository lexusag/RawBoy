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
    /** Since when a lock has been waiting for AE to settle; nil when none is. */
    private var waitingSince: TimeInterval?
    var isWaiting: Bool { waitingSince != nil }

    /**
     * The Exposure moved to `ev`. `buttonLocked`: AE/WB LOCK holds exposure already. `ready`: the camera is running
     * (otherwise `cameraStarted` follows).
     */
    mutating func sliderChanged(_ ev: Float, buttonLocked: Bool, ready: Bool, now: TimeInterval) {
        if ev == 0 {
            release()
        } else if isWaiting {
            // Still waiting after a restart: give AE time with the new bias too (video, lenses without RAW).
            waitingSince = now
        } else if ready && !buttonLocked {
            isOn = true
        }
    }

    /** A long press on the viewfinder: hold the exposure as it is now. */
    mutating func longPress(buttonLocked: Bool, ready: Bool) {
        guard ready, !buttonLocked else { return }
        waitingSince = nil
        isOn = true
    }

    /** The camera (re)started (launch, lens or mode switch, back to the app): a slider off 0 locks once AE settles. */
    mutating func cameraStarted(_ ev: Float, now: TimeInterval) {
        guard !isOn else { return }
        waitingSince = ev == 0 ? nil : now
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
    }
}
