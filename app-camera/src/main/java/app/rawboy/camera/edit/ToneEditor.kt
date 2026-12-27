package app.rawboy.camera.edit

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.camera.i18n.tr
import app.rawboy.develop.CurvePoint
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Finish
import app.rawboy.develop.LevelsSetting
import app.rawboy.develop.Tone
import app.rawboy.develop.ToneChannel
import app.rawboy.develop.ToneCurves
import app.rawboy.develop.ToneHistogram
import app.rawboy.develop.TonePicture
import kotlin.math.abs
import kotlin.math.hypot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/**
 * Levels and Curve of the editor, of the whole photo or a part of it, and the curve of the effects' Tone: which channel and value
 * are picked, what fingers on the graph do, and the histogram under it. The values themselves are the photo's params, which stay
 * with [PhotoEditorModel]. Main thread. Port of iOS `ToneEditor.swift`.
 */
internal class ToneEditor(private val model: PhotoEditorModel) {
    /** What is picked of the curves. */
    private data class CurvePick(
        val rgb: ToneChannel = ToneChannel.RGB,
        val labChannel: ToneChannel = ToneChannel.LUMA,
        /** The graph shows the curves of Lab instead of those of RGB. Both sets work, whichever is shown. */
        val lab: Boolean = false,
        /** Of a and b: grey may be moved. A curve that has moved it is open as well. */
        val open: Set<ToneChannel> = emptySet(),
    )

    private var picked by mutableStateOf(LightSection.BASIC)
    private var levelsChannel by mutableStateOf(ToneChannel.RGB)

    /** Of the photo and of Tone each. */
    private var lightCurve by mutableStateOf(CurvePick())
    private var finishCurve by mutableStateOf(CurvePick())

    /** Lab's a or b as a whole, not enlarged around grey. */
    var wholeRange by mutableStateOf(false)
        private set
    private var levelsDial by mutableStateOf(ToneDial.BLACK)
    private var curveDial by mutableStateOf(ToneDial.OUTPUT)

    /** null: the one a curve starts with, its dark end, or grey in the middle of the graph of a and b. */
    private var pickedPoint by mutableStateOf<Int?>(null)
    var histogram by mutableStateOf<ToneHistogram?>(null)
        private set

    /** The dropper is on: the next tap on the photo puts its tone on the curve. */
    var picking by mutableStateOf(false)

    /** A finger is on the graph: its grid and histogram fade. */
    var touching by mutableStateOf(false)
        private set
    private var picture: TonePicture? = null

    /** The effects' Tone is open: its curve is the one worked on. */
    val inFinish: Boolean get() = model.tab == EditTab.LOOK && model.effects.page == LookPage.TONE

    /** Tone has no levels. */
    val section: LightSection get() = if (inFinish && picked == LightSection.LEVELS) LightSection.CURVE else picked

    /** Levels or Curve is on screen. */
    val active: Boolean get() = section != LightSection.BASIC && (inFinish || model.tab == EditTab.ADJUST) && !model.layers.onMask

    private var pick: CurvePick
        get() = if (inFinish) finishCurve else lightCurve
        set(v) {
            if (inFinish) finishCurve = v else lightCurve = v
        }
    val lab: Boolean get() = pick.lab
    private val curveChannel: ToneChannel get() = pick.let { if (it.lab) it.labChannel else it.rgb }

    /** The channels to pick from. Lightness is a level, and among the curves one of Lab's. */
    val channels: List<ToneChannel> get() = if (section == LightSection.CURVE) curves(lab) else ToneChannel.LEVELS
    private fun curves(lab: Boolean) = if (lab) ToneChannel.LAB_CURVES else ToneChannel.RGB_CURVES
    private val curve: Boolean get() = section == LightSection.CURVE
    val channel: ToneChannel get() = if (curve) curveChannel else levelsChannel
    val unit: CurveUnit get() = CurveUnit.of(channel, curve && lab)
    val scale: RulerScale get() = if (curve) CurveScale(dial, unit) else dial
    val window: CurveWindow get() = if (curve && channel.isColor && !wholeRange) CurveWindow.NEAR else CurveWindow.WHOLE
    val dials: List<ToneDial> get() = if (curve) ToneDial.CURVE else ToneDial.LEVELS
    val dial: ToneDial get() = if (curve) curveDial else levelsDial

