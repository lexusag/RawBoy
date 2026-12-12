import XCTest

/** The info readout's and the lock chip's rules (design pages 15 and 07). */
final class InfoReadoutTests: XCTestCase {
    private func state(_ edit: (inout InfoReadout) -> Void) -> InfoReadout {
        var s = InfoReadout()
        edit(&s)
        return s
    }

    func testNothingHeldHasNoCrossAndNoChip() {
        let s = InfoReadout()
        XCTAssertFalse(s.held)
        XCTAssertNil(s.chip)
    }

    func testHeldValuesGetACrossAndNoChip() {
        for s in [state { $0.aeLocked = true }, state { $0.manualExposure = true }, state { $0.whiteBalanceHeld = true }] {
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

    func testKelvinRoundsToFifty() {
        XCTAssertEqual(InfoReadout.kelvinText(5224), "5200K")
        XCTAssertEqual(InfoReadout.kelvinText(5226), "5250K")
    }

    func testExposureIsHeld() {
        let photo = state { $0.exposureEv = 2.0 / 3 }
        XCTAssertTrue(photo.held)
        XCTAssertFalse(photo.exposureHeld, "shutter and ISO stay white")
        XCTAssertNil(photo.chip, "the readout says it")
    }

    func testEvTextIsInThirds() {
        XCTAssertEqual([0, 1, 2, 3, -1, -4, -5, 9, -9].map(InfoReadout.evText),
                       ["0", "+⅓", "+⅔", "+1", "−⅓", "−1⅓", "−1⅔", "+3", "−3"])
    }
}
