package app.rawboy.camera.edit

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.SelectedFill
import app.rawboy.develop.LevelsSetting
import app.rawboy.develop.ToneChannel
import app.rawboy.develop.ToneCurves
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** How the channels of Levels and Curve look and what they are called (iOS `ToneStyle`). */
private val ToneChannel.color: Color
    get() = when (this) {
        ToneChannel.RED -> Color(0xFFFF5959)
        ToneChannel.GREEN -> Color(0xFF59D46B)
        ToneChannel.BLUE -> Color(0xFF5B9BFF)
        else -> Color.White
    }

private val ToneChannel.short: String
    get() = when (this) {
        ToneChannel.RGB -> "RGB"
        ToneChannel.LUMA -> "L"
        ToneChannel.LAB_A -> "a"
        ToneChannel.LAB_B -> "b"
        ToneChannel.RED -> "R"
        ToneChannel.GREEN -> "G"
        ToneChannel.BLUE -> "B"
    }

private fun spoken(c: ToneChannel): String = when (c) {
    ToneChannel.RGB -> "RGB"
    ToneChannel.LUMA -> tr("Lightness")
    ToneChannel.LAB_A -> tr("Green to magenta")
    ToneChannel.LAB_B -> tr("Blue to yellow")
    ToneChannel.RED -> tr("Red")
    ToneChannel.GREEN -> tr("Green")
    ToneChannel.BLUE -> tr("Blue")
}

/** Where the graph lies over the lower part of the photo, in pixels of the view; fingers and drawing agree on it. */
internal object ToneGraphPlace {
    private const val SIDE = 16f
    private const val MAX_WIDTH = 480f

    /** Around it, for the points on its edges, dp. */
    const val MARGIN = 22f

    /** The strips over and under the histogram of Levels, where the handles stand, dp. */
    const val TOP = 26f
    const val BOTTOM = 32f

    fun rect(section: LightSection, width: Float, height: Float, unit: Float): Rect {
        val h = min((if (section == LightSection.CURVE) 172f else 150f) * unit, height * 0.6f)
        val w = min(width - 2 * SIDE * unit, MAX_WIDTH * unit)
        val left = (width - w) / 2
        val bottom = height - SIDE * unit
        return Rect(left, bottom - h, left + w, bottom)
    }
}

/** The channels of Levels or of the curve, with the dropper or Auto and Reset, and the ruler under them. */
@Composable
internal fun ToneControls(model: PhotoEditorModel) {
    val tone = model.tone
    val curve = tone.section == LightSection.CURVE
    // What goes in is set by moving the point: only what comes out of the curve is on the ruler here.
    LaunchedEffect(tone.section) { if (curve) tone.pick(ToneDial.OUTPUT) }
    Column {
        DialRow(
            start = {
                PlateButton("‹ " + tr(if (tone.inFinish) "Tone" else "Adjust")) {
                    tone.show(LightSection.BASIC)
                    model.showMain()
                }
            },
            end = {
                if (curve) {
                    IconPlate(EditIcons.Dropper, tr("Pick a tone in the photo"), on = tone.picking) { tone.picking = !tone.picking }
                } else if (model.layers.onPhoto) {
                    PlateButton(tr("Auto")) { tone.auto() }
                }
                IconPlate(Icons.Filled.Refresh, tr("Reset"), enabled = tone.canReset) { tone.resetChannel() }
            },
        ) { for (c in tone.channels) ChannelButton(tone, c) }
        val d = tone.dial
        RulerRow(
            model, tone.scale, tr(d.title), tone.value(d), tone.home(d), tone.range, changed = !tone.isHome(d), enabled = !tone.stuck,
            onReset = { tone.reset(d) },
            end = if (curve && tone.canRemove) ({ IconPlate(Icons.Filled.Delete, tr("Remove point"), onClick = tone::removePoint) }) else null,
            onTurn = tone::turn,
        )
    }
}

