package app.rawboy.camera.timelapse

import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.LookApplier
import app.rawboy.auto.looks.Looks
import app.rawboy.camera.edit.LookPick
import app.rawboy.develop.DevelopParams
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertSame
import org.junit.Test

/** The editor of a series the camera didn't get to describe: no look and no size in its manifest. */
class SeriesLooksTest {
    private val defaults = DevelopParams(temperature = 4870f, tint = 3f, clipLevel = 0.93f)
    private val shot = defaults.copy(exposure = 0.61f, contrast = 11f, shadows = 12f)
    private val gold = LookPick(LookPick.Kind.LUT, Looks.PORTRA_400.id)

    @Test
    fun aSeriesWithoutALookTakesOne() {
        val picked = SeriesLooks.base(shot, defaults, own = null, to = gold)
        val look = LookApplier.apply(defaults, gold.look, gold.strength, Adjustments.NONE, hasFace = false)
        assertNotEquals(shot, picked)
        assertEquals(look.lut, picked.lut)
        assertEquals("the exposure stays the frame's", shot.exposure + look.exposure - defaults.exposure, picked.exposure, 1e-3f)
    }

    @Test
    fun itIsNaturalUntilThen() {
        val natural = LookPick(LookPick.Kind.LUT, Looks.NATURAL.id)
        assertEquals(SeriesLooks.base(shot, defaults, natural, gold), SeriesLooks.base(shot, defaults, null, gold))
        assertSame(shot, SeriesLooks.base(shot, defaults, own = null, to = null))
    }

    @Test
    fun theOpenedFrameGivesAMissingSize() {
        val m = TimelapseManifest(id = "a", created = 0)
        assertEquals(3000 to 4000, SeriesLooks.frameSize(m, 3000 to 4000))
        assertEquals(6 to 8, SeriesLooks.frameSize(m.copy(width = 6, height = 8), 3000 to 4000))
    }
}
