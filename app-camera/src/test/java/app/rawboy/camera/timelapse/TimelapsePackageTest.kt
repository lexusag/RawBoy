package app.rawboy.camera.timelapse

import app.rawboy.camera.timelapse.TimelapseManifest.Series
import app.rawboy.camera.timelapse.TimelapseManifest.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import kotlin.concurrent.thread

/** A timelapse's package on disk (iOS `TimelapsePackageTests`). */
class TimelapsePackageTest {
    @get:Rule
    val temp = TemporaryFolder()
    private lateinit var store: TimelapseStore

    @Before
    fun setUp() {
        store = TimelapseStore(File(temp.root, "timelapses"))
    }

    private val raw = Series(interval = 5, planned = 3600, format = IntervalFormat.RAW)

    private fun series(frames: Int, now: Long = 1_000_000_000): TimelapseManifest {
        val m = store.create(raw, now)
        for (n in 0 until frames) {
            File(store.framesDir(m.id), IntervalFrame.fileName(n)).writeBytes(ByteArray(10))
            store.log(IntervalFrame(n, n * 5.0, 0.01), m.id)
        }
        return m
    }

    @Test
    fun manifestsRoundTripAndListNewestFirst() {
        val a = store.create(raw, 1_000_000_000)
        val b = store.create(raw, 2_000_000_000)
        assertTrue("one that never finished is not listed", store.list().isEmpty())
        val full = a.copy(
            state = State.READY, frameCount = 12, width = 4, height = 3, bytes = 9,
            series = raw.copy(
                smooth = true, ended = IntervalEnd.HEAT, shot = """{"a":1}""", look = "film:a@100", context = "{}", edited = """{"a":2}""", fps = 24, every = 2,
                trimStart = 0.1, trimEnd = 0.9, made = mapOf("fast" to "x"),
            ),
        )
        store.save(full)
        store.save(b.copy(state = State.READY))
        assertEquals(listOf(b.id, a.id), store.list().map { it.id })
        assertEquals(full, store.load(a.id))
    }

    @Test
    fun aNewerOrBrokenManifestIsLeftAlone() {
        val m = series(1)
        val file = File(store.folder(m.id), "manifest.json")
        file.writeText(file.readText().replace("\"version\": 1", "\"version\": 2"))
        assertNull(store.load(m.id))
        store.removeUnfinished(null)
        assertEquals(1, store.frames(m.id).size)
    }

    @Test
    fun twoSeriesInOneSecondGetOwnFolders() {
        assertNotEquals(store.create(raw, 5_000).id, store.create(raw, 5_000).id)
    }

    /** The app died in a series: its frames are listed, as an interrupted one, never swept away. */
    @Test
    fun aCrashKeepsTheFrames() {
        val m = series(3)
        val empty = store.create(raw, 5_000)
        store.removeUnfinished(null)
        val kept = store.list().single()
        assertEquals(m.id, kept.id)
        assertEquals(IntervalEnd.INTERRUPTED, kept.series?.ended)
        assertEquals(3, kept.frameCount)
        assertTrue("the frames' folder is counted", kept.bytes > 30)
        assertEquals(listOf("00000.dng", "00001.dng", "00002.dng"), store.frames(m.id).map { it.name })
        assertFalse(store.folder(empty.id).exists())
    }

    @Test
    fun theRunningSeriesIsNotTouched() {
        val m = series(3)
        store.removeUnfinished(m.id)
        assertEquals(State.RECORDING, store.load(m.id)?.state)
    }

    @Test
    fun theLogSkipsALineCutShort() {
        val m = series(2)
        File(store.folder(m.id), "frames.jsonl").appendText("""{"n":2,"t":1""")
        assertEquals(setOf(0, 1), store.frameLog(m.id).keys)
    }

