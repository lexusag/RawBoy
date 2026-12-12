import Foundation

/**
 * What the info readout (shutter, ISO, kelvin) and the viewfinder's one lock chip show (design pages 15 and 07). Pure,
 * so the rules are tested without a camera.
 */
struct InfoReadout: Equatable {
    /** The one chip at the viewfinder's top centre. */
    enum Chip: Equatable { case tracking, aeAfLock, afLock }

    var focusLocked = false
    var tracking = false
    var aeLocked = false
    var manualExposure = false
    var whiteBalanceHeld = false
    /** The Exposure setting (EV), 0 = the camera's own. */
    var exposureEv: Float = 0

    /** ISO and shutter are held: AE LOCK, or set by hand. */
    var exposureHeld: Bool { aeLocked || manualExposure }
    /** A value is held: the readout's ✕, which goes back to auto. */
    var held: Bool { exposureHeld || whiteBalanceHeld || evHeld }
    /** Exposure is off zero. */
    var evHeld: Bool { exposureEv != 0 }

    /**
     * The one chip: the focus lock (AE/AF LOCK when AE LOCK is on too). A held exposure or white balance needs none:
     * the readout, always on screen, says it.
     */
    var chip: Chip? {
        guard focusLocked else { return nil }
        return tracking ? .tracking : aeLocked ? .aeAfLock : .afLock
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
