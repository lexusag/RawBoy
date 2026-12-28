package app.rawboy.camera.gallery

import android.graphics.Bitmap
import android.graphics.SurfaceTexture
import android.media.MediaPlayer
import android.net.Uri
import android.view.Surface
import android.view.TextureView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.Edition
import app.rawboy.camera.edit.CopiedEdits
import app.rawboy.camera.edit.EditClipboard
import app.rawboy.camera.edit.ExportSheet
import app.rawboy.camera.edit.PhotoExport
import app.rawboy.camera.edit.PastePartsSheet
import app.rawboy.camera.edit.PhotoEditorScreen
import app.rawboy.camera.edit.PresetPickerSheet
import app.rawboy.camera.edit.SeriesPaste
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.timelapse.IntervalRecorder
import app.rawboy.camera.timelapse.SeriesEditorView
import app.rawboy.camera.timelapse.SeriesExports
import app.rawboy.camera.timelapse.SeriesNotices
import app.rawboy.camera.timelapse.SeriesReadySheet
import app.rawboy.camera.timelapse.TimelapseGrid
import app.rawboy.camera.timelapse.TimelapseManifest
import app.rawboy.camera.ui.CameraAccent
import java.text.DateFormat
import java.util.Date
import kotlin.math.abs
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val GalleryBg = Color(0xFF121212)
private val GallerySurface = Color(0xFF1C1C1E)
private val GalleryRaised = Color(0xFF26262A)
private val GalleryAccent = CameraAccent
private val GalleryAccentInk = Color(0xFF1A1206)
private val GalleryDanger = Color(0xFFFF6B6B)
private const val PREVIEW_WAIT_MS = 8_000L

