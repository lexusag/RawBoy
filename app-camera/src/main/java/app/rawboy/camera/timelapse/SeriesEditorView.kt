package app.rawboy.camera.timelapse

import android.content.Context
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.awaitLongPressOrCancellation
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.edit.DialButton
import app.rawboy.camera.edit.EditRuler
import app.rawboy.camera.edit.LookCard
import app.rawboy.camera.edit.PlateButton
import app.rawboy.camera.gallery.allows
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeCritical
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.PlateFill
import app.rawboy.camera.ui.SelectedFill
import app.rawboy.lens.FrameAspect
import app.rawboy.view.RedoIcon
import app.rawboy.view.UndoIcon
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val EditorBg = Color(0xFF0B0B0C)
private val SheetBg = Color(0xFF1C1C1E)
private val BAR = 48.dp
private val PANEL = 132.dp
private val TRIM = 60.dp
private val TABS = 48.dp
private val SIDE = 380.dp

private val Figures = TextStyle(fontFeatureSettings = "tnum")

/**
 * "The whole series": the picture, the strip with its trim, and four tabs. One edit is every frame's. [exports]: opened from the
 * tile's menu for its export alone. [sessionSeries] as in [SeriesNotices]. Port of iOS `SeriesEditorView`.
 */
@Composable
internal fun SeriesEditorView(manifest: TimelapseManifest, exports: Boolean, sessionSeries: Set<String>?, onClose: () -> Unit) {
    val context = LocalContext.current
    val model = remember(manifest.id) { SeriesEditorModel(context, manifest) }
    DisposableEffect(model) { onDispose { model.close() } }
    val job by SeriesExports.job.collectAsStateWithLifecycle()
    var exporting by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf(SeriesExports.job.value?.id == manifest.id) }
    val ready = model.state != null
    // Asked for from the gallery: once the first frame is read, as the export needs the develop.
    LaunchedEffect(ready) { if (ready && exports && SeriesExports.job.value == null) exporting = true }
    LaunchedEffect(job == null) { if (job == null) progress = false }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { tree ->
        if (tree != null) {
            SeriesExports.copyOriginals(context, model.manifest, tree)
            progress = SeriesExports.job.value?.id == manifest.id
        }
    }
    BackHandler(onBack = onClose)

    Box(Modifier.fillMaxSize().background(EditorBg).pointerInput(Unit) { detectTapGestures {} }) {
        BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
            val wide = maxWidth > maxHeight
            Stage(model, Modifier.fillMaxSize().padding(top = BAR, bottom = if (wide) 0.dp else TRIM + PANEL + TABS, end = if (wide) SIDE else 0.dp))
            TopBar(model, onClose) { if (job?.id == manifest.id) progress = true else exporting = true }
            Column(if (wide) Modifier.align(Alignment.BottomEnd).width(SIDE) else Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
                TrimBar(model, Modifier.fillMaxWidth().height(TRIM).padding(horizontal = 16.dp, vertical = 8.dp))
                Box(Modifier.fillMaxWidth().height(PANEL).alpha(if (ready) 1f else 0.4f)) {
                    if (ready) {
                        when (model.tab) {
                            SeriesTab.LOOK -> Looks(model)
                            SeriesTab.ADJUST -> Adjust(model)
                            SeriesTab.CLIP -> Clip(model)
                            SeriesTab.CROP -> Crop(model)
                        }
                    }
                }
                Tabs(model)
            }
            SeriesNotices(sessionSeries, Modifier.align(Alignment.TopCenter).padding(top = BAR + 8.dp, start = 16.dp, end = 16.dp))
        }
    }
    if (exporting) {
        ExportSheet(model, onFiles = {
            exporting = false
            folder.launch(null)
        }, onDismiss = { exporting = false }) { kind ->
            exporting = false
            model.stop()
            model.exportState?.let { SeriesExports.start(context, kind, model.manifest, it) }
            progress = SeriesExports.job.value?.id == manifest.id
        }
    }
    if (progress) job?.let { ProgressSheet(it, model.series.fps) { progress = false } }
}

// ---- The bar ----

