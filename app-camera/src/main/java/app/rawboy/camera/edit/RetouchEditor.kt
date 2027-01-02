package app.rawboy.camera.edit

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.camera.i18n.tr
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FaceBox
import app.rawboy.develop.FacePlace
import app.rawboy.develop.FaceRecord
import app.rawboy.develop.FaceRetouch
import app.rawboy.develop.HealMode
import app.rawboy.develop.HealSpot
import app.rawboy.develop.HealSpots
import app.rawboy.retouch.FaceWork
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The Retouch tab: which face is picked, what a finger does to it, and the healed spots. The values are the photo's params
 * (faces, healSpots) and stay with [PhotoEditorModel]; the session makes the retouched picture. Faces are looked for only once
 * the tab, or a local edit around one, needs them. Main thread. Port of iOS `RetouchEditor.swift`.
 */
internal class RetouchEditor(private val model: PhotoEditorModel) {
    private enum class Search { NONE, LOOKING, DONE, FAILED }

    var section by mutableStateOf(RetouchSection.SKIN)
        private set

    /** The part picked last in each section. */
    private val dials = mutableStateMapOf<RetouchSection, RetouchDial>()
    private var search by mutableStateOf(Search.NONE)
    var faces by mutableStateOf<List<FaceRecord>>(emptyList())
        private set

    /** The face whose values are on the ruler; null: all. */
    var face by mutableStateOf<Int?>(null)
        private set

    /** The next tap on the photo marks a face that wasn't found. */
    var adding by mutableStateOf(false)
        private set

    /** The faces' pictures by number. */
    val thumbs = mutableStateMapOf<Int, Bitmap>()
    private var preparing by mutableStateOf(false)

    /** The skin the retouch works on is tinted. */
    var showsArea by mutableStateOf(false)
        private set

    /** Its tint and where that lies, by number of the face. */
    val areas = mutableStateMapOf<Int, Pair<FaceBox, Bitmap>>()

    /** The selected spot. */
    var spot by mutableStateOf<String?>(null)
        private set
    var mode by mutableStateOf(HealMode.HEAL)
        private set

    /** What the next spot gets. */
    private val brush = mutableStateMapOf(RetouchDial.SIZE to sessionSize)

    /** The stroke under the finger, in fractions of the image. */
    var stroke by mutableStateOf<List<Vec>>(emptyList())
        private set

    private var finding: Job? = null
    private var learning: Job? = null
    private var tinting: Job? = null

    val active: Boolean get() = model.tab == EditTab.RETOUCH
    val healing: Boolean get() = active && section == RetouchSection.HEAL
    val dial: RetouchDial get() = dials[section] ?: section.dials[0]
    val canTurn: Boolean get() = model.state != null && (section == RetouchSection.HEAL || faces.isNotEmpty())
    val noFaces: Boolean
        get() = active && section != RetouchSection.HEAL && faces.isEmpty() && !adding && (search == Search.DONE || search == Search.FAILED)

    /** What the finger can do now; null: nothing to say. */
    val note: String?
        get() = when {
            !active || section == RetouchSection.HEAL -> null
            search == Search.LOOKING -> tr("Looking for faces…")
            adding -> tr("Tap the face that was missed")
            preparing -> tr("Getting the face ready…")
            else -> null
        }

    // ---- Faces ----

    /** The tab is open: now the faces are looked for. */
    fun opened() {
        look()
        healIfNobody()
    }

    /** Another tab. */
    fun closed() {
        adding = false
        showsArea = false
        stroke = emptyList()
        learning?.cancel()
        preparing = false
    }

    /** Without a face the tab has Heal alone to offer. A tap on the other parts still opens them: a face may have been missed. */
    private fun healIfNobody() {
        if (active && section != RetouchSection.HEAL && search == Search.DONE && faces.isEmpty()) section = RetouchSection.HEAL
    }

    private fun look() {
        if (!active || section == RetouchSection.HEAL || model.state == null) return
        find()
        prepare()
    }

    private fun find() {
        if (search == Search.LOOKING || search == Search.DONE) return
        val work = model.session.faces() ?: return
        search = Search.LOOKING
        finding = model.scope.launch {
            val found = attempt { work.find() }
            if (found == null) {
                search = Search.FAILED
                return@launch
            }
            took(found)
            search = Search.DONE
            healIfNobody()
            if (faces.size == 1) face = faces[0].id
        }
    }

