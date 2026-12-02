package app.rawboy.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import app.rawboy.develop.HealSpot
import app.rawboy.gl.ZoomMath
import app.rawboy.lens.LensTransform
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max

/** A new point on a healing stroke once the finger moved this fraction of the brush radius. */
private const val HEAL_STEP = 0.2f
/** A second finger this soon after the first turns the touch into a pinch/pan and drops the stroke just started. */
private const val HEAL_PAN_GRACE_MS = 150L

class HealOverlayActions(
    val onSelect: (String?) -> Unit,
    val onPickSource: (x: Float, y: Float) -> Unit,
    val onBegin: (x: Float, y: Float) -> String?,
    val onExtend: (id: String, points: List<Float>) -> Unit,
    val onCancel: () -> Unit,
    val onSource: (id: String, x: Float, y: Float) -> Unit,
    val onMove: (id: String, dx: Float, dy: Float) -> Unit,
    val onPan: (dx: Float, dy: Float) -> Unit,
    val onZoomBy: (x: Float, y: Float, factor: Float) -> Unit,
)

/** View <-> image-pixel coordinate helper for [HealOverlay] and [rememberHealGestures]. */
private class HealGeometry(
    val lens: LensTransform,
    val view: IntSize,
    frame: Int,
    zoomFrame: Int,
    zoomCenter: Pair<Float, Float>?,
    zoomScale: Float,
) {
    val r: FloatArray = if (zoomCenter != null) {
        ZoomMath.zoomedRect(
            zoomCenter.first, zoomCenter.second, view.width, view.height, lens.outputWidth, lens.outputHeight, zoomScale, zoomFrame,
        )
    } else {
        ZoomMath.fitRect(view.width, view.height, lens.outputWidth, lens.outputHeight, frame)
    }
    val w = lens.width.toFloat()
    val h = lens.height.toFloat()
    val long = max(w, h)

    fun toScreen(x: Float, y: Float): Offset {
        val o = lens.output(x.toDouble(), y.toDouble())
        return Offset(r[0] + (o[0] / lens.outputWidth * r[2]).toFloat(), r[1] + (o[1] / lens.outputHeight * r[3]).toFloat())
    }

    fun toImage(p: Offset): Offset {
        val s = lens.source(((p.x - r[0]) / r[2] * lens.outputWidth).toDouble(), ((p.y - r[1]) / r[3] * lens.outputHeight).toDouble())
        return Offset(s[0].toFloat(), s[1].toFloat())
    }

    fun screenRadius(x: Float, y: Float, radius: Float): Float {
        val a = toScreen(x, y)
        val b = toScreen(x + radius * long, y)
        return max(hypot(a.x - b.x, a.y - b.y), 3f)
    }

    fun fraction(img: Offset): Pair<Float, Float> = (img.x / w).coerceIn(0f, 1f) to (img.y / h).coerceIn(0f, 1f)
}

private fun effectiveSource(s: HealSpot, resolved: Map<String, Pair<Float, Float>>): Pair<Float, Float>? =
    s.source?.takeIf { it.size >= 2 }?.let { it[0] to it[1] } ?: resolved[s.id]

private fun hitSpot(
    g: HealGeometry,
    spots: List<HealSpot>,
    at: Offset,
    grabPx: Float,
    pinVisibility: HealPinVisibility,
): HealSpot? {
    if (pinVisibility == HealPinVisibility.HIDDEN) return null
    var best: HealSpot? = null
    var bestDist = grabPx
    for (s in spots.asReversed()) {
        val c = g.toScreen(s.x * g.w, s.y * g.h)
        val d = hypot(at.x - c.x, at.y - c.y)
        if (d <= bestDist) {
            bestDist = d
            best = s
        }
    }
    return best
}

/**
 * Touch gestures for the Healing & Clone brush:
 * - Pinch / two-finger drag pans and zooms the canvas cleanly (cancelling an accidental single-finger stroke within 150 ms);
 * - Armed [pickingSource] samples a donor source anchor with a single tap;
 * - Dragging the selected stroke's dashed source circle adjusts its donor;
 * - Tapping/dragging any visible pin selects and moves it;
 * - Tapping/dragging empty space heals/clones a continuous polyline stroke.
 */