@Composable
private fun TopBar(model: SeriesEditorModel, onClose: () -> Unit, onExport: () -> Unit) {
    val ready = model.state != null
    Row(Modifier.fillMaxWidth().height(BAR).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClose) { Icon(Icons.Filled.Close, tr("Close"), tint = Color.White) }
        IconButton(model::undo, enabled = model.canUndo) { Icon(UndoIcon, tr("Undo"), tint = Color.White.copy(alpha = if (model.canUndo) 1f else 0.3f)) }
        IconButton(model::redo, enabled = model.canRedo) { Icon(RedoIcon, tr("Redo"), tint = Color.White.copy(alpha = if (model.canRedo) 1f else 0.3f)) }
        Text(
            tr("The whole series"), color = PanelNote, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, textAlign = TextAlign.Center,
            modifier = Modifier.weight(1f),
        )
        var menu by remember { mutableStateOf(false) }
        Box {
            IconButton({ menu = true }, enabled = ready) { Icon(Icons.Filled.MoreVert, tr("More"), tint = Color.White) }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text(tr("Back to how it was shot")) }, enabled = model.edited, onClick = {
                    menu = false
                    model.resetAll()
                })
            }
        }
        Box(
            Modifier.padding(end = 8.dp).alpha(if (ready) 1f else 0.35f).clip(CircleShape).background(SelectedFill)
                .clickable(enabled = ready, role = Role.Button, onClick = onExport).heightIn(min = 36.dp).padding(horizontal = 16.dp),
            contentAlignment = Alignment.Center,
        ) { Text(tr("Export"), color = OnSelected, fontSize = 14.sp, fontWeight = FontWeight.SemiBold) }
    }
}

// ---- The picture ----

