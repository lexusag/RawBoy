package app.rawboy.camera.edit

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.gallery.GalleryStore
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.CameraAccent
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.SelectedFill
import app.rawboy.view.EditHistory
import app.rawboy.view.RedoIcon
import app.rawboy.view.UndoIcon
import kotlinx.coroutines.delay

/** Around the photo, as in the gallery. */
private val EditorBg = Color(0xFF121212)
private val BAR = 52.dp

/** Three rows and the tabs, the same height for every tab: the photo doesn't move when one is picked. */
private val PANEL = 212.dp

/** The other photos, under the one that is open. */
private val STRIP = 52.dp
private val PANEL_MAX = 360.dp
private val SIDE_PANEL = 340.dp
private const val MESSAGE_MS = 2500L

/**
 * Gallery › Edit: the photo with its look, light and crop to turn by hand, saved as it goes (port of iOS `PhotoEditorView`).
 * The original file is never written to. [onEditInRawBoy]: RawBoy is installed and can take the photo; null without it.
 */
@Composable
internal fun PhotoEditorScreen(
    /** The photos of the gallery as it shows them now; a swipe goes from one to the next. */
    items: List<GalleryItemGroup>,
    item: GalleryItemGroup,
    onItem: (GalleryItemGroup) -> Unit,
    store: GalleryStore,
    settings: CameraSettings,
    onExported: (android.net.Uri) -> Unit,
    onEditInRawBoy: (() -> Unit)?,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val histories = remember { HashMap<String, EditHistory<EditState>>() }
    val model = remember(item.id) {
        PhotoEditorModel(context.applicationContext, item, settings, histories.getOrPut(item.id) { EditHistory() }, onExported)
    }
    val at = items.indexOfFirst { it.id == item.id }
    fun step(by: Int) {
        if (model.canLeave) items.getOrNull(at + by)?.let(onItem)
    }
    DisposableEffect(model) { onDispose { model.close() } }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { model.saveNow() }

    // Leaving in the middle of a copy would leave half a file.
    BackHandler {
        when {
            model.exporting != null -> Unit
            !model.back() -> onClose()
        }
    }
    LaunchedEffect(model.message) {
        if (model.message != null) {
            delay(MESSAGE_MS)
            model.message = null
        }
    }

    // The camera's own touches wait under this screen.
    Box(Modifier.fillMaxSize().background(EditorBg).pointerInput(Unit) { detectTapGestures {} }) {
        BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
            val wide = maxWidth > maxHeight
            // One place in the tree for the photo: its GL view survives a turn of the phone.
            EditorPhoto(
                model,
                Modifier.fillMaxSize().padding(top = BAR, bottom = if (wide) STRIP else PANEL + STRIP, end = if (wide) SIDE_PANEL else 0.dp),
                onSwipe = ::step,
            ) { WaitingPhoto(store, item) }
            Filmstrip(
                store, items, item, Modifier.align(Alignment.BottomStart).padding(bottom = if (wide) 0.dp else PANEL, end = if (wide) SIDE_PANEL else 0.dp).height(STRIP),
            ) { if (model.canLeave) onItem(it) }
            EditorBar(
                model, onEditInRawBoy,
                { if (model.exporting == null) onClose() }, Modifier.align(Alignment.TopCenter),
            )
            val panel = if (wide) {
                Modifier.align(Alignment.BottomEnd).padding(top = BAR).width(SIDE_PANEL)
            } else {
                Modifier.align(Alignment.BottomCenter).fillMaxWidth()
            }
            Column(panel.height(PANEL)) {
                if (model.state != null) {
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        when (model.tab) {
                            EditTab.LOOK -> LookPanel(model)
                            EditTab.ADJUST -> AdjustPanel(model)
                            EditTab.RETOUCH -> RetouchPanel(model)
                            EditTab.CROP -> CropPanel(model)
                        }
                    }
                    if (!model.layers.movingAll) EditorTabs(model)
                }
            }
            val over = if (wide) Modifier.align(Alignment.BottomEnd).width(SIDE_PANEL) else Modifier.align(Alignment.BottomCenter)
            // Over the photo's lower part and the controls: a list needs more room than they have.
            when (model.layers.panel) {
                LayerEditor.Panel.LIST -> LayerListPanel(model, over.heightIn(min = PANEL, max = PANEL_MAX))
                LayerEditor.Panel.ADD -> AddLayerPanel(model, over.heightIn(min = PANEL, max = PANEL_MAX))
                LayerEditor.Panel.PRESETS -> PresetsPanel(model, over.heightIn(min = PANEL))
                null -> Unit
            }
        }
        model.exporting?.let { done ->
            // Nothing is changed while a copy is made of it.
            Box(Modifier.fillMaxSize().background(Color(0x80000000)).pointerInput(Unit) { detectTapGestures {} }, contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    CircularProgressIndicator(progress = { done }, color = CameraAccent)
                    Text(tr("Exporting…"), color = Color.White, fontSize = 14.sp)
                }
            }
        }
    }
}