    /** The photo's, that of the part being edited, or Tone's. */
    private val tone: Tone
        get() {
            val p = model.state?.params ?: return Tone.NONE
            return if (inFinish) p.finish.tone else model.layers.layer?.adjust?.tone ?: p.tone
        }
    val levels: LevelsSetting get() = tone.levels(levelsChannel)
    val points: List<CurvePoint> get() = tone.curve(curveChannel)

    /** The point grey stands at on the curve of a or b. */
    val grey: Int? get() = if (curve && channel.isColor) points.indexOfFirst { it.x == Tone.GREY }.takeIf { it >= 0 } else null

    /** The picked point; undo may have taken it away. */
    val point: Int get() = minOf(pickedPoint ?: grey ?: 0, points.size - 1)
    val canRemove: Boolean get() = curve && point > 0 && point < points.size - 1 && point != grey
    val greyLocked: Boolean get() = grey?.let { points[it].y == Tone.GREY && channel !in pick.open } ?: false

    /** The picked point is grey, and grey is locked: there is nothing to turn. */
    val stuck: Boolean get() = greyLocked && point == grey

    fun isEdited(c: ToneChannel): Boolean = if (curve) !ToneCurves.isIdentity(tone.curve(c)) else tone.levels(c) != LevelsSetting.NONE

    /** Any curve of RGB, or of Lab: the other set works while it is out of sight. */
    fun hasCurves(lab: Boolean): Boolean = curves(lab).any { !ToneCurves.isIdentity(tone.curve(it)) }
    fun isEdited(s: LightSection): Boolean = when (s) {
        LightSection.BASIC -> false
        LightSection.LEVELS -> ToneChannel.LEVELS.any { tone.levels(it) != LevelsSetting.NONE }
        LightSection.CURVE -> hasCurves(false) || hasCurves(true)
    }

    /** Anything of what is behind "Curve" in the row of names. */
    val isEdited: Boolean get() = !tone.isIdentity
    val canReset: Boolean get() = isEdited(channel) || (curve && channel in pick.open)

    // ---- Picking ----

    fun show(s: LightSection) {
        if (s == picked || model.turning) return
        picked = s
        opened()
    }

    /** Another part, or another tab, is on screen. */
    fun opened() {
        picking = false
        pickedPoint = null
    }

    /** The curves of Lab instead of those of RGB, or back, each at the channel it was left on. */
    fun show(lab: Boolean) {
        if (lab == this.lab || model.turning) return
        pick = pick.copy(lab = lab)
        opened()
    }

    fun pick(c: ToneChannel) {
        if (model.turning) return
        if (curve) {
            pick = if (lab) pick.copy(labChannel = c) else pick.copy(rgb = c)
            pickedPoint = null
        } else {
            levelsChannel = c
        }
    }

    fun pick(d: ToneDial) {
        if (model.turning) return
        if (curve) curveDial = d else levelsDial = d
    }

    private val pointSeen: Boolean get() = points[point].let { window.shows(it.x) && window.shows(it.y) }

    fun toggleRange() {
        if (model.turning) return
        wholeRange = !wholeRange
        if (!pointSeen) pickedPoint = null
    }

    fun unlockGrey() {
        if (!greyLocked) return
        pick = pick.copy(open = pick.open + channel)
        pickedPoint = grey
        curveDial = ToneDial.OUTPUT
        model.message = tr("Grey can shift now")
    }

    /** Grey is grey again, and stays it. */
    fun lockGrey() {
        val i = grey ?: return
        if (greyLocked) return
        pick = pick.copy(open = pick.open - channel)
        if (points[i].y != Tone.GREY) step(withPoints(points.toMutableList().also { it[i] = it[i].copy(y = Tone.GREY) }))
    }

    // ---- Values ----

    fun value(d: ToneDial): Float = if (curve) d.value(points[point], unit) else d.value(levels)
    fun text(d: ToneDial): String = d.text(value(d), false, unit)
    val range: ClosedFloatingPointRange<Float> get() = if (curve) dial.range(points, point, unit) else dial.range(levels)

    /** What ↺ goes back to: a point goes onto the diagonal, the curve's ends into their corners. */
    fun home(d: ToneDial): Float {
        if (!curve) return d.home
        val p = points[point]
        return when {
            d == ToneDial.OUTPUT -> ToneDial.INPUT.value(p, unit)
            point == grey -> 0f
            point == 0 -> unit.shown(0f)
            point == points.size - 1 -> unit.shown(1f)
            else -> ToneDial.OUTPUT.value(p, unit)
        }
    }

    fun isHome(d: ToneDial): Boolean = value(d) == home(d)