@Composable
private fun Stage(model: SeriesEditorModel, modifier: Modifier) {
    Box(modifier, contentAlignment = Alignment.Center) {
        val picture = model.picture
        when {
            picture != null -> {
                val moving = model.tab == SeriesTab.CROP && model.cropped
                Box(
                    Modifier.aspectRatio(picture.width.toFloat() / picture.height, matchHeightConstraintsFirst = picture.height > picture.width)
                        // Held: the series as it was shot, as in the photo editor. With a crop open the finger moves the cut.
                        .pointerInput(moving) {
                            if (moving) {
                                detectDragGestures(onDragEnd = model::endDrag, onDragCancel = model::endDrag) { change, by ->
                                    change.consume()
                                    model.moveCrop(by.x / size.width, by.y / size.height)
                                }
                            } else {
                                awaitEachGesture {
                                    val down = awaitFirstDown()
                                    if (awaitLongPressOrCancellation(down.id) == null) return@awaitEachGesture
                                    model.compare(true)
                                    try {
                                        waitForUpOrCancellation()
                                    } finally {
                                        model.compare(false)
                                    }
                                }
                            }
                        },
                ) {
                    Image(picture.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
                    Tag(IntervalText.frames(model.count) + " · " + IntervalText.name(model.series.format), Modifier.align(Alignment.TopStart))
                    Tag(tr(if (model.comparing) "as shot" else "preview"), Modifier.align(Alignment.TopEnd))
                }
            }
            model.missing -> Text(tr("The frames can't be opened."), color = PanelNote, fontSize = 15.sp, textAlign = TextAlign.Center, modifier = Modifier.padding(32.dp))
            else -> CircularProgressIndicator(color = Color.White)
        }
        if (model.state != null) {
            val label = tr(if (model.playing) "Pause" else "Play")
            Box(
                Modifier.align(Alignment.BottomCenter).padding(bottom = 4.dp).heightIn(min = 48.dp).clickable(role = Role.Button, onClick = model::togglePlay)
                    .semantics { contentDescription = label },
                contentAlignment = Alignment.Center,
            ) {
                Row(Modifier.clip(CircleShape).background(NoticeSurface).heightIn(min = 32.dp).padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (model.playing) {
                        Row(Modifier.size(16.dp).padding(3.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                            repeat(2) { Box(Modifier.width(3.dp).fillMaxHeight().background(Color.White)) }
                        }
                    } else {
                        Icon(Icons.Filled.PlayArrow, null, Modifier.size(16.dp), tint = Color.White)
                    }
                    Spacer(Modifier.width(5.dp))
                    Text(IntervalForecast.clock(model.clock.toInt()), color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, style = Figures)
                }
            }
        }
    }
}

@Composable
private fun Tag(text: String, modifier: Modifier) {
    Box(modifier.padding(8.dp).clip(CircleShape).background(NoticeSurface).heightIn(min = 24.dp).padding(horizontal = 10.dp), contentAlignment = Alignment.Center) {
        Text(text, color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

/** The series as a strip of ten frames. Near a handle the finger trims, between them it goes through the frames. */
@Composable
private fun TrimBar(model: SeriesEditorModel, modifier: Modifier) {
    val start = model.series.trimStart.toFloat()
    val end = model.series.trimEnd.toFloat()
    val from by rememberUpdatedState(start)
    val to by rememberUpdatedState(end)
    val ready = model.state != null
    BoxWithConstraints(
        modifier.pointerInput(ready) {
            if (!ready) return@pointerInput
            awaitEachGesture {
                val down = awaitFirstDown()
                val w = size.width.toFloat()
                val reach = 28.dp.toPx()
                val x = down.position.x
                val left = kotlin.math.abs(x - from * w)
                val right = kotlin.math.abs(x - to * w)
                val handle = minOf(left, right) <= reach
                val isStart = handle && left <= right
                val grab = if (isStart) from * w - x else to * w - x
                // A handle waits for a sideways move, so that a touch alone changes nothing.
                val first = if (handle) awaitHorizontalTouchSlopOrCancellation(down.id) { c, _ -> c.consume() } ?: return@awaitEachGesture else down
                if (handle) model.beginTrim()
                fun at(px: Float) {
                    val v = ((px + if (handle) grab else 0f) / w).toDouble()
                    if (!handle) model.scrub(v) else if (isStart) model.setTrimStart(v) else model.setTrimEnd(v)
                }
                var last = first.position.x
                try {
                    at(last)
                    drag(down.id) {
                        if (it.positionChange().x != 0f) {
                            it.consume()
                            last = it.position.x
                            at(last)
                        }
                    }
                } finally {
                    if (handle) model.endTrim() else model.scrub((last / w).toDouble(), resting = true)
                }
            }
        },
    ) {
        val w = maxWidth
        Row(Modifier.fillMaxSize().clip(RoundedCornerShape(8.dp)).background(PlateFill)) {
            for (frame in model.strip) Image(frame.asImageBitmap(), null, Modifier.weight(1f).fillMaxHeight(), contentScale = ContentScale.Crop)
        }
        // What the trim drops, dimmed.
        Box(Modifier.width(w * start).fillMaxHeight().background(Color.Black.copy(alpha = 0.6f)))
        Box(Modifier.offset(x = w * end).width(w * (1 - end)).fillMaxHeight().background(Color.Black.copy(alpha = 0.6f)))
        Box(Modifier.offset(x = w * start).width(w * (end - start)).fillMaxHeight().border(3.dp, HeldYellow, RoundedCornerShape(8.dp)))
        Handle(w * start, start, tr("Trim start")) { v -> trimBy(model) { setTrimStart(v) } }
        Handle(w * end - 12.dp, end, tr("Trim end")) { v -> trimBy(model) { setTrimEnd(v) } }
        val at = (model.index + 0.5f) / maxOf(1, model.count)
        Box(Modifier.offset(x = w * at - 1.5.dp, y = (-4).dp).width(3.dp).height(maxHeight + 8.dp).background(Color.White, CircleShape))
    }
}

private fun trimBy(model: SeriesEditorModel, change: SeriesEditorModel.() -> Unit) {
    model.beginTrim()
    model.change()
    model.endTrim()
}

@Composable
private fun Handle(x: androidx.compose.ui.unit.Dp, value: Float, label: String, onSet: (Double) -> Unit) {
    Box(
        Modifier.offset(x = x).width(12.dp).fillMaxHeight().background(HeldYellow, RoundedCornerShape(6.dp)).semantics {
            contentDescription = label
            progressBarRangeInfo = ProgressBarRangeInfo(value, 0f..1f)
            setProgress { to ->
                // Each step is 2% of the series.
                onSet((value + if (to > value) 0.02f else -0.02f).toDouble())
                true
            }
        },
        contentAlignment = Alignment.Center,
    ) { Box(Modifier.width(2.dp).height(16.dp).background(Color.Black.copy(alpha = 0.6f), CircleShape)) }
}

// ---- The tabs ----

@Composable
private fun Tabs(model: SeriesEditorModel) {
    Row(Modifier.fillMaxWidth().height(TABS).padding(horizontal = 12.dp)) {
        for (t in SeriesTab.entries) {
            val on = t == model.tab
            val edited = when (t) {
                SeriesTab.LOOK -> model.state?.look != null
                SeriesTab.ADJUST -> model.adjusted
                SeriesTab.CLIP -> model.series.every != 1 || model.series.fps != IntervalForecast.CLIP_FPS
                SeriesTab.CROP -> model.cropped
            }
            val note = if (edited) tr("Edited") else ""
            Box(
                Modifier.weight(1f).fillMaxHeight().padding(vertical = 4.dp).clip(RoundedCornerShape(10.dp)).background(if (on) PlateFill else Color.Transparent)
                    .selectable(on, role = Role.Tab) { model.tab = t }.semantics { stateDescription = note },
                contentAlignment = Alignment.Center,
            ) {
                Text(tr(t.title), color = if (on) Color.White else PanelNote, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                if (edited) Box(Modifier.align(Alignment.TopEnd).padding(8.dp).size(5.dp).background(HeldYellow, CircleShape))
            }
        }
    }
}

@Composable
private fun Looks(model: SeriesEditorModel) {
    val list = rememberLazyListState()
    LaunchedEffect(model) { list.scrollToItem((LookCard.ALL.indexOfFirst(model::isPicked) - 1).coerceAtLeast(0)) }
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center) {
        LazyRow(Modifier.fillMaxWidth().padding(horizontal = 8.dp), list) {
            items(LookCard.ALL, key = { it.id }) { card ->
                PlateButton(if (card.pick == null) tr(card.title) else card.title, picked = model.isPicked(card)) { model.pick(card) }
            }
        }
        Text(tr("The look is the same on every frame of the series."), color = PanelNote, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp))
    }
}

@Composable
private fun Adjust(model: SeriesEditorModel) {
    val d = model.dial.let { if (it in model.dials) it else model.dials.first() }
    // A film brings another kind of grain with it.
    LaunchedEffect(d) { model.pickDial(d) }
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center) {
        Row(Modifier.fillMaxWidth().height(56.dp).horizontalScroll(rememberScrollState()).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            for (dial in model.dials) {
                DialButton(tr(dial.title), dial.text(model.value(dial), turning = dial == d && model.dragging), dial == d, !model.isHome(dial)) { model.pickDial(dial) }
            }
        }
        Row(Modifier.fillMaxWidth().height(56.dp), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.width(48.dp))
            EditRuler(d, tr(d.title), model.value(d), model.homeValue(d), model.range(d), true, model::beginDrag, model::turn, model::endDrag, Modifier.weight(1f))
            Box(Modifier.size(48.dp)) {
                if (!model.isHome(d)) IconButton({ model.reset(d) }) { Icon(Icons.Filled.Refresh, tr("Reset %s", tr(d.title)), Modifier.size(22.dp), tint = Color.White) }
            }
        }
    }
}

@Composable
private fun Clip(model: SeriesEditorModel) {
    Row(Modifier.fillMaxSize().padding(horizontal = 12.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(tr("Frames per second"), color = PanelNote, fontSize = 12.sp, modifier = Modifier.padding(start = 4.dp))
            Row {
                for (rate in TimelapseManifest.Series.RATES) PlateButton("$rate", picked = model.series.fps == rate) { model.applySeries { it.copy(fps = rate) } }
            }
            Text(tr("Which frames to take"), color = PanelNote, fontSize = 12.sp, modifier = Modifier.padding(start = 4.dp))
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                for (step in TimelapseManifest.Series.STEPS) {
                    val title = tr(if (step == 1) "All" else if (step == 2) "Every 2nd" else "Every 4th")
                    PlateButton(title, picked = model.series.every == step) { model.applySeries { it.copy(every = step) } }
                }
            }
        }
        Column(Modifier.semantics(mergeDescendants = true) {}, horizontalAlignment = Alignment.End) {
            Text(tr("Clip"), color = PanelNote, fontSize = 12.sp)
            Text(IntervalForecast.clock(model.clipSeconds.toInt()), color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.SemiBold, style = Figures)
        }
    }
}

@Composable
private fun Crop(model: SeriesEditorModel) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center) {
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp)) {
            PlateButton(tr("As shot"), picked = !model.cropped) { model.pickShape(FrameAspect.FULL) }
            for (a in listOf(FrameAspect.SIXTEEN_NINE, FrameAspect.SQUARE, FrameAspect.FOUR_FIVE, FrameAspect.CINEMA)) {
                PlateButton(a.id, picked = model.cropped && model.shape == a) { model.pickShape(a) }
            }
        }
        Text(
            tr("Drag the picture to choose what stays in the frame."), color = PanelNote, fontSize = 12.sp,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp).alpha(if (model.cropped) 1f else 0f),
        )
    }
}

