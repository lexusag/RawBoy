package app.rawboy.develop

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/** Levels and curves of the photo editor ([DevelopParams.tone]) and its last step ([DevelopParams.finish]): tables, files, graphs (iOS: ToneTests). */
class ToneTest {
    private val bend = listOf(CurvePoint(0f, 0f), CurvePoint(0.25f, 0.15f), CurvePoint(0.7f, 0.8f), CurvePoint(1f, 1f))

    /** Of a or b: from grey outwards everything is [k] times as far, up to the ends of the everyday colours. */
    private fun spread(k: Float) =
        listOf(CurvePoint(0f, 0f), CurvePoint(0.35f, 0.5f - 0.15f * k), CurvePoint(0.5f, 0.5f), CurvePoint(0.65f, 0.5f + 0.15f * k), CurvePoint(1f, 1f))

    private fun ToneTable.at(row: Int, x: Float, k: Int) = data[(row * ToneTable.SIZE + (x * (ToneTable.SIZE - 1)).toInt()) * 4 + k]

    @Test
    fun aPointOnTheLineIsAnEditThatChangesNothing() {
        assertNull(ToneTable.of(Tone.NONE))
        val straight = Tone.NONE.with(ToneChannel.RED, listOf(CurvePoint(0f, 0f), CurvePoint(0.5f, 0.5f), CurvePoint(1f, 1f)))
        assertNull(ToneTable.of(straight))
        assertFalse(straight.isIdentity)
    }

    @Test
    fun levelsComeBeforeCurves() {
        val all = LevelsSetting(20f, 1.4f, 230f, 8f, 250f)
        val t = ToneTable.of(Tone.NONE.with(ToneChannel.RGB, all).with(ToneChannel.RGB, bend).with(ToneChannel.BLUE, listOf(CurvePoint(0f, 0.1f), CurvePoint(1f, 0.9f))))!!
        assertEquals(listOf(1f, 0f, 0f, 0f), t.parts.toList())
        val x = (0.4f * 1023).toInt() / 1023f
        val c = ToneCurves.evaluate(bend, all.apply(x))
        assertEquals(c, t.at(0, 0.4f, 0), 1e-5f)
        assertEquals(0.1f + 0.8f * c, t.at(0, 0.4f, 2), 1e-4f)
    }

    /** Levels of the lightness between the channels' levels and curves: four steps instead of one table. */
    @Test
    fun lightnessStandsBetweenLevelsAndCurves() {
        val t = ToneTable.of(
            Tone.NONE.with(ToneChannel.RED, LevelsSetting(outWhite = 200f)).with(ToneChannel.LUMA, LevelsSetting(mid = 1.5f)).with(ToneChannel.RGB, bend),
        )!!
        assertEquals(listOf(1f, 1f, 1f, 0f), t.parts.toList())
        assertEquals(200 / 255f, t.at(0, 1f, 0), 1e-5f)
        assertEquals(1f, t.at(1, 1f, 0), 1e-5f)
    }

    @Test
    fun labCurvesLeaveGreysAlone() {
        val lab = Tone.NONE.with(ToneChannel.LAB_A, spread(1.8f)).with(ToneChannel.LUMA, bend)
        val t = ToneTable.of(lab)!!
        assertEquals(listOf(0f, 0f, 0f, 3f), t.parts.toList())
        val middle = (t.data[(2 * 1024 + 511) * 4] + t.data[(2 * 1024 + 512) * 4]) / 2
        assertEquals(0f, middle, 1e-4f)
        assertTrue(lab.hasLab)
        assertEquals(lab, Tone.parse(JSONObject(lab.toJson().toString())))
        val bare = Tone.parse(JSONObject("""{"curves":{"a":[[0,0.1],[1,1]],"b":[[0,0],[0.5,0.6],[1,1]]}}"""))
        assertEquals("without its point on grey it is no curve of ours", ToneChannel.LAB_A.identity, bare.curve(ToneChannel.LAB_A))
        assertEquals(CurvePoint(0.5f, 0.6f), bare.curve(ToneChannel.LAB_B)[1])
    }