    private fun with(change: (Tone) -> Tone): DevelopParams? {
        val p = model.state?.params ?: return null
        val layer = model.layers.layer
        return when {
            inFinish -> p.copy(finish = p.finish.copy(tone = change(p.finish.tone), on = true).tidy)
            layer != null -> p.copy(masks = p.masks.map { if (it.id == layer.id) it.copy(adjust = it.adjust.copy(tone = change(it.adjust.tone))) else it })
            else -> p.copy(tone = change(p.tone))
        }
    }

    private fun withPoints(points: List<CurvePoint>) = with { it.with(curveChannel, points) }

    private fun with(d: ToneDial, v: Float, stepped: Boolean): DevelopParams? = when {
        stuck -> null
        curve -> withPoints(d.set(v, points, point, stepped, unit))
        else -> with { it.with(levelsChannel, d.set(v, levels, stepped)) }
    }

    fun turn(v: Float, stepped: Boolean) {
        with(dial, v, stepped)?.let(model::turnParams)
    }

    fun reset(d: ToneDial) = if (point == grey) lockGrey() else step(with(d, home(d), true))

    private fun step(p: DevelopParams?) {
        if (p != null) model.changeParams(p)
    }

    fun resetChannel() {
        if (curve) {
            val c = curveChannel
            step(withPoints(c.identity))
            pick = pick.copy(open = pick.open - c)
        } else {
            step(with { it.with(levelsChannel, LevelsSetting.NONE) })
        }
        pickedPoint = null
    }

    fun removePoint() {
        if (!canRemove) return
        val i = point
        step(withPoints(ToneCurves.remove(points, i)))
        pickedPoint = i - 1
    }

    fun auto() {
        val found = histogram?.auto(levelsChannel)
        if (found == null) {
            model.message = tr("There is nothing to stretch here")
            return
        }
        val to = levels.copy(black = found.black, white = found.white, mid = 1f)
        if (to == levels) model.message = tr("The levels already fill the range") else step(with { it.with(levelsChannel, to) })
    }

    /** For a screen reader: from point to point, and a new one in the widest gap. */
    fun pickPoint(next: Boolean) {
        pickedPoint = (point + if (next) 1 else -1).coerceIn(0, points.size - 1)
    }

    fun addPoint() {
        val p = points
        val i = (1 until p.size).maxByOrNull { p[it].x - p[it - 1].x } ?: return
        val x = (p[i].x + p[i - 1].x) / 2
        val (points, at) = ToneCurves.add(p, x, ToneCurves.evaluate(p, x)) ?: return
        step(withPoints(points))
        pickedPoint = at
    }

    // ---- Fingers on the graph: places in fractions of it, y upwards; its size in dp ----

    /** Whether a finger there has something to hold. */
    fun grabs(x: Float, y: Float, width: Float, height: Float): Boolean {
        if (picking || model.state == null) return false
        val z = window
        return if (curve) {
            ToneTouch.curve(points, z.at(x), z.at(y), width * z.zoom, height * z.zoom) != null
        } else {
            ToneTouch.levels(levels, x, y, width) != null
        }
    }

    /** What a finger holds: where it took it, and the value it had there: the finger rarely lands on the very point. */
    private class Held(val x: Float, val y: Float, val fromX: Float, val fromY: Float)

    private var held: Held? = null
    private var tap: Pair<Int, Long>? = null
    private var again = false
    private var moved = false
    private var fresh = false

    /** A finger is on the lock of grey: a tap opens it. */
    private var knock: Pair<Float, Float>? = null

    fun touch(sx: Float, sy: Float, width: Float, height: Float) {
        if (model.state == null || model.turning) return
        val z = window
        val x = z.at(sx)
        val y = z.at(sy)
        moved = false
        again = false
        fresh = false
        if (!curve) {
            val d = ToneTouch.levels(levels, x, y, width) ?: return
            levelsDial = d
            held = Held(x, y, (if (d == ToneDial.MID) levels.middle else d.value(levels)) / 255f, 0f)
            model.startTurn()
        } else {
            var added: DevelopParams? = null
            when (val grab = ToneTouch.curve(points, x, y, width * z.zoom, height * z.zoom) ?: return) {
                is ToneTouch.Grab.Point -> {
                    pickedPoint = grab.index
                    if (greyLocked && grab.index == grey) {
                        knock = x to y
                        return
                    }
                    again = tap?.let { it.first == grab.index && SystemClock.uptimeMillis() - it.second < DOUBLE_TAP_MS } ?: false
                }
                ToneTouch.Grab.Line -> {
                    val (new, at) = ToneCurves.add(points, x, ToneCurves.evaluate(points, x)) ?: return
                    pickedPoint = at
                    fresh = true
                    added = withPoints(new)
                }
            }
            model.startTurn()
            added?.let(model::turnParams)
            val p = points[point]
            held = Held(x, y, p.x, p.y)
        }
        touching = true
    }