    @Test
    fun pickedFrames() {
        assertEquals(listOf(0, 1, 2, 3, 4), raw.picked(5))
        assertEquals(listOf(0, 2, 4), raw.copy(every = 2).picked(5))
        assertEquals(listOf(4, 6), raw.copy(every = 2, trimStart = 0.5).picked(8))
        assertEquals(listOf(7), raw.copy(trimStart = 1.0).picked(8))
        assertEquals(emptyList<Int>(), raw.picked(0))
        assertEquals(120.0, raw.clipSeconds(3600), 0.0)
    }

    @Test
    fun keepOnlyTheVideo() {
        val m = series(3).copy(state = State.READY).also(store::save)
        assertThrows(IOException::class.java) { store.keepOnlyVideo(m.id, 1.0, 3, 4, 3) }
        assertEquals("no video, nothing deleted", 3, store.frames(m.id).size)
        store.clipFile(m.id).writeBytes(ByteArray(4))
        val kept = store.keepOnlyVideo(m.id, 1.0, 3, 4, 3)
        assertEquals(TimelapseManifest.Kind.VIDEO, kept.kind)
        assertEquals(4, kept.bytes)
        assertEquals(4, store.videoFile(m.id).length())
        assertFalse(store.framesDir(m.id).exists())
        assertEquals(kept, store.load(m.id))
    }

    @Test
    fun theVideoKeptIsTheFinalOneUnlessTheFastOneIsNewer() {
        val m = series(1)
        val final = store.madeFile(m.id, SeriesExportKind.FINAL)
        val fast = store.madeFile(m.id, SeriesExportKind.FAST)
        fun write(f: File, ageSeconds: Long) {
            f.writeBytes(ByteArray(1))
            f.setLastModified(System.currentTimeMillis() - ageSeconds * 1000)
        }
        assertEquals(final, store.clipFile(m.id))
        write(fast, 10)
        assertEquals("only that one was made", fast, store.clipFile(m.id))
        write(final, 60)
        store.save(m.copy(series = raw.copy(made = mapOf("fast" to "a", "final" to "a"))))
        assertEquals("the same edits: the better one", final, store.clipFile(m.id))
        store.save(m.copy(series = raw.copy(made = mapOf("fast" to "b", "final" to "a"))))
        assertEquals("edited since the 4K one", fast, store.clipFile(m.id))
    }

    /** The editor may have been opened before the camera wrote how the series was shot: closing it must not wipe that. */
    @Test
    fun editsLeaveHowItWasShot() {
        val shot = raw.copy(shot = "shot", look = "film:a@100", context = "context", ended = IntervalEnd.DONE)
        val editor = raw.copy(edited = "edited", fps = 24, every = 2, trimStart = 0.1, trimEnd = 0.9)
        assertEquals(shot.copy(edited = "edited", fps = 24, every = 2, trimStart = 0.1, trimEnd = 0.9), shot.takingEdits(editor))
    }

    /** The editor, an export and the camera each have a store of their own over the same folder. */
    @Test
    fun storesOfOneFolderDoNotLoseEachOthersChanges() {
        val id = series(1).id
        store.update(id) { it.copy(state = State.READY) }
        val rounds = 60
        val failed = ConcurrentLinkedQueue<Throwable>()
        val start = CountDownLatch(1)
        val writers = (0 until 4).map { w ->
            thread {
                val own = TimelapseStore(File(temp.root, "timelapses"))
                start.await()
                try {
                    repeat(rounds) { n ->
                        own.update(id) { m -> m.copy(series = m.series?.let { it.copy(made = it.made + ("$w-$n" to "x")) }) }
                        assertEquals("never unreadable", listOf(id), own.list().map { it.id })
                    }
                } catch (t: Throwable) {
                    failed += t
                }
            }
        }
        start.countDown()
        writers.forEach { it.join() }
        assertEquals(emptyList<Throwable>(), failed.toList())
        assertEquals(4 * rounds, store.load(id)!!.series!!.made.size)
    }
}
