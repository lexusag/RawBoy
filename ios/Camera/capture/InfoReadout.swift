import Foundation

/**
 * What the info readout (shutter, ISO, kelvin) and the viewfinder's one lock chip show (design pages 15 and 07). Pure,
 * so the rules are tested without a camera.
 */
struct InfoReadout: Equatable {
    /** The one chip at the viewfinder's top centre. */
    enum Chip: Equatable { case tracking, aeAfLock, afLock, aeWbLock, aeLock, exposure, wbLock }

    var focusLocked = false
    var tracking = false
    var aeLocked = false
    var manualExposure = false
    var whiteBalanceHeld = false
    /** The Exposure setting (EV), 0 = the camera's own. */
    var exposureEv: Float = 0
    var videoMode = false
    /** The portrait top bar is busy with the recording timer, Retry or Saving. */
    var placeTaken = false
    /** The manual panel is on screen: it shows the values itself. */
    var panelOpen = false

    /** ISO and shutter are held: AE LOCK, or set by hand. */
    var exposureHeld: Bool { aeLocked || manualExposure }
    /** A value is held: the readout's ✕, which goes back to auto. */
    var held: Bool { exposureHeld || whiteBalanceHeld || evHeld }
    /** Exposure is off zero. */
    var evHeld: Bool { exposureEv != 0 }

    /** The readout is on screen whenever it has a place: no setting hides it. */
    var shows: Bool { !videoMode && !placeTaken && !panelOpen }

    /** Focus first (AE/AF LOCK when AE LOCK is on too); else, where the readout can't say it, what is held. */
    var chip: Chip? {
        if focusLocked { return tracking ? .tracking : aeLocked ? .aeAfLock : .afLock }
        if shows || panelOpen { return nil }
        // EV off zero holds AE too: the chip names what was set, and its tap takes both back.
        if evHeld && !manualExposure { return .exposure }
        if exposureHeld { return whiteBalanceHeld ? .aeWbLock : .aeLock }
        return whiteBalanceHeld ? .wbLock : nil
    }

    /** Exposure as cameras show it, from third stops: 0, +⅓, −1⅓, +3. The one format for every place it is shown. */
    static func evText(thirds: Int) -> String {
        if thirds == 0 { return "0" }
        let whole = abs(thirds) / 3
        let fraction = ["", "⅓", "⅔"][abs(thirds) % 3]
        return (thirds > 0 ? "+" : "−") + (whole > 0 ? "\(whole)" : "") + fraction
    }

    /** A colour temperature as the camera shows it: to the nearest 50 K. */
    static func kelvinText(_ kelvin: Double) -> String { "\(Int((kelvin / 50).rounded()) * 50)K" }
}
