package app.rawboy.camera.edit

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.develop.MaskLayer
import kotlin.math.atan2
import kotlin.math.roundToInt

private fun Vec.offset() = Offset(x.toFloat(), y.toFloat())

/** The outline and handles of the mask in hand, the brush under the finger, and the marks of the other local edits. Only draws. Port of iOS `MaskCanvas.swift`. */
@Composable
internal fun MaskCanvas(model: PhotoEditorModel, place: MaskPlace) {
    val layers = model.layers
    val unit = LocalDensity.current.density
    val layer = layers.layer
    val pins = maskPins(model, place, unit.toDouble())
    Canvas(Modifier.fillMaxSize()) {
        if (layers.movingAll) {
            for (l in layers.layers) if (l.enabled) drawOutlines(place, l, layers.paintMove, 0.75f)
            place.math.middle(layers.layers)?.let { drawCircle(HeldYellow, 5 * unit, place.screen(it).offset()) }
        } else if (layer != null && layers.hasHandles) {
            drawOutlines(place, layer, layers.paintMove, 1f)
            // The finger on one would hide the others anyway.
            for (h in place.handles(layer, unit.toDouble())) {
                if (layers.held == null || layers.held == h.grip) drawHandle(h, place, layer, layers.held == h.grip)
            }
        }
        layers.brushAt?.let { at ->
            val r = place.radius(layers.tip.radius(place.zoom), place.image(at)).toFloat()
            drawCircle(Color.Black, r, at.offset(), alpha = 0.4f, style = Stroke(3 * unit))
            drawCircle(Color.White, r, at.offset(), style = Stroke(1.5f * unit))
        }
        for ((_, at) in pins) {
            drawCircle(Color.Black, 12.5f * unit, at.offset(), alpha = 0.5f)
            drawCircle(Color.White, 11 * unit, at.offset())
            drawCircle(Color.Black, 4 * unit, at.offset())
        }
    }
    Box(Modifier.fillMaxSize()) {
        for ((l, at) in pins) PhotoWord(l.name, at + Vec(0.0, 12.0 * unit), unit)
        if (layer != null && layers.shownMask != null) {
            place.math.line(layer)?.let { g ->
                // Which side of the gradient has the effect.
                val from = place.screen(g.start)
                val to = place.screen(g.end)
                val out = (to - from) / maxOf((to - from).length, 1.0) * (34.0 * unit)
                val full = place.inside(if (layer.invert) to + out else from - out, unit.toDouble())
                val none = place.inside(if (layer.invert) from - out else to + out, unit.toDouble())
                PhotoWord(tr("Full effect"), full - Vec(0.0, 8.0 * unit), unit)
                PhotoWord(tr("No effect"), none - Vec(0.0, 8.0 * unit), unit)
            }
        }
    }
}

/** A word centred on [at], readable on any photo. */
@Composable
private fun PhotoWord(text: String, at: Vec, unit: Float) {
    Box(Modifier.width(120.dp).offset { IntOffset((at.x - 60 * unit).roundToInt(), at.y.roundToInt()) }, contentAlignment = Alignment.Center) {
        Text(
            text, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center,
            style = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, shadow = Shadow(Color.Black, blurRadius = 6f)),
        )
    }
}

/** The marks of the local edits that aren't in hand, those only that can be told from each other and from the handles. */
internal fun maskPins(model: PhotoEditorModel, place: MaskPlace, unit: Double): List<Pair<MaskLayer, Vec>> {
    val layers = model.layers
    if (!layers.showsPins) return emptyList()
    val taken = layers.layer?.takeIf { layers.hasHandles }?.let { l -> place.handles(l, unit).map { it.at } }.orEmpty().toMutableList()
    return layers.layers.filter { it.id != layers.layer?.id && it.enabled }.mapNotNull { l ->
        val at = place.math.place(l)?.let(place::screen) ?: return@mapNotNull null
        if (!place.isSeen(at) || taken.any { (it - at).length < 34 * unit }) return@mapNotNull null
        taken += at
        l to at
    }
}

private fun DrawScope.drawOutlines(place: MaskPlace, l: MaskLayer, move: MaskMove, alpha: Float) {
    // A painted mask follows the finger as an outline; the paint itself moves when it is lifted.
    for (o in place.math.outlines(if (move.isNone) l else place.math.placed(l, move), place.corners)) {
        if (o.points.isEmpty()) continue
        val path = Path()
        o.points.forEachIndexed { i, p -> place.screen(p).let { if (i == 0) path.moveTo(it.x.toFloat(), it.y.toFloat()) else path.lineTo(it.x.toFloat(), it.y.toFloat()) } }
        val dash = if (o.dashed) PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 5.dp.toPx())) else null
        val k = alpha * if (o.faint) 0.55f else 1f
        drawPath(path, Color.Black, 0.35f * k, Stroke(3.5f.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round, pathEffect = dash))
        drawPath(path, Color.White, k, Stroke(1.5f.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round, pathEffect = dash))
    }
}

private fun DrawScope.drawHandle(h: MaskPlace.Handle, place: MaskPlace, l: MaskLayer, held: Boolean) {
    val c = h.at.offset()
    val unit = 1.dp.toPx()
    if (held) drawCircle(HeldYellow, 21 * unit, c, style = Stroke(3 * unit))
    drawCircle(Color.Black, 16.5f * unit, c, alpha = 0.35f)
    drawCircle(Color.White, 15 * unit, c)
    val pen = 2 * unit
    fun line(x0: Float, y0: Float, x1: Float, y1: Float) =
        drawLine(Color.Black, c + Offset(x0 * unit, y0 * unit), c + Offset(x1 * unit, y1 * unit), pen, StrokeCap.Round)
    when (h.grip) {
        MaskGrip.All -> {
            line(-6f, 0f, 6f, 0f)
            line(0f, -6f, 0f, 6f)
        }
        MaskGrip.Turn -> {
            drawArc(Color.Black, -60f, 290f, false, c - Offset(6 * unit, 6 * unit), androidx.compose.ui.geometry.Size(12 * unit, 12 * unit), style = Stroke(pen, cap = StrokeCap.Round))
            line(3f, -5.2f, 3f, -9f)
            line(3f, -5.2f, 7f, -5.2f)
        }
        else -> {
            // Two arrowheads along the way the edge goes.
            val from = place.math.ellipse(l)?.let { place.screen(it.centre) } ?: place.math.line(l)?.let { place.screen(if (h.grip == MaskGrip.Start) it.end else it.start) } ?: h.at
            val d = h.at - from
            rotate(Math.toDegrees(atan2(d.y, d.x)).toFloat(), c) {
                line(-3f, -4f, -7f, 0f)
                line(-7f, 0f, -3f, 4f)
                line(3f, -4f, 7f, 0f)
                line(7f, 0f, 3f, 4f)
            }
        }
    }
}