@Composable
fun rememberHealGestures(
    lens: LensTransform,
    spots: List<HealSpot>,
    selectedId: String?,
    resolvedSources: Map<String, Pair<Float, Float>>,
    brush: HealBrush,
    pinVisibility: HealPinVisibility,
    pickingSource: Boolean,
    frame: Int,
    zoomFrame: Int,
    zoomCenter: Pair<Float, Float>?,
    zoomScale: Float,
    actions: HealOverlayActions,
    onLiveStroke: (String?) -> Unit,
): Modifier {
    val curLens by rememberUpdatedState(lens)
    val curSpots by rememberUpdatedState(spots)
    val curSelected by rememberUpdatedState(selectedId)
    val curResolved by rememberUpdatedState(resolvedSources)
    val curBrush by rememberUpdatedState(brush)
    val curPins by rememberUpdatedState(pinVisibility)
    val curPick by rememberUpdatedState(pickingSource)
    val curFrame by rememberUpdatedState(frame)
    val curZoomFrame by rememberUpdatedState(zoomFrame)
    val curZoom by rememberUpdatedState(zoomCenter)
    val curZoomScale by rememberUpdatedState(zoomScale)
    val curActions by rememberUpdatedState(actions)
    val curOnLive by rememberUpdatedState(onLiveStroke)
    val grabPx = with(LocalDensity.current) { 22.dp.toPx() }

    return Modifier.pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            if (size.width == 0 || size.height == 0) return@awaitEachGesture
            val g = HealGeometry(curLens, size, curFrame, curZoomFrame, curZoom, curZoomScale)
            val at = down.position

            // Decide drag mode on first touch down.
            var mode = 0 // 1 = pick, 2 = source, 3 = move, 4 = paint, 5 = pinch/pan
            var activeId: String? = null
            var lastImg = g.toImage(at)
            val downMs = down.uptimeMillis

            if (curPick) {
                val (fx, fy) = g.fraction(lastImg)
                curActions.onPickSource(fx, fy)
                down.consume()
                mode = 1
            } else {
                val sel = curSpots.firstOrNull { it.id == curSelected }
                val selSrc = if (curPins != HealPinVisibility.HIDDEN && sel != null) effectiveSource(sel, curResolved) else null
                val hitSrc = sel != null && selSrc != null && run {
                    val sc = g.toScreen(selSrc.first * g.w, selSrc.second * g.h)
                    val sr = max(grabPx, g.screenRadius(sel.x * g.w, sel.y * g.h, sel.radius))
                    hypot(at.x - sc.x, at.y - sc.y) <= sr
                }
                if (hitSrc) {
                    mode = 2
                    activeId = sel.id
                    down.consume()
                } else {
                    val hit = hitSpot(g, curSpots, at, grabPx, curPins)
                    if (hit != null) {
                        curActions.onSelect(hit.id)
                        mode = 3
                        activeId = hit.id
                        down.consume()
                    } else {
                        val (fx, fy) = g.fraction(lastImg)
                        val id = curActions.onBegin(fx, fy)
                        if (id != null) {
                            mode = 4
                            activeId = id
                            curOnLive(id)
                            down.consume()
                        }
                    }
                }
            }

            try {
                while (true) {
                    val ev = awaitPointerEvent()
                    val pressed = ev.changes.filter { it.pressed }
                    if (pressed.isEmpty()) break

                    // Two fingers: pinch zoom & pan (cancelling a stroke that just began).
                    if (pressed.size >= 2) {
                        if (mode == 4 && ev.changes.first().uptimeMillis - downMs <= HEAL_PAN_GRACE_MS) {
                            curActions.onCancel()
                            curOnLive(null)
                            activeId = null
                        }
                        mode = 5
                        val zoom = ev.calculateZoom()
                        val pan = ev.calculatePan()
                        val c = ev.calculateCentroid(useCurrent = true)
                        if (zoom != 1f && c != Offset.Unspecified) curActions.onZoomBy(c.x, c.y, zoom)
                        if (pan != Offset.Zero) curActions.onPan(pan.x, pan.y)
                        ev.changes.forEach { it.consume() }
                        continue
                    }

                    val ch = pressed[0]
                    if (mode == 5) {
                        val pan = ev.calculatePan()
                        if (pan != Offset.Zero) curActions.onPan(pan.x, pan.y)
                        ch.consume()
                        continue
                    }

                    val cg = HealGeometry(curLens, size, curFrame, curZoomFrame, curZoom, curZoomScale)
                    val img = cg.toImage(ch.position)
                    when (mode) {
                        2 -> activeId?.let { id ->
                            val (fx, fy) = cg.fraction(img)
                            curActions.onSource(id, fx, fy)
                            ch.consume()
                        }
                        3 -> activeId?.let { id ->
                            val dx = (img.x - lastImg.x) / cg.w
                            val dy = (img.y - lastImg.y) / cg.h
                            if (abs(dx) > 1e-5f || abs(dy) > 1e-5f) {
                                lastImg = img
                                curActions.onMove(id, dx, dy)
                            }
                            ch.consume()
                        }
                        4 -> activeId?.let { id ->
                            val minStep = max(0.5f, curBrush.radius * cg.long * HEAL_STEP)
                            if (hypot(img.x - lastImg.x, img.y - lastImg.y) >= minStep) {
                                lastImg = img
                                val (fx, fy) = cg.fraction(img)
                                curActions.onExtend(id, listOf(fx, fy))
                            }
                            ch.consume()
                        }
                        1 -> ch.consume()
                    }
                }
            } finally {
                curOnLive(null)
            }
        }
    }
}

