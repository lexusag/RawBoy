package app.rawboy.camera.edit

import app.rawboy.develop.CurvePoint
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FaceBox
import app.rawboy.develop.FacePlace
import app.rawboy.develop.FaceRoster
import app.rawboy.develop.FaceValue
import app.rawboy.develop.Finish
import app.rawboy.develop.HealSpot
import app.rawboy.develop.LevelsSetting
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import app.rawboy.develop.Masks
import app.rawboy.develop.Tone
import app.rawboy.develop.ToneChannel
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** What Copy edits and a preset take, and what they do to other photos (iOS `EditPresetTests` and the copies in `MaskMathTests`). */
class EditClipboardTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /** A photo shot with Velvia; Portra is a third of a stop lighter. */
    private class Photo(override val shot: DevelopParams, override val raw: Boolean = true) : PhotoLooks {
        override val baked: Set<BakedEffect> = emptySet()
        private val own = LookPick(LookPick.Kind.FILM, "velvia50", 80f)
        override fun look(text: String?) = LookPick.parse(text) ?: own
        override fun text(pick: LookPick?) = if (pick == null || pick == own) null else pick.text
        override fun base(text: String?) = if (text == null) shot else shot.copy(exposure = shot.exposure + 0.3f, film = "portra400")
        override fun carry(state: EditState, to: String?, saturation: Float): EditState {
            val from = base(state.look)
            val new = base(to)
            return EditState(state.params.copy(exposure = state.params.exposure - from.exposure + new.exposure, film = new.film), to)
        }
    }

    private fun shot(kelvin: Float) = DevelopParams(exposure = 0.3f, temperature = kelvin, tint = 4f)

    private fun edited(shot: DevelopParams) = shot.copy(
        exposure = shot.exposure + 0.7f, shadows = shot.shadows + 20f, temperature = 6800f, tint = 12f, saturation = 15f,
        tone = Tone().with(ToneChannel.RGB, LevelsSetting(black = 12f)),
    )

    private fun preset(p: DevelopParams, photo: Photo, parts: Set<EditPart> = EditPart.ALL) = CopiedEdits.forPreset(EditState(p), photo, parts)

    private fun again(e: CopiedEdits) = EditPreset.parse(EditPreset(name = "A", edits = e).toJson().toString())!!.edits

    @Test
    fun thePhotoItWasSavedFromLooksTheSame() {
        val photo = Photo(shot(5200f))
        val p = edited(photo.shot)
        val read = again(preset(p, photo))
        assertEquals(setOf(EditPart.CROP, EditPart.HEAL, EditPart.LAYERS), EditPart.ALL - read.parts)
        val out = read.pasted(EditState(photo.shot), photo).state.params
        assertEquals(6800f, out.temperature, 1f)
        assertEquals(12f, out.tint, 0.001f)
        assertEquals(p.exposure, out.exposure, 0.001f)
        assertEquals(p.shadows, out.shadows, 0.001f)
        assertEquals(15f, out.saturation, 0f)
        assertEquals(p.tone, out.tone)
        assertEquals("put on once more it changes nothing", out, read.pasted(EditState(out), photo).state.params)
    }

    /** Lamp light stays lamp light, as much warmer as the preset's photo was made. */
    @Test
    fun aPresetsWhiteIsAShiftInAnyLight() {
        val day = Photo(shot(5200f))
        val lamp = Photo(shot(3000f))
        val edits = again(preset(edited(day.shot), day, setOf(EditPart.COLOR)))
        val out = edits.pasted(EditState(lamp.shot), lamp).state.params
        assertEquals(1e6f / 6800 - 1e6f / 5200, 1e6f / out.temperature - 1e6f / 3000, 0.1f)
        assertTrue(out.temperature < 3600)
        assertEquals("only the parts it has", lamp.shot.exposure, out.exposure, 0f)
        val jpeg = edits.pasted(EditState(day.shot), Photo(day.shot, raw = false))
        assertTrue(jpeg.whiteSkipped)
        assertEquals(day.shot.temperature, jpeg.state.params.temperature, 0f)
        assertEquals(15f, jpeg.state.params.saturation, 0f)
    }

    @Test
    fun anUntouchedWhiteIsTheShotsOwn() {
        val day = Photo(shot(5237.4f))
        val other = Photo(shot(4111.3f))
        val out = preset(day.shot.copy(saturation = 10f), day, setOf(EditPart.COLOR)).pasted(EditState(edited(other.shot)), other).state.params
        assertEquals(other.shot.temperature, out.temperature, 0f)
        assertEquals(other.shot.tint, out.tint, 0f)
    }

    @Test
    fun copiedEditsAreDistancesFromTheShotButTheWhiteIsOne() {
        val a = Photo(shot(5200f))
        val b = Photo(shot(4600f).copy(exposure = -0.4f))
        val out = CopiedEdits.of(EditState(edited(a.shot)), a, "a").pasted(EditState(b.shot), b).state.params
        assertEquals("+0.7 EV there too", 0.3f, out.exposure, 0.001f)
        assertEquals("a series in one light gets one white", 6800f, out.temperature, 0f)
    }

    @Test
    fun anotherFilmComesWithItsOwnBase() {
        val a = Photo(DevelopParams())
        val portra = LookPick(LookPick.Kind.FILM, "portra400", 60f).text
        val p = a.base(portra).let { it.copy(exposure = it.exposure + 0.5f, finish = Finish(contrast = 20f)) }
        val read = again(CopiedEdits.forPreset(EditState(p, portra), a, EditPart.ALL))
        val on = read.pasted(EditState(a.shot), a).state
        assertEquals(portra, on.look)
        assertEquals(p.exposure, on.params.exposure, 0.001f)
        assertEquals(p.finish, on.params.finish)
        // Saved with the film it was shot with: on that photo it is no other film.
        val own = CopiedEdits.forPreset(EditState(a.shot), a, setOf(EditPart.LOOK))
        assertNull(own.pasted(on, a).state.look)
    }

    @Test
    fun partsOfANewerVersionAreLeftOut() {
        val json = """{"parts": ["light", "hologram"], "values": {"EXPOSURE": 0.5, "SPARKLE": 3}}"""
        val edits = CopiedEdits.parse(org.json.JSONObject(json))!!
        assertEquals(setOf(EditPart.LIGHT), edits.parts)
        val photo = Photo(shot(5000f))
        assertEquals(0.8f, edits.pasted(EditState(photo.shot), photo).state.params.exposure, 0.001f)
        assertNull(CopiedEdits.parse(org.json.JSONObject("""{"parts": ["hologram"]}""")))
        assertNull(EditPreset.parse("{\"format\":\"something else\"}"))
        assertNull(EditPreset.parse("{"))
    }

    @Test
    fun theStoreKeepsRenamesAndRemoves() {
        val dir = File(tmp.root, "presets")
        val store = EditPresetStore(dir)
        val photo = Photo(shot(5000f))
        val edits = preset(edited(photo.shot), photo, setOf(EditPart.LIGHT))
        listOf("Preset 1", "Preset 3", "Sunset").forEachIndexed { i, name ->
            assertTrue(store.save(EditPreset(name = name, date = i.toLong(), edits = edits), byteArrayOf(i.toByte())))
        }
        assertEquals(listOf("Sunset", "Preset 3", "Preset 1"), store.presets.value.map { it.name })
        assertEquals("Preset 2", EditPreset.freeName(store.presets.value) { "Preset $it" })
        val middle = store.presets.value[1].copy(name = "Winter")
        assertTrue(store.save(middle))
        assertEquals(listOf("Sunset", "Winter", "Preset 1"), EditPresetStore(dir).presets.value.map { it.name })
        assertEquals("a new name keeps the picture", 1, store.picture(middle).readBytes().single().toInt())
        store.remove(middle)
        assertFalse(store.picture(middle).exists())
        assertEquals(2, EditPresetStore(dir).presets.value.size)
    }

    @Test
    fun retouchGoesToWhoeverIsThereAndSpotsOnlyWhenTicked() {
        fun roster(n: Int) = (0 until n).fold(FaceRoster()) { r, i -> r.add(FacePlace(FaceBox(0.1 + 0.3 * i, 0.2, 0.1 + 0.05 * i, 0.2))).first }
        val mine = roster(2)
        val theirs = roster(3)
        val photo = Photo(DevelopParams())
        val spot = HealSpot(x = 0.5f, y = 0.5f, radius = 0.01f, source = listOf(0.6f, 0.5f))
        val p = photo.shot.copy(
            faces = photo.shot.faces.set(FaceValue.AMOUNT, 40f, null, mine).set(FaceValue.TEETH, 30f, mine.faces[0].id, mine), healSpots = listOf(spot),
        )
        val other = photo.shot.copy(faces = photo.shot.faces.set(FaceValue.REDNESS, 70f, theirs.faces[2].id, theirs))
        // The selected face's values, for everybody there; the other photo keeps its own faces.
        val there = CopiedEdits.of(EditState(p), photo, "a", face = mine.faces[0].id).pasted(EditState(other), photo).state.params
        assertEquals(theirs, there.faces.roster)
        assertTrue(there.faces.own.isEmpty())
        assertEquals(30f, there.faces.all[FaceValue.TEETH], 0f)
        assertEquals(40f, there.faces.all[FaceValue.AMOUNT], 0f)
        assertEquals(0f, there.faces.all[FaceValue.REDNESS], 0f)
        assertTrue(there.healSpots.isEmpty())
        // Nobody selected: the largest face's.
        assertEquals(0f, CopiedEdits.of(EditState(p), photo, "a").pasted(EditState(photo.shot), photo).state.params.faces.all[FaceValue.TEETH], 0f)
        assertEquals(listOf(spot), CopiedEdits.of(EditState(p), photo, "a", setOf(EditPart.HEAL)).pasted(EditState(other), photo).state.params.healSpots)
        assertEquals(setOf(EditPart.RETOUCH), preset(p, photo, setOf(EditPart.RETOUCH, EditPart.HEAL)).parts)
    }

    @Test
    fun aLayerAloneIsAddedUntilThereIsNoRoom() {
        val photo = Photo(DevelopParams())
        val one = CopiedEdits.of(MaskLayer("w", "w", shape = MaskShape.Brush), null, "a")
        val now = photo.shot.copy(masks = listOf(MaskLayer("old", "old", shape = MaskShape.Brush)))
        val out = one.pasted(EditState(now), photo)
        assertEquals(listOf("old", "w"), out.state.params.masks.map { it.name })
        assertFalse(out.layersFull)
        val full = photo.shot.copy(masks = List(Masks.MAX_LAYERS) { MaskLayer("$it", "", shape = MaskShape.Brush) })
        val none = one.pasted(EditState(full), photo)
        assertTrue(none.layersFull)
        assertEquals(full, none.state.params)
    }

    @Test
    fun aPasteCanTakeLessOfWhatIsHeld() {
        val photo = Photo(shot(5200f))
        val all = CopiedEdits.of(EditState(edited(photo.shot)), photo, "a")
        val light = all.taking(setOf(EditPart.LIGHT, EditPart.CROP))
        assertEquals("only what was taken from the photo", setOf(EditPart.LIGHT), light.parts)
        val out = light.pasted(EditState(photo.shot), photo).state.params
        assertNotEquals(photo.shot.exposure, out.exposure)
        assertEquals(photo.shot.temperature, out.temperature, 0f)
        assertEquals(all.parts, light.taking(all.held).parts)
        assertEquals(0, all.count(EditPart.LAYERS))
        val curves = photo.shot.copy(tone = Tone().with(ToneChannel.LAB_A, listOf(CurvePoint(0f, 0f), CurvePoint(0.5f, 0.5f), CurvePoint(0.6f, 0.66f), CurvePoint(1f, 1f))))
        assertEquals(curves.tone, again(preset(curves, photo)).pasted(EditState(photo.shot), photo).state.params.tone)
    }
}
