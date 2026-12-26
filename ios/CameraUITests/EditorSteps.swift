import XCTest

/** Ways through the photo editor that more than one test goes: where a control is can change here alone. */
extension XCUIApplication {
    private func any(_ id: String) -> XCUIElement { descendants(matching: .any)[id].firstMatch }

    /** The card of the first open is closed for good: `launchArguments`. */
    static let hintSeen = ["-editor.compareHintSeen", "YES", "-editor.partsTipSeen", "YES"]

    /** What is edited, as the top of the screen says: "Whole photo", "Effects", or a local edit's name. */
    var edited: String { any("editor.target").label }

    /** Which file is edited: "RAW", "JPEG". */
    var file: String { any("editor.file").exists ? any("editor.file").value as? String ?? "" : "" }

    /** One step back in the row: out of More, an effect, the curve. */
    func back() {
        buttons["editor.row.back"].tap()
        usleep(500_000)
    }

    /** "basic", "curve" or "levels", from the row that has them. */
    func openTone(_ section: String) {
        if section == "basic" {
            if any("editor.graph").exists { back() }
        } else {
            if buttons["editor.curve"].exists {
                buttons["editor.curve"].tap()
            } else if !any("editor.graph").exists {
                more("curve")
            }
            let part = buttons["editor.section.\(section)"]
            // The effects' tone has the curve alone.
            if part.waitForExistence(timeout: 2) { part.tap() }
        }
        usleep(500_000)
    }

    /** The first row of Adjust, of the whole photo. */
    func openAdjust() {
        buttons["editor.tab.adjust"].tap()
        usleep(400_000)
        while buttons["editor.row.back"].exists { back() }
    }

    /** A cell of the row behind More: "whites", "tint", "noise", "white" (the dropper), "curve". Beside the photo it is in the list with the others. */
    func more(_ cell: String) {
        openAdjust()
        if buttons["editor.adjust.more"].exists { buttons["editor.adjust.more"].tap() }
        let c = any("editor.\(cell)")
        XCTAssertTrue(c.waitForExistence(timeout: 3), cell)
        usleep(400_000)
        tapInRow(c)
        usleep(500_000)
    }

    /** "grain", "bloom", "halation", "frame", "leak" or "tone" of the Look tab. */
    func openEffect(_ e: String) {
        openEffects()
        tapInRow(any("editor.effect.\(e)"))
        usleep(500_000)
    }

    func openEffects() {
        openLooks()
        buttons["editor.effects"].tap()
        usleep(500_000)
    }

    func openLooks() {
        buttons["editor.tab.look"].tap()
        usleep(400_000)
        while buttons["editor.row.back"].exists { back() }
    }

    /** Scrolls the row of names, or the list beside the photo, until [e] can be tapped. */
    func reach(_ e: XCUIElement) {
        let w = windows.firstMatch.frame
        // Asking whether something off the screen can be tapped fails the test.
        func here() -> Bool { w.insetBy(dx: 24, dy: 0).contains(CGPoint(x: e.frame.midX, y: e.frame.midY)) && e.isHittable }
        for i in 0..<8 where e.exists && !here() {
            let from: CGVector, by: CGVector
            if w.width > w.height {
                from = CGVector(dx: e.frame.midX, dy: 170)
                by = CGVector(dx: 0, dy: i < 4 ? -90 : 90)
            } else {
                let left = e.frame.midX > w.midX
                from = CGVector(dx: w.midX + (left ? 40 : -40), dy: e.frame.midY)
                by = CGVector(dx: left ? -110 : 110, dy: 0)
            }
            let a = coordinate(withNormalizedOffset: .zero).withOffset(from)
            a.press(forDuration: 0.02, thenDragTo: a.withOffset(by), withVelocity: 500, thenHoldForDuration: 0.1)
            usleep(300_000)
        }
    }

    func tapInRow(_ e: XCUIElement) {
        reach(e)
        e.tap()
    }

    /** By the cross on its name. */
    func leaveLayer() {
        buttons["editor.target"].tap()
        usleep(700_000)
    }

    /** The other photos, over the open one's edge. */
    func openStrip() {
        if any("editor.strip.photo").exists { return }
        buttons["editor.strip"].tap()
        usleep(700_000)
    }

    func openExport() {
        buttons["editor.export"].tap()
        XCTAssertTrue(buttons["export.save"].waitForExistence(timeout: 5))
    }
}
