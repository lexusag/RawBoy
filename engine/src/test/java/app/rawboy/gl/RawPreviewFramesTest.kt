package app.rawboy.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class RawPreviewFramesTest {
    private val identity = doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
    private val black = floatArrayOf(64f, 64f, 64f, 64f)
    private val neutral = floatArrayOf(1f, 1f, 1f)

    private fun offerFrame(frames: RawPreviewFrames, timestampNs: Long, sample: Int = 0, boost: Int = 100, show: Boolean = false): Boolean {
        val plane = ByteBuffer.allocateDirect(4 * 4 * 2).order(ByteOrder.nativeOrder())
        plane.putShort(0, sample.toShort())
        return frames.offer(
            plane = plane,
            width = 4,
            height = 4,
            rowStride = 8,
            cfa = 0,
            black = black,
            white = 1023f,
            neutral = neutral,
            colorRowMajor = identity,
            extraBlack = 0f,
            shading = null,
            shadingCols = 0,
            shadingRows = 0,
            timestampNs = timestampNs,
            postRawBoost = boost,
            show = show,
        )
    }

    /** The upload thread may take a frame and finish with it before the camera thread runs on: marked later, it was missed. */
    @Test
    fun aFrameToShowIsMarkedOnceItIsQueued() {
        val recorder = RawPreviewFrames(poolSize = 1, fifo = true)
        val seen = mutableListOf<Boolean>()
        recorder.onFrame = {
            val frame = recorder.take()!!
            seen += frame.show
            recorder.recycle(frame)
        }
        assertTrue(offerFrame(recorder, 100L, show = true))
        assertTrue(recorder.showsLast)
        assertTrue(offerFrame(recorder, 200L))
        assertFalse(recorder.showsLast)
        assertEquals(listOf(true, false), seen)
    }

    @Test
    fun pausedDropsIncomingFramesAndRecyclesQueuedFrame() {
        val frames = RawPreviewFrames(poolSize = 2)
        var notifications = 0
        frames.onFrame = { notifications++ }

        offerFrame(frames, 100L)
        assertEquals(1L, frames.copied)
        assertEquals(1, notifications)

        // Pausing recycles the waiting frame and skips subsequent offers.
        frames.paused = true
        assertNull(frames.take())

        offerFrame(frames, 200L)
        offerFrame(frames, 300L)
        assertEquals(1L, frames.copied)
        assertEquals(0L, frames.dropped)
        assertEquals(1, notifications)
        assertNull(frames.take())

        // Resuming accepts new frames again using the recycled pool.
        frames.paused = false
        offerFrame(frames, 400L)
        assertEquals(2L, frames.copied)
        assertEquals(2, notifications)
        val taken = frames.take()
        assertNotNull(taken)
        assertEquals(400L, taken!!.timestampNs)
        frames.recycle(taken)
    }

    @Test
    fun framesThatWontBeDrawnAreNotCopied() {
        val frames = RawPreviewFrames(poolSize = 2)
        var notifications = 0
        frames.onFrame = { notifications++ }
        var asked = 0
        frames.admit = { asked++ % 2 == 0 } // every other frame, as a capped viewfinder

        for (i in 1L..4L) offerFrame(frames, i * 100L)
        assertEquals(4, asked)
        assertEquals(2L, frames.copied)
        assertEquals(0L, frames.dropped)
        assertEquals(2, notifications)
        assertEquals(300L, frames.take()!!.timestampNs)
    }

    @Test
    fun viewfinderShowsTheRecordersCopy() {
        val recorder = RawPreviewFrames(poolSize = 3, fifo = true)
        val viewfinder = RawPreviewFrames(poolSize = 2)
        assertTrue(offerFrame(recorder, 100L, sample = 700, boost = 250))
        viewfinder.offerLent(recorder)
        assertEquals(0L, viewfinder.copied)

        val shown = viewfinder.take()!!
        assertTrue(shown.shared)
        assertEquals(100L, shown.timestampNs)
        assertEquals(4, shown.width)
        assertEquals(8, shown.rowStride)
        assertEquals(64f, shown.black[3], 0f)
        assertEquals(1023f, shown.white, 0f)
        assertEquals(250, shown.postRawBoost)
        val lent = recorder.pin(shown)!!
        assertEquals(700, lent.data.getShort(0).toInt())
        recorder.unpin(lent)
        // The recorder still gets its frame, in order.
        assertSame(lent, recorder.take())

        viewfinder.recycle(shown)
        assertNull(shown.lent)
        assertNull(shown.lender)
    }

    @Test
    fun aFrameFilledAgainIsNotShown() {
        val recorder = RawPreviewFrames(poolSize = 1, fifo = true)
        val viewfinder = RawPreviewFrames(poolSize = 2)
        offerFrame(recorder, 100L)
        viewfinder.offerLent(recorder)
        recorder.recycle(recorder.take()!!)
        assertTrue(offerFrame(recorder, 200L))
        assertNull(recorder.pin(viewfinder.take()!!))
    }

    @Test
    fun theRecorderFillsAnotherBufferWhileOneIsUploaded() {
        val recorder = RawPreviewFrames(poolSize = 2, fifo = true)
        val viewfinder = RawPreviewFrames(poolSize = 2)
        offerFrame(recorder, 100L, sample = 1)
        viewfinder.offerLent(recorder)
        val lent = recorder.pin(viewfinder.take()!!)!!
        recorder.recycle(recorder.take()!!)

        for (i in 2..5) {
            assertTrue(offerFrame(recorder, i * 100L, sample = i))
            val next = recorder.take()!!
            assertNotSame(lent, next)
            recorder.recycle(next)
        }
        assertEquals(1, lent.data.getShort(0).toInt())
        recorder.unpin(lent)
        assertEquals(0L, recorder.dropped)
    }

    @Test
    fun theRecorderWaitsForAnUploadRatherThanLosingAFrame() {
        val recorder = RawPreviewFrames(poolSize = 1, fifo = true)
        val viewfinder = RawPreviewFrames(poolSize = 2)
        offerFrame(recorder, 100L)
        viewfinder.offerLent(recorder)
        val lent = recorder.pin(viewfinder.take()!!)!!
        recorder.recycle(recorder.take()!!)

        // Never given back: the frame is dropped after a short wait, the camera thread isn't held for good.
        assertFalse(offerFrame(recorder, 200L))
        assertEquals(1L, recorder.dropped)

        recorder.unpin(lent)
        assertTrue(offerFrame(recorder, 300L))
    }
}
