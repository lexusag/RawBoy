import XCTest

/** The info readout's and the lock chip's rules (design pages 15 and 07). */
final class InfoReadoutTests: XCTestCase {
    private func state(_ edit: (inout InfoReadout) -> Void) -> InfoReadout {
        var s = InfoReadout()
        edit(&s)
        return s
    }

    func testReadoutShowsWithNothingHeld() {
        let s = InfoReadout()
        XCTAssertTrue(s.shows)
        XCTAssertFalse(s.held)
        XCTAssertNil(s.chip)
    }

    func testHeldValuesGetACrossAndNoChip() {
        for s in [state { $0.aeLocked = true }, state { $0.manualExposure = true }, state { $0.whiteBalanceHeld = true }] {
            XCTAssertTrue(s.shows)
            XCTAssertTrue(s.held)
            XCTAssertNil(s.chip, "the yellow values say it, no chip")
        }
    }

    func testFocusChips() {
        XCTAssertEqual(state { $0.focusLocked = true }.chip, .afLock)
        XCTAssertEqual(state { $0.focusLocked = true; $0.aeLocked = true }.chip, .aeAfLock)
        XCTAssertEqual(state { $0.focusLocked = true; $0.tracking = true; $0.aeLocked = true }.chip, .tracking)
        // ISO and shutter by hand are not AE LOCK: the chip clears focus alone.
        XCTAssertEqual(state { $0.focusLocked = true; $0.manualExposure = true }.chip, .afLock)
    }

    func testHiddenReadoutMovesTheLocksToTheChip() {
        for hide in [{ (s: inout InfoReadout) in s.videoMode = true }, { s in s.placeTaken = true }] {
            var ae = InfoReadout()
            hide(&ae)
            ae.aeLocked = true
            XCTAssertFalse(ae.shows)
            XCTAssertEqual(ae.chip, .aeLock)
            var wb = InfoReadout()
            hide(&wb)
            wb.whiteBalanceHeld = true
            XCTAssertEqual(wb.chip, .wbLock)
            wb.manualExposure = true
            XCTAssertEqual(wb.chip, .aeWbLock)
        }
    }

    func testOpenManualPanelShowsTheValuesItself() {
        let s = state { $0.aeLocked = true; $0.whiteBalanceHeld = true; $0.panelOpen = true }
        XCTAssertFalse(s.shows)
        XCTAssertNil(s.chip)
        XCTAssertEqual(state { $0.panelOpen = true; $0.focusLocked = true }.chip, .afLock)
    }

    func testKelvinRoundsToFifty() {
        XCTAssertEqual(InfoReadout.kelvinText(5224), "5200K")
        XCTAssertEqual(InfoReadout.kelvinText(5226), "5250K")
    }

    func testExposureIsHeldAndHasItsOwnChip() {
        let photo = state { $0.exposureEv = 2.0 / 3 }
        XCTAssertTrue(photo.held)
        XCTAssertFalse(photo.exposureHeld, "shutter and ISO stay white")
        XCTAssertNil(photo.chip, "the readout says it")
        XCTAssertEqual(state { $0.exposureEv = -1; $0.videoMode = true }.chip, .exposure)
        XCTAssertEqual(state { $0.exposureEv = -1; $0.videoMode = true; $0.aeLocked = true }.chip, .exposure,
                       "EV off zero holds AE: the chip names EV")
        XCTAssertEqual(state { $0.videoMode = true; $0.aeLocked = true }.chip, .aeLock)
        XCTAssertEqual(state { $0.exposureEv = -1; $0.videoMode = true; $0.whiteBalanceHeld = true }.chip, .exposure)
    }

    func testEvTextIsInThirds() {
        XCTAssertEqual([0, 1, 2, 3, -1, -4, -5, 9, -9].map(InfoReadout.evText),
                       ["0", "+⅓", "+⅔", "+1", "−⅓", "−1⅓", "−1⅔", "+3", "−3"])
    }
}
