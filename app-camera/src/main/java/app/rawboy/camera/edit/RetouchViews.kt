package app.rawboy.camera.edit

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.PanelNote
import app.rawboy.develop.FaceBox
import app.rawboy.develop.HealMode

/** The values of the Retouch tab: a face's or those of all, or a healed spot's. */
@Composable
internal fun RetouchPanel(model: PhotoEditorModel) {
    val retouch = model.retouch
    val heal = retouch.section == RetouchSection.HEAL
    val dial = retouch.dial
    Column {
        DialRow(start = if (heal) null else ({ PlateButton(tr("Auto"), enabled = retouch.canTurn, onClick = retouch::auto) })) {
            for (d in retouch.section.dials) {
                val v = retouch.shown(d)
                DialButton(tr(d.title), v?.let { d.text(it) } ?: tr("Mixed"), d == dial, v != d.home, retouch.canTurn) { retouch.pick(d) }
            }
        }
        val v = retouch.value(dial)
        RulerRow(
            model, dial, tr(dial.title), v, dial.home, RetouchDial.RANGE, changed = retouch.shown(dial) != dial.home, enabled = retouch.canTurn,
            onReset = { retouch.set(dial, dial.home) },
            end = if (heal && retouch.selected != null) ({ IconPlate(Icons.Filled.Delete, tr("Delete spot"), onClick = retouch::delete) }) else null,
        ) { to, _ -> retouch.turn(to) }
    }
}

/** What lies on the photo in the Retouch tab: the faces, the skin that is worked on, the healed spots. Only draws. */
@Composable
internal fun RetouchMarks(model: PhotoEditorModel, place: MaskPlace, sources: Map<String, Pair<Float, Float>>) {
    val retouch = model.retouch
    Canvas(Modifier.fillMaxSize()) {
        if (retouch.showsArea && retouch.section != RetouchSection.HEAL) {
            for ((id, area) in retouch.areas) if (retouch.face == null || retouch.face == id) drawArea(place, area.first, area.second)
        }
        if (retouch.section == RetouchSection.HEAL) {
            drawSpots(retouch, place, sources)
        } else if (!model.turning && (retouch.faces.size > 1 || retouch.adding)) {
            for (f in retouch.faces) drawFrame(place, RetouchEditor.frame(f.place), retouch.face == null || retouch.face == f.id)
        }
    }
}

private fun DrawScope.drawArea(place: MaskPlace, box: FaceBox, tint: android.graphics.Bitmap) {
    // Turned and cut as the photo is: its corners go where the photo's are.
    fun at(x: Double, y: Double) = place.screenOf(x, y)
    val from = floatArrayOf(0f, 0f, tint.width.toFloat(), 0f, tint.width.toFloat(), tint.height.toFloat(), 0f, tint.height.toFloat())
    val x0 = box.x
    val y0 = box.y
    val x1 = box.x + box.width
    val y1 = box.y + box.height
    val to = listOf(at(x0, y0), at(x1, y0), at(x1, y1), at(x0, y1)).flatMap { listOf(it.x.toFloat(), it.y.toFloat()) }.toFloatArray()
    val matrix = android.graphics.Matrix().apply { setPolyToPoly(from, 0, to, 0, 4) }
    drawIntoCanvas { it.nativeCanvas.drawBitmap(tint, matrix, android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG)) }
}

