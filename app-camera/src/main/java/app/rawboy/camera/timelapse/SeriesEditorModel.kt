package app.rawboy.camera.timelapse

import android.content.Context
import android.graphics.Bitmap
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.LookApplier
import app.rawboy.auto.looks.Looks
import app.rawboy.camera.edit.EditDial
import app.rawboy.camera.edit.LookBase
import app.rawboy.camera.edit.LookCard
import app.rawboy.camera.edit.LookPick
import app.rawboy.develop.DevelopParams
import app.rawboy.lens.FrameAspect
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The tabs of a series' editor. */
internal enum class SeriesTab(val title: String) { LOOK("Look"), ADJUST("Adjust"), CLIP("Clip"), CROP("Crop") }

/** What the editor needs to know of how a series was shot, also when the camera ended before it noted it. Pure. */
internal object SeriesLooks {
    /**
     * [shot] with the look [to] in place of the [own] one it was shot with (null [to]: as shot). A series without a noted look is
     * developed by the auto develop alone ([SeriesSource.shot]), which is what Natural is.
     */
    fun base(shot: DevelopParams, defaults: DevelopParams, own: LookPick?, to: LookPick?): DevelopParams {
        if (to == null) return shot
        fun developed(l: LookPick) =
            LookApplier.apply(defaults, l.look, l.strength, Adjustments.NONE, hasFace = false).copy(monoFx = l.kind == LookPick.Kind.MONO)
        return LookBase.with(shot, developed(own ?: LookPick(LookPick.Kind.LUT, Looks.NATURAL.id)), developed(to), hasSkin = false)
    }

    /** The photo's size as the manifest has it, else that of the [opened] frame. */
    fun frameSize(manifest: TimelapseManifest, opened: Pair<Int, Int>): Pair<Int, Int> =
        if (manifest.width > 0 && manifest.height > 0) manifest.width to manifest.height else opened
}

/**
 * The editor of a series: one develop for all its frames, the piece of it that is kept and how fast it plays. Everything is saved in
 * the package's manifest as it is changed; the frames are never written to. What it shows is developed from light copies of some of
 * the frames; the video is made from the originals ([SeriesExports]). Main thread. Port of iOS `SeriesEditorModel.swift`.
 */
internal class SeriesEditorModel(context: Context, given: TimelapseManifest) {
    /** What Undo goes through. */
    private data class Step(val state: SeriesState, val series: TimelapseManifest.Series)

    private val app = context.applicationContext
    private val store = IntervalRecorder.storeOf(app)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    var manifest by mutableStateOf(given)
        private set
    var picture by mutableStateOf<Bitmap?>(null)
        private set

    /** The develop of every frame and the look picked for it; null until the first frame is decoded. */
    var state by mutableStateOf<SeriesState?>(null)
        private set
    var strip by mutableStateOf<List<Bitmap>>(emptyList())
        private set

    /** Not one frame could be opened. */
    var missing by mutableStateOf(false)
        private set
    var playing by mutableStateOf(false)
        private set

    /** The frame shown, of all of them. */
    var index by mutableIntStateOf(0)
        private set
    var tab by mutableStateOf(SeriesTab.ADJUST)
    var dial by mutableStateOf(EditDial.EXPOSURE)
        private set
    var dragging by mutableStateOf(false)
        private set

    /** The original develop is held up for comparison. */
    var comparing by mutableStateOf(false)
        private set
    private var done by mutableStateOf<List<Step>>(emptyList())
    private var undone by mutableStateOf<List<Step>>(emptyList())
    private var frames by mutableIntStateOf(0)

    private var source: SeriesSource? = null
    private var defaults = DevelopParams()

    /** Size of the first frame that opened. */
    private var opened = 0 to 0
    private var shot by mutableStateOf<DevelopParams?>(null)
    private var atDrag: Step? = null
    private var drawing: Job? = null
    private var again = false
    private var player: Job? = null
    private var saving: Job? = null
    private var scrubbing = false

    init {
        scope.launch { open() }
    }

    val series: TimelapseManifest.Series get() = manifest.series ?: TimelapseManifest.Series(1, 0, IntervalFormat.RAW)
    val count: Int get() = if (frames > 0) frames else manifest.frameCount
    val picked: List<Int> get() = series.picked(count)
    val clipSeconds: Double get() = series.clipSeconds(count)