    @Test
    fun aTableIsKeptForTheNextDraw() {
        val t = Tone.NONE.with(ToneChannel.RGB, bend)
        assertTrue(ToneTable.of(t) === ToneTable.of(Tone.NONE.with(ToneChannel.RGB, bend)))
        val data = ToneTable.of(t)!!.data
        for (i in 1 until ToneTable.SIZE) assertTrue(abs(data[i * 4] - data[i * 4 - 4]) < 0.004f)
    }

    @Test
    fun editsKeepToneFinishHalationAndLayers() {
        val p = DevelopParams(
            tone = Tone.NONE.with(ToneChannel.LUMA, LevelsSetting(13f, 1.12f, 237f, 5f)).with(ToneChannel.BLUE, bend),
            finish = Finish(exposure = -0.4f, warmth = 31f, tone = Tone.NONE.with(ToneChannel.RGB, bend), on = false),
            filmHalo = 65f,
            masks = listOf(
                MaskLayer(
                    "one", "Radial 1", shape = MaskShape.Radial(0.4f, 0.5f, 0.2f, 0.3f, 10f, 40f),
                    adjust = LayerAdjust(exposure = 0.3f, tone = Tone.NONE.with(ToneChannel.RGB, bend)),
                    strokes = listOf(BrushStroke("s", false, false, 0.05f, 50f, 100f, listOf(0.1f, 0.2f, 0.3f, 0.4f))),
                ),
            ),
        )
        assertEquals(p, Edits.decodeFull(JSONObject(Edits.encodeFull(p).toString()), DevelopParams()))
        val short = Edits.decode(Edits.encode(p, DevelopParams())!!, DevelopParams())!!
        assertEquals(p.tone, short.tone)
        assertEquals(p.finish, short.finish)
        assertEquals(p.filmHalo, short.filmHalo)
        assertEquals(p.masks[0].adjust, short.masks[0].adjust)
        assertNull(Edits.encode(DevelopParams(), DevelopParams()))
    }

    @Test
    fun damagedToneIsLeftOut() {
        assertEquals(Tone.NONE, Tone.parse("x"))
        assertEquals(Tone.NONE, Tone.parse(JSONObject("""{"levels":{"rgb":[1,2]},"curves":{"red":[[0.5,0],[0.2,1]]}}""")))
        assertEquals(Tone.NONE, Tone.parse(JSONObject("""{"levels":{"rgb":[200,1,100,0,255]}}""")))
        val one = Tone.parse(JSONObject("""{"levels":{"rgb":[10,1,200,0,255],"red":"no"}}"""))
        assertEquals(LevelsSetting(black = 10f, white = 200f), one.levels(ToneChannel.RGB))
        assertEquals(LevelsSetting.NONE, one.levels(ToneChannel.RED))
        assertEquals(2f, Finish.parse(JSONObject("""{"exposure":90,"warmth":"a lot"}""")).exposure)
        assertEquals("an eye that is off over nothing is no edit", Finish.NONE, Finish.parse(JSONObject("""{"off":true}""")))
    }

    private fun picture(pixel: (Int) -> List<Int>) = TonePicture(
        200, 100,
        IntArray(20000) { i -> pixel(i % 200).let { (r, g, b) -> (0xff shl 24) or (r shl 16) or (g shl 8) or b } },
    )

    @Test
    fun autoStretchesWhatIsThere() {
        val ramp = ToneHistogram(picture { x -> listOf(40 + x / 2, 50 + x / 2, 60 + x / 2) })
        assertEquals(LevelsSetting(black = 40f, white = 139f), ramp.auto(ToneChannel.RED))
        assertEquals("RGB cuts none of the channels", LevelsSetting(black = 40f, white = 159f), ramp.auto(ToneChannel.RGB))
        assertEquals(20000, ramp[ToneChannel.GREEN].sum())
        assertNull("one tone has no ends", ToneHistogram(picture { listOf(90, 90, 90) }).auto(ToneChannel.LUMA))
        assertNotNull(ToneHistogram(picture { x -> List(3) { x * 255 / 199 } }).auto(ToneChannel.LUMA))
    }