/**
 * Full-screen in-app gallery for Android RawBoy Camera: opens directly on the newest shot with
 * pinch-to-zoom, horizontal paging, inline video playback, EXIF info, RAW/JPEG sharing,
 * the photo editor ([PhotoEditorScreen]), Open in Photos, deletion, lock-screen session isolation, and a 3-column grid
 * with filters and multi-select.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GalleryScreen(
    store: GalleryStore,
    settings: CameraSettings,
    sessionOnly: Boolean,
    sessionUris: Set<Uri>?,
    onDismiss: () -> Unit,
    onOpenExternal: (Uri, String) -> Unit,
    onShare: (List<Uri>, String) -> Unit,
    onEditInRawBoy: (Uri, String) -> Unit,
    onStabilize: (GalleryItemGroup, java.io.File) -> Unit = { _, _ -> },
    onSaved: (Uri) -> Unit = {},
    openSeries: String? = null,
    /** Over the lock screen, the series begun since it was opened; null: all may be shown. */
    sessionSeries: Set<String>? = null,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val currentSettings by rememberUpdatedState(settings)
    val allItems by store.items.collectAsStateWithLifecycle()
    val loading by store.loading.collectAsStateWithLifecycle()
    val proInstalled = remember { GalleryStore.isRawBoyProInstalled(context) }

    var showGrid by remember { mutableStateOf(openSeries != null) }
    var showChrome by remember { mutableStateOf(true) }
    var filter by remember { mutableStateOf(if (openSeries != null && !sessionOnly) GalleryFilter.TIMELAPSES else GalleryFilter.ALL) }
    val timelapses = remember { IntervalRecorder.storeOf(context) }
    var takes by remember { mutableStateOf<List<TimelapseManifest>>(emptyList()) }
    val exports by SeriesExports.changes.collectAsStateWithLifecycle()
    var takesChanged by remember { mutableIntStateOf(0) }
    // The series whose editor is open, and whether its export is wanted at once.
    var openTake by remember { mutableStateOf<Pair<TimelapseManifest, Boolean>?>(null) }
    LaunchedEffect(exports, takesChanged) { takes = withContext(Dispatchers.IO) { timelapses.list() } }
    LaunchedEffect(openSeries) {
        val id = openSeries?.takeIf(sessionSeries::allows) ?: return@LaunchedEffect
        withContext(Dispatchers.IO) { timelapses.load(id) }?.takeIf { it.series != null }?.let { openTake = it to false }
    }
    var selecting by remember { mutableStateOf(false) }
    var selectedIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var selectedId by remember { mutableStateOf<String?>(null) }
    var exifItem by remember { mutableStateOf<GalleryItemGroup?>(null) }
    var confirmDelete by remember { mutableStateOf<List<GalleryItemGroup>?>(null) }
    var wifiShare by remember { mutableStateOf<List<GalleryItemGroup>?>(null) }
    var editing by remember { mutableStateOf<GalleryItemGroup?>(null) }
    var exporting by remember { mutableStateOf<PhotoExport?>(null) }

    /** The Export sheet for [chosen]; videos alone have nothing to set and are shared at once. */
    fun export(chosen: List<GalleryItemGroup>) {
        if (chosen.isEmpty() || exporting != null) return
        if (chosen.all { it.primary.isVideo }) {
            onShare(chosen.map { Uri.parse(it.primary.id) }, "video/*")
        } else {
            exporting = PhotoExport(context.applicationContext, scope, chosen, settings, null, { null }, onSaved, onShare)
        }
    }

    fun toPhotos(chosen: List<GalleryItemGroup>) {
        selecting = false
        selectedIds = emptySet()
        // Over the lock screen only this session's shots are listed, by their addresses, which a move changes.
        if (!sessionOnly) scope.launch { store.moveToPhotos(chosen) }
    }

    LaunchedEffect(sessionOnly, sessionUris) {
        if (sessionOnly) store.restrictTo(sessionUris.orEmpty())
        store.refresh(if (sessionOnly) sessionUris.orEmpty() else null)
    }

    val scopedItems = remember(allItems, sessionOnly, sessionUris) {
        if (!sessionOnly) {
            allItems
        } else {
            val allowed = sessionUris.orEmpty().mapTo(HashSet()) { it.toString() }
            allItems.filter { it.primary.id in allowed }
        }
    }
    val marks by store.marks.marks.collectAsStateWithLifecycle()
    val visibleItems = remember(scopedItems, filter, marks) { marks.filter(scopedItems, filter) }
    // Over the lock screen the earlier series stay away, as the earlier photos do.
    val hasTakes = !sessionOnly && (takes.isNotEmpty() || filter == GalleryFilter.TIMELAPSES)
    val filters = remember(scopedItems, marks, filter, hasTakes) {
        val kinds = scopedItems.mapTo(HashSet()) { it.kind }
        val mixed = kinds.size > 1 || GalleryMediaKind.RAW_PLUS_PHOTO in kinds
        val kept = filter == GalleryFilter.KEPT || marks.of(PhotoMark.KEEP, scopedItems).isNotEmpty()
        val private = filter == GalleryFilter.PRIVATE || scopedItems.any(PrivatePhotos::isPrivate)
        GalleryFilter.entries.filter {
            when (it) {
                GalleryFilter.ALL -> true
                GalleryFilter.KEPT -> kept
                GalleryFilter.PRIVATE -> private
                GalleryFilter.TIMELAPSES -> hasTakes
                else -> mixed
            }
        }
    }
    val series = remember { SeriesPaste(context.applicationContext, scope) { currentSettings } }
    var pasting by remember { mutableStateOf<CopiedEdits?>(null) }
    var pickingPreset by remember { mutableStateOf(false) }

    LaunchedEffect(visibleItems) {
        val valid = visibleItems.mapTo(HashSet()) { it.id }
        selectedIds = selectedIds.intersect(valid)
        if (selectedIds.isEmpty() && selecting && visibleItems.isEmpty()) selecting = false
        if (selectedId == null || selectedId !in valid) {
            selectedId = visibleItems.firstOrNull()?.id
        }
    }

    BackHandler(enabled = wifiShare == null && editing == null && openTake == null) {
        when {
            series.progress != null -> series.stop()
            selecting -> {
                selecting = false
                selectedIds = emptySet()
            }
            showGrid && visibleItems.isNotEmpty() -> showGrid = false
            else -> onDismiss()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(GalleryBg),
    ) {
        if (editing != null) {
            // Under the editor nothing is shown: every change there would load the photo here again.
        } else if (showGrid) {
            GalleryGridView(
                store = store,
                items = visibleItems,
                loading = loading,
                sessionOnly = sessionOnly,
                filters = filters,
                marks = marks,
                filter = filter,
                selecting = selecting,
                selectedIds = selectedIds,
                onFilterChange = { filter = it },
                onToggleSelectMode = {
                    selecting = !selecting
                    if (!selecting) selectedIds = emptySet()
                },
                onItemClick = { item ->
                    if (selecting) {
                        selectedIds = if (item.id in selectedIds) selectedIds - item.id else selectedIds + item.id
                    } else {
                        selectedId = item.id
                        showChrome = true
                        showGrid = false
                    }
                },
                onItemLongClick = { item ->
                    if (!selecting) selecting = true
                    selectedIds = selectedIds + item.id
                },
                onBatchShare = { export(visibleItems.filter { it.id in selectedIds }) },
                onBatchWifi = {
                    val chosen = visibleItems.filter { it.id in selectedIds }
                    if (chosen.isNotEmpty()) wifiShare = chosen
                },
                onBatchDelete = {
                    val chosen = visibleItems.filter { it.id in selectedIds }
                    if (chosen.isNotEmpty()) confirmDelete = chosen
                },
                onSelect = { chosen ->
                    selecting = true
                    selectedIds = chosen.mapTo(HashSet()) { it.id }
                },
                onDeleteRejected = { confirmDelete = it },
                onPaste = { pasting = EditClipboard.edits },
                onPresets = { pickingPreset = true },
                onToPhotos = { toPhotos(visibleItems.filter { it.id in selectedIds }) },
                onDismiss = onDismiss,
                timelapses = {
                    TimelapseGrid(takes, onOpen = { take, exports -> openTake = take to exports }, onChange = { takesChanged++ })
                },
            )
        } else {
            GalleryPagerView(
                store = store,
                items = visibleItems,
                loading = loading,
                selectedId = selectedId,
                showChrome = showChrome,
                onSelectedIdChange = { selectedId = it },
                onToggleChrome = { showChrome = !showChrome },
                onOpenGrid = { showGrid = true },
                onShare = { item, preferRaw ->
                    if (preferRaw && item.raw != null) {
                        onShare(listOf(Uri.parse(item.raw.id)), GalleryStore.mimeTypeOf(item, preferRaw = true))
                    } else {
                        export(listOf(item))
                    }
                },
                onEdit = { editing = it },
                onOpenExternal = { item ->
                    onOpenExternal(Uri.parse(item.primary.id), GalleryStore.mimeTypeOf(item, preferRaw = false))
                },
                onInfo = { exifItem = it },
                onStabilize = { item -> store.motionFileOf(item)?.let { onStabilize(item, it) } },
                canStabilize = { store.motionFileOf(it) != null },
                onDelete = { confirmDelete = listOf(it) },
                marks = marks,
                onToPhotos = { toPhotos(listOf(it)) },
                onMark = { item, mark ->
                    val off = marks[item] == mark
                    val at = visibleItems.indexOfFirst { it.id == item.id }
                    // A mark goes on to the next photo; taking it off stays.
                    if (!off) visibleItems.getOrNull(at + 1)?.let { selectedId = it.id }
                    store.marks.set(if (off) null else mark, item)
                },
                onDismiss = onDismiss,
            )
        }
        wifiShare?.let { chosen -> WifiShareScreen(items = chosen, onClose = { wifiShare = null }) }
        editing?.let { item ->
            PhotoEditorScreen(
                remember(visibleItems) { visibleItems.filter { !it.primary.isVideo } }, item,
                onItem = {
                    editing = it
                    selectedId = it.id
                },
                store, settings, onSaved, onShare,
                onEditInRawBoy = if (!proInstalled) null else {
                    {
                        val entry = item.raw ?: item.primary
                        onEditInRawBoy(Uri.parse(entry.id), GalleryStore.mimeTypeOf(item, preferRaw = item.raw != null))
                    }
                },
                onClose = { editing = null },
                presets = !sessionOnly,
            )
        }
        series.progress?.let { (done, of) ->
            Column(
                Modifier.fillMaxSize().background(Color(0x99000000)).pointerInput(Unit) { detectTapGestures {} },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                CircularProgressIndicator(color = GalleryAccent)
                Spacer(Modifier.height(10.dp))
                Text(tr("Photo %s of %s", done + 1, of), color = Color.White, fontSize = 14.sp)
                TextButton(onClick = series::stop) { Text(tr("Stop"), color = Color.White) }
            }
        }
        series.outcome?.let { result ->
            Row(
                Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(start = 12.dp, end = 12.dp, bottom = 116.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(GalleryRaised)
                    .padding(start = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f).padding(vertical = 10.dp)) {
                    Text(tr(if (result.preset) "Preset on photos: %s" else "Pasted to photos: %s", result.done), color = Color.White, fontSize = 14.sp)
                    if (result.full > 0) Text(tr("No room for the local edits: %s", result.full), color = Color(0xFFB5B5BD), fontSize = 12.sp)
                    if (result.failed > 0) Text(tr("Could not be opened: %s", result.failed), color = Color(0xFFB5B5BD), fontSize = 12.sp)
                }
                if (result.done > 0) TextButton(series::undo) { Text(tr("Undo"), color = GalleryAccent) }
                IconButton(series::close) { Icon(Icons.Filled.Close, contentDescription = tr("Close"), tint = Color.White) }
            }
        }
        exporting?.let { ExportSheet(it) { exporting = null } }
        val take = openTake
        if (take != null) {
            SeriesEditorView(take.first, take.second, sessionSeries) {
                openTake = null
                takesChanged++
            }
        } else {
            SeriesNotices(sessionSeries, Modifier.align(Alignment.TopCenter).statusBarsPadding().padding(top = 60.dp, start = 16.dp, end = 16.dp))
        }
        SeriesReadySheet(sessionSeries)
    }

    fun selected() = visibleItems.filter { it.id in selectedIds && !it.primary.isVideo }
    fun put(edits: CopiedEdits, preset: Boolean) {
        series.start(selected(), edits, preset)
        selecting = false
        selectedIds = emptySet()
    }
    pasting?.let { edits ->
        PastePartsSheet(edits, tr("Paste edits"), tr("Paste to photos: %s", selected().size), { pasting = null }) { parts ->
            pasting = null
            put(edits.taking(parts), preset = false)
        }
    }
    if (pickingPreset && !sessionOnly) {
        PresetPickerSheet({ pickingPreset = false }) {
            pickingPreset = false
            put(it.edits, preset = true)
        }
    }

    exifItem?.let { item ->
        ModalBottomSheet(
            onDismissRequest = { exifItem = null },
            containerColor = GallerySurface,
            contentColor = Color.White,
        ) {
            GalleryExifSheetContent(store = store, item = item)
        }
    }

    confirmDelete?.let { targets ->
        val hasRawPairs = targets.any { it.kind == GalleryMediaKind.RAW_PLUS_PHOTO }
        val title = when {
            targets.size == 1 -> tr("Delete this item?")
            targets.all { marks[it] == PhotoMark.REJECT } -> tr("Delete %s rejected photos?", targets.size)
            else -> tr("Delete %s items?", targets.size)
        }
        val body = if (hasRawPairs) {
            tr("This removes the photo and its paired RAW file from the device.")
        } else {
            tr("This removes the file from the device.")
        }
        AlertDialog(
            onDismissRequest = { confirmDelete = null },
            containerColor = GallerySurface,
            titleContentColor = Color.White,
            textContentColor = Color(0xFFB5B5BD),
            title = { Text(title) },
            text = { Text(body) },
            confirmButton = {
                TextButton(
                    onClick = {
                        val toRemove = targets
                        confirmDelete = null
                        scope.launch {
                            store.delete(toRemove, if (sessionOnly) sessionUris.orEmpty() else null)
                            selecting = false
                            selectedIds = emptySet()
                        }
                    },
                ) {
                    Text(tr("Delete"), color = GalleryDanger)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmDelete = null }) {
                    Text(tr("Cancel"), color = Color.White)
                }
            },
        )
    }
}

