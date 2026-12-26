package app.rawboy.camera.edit

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.gallery.GalleryStore
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PlateFill
import app.rawboy.camera.ui.SelectedFill
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The user's presets over the controls, after "Save new". A tap puts one on, holding it renames or deletes. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun PresetsPanel(model: PhotoEditorModel, modifier: Modifier) {
    val presets by model.presets.presets.collectAsStateWithLifecycle()
    val on = remember(presets, model.state) { model.presetOn(presets) }
    var saving by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<EditPreset?>(null) }
    PanelBox(tr("Presets"), { model.layers.open(null) }, modifier) {
        LazyRow(Modifier.fillMaxWidth().padding(vertical = 16.dp), contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                PresetCard(tr("Save new"), false, Modifier.clickable(role = Role.Button) { saving = true }) { Icon(Icons.Filled.Add, null, tint = Color.White) }
            }
            items(presets, key = { it.id }) { preset ->
                var menu by remember { mutableStateOf(false) }
                Box {
                    val picture by produceState<Bitmap?>(null, preset.id) {
                        value = withContext(Dispatchers.IO) { BitmapFactory.decodeFile(model.presets.picture(preset).path) }
                    }
                    PresetCard(preset.name, preset.id == on, Modifier.combinedClickable(onLongClick = { menu = true }) { model.put(preset) }) {
                        picture?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
                    }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem({ Text(tr("Rename")) }, onClick = {
                            menu = false
                            renaming = preset
                        })
                        DropdownMenuItem({ Text(tr("Delete preset")) }, onClick = {
                            menu = false
                            model.delete(preset)
                        })
                    }
                }
            }
            if (presets.isEmpty()) {
                item { Text(tr("Save the edits of a photo to put them on others with one tap."), Modifier.width(220.dp), color = PanelNote, fontSize = 13.sp) }
            }
        }
    }
    if (saving) {
        SavePresetSheet(presets, { saving = false }) { name, parts ->
            saving = false
            model.savePreset(name, parts)
        }
    }
    renaming?.let { preset ->
        NameDialog(tr("Rename preset"), preset.name, { renaming = null }) {
            renaming = null
            model.rename(preset, it)
        }
    }
}

@Composable
private fun PresetCard(title: String, on: Boolean, modifier: Modifier, picture: @Composable BoxScope.() -> Unit) {
    val shape = RoundedCornerShape(8.dp)
    Column(modifier.width(64.dp).semantics { selected = on }, horizontalAlignment = Alignment.CenterHorizontally) {
        Box(
            Modifier.size(64.dp).clip(shape).background(PlateFill).then(if (on) Modifier.border(2.5.dp, HeldYellow, shape) else Modifier),
            contentAlignment = Alignment.Center, content = picture,
        )
        Text(title, Modifier.padding(top = 4.dp), color = if (on) HeldYellow else Color.White, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** What goes into a new preset, and its name. */
@Composable
private fun SavePresetSheet(presets: List<EditPreset>, onDismiss: () -> Unit, onSave: (String, Set<EditPart>) -> Unit) {
    val suggested = remember(presets) { EditPreset.freeName(presets) { tr("Preset %s", it) } }
    var name by remember { mutableStateOf("") }
    EditSheet(tr("Save preset"), onDismiss) {
        OutlinedTextField(name, { name = it.take(60) }, Modifier.fillMaxWidth(), singleLine = true, label = { Text(tr("Name")) }, placeholder = { Text(suggested) })
        PartsList(EditPart.entries.filter { it.inPresets }, EditPart.NEW_PRESET, { null }, tr("Save preset")) { onSave(name.trim().ifEmpty { suggested }, it) }
    }
}

/** Which of [edits]' parts are pasted. */
@Composable
internal fun PastePartsSheet(edits: CopiedEdits, title: String, button: String, onDismiss: () -> Unit, onDone: (Set<EditPart>) -> Unit) {
    EditSheet(title, onDismiss) {
        PartsList(EditPart.entries.filter { it in edits.held }, edits.parts, edits::count, button, onDone)
        Text(
            tr("Faces are found again on each photo. On a JPEG, the white balance is skipped: the camera has already applied it."),
            color = PanelNote, fontSize = 13.sp,
        )
    }
}

/** The presets as a list, for several photos of the grid. */
@Composable
internal fun PresetPickerSheet(onDismiss: () -> Unit, onPick: (EditPreset) -> Unit) {
    val context = LocalContext.current
    val store = remember { EditPresetStore.get(context) }
    val presets by store.presets.collectAsStateWithLifecycle()
    EditSheet(tr("Presets"), onDismiss) {
        for (preset in presets) {
            Text(preset.name, Modifier.fillMaxWidth().clickable(role = Role.Button) { onPick(preset) }.padding(vertical = 14.dp), fontSize = 16.sp)
        }
        if (presets.isEmpty()) Text(tr("Save the edits of a photo to put them on others with one tap."), color = PanelNote, fontSize = 13.sp)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EditSheet(title: String, onDismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = Color(0xFF1C1C1E), contentColor = Color.White) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            content()
        }
    }
}

@Composable
private fun PartsList(offered: List<EditPart>, start: Set<EditPart>, count: (EditPart) -> Int?, button: String, onDone: (Set<EditPart>) -> Unit) {
    var parts by remember { mutableStateOf(start) }
    Column {
        for (part in offered) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .toggleable(part in parts, role = Role.Checkbox) { parts = if (it) parts + part else parts - part }
                    .heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(tr(part.title) + (count(part)?.let { " ($it)" } ?: ""), Modifier.weight(1f), fontSize = 16.sp)
                if (part in parts) Icon(Icons.Filled.Check, null, tint = HeldYellow)
            }
        }
    }
    Button(
        { onDone(parts) }, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = parts.isNotEmpty(),
        colors = ButtonDefaults.buttonColors(containerColor = SelectedFill, contentColor = OnSelected),
    ) { Text(button, fontWeight = FontWeight.SemiBold) }
}

