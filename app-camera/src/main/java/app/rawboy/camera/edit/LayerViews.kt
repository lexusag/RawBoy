package app.rawboy.camera.edit

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.CameraAccent
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeWarning
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PanelLine
import app.rawboy.camera.ui.PanelNote
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.Masks

/** Opens the local edits; yellow while one is in hand, else with their number. */
@Composable
internal fun LayersButton(model: PhotoEditorModel) {
    val layers = model.layers
    val count = layers.layers.size
    val on = !layers.onPhoto || layers.movingAll
    val label = tr("Local edits")
    val state = if (count > 0) count.toString() else ""
    IconButton(layers::tapButton) {
        Icon(EditIcons.Layers, null, tint = if (on) HeldYellow else Color.White, modifier = Modifier.size(24.dp).semantics {
            contentDescription = label
            stateDescription = state
        })
        if (!on && count > 0) {
            Box(Modifier.offset(10.dp, (-10).dp).size(16.dp).background(HeldYellow, CircleShape), contentAlignment = Alignment.Center) {
                Text(state, color = OnSelected, fontSize = 10.sp, fontWeight = FontWeight.Bold)
            }
        }
    }
}

/** The values of the local edit in hand, or of its mask. */
@Composable
internal fun LayerControls(model: PhotoEditorModel) {
    val layers = model.layers
    val layer = layers.layer ?: return
    val dial = layers.dial
    Column {
        DialRow(
            start = if (layers.brushing && LayerKind.of(layer) != LayerKind.BRUSH) ({ PlateButton("‹ " + tr("Mask")) { layers.brush(false) } }) else null,
            end = {
                when {
                    !layers.onMask -> PlateButton(tr("Curve") + " ›", dot = model.tone.isEdited) { model.tone.show(LightSection.CURVE) }
                    !layers.paints -> {
                        PlateButton(tr("Invert"), picked = layer.invert) { layers.invert(layer.id) }
                        PlateButton(tr("Brush") + " ›") { layers.brush(true) }
                    }
                    else -> Unit
                }
            },
        ) {
            if (layers.paints) {
                PlateButton(tr("Paint"), picked = !layers.tip.erase) { layers.erase(false) }
                PlateButton(tr("Erase"), picked = layers.tip.erase) { layers.erase(true) }
            }
            for (d in layers.shownDials) {
                val v = layers.value(d)
                DialButton(tr(layers.title(d)), d.text(v), d == dial, v != layers.home(d)) { layers.pick(d) }
            }
            if (layers.paints) DialButton(tr("Auto edge"), if (layers.tip.auto) tr("On") else tr("Off"), false, layers.tip.auto) { layers.toggleAuto() }
        }
        val v = layers.value(dial)
        RulerRow(
            model, dial, tr(layers.title(dial)), v, layers.home(dial), layers.range(dial), changed = v != layers.home(dial),
            onReset = { layers.reset(dial) }, onStart = layers::startDial, onEnd = layers::endDial, onTurn = layers::turn,
        )
    }
}

/** In place of the values while all the masks are moved. */
@Composable
internal fun MoveMasksControls(model: PhotoEditorModel) {
    val layers = model.layers
    Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(tr("Move local edits"), color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        Text(tr("Pinch to resize, twist to rotate"), color = PanelNote, fontSize = 13.sp)
        Row(Modifier.padding(top = 8.dp)) {
            PlateButton(tr("Reset place"), enabled = layers.isMoved, onClick = layers::resetPlace)
            PlateButton(tr("Done"), picked = true, onClick = layers::doneMoving)
        }
    }
}

/** What is over the photo's top while a local edit is in hand: its name, and whether its values or its mask are turned. */
@Composable
internal fun LayerHead(model: PhotoEditorModel, modifier: Modifier) {
    val layers = model.layers
    val layer = layers.layer ?: return
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        val close = tr("Back to the whole photo")
        Row(
            Modifier.clip(CircleShape).background(HeldYellow).clickable(role = Role.Button, onClickLabel = close) { layers.leave() }.heightIn(min = 36.dp).padding(start = 14.dp, end = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(layer.name, color = OnSelected, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(end = 6.dp))
            Icon(Icons.Filled.Close, close, tint = OnSelected, modifier = Modifier.size(16.dp))
        }
        PhotoSwitch(listOf(false, true), layers.maskPart, { tr(if (it) "Mask" else "Adjust") }) { layers.showMask(it) }
    }
}

/** What to change?: the ways to a new local edit. */
@Composable
internal fun AddLayerPanel(model: PhotoEditorModel, modifier: Modifier) {
    val layers = model.layers
    PanelBox(tr("What to change?"), { layers.open(null) }, modifier, action = {
        Text(tr("%s of %s", layers.layers.size, Masks.MAX_LAYERS), color = PanelNote, fontSize = 13.sp)
    }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
            WayRow(tr("A face"), tr("A soft circle around the face"), busy = layers.findingFace) { layers.addFace() }
            for (w in LayerWay.entries) WayRow(tr(w.title), tr(w.hint)) { layers.add(w) }
        }
    }
}