@Composable
private fun ChannelButton(tone: ToneEditor, c: ToneChannel) {
    val on = c == tone.channel
    val edited = tone.isEdited(c)
    val name = spoken(c)
    val note = if (edited) tr("Edited") else ""
    Box(
        Modifier
            .clip(CircleShape)
            .background(if (on) SelectedFill else Color.Transparent)
            .selectable(on, role = Role.Tab) { tone.pick(c) }
            .semantics {
                contentDescription = name
                stateDescription = note
            }
            .heightIn(min = 40.dp)
            .widthIn(min = 40.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(c.short, color = if (on) OnSelected else c.color, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        if (edited) Box(Modifier.align(Alignment.TopCenter).offset(y = 5.dp).size(4.dp).background(if (on) OnSelected else Color.White, CircleShape))
    }
}

/** Levels or the curve over the photo's lower part. Only draws; the photo's own gestures move it ([editorTouches]). */
@Composable
internal fun ToneGraph(model: PhotoEditorModel, width: Int, height: Int) {
    val tone = model.tone
    val density = LocalDensity.current
    val unit = density.density
    val curve = tone.section == LightSection.CURVE
    val g = ToneGraphPlace.rect(tone.section, width.toFloat(), height.toFloat(), unit)
    val said = if (curve) {
        "${tr("Point %s of %s", tone.point + 1, tone.points.size)}, ${tr("Input")} ${tone.text(ToneDial.INPUT)}, ${tr("Output")} ${tone.text(ToneDial.OUTPUT)}"
    } else {
        "${tr(tone.dial.title)} ${tone.text(tone.dial)}"
    }
    val name = tr(if (curve) "Curve" else "Levels")
    val actions = if (!curve) emptyList() else buildList {
        fun action(label: String, what: () -> Unit) = add(CustomAccessibilityAction(label) { what(); true })
        action(tr("Next point")) { tone.pickPoint(true) }
        action(tr("Previous point")) { tone.pickPoint(false) }
        action(tr("Add point"), tone::addPoint)
        if (tone.grey != null) action(tr(if (tone.greyLocked) "Unlock grey" else "Lock grey")) { if (tone.greyLocked) tone.unlockGrey() else tone.lockGrey() }
    }
    val bins = tone.histogram?.let { tone.window.bins(it[tone.channel]) }
    Canvas(
        Modifier.fillMaxSize().semantics {
            contentDescription = name
            stateDescription = said
            customActions = actions
        },
    ) {
        val faint = if (tone.touching) 0.4f else 1f
        drawRoundRect(Color.Black.copy(alpha = 0.4f), g.topLeft, g.size, CornerRadius(8 * unit))
        val inside = if (curve) g else Rect(g.left, g.top + ToneGraphPlace.TOP * unit, g.right, g.bottom - ToneGraphPlace.BOTTOM * unit)
        bins?.let { drawPath(histogramPath(it, inside), Color(0xFFEDEDED), alpha = 0.38f * faint) }
        if (curve) drawCurve(tone, g, unit, faint) else drawLevels(tone, g, unit)
    }
    if (curve) Box(Modifier.fillMaxSize()) {
        tone.grey?.takeIf { tone.window.shows(tone.points[it].y) }?.let { i ->
            val p = tone.points[i]
            val x = g.left + tone.window.seen(p.x) * g.width
            val y = g.bottom - tone.window.seen(p.y) * g.height
            val half = with(density) { 6.dp.roundToPx() }
            if (tone.greyLocked) {
                Icon(Icons.Filled.Lock, null, Modifier.offset { IntOffset(x.roundToInt() - half, y.roundToInt() - half) }.size(12.dp), tint = Color.White)
            }
        }
    }
    if (model.turning) Box(Modifier.fillMaxSize()) { ToneTag(tone, g, unit) }
}

/** How much the graph of a or b is enlarged; a tap shows the whole range, or grey's surroundings again. */
@Composable
internal fun ZoomPill(tone: ToneEditor, width: Int, height: Int) {
    if (tone.section != LightSection.CURVE || !tone.channel.isColor || tone.picking) return
    val unit = LocalDensity.current.density
    val g = ToneGraphPlace.rect(tone.section, width.toFloat(), height.toFloat(), unit)
    Box(Modifier.fillMaxSize()) {
        PhotoPill(
            if (tone.wholeRange) "1×" else "2.5×", Modifier.offset { IntOffset((g.left + 12 * unit).roundToInt(), (g.top + 8 * unit).roundToInt()) },
            label = tr("Magnification"), onClick = tone::toggleRange,
        )
    }
}

/** What is being turned, beside its handle: the ruler is far from it, and shows only one of a point's two numbers. */
@Composable
private fun ToneTag(tone: ToneEditor, g: Rect, unit: Float) {
    val curve = tone.section == LightSection.CURVE
    val d = tone.dial
    val upper = !curve && (d == ToneDial.OUT_BLACK || d == ToneDial.OUT_WHITE)
    val x: Float
    val y: Float
    if (curve) {
        val p = tone.points[tone.point]
        x = g.left + tone.window.seen(p.x) * g.width
        y = g.bottom - tone.window.seen(p.y) * g.height
    } else {
        val l = tone.levels
        x = g.left + (if (d == ToneDial.MID) l.middle else d.value(l)) / 255f * g.width
        y = if (upper) g.top + ToneGraphPlace.TOP * unit else g.bottom - ToneGraphPlace.BOTTOM * unit
    }
    val below = upper || curve && y - g.top < 44 * unit
    val width = 110 * unit
    Box(
        Modifier.width(110.dp).offset { IntOffset((x - width / 2).coerceIn(g.left, g.right - width).roundToInt(), (if (below) y + 14 * unit else y - 48 * unit).roundToInt()) },
        contentAlignment = Alignment.Center,
    ) { PhotoPill(if (curve) "${tone.text(ToneDial.INPUT)} → ${tone.text(ToneDial.OUTPUT)}" else "${tr(d.title)} ${tone.text(d)}") }
}

private fun histogramPath(bins: IntArray, r: Rect): Path {
    val path = Path()
    if (bins.size < 3) return path
    // Clipped black or white would flatten all the rest.
    val sorted = bins.copyOfRange(1, bins.size - 1).sorted()
    val top = max(sorted[sorted.size * 97 / 100], 1) * 1.6f
    path.moveTo(r.left, r.bottom)
    for (i in bins.indices) {
        // A mean of three: an 8-bit picture stretched by a look has gaps.
        val near = max(i - 1, 0)..min(i + 1, bins.size - 1)
        val v = near.sumOf { bins[it] }.toFloat() / near.count()
        path.lineTo(r.left + r.width * i / (bins.size - 1), r.bottom - min(v / top, 1f) * r.height)
    }
    path.lineTo(r.right, r.bottom)
    path.close()
    return path
}

private fun DrawScope.drawCurve(tone: ToneEditor, g: Rect, unit: Float, faint: Float) {
    val w = tone.window
    val points = tone.points
    fun at(x: Float, y: Float) = Offset(g.left + w.seen(x) * g.width, g.bottom - w.seen(y) * g.height)
    if (tone.channel.isColor) drawColors(tone.channel == ToneChannel.LAB_A, g, unit)
    for (i in 1..3) {
        val x = g.left + g.width * i / 4
        val y = g.top + g.height * i / 4
        drawLine(Color.White, Offset(x, g.top), Offset(x, g.bottom), unit, alpha = 0.3f * faint)
        drawLine(Color.White, Offset(g.left, y), Offset(g.right, y), unit, alpha = 0.3f * faint)
    }
    drawLine(Color.White, g.bottomLeft, g.topRight, unit, alpha = 0.45f)
    val line = Path()
    for (i in 0..LINE_STEPS) {
        val x = w.at(i / LINE_STEPS.toFloat())
        at(x, ToneCurves.evaluate(points, x)).let { if (i == 0) line.moveTo(it.x, it.y) else line.lineTo(it.x, it.y) }
    }
    clipRect(g.left - 2 * unit, g.top - 2 * unit, g.right + 2 * unit, g.bottom + 2 * unit) {
        drawPath(line, Color.Black, 0.55f, Stroke(4 * unit, join = StrokeJoin.Round))
        drawPath(line, tone.channel.color, style = Stroke(2 * unit, join = StrokeJoin.Round))
    }
    val grey = tone.grey
    for ((i, p) in points.withIndex()) {
        if (!w.shows(p.x) || !w.shows(p.y)) continue
        val c = at(p.x, p.y)
        val r = (if (i == grey) 12 else if (i == tone.point) 9 else 6) * unit
        drawCircle(if (i == grey && tone.greyLocked) Color(0xFF333333) else if (i == tone.point) HeldYellow else Color.White, r, c)
        drawCircle(Color.Black, r, c, style = Stroke(1.5f * unit))
    }
}

/** What a or b is at each edge: along the bottom what goes in, up the side what comes out. */
private fun DrawScope.drawColors(a: Boolean, g: Rect, unit: Float) {
    val low = if (a) Color(0xFF17B887) else Color(0xFF5487ED)
    val high = if (a) Color(0xFFEB5CAB) else Color(0xFFF2C438)
    val bar = 6 * unit
    drawRect(Brush.verticalGradient(listOf(high, Color(0xFFA1A1A1), low), g.top, g.bottom), g.topLeft, Size(bar, g.height))
    drawRect(Brush.horizontalGradient(listOf(low, Color(0xFFA1A1A1), high), g.left, g.right), Offset(g.left, g.bottom - bar), Size(g.width, bar))
}

private fun DrawScope.drawLevels(tone: ToneEditor, g: Rect, unit: Float) {
    val l: LevelsSetting = tone.levels
    val top = g.top + ToneGraphPlace.TOP * unit
    val bottom = g.bottom - ToneGraphPlace.BOTTOM * unit
    fun x(v: Float) = g.left + v / 255f * g.width
    fun line(a: Offset, b: Offset, alpha: Float) = drawLine(Color.White, a, b, unit, alpha = alpha)
    line(Offset(g.left, top), Offset(g.right, top), 0.45f)
    line(Offset(g.left, bottom), Offset(g.right, bottom), 0.45f)
    line(Offset(x(l.outBlack), top), Offset(x(l.black), bottom), 0.8f)
    line(Offset(x(l.outWhite), top), Offset(x(l.white), bottom), 0.8f)
    fun handle(d: ToneDial, at: Float, up: Boolean, fill: Color) {
        val tip = if (up) bottom + 4 * unit else top - 4 * unit
        val base = if (up) tip + 14 * unit else tip - 14 * unit
        val shape = Path().apply {
            moveTo(x(at), tip)
            lineTo(x(at) + 8 * unit, base)
            lineTo(x(at) - 8 * unit, base)
            close()
        }
        drawPath(shape, if (d == tone.dial) HeldYellow else fill)
        drawPath(shape, if (fill == Color.Black) Color.White else Color.Black, style = Stroke(1.5f * unit, join = StrokeJoin.Round))
    }
    handle(ToneDial.OUT_BLACK, l.outBlack, false, Color.Black)
    handle(ToneDial.OUT_WHITE, l.outWhite, false, Color.White)
    handle(ToneDial.BLACK, l.black, true, Color.Black)
    handle(ToneDial.MID, l.middle, true, Color.Gray)
    handle(ToneDial.WHITE, l.white, true, Color.White)
}

private const val LINE_STEPS = 96

/** The switches over the graph: the curves of RGB or Lab, and Curve or Levels. In Look, over a finished picture, there is the curve alone. */
@Composable
internal fun ToneSwitches(model: PhotoEditorModel, width: Int, height: Int) {
    val tone = model.tone
    val unit = LocalDensity.current.density
    val g = ToneGraphPlace.rect(tone.section, width.toFloat(), height.toFloat(), unit)
    Box(Modifier.fillMaxSize()) {
        Row(
            Modifier.offset { IntOffset(g.left.roundToInt(), (g.top - 48 * unit).roundToInt()) }.width((g.width / unit).dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (tone.section == LightSection.CURVE) PhotoSwitch(listOf(false, true), tone.lab, { if (it) "Lab" else "RGB" }, dot = tone::hasCurves) { tone.show(lab = it) }
            Box(Modifier.weight(1f))
            if (!tone.inFinish) {
                PhotoSwitch(listOf(LightSection.CURVE, LightSection.LEVELS), tone.section, { tr(if (it == LightSection.CURVE) "Curve" else "Levels") }, dot = tone::isEdited) { tone.show(it) }
            }
        }
    }
}
