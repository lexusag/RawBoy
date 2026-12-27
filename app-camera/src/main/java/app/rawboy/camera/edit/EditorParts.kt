package app.rawboy.camera.edit

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.PanelText
import app.rawboy.camera.ui.PlateFill
import app.rawboy.camera.ui.SelectedFill

/** The photo editor's own icons: Material's "layers", "colorize", "visibility" and "visibility_off" (Apache 2.0). */
internal object EditIcons {
    private fun icon(name: String, path: String): ImageVector =
        ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f).addPath(addPathNodes(path), fill = SolidColor(Color.Black)).build()

    val Layers by lazy {
        icon("Layers", "M11.99,18.54l-7.37,-5.73L3,14.07l9,7 9,-7 -1.63,-1.27 -7.38,5.74zM12,16l7.36,-5.73L21,9l-9,-7 -9,7 1.63,1.27L12,16z")
    }
    val Dropper by lazy {
        icon(
            "Dropper",
            "M20.71,5.63l-2.34,-2.34c-0.39,-0.39 -1.02,-0.39 -1.41,0l-3.12,3.12 -1.93,-1.91 -1.41,1.41 1.42,1.42L3,16.25V21h4.75l8.92,-8.92 1.42,1.42 " +
                "1.41,-1.41 -1.92,-1.92 3.12,-3.12c0.4,-0.4 0.4,-1.03 0.01,-1.42zM6.92,19L5,17.08l8.06,-8.06 1.92,1.92L6.92,19z",
        )
    }
    val Eye by lazy {
        icon(
            "Eye",
            "M12,4.5C7,4.5 2.73,7.61 1,12c1.73,4.39 6,7.5 11,7.5s9.27,-3.11 11,-7.5c-1.73,-4.39 -6,-7.5 -11,-7.5zM12,17c-2.76,0 -5,-2.24 -5,-5s2.24,-5 5,-5 " +
                "5,2.24 5,5 -2.24,5 -5,5zM12,9c-1.66,0 -3,1.34 -3,3s1.34,3 3,3 3,-1.34 3,-3 -1.34,-3 -3,-3z",
        )
    }
    val EyeOff by lazy {
        icon(
            "EyeOff",
            "M12,7c2.76,0 5,2.24 5,5 0,0.65 -0.13,1.26 -0.36,1.83l2.92,2.92c1.51,-1.26 2.7,-2.89 3.43,-4.75 -1.73,-4.39 -6,-7.5 -11,-7.5 -1.4,0 -2.74,0.25 " +
                "-3.98,0.7l2.16,2.16C10.74,7.13 11.35,7 12,7zM2,4.27l2.28,2.28 0.46,0.46C3.08,8.3 1.78,10.02 1,12c1.73,4.39 6,7.5 11,7.5 1.55,0 3.03,-0.3 " +
                "4.38,-0.84l0.42,0.42L19.73,22 21,20.73 3.27,3 2,4.27zM7.53,9.8l1.55,1.55c-0.05,0.21 -0.08,0.43 -0.08,0.65 0,1.66 1.34,3 3,3 0.22,0 0.44,-0.03 " +
                "0.65,-0.08l1.55,1.55c-0.67,0.33 -1.41,0.53 -2.2,0.53 -2.76,0 -5,-2.24 -5,-5 0,-0.79 0.2,-1.53 0.53,-2.2zM11.84,9.02l3.15,3.15 0.02,-0.16c0,-1.66 " +
                "-1.34,-3 -3,-3l-0.17,0.01z",
        )
    }
}

/** A value of a row: its name over its number. The picked one is yellow and always in sight, a changed one white. */
@Composable
internal fun DialButton(title: String, value: String, picked: Boolean, changed: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    val color = if (picked) HeldYellow else if (changed) Color.White else PanelNote
    val view = remember { BringIntoViewRequester() }
    LaunchedEffect(picked) { if (picked) view.bringIntoView() }
    Column(
        Modifier
            .bringIntoViewRequester(view)
            .alpha(if (enabled) 1f else 0.5f)
            .clip(RoundedCornerShape(8.dp))
            .selectable(picked, role = Role.Tab, onClick = onClick)
            .heightIn(min = 48.dp)
            .widthIn(min = 56.dp)
            .padding(horizontal = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Text(title, color = color, fontSize = 13.sp, maxLines = 1, fontWeight = if (picked) FontWeight.SemiBold else FontWeight.Normal)
        Text(value, color = color, maxLines = 1, style = TextStyle(fontSize = 12.sp, fontFeatureSettings = "tnum"))
    }
}

/** A button of a row that isn't a value: Auto, More, a way back. [dot]: there are edits behind it. */
@Composable
internal fun PlateButton(text: String, picked: Boolean = false, dot: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    val note = if (dot) tr("Edited") else ""
    Box(
        Modifier
            .padding(horizontal = 4.dp)
            .alpha(if (enabled) 1f else 0.4f)
            .clip(CircleShape)
            .background(if (picked) SelectedFill else PlateFill)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { if (dot) stateDescription = note }
            .heightIn(min = 36.dp)
            .padding(horizontal = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(text, color = if (picked) OnSelected else PanelText, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1)
        if (dot) Box(Modifier.align(Alignment.TopEnd).offset(x = 8.dp, y = 6.dp).size(5.dp).background(HeldYellow, CircleShape))
    }
}

/** A row that scrolls between what stays at its ends. */
@Composable
internal fun DialRow(start: (@Composable () -> Unit)? = null, end: (@Composable () -> Unit)? = null, content: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        start?.invoke()
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically, content = content)
        end?.invoke()
    }
}

