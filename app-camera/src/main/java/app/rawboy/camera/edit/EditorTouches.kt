package app.rawboy.camera.edit

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput

private const val SLOP = 4f
private const val DOUBLE_TAP_MS = 300L
private const val DOUBLE_TAP_REACH = 40f

/** A second finger so soon after the first means both: what the first began is taken back. */
private const val SECOND_FINGER_MS = 200L

private fun Offset.vec() = Vec(x.toDouble(), y.toDouble())
private fun PointerEvent.consumeAll() = changes.forEach { it.consume() }
private fun PointerEvent.fingers() = changes.filter { it.pressed }

/**
 * What fingers do to the parts of the edit that lie on the photo: the graph of Levels and Curve, masks and the brush, healed spots.
 * Goes last on the photo's gesture layer: what it takes it consumes, and all the rest (tap, hold to compare, pan and pinch) stays
 * with the gestures before it.
 */
internal fun Modifier.editorTouches(model: PhotoEditorModel): Modifier = pointerInput(model) {
    val unit = density
    awaitEachGesture {
        val down = awaitFirstDown()
        when {
            model.state == null || model.pickingWhite || model.tab == EditTab.CROP -> Unit
            model.tone.active -> toneTouches(model, down, unit)
            model.layers.takesFingers -> maskTouches(model, down, unit)
            model.retouch.healing -> healTouches(model, down, unit)
        }
    }
}

private suspend fun AwaitPointerEventScope.toneTouches(model: PhotoEditorModel, down: PointerInputChange, unit: Float) {
    val tone = model.tone
    val g = ToneGraphPlace.rect(tone.section, size.width.toFloat(), size.height.toFloat(), unit)
    val w = g.width / unit
    val h = g.height / unit
    fun x(p: Offset) = (p.x - g.left) / g.width
    fun y(p: Offset) = (g.bottom - p.y) / g.height
    val p = down.position
    if (!g.inflate(ToneGraphPlace.MARGIN * unit).contains(p) || !tone.grabs(x(p), y(p), w, h)) return
    down.consume()
    tone.touch(x(p), y(p), w, h)
    var done = false
    try {
        while (true) {
            val e = awaitPointerEvent()
            val c = e.changes.firstOrNull { it.id == down.id } ?: break
            e.consumeAll()
            if (!c.pressed) break
            tone.move(x(c.position), y(c.position), w, h)
        }
        done = true
    } finally {
        // The graph went away under the finger: the turn must end all the same.
        tone.lift(cancelled = !done)
    }
}

/** Two fingers that belong to the photo: they zoom and move it. */
private fun zoom(model: PhotoEditorModel, e: PointerEvent) {
    val move = e.calculatePan()
    val factor = e.calculateZoom()
    val at = e.calculateCentroid(useCurrent = true)
    if (move != Offset.Zero) model.session.pan(move.x, move.y)
    if (factor != 1f && at != Offset.Unspecified) model.session.zoomBy(at.x, at.y, factor, 0)
}

private enum class Hold {
    /** The finger may still become a tap, a stroke or the first of two. */
    WAITING,
    ONE,
    TWO,
    ZOOM,

    /** Beside the mask: the photo's own gestures have it, unless a second finger lands on the mask. */
    BESIDE,
    DONE,
}