// ---- After a paste ----

/** What came with a paste and what can still be done about it: other parts, moving the local edits, and the exposure evened out with the series. */
@Composable
internal fun PastedCard(model: PhotoEditorModel) {
    val paste = model.paste ?: return
    if (model.layers.busy || model.tone.active) return
    val masks = paste.edits.layers?.layers?.size ?: 0
    var choosing by remember { mutableStateOf(false) }
    Column(Modifier.widthIn(max = 420.dp).clip(RoundedCornerShape(12.dp)).background(NoticeSurface).padding(start = 14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(tr("Edits pasted"), color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                val note = when {
                    masks > 0 -> tr("Local edits: %s. Are they off? Move them all at once.", masks)
                    paste.change != null && model.state == paste.matched && paste.change.ev != 0f ->
                        tr("Exposure matched to the copied photo: %s", EditDial.EXPOSURE.text(paste.change.ev) + " EV")
                    else -> null
                }
                note?.let { Text(it, color = PanelNote, fontSize = 12.sp) }
            }
            IconPlate(Icons.Filled.Close, tr("Close"), onClick = model::closePaste)
        }
        Row(Modifier.heightIn(min = 44.dp).padding(end = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (paste.edits.held.size > 1) TextButton({ choosing = true }) { Text(tr("Choose parts"), color = HeldYellow) }
            if (masks > 0 && model.layers.canMoveAll) TextButton({ model.layers.moveAll() }) { Text(tr("Move"), color = HeldYellow) }
            if (paste.change != null) {
                Row(
                    Modifier.weight(1f).toggleable(model.state == paste.matched, role = Role.Switch, onValueChange = model::match),
                    horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(tr("Match the series"), Modifier.weight(1f, fill = false).padding(end = 8.dp), color = Color.White, fontSize = 13.sp)
                    Switch(model.state == paste.matched, null)
                }
            }
        }
    }
    if (choosing) {
        PastePartsSheet(paste.edits, tr("Choose parts"), tr("Paste"), { choosing = false }) {
            choosing = false
            model.paste(it)
        }
    }
}

// ---- The other photos ----

/** The gallery's photos under the one that is open; a tap opens another. */
@Composable
internal fun Filmstrip(store: GalleryStore, items: List<GalleryItemGroup>, open: GalleryItemGroup, modifier: Modifier, onOpen: (GalleryItemGroup) -> Unit) {
    if (items.size < 2) return
    val at = items.indexOfFirst { it.id == open.id }.coerceAtLeast(0)
    val list = rememberLazyListState((at - 3).coerceAtLeast(0))
    LaunchedEffect(at) { list.animateScrollToItem((at - 3).coerceAtLeast(0)) }
    val edited by store.edits.edited.collectAsStateWithLifecycle()
    LazyRow(modifier.fillMaxWidth(), list, contentPadding = PaddingValues(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        itemsIndexed(items, key = { _, it -> it.id }) { i, item ->
            val picture by produceState<Bitmap?>(null, store.editStamp(item, edited)) { value = store.loadThumbnail(item) }
            val here = item.id == open.id
            val name = tr("Photo %s of %s", i + 1, items.size)
            Box(
                Modifier
                    .size(44.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .background(PlateFill)
                    .then(if (here) Modifier.border(2.dp, HeldYellow, RoundedCornerShape(6.dp)) else Modifier)
                    .clickable(role = Role.Button) { if (!here) onOpen(item) }
                    .semantics {
                        contentDescription = name
                        selected = here
                    },
            ) {
                picture?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
                if (store.isEdited(item, edited)) Box(Modifier.align(Alignment.BottomEnd).padding(4.dp).size(5.dp).background(HeldYellow, CircleShape))
            }
        }
    }
}

/** The gallery's picture of a photo that is still being opened. */
@Composable
internal fun WaitingPhoto(store: GalleryStore, item: GalleryItemGroup) {
    val picture by produceState<Bitmap?>(null, item.id) {
        value = store.loadThumbnail(item)
        value = store.loadFullImage(item, WAITING_SIZE) ?: value
    }
    picture?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit) }
}

private const val WAITING_SIZE = 1600