// ---- Export ----

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Sheet(onDismiss: () -> Unit, content: @Composable () -> Unit) {
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = SheetBg, contentColor = Color.White) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) { content() }
    }
}

@Composable
private fun ExportSheet(model: SeriesEditorModel, onFiles: () -> Unit, onDismiss: () -> Unit, onStart: (SeriesExportKind) -> Unit) {
    val context = LocalContext.current
    val series = model.series
    // Which of them are there already with these very edits.
    val made by produceState(emptySet<SeriesExportKind>(), model.manifest) {
        val state = model.exportState ?: return@produceState
        val store = IntervalRecorder.storeOf(context)
        value = withContext(Dispatchers.IO) { SeriesExportKind.entries.filterTo(HashSet()) { SeriesExports.isMade(store, it, model.manifest, state, model.count) } }
    }
    val pace = remember { IntervalRecorder.paceOf(context.applicationContext) }
    fun time(kind: SeriesExportKind): String {
        if (kind in made) return tr("ready")
        val frames = model.picked.size
        return IntervalText.time(pace.seconds(series.format, kind, if (kind == SeriesExportKind.GIF) SeriesGif.frames(frames, series.fps) else frames))
    }
    Sheet(onDismiss) {
        Text(tr("Export"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        Text(
            IntervalText.frames(model.picked.size) + " · " + tr("clip %s", IntervalForecast.clock(model.clipSeconds.toInt())) + " · " + tr("%s fps", series.fps),
            color = PanelNote, fontSize = 13.sp,
        )
        Column(Modifier.clip(RoundedCornerShape(14.dp)).background(Color(0xFF2B2B2D))) {
            ExportRow(tr("Fast video"), "1080p · " + time(SeriesExportKind.FAST)) { onStart(SeriesExportKind.FAST) }
            ExportRow(tr("Final video"), "4K · " + time(SeriesExportKind.FINAL)) { onStart(SeriesExportKind.FINAL) }
            ExportRow("GIF", tr("%s px · %s fps", SeriesGif.WIDTH, SeriesGif.FPS) + " · " + time(SeriesExportKind.GIF)) { onStart(SeriesExportKind.GIF) }
            ExportRow(tr("Originals to Files"), "${model.count} ${series.format.extension.uppercase()} · ≈ ${IntervalText.size(context, model.manifest.bytes)}", onFiles)
        }
        Text(
            tr("The time is approximate and depends on how warm the phone is. When the video or the GIF is ready, you can save it or share it."),
            color = PanelNote, fontSize = 12.sp,
        )
        if (model.clipSeconds > SeriesGif.MAX_SECONDS) Text(tr("A GIF holds at most 30 seconds: the rest is cut."), color = PanelNote, fontSize = 12.sp)
    }
}

@Composable
private fun ExportRow(title: String, detail: String, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).heightIn(min = 52.dp).padding(start = 14.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
        Text(detail, color = PanelNote, fontSize = 13.sp, style = Figures)
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(20.dp), tint = PanelNote)
    }
}

