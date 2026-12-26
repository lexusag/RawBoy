package app.rawboy.develop

import app.rawboy.export.DateStampStyle
import app.rawboy.export.FilmFrameStyle
import app.rawboy.export.ImprintOverlay
import app.rawboy.export.Pentax645Info
import app.rawboy.export.PhotoFrame
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.random.Random

/** The film frame and date stamp of a photo: the same on the screen as in the file (iOS `ImprintTests`). */
class ImprintTest {
    private val info = Pentax645Info(
        frameNumber = 12, mode = "FILM", exposureTime = 0.008, fNumber = 1.78, compensationEv = 0.3f, spotMetered = false,
        focalLengthMm = 24.0, iso = 125.0, date = "25.12.26", time = "14:05",
    )
    private val contax = Pentax645Info(
        frameNumber = 7, exposureTime = 0.5, fNumber = 2.0, iso = 800.0, date = "25.12.26", ledOverride = Triple(0.3f, 1f, 0.6f),
        style = FilmFrameStyle.CONTAX_645,
    )
    private val all = listOf(
        Imprint(Imprint.Content.Date("25 12 '26", DateStampStyle.CLASSIC)) to false,
        Imprint(Imprint.Content.Date("25 12 '26", DateStampStyle.RED_LED)) to false,
        Imprint(Imprint.Content.Date("'26 12 25", DateStampStyle.CLASSIC)) to true,
        Imprint(Imprint.Content.Frame(info)) to false,
        Imprint(Imprint.Content.Frame(info)) to true,
        Imprint(Imprint.Content.Frame(contax)) to false,
    )

    /** What the layer makes of a picture is what the imprint itself makes of it. */
    @Test
    fun theLayerIsTheImprint() {
        for ((w, h) in listOf(1200 to 900, 900 to 1200)) {
            val random = Random(7)
            val picture = ShortArray(w * h * 3) { random.nextInt(65536).toShort() }
            for ((imprint, mono) in all) {
                val direct = ShortArray(picture.size)
                for (y in 0 until h step 100) {
                    val band = picture.copyOfRange(y * w * 3, (y + 100) * w * 3)
                    imprint.draw(band, w, h, y, 100, mono)
                    band.copyInto(direct, y * w * 3)
                }
                val layer = ImprintOverlay(ImprintOverlay.Key(imprint, mono, w, h))
                assertEquals(w to h, layer.width to layer.height)
                var worst = 0
                var changed = 0
                for (y in 0 until h) for (x in 0 until w) for (c in 0 until 3) {
                    val i = (y * w + x) * 3 + c
                    val was = picture[i].toInt() and 0xffff
                    val inside = x - layer.x in 0 until layer.partWidth && y - layer.y in 0 until layer.partHeight
                    val o = ((y - layer.y) * layer.partWidth + x - layer.x) * 3 + c
                    val laid = if (inside) (was * (layer.mul.get(o).toInt() and 0xff) + 65535 * (layer.add.get(o).toInt() and 0xff)) / 255 else was
                    val want = direct[i].toInt() and 0xffff
                    worst = maxOf(worst, abs(minOf(laid, 65535) - want))
                    if (want != was) changed++
                }
                assertTrue("${imprint.kind} ${w}x$h: $worst", worst <= 2 * 257)
                assertTrue("${imprint.kind}: $changed", changed > 500)
            }
        }
    }

    /** A stamp is a corner of the picture: its layer has no more than that. */
    @Test
    fun aStampIsSmall() {
        val layer = ImprintOverlay(ImprintOverlay.Key(all[0].first, false, 4080, 3072))
        assertTrue(layer.partWidth in 100..1200 && layer.partHeight in 20..400)
    }

    @Test
    fun jsonKeepsEverything() {
        for ((imprint, _) in all) {
            for (it in listOf(imprint, imprint.copy(on = false))) assertEquals(it, Imprint.parse(JSONObject(it.toJson().toString())))
        }
        assertNull(Imprint.parse(JSONObject("""{"date":{"text":"${"9".repeat(30)}"}}""")))
        assertNull(Imprint.parse(JSONObject("""{"frame":{"iso":1e12}}""")))
        assertNull(Imprint.parse(JSONObject("{}")))
        // A camera that said nothing: the frame has dashes there, before and after.
        val unknown = Imprint(Imprint.Content.Frame(Pentax645Info(exposureTime = Double.NaN)))
        assertEquals(0.0, (Imprint.parse(unknown.toJson())!!.content as Imprint.Content.Frame).info.exposureTime!!, 0.0)
    }

    @Test
    fun theFullEditHasIt() {
        val p = DevelopParams(imprint = all[3].first)
        assertEquals(p.imprint, Edits.decodeFull(JSONObject(Edits.encodeFull(p).toString()), DevelopParams())!!.imprint)
        assertNull(Edits.decodeFull(Edits.encodeFull(DevelopParams()), p)!!.imprint)
        assertEquals(PhotoFrame.PENTAX_645, p.imprint!!.kind)
    }

    @Test
    fun factsAreKept() {
        val f = ImprintFacts("2026:12:25 14:05:09", 12, "FILM", 0.008, 1.78, 24.0, 125.0, 0.3f, true)
        assertEquals(f, ImprintFacts.parse(JSONObject(f.toJson().toString())))
        assertEquals(f.date, ImprintFacts.text(f.day!!))
    }

    /** A leak turned down is that leak with less light, and one at 0 is none. */
    @Test
    fun aLeaksStrengthTurnsAllOfIt() {
        val leak = FilmLeaks.randomForCamera(1.33f, 0.4).copy(id = "a")
        val whole = FilmLeaks.pack(listOf(leak), 400, 300)
        val half = FilmLeaks.pack(listOf(leak.copy(strength = 50f)), 400, 300)
        assertEquals(whole.tint[3] / 2, half.tint[3], 1e-6f)
        for (i in 0..3) assertEquals(whole.grade[i] / 2, half.grade[i], 1e-6f)
        assertTrue(FilmLeaks.isIdentity(leak.copy(strength = 0f)))
        assertEquals(40f, FilmLeaks.parseLeaks(FilmLeaks.toJson(listOf(leak.copy(strength = 40f))))[0].strength)
        assertTrue(!FilmLeaks.toJson(listOf(leak)).getJSONObject(0).has("strength"))
    }
}