@Composable
private fun WayRow(title: String, hint: String, busy: Boolean = false, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(enabled = !busy, role = Role.Button, onClick = onClick).heightIn(min = 52.dp).padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, color = Color.White, fontSize = 15.sp)
            Text(hint, color = PanelNote, fontSize = 12.sp)
        }
        if (busy) CircularProgressIndicator(Modifier.size(20.dp), color = CameraAccent, strokeWidth = 2.dp)
    }
}

/** The local edits, the newest on top, and the whole photo under them. */
@Composable
internal fun LayerListPanel(model: PhotoEditorModel, modifier: Modifier) {
    val layers = model.layers
    var renaming by remember { mutableStateOf<MaskLayer?>(null) }
    PanelBox(tr("Local edits"), { layers.open(null) }, modifier, action = {
        if (layers.canMoveAll) PlateButton(tr("Move all"), onClick = layers::moveAll)
        IconPlate(Icons.Filled.Add, tr("Add a local edit")) { layers.open(LayerEditor.Panel.ADD) }
    }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
            if (layers.layers.isEmpty()) {
                Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                    Text(tr("No local edits yet"), color = Color.White, fontSize = 15.sp)
                    Text(tr("Tap + to change only a part of the photo: the sky, a face, a spot."), color = PanelNote, fontSize = 13.sp)
                }
            }
            for (l in layers.layers.asReversed()) LayerRow(model, l) { renaming = l }
            Box(Modifier.padding(horizontal = 16.dp).fillMaxWidth().heightIn(min = 1.dp).background(PanelLine))
            Row(
                Modifier.fillMaxWidth().clickable(role = Role.Button) {
                    layers.leave()
                    layers.open(null)
                }.heightIn(min = 52.dp).padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) { Text(tr("Whole photo"), color = if (layers.onPhoto) HeldYellow else Color.White, fontSize = 15.sp) }
        }
    }
    renaming?.let { l ->
        NameDialog(tr("Rename"), l.name, { renaming = null }) {
            renaming = null
            layers.rename(l.id, it)
        }
    }
}

@Composable
private fun LayerRow(model: PhotoEditorModel, l: MaskLayer, onRename: () -> Unit) {
    val layers = model.layers
    val all = layers.layers
    var menu by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button) { layers.edit(l.id) }.heightIn(min = 52.dp).padding(start = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconPlate(if (l.enabled) EditIcons.Eye else EditIcons.EyeOff, tr(if (l.enabled) "Hide" else "Show")) { layers.toggle(l.id) }
        Text(
            l.name, color = if (l.id == layers.layer?.id) HeldYellow else Color.White, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false).alpha(if (l.enabled) 1f else 0.5f),
        )
        if (l.id in layers.unchecked) {
            Text(tr("Check"), color = NoticeWarning, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 8.dp))
        }
        Spacer(Modifier.weight(1f))
        Box {
            IconPlate(Icons.Filled.MoreVert, tr("More")) { menu = true }
            DropdownMenu(menu, { menu = false }) {
                @Composable
                fun entry(title: String, enabled: Boolean = true, what: () -> Unit) = DropdownMenuItem({ Text(title) }, enabled = enabled, onClick = {
                    menu = false
                    what()
                })
                val at = all.indexOfFirst { it.id == l.id }
                entry(tr("Edit mask")) { layers.edit(l.id, mask = true) }
                entry(tr("Invert mask")) { layers.invert(l.id) }
                entry(tr("Rename"), what = onRename)
                entry(tr("Duplicate"), all.size < Masks.MAX_LAYERS) { layers.duplicate(l.id) }
                entry(tr("Copy")) { model.copy(l) }
                if (at < all.size - 1) entry(tr("Move up")) { layers.move(l.id, true) }
                if (at > 0) entry(tr("Move down")) { layers.move(l.id, false) }
                entry(tr("Reset adjustments"), !l.adjust.isZero) { layers.resetAdjustments(l.id) }
                entry(tr("Delete")) { layers.delete(l.id) }
            }
        }
    }
}

/** Asks for a name; an empty one can't be saved unless [blankOk]. */
@Composable
internal fun NameDialog(title: String, start: String, onDismiss: () -> Unit, blankOk: Boolean = false, onDone: (String) -> Unit) {
    var name by remember { mutableStateOf(start) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(name, { name = it }, singleLine = true, label = { Text(tr("Name")) }, modifier = Modifier.width(280.dp)) },
        confirmButton = { TextButton({ onDone(name.trim()) }, enabled = blankOk || name.isNotBlank()) { Text(tr("Save")) } },
        dismissButton = { TextButton(onDismiss) { Text(tr("Cancel")) } },
        shape = RoundedCornerShape(20.dp),
    )
}
