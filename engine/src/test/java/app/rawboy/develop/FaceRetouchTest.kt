package app.rawboy.develop

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The retouch of single faces: their lasting numbers, whose value is whose, what is saved. Ports iOS `FaceMasksTests` and `FaceRetouchTests`. */
class FaceRetouchTest {
    private fun box(x: Double, y: Double = 0.4, side: Double = 0.1) = FacePlace(FaceBox(x, y, side, side))

    // ---- Numbers ----

    @Test
    fun numbersStayWithTheFaces() {
        val (first, ids) = FaceRoster().update(listOf(box(0.7), box(0.1), box(0.4)))
        assertEquals("new ones from left to right", listOf(3, 1, 2), ids)
        // Another order, boxes a little off: the same faces.
        val (moved, again) = first.update(listOf(box(0.41), box(0.705), box(0.1, 0.41)))
        assertEquals(listOf(2, 3, 1), again)
        assertEquals(box(0.41), moved.faces.first { it.id == 2 }.place)
    }

    @Test
    fun aLostFaceKeepsItsNumberAndNewOnesGetNewNumbers() {
        var roster = FaceRoster().update(listOf(box(0.1), box(0.4))).first
        val (second, ids) = roster.update(listOf(box(0.4), box(0.8)))
        assertEquals(listOf(2, 3), ids)
        assertEquals(listOf(1, 2, 3), second.faces.map { it.id })
        val (third, back) = second.update(listOf(box(0.1)))
        assertEquals(listOf(1), back)
        // Marked by hand while the finder doesn't see it: the same face, with its settings.
        assertFalse(third.faces.first { it.id == 3 }.byHand)
        val (byHand, id) = third.add(box(0.8))
        roster = byHand
        assertEquals(3, id)
        assertTrue(roster.faces.first { it.id == 3 }.byHand)
    }

    @Test
    fun closeFacesDontSwap() {
        val roster = FaceRoster().update(listOf(box(0.40), box(0.45))).first
        // Both moved right: the left one now overlaps the right one's old place too.
        assertEquals(listOf(2, 1), roster.update(listOf(box(0.46), box(0.41))).second)
    }

    @Test
    fun aFaceMarkedByHandIsSaved() {
        val one = FaceRoster().update(listOf(box(0.1))).first
        val (known, first) = one.add(box(0.11))
        assertEquals(1, first)
        val (roster, second) = known.add(box(0.6))
        assertEquals(2, second)
        assertTrue(roster.faces.all { it.byHand })
        val saved = FaceRoster.parse(JSONObject(roster.toJson().toString()))
        assertEquals(roster, saved)
        assertEquals(listOf(3, 2), saved.update(listOf(box(0.9), box(0.61))).second)
    }

    // ---- Values ----

    private val found = FaceRoster().update(listOf(0.1, 0.4, 0.7).map { FacePlace(FaceBox(it, 0.25, 0.125, 0.25)) })
    private val roster = found.first
    private val ids = found.second

    @Test
    fun aFaceOfItsOwnAndAll() {
        var f = FaceRetouch.NONE.set(FaceValue.AMOUNT, 40f, null, roster).set(FaceValue.REDNESS, 30f, ids[1], roster)
        fun of(v: FaceValue) = ids.map { f[it][v] }
        assertEquals(listOf(40f, 40f, 40f), of(FaceValue.AMOUNT))
        assertEquals(listOf(0f, 30f, 0f), of(FaceValue.REDNESS))
        assertEquals(setOf(ids[1]), f.own.keys)
        // All changes the one value on every face and leaves the others where they differ.
        f = f.set(FaceValue.AMOUNT, 60f, null, roster)
        assertEquals(listOf(60f, 60f, 60f), of(FaceValue.AMOUNT))
        assertEquals(listOf(0f, 30f, 0f), of(FaceValue.REDNESS))
        f = f.set(FaceValue.REDNESS, 0f, null, roster)
        assertTrue("no longer different from the others", f.own.isEmpty())
        // One face without retouch among the rest.
        f = f.set(FaceValue.AMOUNT, 0f, ids[0], roster)
        assertFalse(f[ids[0]].isActive)
        assertTrue(f[ids[2]].isActive)
    }

    @Test
    fun zeroIsNoEdit() {
        val plain = DevelopParams()
        val on = plain.copy(faces = plain.faces.set(FaceValue.AMOUNT, 40f, ids[0], roster))
        assertNotEquals(plain, on)
        assertEquals("the faces found don't count as an edit", plain, on.copy(faces = on.faces.set(FaceValue.AMOUNT, 0f, ids[0], roster)))
        assertEquals(FaceRetouch.NONE, FaceRetouch.of(FaceValues.NONE, roster))
    }

    @Test
    fun oneSliderNeverChangesAnother() {
        val auto = FaceValues.NONE.with(FaceValue.AMOUNT, 40f)
        val v = auto.with(FaceValue.REDNESS, 20f)
        assertEquals(auto.skin.redness + 20, v.skin.redness, 0.001f)
        assertEquals(auto.skin.blemishes, v.skin.blemishes)
        assertEquals(auto.skin.lines, v.skin.lines)
        assertEquals(100f, v.with(FaceValue.SHINE, 300f)[FaceValue.SHINE])
    }

    @Test
    fun damagedJsonGivesNoFaceAWrongValue() {
        assertEquals(FaceRetouch.NONE, FaceRetouch.parse("x"))
        assertEquals("a value of a face nobody has", FaceRetouch.NONE, FaceRetouch.parse(JSONObject("""{"all":{"amount":"40"},"own":{"9":{"amount":40}}}""")))
        val f = FaceRetouch.NONE.set(FaceValue.LINES, 12f, ids[2], roster)
        val json = JSONObject(f.toJson().toString())
        assertEquals(f, FaceRetouch.parse(json))
        fun face(id: Int, vararg box: Double) = JSONObject().put("id", id).put("box", JSONArray(box.toList()))
        json.put("roster", JSONObject().put("next", 1).put("faces", JSONArray(listOf(face(ids[2], 0.7, 0.25, 0.125, 0.25), face(ids[2], 0.0, 0.0, 1.0, 1.0), face(8, 2.0, 2.0, 1.0, 1.0)))))
        val back = FaceRetouch.parse(json)
        assertEquals(listOf(ids[2]), back.roster.faces.map { it.id })
        assertTrue("a number isn't given twice", back.roster.add(box(0.05, 0.05)).second > ids[2])
    }

    @Test
    fun facesTravelWithTheEdits() {
        val p = DevelopParams(faces = FaceRetouch.NONE.set(FaceValue.WHITES, 25f, ids[1], roster))
        assertEquals(p.faces, Edits.decodeFull(JSONObject(Edits.encodeFull(p).toString()), DevelopParams())?.faces)
    }
}
