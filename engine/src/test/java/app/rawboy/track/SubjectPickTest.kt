package app.rawboy.track

import app.rawboy.track.Figure.Kind.ANIMAL
import app.rawboy.track.Figure.Kind.PERSON
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubjectPickTest {
    private fun person(x: Float, y: Float, w: Float = 0.2f, h: Float = 0.6f): Figure {
        val box = Box.around(x, y, w, h)
        return Figure(PERSON, box, FigureHead.guess(box, 240, 320))
    }

    private fun animal(x: Float, y: Float, side: Float = 0.15f) = Box.around(x, y, side, side).let { Figure(ANIMAL, it, it) }

    @Test
    fun aTapAnywhereOnAPersonMeansThem() {
        val left = person(0.3f, 0.5f)
        val right = person(0.7f, 0.5f)
        assertEquals(left, SubjectPick.at(0.3f, 0.75f, listOf(left, right)))
        assertEquals(right, SubjectPick.at(0.7f, 0.25f, listOf(left, right)))
        assertNull(SubjectPick.at(0.5f, 0.05f, listOf(left, right)))
    }

    @Test
    fun aCatOnALapIsTheCatButAHeadIsItsPerson() {
        val someone = person(0.5f, 0.5f, 0.5f, 0.8f)
        val cat = animal(0.5f, 0.65f)
        assertEquals(cat, SubjectPick.at(0.5f, 0.65f, listOf(someone, cat)))
        val onShoulder = animal(someone.aim.x, someone.aim.y, 0.3f)
        assertEquals(someone, SubjectPick.at(someone.aim.x, someone.aim.y, listOf(onShoulder, someone)))
    }

    @Test
    fun theTriggerMeansThePersonInFront() {
        val near = person(0.45f, 0.5f, 0.3f, 0.8f)
        val far = person(0.8f, 0.4f, 0.08f, 0.2f)
        val dog = animal(0.5f, 0.7f, 0.6f)
        assertEquals(near, SubjectPick.main(listOf(dog, far, near)))
        assertEquals(dog, SubjectPick.main(listOf(dog)))
        assertNull(SubjectPick.main(emptyList()))
    }

    @Test
    fun theFollowedPersonIsTheOneThePatchIsOn() {
        val last = person(0.4f, 0.5f)
        val ours = person(0.45f, 0.5f)
        val other = person(0.62f, 0.5f)
        assertEquals(ours, SubjectPick.again(last, 0.45f to 0.3f, 0, listOf(other, ours)))
        // Ours missed by the finder: the patch still has it, and nobody else is taken for it.
        assertNull(SubjectPick.again(last, 0.4f to 0.3f, 0, listOf(other)))
    }

    @Test
    fun whileUnseenSomebodyPassingInFrontIsNotTaken() {
        val last = person(0.4f, 0.5f)
        val inFront = person(0.45f, 0.5f, 0.6f, 1f)
        assertNull(SubjectPick.again(last, null, 300, listOf(inFront)))
        assertNotNull(SubjectPick.again(last, null, 300, listOf(person(0.42f, 0.5f))))
        val two = listOf(person(0.42f, 0.5f), person(0.55f, 0.5f))
        assertNull("not sure yet", SubjectPick.again(last, null, 300, two))
        assertEquals(two[0], SubjectPick.again(last, null, 600, two))
        assertNull(SubjectPick.again(last, null, 600, listOf(animal(0.4f, 0.5f))))
    }

    @Test
    fun theOnlyPersonIsTakenUpAgainWhereverTheyComeBack() {
        val last = person(0.1f, 0.5f)
        val back = person(0.85f, 0.5f)
        assertNull(SubjectPick.again(last, null, 1_000, listOf(back)))
        assertEquals(back, SubjectPick.again(last, null, 2_000, listOf(back)))
        assertNull(SubjectPick.again(last, null, 2_000, listOf(back, person(0.6f, 0.5f))))
    }

    @Test
    fun boxesTurnWithThePicture() {
        val b = Box(0.1f, 0.2f, 0.3f, 0.6f)
        // The top left corner goes to the top right.
        val turned = b.turned(90)
        assertEquals(0.4f, turned.left, 1e-5f)
        assertEquals(0.1f, turned.top, 1e-5f)
        for (d in listOf(0, 90, 180, 270)) {
            val back = b.turned(d).turned(-d)
            assertEquals(b.left, back.left, 1e-5f)
            assertEquals(b.bottom, back.bottom, 1e-5f)
        }
    }

    @Test
    fun theHeadIsMeasuredFromThePose() {
        // MediaPipe's portrait.jpg at 320 px: the face detector's box is 72 px wide around (126, 71).
        val points = MutableList(33) { 127f to 200f }
        points[0] = 127f to 72f
        points[2] = 140f to 60f
        points[5] = 114f to 60f
        points[7] = 153f to 62f
        points[8] = 100f to 62f
        points[11] = 190f to 137f
        points[12] = 64f to 137f
        val box = Box(13f / 213, 4f / 320, 213f / 213, 314f / 320)
        val head = FigureHead.of(points, box, 213, 320)!!
        assertEquals(127f, head.x * 213, 2f)
        assertEquals(63f, head.y * 320, 2f)
        assertEquals(72f, head.width * 213, 4f)
        assertNull("off the figure", FigureHead.of(points, Box(0f, 0.7f, 0.2f, 1f), 213, 320))
        assertTrue(FigureHead.guess(box, 213, 320).holds(0.55f, 0.15f))
    }

    @Test
    fun onlyADarkCopyIsStretched() {
        val dim = ByteArray(1000) { (5 + it % 30).toByte() }
        val levels = DarkLevels.of(dim, dim.size)!!
        assertEquals(0, levels[5])
        assertTrue("${levels[34]}", levels[34] > 220)
        assertEquals(255, levels[200])
        assertTrue(levels.toList().zipWithNext().all { (a, b) -> a <= b })
        assertNull(DarkLevels.of(ByteArray(1000) { (it % 200).toByte() }, 1000))
        // Black all over: nothing to divide by.
        assertEquals(0, DarkLevels.of(ByteArray(1000), 1000)!![0])
    }
}