@Composable
private fun GalleryPagerView(
    store: GalleryStore,
    items: List<GalleryItemGroup>,
    loading: Boolean,
    selectedId: String?,
    showChrome: Boolean,
    onSelectedIdChange: (String) -> Unit,
    onToggleChrome: () -> Unit,
    onOpenGrid: () -> Unit,
    onShare: (GalleryItemGroup, Boolean) -> Unit,
    onEdit: (GalleryItemGroup) -> Unit,
    onOpenExternal: (GalleryItemGroup) -> Unit,
    onInfo: (GalleryItemGroup) -> Unit,
    onStabilize: (GalleryItemGroup) -> Unit,
    canStabilize: (GalleryItemGroup) -> Boolean,
    onDelete: (GalleryItemGroup) -> Unit,
    marks: PhotoMarks,
    onMark: (GalleryItemGroup, PhotoMark) -> Unit,
    onToPhotos: (GalleryItemGroup) -> Unit,
    onDismiss: () -> Unit,
) {
    val initialIndex = remember(items, selectedId) {
        items.indexOfFirst { it.id == selectedId }.coerceAtLeast(0)
    }
    val pagerState = rememberPagerState(initialPage = initialIndex) { items.size }

    LaunchedEffect(selectedId, items) {
        val target = items.indexOfFirst { it.id == selectedId }
        if (target >= 0 && target != pagerState.currentPage && target < items.size) {
            pagerState.scrollToPage(target)
        }
    }

    LaunchedEffect(pagerState.currentPage, items) {
        items.getOrNull(pagerState.currentPage)?.let { onSelectedIdChange(it.id) }
    }

    val currentItem = items.getOrNull(pagerState.currentPage)
    val density = LocalDensity.current
    var dragYDp by remember { mutableFloatStateOf(0f) }

    Box(
        Modifier
            .fillMaxSize()
            .background(GalleryBg.copy(alpha = GalleryGestures.dragDownBackdropAlpha(dragYDp))),
    ) {
        if (items.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                if (loading) {
                    CircularProgressIndicator(color = GalleryAccent)
                } else {
                    Text(tr("No photos yet"), color = Color(0xFF9A9AA2), fontSize = 15.sp)
                }
            }
        } else {
            HorizontalPager(
                state = pagerState,
                key = { items[it].id },
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val s = GalleryGestures.dragDownScale(dragYDp)
                        scaleX = s
                        scaleY = s
                        translationY = with(density) { dragYDp.dp.toPx() }
                    },
            ) { page ->
                val item = items[page]
                if (item.primary.isVideo) {
                    GalleryVideoPage(
                        uri = Uri.parse(item.primary.id),
                        isCurrent = page == pagerState.currentPage,
                        showControls = showChrome && dragYDp < 8f,
                        onSingleTap = onToggleChrome,
                        onVerticalDrag = { dragYDp = it.coerceAtLeast(0f) },
                        onVerticalDragCancel = { dragYDp = 0f },
                        onSwipeDown = {
                            dragYDp = 0f
                            onOpenGrid()
                        },
                        onSwipeUp = {
                            dragYDp = 0f
                            onInfo(item)
                        },
                    )
                } else {
                    GalleryPhotoPage(
                        store = store,
                        item = item,
                        onSingleTap = onToggleChrome,
                        onVerticalDrag = { dragYDp = it.coerceAtLeast(0f) },
                        onVerticalDragCancel = { dragYDp = 0f },
                        onSwipeDown = {
                            dragYDp = 0f
                            onOpenGrid()
                        },
                        onSwipeUp = {
                            dragYDp = 0f
                            onInfo(item)
                        },
                    )
                }
            }
        }

        if ((showChrome || items.isEmpty()) && dragYDp < 8f) {
            // Top bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.TopCenter)
                    .background(Brush.verticalGradient(listOf(Color(0xCC000000), Color.Transparent)))
                    .statusBarsPadding()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(Color(0x73000000)),
                ) {
                    Icon(Icons.Filled.Close, contentDescription = tr("Close"), tint = Color.White)
                }

                Spacer(Modifier.width(12.dp))

                if (currentItem != null) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            text = formatShortDate(currentItem.dateAddedSeconds * 1000L),
                            color = Color.White,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                text = GalleryPairing.badge(currentItem) + if (PrivatePhotos.isPrivate(currentItem)) " · " + tr("Only in RawBoy") else "",
                                color = GalleryAccent,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier
                                    .background(GalleryAccent.copy(alpha = 0.2f), RoundedCornerShape(4.dp))
                                    .padding(horizontal = 5.dp, vertical = 1.dp),
                            )
                            Text(
                                text = "${pagerState.currentPage + 1} / ${items.size}",
                                color = Color.White.copy(alpha = 0.75f),
                                fontSize = 11.sp,
                            )
                            val edited by store.edits.edited.collectAsStateWithLifecycle()
                            if (store.isEdited(currentItem, edited)) {
                                Text(tr("Edited"), color = Color.White.copy(alpha = 0.75f), fontSize = 11.sp)
                            }
                        }
                    }
                } else {
                    Spacer(Modifier.weight(1f))
                }

                IconButton(
                    onClick = onOpenGrid,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(Color(0x73000000)),
                ) {
                    val allPhotos = tr("All Photos")
                    GridIcon(tint = Color.White, modifier = Modifier.semantics { contentDescription = allPhotos })
                }
            }

            // Bottom action bar
            if (currentItem != null) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .align(Alignment.BottomCenter)
                        .background(Brush.verticalGradient(listOf(Color.Transparent, Color(0xD9000000))))
                        .navigationBarsPadding()
                        .padding(horizontal = 12.dp, vertical = 12.dp),
                ) {
                Row(Modifier.fillMaxWidth().padding(bottom = 10.dp), horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally)) {
                    MarkButton(PhotoMark.REJECT, marks[currentItem]) { onMark(currentItem, PhotoMark.REJECT) }
                    MarkButton(PhotoMark.KEEP, marks[currentItem]) { onMark(currentItem, PhotoMark.KEEP) }
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceEvenly,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    GalleryActionButton(
                        icon = Icons.Filled.Share,
                        label = tr(if (currentItem.primary.isVideo) "Share" else "Export"),
                        onClick = { onShare(currentItem, false) },
                    )
                    if (currentItem.kind == GalleryMediaKind.RAW_PLUS_PHOTO) {
                        GalleryActionButton(
                            icon = Icons.Filled.Share,
                            label = tr("Share RAW"),
                            onClick = { onShare(currentItem, true) },
                        )
                    }
                    if (!currentItem.primary.isVideo) {
                        GalleryActionButton(
                            icon = Icons.Filled.Edit,
                            label = tr("Edit"),
                            onClick = { onEdit(currentItem) },
                        )
                    }
                    if (remember(currentItem.id) { canStabilize(currentItem) }) {
                        GalleryTextActionButton(
                            label = tr("Stabilize"),
                            onClick = { onStabilize(currentItem) },
                        )
                    }
                    GalleryActionButton(
                        icon = Icons.Filled.Info,
                        label = tr("Info"),
                        onClick = { onInfo(currentItem) },
                    )
                    if (PrivatePhotos.isPrivate(currentItem)) {
                        GalleryTextActionButton(
                            label = tr("To Photos"),
                            onClick = { onToPhotos(currentItem) },
                        )
                    } else {
                        GalleryTextActionButton(
                            label = tr("Photos"),
                            onClick = { onOpenExternal(currentItem) },
                        )
                    }
                    GalleryActionButton(
                        icon = Icons.Filled.Delete,
                        label = tr("Delete"),
                        tint = GalleryDanger,
                        onClick = { onDelete(currentItem) },
                    )
                }
                }
            }
        }
    }
}