    /** Where in the clip the frame shown is, seconds. */
    val clock: Double get() = max(0, index - (picked.firstOrNull() ?: 0)) / max(1, series.every) / max(1, series.fps).toDouble()
    val canUndo: Boolean get() = done.isNotEmpty() && !dragging
    val canRedo: Boolean get() = undone.isNotEmpty() && !dragging
    val edited: Boolean get() = state != null && state?.params != shot

    // ---- Opening ----

    private suspend fun open() {
        try {
            withContext(Dispatchers.IO) { store.load(manifest.id) }?.let { manifest = it }
            waitForShot()
            val s = withContext(Dispatchers.IO) { SeriesSource.of(app, store, manifest) }
            if (s == null) {
                missing = true
                return
            }
            source = s
            frames = s.count
            val first = s.firstCopy()
            defaults = first.defaults
            opened = first.lens.width to first.lens.height
            val shotState = SeriesState.decode(s.shot(), defaults)
            shot = shotState.params
            state = series.edited?.let { text -> runCatching { SeriesState.decode(text, defaults) }.getOrNull() } ?: SeriesState(shotState.params)
            index = picked.firstOrNull() ?: 0
            draw()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            Log.w("RawBoySeries", "editor", e)
            missing = true
            return
        }
        makeStrip()
    }

    /** A series just shot gets its develop as soon as its first frame is through the camera's queue: a second or two. */
    private suspend fun waitForShot() {
        repeat(20) {
            if (series.shot != null || System.currentTimeMillis() - manifest.created > 60_000) return
            delay(250)
            withContext(Dispatchers.IO) { store.load(manifest.id) }?.let { manifest = it }
        }
    }

    fun close() {
        player?.cancel()
        drawing?.cancel()
        saving?.cancel()
        val s = source
        val m = manifest
        val now = state
        val edits = m.series
        scope.launch {
            withContext(NonCancellable) {
                if (now != null && edits != null) {
                    withContext(Dispatchers.IO) { write(m.id, edits) }
                    // The tile shows the series as it is now.
                    runCatching { s?.writeCover(edits.edited ?: s.shot()) }.onFailure { Log.w("RawBoySeries", "cover", it) }
                }
                s?.close()
            }
            scope.cancel()
        }
    }

    /** The frames of the strip, which are also the first ones that can be scrubbed through. */
    private suspend fun makeStrip() {
        val s = source ?: return
        val now = text ?: return
        val n = min(STRIP, count)
        val out = ArrayList<Bitmap>()
        for (i in 0 until n) {
            val at = if (n <= 1) 0 else i * (count - 1) / (n - 1)
            out += frame { s.thumb(at, now) } ?: continue
            strip = out.toList()
        }
    }

    private suspend fun frame(make: suspend () -> Bitmap): Bitmap? = try {
        make()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        Log.w("RawBoySeries", "frame", e)
        null
    }

    // ---- The picture ----

    /** What is drawn now, as text. */
    private val text: String? get() = if (comparing) shot?.let { SeriesState(it).encode() } else state?.encode()

    /** Draws the frame shown; while one is being drawn only the last wish is kept. */
    private fun draw() {
        again = true
        if (drawing?.isActive == true) return
        drawing = scope.launch {
            while (again) {
                again = false
                val s = source ?: break
                val now = text ?: break
                val at = index
                val light = playing || scrubbing
                frame { if (light) s.thumb(at, now) else s.image(at, now) }?.let { picture = it }
            }
        }
    }

    fun compare(on: Boolean) {
        if (comparing == on) return
        comparing = on
        draw()
    }

    /** Shows the frame at [fraction] of the series; [resting] when the finger is up. */
    fun scrub(fraction: Double, resting: Boolean = false) {
        stop()
        scrubbing = !resting
        index = nearest((fraction * count).toInt().coerceIn(0, max(0, count - 1)), light = !resting)
        draw()
    }

    /** While it moves, only frames with a light copy are shown: decoding each one takes most of a second. */
    private fun nearest(i: Int, light: Boolean): Int {
        val have = source?.lightFrames.orEmpty()
        return if (!light) i else have.minByOrNull { abs(it - i) } ?: i
    }

    fun togglePlay() = if (playing) stop() else play()

