package app.rawboy.develop

import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.LookApplier
import org.junit.Assert.assertEquals
import org.junit.Test

/** Luma contrast (web's `lumaContrast`): Auto's adjustment, presets and the edits JSON. */
class LumaContrastTest {
    @Test
    fun autoAddsItsAdjustmentAndClamps() {
        val base = DevelopParams(lumaContrast = 10f)
        assertEquals(30f, LookApplier.applyEdits(base, Adjustments(lumaContrast = 20f)).lumaContrast, 1e-6f)
        assertEquals(10f, LookApplier.applyEdits(base, Adjustments.NONE).lumaContrast, 1e-6f)
        assertEquals(100f, LookApplier.applyEdits(base, Adjustments(lumaContrast = 500f)).lumaContrast, 1e-6f)
    }

    @Test
    fun belongsToTheLightPresetGroup() {
        val p = DevelopParams(lumaContrast = -35f)
        val light = Presets.capture("Flat", p, setOf(PresetGroup.LIGHT))
        assertEquals(-35f, Presets.apply(light, DevelopParams()).lumaContrast, 1e-6f)
        val colour = Presets.capture("Colour", p, setOf(PresetGroup.COLOR))
        assertEquals(0f, Presets.apply(colour, DevelopParams()).lumaContrast, 1e-6f)
    }

    @Test
    fun editsKeepItUnderTheWebsName() {
        val defaults = DevelopParams()
        val text = Edits.encode(defaults.copy(lumaContrast = 12f), defaults)!!
        assertEquals(12.0, org.json.JSONObject(text).getJSONObject("values").getDouble("lumaContrast"), 1e-9)
        assertEquals(12f, Edits.decode(text, defaults)!!.lumaContrast, 1e-6f)
    }
}
