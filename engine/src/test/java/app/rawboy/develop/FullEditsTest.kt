package app.rawboy.develop

import app.rawboy.color.BwFilter
import app.rawboy.raw.BlackFix
import app.rawboy.session.RenderContext
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** A develop kept whole, and how its file was decoded: what RawBoy Camera's editor opens a photo with. */
class FullEditsTest {
    @Test
    fun everyValueComesBackOverAnotherFilesDefaults() {
        val p = DevelopParams(
            exposure = 0.1f, temperature = 4321.7f, tint = -3.3f, denoise = 12f, colorDenoise = 40.5f, film = "portra400", filmGrain = 90f,
            halation = 130f, depthBlur = 20f, depthFocus = 37f, monoFx = true, bwFilter = BwFilter.RED, rotation = 3, cropLeft = 0.125f,
            straighten = -1.5f,
            filmLeaks = listOf(FilmLeaks.randomForCamera(aspect = 1.5f, seed = 1234.0, shortSideSprockets = false).copy(id = "leak-0")),
        )
        val text = Edits.encodeFull(p).toString()
        // Of the file, not of the edit.
        val file = DevelopParams(temperature = 6000f, contrast = 25f, displaySource = false, clipLevel = 0.8f)
        assertEquals(p.copy(clipLevel = 0.8f), Edits.decodeFull(JSONObject(text), file))
        assertEquals(DevelopParams(clipLevel = 0.8f), Edits.decodeFull(Edits.encodeFull(DevelopParams()), file))
        assertNull("an edit that has only the changes is no state", Edits.decodeFull(JSONObject(Edits.encode(p, file)), file))
    }

    @Test
    fun theDecodeComesBack() {
        val c = RenderContext(1.46e-3f, BlackFix(true, BlackFix.AUTO_PEDESTAL, floatArrayOf(0.1f, 0f, 2f), true), 0.5f, 1.34f)
        assertEquals(c, RenderContext.parse(JSONObject(c.toJson().toString())))
        assertEquals(RenderContext.DEFAULT, RenderContext.parse(null))
        assertEquals(RenderContext.DEFAULT, RenderContext.parse(JSONObject("""{"blackPedestal":-7,"grainSize":"x"}""")))
    }
}
