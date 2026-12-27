package app.rawboy.track

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.random.Random

/** People as textured bodies with a textured head on a dull background; the finder is told where they are. */
class SubjectTrackerTest {
    private class Someone(var x: Int, var y: Int, seed: Int, val kind: Figure.Kind = Figure.Kind.PERSON) {
        var head = texture(seed, HEAD)
        val body = texture(seed + 100, BODY)
        var found = true
        /** The pose has the head this far below where it is. */
        var wrong = 0f
        /** The pose finds no head: only the guess from the figure is left, this far below the head. */
        var guess: Float? = null
        /** Drawn plain: covered. */
        var covered = false
        val headY get() = y - (BODY + HEAD) / 2
        val figure: Figure
            get() {
                val head = Box.around(x / W.toFloat(), headY / H.toFloat(), HEAD / W.toFloat(), HEAD / H.toFloat())
                val box = Box(head.left - 0.05f, head.top, head.right + 0.05f, (y + BODY / 2) / H.toFloat())
                return Figure(kind, box, if (kind == Figure.Kind.PERSON) head else box)
            }
    }

    private val people = ArrayList<Someone>()
    private var now = 10_000L
    private var looks = 0
    /** How long a look takes, ms. */
    private var cost = 0L
    private val tracker = SubjectTracker(
        object : FigureFinder {
            override fun figures(frame: LumaFrame, around: Box?): List<Figure> {
                looks++
                now += cost
                // The guess is a little low, as from the figure alone.
                return people.filter { it.found }.map { it.figure }.map { if (it.kind == Figure.Kind.PERSON) it.copy(aim = it.aim.moved(0f, people.first { p -> p.figure.box == it.box }.guess ?: 0.02f)) else it }
            }

            override fun head(frame: LumaFrame, figure: Figure) =
                people.first { it.figure.box == figure.box }.takeIf { it.guess == null }?.let { it.figure.aim.moved(0f, it.wrong) }
        },
        { it.run() }, { now },
    )
    private val background = Random(1).let { r -> ByteArray(W * H) { (90 + r.nextInt(12)).toByte() } }

    private fun picture(): LumaFrame {
        val f = background.copyOf()
        for (p in people) {
            fun put(tex: ByteArray, side: Int, cx: Int, cy: Int) {
                for (j in 0 until side) for (i in 0 until side) {
                    val x = cx - side / 2 + i
                    val y = cy - side / 2 + j
                    if (x in 0 until W && y in 0 until H) f[y * W + x] = if (p.covered) 95 else tex[j * side + i]
                }
            }
            put(p.body, BODY, p.x, p.y)
            put(p.head, HEAD, p.x, p.headY)
        }
        return LumaFrame(W, H, f, 0)
    }

    private fun next(faces: List<Box> = emptyList()): SubjectTracker.Sight? {
        now += 40
        return tracker.frame(picture(), faces)
    }

    private fun assertOn(p: Someone, s: SubjectTracker.Sight?, off: Float = 0.02f) {
        assertTrue("$s", s != null && s.seen)
        assertEquals(p.figure.aim.x, s!!.x, off)
        assertEquals(p.figure.aim.y, s.y, off)
    }