private suspend fun AwaitPointerEventScope.maskTouches(model: PhotoEditorModel, first: PointerInputChange, unit: Float) {
    val layers = model.layers
    val scale = unit.toDouble()
    val paints = layers.paints
    var hold = when {
        paints || layers.movingAll -> Hold.WAITING
        layers.touch(first.position.vec(), scale) -> Hold.ONE
        else -> Hold.BESIDE
    }
    if (hold != Hold.BESIDE) first.consume()
    var ended = false
    try {
        while (true) {
            val e = awaitPointerEvent()
            val down = e.fingers()
            if (down.isEmpty()) {
                if (hold != Hold.BESIDE) e.consumeAll()
                break
            }
            if (down.size >= 2) {
                val a = down[0].position.vec()
                val b = down[1].position.vec()
                if (hold == Hold.ONE && paints && down[1].uptimeMillis - first.uptimeMillis < SECOND_FINGER_MS) {
                    layers.abandon()
                    hold = Hold.WAITING
                }
                if (hold == Hold.WAITING) {
                    hold = if (layers.touch(a, b)) Hold.TWO else Hold.ZOOM
                } else if (hold == Hold.BESIDE) {
                    if (layers.touch(a, b)) hold = Hold.TWO
                } else if (hold == Hold.TWO) {
                    layers.drag(a, b)
                } else if (hold == Hold.ZOOM) {
                    zoom(model, e)
                }
            } else {
                val p = down[0].position
                if (hold == Hold.WAITING && (p - first.position).getDistance() > SLOP * unit) {
                    hold = if (layers.touch(first.position.vec(), scale)) Hold.ONE else Hold.DONE
                }
                if (hold == Hold.ONE && down[0].id == first.id) layers.drag(p.vec())
                if (hold == Hold.TWO) {
                    layers.lift()
                    hold = Hold.DONE
                }
            }
            if (hold != Hold.BESIDE) e.consumeAll()
        }
        ended = true
    } finally {
        if (hold == Hold.ONE || hold == Hold.TWO) if (ended) layers.lift() else layers.abandon()
    }
    if (hold == Hold.WAITING && paints) dab(model, first, unit)
}

/** A tap of the brush, unless a second one follows: that looks closer. */
private suspend fun AwaitPointerEventScope.dab(model: PhotoEditorModel, first: PointerInputChange, unit: Float) {
    val second = withTimeoutOrNull(DOUBLE_TAP_MS) { awaitFirstDown() }
    if (second != null && (second.position - first.position).getDistance() < DOUBLE_TAP_REACH * unit) {
        second.consume()
        do { val e = awaitPointerEvent().also { it.consumeAll() } } while (e.fingers().isNotEmpty())
        model.session.toggleZoom(first.position.x, first.position.y, 0)
        return
    }
    if (model.layers.touch(first.position.vec(), unit.toDouble())) model.layers.lift()
    if (second != null) maskTouches(model, second, unit)
}

private suspend fun AwaitPointerEventScope.healTouches(model: PhotoEditorModel, first: PointerInputChange, unit: Float) {
    val retouch = model.retouch
    first.consume()
    val beside = retouch.sourceAt(first.position.vec(), unit.toDouble())
    if (beside != null) model.startTurn()
    var points = emptyList<Vec>()
    var zooming = false
    var last = first.position
    var ended = false
    try {
        while (true) {
            val e = awaitPointerEvent()
            val down = e.fingers()
            e.consumeAll()
            if (down.isEmpty()) break
            if (down.size >= 2 && beside == null) {
                // The stroke isn't meant after all.
                zooming = true
                points = emptyList()
                retouch.paint(points)
                zoom(model, e)
                continue
            }
            val p = down[0].position
            if (zooming || down[0].id != first.id) continue
            if (beside != null) {
                if ((p - first.position).getDistance() > SLOP * unit || model.state != null && last != first.position) {
                    last = p
                    retouch.turnSource(p.vec() + beside)
                }
                continue
            }
            val place = model.place() ?: continue
            if (points.isEmpty()) {
                if ((p - first.position).getDistance() <= SLOP * unit || !place.holds(first.position.vec())) continue
                points = listOf(place.fraction(first.position.vec()))
            }
            if ((p - last).getDistance() > 2 * unit) {
                last = p
                points = points + place.fraction(p.vec())
                retouch.paint(points)
            }
        }
        ended = true
    } finally {
        if (beside != null) if (ended) model.endTurn() else model.abandonTurn()
        if (!ended) retouch.paint(emptyList())
    }
    if (zooming || beside != null && last != first.position) return
    if (points.isEmpty()) retouch.tapped(first.position.vec(), unit.toDouble()) else retouch.endStroke()
}