    private fun play() {
        val s = source ?: return
        if (state == null || picked.size < 2) return
        playing = true
        val clip = picked
        // As many pictures as the clip has seconds for, up to what fits in memory; the clip's own speed is kept.
        val n = minOf(SeriesSource.LIGHT_KEPT, clip.size, max(2, (clipSeconds * PLAY_RATE).toInt()))
        val shown = List(n) { clip[it * (clip.size - 1) / (n - 1)] }
        val step = (max(1 / PLAY_RATE, clipSeconds / n).coerceAtMost(0.5) * 1000).toLong()
        player = scope.launch {
            while (isActive) {
                for (at in shown) {
                    val start = System.nanoTime()
                    val now = text ?: return@launch
                    val made = frame { s.thumb(at, now) }
                    index = at
                    if (made != null) picture = made
                    delay(max(1, step - (System.nanoTime() - start) / 1_000_000))
                }
            }
        }
    }

    fun stop() {
        if (!playing) return
        player?.cancel()
        playing = false
        draw()
    }

    // ---- Changes ----

    private val now: Step? get() = state?.let { Step(it, series) }

    private fun remember(s: Step) {
        done = (done + s).takeLast(100)
        undone = emptyList()
    }

    private fun put(s: Step) {
        state = s.state
        manifest = manifest.copy(series = s.series)
        draw()
        save()
    }

    fun undo() {
        val at = now ?: return
        val last = done.lastOrNull() ?: return
        done = done.dropLast(1)
        undone = undone + at
        put(last)
    }

    fun redo() {
        val at = now ?: return
        val next = undone.lastOrNull() ?: return
        undone = undone.dropLast(1)
        done = done + at
        put(next)
    }

    /** One step for Undo. */
    private fun apply(to: SeriesState) {
        val at = now ?: return
        if (to == at.state) return
        remember(at)
        put(Step(to, at.series))
    }

    fun applySeries(change: (TimelapseManifest.Series) -> TimelapseManifest.Series) {
        val at = now ?: return
        val to = change(at.series)
        if (to == at.series) return
        remember(at)
        put(Step(at.state, to))
    }

    fun resetAll() {
        shot?.let { apply(SeriesState(it)) }
    }

    // ---- Adjust ----

    val dials: List<EditDial> get() {
        val base = shot ?: return emptyList()
        return EditDial.main(series.format.isRaw, base) + listOf(EditDial.WHITES, EditDial.BLACKS, EditDial.TINT, EditDial.LOCAL_CONTRAST) + EditDial.DETAIL +
            listOf(EditDial.grain(state?.params ?: base), EditDial.BLOOM)
    }

    /** Where the dials stand at 0: as shot, or as the film picked since develops it. */
    private val home: DevelopParams? get() = base(state?.look)

    fun value(d: EditDial): Float = home?.let { h -> state?.let { d.value(it.params, h) } } ?: 0f
    fun homeValue(d: EditDial): Float = home?.let(d::home) ?: 0f
    fun range(d: EditDial): ClosedFloatingPointRange<Float> = home?.let(d::range) ?: d.limits
    fun isHome(d: EditDial): Boolean = home?.let { h -> state?.let { d.isHome(it.params, h) } } ?: true
    val adjusted: Boolean get() = dials.any { !isHome(it) }

    fun pickDial(d: EditDial) {
        if (!dragging) dial = d
    }

    fun beginDrag() {
        if (dragging) return
        atDrag = now ?: return
        stop()
        dragging = true
    }

    fun turn(v: Float, stepped: Boolean) {
        val h = home ?: return
        val s = state ?: return
        // A step of a screen reader comes without a drag.
        if (!dragging) return apply(s.copy(params = dial.set(v, s.params, h)))
        state = s.copy(params = dial.set(v, s.params, h, stepped))
        draw()
    }

    fun endDrag() {
        if (!dragging) return
        dragging = false
        atDrag?.let { if (it.state != state) remember(it) }
        atDrag = null
        save()
    }

    fun reset(d: EditDial) {
        val h = home ?: return
        state?.let { apply(it.copy(params = d.set(d.home(h), it.params, h))) }
    }

    // ---- Look ----

    private val shotLook: LookPick? get() = LookPick.parse(series.look)
    val look: LookPick? get() = LookPick.parse(state?.look) ?: shotLook

    fun isPicked(c: LookCard): Boolean {
        val on = look ?: return c.pick == null
        return if (on.same(shotLook)) c.pick == null else on.same(c.pick)
    }