    @Test
    fun aTapOnABodyFollowsTheHeadAndTheMarkSlidesThere() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        val first = next()!!
        assertEquals(a.y / H.toFloat(), first.y, 0.01f)
        val second = next()!!
        assertTrue(second.changed)
        assertOn(a, second)
        // The mark leaves the tapped spot gently.
        assertEquals(first.markY, second.markY, 0.01f)
        val marks = (1..12).map { next()!!.also { s -> assertFalse(s.changed) }.markY }
        assertTrue("$marks", (listOf(second.markY) + marks).zipWithNext().all { (p, q) -> abs(p - q) < 0.05f })
        assertEquals(a.figure.aim.y, marks.last(), 0.01f)
    }

    @Test
    fun aTapOnAThingFollowsTheThing() {
        val a = Someone(90, 200, 2).also { people += it }
        a.found = false
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(30) { a.x += 1; next() }
        val s = next()!!
        assertEquals(a.x / W.toFloat(), s.x, 0.02f)
        assertEquals(a.y / H.toFloat(), s.y, 0.02f)
        assertFalse(tracker.onFigure)
        assertEquals("each look also closer around the tap", 2 * SubjectTracker.TRIES, looks)
    }

    @Test
    fun aFigureMissedAtTheTapIsFoundInTheNextLook() {
        val a = Someone(90, 200, 2).also { people += it }
        a.found = false
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(4) { next() }
        assertFalse(tracker.onFigure)
        a.found = true
        val sights = (1..8).map { next()!! }
        assertEquals("told once that it is another place", 1, sights.count { it.changed })
        assertOn(a, sights.last())
    }

    @Test
    fun anUprightEdgeTellsOnlyWhereItIsSideways() {
        val edge = { shift: Int -> LumaFrame(W, H, ByteArray(W * H) { (if (it % W < 100 + shift) 40 else 160).toByte() }, 0) }
        val alone = SubjectTracker(null, { it.run() }, { now })
        alone.start(100f / W, 0.5f)
        repeat(5) {
            now += 40
            val s = alone.frame(edge(it))!!
            if (it > 0) assertTrue("$s", s.seen && s.sureX && !s.sureY)
        }
    }

    /** 214 ms a look on the phone, four times a second, kept a core busy. */
    @Test
    fun slowLooksComeLessOften() {
        val a = Someone(90, 200, 2).also { people += it }
        cost = 200
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        val from = now
        repeat(100) { next() }
        assertTrue("$looks looks in ${now - from} ms", looks * cost <= (now - from) * 0.36f)
        // Out of sight they are wanted soon again.
        a.covered = true
        a.found = false
        repeat(5) { next() }
        val before = looks
        val lost = now
        repeat(10) { next() }
        assertTrue("${looks - before} looks in ${now - lost} ms", (looks - before) * (SubjectTracker.LOOK_MS + 50) >= now - lost - 300)
    }

    @Test
    fun oneLookWithTheHeadElsewhereMovesNothing() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(20) { next() }
        a.wrong = 0.25f
        val before = looks
        while (looks == before) assertOn(a, next())
        a.wrong = 0f
        repeat(30) {
            val s = next()!!
            assertFalse(s.changed)
            assertOn(a, s)
        }
    }

    @Test
    fun aHeadFoundElsewhereTwiceIsMovedTo() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(20) { next() }
        a.wrong = 0.2f
        val sights = (1..40).map { next()!! }
        assertEquals(1, sights.count { it.changed })
        assertEquals(a.figure.aim.y + 0.2f, sights.last().y, 0.03f)
    }

    @Test
    fun aHeldHeadIsNotLeftForAGuess() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(20) { next() }
        a.guess = 0.2f
        repeat(60) {
            val s = next()!!
            assertFalse(s.changed)
            assertOn(a, s)
        }
    }

    @Test
    fun theFaceTheCameraSeesIsNotLeftForThePose() {
        val a = Someone(90, 200, 2).also { people += it }
        a.wrong = 0.25f
        val face = a.figure.aim
        tracker.start(face.x, face.y, face)
        repeat(60) { assertOn(a, next(listOf(face))) }
    }

    @Test
    fun anExactSpotStaysWhereItWasPut() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat(), exact = true)
        repeat(20) { a.x += 1; next() }
        assertEquals(a.y / H.toFloat(), next()!!.y, 0.02f)
        assertEquals(0, looks)
    }

    @Test
    fun anAnimalIsFollowedAsAWhole() {
        val cat = Someone(90, 200, 3, Figure.Kind.ANIMAL).also { people += it }
        tracker.start(cat.x / W.toFloat(), (cat.y + 15) / H.toFloat())
        next()
        assertOn(cat, next())
        repeat(20) { cat.x += 2; next() }
        assertOn(cat, next())
    }

    @Test
    fun aTurnedHeadIsFoundByTheFigure() {
        val a = Someone(60, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(5) { next() }
        a.head = texture(50, HEAD)
        val sights = (1..10).map { a.x += 1; next()!! }
        assertTrue(sights.any { !it.seen })
        assertTrue(sights.none { it.searching })
        assertOn(a, sights.last())
        repeat(20) { a.x += 2; next() }
        assertOn(a, next())
    }

    @Test
    fun aFaceTheCameraSeesIsFollowedAtOnceAndItsFigureWhenItTurns() {
        val a = Someone(60, 200, 2).also { people += it }
        val face = a.figure.aim
        tracker.start(face.x, face.y, face = face)
        assertOn(a, next(listOf(face)))
        repeat(10) { next() }
        a.head = texture(51, HEAD)
        repeat(10) { next() }
        assertOn(a, next())
    }

    @Test
    fun somebodyElseIsNotTakenWhileThePersonIsSeen() {
        val a = Someone(60, 200, 2).also { people += it }
        val b = Someone(130, 200, 7).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(5) { next() }
        a.found = false
        repeat(40) { assertOn(a, next()) }
        b.x -= 10
        assertOn(a, next())
    }

    @Test
    fun theTriggerTakesThePersonNotTheMiddle() {
        val a = Someone(130, 200, 2).also { people += it }
        tracker.start(0.5f, 0.5f, any = true)
        next()
        assertOn(a, next())
    }

    @Test
    fun aPlainSpotOnAPersonIsNoReasonToGiveUp() {
        val a = Someone(90, 200, 2).also { people += it }
        a.body.fill(100)
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        assertNull(next()!!.end)
        assertOn(a, next())
        people.clear()
        tracker.start(0.5f, 0.5f)
        now += 40
        val plain = LumaFrame(W, H, ByteArray(W * H) { 90 }, 0)
        assertNull(tracker.frame(plain)!!.end)
        now += 40
        assertEquals(SubjectTracker.End.TOO_PLAIN, tracker.frame(plain)!!.end)
        assertNull(tracker.frame(plain))
    }

    @Test
    fun aPersonGoneForGoodIsLostAfterASearch() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(10) { next() }
        people.clear()
        val sights = generateSequence { next() }.take(400).toList()
        assertTrue(sights[20].searching)
        assertEquals(SubjectTracker.End.LOST, sights.last().end)
        assertTrue("${sights.size}", sights.size in 200..280)
    }

    @Test
    fun aPersonBackAfterAWhileIsTakenUpAgain() {
        val a = Someone(40, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(10) { next() }
        people.clear()
        repeat(75) { next() }
        a.x = 140
        a.head = texture(60, HEAD)
        people += a
        val back = (1..20).map { next()!! }
        assertTrue(back.first { it.seen }.changed)
        assertOn(a, back.last())
    }

    @Test
    fun aHotPhoneLooksLessOften() {
        val a = Someone(90, 200, 2).also { people += it }
        tracker.start(a.x / W.toFloat(), a.y / H.toFloat())
        repeat(50) { next() }
        val often = looks
        tracker.saving = true
        repeat(50) { next() }
        assertTrue("$often, then ${looks - often}", looks - often <= often / 2)
    }

    companion object {
        private const val W = 180
        private const val H = 320
        private const val HEAD = 30
        private const val BODY = 44

        private fun texture(seed: Int, side: Int) = Random(seed).let { r -> ByteArray(side * side) { (30 + r.nextInt(200)).toByte() } }
    }
}