/** Draws healing pins, outlines, dashed source circles, live stroke preview, and picked source indicator. */
@Composable
fun HealOverlay(
    lens: LensTransform,
    spots: List<HealSpot>,
    selectedId: String?,
    resolvedSources: Map<String, Pair<Float, Float>>,
    brush: HealBrush,
    pinVisibility: HealPinVisibility,
    liveStrokeId: String?,
    frame: Int,
    zoomFrame: Int,
    zoomCenter: Pair<Float, Float>?,
    zoomScale: Float,
    modifier: Modifier = Modifier,
) {
    val dash = PathEffect.dashPathEffect(floatArrayOf(12f, 9f), 0f)
    val linkDash = PathEffect.dashPathEffect(floatArrayOf(10f, 10f), 0f)
    val cyan = Color(0xFF38BDF8)

    Canvas(modifier) {
        if (size.width <= 0f || size.height <= 0f) return@Canvas
        val g = HealGeometry(
            lens, IntSize(size.width.toInt(), size.height.toInt()), frame, zoomFrame, zoomCenter, zoomScale,
        )
        val dp = density
        val showPins = pinVisibility == HealPinVisibility.ALWAYS || (pinVisibility == HealPinVisibility.AUTO && liveStrokeId == null)

        fun DrawScope.ring(c: Offset, r: Float, widthDp: Float, alpha: Float, dashed: Boolean = false, tint: Color = Color.White) {
            val effect = if (dashed) dash else null
            drawCircle(
                color = Color.Black.copy(alpha = 0.5f * alpha),
                radius = r,
                center = c,
                style = Stroke(width = (widthDp + 1.5f) * dp, pathEffect = effect),
            )
            drawCircle(
                color = tint.copy(alpha = alpha),
                radius = r,
                center = c,
                style = Stroke(width = widthDp * dp, pathEffect = effect),
            )
        }

        for (s in spots) {
            val selected = s.id == selectedId
            val live = s.id == liveStrokeId
            if (!live && pinVisibility == HealPinVisibility.HIDDEN) continue
            if (!live && !showPins && !selected) continue
            val alpha = if (selected) 1f else 0.65f
            val pts = ArrayList<Offset>(1 + s.path.size / 2)
            pts.add(Offset(s.x * g.w, s.y * g.h))
            var i = 0
            while (i + 1 < s.path.size) {
                pts.add(Offset(s.path[i] * g.w, s.path[i + 1] * g.h))
                i += 2
            }
            val r = g.screenRadius(pts[0].x, pts[0].y, s.radius)
            val anchor = g.toScreen(pts[0].x, pts[0].y)
            val showOutline = live || selected || pinVisibility == HealPinVisibility.ALWAYS

            if (showOutline) {
                if (pts.size > 1) {
                    val path = Path()
                    val first = g.toScreen(pts[0].x, pts[0].y)
                    path.moveTo(first.x, first.y)
                    for (k in 1 until pts.size) {
                        val p = g.toScreen(pts[k].x, pts[k].y)
                        path.lineTo(p.x, p.y)
                    }
                    val fill = if (live) Color(0x6BEF4444) else Color.White.copy(alpha = 0.18f * alpha)
                    drawPath(
                        path = path,
                        color = fill,
                        style = Stroke(width = max(2f, 2f * r), cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )
                }
                ring(anchor, r, if (selected) 1.6f else 1.0f, alpha)
                if (pts.size > 1) {
                    val lastPt = pts.last()
                    ring(g.toScreen(lastPt.x, lastPt.y), r, if (selected) 1.6f else 1.0f, alpha)
                }
            }
            if (showPins && !live) {
                val pinR = (if (selected) 4.5f else 3.2f) * dp
                drawCircle(Color.White.copy(alpha = if (selected) 1f else 0.85f), radius = pinR, center = anchor)
                drawCircle(Color.Black.copy(alpha = 0.75f), radius = pinR, center = anchor, style = Stroke(width = 1.2f * dp))
            }
            val src = if (selected) effectiveSource(s, resolvedSources) else s.source?.takeIf { it.size >= 2 }?.let { it[0] to it[1] }
            if (src != null && (selected || pinVisibility == HealPinVisibility.ALWAYS)) {
                val autoSrc = selected && s.source == null
                val to = g.toScreen(src.first * g.w, src.second * g.h)
                val tint = if (autoSrc) cyan else Color.White
                drawLine(
                    color = tint.copy(alpha = if (selected) 0.75f else 0.45f),
                    start = anchor,
                    end = to,
                    strokeWidth = 1.2f * dp,
                    pathEffect = linkDash,
                )
                ring(to, r, if (selected) 1.6f else 1.0f, if (autoSrc) 0.65f else alpha, dashed = true, tint = tint)
            }
        }

        // Show picked manual source anchor before the next stroke starts.
        val picked = brush.pickedSource
        if (picked != null && liveStrokeId == null) {
            val sp = g.toScreen(picked.first * g.w, picked.second * g.h)
            val curR = max(10f * dp, g.screenRadius(picked.first * g.w, picked.second * g.h, brush.radius))
            ring(sp, curR, 1.5f, 0.9f, dashed = true, tint = cyan)
        }
    }
}
