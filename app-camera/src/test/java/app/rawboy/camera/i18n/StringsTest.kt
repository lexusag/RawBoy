package app.rawboy.camera.i18n

import app.rawboy.camera.edit.CropDial
import app.rawboy.camera.edit.EditDial
import app.rawboy.camera.edit.EditPart
import app.rawboy.camera.edit.FinishDial
import app.rawboy.camera.edit.LayerDial
import app.rawboy.camera.edit.LayerWay
import app.rawboy.camera.edit.MaskDial
import app.rawboy.camera.edit.PhotoEffect
import app.rawboy.camera.edit.RetouchDial
import app.rawboy.camera.edit.RetouchSection
import app.rawboy.camera.edit.ToneDial
import app.rawboy.camera.timelapse.SeriesTab
import java.util.Locale
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test

class StringsTest {
    @After
    fun restore() = Strings.choose(AppLanguage.SYSTEM)

    @Test
    fun followsThePhoneByDefault() {
        Strings.choose(AppLanguage.SYSTEM)
        assertEquals("uk", Strings.effective(Locale("uk", "UA")))
        assertEquals("en", Strings.effective(Locale.FRANCE))
    }

    @Test
    fun aPickedLanguageOverridesThePhone() {
        Strings.choose(AppLanguage.ENGLISH)
        assertEquals("en", Strings.effective(Locale("uk")))
        Strings.choose(AppLanguage.UKRAINIAN)
        assertEquals("uk", Strings.effective(Locale.US))
    }

    @Test
    fun englishAndUnknownTextComeBackAsWritten() {
        Strings.choose(AppLanguage.ENGLISH)
        assertEquals("Saving 3…", tr("Saving %s…", 3))
        Strings.choose(AppLanguage.UKRAINIAN)
        assertEquals("Not in the table 5", tr("Not in the table %s", 5))
    }

    @Test
    fun ukrainianFillsPlaceholdersInOrder() {
        Strings.choose(AppLanguage.UKRAINIAN)
        assertEquals("Збереження 2…", tr("Saving %s…", 2))
        assertEquals("Довга витримка 40% · торкніться, щоб зупинити", tr("Long exposure %s% · tap to stop", 40))
    }

    @Test
    fun everyTranslationKeepsItsPlaceholders() {
        for ((english, ukrainian) in UKRAINIAN) {
            assertEquals(english, Regex("%s").findAll(english).count(), Regex("%s").findAll(ukrainian).count())
        }
    }

    @Test
    fun doubleExposureAndBurstTranslationsPresent() {
        Strings.choose(AppLanguage.UKRAINIAN)
        for (key in listOf(
            "Mix", "Lighten", "Screen", "Darken",
            "Blends both shots evenly",
            "Keeps the brighter pixel",
            "Brightens softly, no blown highlights",
            "Keeps the darker pixel",
            "Turn off",
            "Hold for more choices",
            "Burst merge",
            "Burst frames",
            "%s frames",
            "merges %s",
            "%s of %s frames",
            "Merging frames",
            "Extreme halation",
            "Strong red-orange glow around bright lights on the viewfinder and photos (white in B&W)",
        )) {
            assertEquals(false, tr(key) == key)
        }
    }

    @Test
    fun theEditorsDialsAreTranslated() {
        val titles = EditDial.entries.map { it.title } + CropDial.entries.map { it.title } + FinishDial.entries.map { it.title } +
            LayerDial.entries.map { it.title } + MaskDial.entries.map { it.title } + ToneDial.entries.map { it.title } +
            RetouchSection.entries.map { it.title } + RetouchDial.entries.map { it.title } + PhotoEffect.entries.map { it.title } +
            EditPart.entries.map { it.title } + LayerWay.entries.flatMap { listOf(it.title, it.hint, it.label) } +
            SeriesTab.entries.map { it.title }
        assertEquals(emptyList<String>(), titles.filter { it !in UKRAINIAN })
    }
}
