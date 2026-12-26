package app.rawboy.camera.edit

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Refresh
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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.CameraAccent
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.PanelLine
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.PanelText
import app.rawboy.camera.ui.PlateFill
import app.rawboy.camera.ui.SelectedFill
import app.rawboy.develop.CropAspect
import app.rawboy.develop.crop
import app.rawboy.develop.withoutCrop
import app.rawboy.gl.FrameColor
import app.rawboy.view.CropOverlay
import app.rawboy.view.DevelopPreview
import app.rawboy.view.HistogramView
import app.rawboy.view.RedoIcon
import app.rawboy.view.UndoIcon
import app.rawboy.view.rememberPanAndPinch
import app.rawboy.view.zoomLabel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Around the photo, as in the gallery. */
private val EditorBg = Color(0xFF121212)
private val BAR = 52.dp

/** Three rows and the tabs, the same height for every tab: the photo doesn't move when one is picked. */
private val PANEL = 212.dp
private val SIDE_PANEL = 340.dp
private const val COMPARE_DELAY_MS = 250L
private const val MESSAGE_MS = 2500L
private const val HISTOGRAM_DELAY_MS = 120L

/**
 * Gallery › Edit: the photo with its look, light and crop to turn by hand, saved as it goes (port of iOS `PhotoEditorView`).
 * The original file is never written to. [onEditInRawBoy]: RawBoy is installed and can take the photo; null without it.
 */