// ---- The bar ----

@Composable
private fun EditorBar(
    model: PhotoEditorModel,
    onEditInRawBoy: (() -> Unit)?,
    onClose: () -> Unit,
    modifier: Modifier,
) {
    val ready = model.state != null
    Row(modifier.fillMaxWidth().height(BAR).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClose) { Icon(Icons.Filled.Close, tr("Close"), tint = Color.White) }
        Spacer(Modifier.weight(1f))
        BarButton(UndoIcon, tr("Undo"), model.canUndo, model::undo)
        BarButton(RedoIcon, tr("Redo"), model.canRedo, model::redo)
        Spacer(Modifier.weight(1f))
        var menu by remember { mutableStateOf(false) }
        Box {
            BarButton(Icons.Filled.MoreVert, tr("More"), ready) { menu = true }
            DropdownMenu(menu, { menu = false }) {
                @Composable
                fun entry(title: String, enabled: Boolean, what: () -> Unit) = DropdownMenuItem({ Text(title) }, enabled = enabled, onClick = {
                    menu = false
                    what()
                })
                entry(tr("Copy edits"), ready && model.isEdited, model::copy)
                entry(tr("Paste edits"), ready && EditClipboard.edits != null, model::paste)
                entry(tr("Presets…"), ready && !model.layers.movingAll, model.layers::openPresets)
                DropdownMenuItem(
                    { Text(if (model.showHistogram) tr("Hide histogram") else tr("Show histogram")) },
                    onClick = {
                        menu = false
                        model.showHistogram = !model.showHistogram
                    },
                )
                DropdownMenuItem(
                    { Text(tr("Revert to original")) },
                    enabled = ready && model.isEdited,
                    onClick = {
                        menu = false
                        model.revert()
                    },
                )
                if (onEditInRawBoy != null) {
                    DropdownMenuItem(
                        { Text(tr("Open the original in RawBoy")) },
                        onClick = {
                            menu = false
                            onEditInRawBoy()
                        },
                    )
                }
            }
        }
        Box(
            Modifier
                .padding(end = 8.dp)
                .alpha(if (ready) 1f else 0.35f)
                .clip(CircleShape)
                .background(SelectedFill)
                .clickable(enabled = ready && model.exporting == null, role = Role.Button) { model.export() }
                .heightIn(min = 36.dp)
                .padding(horizontal = 16.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(tr("Export"), color = OnSelected, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun BarButton(icon: ImageVector, label: String, enabled: Boolean, onClick: () -> Unit) {
    IconButton(onClick, enabled = enabled) { Icon(icon, label, tint = Color.White.copy(alpha = if (enabled) 1f else 0.3f)) }
}

// ---- The tabs ----

@Composable
private fun EditorTabs(model: PhotoEditorModel) {
    val tab = model.tab
    Row(Modifier.fillMaxWidth().height(48.dp), horizontalArrangement = Arrangement.Center) {
        for (t in EditTab.entries) {
            val name = when (t) {
                EditTab.LOOK -> tr("Look")
                EditTab.ADJUST -> tr("Adjust")
                EditTab.RETOUCH -> tr("Retouch")
                EditTab.CROP -> tr("Crop")
            }
            val edited = model.isEdited(t)
            val note = if (edited) tr("Edited") else ""
            Column(
                Modifier
                    .fillMaxHeight()
                    .weight(1f, fill = false)
                    .widthIn(min = 84.dp)
                    .selectable(t == tab, role = Role.Tab) { model.pick(t) }
                    .semantics { stateDescription = note },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Text(name, color = if (t == tab) Color.White else PanelNote, fontSize = 14.sp, fontWeight = if (t == tab) FontWeight.SemiBold else FontWeight.Normal)
                Box(Modifier.padding(top = 3.dp).size(5.dp).background(if (edited) HeldYellow else Color.Transparent, CircleShape))
            }
        }
    }
}
