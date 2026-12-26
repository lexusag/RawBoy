package app.rawboy.camera.edit

import app.rawboy.camera.CameraSettings
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.develop.FilmLeaks
import app.rawboy.develop.Imprint
import app.rawboy.develop.ImprintFacts
import app.rawboy.export.Pentax645Field
import app.rawboy.export.PhotoFrame
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The effects RawBoy Camera keeps with a photo: its light leak, its frame or date stamp, and what a JPEG has in it already (iOS `PhotoEffectsTests`). */
class PhotoEffectsTest {
    private val facts = ImprintFacts(
        date = "2026:12:26 13:45:02", exposureTime = 0.008, fNumber = 1.78, focalLength = 24.0, iso = 125.0, frameNumber = 7, mode = "FILM",
        compensationEv = -0.33f, spotMetered = true,
    )

    private fun again(p: DevelopParams) = Edits.decodeFull(org.json.JSONObject(Edits.encodeFull(p).toString()), DevelopParams())!!

    @Test
    fun theSameStateReadTwiceIsTheSameEdit() {
        var p = DevelopParams().anotherLeak(4000, 3000, false, 0.3).copy(imprint = CameraSettings().imprint(PhotoFrame.CONTAX_645, facts))
        assertEquals(p, again(p))
        p = p.withLeakStrength(35f).withLeak(false).let { it.copy(imprint = it.imprint!!.copy(on = false)) }
        val back = again(p)
        assertEquals(p, back)
        assertEquals(35f, back.leakStrength, 0f)
        assertFalse(back.leakOn)
        assertEquals(false, back.imprint?.on)
    }

    @Test
    fun anotherLeakKeepsTheStrengthAndIsNew() {
        var p = DevelopParams()
        assertFalse(p.hasLeak)
        p = p.anotherLeak(4000, 3000, false)
        assertEquals(NEW_LEAK_STRENGTH, p.leakStrength, 0f)
        p = p.withLeakStrength(25f)
        val first = p.filmLeaks[0]
        p = p.anotherLeak(4000, 3000, false)
        assertEquals(1, p.filmLeaks.size)
        assertEquals(25f, p.leakStrength, 0f)
        assertNotEquals(first.seed, p.filmLeaks[0].seed)
        assertTrue(p.leakOn)
        assertTrue("turned to nothing it draws nothing", FilmLeaks.isIdentity(p.withLeakStrength(0f).filmLeaks[0]))
    }

    @Test
    fun theBakedListIsWhatThePictureHas() {
        var p = DevelopParams(grain = 0f, bloom = 0f)
        assertEquals("filmGrain and halation have values without a film too", emptySet<BakedEffect>(), BakedEffect.of(p))
        p = p.copy(grain = 20f, film = "gold200")
        assertEquals(setOf(BakedEffect.FILM, BakedEffect.GRAIN, BakedEffect.HALATION), BakedEffect.of(p))
        p = p.copy(filmGrain = 0f, halation = 0f, bloom = 10f).anotherLeak(4000, 3000, false, 0.4)
            .copy(imprint = CameraSettings().imprint(PhotoFrame.DATE_STAMP, facts))
        assertEquals(setOf(BakedEffect.FILM, BakedEffect.BLOOM, BakedEffect.LEAK, BakedEffect.DATE), BakedEffect.of(p))
        p = p.withLeak(false).let { it.copy(imprint = it.imprint!!.copy(on = false)) }
        assertEquals(setOf(BakedEffect.FILM, BakedEffect.BLOOM), BakedEffect.of(p))
    }

    @Test
    fun aFrameSaysWhatTheCameraIsSetToAndTheShotKnows() {
        val s = CameraSettings(pentax645Fields = setOf(Pentax645Field.ISO, Pentax645Field.SHUTTER))
        val info = (s.imprint(PhotoFrame.PENTAX_645, facts)!!.content as Imprint.Content.Frame).info
        assertEquals(125.0, info.iso!!, 0.0)
        assertEquals(0.008, info.exposureTime!!, 0.0)
        assertNull(info.fNumber)
        assertNull(info.date)
        assertNull("nobody knows the date", s.imprint(PhotoFrame.DATE_STAMP, ImprintFacts()))
        assertNull(s.imprint(PhotoFrame.NONE, facts))
    }

    @Test
    fun copiedEffectsLieInTheOtherPhotosFrame() {
        val shot = DevelopParams()
        val cut = shot.copy(cropLeft = 0.2f, cropTop = 0.1f, cropRight = 0.7f, cropBottom = 0.6f).anotherLeak(4000, 3000, false, 0.3)
        val copied = CopiedExtras.of(cut, shot)
        assertTrue(copied.leakChanged)
        assertFalse(copied.frameChanged)
        val there = copied.on(shot, shot, emptySet()) { null }.filmLeaks.single()
        val here = cut.filmLeaks.single()
        // The same place of the frame: twice as large in the whole photo as in half of it.
        assertEquals((here.cx - 0.2f) / 0.5f, there.cx, 1e-4f)
        assertEquals(here.w * 2, there.w, 1e-4f)
        assertEquals("and back it is the same leak", here.cy, copied.on(cut, shot, emptySet()) { null }.filmLeaks.single().cy, 1e-4f)
        // Not onto a picture that has one in it, and off where it was switched off.
        assertTrue(copied.on(shot, shot, setOf(BakedEffect.LEAK)) { null }.filmLeaks.isEmpty())
        assertFalse(CopiedExtras.of(shot, cut).on(cut, cut, emptySet()) { null }.leakOn)
        // A frame says what is known of the other photo; a stamp that can't be made leaves it as it is.
        val framed = shot.copy(imprint = CameraSettings().imprint(PhotoFrame.PENTAX_645, facts))
        val made = CameraSettings().imprint(PhotoFrame.PENTAX_645, facts.copy(iso = 800.0))
        assertEquals(made, CopiedExtras.of(framed, shot).on(shot, shot, emptySet()) { made }.imprint)
        assertNull(CopiedExtras.of(framed, shot).on(shot, shot, emptySet()) { null }.imprint)
    }
}
