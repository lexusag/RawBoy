import Foundation

/**
 * What the info readout (shutter, ISO, kelvin) and the viewfinder's one lock chip show (design pages 15 and 07). Pure,
 * so the rules are tested without a camera.
 */
struct InfoReadout: Equatable {
    /** The one chip at the viewfinder's top centre. */
    enum Chip: Equatable { case tracking, aeAfLock, afLock, aeWbLock, aeLock, wbLock }

    var focusLocked = false
    var tracking = false
    var aeLocked = false
    var manualExposure = false
    var whiteBalanceHeld = false
    /** Settings › Shutter speed and ISO. */
    var showExposureInfo = false
    var videoMode = false
    /** The portrait top bar is busy with the recording timer, Retry or Saving. */
    var placeTaken = false
    /** The manual panel is on screen: it shows the values itself. */
    var panelOpen = false

    /** ISO and shutter are held: AE LOCK, or set by hand. */
    var exposureHeld: Bool { aeLocked || manualExposure }
    /** A value is held: the readout's ✕, and a tap on it goes back to auto. */
    var held: Bool { exposureHeld || whiteBalanceHeld }

    /** The readout is on screen. A held value shows it even with the setting off. */
    var shows: Bool { !videoMode && !placeTaken && !panelOpen && (showExposureInfo || held) }

    /** Focus first (AE/AF LOCK when AE LOCK is on too); else, where the readout can't say it, what is held. */
    var chip: Chip? {
        if focusLocked { return tracking ? .tracking : aeLocked ? .aeAfLock : .afLock }
        if shows || panelOpen { return nil }
        if exposureHeld { return whiteBalanceHeld ? .aeWbLock : .aeLock }
        return whiteBalanceHeld ? .wbLock : nil
    }

    /** A colour temperature as the camera shows it: to the nearest 50 K. */
    static func kelvinText(_ kelvin: Double) -> String { "\(Int((kelvin / 50).rounded()) * 50)K" }
}