    /** The series as shot, with another film: the difference between the two looks laid over it, as the photo editor does. */
    private fun base(pick: String?): DevelopParams? = shot?.let { SeriesLooks.base(it, defaults, shotLook, LookPick.parse(pick)) }

    fun pick(c: LookCard) {
        val s = state ?: return
        if (isPicked(c)) return
        val old = base(s.look) ?: return
        val new = base(c.pick?.text) ?: return
        apply(SeriesState(LookBase.carry(s.params, old, new), c.pick?.text))
    }

    // ---- Crop ----

    /** The shape picked here; null while the crop is what it was when the editor opened. */
    var shape by mutableStateOf<FrameAspect?>(null)
        private set
    val cropped: Boolean get() = state != null && state?.params?.crop != shot?.crop

    fun pickShape(a: FrameAspect) {
        val s = state ?: return
        val from = shot?.crop ?: return
        // A series the camera didn't get to describe (a crash) has no size in its manifest: the opened frame has it.
        val (width, height) = SeriesLooks.frameSize(manifest, opened)
        if (a != FrameAspect.FULL && width <= 0) return
        shape = a
        if (a == FrameAspect.FULL) return apply(s.copy(params = s.params.cropped(from)))
        // Inside what was in the frame when it was shot, digital zoom included.
        val w = from[2] - from[0]
        val h = from[3] - from[1]
        val c = FrameAspect.cropEdges(a, (width * w).toInt(), (height * h).toInt())
        apply(s.copy(params = s.params.cropped(listOf(from[0] + c.left * w, from[1] + c.top * h, from[0] + c.right * w, from[1] + c.bottom * h))))
    }

    /** Moves the cut over the picture with the finger: [dx], [dy] as fractions of what is shown. */
    fun moveCrop(dx: Float, dy: Float) {
        beginDrag()
        val s = state ?: return
        val c = s.params.crop
        val w = c[2] - c[0]
        val h = c[3] - c[1]
        val left = (c[0] - dx * w).coerceIn(0f, max(0f, 1 - w))
        val top = (c[1] - dy * h).coerceIn(0f, max(0f, 1 - h))
        state = s.copy(params = s.params.cropped(listOf(left, top, left + w, top + h)))
        draw()
    }

    // ---- Trim ----

    private var trimAtDrag: Step? = null

    fun beginTrim() {
        stop()
        trimAtDrag = now
    }

    /** At least two frames stay. */
    private val gap: Double get() = min(1.0, 2.0 / max(2, count))

    fun setTrimStart(v: Double) {
        val s = series
        manifest = manifest.copy(series = s.copy(trimStart = v.coerceIn(0.0, max(0.0, s.trimEnd - gap))))
        scrub(series.trimStart)
    }

    fun setTrimEnd(v: Double) {
        val s = series
        manifest = manifest.copy(series = s.copy(trimEnd = v.coerceIn(min(1.0, s.trimStart + gap), 1.0)))
        scrub(max(0.0, series.trimEnd - 1.0 / max(1, count)))
    }

    fun endTrim() {
        trimAtDrag?.let { if (it.series != series) remember(it) }
        trimAtDrag = null
        scrub((index + 0.5) / max(1, count), resting = true)
        save()
    }

    // ---- Keeping ----

    /** What the export develops with. */
    val exportState: String? get() = state?.encode()

    private fun save() {
        val s = state ?: return
        manifest = manifest.copy(series = series.copy(edited = if (s.params == shot) null else s.encode()))
        saving?.cancel()
        saving = scope.launch {
            delay(600)
            val m = manifest
            withContext(Dispatchers.IO) { m.series?.let { write(m.id, it) } }
        }
    }

    /** An export may have marked the package meanwhile: only what the editor changes is written. */
    private fun write(id: String, edits: TimelapseManifest.Series) {
        runCatching { store.update(id) { m -> m.copy(series = m.series?.takingEdits(edits)) } }.onFailure { Log.w("RawBoySeries", "save", it) }
    }

    private companion object {
        const val STRIP = 10

        /** Pictures a second while the preview plays. */
        const val PLAY_RATE = 12.0

        /** Left, top, right, bottom. */
        val DevelopParams.crop: List<Float> get() = listOf(cropLeft, cropTop, cropRight, cropBottom)
        fun DevelopParams.cropped(c: List<Float>) = copy(cropLeft = c[0], cropTop = c[1], cropRight = c[2], cropBottom = c[3])
    }
}