/** Keep or Reject in the viewer; filled while the photo has that mark. */
@Composable
private fun MarkButton(mark: PhotoMark, now: PhotoMark?, onClick: () -> Unit) {
    val on = now == mark
    val fill = if (!on) GalleryRaised.copy(alpha = 0.85f) else if (mark == PhotoMark.KEEP) GalleryAccent else GalleryDanger
    val ink = if (on) GalleryAccentInk else Color.White
    Row(
        Modifier
            .clip(RoundedCornerShape(22.dp))
            .background(fill)
            .toggleable(on, role = Role.Button) { onClick() }
            .heightIn(min = 44.dp)
            .padding(horizontal = 18.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (mark == PhotoMark.KEEP) Icons.Filled.Check else Icons.Filled.Close, contentDescription = null, tint = ink, modifier = Modifier.size(18.dp))
        Text(tr(if (mark == PhotoMark.KEEP) "Keep" else "Reject"), color = ink, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun GalleryActionButton(
    icon: ImageVector,
    label: String,
    tint: Color = Color.White,
    onClick: () -> Unit,
) {
    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(icon, contentDescription = label, tint = tint, modifier = Modifier.size(22.dp))
        Spacer(Modifier.height(2.dp))
        Text(label, color = tint, fontSize = 11.sp, maxLines = 1)
    }
}

@Composable
private fun GalleryTextActionButton(
    label: String,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(GalleryRaised.copy(alpha = 0.85f))
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun GalleryPhotoPage(
    store: GalleryStore,
    item: GalleryItemGroup,
    onSingleTap: () -> Unit,
    onVerticalDrag: (Float) -> Unit,
    onVerticalDragCancel: () -> Unit,
    onSwipeDown: () -> Unit,
    onSwipeUp: () -> Unit,
) {
    var bitmap by remember(item.id) { mutableStateOf<Bitmap?>(null) }
    // The edit's picture is being made: what is shown meanwhile is without it.
    var waiting by remember(item.id) { mutableStateOf(false) }
    val edited by store.edits.edited.collectAsStateWithLifecycle()
    LaunchedEffect(item.id, store.editStamp(item, edited)) {
        // The editor's picture of the edit is made as it closes: a moment's wait instead of showing the photo without it.
        // Its arrival changes the stamp and starts this again.
        waiting = store.awaitsPreview(item, edited)
        if (waiting) delay(PREVIEW_WAIT_MS)
        bitmap = store.loadFullImage(item)
        waiting = false
    }

    var scale by remember(item.id) { mutableFloatStateOf(1f) }
    var offset by remember(item.id) { mutableStateOf(Offset.Zero) }
    var boxSize by remember { mutableStateOf(IntSize.Zero) }
    val density = LocalDensity.current

    Box(
        modifier = Modifier
            .fillMaxSize()
            .onSizeChanged { boxSize = it }
            .pointerInput(item.id) {
                detectTapGestures(
                    onTap = { onSingleTap() },
                    onDoubleTap = { tap ->
                        if (scale > 1.05f) {
                            scale = 1f
                            offset = Offset.Zero
                        } else {
                            val target = 2.5f
                            val cx = boxSize.width / 2f
                            val cy = boxSize.height / 2f
                            val dx = (cx - tap.x) * (target - 1f)
                            val dy = (cy - tap.y) * (target - 1f)
                            val maxX = boxSize.width * (target - 1f) / 2f
                            val maxY = boxSize.height * (target - 1f) / 2f
                            scale = target
                            offset = Offset(dx.coerceIn(-maxX, maxX), dy.coerceIn(-maxY, maxY))
                        }
                    },
                )
            }
            .pointerInput(item.id) {
                // Multi-touch or zoomed: pinch-zoom & 2D pan. At 1x single-finger: claim vertical swipes only,
                // leaving horizontal swipes unconsumed so HorizontalPager pages cleanly.
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    var verticalLocked = false
                    var horizontalLocked = false
                    var hadMultiTouch = false
                    var totalDxPx = 0f
                    var totalDyPx = 0f
                    val pxPerDp = density.density.coerceAtLeast(1f)
                    val velocityTracker = VelocityTracker()
                    velocityTracker.addPosition(down.uptimeMillis, down.position)
                    do {
                        val event = awaitPointerEvent()
                        val pressed = event.changes.filter { it.pressed }
                        val pointerCount = pressed.size
                        val zoomChange = event.calculateZoom()
                        val panChange = event.calculatePan()
                        if (pointerCount > 1 || scale > 1.02f) {
                            hadMultiTouch = true
                            if (verticalLocked) {
                                verticalLocked = false
                                onVerticalDragCancel()
                            }
                            totalDxPx = 0f
                            totalDyPx = 0f
                            velocityTracker.resetTracking()
                            val nextScale = (scale * zoomChange).coerceIn(1f, 5f)
                            val maxX = boxSize.width * (nextScale - 1f) / 2f
                            val maxY = boxSize.height * (nextScale - 1f) / 2f
                            val nextOffset = if (nextScale <= 1.01f) {
                                Offset.Zero
                            } else {
                                Offset(
                                    (offset.x + panChange.x).coerceIn(-maxX, maxX),
                                    (offset.y + panChange.y).coerceIn(-maxY, maxY),
                                )
                            }
                            scale = nextScale
                            offset = nextOffset
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        } else if (!horizontalLocked && !hadMultiTouch) {
                            pressed.firstOrNull()?.let { velocityTracker.addPosition(it.uptimeMillis, it.position) }
                            totalDxPx += panChange.x
                            totalDyPx += panChange.y
                            val dxDp = totalDxPx / pxPerDp
                            val dyDp = totalDyPx / pxPerDp
                            if (!verticalLocked) {
                                if (abs(dyDp) > 12f && abs(dyDp) > abs(dxDp) * 1.25f) {
                                    verticalLocked = true
                                } else if (abs(dxDp) > 12f && abs(dxDp) > abs(dyDp)) {
                                    horizontalLocked = true
                                }
                            }
                            if (verticalLocked) {
                                onVerticalDrag(dyDp.coerceAtLeast(0f))
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        }
                    } while (event.changes.any { it.pressed })

                    if (verticalLocked) {
                        val dxDp = totalDxPx / pxPerDp
                        val dyDp = totalDyPx / pxPerDp
                        val velYDp = velocityTracker.calculateVelocity().y / pxPerDp
                        when (GalleryGestures.classifyVerticalSwipe(dx = dxDp, dy = dyDp, velocityY = velYDp)) {
                            GalleryVerticalSwipe.DOWN -> onSwipeDown()
                            GalleryVerticalSwipe.UP -> onSwipeUp()
                            GalleryVerticalSwipe.NONE -> onVerticalDragCancel()
                        }
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        val bmp = bitmap
        if (bmp != null) {
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = item.primary.displayName,
                contentScale = ContentScale.Fit,
                alpha = if (waiting) 0.35f else 1f,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                        translationX = offset.x
                        translationY = offset.y
                    },
            )
        }
        if (bmp == null || waiting) CircularProgressIndicator(color = GalleryAccent)
    }
}

/**
 * Video page rendered on a [TextureView] + [MediaPlayer] so the surface follows Compose's
 * [graphicsLayer] scale and translation during swipe-down (unlike a SurfaceView-backed VideoView),
 * with Compose playback controls that don't fight vertical swipes or HorizontalPager.
 */
@Composable
private fun GalleryVideoPage(
    uri: Uri,
    isCurrent: Boolean,
    showControls: Boolean,
    onSingleTap: () -> Unit,
    onVerticalDrag: (Float) -> Unit,
    onVerticalDragCancel: () -> Unit,
    onSwipeDown: () -> Unit,
    onSwipeUp: () -> Unit,
) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val currentIsCurrent by rememberUpdatedState(isCurrent)

    var player by remember(uri) { mutableStateOf<MediaPlayer?>(null) }
    var prepared by remember(uri) { mutableStateOf(false) }
    var playing by remember(uri) { mutableStateOf(false) }
    var durationMs by remember(uri) { mutableIntStateOf(0) }
    var positionMs by remember(uri) { mutableIntStateOf(0) }
    var scrubbing by remember(uri) { mutableStateOf(false) }
    var videoAspect by remember(uri) { mutableFloatStateOf(9f / 16f) }

    LaunchedEffect(isCurrent, prepared, player) {
        val mp = player ?: return@LaunchedEffect
        if (!prepared) return@LaunchedEffect
        if (isCurrent) {
            if (!mp.isPlaying) {
                runCatching { mp.start() }
                playing = mp.isPlaying
            }
        } else {
            if (mp.isPlaying) {
                runCatching { mp.pause() }
                playing = false
            }
        }
    }

    LaunchedEffect(playing, scrubbing, player) {
        while (playing && !scrubbing) {
            player?.let { mp ->
                runCatching {
                    positionMs = mp.currentPosition
                    playing = mp.isPlaying
                }
            }
            delay(200)
        }
    }

    DisposableEffect(uri) {
        onDispose {
            runCatching { player?.release() }
            player = null
            prepared = false
            playing = false
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .pointerInput(uri) {
                detectTapGestures(onTap = { onSingleTap() })
            }
            .pointerInput(uri) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    var verticalLocked = false
                    var horizontalLocked = false
                    var totalDxPx = 0f
                    var totalDyPx = 0f
                    val pxPerDp = density.density.coerceAtLeast(1f)
                    val velocityTracker = VelocityTracker()
                    velocityTracker.addPosition(down.uptimeMillis, down.position)
                    do {
                        val event = awaitPointerEvent()
                        val pressed = event.changes.filter { it.pressed }
                        if (pressed.size > 1) {
                            if (verticalLocked) {
                                verticalLocked = false
                                onVerticalDragCancel()
                            }
                            horizontalLocked = true
                            totalDxPx = 0f
                            totalDyPx = 0f
                            velocityTracker.resetTracking()
                            continue
                        }
                        if (!horizontalLocked) {
                            val pan = event.calculatePan()
                            pressed.firstOrNull()?.let { velocityTracker.addPosition(it.uptimeMillis, it.position) }
                            totalDxPx += pan.x
                            totalDyPx += pan.y
                            val dxDp = totalDxPx / pxPerDp
                            val dyDp = totalDyPx / pxPerDp
                            if (!verticalLocked) {
                                if (abs(dyDp) > 12f && abs(dyDp) > abs(dxDp) * 1.25f) {
                                    verticalLocked = true
                                } else if (abs(dxDp) > 12f && abs(dxDp) > abs(dyDp)) {
                                    horizontalLocked = true
                                }
                            }
                            if (verticalLocked) {
                                onVerticalDrag(dyDp.coerceAtLeast(0f))
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        }
                    } while (event.changes.any { it.pressed })

                    if (verticalLocked) {
                        val dxDp = totalDxPx / pxPerDp
                        val dyDp = totalDyPx / pxPerDp
                        val velYDp = velocityTracker.calculateVelocity().y / pxPerDp
                        when (GalleryGestures.classifyVerticalSwipe(dx = dxDp, dy = dyDp, velocityY = velYDp)) {
                            GalleryVerticalSwipe.DOWN -> onSwipeDown()
                            GalleryVerticalSwipe.UP -> onSwipeUp()
                            GalleryVerticalSwipe.NONE -> onVerticalDragCancel()
                        }
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        AndroidView(
            factory = { ctx ->
                TextureView(ctx).apply {
                    isOpaque = false
                    surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                        private var surface: Surface? = null

                        override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
                            val s = Surface(st)
                            surface = s
                            val mp = MediaPlayer()
                            runCatching {
                                mp.setDataSource(context, uri)
                                mp.setSurface(s)
                                mp.setOnVideoSizeChangedListener { _, w, h ->
                                    if (w > 0 && h > 0) videoAspect = w.toFloat() / h.toFloat()
                                }
                                mp.setOnPreparedListener { ready ->
                                    if (ready.videoWidth > 0 && ready.videoHeight > 0) {
                                        videoAspect = ready.videoWidth.toFloat() / ready.videoHeight.toFloat()
                                    }
                                    durationMs = ready.duration.coerceAtLeast(0)
                                    prepared = true
                                    if (currentIsCurrent) {
                                        ready.start()
                                        playing = true
                                    }
                                }
                                mp.setOnCompletionListener {
                                    playing = false
                                    positionMs = durationMs
                                }
                                mp.prepareAsync()
                                player = mp
                            }.onFailure {
                                runCatching { mp.release() }
                            }
                        }

                        override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) = Unit

                        override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                            runCatching { player?.setSurface(null) }
                            surface?.release()
                            surface = null
                            return true
                        }

                        override fun onSurfaceTextureUpdated(st: SurfaceTexture) = Unit
                    }
                }
            },
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(videoAspect.coerceIn(0.3f, 3.5f)),
        )

        if (!prepared) {
            CircularProgressIndicator(color = GalleryAccent)
        }

        if (showControls && prepared) {
            Row(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(start = 16.dp, end = 16.dp, bottom = 76.dp)
                    .fillMaxWidth()
                    .background(Color(0xA6000000), RoundedCornerShape(12.dp))
                    .padding(horizontal = 10.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(
                    onClick = {
                        val mp = player ?: return@IconButton
                        runCatching {
                            if (mp.isPlaying) {
                                mp.pause()
                                playing = false
                            } else {
                                if (durationMs > 0 && positionMs >= durationMs - 150) mp.seekTo(0)
                                mp.start()
                                playing = true
                            }
                        }
                    },
                    modifier = Modifier.size(36.dp),
                ) {
                    if (playing) {
                        PauseIcon(tint = Color.White)
                    } else {
                        Icon(Icons.Filled.PlayArrow, contentDescription = tr("Play"), tint = Color.White)
                    }
                }

                Text(
                    text = GalleryPairing.formatDuration(positionMs / 1000.0),
                    color = Color.White,
                    fontSize = 11.sp,
                )

                Slider(
                    value = positionMs.toFloat().coerceIn(0f, durationMs.coerceAtLeast(1).toFloat()),
                    onValueChange = { next ->
                        scrubbing = true
                        positionMs = next.toInt()
                        runCatching { player?.seekTo(positionMs) }
                    },
                    onValueChangeFinished = { scrubbing = false },
                    valueRange = 0f..durationMs.coerceAtLeast(1).toFloat(),
                    colors = SliderDefaults.colors(
                        thumbColor = GalleryAccent,
                        activeTrackColor = GalleryAccent,
                        inactiveTrackColor = Color.White.copy(alpha = 0.3f),
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .padding(horizontal = 8.dp),
                )

                Text(
                    text = GalleryPairing.formatDuration(durationMs / 1000.0),
                    color = Color.White.copy(alpha = 0.75f),
                    fontSize = 11.sp,
                )
            }
        }
    }
}

/** Crisp two-bar pause icon drawn directly so we don't depend on material-icons-extended. */
@Composable
private fun PauseIcon(tint: Color) {
    Canvas(Modifier.size(18.dp)) {
        val barW = size.width * 0.26f
        val gap = size.width * 0.22f
        val left = (size.width - barW * 2f - gap) / 2f
        val radius = CornerRadius(barW * 0.25f, barW * 0.25f)
        drawRoundRect(tint, Offset(left, size.height * 0.14f), Size(barW, size.height * 0.72f), radius)
        drawRoundRect(tint, Offset(left + barW + gap, size.height * 0.14f), Size(barW, size.height * 0.72f), radius)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun GalleryGridView(
    store: GalleryStore,
    items: List<GalleryItemGroup>,
    loading: Boolean,
    sessionOnly: Boolean,
    filters: List<GalleryFilter>,
    marks: PhotoMarks,
    filter: GalleryFilter,
    selecting: Boolean,
    selectedIds: Set<String>,
    onFilterChange: (GalleryFilter) -> Unit,
    onToggleSelectMode: () -> Unit,
    onItemClick: (GalleryItemGroup) -> Unit,
    onItemLongClick: (GalleryItemGroup) -> Unit,
    onBatchShare: () -> Unit,
    onBatchWifi: () -> Unit,
    onBatchDelete: () -> Unit,
    onSelect: (List<GalleryItemGroup>) -> Unit,
    onDeleteRejected: (List<GalleryItemGroup>) -> Unit,
    onPaste: () -> Unit,
    onPresets: () -> Unit,
    onToPhotos: () -> Unit,
    onDismiss: () -> Unit,
    timelapses: @Composable () -> Unit,
) {
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    val currentOnDismiss by rememberUpdatedState(onDismiss)
    var pullDownDp by remember { mutableFloatStateOf(0f) }

    val pullToDismiss = remember(density) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                // Unwind pull-down offset before the grid scrolls upward.
                if (available.y < 0f && pullDownDp > 0f) {
                    val pullPx = pullDownDp * density.density
                    val consumedY = available.y.coerceAtLeast(-pullPx)
                    pullDownDp = ((pullPx + consumedY) / density.density).coerceAtLeast(0f)
                    return Offset(0f, consumedY)
                }
                return Offset.Zero
            }

            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput && available.y > 0f) {
                    pullDownDp = (pullDownDp + available.y / density.density).coerceAtMost(220f)
                    return Offset(0f, available.y)
                }
                return Offset.Zero
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (pullDownDp >= 90f) {
                    pullDownDp = 0f
                    currentOnDismiss()
                } else {
                    pullDownDp = 0f
                }
                return Velocity.Zero
            }
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .graphicsLayer { translationY = with(density) { (pullDownDp * 0.45f).dp.toPx() } },
    ) {
        // Top bar with subtle drag handle; dragging down dismisses back to camera.
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(GallerySurface)
                .statusBarsPadding()
                .pointerInput(Unit) {
                    var totalDyPx = 0f
                    val pxPerDp = density.density.coerceAtLeast(1f)
                    detectVerticalDragGestures(
                        onDragStart = { totalDyPx = 0f },
                        onVerticalDrag = { _, dy ->
                            totalDyPx += dy
                            pullDownDp = (totalDyPx / pxPerDp).coerceIn(0f, 220f)
                        },
                        onDragCancel = {
                            totalDyPx = 0f
                            pullDownDp = 0f
                        },
                        onDragEnd = {
                            val dyDp = totalDyPx / pxPerDp
                            totalDyPx = 0f
                            pullDownDp = 0f
                            if (GalleryGestures.classifyVerticalSwipe(dx = 0f, dy = dyDp) == GalleryVerticalSwipe.DOWN) {
                                onDismiss()
                            }
                        },
                    )
                },
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                modifier = Modifier
                    .padding(top = 6.dp)
                    .width(36.dp)
                    .height(4.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(Color.White.copy(alpha = 0.28f)),
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Filled.Close, contentDescription = tr("Close"), tint = Color.White)
                }
                Text(
                    text = Edition.FOLDER,
                    color = Color.White,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f),
                )
                if (items.isNotEmpty()) {
                    TextButton(onClick = onToggleSelectMode) {
                        Text(
                            text = if (selecting) tr("Done") else tr("Select"),
                            color = GalleryAccent,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }

        if (sessionOnly) {
            Text(
                text = tr("Showing photos from this session. Unlock to browse earlier shots."),
                color = Color(0xFFB5B5BD),
                fontSize = 12.sp,
                modifier = Modifier
                    .fillMaxWidth()
                    .background(GalleryRaised)
                    .padding(horizontal = 14.dp, vertical = 8.dp),
            )
        }

        if (filters.size > 1) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for (opt in filters) {
                    val active = opt == filter
                    val label = when (opt) {
                        GalleryFilter.ALL -> tr("All")
                        GalleryFilter.PHOTOS -> tr("Photos")
                        GalleryFilter.RAW -> "RAW"
                        GalleryFilter.VIDEO -> tr("Video")
                        GalleryFilter.KEPT -> tr("Kept")
                        GalleryFilter.TIMELAPSES -> tr("Timelapses")
                        GalleryFilter.PRIVATE -> tr("Only in RawBoy")
                    }
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(7.dp))
                            .background(if (active) GalleryAccent else GalleryRaised)
                            .clickable { onFilterChange(opt) }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    ) {
                        Text(
                            text = label,
                            color = if (active) GalleryAccentInk else Color.White,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }

        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (filter == GalleryFilter.TIMELAPSES) {
                timelapses()
            } else if (items.isEmpty()) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    if (loading) {
                        CircularProgressIndicator(color = GalleryAccent)
                    } else {
                        Text(tr("No photos yet"), color = Color(0xFF9A9AA2), fontSize = 15.sp)
                    }
                }
            } else {
                LazyVerticalGrid(
                    columns = GridCells.Fixed(3),
                    contentPadding = PaddingValues(bottom = if (selecting) 12.dp else 24.dp),
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    modifier = Modifier
                        .fillMaxSize()
                        .nestedScroll(pullToDismiss),
                ) {
                    items(items, key = { it.id }) { item ->
                        GalleryGridTile(
                            store = store,
                            item = item,
                            selecting = selecting,
                            selected = item.id in selectedIds,
                            mark = marks[item],
                            onClick = { onItemClick(item) },
                            onLongClick = {
                                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                onItemLongClick(item)
                            },
                        )
                    }
                }
            }
        }

        val kept = remember(items, marks) { marks.of(PhotoMark.KEEP, items) }
        val rejected = remember(items, marks) { marks.of(PhotoMark.REJECT, items) }
        if (!selecting && (kept.isNotEmpty() || rejected.isNotEmpty())) {
            Row(
                Modifier.fillMaxWidth().background(GallerySurface).navigationBarsPadding().padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                if (kept.isNotEmpty()) {
                    TextButton({ onSelect(kept) }) { Text(tr("Select Kept (%s)", kept.size), color = Color.White, fontWeight = FontWeight.SemiBold) }
                } else {
                    Spacer(Modifier)
                }
                if (rejected.isNotEmpty()) {
                    TextButton({ onDeleteRejected(rejected) }) {
                        Text(tr("Delete Rejected (%s)", rejected.size), color = GalleryDanger, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }

        if (selecting && items.any { it.id in selectedIds && !it.primary.isVideo }) {
            Row(Modifier.fillMaxWidth().background(GallerySurface).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (EditClipboard.edits != null) TextButton(onPaste) { Text(tr("Paste edits"), color = Color.White, fontWeight = FontWeight.SemiBold) }
                // Their names and pictures come from earlier photos.
                if (!sessionOnly) TextButton(onPresets) { Text(tr("Presets"), color = Color.White, fontWeight = FontWeight.SemiBold) }
                if (items.any { it.id in selectedIds && PrivatePhotos.isPrivate(it) }) {
                    TextButton(onToPhotos) { Text(tr("To Photos"), color = Color.White, fontWeight = FontWeight.SemiBold) }
                }
            }
        }

        if (selecting) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(GallerySurface)
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = onBatchShare, enabled = selectedIds.isNotEmpty()) {
                    Text(
                        tr("Export"),
                        color = if (selectedIds.isNotEmpty()) Color.White else Color.Gray,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                TextButton(onClick = onBatchWifi, enabled = selectedIds.isNotEmpty()) {
                    Text(
                        tr("Wi-Fi"),
                        color = if (selectedIds.isNotEmpty()) Color.White else Color.Gray,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Spacer(Modifier.weight(1f))
                Text(
                    tr("%s selected", selectedIds.size),
                    color = Color(0xFFB5B5BD),
                    fontSize = 13.sp,
                )
                Spacer(Modifier.weight(1f))
                TextButton(onClick = onBatchDelete, enabled = selectedIds.isNotEmpty()) {
                    Text(
                        tr("Delete"),
                        color = if (selectedIds.isNotEmpty()) GalleryDanger else Color.Gray,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun GalleryGridTile(
    store: GalleryStore,
    item: GalleryItemGroup,
    selecting: Boolean,
    selected: Boolean,
    mark: PhotoMark?,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
) {
    var thumb by remember(item.id) { mutableStateOf<Bitmap?>(null) }
    val edited by store.edits.edited.collectAsStateWithLifecycle()
    LaunchedEffect(item.id, store.editStamp(item, edited)) {
        thumb = store.loadThumbnail(item)
    }

    Box(
        modifier = Modifier
            .aspectRatio(1f)
            .background(GalleryRaised)
            .then(if (selected) Modifier.border(2.5.dp, GalleryAccent) else Modifier)
            .combinedClickable(onClick = onClick, onLongClick = onLongClick),
    ) {
        thumb?.let { bmp ->
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = item.primary.displayName,
                contentScale = ContentScale.Crop,
                alpha = if (mark == PhotoMark.REJECT) 0.35f else 1f,
                modifier = Modifier.fillMaxSize(),
            )
        }

        if (mark != null) {
            Icon(
                if (mark == PhotoMark.KEEP) Icons.Filled.Check else Icons.Filled.Close,
                contentDescription = tr(if (mark == PhotoMark.KEEP) "Kept" else "Rejected"),
                tint = if (mark == PhotoMark.KEEP) GalleryAccentInk else Color.White,
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(4.dp)
                    .background(if (mark == PhotoMark.KEEP) GalleryAccent else GalleryDanger, CircleShape)
                    .padding(3.dp)
                    .size(12.dp),
            )
        }

        if (item.kind != GalleryMediaKind.PHOTO || PrivatePhotos.isPrivate(item)) {
            Row(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(4.dp)
                    .background(Color(0x99000000), RoundedCornerShape(4.dp))
                    .padding(horizontal = 5.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                if (item.kind == GalleryMediaKind.VIDEO) {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = Color.White, modifier = Modifier.size(11.dp))
                    Text(
                        GalleryPairing.formatDuration(item.primary.durationSeconds),
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                } else {
                    Text(
                        GalleryPairing.badge(item) + if (PrivatePhotos.isPrivate(item)) " ▣" else "",
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }

        if (store.isEdited(item, edited)) {
            Icon(
                Icons.Filled.Edit,
                contentDescription = tr("Edited"),
                tint = Color.White,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(4.dp)
                    .background(Color(0x99000000), RoundedCornerShape(4.dp))
                    .padding(3.dp)
                    .size(12.dp),
            )
        }

        if (selecting) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(6.dp)
                    .size(22.dp)
                    .clip(CircleShape)
                    .background(if (selected) GalleryAccent else Color(0x88000000))
                    .border(1.5.dp, if (selected) GalleryAccent else Color.White, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                if (selected) {
                    Icon(Icons.Filled.Check, contentDescription = null, tint = GalleryAccentInk, modifier = Modifier.size(14.dp))
                }
            }
        }
    }
}

@Composable
private fun GalleryExifSheetContent(store: GalleryStore, item: GalleryItemGroup) {
    var exif by remember(item.id) { mutableStateOf<GalleryExif?>(null) }
    LaunchedEffect(item.id) {
        exif = store.loadExif(item)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 20.dp, vertical = 8.dp),
    ) {
        Text(tr("Info"), color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(12.dp))
        val info = exif
        if (info == null) {
            Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = GalleryAccent, modifier = Modifier.size(28.dp))
            }
        } else {
            ExifRow(tr("File"), info.fileName)
            ExifRow(tr("Format"), info.formatBadge)
            ExifRow(tr("Date"), formatFullDate(info.capturedAtMs))
            info.dimensions?.let { ExifRow(tr("Dimensions"), it) }
            info.fileSize?.let { ExifRow(tr("Size"), it) }
            info.duration?.let { ExifRow(tr("Duration"), it) }
            info.camera?.let { ExifRow(tr("Camera"), it) }
            info.lens?.let { ExifRow(tr("Lens"), it) }
            info.exposure?.let { ExifRow(tr("Exposure"), it) }
            info.location?.let { ExifRow(tr("Location"), it) }
        }
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun ExifRow(label: String, value: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 8.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, color = Color(0xFF9A9AA2), fontSize = 14.sp)
        Spacer(Modifier.width(16.dp))
        Text(value, color = Color.White, fontSize = 14.sp)
    }
    HorizontalDivider(color = Color(0xFF333338))
}

/** Crisp 3×3 grid icon drawn directly so we don't depend on material-icons-extended. */
@Composable
private fun GridIcon(tint: Color, modifier: Modifier = Modifier) {
    Canvas(modifier.size(18.dp)) {
        val gap = size.width * 0.12f
        val cell = (size.width - gap * 2f) / 3f
        val radius = CornerRadius(cell * 0.2f, cell * 0.2f)
        for (row in 0..2) {
            for (col in 0..2) {
                drawRoundRect(
                    color = tint,
                    topLeft = Offset(col * (cell + gap), row * (cell + gap)),
                    size = Size(cell, cell),
                    cornerRadius = radius,
                )
            }
        }
    }
}

private fun formatShortDate(ms: Long): String =
    DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(ms))

private fun formatFullDate(ms: Long): String =
    DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.MEDIUM).format(Date(ms))
