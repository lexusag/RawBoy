import XCTest

/** Camera's language setting and `tr` (port of Android's `StringsTest`). */
final class StringsTests: XCTestCase {
    override func tearDown() {
        Strings.choose(.system)
        super.tearDown()
    }

    func testFollowsThePhoneByDefault() {
        Strings.choose(.system)
        XCTAssertEqual(Strings.effective(phone: "uk"), "uk")
        XCTAssertEqual(Strings.effective(phone: "fr"), "en")
    }

    func testAPickedLanguageOverridesThePhone() {
        Strings.choose(.english)
        XCTAssertEqual(Strings.effective(phone: "uk"), "en")
        Strings.choose(.ukrainian)
        XCTAssertEqual(Strings.effective(phone: "en"), "uk")
    }

    func testEnglishAndUnknownTextComeBackAsWritten() {
        Strings.choose(.english)
        XCTAssertEqual(tr("Saving %s…", 3), "Saving 3…")
        Strings.choose(.ukrainian)
        XCTAssertEqual(tr("Not in the table %s", 5), "Not in the table 5")
    }

    func testUkrainianFillsPlaceholdersInOrder() {
        Strings.choose(.ukrainian)
        XCTAssertEqual(tr("Saving %s…", 2), "Збереження 2…")
        XCTAssertEqual(tr("Long exposure %s% · tap to stop", 40), "Довга витримка 40% · торкніться, щоб зупинити")
        XCTAssertEqual(tr("Settings"), "Налаштування")
    }

    func testEveryTranslationKeepsItsPlaceholders() {
        func count(_ s: String) -> Int { s.components(separatedBy: "%s").count - 1 }
        XCTAssertFalse(ukrainian.isEmpty)
        for (english, translated) in ukrainian {
            XCTAssertFalse(translated.isEmpty, english)
            XCTAssertEqual(count(english), count(translated), english)
        }
    }

    func testLanguageNamesAndStoredValues() {
        XCTAssertEqual(AppLanguage.of(nil), .system)
        XCTAssertEqual(AppLanguage.of("nonsense"), .system)
        XCTAssertEqual(AppLanguage.of(AppLanguage.ukrainian.rawValue), .ukrainian)
        XCTAssertEqual(AppLanguage.ukrainian.label, "Українська")
    }

    func testSettingsCaptionsAreTranslated() {
        Strings.choose(.ukrainian)
        for key in ["How to use", "How strongly the film look is applied", "Thirds lines over the picture",
                    "Higher quality makes a bigger file", "Follows the phone unless you pick a language",
                    "Everything else is explained under its own row in Settings.",
                    "Double-tap tracking"] {
            XCTAssertNotEqual(tr(key), key)
        }
    }

    func testHighlightProtectionTranslations() {
        Strings.choose(.ukrainian)
        XCTAssertNotEqual(tr("Highlight protection"), "Highlight protection")
        XCTAssertNotEqual(tr("Off while flash is on"), "Off while flash is on")
        XCTAssertNotEqual(tr("RAW lenses only"), "RAW lenses only")
        XCTAssertNotEqual(tr("Turns it off"), "Turns it off")
        XCTAssertEqual(tr("Turn off %s", tr("Highlight protection")), "Вимкнути: Захист світлих тонів")
    }