/** An icon that is a button; on, it is yellow. */
@Composable
internal fun IconPlate(icon: ImageVector, label: String, on: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    IconButton(onClick, enabled = enabled) {
        Icon(icon, label, tint = (if (on) HeldYellow else Color.White).copy(alpha = if (enabled) 1f else 0.3f), modifier = Modifier.size(22.dp))
    }
}

/** The ruler, with the button of the local edits before it and ↺ after it, which is there only when there is something to take back. */
@Composable
internal fun RulerRow(
    model: PhotoEditorModel,
    scale: RulerScale,
    title: String,
    value: Float,
    home: Float,
    range: ClosedFloatingPointRange<Float>,
    changed: Boolean,
    enabled: Boolean = true,
    onReset: () -> Unit,
    onStart: () -> Unit = model::startTurn,
    onEnd: () -> Unit = model::endTurn,
    end: (@Composable () -> Unit)? = null,
    onTurn: (Float, Boolean) -> Unit,
) {
    Row(Modifier.fillMaxWidth().height(52.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) { if (model.tab == EditTab.ADJUST) LayersButton(model) }
        EditRuler(scale, title, value, home, range, enabled, onStart, onTurn, onEnd, Modifier.weight(1f))
        Box(Modifier.size(48.dp)) {
            if (end != null) end() else if (changed && enabled) IconPlate(Icons.Filled.Refresh, tr("Reset %s", title), onClick = onReset)
        }
    }
}

/** [dial]'s ruler, dimmed for an effect that is in a JPEG's pixels. */
@Composable
internal fun DialRuler(model: PhotoEditorModel, dial: EditDial) {
    val p = model.state?.params ?: return
    val home = model.home
    RulerRow(
        model, dial, tr(dial.title), dial.value(p, home), dial.home(home), dial.range(home), changed = !dial.isHome(p, home),
        enabled = !dial.isBaked(model.bases.baked), onReset = { model.reset(dial) },
    ) { v, stepped -> model.set(dial, v, stepped) }
}

/** Two or three words of which one is on, over the photo. [dot]: there are edits behind it. */
@Composable
internal fun <T> PhotoSwitch(options: List<T>, selected: T, title: (T) -> String, modifier: Modifier = Modifier, dot: (T) -> Boolean = { false }, onPick: (T) -> Unit) {
    Row(modifier.clip(CircleShape).background(NoticeSurface).padding(2.dp)) {
        for (o in options) {
            val on = o == selected
            val note = if (dot(o)) tr("Edited") else ""
            Box(
                Modifier
                    .clip(CircleShape)
                    .background(if (on) SelectedFill else Color.Transparent)
                    .selectable(on, role = Role.Tab) { onPick(o) }
                    .semantics { stateDescription = note }
                    .heightIn(min = 32.dp)
                    .padding(horizontal = 12.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(title(o), color = if (on) OnSelected else Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                if (dot(o)) Box(Modifier.align(Alignment.TopEnd).offset(x = 7.dp, y = 5.dp).size(4.dp).background(if (on) OnSelected else HeldYellow, CircleShape))
            }
        }
    }
}

/** A card over the controls with a title and a way to close it. */
@Composable
internal fun PanelBox(title: String, onClose: () -> Unit, modifier: Modifier = Modifier, action: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.fillMaxWidth().clip(RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp)).background(Color(0xFF1C1C1C))) {
        Row(Modifier.fillMaxWidth().height(48.dp).padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            action?.invoke()
            IconPlate(Icons.Filled.Close, tr("Close"), onClick = onClose)
        }
        content()
    }
}

/** Words on the photo in a dark pill; a button with [onClick]. */
@Composable
internal fun PhotoPill(text: String, modifier: Modifier = Modifier, label: String = text, onClick: (() -> Unit)? = null) {
    Box(
        modifier
            .clip(CircleShape)
            .background(NoticeSurface)
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .semantics { contentDescription = label }
            .heightIn(min = 32.dp)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center,
    ) { Text(text, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Medium) }
}
