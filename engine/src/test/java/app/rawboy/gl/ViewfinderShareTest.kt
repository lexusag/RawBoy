package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class ViewfinderShareTest {
    /** A point of the picture after [turns] clockwise quarter turns (fractions, y down). */
    private fun turned(p: Pair<Int, Int>, turns: Int): Pair<Int, Int> =
        (0 until Math.floorMod(turns, 4)).fold(p) { (x, y), _ -> (1 - y) to x }

    private fun mirrored(p: Pair<Int, Int>) = (1 - p.first) to p.second

    @Test
    fun theFilesPictureLandsWhereTheViewfindersOwnDoes() {
        val corner = 0 to 0 // one corner of the sensor says it all: turns and mirrors keep the rest in place
        for (view in listOf(90, 270)) for (device in 0 until 360 step 90) for (window in 0..3) for (mirror in listOf(false, true)) {
            val file = Math.floorMod(if (mirror) view - device else view + device, 360)
            val own = turned(if (mirror) mirrored(turned(corner, view / 90)) else turned(corner, view / 90), window)
            val turns = ViewfinderShare.turns(view, file, window, mirror)
            val shared = turned(turned(corner, file / 90), turns).let { if (mirror) mirrored(it) else it }
            assertEquals("view $view file $file window $window mirror $mirror", own, shared)
        }
    }

    @Test
    fun theNewestPictureIsShownAndTheOneItReplacesIsUsedAgain() {
        val ring = PictureRing(null)
        val a = ring.take()!!
        assertFalse(ring.started)
        ring.publish(a)
        assertTrue(ring.started)
        val b = ring.take()!!
        ring.publish(b) // a was never shown
        assertSame(b, ring.newest())
        assertNull(ring.newest())
        val left = List(2) { ring.take() }
        assertTrue(left.contains(a))
        assertFalse(left.contains(b))
    }

    @Test
    fun theRecorderGetsNoneRatherThanWaiting() {
        val ring = PictureRing(null)
        ring.publish(ring.take()!!)
        val shown = ring.newest()!!
        ring.publish(ring.take()!!)
        assertNotNull(ring.take()) // one shown, one waiting, one being drawn
        assertNull(ring.take())
        assertFalse(ring.giveBack(shown))
        assertSame(shown, ring.take())
    }

    @Test
    fun thePictureOnTheScreenOutlivesTheTake() {
        val ring = PictureRing(null)
        ring.publish(ring.take()!!)
        val shown = ring.newest()!!
        ring.publish(ring.take()!!)
        val left = ring.close()
        assertEquals(2, left.size)
        assertFalse(left.contains(shown))
        assertFalse(ring.started)
        assertNull(ring.take())
        assertTrue(ring.giveBack(shown)) // its last holder deletes it
    }

    @Test
    fun picturesAreOnlyWantedFromTheSameShareGroup() {
        val share = ViewfinderShare()
        share.offerToShow(true)
        assertFalse(share.wanted) // no context yet, so nothing can be shared
        share.pictures = PictureRing(Any())
        share.offerToShow(true)
        assertFalse(share.wanted)
        assertFalse(share.showsPictures)
    }

    @Test
    fun anUploadIsShownWithTheRecordersLevels() {
        val frames = RawPreviewFrames()
        var asked = 0
        frames.onFrame = { asked++ }
        var freed = 0
        val upload = RawUploads.Uploaded { freed++ }
        upload.frame = RawPreviewFrame(java.nio.ByteBuffer.allocate(0)).apply {
            width = 40
            height = 30
            white = 959f
            postRawBoost = 200
            timestampNs = 7L
        }
        upload.hold() // the recorder
        assertTrue(frames.offerUploaded(upload))
        assertEquals(1, asked)
        assertEquals(7L, frames.waitingNs)
        upload.letGo()
        assertEquals("the viewfinder still has it", 0, freed)
        val shown = frames.take()!!
        assertEquals(40, shown.width)
        assertEquals(959f, shown.white)
        assertEquals(200, shown.postRawBoost)
        frames.recycle(shown)
        assertEquals(1, freed)
        assertNull(shown.uploaded)
    }

    @Test
    fun aWaitingUploadGoesWithTheTake() {
        val frames = RawPreviewFrames()
        var freed = 0
        val upload = RawUploads.Uploaded { freed++ }
        upload.frame = RawPreviewFrame(java.nio.ByteBuffer.allocate(0)).apply { timestampNs = 7L }
        frames.offerUploaded(upload)
        frames.dropUploaded()
        assertEquals(1, freed)
        assertNull(frames.take())
    }

    @Test
    fun aPausedViewfinderTakesNoUploadAndWantsNoPicture() {
        val frames = RawPreviewFrames()
        val upload = RawUploads.Uploaded { }
        upload.frame = RawPreviewFrame(java.nio.ByteBuffer.allocate(0))
        frames.share.wanted = true
        frames.paused = true
        assertFalse(frames.offerUploaded(upload))
        assertFalse(frames.share.wanted)
    }
}