    func testWave4BurstAndStabilityTranslations() {
        Strings.choose(.ukrainian)
        XCTAssertNotEqual(tr("Burst merge"), "Burst merge")
        XCTAssertNotEqual(tr("Burst frames"), "Burst frames")
        XCTAssertNotEqual(tr("Highlight bracket (Experimental)"), "Highlight bracket (Experimental)")
        XCTAssertNotEqual(tr("Handheld"), "Handheld")
        XCTAssertNotEqual(tr("Braced"), "Braced")
        XCTAssertNotEqual(tr("Handheld: rest the phone on something for a sharper picture"),
                          "Handheld: rest the phone on something for a sharper picture")
        XCTAssertNotEqual(tr("Opens presets and durations"), "Opens presets and durations")
        XCTAssertNotEqual(tr("Tripod"), "Tripod")
        XCTAssertNotEqual(tr("Stop capture"), "Stop capture")
        XCTAssertNotEqual(tr("Merging…"), "Merging…")
        XCTAssertEqual(tr("Saved %s of %s frames", 4, 8), "Збережено 4 з 8 кадрів")
        XCTAssertEqual(trFrames(1), "1 кадр")
        XCTAssertEqual(trFrames(4), "4 кадри")
        XCTAssertEqual(trFrames(8), "8 кадрів")
        XCTAssertEqual(tr("Hold still: merging %s", trFrames(4)), "Не рухайтеся: об’єднуємо 4 кадри")
        XCTAssertEqual(tr("merges %s", trFrames(8)), "об’єднує 8 кадрів")
        Strings.choose(.english)
        XCTAssertEqual(tr("Hold still: merging %s", trFrames(8)), "Hold still: merging 8 frames")
        XCTAssertEqual(tr("merges %s", trFrames(10)), "merges 10 frames")
        XCTAssertEqual(trFrames(1), "1 frame")
        XCTAssertEqual(trFrames(4), "4 frames")
        XCTAssertEqual(trFrames(8), "8 frames")
    }

    func testWave5LongExposureTranslations() {
        Strings.choose(.ukrainian)
        XCTAssertNotEqual(tr("LONG"), "LONG")
        XCTAssertNotEqual(tr("Water"), "Water")
        XCTAssertNotEqual(tr("Sky"), "Sky")
        XCTAssertNotEqual(tr("Remove people"), "Remove people")
        XCTAssertNotEqual(tr("Night steady"), "Night steady")
        XCTAssertNotEqual(tr("Long exposure requires a RAW lens"), "Long exposure requires a RAW lens")
        XCTAssertNotEqual(tr("Starting %s long exposure", tr("Water")), "Starting Water long exposure")
    }

    func testNightPhotoTranslations() {
        Strings.choose(.ukrainian)
        XCTAssertNotEqual(tr("Night hint"), "Night hint")
        XCTAssertNotEqual(tr("Offers Night in the dark. It never turns itself on"), "Offers Night in the dark. It never turns itself on")
        XCTAssertNotEqual(tr("Opens the Night choices"), "Opens the Night choices")
        XCTAssertNotEqual(tr("Night: shooting Bayer RAW 12 MP"), "Night: shooting Bayer RAW 12 MP")
        XCTAssertNotEqual(tr("Tripod: %s long frames", 8), "Tripod: 8 long frames")
        XCTAssertNotEqual(tr("Dark: prop the phone"), "Dark: prop the phone")
        XCTAssertNotEqual(tr("Night saved · %s frames merged", 6), "Night saved · 6 frames merged")
    }

    func testWave6VideoLongExposureTranslations() {
        Strings.choose(.ukrainian)
        XCTAssertNotEqual(tr("Night trails"), "Night trails")
        XCTAssertNotEqual(tr("Trails"), "Trails")
        XCTAssertNotEqual(tr("Smooth"), "Smooth")
        XCTAssertNotEqual(tr("Hybrid"), "Hybrid")
        XCTAssertNotEqual(tr("Discard"), "Discard")
        XCTAssertNotEqual(tr("Save"), "Save")
        XCTAssertNotEqual(tr("no frames captured"), "no frames captured")
    }

    func testLongExposureSharpSubjectTranslations() {
        Strings.choose(.ukrainian)
        XCTAssertNotEqual(tr("Sharp subject"), "Sharp subject")
        XCTAssertNotEqual(tr("Finding the person…"), "Finding the person…")
        XCTAssertNotEqual(tr("Sharp subject works in Water and Trails"), "Sharp subject works in Water and Trails")
    }

    func testDoubleExposureBlendTranslations() {
        Strings.choose(.ukrainian)
        for key in ["Mix", "Lighten", "Screen", "Darken",
                    "Blends both shots evenly",
                    "Keeps the brighter pixel",
                    "Brightens softly, no blown highlights",
                    "Keeps the darker pixel"] {
            XCTAssertNotEqual(tr(key), key, key)
        }
    }
}