@Composable
internal fun PhotoEditorScreen(
    item: GalleryItemGroup,
    settings: CameraSettings,
    onExported: (android.net.Uri) -> Unit,
    onEditInRawBoy: (() -> Unit)?,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val model = remember(item.id) { PhotoEditorModel(context.applicationContext, item, settings, onExported) }
    DisposableEffect(model) { onDispose { model.close() } }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { model.saveNow() }

    var tab by remember { mutableStateOf(EditTab.ADJUST) }
    var showHistogram by remember { mutableStateOf(false) }
    var pickingWhite by remember { mutableStateOf(false) }

    // Leaving in the middle of a copy would leave half a file.
    BackHandler {
        when {
            model.exporting != null -> Unit
            pickingWhite -> pickingWhite = false
            else -> onClose()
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
                model, tab, pickingWhite, showHistogram,
                Modifier.fillMaxSize().padding(top = BAR, bottom = if (wide) 0.dp else PANEL, end = if (wide) SIDE_PANEL else 0.dp),
            )
            EditorBar(
                model, showHistogram, { showHistogram = !showHistogram }, onEditInRawBoy,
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
                        when (tab) {
                            EditTab.LOOK -> LookPanel(model)
                            EditTab.ADJUST -> AdjustPanel(model, pickingWhite) { pickingWhite = it }
                            EditTab.CROP -> CropPanel(model)
                        }
                    }
                    EditorTabs(model, tab) {
                        tab = it
                        pickingWhite = false
                        if (it == EditTab.CROP) model.session.exitZoom()
                    }
                }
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
    showHistogram: Boolean,
    onHistogram: () -> Unit,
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
                DropdownMenuItem(
                    { Text(if (showHistogram) tr("Hide histogram") else tr("Show histogram")) },
                    onClick = {
                        menu = false
                        onHistogram()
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

// ---- The photo ----

@Composable
private fun EditorPhoto(model: PhotoEditorModel, tab: EditTab, pickingWhite: Boolean, showHistogram: Boolean, modifier: Modifier) {
    val session = model.session
    val preview by session.preview.collectAsStateWithLifecycle()
    val base by session.base.collectAsStateWithLifecycle()
    val lens by session.lensInfo.collectAsStateWithLifecycle()
    val lut by session.lutData.collectAsStateWithLifecycle()
    val film by session.filmData.collectAsStateWithLifecycle()
    val bloom by session.bloomSources.collectAsStateWithLifecycle()
    val skin by session.skin.collectAsStateWithLifecycle()
    val detail by session.detail.collectAsStateWithLifecycle()
    val zoomCenter by session.zoomCenter.collectAsStateWithLifecycle()
    val zoomScale by session.zoomScale.collectAsStateWithLifecycle()
    val state = model.state
    val cropping = tab == EditTab.CROP
    val picking by rememberUpdatedState(pickingWhite)
    val scope = rememberCoroutineScope()
    var showShot by remember { mutableStateOf(false) }

    Box(modifier.onSizeChanged { session.setViewSize(it.width, it.height) }, contentAlignment = Alignment.Center) {
        if (state == null || preview == null) {
            if (model.failed) {
                Text(tr("This photo can't be opened"), color = PanelNote, fontSize = 15.sp)
            } else {
                CircularProgressIndicator(color = CameraAccent)
            }
            return@Box
        }
        val params = remember(state, cropping, showShot, lut, film, lens, base, bloom, skin) {
            // The crop tab has the whole photo, with the frame drawn over it.
            val p = if (cropping) state.params.withoutCrop() else state.params
            if (showShot) model.shotParams(p) else model.shaderParams(p, lut, film)
        }
        DevelopPreview(
            preview, params, zoomCenter, detail, 0, FrameColor.BLACK, Modifier.fillMaxSize(), zoomScale = zoomScale, overOtherSurface = true,
        )
        if (cropping && zoomCenter == null) {
            CropOverlay(
                params.lens.outputWidth, params.lens.outputHeight, state.params.crop, model.ratio(state.params), 0,
                model::setCrop, Modifier.matchParentSize(),
            )
        } else {
            val described = tr("Photo. Double tap for full size, hold for the photo as shot")
            Box(
                Modifier
                    .matchParentSize()
                    .semantics { contentDescription = described }
                    .pointerInput(model) {
                        detectTapGestures(
                            onDoubleTap = { if (!picking) session.toggleZoom(it.x, it.y, 0) },
                            onTap = { if (picking) model.pickWhite(it.x, it.y) },
                            onPress = {
                                val compare = scope.launch {
                                    delay(COMPARE_DELAY_MS)
                                    showShot = !picking
                                }
                                tryAwaitRelease()
                                compare.cancel()
                                showShot = false
                            },
                        )
                    }
                    .then(rememberPanAndPinch(zoomCenter != null, session::pan) { x, y, f -> session.zoomBy(x, y, f, 0) }),
            )
        }
        if (showHistogram) {
            LaunchedEffect(state, lut, film, base, bloom) {
                delay(HISTOGRAM_DELAY_MS)
                model.loadHistogram(model.shaderParams(state.params, lut, film))
            }
            HistogramView(model.histogram, Modifier.align(Alignment.TopEnd).padding(8.dp).size(112.dp, 64.dp))
        }
        val note = when {
            model.message != null -> model.message
            showShot -> tr("As shot")
            pickingWhite -> tr("Tap something that should be white or grey")
            zoomCenter != null -> zoomLabel(zoomScale)
            else -> null
        }
        note?.let {
            Text(
                it, color = Color.White, fontSize = 13.sp, textAlign = TextAlign.Center,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(12.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(NoticeSurface)
                    .semantics { liveRegion = LiveRegionMode.Polite }
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            )
        }
    }
}

// ---- The tabs ----

@Composable
private fun EditorTabs(model: PhotoEditorModel, tab: EditTab, onTab: (EditTab) -> Unit) {
    Row(Modifier.fillMaxWidth().height(48.dp), horizontalArrangement = Arrangement.Center) {
        for (t in EditTab.entries) {
            val name = when (t) {
                EditTab.LOOK -> tr("Look")
                EditTab.ADJUST -> tr("Adjust")
                EditTab.CROP -> tr("Crop")
            }
            val edited = model.isEdited(t)
            val note = if (edited) tr("Edited") else ""
            Column(
                Modifier
                    .fillMaxHeight()
                    .widthIn(min = 84.dp)
                    .selectable(t == tab, role = Role.Tab) { onTab(t) }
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

/** A value of a row: its name over its number. The picked one is yellow, a changed one white. */
@Composable
private fun DialButton(title: String, value: String, picked: Boolean, changed: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    val color = if (picked) HeldYellow else if (changed) Color.White else PanelNote
    Column(
        Modifier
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

/** A button of a row that isn't a value: Auto, More, a way back. */
@Composable
private fun PlateButton(text: String, picked: Boolean = false, onClick: () -> Unit) {
    Box(
        Modifier
            .padding(horizontal = 4.dp)
            .clip(CircleShape)
            .background(if (picked) SelectedFill else PlateFill)
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 36.dp)
            .padding(horizontal = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(text, color = if (picked) OnSelected else PanelText, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1)
    }
}

/** A row that scrolls between what stays at its ends. */
@Composable
private fun DialRow(start: (@Composable () -> Unit)? = null, end: (@Composable () -> Unit)? = null, content: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        start?.invoke()
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically, content = content)
        end?.invoke()
    }
}

/** The ruler with ↺ at its right, which is there only when there is something to take back. */
@Composable
private fun RulerRow(
    model: PhotoEditorModel,
    scale: RulerScale,
    title: String,
    value: Float,
    home: Float,
    range: ClosedFloatingPointRange<Float>,
    changed: Boolean,
    enabled: Boolean = true,
    onReset: () -> Unit,
    onTurn: (Float, Boolean) -> Unit,
) {
    Row(Modifier.fillMaxWidth().height(52.dp).padding(start = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        EditRuler(scale, title, value, home, range, enabled, model::startTurn, onTurn, model::endTurn, Modifier.weight(1f))
        Box(Modifier.size(48.dp)) {
            if (changed && enabled) IconButton(onReset) { Icon(Icons.Filled.Refresh, tr("Reset %s", title), tint = Color.White, modifier = Modifier.size(20.dp)) }
        }
    }
}

/** [dial]'s ruler, or none for an effect that is in a JPEG's pixels. */
@Composable
private fun DialRuler(model: PhotoEditorModel, dial: EditDial) {
    val p = model.state?.params ?: return
    val home = model.home
    RulerRow(
        model, dial, tr(dial.title), dial.value(p, home), dial.home(home), dial.range(home), changed = !dial.isHome(p, home),
        enabled = !dial.isBaked(model.bases.baked), onReset = { model.reset(dial) },
    ) { v, stepped -> model.set(dial, v, stepped) }
}

// ---- Adjust ----

@Composable
private fun AdjustPanel(model: PhotoEditorModel, picking: Boolean, onPicking: (Boolean) -> Unit) {
    val p = model.state?.params ?: return
    val home = model.home
    val raw = model.bases.raw
    var more by remember { mutableStateOf(false) }
    var chosen by remember { mutableStateOf(EditDial.EXPOSURE) }
    val row = when {
        picking -> EditDial.white(raw)
        more -> EditDial.REST
        else -> EditDial.main(raw, home)
    }
    // Another row, or a look without colour, may not have the dial that was picked.
    val dial = chosen.on(raw, home).takeIf { it in row } ?: row[0]
    Column {
        DialRow(
            start = {
                when {
                    picking -> PlateButton(tr("Done"), picked = true) { onPicking(false) }
                    more -> PlateButton("‹ " + tr("Adjust")) { more = false }
                    else -> PlateButton(tr("Auto")) { model.auto() }
                }
            },
            end = { if (!more && !picking) PlateButton(tr("More") + " ›") { more = true } },
        ) {
            for (d in row) {
                DialButton(tr(d.title), d.text(d.value(p, home)), d == dial, !d.isHome(p, home)) { chosen = d }
                if (more && !picking && d == EditDial.TINT) {
                    DialButton(tr("White balance"), tr("Pick"), picked = false, changed = false) { onPicking(true) }
                }
            }
        }
        DialRuler(model, dial)
    }
}

// ---- Look ----

@Composable
private fun LookPanel(model: PhotoEditorModel) {
    val state = model.state ?: return
    val home = model.home
    var effects by remember { mutableStateOf(false) }
    var chosen by remember { mutableStateOf(EditDial.GRAIN) }
    if (effects) {
        val row = EditDial.effects(home)
        val dial = chosen.on(model.bases.raw, home).takeIf { it in row } ?: row[0]
        Column {
            DialRow(start = { PlateButton("‹ " + tr("Looks")) { effects = false } }) {
                for (d in row) {
                    val baked = d.isBaked(model.bases.baked)
                    DialButton(
                        tr(d.title), if (baked) tr("In photo") else d.text(d.value(state.params, home)), d == dial, !d.isHome(state.params, home), !baked,
                    ) {
                        chosen = d
                        if (baked) model.message = tr("Already in this JPEG")
                    }
                }
            }
            DialRuler(model, dial)
        }
        return
    }
    val look = model.bases.look(state.look)
    Column {
        val at = LookCard.ALL.indexOfFirst { model.isPicked(it) }.coerceAtLeast(0)
        val list = rememberLazyListState(initialFirstVisibleItemIndex = (at - 1).coerceAtLeast(0))
        LazyRow(state = list, modifier = Modifier.fillMaxWidth().height(100.dp).padding(horizontal = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            itemsIndexed(LookCard.ALL, key = { _, c -> c.id }) { _, card -> LookCardView(model, card) }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                if (look != null && look.hasStrength) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.padding(start = 12.dp).width(64.dp)) {
                            Text(tr("Strength"), color = PanelNote, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(StrengthScale.text(look.strength), color = HeldYellow, style = TextStyle(fontSize = 13.sp, fontFeatureSettings = "tnum"))
                        }
                        EditRuler(
                            StrengthScale, tr("Strength"), look.strength, 0f, StrengthScale.RANGE, true, model::startTurn,
                            { v, _ -> model.setStrength(v) }, model::endTurn, Modifier.weight(1f),
                        )
                    }
                }
            }
            PlateButton(tr("Effects") + " ›") { effects = true }
        }
    }
}

@Composable
private fun LookCardView(model: PhotoEditorModel, card: LookCard) {
    val picked = model.isPicked(card)
    LaunchedEffect(model, card.id) { model.loadCard(card) }
    val title = if (card.pick == null) tr("As shot") else card.title
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (card.starts) Box(Modifier.padding(end = 8.dp).size(1.dp, 48.dp).background(PanelLine))
        Column(
            Modifier.width(72.dp).selectable(picked, role = Role.RadioButton) { model.pick(card) },
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                Modifier
                    .size(72.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(PlateFill)
                    .then(if (picked) Modifier.border(2.dp, HeldYellow, RoundedCornerShape(8.dp)) else Modifier),
            ) {
                model.cards[card.id]?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            }
            Text(
                title, color = if (picked) HeldYellow else PanelText, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 4.dp),
            )
        }
    }
}

// ---- Crop ----

@Composable
private fun CropPanel(model: PhotoEditorModel) {
    val p = model.state?.params ?: return
    var dial by remember { mutableStateOf(CropDial.STRAIGHTEN) }
    Column {
        DialRow {
            for (d in CropDial.entries) DialButton(tr(d.title), d.text(d.value(p)), d == dial, d.value(p) != d.value(model.shot)) { dial = d }
        }
        RulerRow(
            model, dial, tr(dial.title), dial.value(p), dial.value(model.shot), dial.range, changed = dial.value(p) != dial.value(model.shot),
            onReset = { model.reset(dial) },
        ) { v, stepped -> model.set(dial, v, stepped) }
        DialRow(
            end = {
                PlateButton(tr("Rotate")) { model.rotate() }
                PlateButton(tr("Flip")) { model.flip() }
            },
        ) {
            for (a in CropAspect.entries) {
                val label = when (a) {
                    CropAspect.FREE -> tr("Free")
                    CropAspect.ORIGINAL -> tr("Original")
                    else -> a.label(model.isPortrait(p))
                }
                PlateButton(label, picked = a == model.aspect) { model.pickAspect(a) }
            }
        }
    }
}