    private suspend fun <T : Any> attempt(what: suspend () -> T?): T? = try {
        what()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        // The models are native code: they fail with Errors too.
        Log.w(TAG, "looking at the faces failed", e)
        null
    }

    /** The faces' skin is learned while the user looks at the tab, so that the first value shows at once. */
    private fun prepare() {
        if (!active || section == RetouchSection.HEAL || faces.isEmpty()) return
        val work = model.session.faces() ?: return
        val order = faces.sortedWith(compareByDescending<FaceRecord> { it.id == face }.thenByDescending { it.place.box.area }).map { it.id }
        learning?.cancel()
        learning = model.scope.launch {
            // Known faces take no time, and need no words.
            val words = launch {
                delay(WORDS_DELAY_MS)
                preparing = true
            }
            try {
                attempt { work.prepare(order) }
            } finally {
                words.cancel()
                preparing = false
            }
        }
    }

    private fun took(found: List<FaceRecord>) {
        // A new face takes its skin from its neighbours'.
        if (found.size != faces.size) areas.clear()
        faces = found
        findAreas()
        prepare()
        if (found.isEmpty()) return
        model.scope.launch {
            val whole = attempt { model.whole() } ?: return@launch
            for (f in found) thumbs[f.id] = thumb(f.place.box, whole)
            whole.recycle()
        }
    }

    /** For a local edit around it: the faces are looked for without the tab. */
    suspend fun largestFace(): FacePlace? {
        if (faces.isEmpty()) {
            find()
            finding?.join()
        }
        return faces.maxByOrNull { it.place.box.area }?.place
    }

    fun toggleArea() {
        showsArea = !showsArea
        findAreas()
    }

    /** One after the other, as they are made. */
    private fun findAreas() {
        if (!showsArea) return
        val work = model.session.faces() ?: return
        tinting?.cancel()
        tinting = model.scope.launch {
            for (f in faces) if (f.id !in areas) attempt { work.area(f.id) }?.let { a -> areas[f.id] = a.box to withContext(Dispatchers.Default) { tint(a) } }
        }
    }

    // ---- Picking ----

    fun show(s: RetouchSection) {
        if (s == section || model.turning) return
        section = s
        adding = false
        look()
    }

    fun pick(d: RetouchDial) {
        if (!model.turning) dials[section] = d
    }

    fun pickFace(id: Int?) {
        if (model.turning) return
        adding = false
        face = id
        prepare()
    }

    /** The one that is picked already is looked at closely, and with one more tap from afar again. */
    fun tappedFace(id: Int) {
        val f = faces.firstOrNull { it.id == id }
        if (face != id || f == null) return pickFace(id)
        if (model.session.zoomCenter.value == null) model.zoomTo(f.place.box) else model.session.exitZoom()
    }

    fun toggleAdding() {
        if (model.turning) return
        adding = !adding
        if (adding) model.session.exitZoom()
    }

    /** A tap on the photo at [at] (pixels of the view, [unit] of them a dp). */
    fun tapped(at: Vec, unit: Double) {
        val place = model.place() ?: return
        if (section == RetouchSection.HEAL) return tapSpot(at, place, unit)
        val p = place.fraction(at)
        // Where none was found, the words on the photo ask for a tap.
        if (adding || noFaces) {
            if (place.holds(at)) mark(p)
            return
        }
        val hit = faces.filter { frame(it.place).holds(p) }.minByOrNull { it.place.box.area } ?: return
        // Close up, a tap on the face is no wish to leave it.
        if (model.session.zoomCenter.value == null || hit.id != face) tappedFace(hit.id)
    }

    private fun mark(p: Vec) {
        val work = model.session.faces() ?: return
        adding = false
        search = Search.LOOKING
        finding = model.scope.launch {
            val id = attempt { work.add(p.x.toFloat(), p.y.toFloat()) }
            if (id != null) attempt { work.find() }?.let(::took)
            search = Search.DONE
            if (id == null) model.message = tr("No face could be made out there") else face = id
        }
    }

    // ---- Values ----

    private val params: DevelopParams? get() = model.state?.params
    private val retouch: FaceRetouch get() = params?.faces ?: FaceRetouch.NONE
    private val ids: List<Int> get() = faces.map { it.id }