    @Test
    fun pickedTone() {
        val p = picture { x -> if (x < 100) listOf(100, 150, 200) else listOf(30, 30, 30) }
        assertEquals(100 / 255f, p.value(ToneChannel.RED, 0.2f, 0.5f), 0.001f)
        assertEquals(150 / 255f, p.value(ToneChannel.RGB, 0.2f, 0.5f), 0.001f)
        assertEquals(30 / 255f, p.value(ToneChannel.LUMA, 0.9f, 1f), 0.001f)
        assertEquals(Tone.GREY, p.value(ToneChannel.LAB_A, 0.9f, 1f), 0f)
        assertTrue("blue", p.value(ToneChannel.LAB_B, 0.2f, 0.5f) < 0.45f)
        assertEquals("grey has the middle bin", 10000, ToneHistogram(p)[ToneChannel.LAB_B][ToneHistogram.LAB_BINS / 2])
    }

    @Test
    fun beforeIsWhatAChannelGets() {
        var t = Tone.NONE
        for (c in ToneChannel.entries) t = t.with(c, LevelsSetting(black = 9f)).with(c, bend)
        assertEquals(Tone.NONE, t.before(ToneChannel.RGB, inCurves = false))
        assertEquals(LevelsSetting(black = 9f), t.before(ToneChannel.RED, false).levels(ToneChannel.RGB))
        assertEquals(LevelsSetting.NONE, t.before(ToneChannel.RED, false).levels(ToneChannel.GREEN))
        val luma = t.before(ToneChannel.LUMA, inCurves = true)
        assertEquals(LevelsSetting(black = 9f), luma.levels(ToneChannel.LUMA))
        assertEquals(bend, luma.curve(ToneChannel.BLUE))
        assertEquals(ToneCurves.IDENTITY, luma.curve(ToneChannel.LUMA))
        // a and b are worked out together, after everything else.
        for (c in listOf(ToneChannel.LAB_A, ToneChannel.LAB_B)) {
            assertEquals(bend, t.before(c, true).curve(ToneChannel.LUMA))
            assertFalse(t.before(c, true).hasLab)
        }
    }

    @Test
    fun theMiddleHandleAndTheGammaAreOneThing() {
        val l = LevelsSetting(black = 20f, mid = 1.23f, white = 200f)
        assertEquals(l.mid, l.midAt(l.middle), 0.001f)
        assertEquals(0.5f, l.apply(l.middle / 255f), 0.001f)
    }

    @Test
    fun finishKeepsBlackAndWhiteAndNeverTurnsBack() {
        assertNull(FinishTable.of(Finish.NONE))
        for (e in listOf(-2f, 0f, 2f)) for (c in listOf(-100f, 0f, 100f)) for (w in listOf(-100f, 0f, 100f)) {
            val f = Finish(e, c, w)
            val t = FinishTable.of(f) ?: continue
            for (k in 0 until 3) {
                assertEquals(0f, t.data[k], 1e-4f)
                assertEquals(1f, t.data[1023 * 4 + k], 1e-4f)
                for (i in 1 until ToneTable.SIZE) assertTrue(t.data[i * 4 + k] >= t.data[i * 4 - 4 + k] - 1e-6f)
            }
            assertNull("the eye", FinishTable.of(f.copy(on = false)))
        }
        val warm = FinishTable.of(Finish(warmth = 50f))!!
        assertTrue(warm.data[512 * 4] > warm.data[512 * 4 + 2])
    }

    @Test
    fun clipLevelsAreTheLooksOwn() {
        assertEquals(253.5f / 255f, ClipLevels.from(List(3) { 1f }, List(3) { 0f }).white[0], 1e-5f)
        assertEquals("upside down there is no white", ClipLevels.FILE, ClipLevels.from(List(3) { 0f }, List(3) { 1f }))
        val paper = ClipLevels.from(List(3) { 0.85f }, List(3) { 0.08f })
        assertEquals(0.85f - 1.5f / 255f, paper.white[0], 1e-5f)
        assertEquals(0.08f + 1.5f / 255f, paper.black[0], 1e-5f)
    }
}