@Composable
private fun WideButton(text: String, main: Boolean, enabled: Boolean = true, onClick: () -> Unit) = Button(
    onClick, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = enabled,
    colors = ButtonDefaults.buttonColors(
        containerColor = if (main) SelectedFill else PlateFill, contentColor = if (main) OnSelected else Color.White, disabledContainerColor = PlateFill,
        disabledContentColor = PanelNote,
    ),
) { Text(text, fontWeight = FontWeight.SemiBold) }

@Composable
private fun ProgressSheet(job: SeriesExports.Job, fps: Int, onHide: () -> Unit) {
    var stopping by remember { mutableStateOf(false) }
    DisposableEffect(Unit) {
        SeriesExports.watched = true
        onDispose { SeriesExports.watched = false }
    }
    Sheet(onHide) {
        Text(SeriesExports.title(job), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        val sort = when (job.kind) {
            SeriesExportKind.FAST -> "1080p"
            SeriesExportKind.FINAL -> "4K"
            else -> null
        }
        if (sort != null) Text("$sort · " + tr("%s fps", fps), color = PanelNote, fontSize = 13.sp)
        Text("${(job.fraction * 100).toInt()}%", fontSize = 24.sp, fontWeight = FontWeight.SemiBold, style = Figures)
        LinearProgressIndicator({ job.fraction }, Modifier.fillMaxWidth(), color = HeldYellow, trackColor = PlateFill)
        Text(
            tr("%s of %s frames", job.done, job.total) + (job.left?.let { " · " + tr("%s left", IntervalText.span(it)) } ?: ""),
            color = PanelNote, fontSize = 13.sp, style = Figures,
        )
        Text(
            if (job.hot) tr("The phone is too hot. The export goes on by itself when it cools down.")
            else tr("You can close this: the export goes on. The series' tile shows how far it is."),
            color = PanelNote, fontSize = 12.sp,
        )
        WideButton(tr("Hide"), false, onClick = onHide)
        TextButton({ stopping = true }, Modifier.fillMaxWidth()) { Text(tr("Stop the export"), color = NoticeCritical) }
    }
    if (stopping) {
        AlertDialog(
            onDismissRequest = { stopping = false },
            title = { Text(tr("Stop the export?")) },
            text = { Text(tr("The next export starts over.")) },
            confirmButton = {
                TextButton({
                    stopping = false
                    SeriesExports.cancel()
                    onHide()
                }) { Text(tr("Stop"), color = NoticeCritical) }
            },
            dismissButton = { TextButton({ stopping = false }) { Text(tr("Go on")) } },
        )
    }
}

/** The finished file: into the phone's gallery, or to another app. Closed without a choice nothing is lost: it is kept with the series. [sessionSeries] as in [SeriesNotices]. */
@Composable
internal fun SeriesReadySheet(sessionSeries: Set<String>?) {
    val ready by SeriesExports.ready.collectAsStateWithLifecycle()
    val offered by SeriesExports.offered.collectAsStateWithLifecycle()
    val file = ready?.takeIf { offered && sessionSeries.allows(it.series) } ?: return
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var saving by remember(file.file) { mutableStateOf(false) }
    Sheet(SeriesExports::closeReady) {
        Text(tr(if (file.kind == SeriesExportKind.GIF) "The GIF is ready" else "The video is ready"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        Text(file.name + " · " + IntervalText.size(context, remember(file.file) { file.file.length() }), color = PanelNote, fontSize = 13.sp)
        WideButton(tr(if (file.saved) "Saved to Photos" else if (saving) "Saving…" else "Save to Photos"), true, enabled = !saving && !file.saved) {
            saving = true
            scope.launch {
                SeriesExports.save(context, file)
                saving = false
            }
        }
        WideButton(tr("Share"), false) { share(context, file) }
        Text(tr("The file also stays with the series."), color = PanelNote, fontSize = 12.sp)
    }
}

private fun share(context: Context, ready: SeriesExports.Ready) {
    val uri = SeriesExports.uriOf(context, ready)
    val send = Intent(Intent.ACTION_SEND).setType(ready.kind.mime).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = android.content.ClipData.newRawUri(null, uri)
    context.startActivity(Intent.createChooser(send, null))
}

/**
 * What a series' export has to say: that the file is ready, or why it isn't. Stays until it is closed. [sessionSeries]: over the
 * lock screen, the series it may speak of; null: all.
 */
@Composable
internal fun SeriesNotices(sessionSeries: Set<String>?, modifier: Modifier = Modifier) {
    val notices by SeriesExports.notices.collectAsStateWithLifecycle()
    val ready by SeriesExports.ready.collectAsStateWithLifecycle()
    val offered by SeriesExports.offered.collectAsStateWithLifecycle()
    Column(modifier.widthIn(max = 360.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        ready?.takeIf { !offered && sessionSeries.allows(it.series) }?.let { file ->
            Card(tr(if (file.kind == SeriesExportKind.GIF) "The GIF is ready" else "The video is ready"), tr("Save or share"), { SeriesExports.offered.value = true }, SeriesExports::closeReady)
        }
        for (notice in notices) if (sessionSeries.allows(notice.series)) Card(notice.text, null, {}) { SeriesExports.closeNotice(notice) }
    }
}

@Composable
private fun Card(text: String, action: String?, onAction: () -> Unit, onClose: () -> Unit) {
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Color(0xFF2B2B2D)).padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, color = Color.White, fontSize = 14.sp, modifier = Modifier.weight(1f).padding(vertical = 12.dp))
        if (action != null) TextButton(onAction) { Text(action, color = HeldYellow, fontWeight = FontWeight.SemiBold) }
        IconButton(onClose) { Icon(Icons.Filled.Close, tr("Close"), Modifier.size(18.dp), tint = Color.White) }
    }
}