    fun hasOwn(id: Int): Boolean = if (faces.size > 1) id in retouch.own else retouch[id].isActive

    /** Whether a section has anything set, for the dot on its name. */
    fun isEdited(s: RetouchSection): Boolean {
        if (s == RetouchSection.HEAL) return spots.isNotEmpty()
        return (retouch.own.values + retouch.all).any { v -> s.dials.any { d -> d.face?.let { v[it] > 0 } == true } }
    }

    /** null: the faces differ. */
    fun shown(d: RetouchDial): Float? {
        d.face?.let { return retouch.shown(it, face, ids) }
        return selected?.let(d::value) ?: brush[d] ?: d.home
    }

    /** Where the ruler stands; between faces that differ, in their middle. */
    fun value(d: RetouchDial): Float {
        shown(d)?.let { return it }
        val v = d.face
        if (v == null || faces.isEmpty()) return 0f
        return (ids.sumOf { retouch[it][v].toDouble() } / ids.size).roundToInt().toFloat()
    }

    private fun with(d: RetouchDial, v: Float): DevelopParams? {
        val p = params ?: return null
        val value = d.face
        if (value != null) return p.copy(faces = p.faces.set(value, v, face, model.session.faces()?.roster ?: p.faces.roster))
        val lens = model.session.lensFor(p)
        val long = max(lens.width, lens.height).toFloat()
        return p.copy(healSpots = p.healSpots.map { if (it.id == spot) d.set(v, it, lens.width / long, lens.height / long) else it })
    }

    /** A spot's value, for the next one; the size also for the next photo's editor. */
    private fun keep(d: RetouchDial, v: Float) {
        brush[d] = v
        if (d == RetouchDial.SIZE) sessionSize = v
    }

    fun turn(v: Float) {
        val to = dial.snapped(v)
        if (dial.face == null) keep(dial, to)
        with(dial, to)?.let(model::turnParams)
    }

    fun set(d: RetouchDial, v: Float) {
        val to = d.snapped(v)
        if (d.face == null) keep(d, to)
        with(d, to)?.let(model::changeParams)
    }

    fun auto() {
        val p = params ?: return
        if (!canTurn) return
        val roster = model.session.faces()?.roster ?: p.faces.roster
        var to = p.faces
        for ((v, amount) in naturalRetouch(section)) to = to.set(v, amount, face, roster)
        if (to == p.faces) {
            model.message = tr("The retouch is already automatic")
            return
        }
        if (section == RetouchSection.SKIN) dials[RetouchSection.SKIN] = RetouchDial.AMOUNT
        model.changeParams(p.copy(faces = to))
    }

    // ---- Healing ----

    val spots: List<HealSpot> get() = params?.healSpots.orEmpty()
    val selected: HealSpot? get() = spot?.let { id -> spots.firstOrNull { it.id == id } }

    /** Where [s] takes its skin from: a place of the user's, or what the healing found. */
    fun source(s: HealSpot): Vec? =
        s.source?.takeIf { it.size == 2 }?.let { Vec(it[0].toDouble(), it[1].toDouble()) }
            ?: model.session.resolvedHealSources.value[s.id]?.let { Vec(it.first.toDouble(), it.second.toDouble()) }

    fun pickMode(m: HealMode) {
        if (model.turning) return
        mode = m
        val p = params ?: return
        if (selected != null) model.changeParams(p.copy(healSpots = p.healSpots.map { if (it.id == spot) it.copy(mode = m) else it }))
    }

    private fun pickSpot(id: String?) {
        spot = id
        selected?.let { mode = if (it.mode == HealMode.CLONE) HealMode.CLONE else HealMode.HEAL }
    }

    fun delete() {
        val p = params ?: return
        val id = selected?.id ?: return
        if (model.turning) return
        val left = p.healSpots.filter { it.id != id }
        model.changeParams(p.copy(healSpots = left))
        spot = left.lastOrNull()?.id
    }

    val brushRadius: Float get() = HealSpots.sizeRadius(brush[RetouchDial.SIZE] ?: RetouchDial.SIZE.home)

