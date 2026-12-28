package app.rawboy.camera.timelapse

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.util.Log
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeCritical
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.PanelNote
import java.io.File
import java.text.DateFormat
import java.util.Date
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A video of a package, as its container says. */
private class Played(val seconds: Double, val frames: Int, val width: Int, val height: Int)

/** Null when it can't be played. Reads the disk. */
private fun played(file: File): Played? = runCatching {
    val r = MediaMetadataRetriever()
    try {
        r.setDataSource(file.path)
        fun number(key: Int) = r.extractMetadata(key)?.toLongOrNull() ?: 0
        val ms = number(MediaMetadataRetriever.METADATA_KEY_DURATION)
        val frames = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT).toInt()
        val width = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH).toInt()
        val height = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT).toInt()
        // A picture out of it is the proof that it plays.
        if (ms <= 0 || width <= 0 || r.getFrameAtTime(0) == null) null else Played(ms / 1000.0, frames, width, height)
    } finally {
        r.release()
    }
}.onFailure { Log.w("RawBoySeries", "clip", it) }.getOrNull()

/**
 * The gallery's Timelapses page: one tile a series, or what is left of it. Packages live in the app ([TimelapseStore]), not in the
 * phone's gallery. Port of iOS `TimelapseGalleryGrid`.
 */
@Composable
internal fun TimelapseGrid(items: List<TimelapseManifest>, onOpen: (TimelapseManifest, Boolean) -> Unit, onChange: () -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val store = remember { IntervalRecorder.storeOf(context) }
    val job by SeriesExports.job.collectAsStateWithLifecycle()
    var deleting by remember { mutableStateOf<TimelapseManifest?>(null) }
    var thinning by remember { mutableStateOf<Pair<TimelapseManifest, String>?>(null) }
    var failed by remember { mutableStateOf(false) }
    if (items.isEmpty()) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text(tr("No timelapses yet"), color = PanelNote, fontSize = 15.sp) }
        return
    }
    LazyVerticalGrid(
        GridCells.Adaptive(160.dp), modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Text(tr("Timelapses are only in RawBoy and are not in the phone's backup."), color = PanelNote, fontSize = 13.sp)
        }
        items(items, key = { it.id }) { item ->
            val mine = job?.takeIf { it.id == item.id }
            Tile(store, item, mine?.fraction, onOpen = { if (item.series != null) onOpen(item, false) else play(context, store, item) }) { close ->
                @Composable
                fun entry(title: String, enabled: Boolean = true, what: () -> Unit) = DropdownMenuItem({ Text(title) }, enabled = enabled, onClick = {
                    close()
                    what()
                })
                if (item.series != null) {
                    entry(tr("Open")) { onOpen(item, false) }
                    entry(tr("Export")) { onOpen(item, true) }
                    // Only once there is a video to keep.
                    if (remember(item) { store.clipFile(item.id).exists() }) {
                        entry(tr("Keep only the video"), mine == null) {
                            scope.launch {
                                val clip = withContext(Dispatchers.IO) { store.clipFile(item.id) }
                                val seconds = withContext(Dispatchers.IO) { played(clip) }?.seconds
                                if (seconds == null) {
                                    failed = true
                                } else {
                                    val sort = if (clip.name == SeriesExportKind.FAST.fileName) "1080p" else "4K"
                                    thinning = item to tr(
                                        "%s originals (≈ %s) are gone for good. The %s video, %s, stays in the gallery.", item.frameCount,
                                        IntervalText.size(context, item.bytes), sort, IntervalForecast.clock(seconds.roundToInt()),
                                    )
                                }
                            }
                        }
                    }
                    entry(tr("Delete the series"), mine == null) { deleting = item }
                } else {
                    entry(tr("Play")) { play(context, store, item) }
                    entry(tr("Save or share")) { SeriesExports.offer(store, item) }
                    entry(tr("Delete")) { deleting = item }
                }
            }
        }
    }
    thinning?.let { (item, text) ->
        Question(tr("Keep only the video?"), text, tr("Delete the originals"), { thinning = null }) {
            thinning = null
            scope.launch {
                val kept = withContext(Dispatchers.IO) {
                    // The originals go only when the video is known to play.
                    val v = played(store.clipFile(item.id)) ?: return@withContext false
                    runCatching { store.keepOnlyVideo(item.id, v.seconds, v.frames, v.width, v.height) }.onFailure { Log.e("RawBoySeries", "keep the video", it) }.isSuccess
                }
                if (!kept) failed = true
                onChange()
            }
        }
    }
    deleting?.let { item ->
        val made = remember(item) { SeriesExportKind.entries.any { store.madeFile(item.id, it).exists() } }
        val text = when {
            item.series == null -> tr("The video is gone for good. Copies saved elsewhere stay.")
            made -> tr("%s originals (≈ %s) and the videos made of them are gone for good. Copies saved elsewhere stay.", item.frameCount, IntervalText.size(context, item.bytes))
            else -> tr("%s originals (≈ %s) are gone for good.", item.frameCount, IntervalText.size(context, item.bytes))
        }
        Question(tr("Delete this timelapse?"), text, tr("Delete"), { deleting = null }) {
            deleting = null
            scope.launch {
                withContext(Dispatchers.IO) { store.delete(item.id) }
                onChange()
            }
        }
    }
    if (failed) {
        AlertDialog({ failed = false }, { TextButton({ failed = false }) { Text("OK") } }, title = { Text(tr("The video could not be kept, so nothing was deleted.")) })
    }
}