    fun move(sx: Float, sy: Float, width: Float, height: Float) {
        val z = window
        val x = z.at(sx)
        val y = z.at(sy)
        val w = width * z.zoom
        val h = height * z.zoom
        knock?.let { (kx, ky) -> if (hypot((x - kx) * w, (y - ky) * h) > KNOCK_SLOP) knock = null }
        val held = held ?: return
        val dx = x - held.x
        val dy = y - held.y
        // A tap's finger is never quite still.
        if (!moved && hypot(dx * w, dy * h) <= SLOP) return
        moved = true
        if (curve) {
            val i = point
            model.turnParams(withPoints(ToneCurves.move(points, i, if (i == grey) Tone.GREY else z.kept(held.fromX + dx), z.kept(held.fromY + dy))) ?: return)
        } else {
            turn(levelsValue(held, dx), stepped = false)
        }
        lastX = dx
    }

    private var lastX = 0f

    private fun levelsValue(held: Held, dx: Float): Float = ((held.fromX + dx) * 255f).let { if (levelsDial == ToneDial.MID) levels.midAt(it) else it }

    /** [cancelled]: the system took the finger away, which is no tap. */
    fun lift(cancelled: Boolean = false) {
        if (knock != null && !cancelled) unlockGrey()
        knock = null
        val held = held ?: return
        if (!curve && moved) turn(levelsValue(held, lastX), stepped = true)
        this.held = null
        touching = false
        model.endTurn()
        if (!curve || moved) {
            tap = null
        } else if (again) {
            tap = null
            if (point == grey) lockGrey() else removePoint()
        } else {
            // A second tap on a point just made isn't meant to take it away.
            tap = if (fresh) null else point to SystemClock.uptimeMillis()
        }
    }

    /** The dropper: a point for the tone at a place of the finished picture (fractions), on the curve as it is. */
    fun pickTone(x: Float, y: Float) {
        picking = false
        val v = picture?.value(curveChannel, x, y) ?: return
        val p = points
        val new = ToneCurves.add(p, v, ToneCurves.evaluate(p, v))
        if (new != null) {
            step(withPoints(new.first))
            pickedPoint = new.second
        } else {
            pickedPoint = p.indices.minByOrNull { abs(p[it].x - v) }
        }
        if (!pointSeen) wholeRange = true
        curveDial = ToneDial.OUTPUT
    }

    // ---- The histogram ----

    /**
     * What the graph's lower edge stands for: the picture as the channel shown gets it, without the light laid over it. Tone has that
     * light, and all the rest, under it.
     */
    fun source(p: DevelopParams): DevelopParams {
        if (inFinish) return p.copy(finish = p.finish.copy(tone = p.finish.tone.before(channel, inCurves = true), on = true).tidy, imprint = null)
        val at = p.masks.indexOfFirst { it.id == model.layers.layer?.id }
        return p.copy(
            finish = Finish.NONE, leaks = emptyList(), filmLeaks = emptyList(), imprint = null, fx = emptyList(),
            tone = if (at < 0) p.tone.before(channel, curve) else p.tone,
            masks = p.masks.mapIndexed { i, l ->
                val tone = if (at < 0 || i > at) Tone.NONE else if (i == at) l.adjust.tone.before(channel, curve) else l.adjust.tone
                l.copy(adjust = l.adjust.copy(tone = tone))
            },
        )
    }

    /** Makes the histogram of [from] ([source]). */
    suspend fun load(from: DevelopParams) {
        delay(HISTOGRAM_DELAY_MS)
        val image = model.small(from) ?: return
        val made = withContext(Dispatchers.Default) { ToneHistogram(image) }
        picture = image
        histogram = made
    }

    /** Another layer, or the photo again: other levels and curves. */
    fun turned() {
        picking = false
        lightCurve = lightCurve.copy(open = emptySet())
        pickedPoint = null
    }

    private companion object {
        const val DOUBLE_TAP_MS = 350L
        const val HISTOGRAM_DELAY_MS = 60L

        /** Dp. */
        const val SLOP = 4f
        const val KNOCK_SLOP = 10f
    }
}