    /** On a spot, or its middle if it is large: that one is picked. Elsewhere a new one, as large as the brush. */
    private fun tapSpot(at: Vec, place: MaskPlace, unit: Double) {
        fun away(s: HealSpot) = (place.screenOf(s.x.toDouble(), s.y.toDouble()) - at).length
        val near = spots.filter { away(it) < min(max(place.radius(it.radius, place.image(at)), 12 * unit), REACH * unit) }.minByOrNull(::away)
        when {
            near != null -> pickSpot(near.id.takeIf { it != spot })
            place.holds(at) -> {
                stroke = listOf(place.fraction(at))
                endStroke()
            }
        }
    }

    fun paint(points: List<Vec>) {
        stroke = points
    }

    /** The finger is up: the stroke, or a tap's one point, becomes a spot. */
    fun endStroke() {
        val points = stroke
        stroke = emptyList()
        val p = params ?: return
        val first = points.firstOrNull() ?: return
        if (p.healSpots.size >= HealSpots.MAX_SPOTS) {
            model.message = tr("A photo can have %s spots", HealSpots.MAX_SPOTS)
            return
        }
        val new = HealSpot(
            x = first.x.toFloat(), y = first.y.toFloat(), radius = brushRadius,
            feather = brush[RetouchDial.FEATHER] ?: RetouchDial.FEATHER.home, opacity = brush[RetouchDial.OPACITY] ?: RetouchDial.OPACITY.home,
            mode = mode, path = points.drop(1).take(HealSpots.MAX_POINTS - 1).flatMap { listOf(it.x.toFloat(), it.y.toFloat()) },
        )
        model.changeParams(p.copy(healSpots = p.healSpots + new))
        spot = new.id
    }

    /** Whether a finger at [at] is on the selected spot's source: how far beside its middle, else null. */
    fun sourceAt(at: Vec, unit: Double): Vec? {
        val place = model.place() ?: return null
        val from = source(selected ?: return null) ?: return null
        return (place.screenOf(from.x, from.y) - at).takeIf { it.length < REACH * unit }
    }

    /** The selected spot's source under the finger; a step of the turn that is going on. */
    fun turnSource(at: Vec) {
        val p = params ?: return
        val to = model.place()?.fraction(at) ?: return
        model.turnParams(p.copy(healSpots = p.healSpots.map { if (it.id == spot) it.copy(source = listOf(to.x.toFloat(), to.y.toFloat())) else it }))
    }

    companion object {
        private const val TAG = "RawBoyCamera"
        /** The brush size last chosen, for as long as the app runs. */
        private var sessionSize = RetouchDial.SIZE.home
        private const val WORDS_DELAY_MS = 300L
        private const val THUMB = 96

        /** How near a finger has to come, dp. */
        private const val REACH = 26.0
        private const val TINT = 0xFF4060

        /** The detector's box ends at the brows; the frame goes around the face. */
        fun frame(p: FacePlace): FaceBox {
            val b = p.box
            val dx = b.width * 0.08
            val dy = b.height * 0.08
            return FaceBox(b.x - dx + dx * p.upX, b.y - dy + dy * p.upY, b.width + 2 * dx, b.height + 2 * dy)
        }

        private fun FaceBox.holds(p: Vec) = p.x in x..x + width && p.y in y..y + height

        private fun thumb(box: FaceBox, whole: Bitmap): Bitmap {
            val w = whole.width.toDouble()
            val h = whole.height.toDouble()
            val side = max(box.width * w, box.height * h) * 1.35
            val left = box.midX * w - side / 2
            val top = box.midY * h - side * 0.55
            val part = Rect(
                left.toInt().coerceIn(0, whole.width - 1), top.toInt().coerceIn(0, whole.height - 1),
                (left + side).toInt().coerceIn(1, whole.width), (top + side).toInt().coerceIn(1, whole.height),
            )
            val out = Bitmap.createBitmap(THUMB, THUMB, Bitmap.Config.ARGB_8888)
            Canvas(out).drawBitmap(whole, part, Rect(0, 0, THUMB, THUMB), Paint(Paint.FILTER_BITMAP_FLAG))
            return out
        }

        private fun tint(a: FaceWork.Area): Bitmap {
            val argb = IntArray(a.alpha.size) { i -> ((a.alpha[i].toInt() and 0xff) / 2 shl 24) or TINT }
            return Bitmap.createBitmap(argb, a.width, a.height, Bitmap.Config.ARGB_8888)
        }
    }
}