@Composable
private fun Question(title: String, text: String, yes: String, onNo: () -> Unit, onYes: () -> Unit) = AlertDialog(
    onNo, { TextButton(onYes) { Text(yes, color = NoticeCritical) } }, dismissButton = { TextButton(onNo) { Text(tr("Cancel")) } },
    title = { Text(title) }, text = { Text(text) },
)

private fun play(context: Context, store: TimelapseStore, item: TimelapseManifest) {
    val file = store.videoFile(item.id)
    val ready = SeriesExports.Ready(item.id, file, SeriesExports.shareName(item.created, null), SeriesExportKind.FINAL)
    val view = Intent(Intent.ACTION_VIEW).setDataAndType(SeriesExports.uriOf(context, ready), "video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    // No app for videos: at least it can be saved or shared.
    runCatching { context.startActivity(view) }.onFailure { SeriesExports.offer(store, item) }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Tile(store: TimelapseStore, item: TimelapseManifest, exported: Float?, onOpen: () -> Unit, menu: @Composable (close: () -> Unit) -> Unit) {
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    var open by remember { mutableStateOf(false) }
    val series = item.series
    // Ended before its planned end, not by hand.
    val cutShort = series?.ended.let { it != null && it != IntervalEnd.DONE && it != IntervalEnd.STOPPED }
    val planned = series?.planned ?: 0
    // The editor writes the cover after the manifest: its time says that it is another one.
    val stamp = remember(item) { store.coverFile(item.id).lastModified() }
    val cover by produceState<Bitmap?>(null, item.id, stamp) { value = withContext(Dispatchers.IO) { BitmapFactory.decodeFile(store.coverFile(item.id).path) } }
    Column(
        Modifier.combinedClickable(onLongClickLabel = tr("More"), onLongClick = {
            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
            open = true
        }, onClick = onOpen),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Box(Modifier.padding(top = 10.dp).fillMaxWidth().aspectRatio(0.72f)) {
            // Two frames peeking out behind the front one: a set of pictures.
            for (depth in listOf(2, 1)) {
                Box(
                    Modifier.fillMaxSize().offset(y = (-5 * depth).dp).padding(horizontal = (7 * depth).dp)
                        .background(if (depth == 2) Color(0xFF242424) else Color(0xFF2B2B2B), RoundedCornerShape(10.dp)),
                )
            }
            Box(Modifier.fillMaxSize().clip(RoundedCornerShape(10.dp)).background(Color(0xFF292929))) {
                cover?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            }
            if (exported != null) SeriesBar(exported, Modifier.align(Alignment.BottomCenter).padding(start = 8.dp, end = 8.dp, bottom = 38.dp).fillMaxWidth().height(3.dp), HeldYellow)
            else if (cutShort && planned > 0) {
                SeriesBar(item.frameCount.toFloat() / planned, Modifier.align(Alignment.BottomCenter).padding(start = 8.dp, end = 8.dp, bottom = 38.dp).fillMaxWidth().height(3.dp), NoticeCritical)
            }
            val badge = when {
                exported != null -> tr("Export %s%%", (exported * 100).toInt())
                cutShort && planned > 0 -> "${item.frameCount} / $planned"
                else -> IntervalForecast.clock((series?.clipSeconds(item.frameCount) ?: item.duration).toInt())
            }
            Badge("▶ $badge".takeIf { exported == null && !cutShort } ?: badge, Modifier.align(Alignment.BottomStart))
            Badge(series?.let { IntervalText.name(it.format) } ?: "MP4", Modifier.align(Alignment.TopEnd))
            DropdownMenu(open, { open = false }) { menu { open = false } }
        }
        Text(DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(item.created)), color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
        Text((if (cutShort) tr("interrupted") else IntervalText.frames(item.frameCount)) + " · " + IntervalText.size(context, item.bytes), color = PanelNote, fontSize = 11.sp, maxLines = 1)
    }
}

@Composable
private fun Badge(text: String, modifier: Modifier) = Text(
    text, color = Color.White, textAlign = TextAlign.Center, maxLines = 1,
    style = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum"),
    modifier = modifier.padding(8.dp).clip(RoundedCornerShape(8.dp)).background(NoticeSurface).padding(horizontal = 8.dp, vertical = 4.dp),
)