/** The four corners of a frame around a face. */
private fun DrawScope.drawFrame(place: MaskPlace, b: FaceBox, on: Boolean) {
    val c = listOf(b.x to b.y, b.x + b.width to b.y, b.x + b.width to b.y + b.height, b.x to b.y + b.height).map { (x, y) -> place.screenOf(x, y) }
    val path = Path()
    for (i in 0..3) {
        val p = c[i]
        fun toward(o: Vec) = p + (o - p) * 0.22
        val a = toward(c[(i + 3) % 4])
        val z = toward(c[(i + 1) % 4])
        path.moveTo(a.x.toFloat(), a.y.toFloat())
        path.lineTo(p.x.toFloat(), p.y.toFloat())
        path.lineTo(z.x.toFloat(), z.y.toFloat())
    }
    drawPath(path, Color.Black, 0.4f, Stroke(4.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
    drawPath(path, if (on) HeldYellow else Color.White, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
}

private fun DrawScope.drawSpots(retouch: RetouchEditor, place: MaskPlace, sources: Map<String, Pair<Float, Float>>) {
    fun px(v: Vec) = place.screenOf(v.x, v.y).let { Offset(it.x.toFloat(), it.y.toFloat()) }
    fun stroke(points: List<Vec>, width: Float, color: Color, alpha: Float) {
        if (points.size < 2) return drawCircle(color, width / 2, px(points[0]), alpha)
        val path = Path()
        points.forEachIndexed { i, p -> px(p).let { if (i == 0) path.moveTo(it.x, it.y) else path.lineTo(it.x, it.y) } }
        drawPath(path, color, alpha, Stroke(width, cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
    for (s in retouch.spots) {
        val on = s.id == retouch.spot
        val at = px(Vec(s.x.toDouble(), s.y.toDouble()))
        val r = place.radius(s.radius, place.image(Vec(at.x.toDouble(), at.y.toDouble()))).toFloat()
        val color = if (on) HeldYellow else Color.White
        if (s.path.isNotEmpty()) {
            val points = listOf(Vec(s.x.toDouble(), s.y.toDouble())) + s.path.chunked(2).map { Vec(it[0].toDouble(), it[1].toDouble()) }
            stroke(points, 2 * r, color, if (on) 0.3f else 0.18f)
        }
        drawCircle(Color.Black, r, at, 0.35f, Stroke(3.5f.dp.toPx()))
        drawCircle(color, r, at, if (on) 1f else 0.75f, Stroke(1.5f.dp.toPx()))
        // [sources] is read so that the mark comes as soon as the healing has found its place.
        val from = if (on && (s.source != null || s.id in sources)) retouch.source(s)?.let(::px) else null
        if (from != null) {
            drawLine(Color.White, at, from, 1.5f.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 4.dp.toPx())))
            drawCircle(Color.Black, r, from, 0.35f, Stroke(3.5f.dp.toPx()))
            drawCircle(Color.White, r, from, style = Stroke(1.5f.dp.toPx()))
        }
    }
    retouch.stroke.takeIf { it.isNotEmpty() }?.let { points ->
        val at = place.screenOf(points[0].x, points[0].y)
        stroke(points, 2 * place.radius(retouch.brushRadius, place.image(at)).toFloat(), Color.White, 0.45f)
    }
}

/** The switch over the photo, and what is chosen under it: a face, or how a spot is filled. */
@Composable
internal fun RetouchPills(model: PhotoEditorModel, modifier: Modifier) {
    val retouch = model.retouch
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (retouch.noFaces) {
            Column(
                Modifier.clip(RoundedCornerShape(14.dp)).background(NoticeSurface).padding(horizontal = 16.dp, vertical = 10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(tr("No faces found"), color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                Text(tr("If there is one, tap it on the photo. Heal works on any photo."), color = PanelNote, fontSize = 12.sp, textAlign = TextAlign.Center)
            }
        }
        if (retouch.section == RetouchSection.HEAL) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PhotoSwitch(listOf(HealMode.HEAL, HealMode.CLONE), retouch.mode, { tr(if (it == HealMode.HEAL) "Heal" else "Clone") }) { retouch.pickMode(it) }
            }
        } else if (retouch.faces.isNotEmpty() || retouch.noFaces) {
            FaceRow(retouch)
        }
        PhotoSwitch(RetouchSection.entries, retouch.section, { tr(it.title) }, dot = retouch::isEdited) { retouch.show(it) }
    }
}

@Composable
private fun FaceRow(retouch: RetouchEditor) {
    Row(Modifier.clip(CircleShape).background(NoticeSurface).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        if (retouch.faces.size > 1) PlateButton(tr("All"), picked = retouch.face == null) { retouch.pickFace(null) }
        for ((i, f) in retouch.faces.withIndex()) {
            val on = retouch.face == f.id
            val name = tr("Face %s", i + 1)
            val note = if (retouch.hasOwn(f.id)) tr("Edited") else ""
            Box(
                Modifier
                    .padding(horizontal = 4.dp)
                    .heightIn(min = 44.dp)
                    .selectable(on, role = Role.RadioButton) { retouch.tappedFace(f.id) }
                    .semantics {
                        contentDescription = name
                        stateDescription = note
                    },
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.size(34.dp).clip(CircleShape).background(Color(0xFF404040)).border(2.dp, if (on) HeldYellow else Color.Transparent, CircleShape)) {
                    retouch.thumbs[f.id]?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize().padding(2.dp).clip(CircleShape), contentScale = ContentScale.Crop) }
                }
                if (note.isNotEmpty()) Box(Modifier.align(Alignment.TopEnd).padding(top = 5.dp).size(6.dp).background(Color.White, CircleShape))
            }
        }
        IconPlate(Icons.Filled.Add, tr("Add a face"), on = retouch.adding, onClick = retouch::toggleAdding)
        if (retouch.faces.isNotEmpty()) IconPlate(if (retouch.showsArea) EditIcons.EyeOff else EditIcons.Eye, tr("Show the skin area"), on = retouch.showsArea, onClick = retouch::toggleArea)
    }
}
