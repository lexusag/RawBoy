package app.rawboy.camera.edit

import android.text.format.Formatter
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.PlateFill
import app.rawboy.camera.ui.SelectedFill
import kotlin.math.roundToInt

/** The one Export sheet: of the editor, of the photo in the gallery, and of several. Nothing is saved before a button here says so. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ExportSheet(export: PhotoExport, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val progress = export.progress
    val busy by rememberUpdatedState(progress != null)
    DisposableEffect(export) { onDispose { export.close() } }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { tree -> tree?.let { export.start(PhotoExport.To.Folder(it)) } }
    ModalBottomSheet(
        onDismiss,
        // A running export isn't lost by a swipe: Stop ends it.
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = { it != SheetValue.Hidden || !busy }),
        containerColor = Color(0xFF1C1C1E),
        contentColor = Color.White,
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(
                if (export.items.size == 1) tr("Export") else tr("Export (%s)", export.items.size),
                fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
            )
            if (progress != null) {
                Text(if (progress.of == 1) tr("Exporting…") else tr("Exporting %s of %s", progress.at, progress.of), fontSize = 15.sp)
                LinearProgressIndicator({ progress.part }, Modifier.fillMaxWidth(), color = HeldYellow)
                SheetButton(tr("Stop"), false, onClick = export::stop)
            } else {
                Choices(export)
                export.outcome?.let { Text(outcomeText(it), color = HeldYellow, fontSize = 14.sp) }
                val raw = export.choice.format == ExportChoice.Format.RAW
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    SheetButton(tr("Share"), false, Modifier.weight(1f)) { export.start(PhotoExport.To.Share) }
                    if (raw) {
                        SheetButton(tr("Save to Files"), true, Modifier.weight(1f)) { folder.launch(null) }
                    } else if (export.photos.isNotEmpty()) {
                        SheetButton(tr("Save to Photos"), true, Modifier.weight(1f)) { export.start(PhotoExport.To.Photos) }
                    }
                }
            }
        }
    }
}

@Composable
private fun Choices(export: PhotoExport) {
    val context = LocalContext.current
    val choice = export.choice
    if (export.photos.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(tr("Format"), color = PanelNote, fontSize = 13.sp)
        Chips(ExportChoice.Format.offered(export.raws > 0), choice.format, { tr(it.title) }) { export.set(choice.copy(format = it)) }
    }
    if (choice.format.isLossy) {
        var quality by remember(choice.quality) { mutableFloatStateOf(choice.quality.toFloat()) }
        val spoken = tr("Quality")
        Column {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(tr("Quality"), color = PanelNote, fontSize = 13.sp)
                Text("${quality.roundToInt()}%", fontSize = 14.sp)
            }
            Slider(
                quality, { quality = it }, Modifier.semantics { contentDescription = spoken },
                valueRange = ExportChoice.MIN_QUALITY.toFloat()..100f,
                onValueChangeFinished = { export.set(choice.copy(quality = quality.roundToInt())) },
                colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = HeldYellow, inactiveTrackColor = PlateFill),
            )
        }
    }
    if (choice.format != ExportChoice.Format.RAW) {
        val size = export.pixels
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(tr("Dimensions"), color = PanelNote, fontSize = 13.sp)
            val sides = size?.let { ExportChoice.Side.offered(it.first, it.second) } ?: ExportChoice.Side.entries
            Chips((sides + choice.side).distinct().sorted(), choice.side, { side -> side.pixels?.toString() ?: tr("Whole size") }) { export.set(choice.copy(side = it)) }
            size?.let { (w, h) -> choice.side.size(w, h).let { Text("${it.first} × ${it.second}", color = PanelNote, fontSize = 13.sp) } }
        }
        if (export.hasPlace) {
            Row(
                Modifier.fillMaxWidth().toggleable(choice.location, role = Role.Switch) { export.set(choice.copy(location = it)) }.heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(tr("Include location"), Modifier.weight(1f), fontSize = 16.sp)
                Switch(choice.location, null)
            }
        }
    } else {
        Text(tr("The RAW files as they are, with the edits in a file beside each. RawBoy on a computer opens them together."), color = PanelNote, fontSize = 13.sp)
        val without = export.photos.size - export.raws
        if (without > 0) Text(tr("Without a RAW, left out: %s", without), color = PanelNote, fontSize = 13.sp)
    }
    if (export.photos.size == 1) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(tr("File size"), color = PanelNote, fontSize = 13.sp)
            Text(export.fileSize?.let { "≈ " + Formatter.formatShortFileSize(context, it) } ?: "…", fontSize = 14.sp)
        }
    }
}

@Composable
private fun outcomeText(o: PhotoExport.Outcome): String {
    val said = when (o.to) {
        PhotoExport.To.Photos -> when {
            o.done == 0 -> null
            o.there == o.done -> tr("Already in Photos with these settings")
            else -> tr("Saved to Photos: %s", o.done)
        }
        is PhotoExport.To.Folder -> tr("Saved to Files: %s", o.done)
        PhotoExport.To.Share -> null
    }
    val failed = if (o.failed > 0) tr("Could not be exported: %s", o.failed) + (o.error?.let { " ($it)" } ?: "") else null
    return listOfNotNull(said, failed).joinToString("\n")
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun <T> Chips(options: List<T>, picked: T, title: @Composable (T) -> String, onPick: (T) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (option in options) {
            val on = option == picked
            Box(
                Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(if (on) SelectedFill else PlateFill)
                    .selectable(on, role = Role.RadioButton) { onPick(option) }
                    .heightIn(min = 40.dp)
                    .padding(horizontal = 14.dp),
                contentAlignment = Alignment.Center,
            ) { Text(title(option), color = if (on) OnSelected else Color.White, fontSize = 14.sp, fontWeight = FontWeight.Medium) }
        }
    }
}

@Composable
private fun SheetButton(text: String, main: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Button(
        onClick, modifier.heightIn(min = 48.dp),
        colors = ButtonDefaults.buttonColors(containerColor = if (main) SelectedFill else PlateFill, contentColor = if (main) OnSelected else Color.White),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}
