package app.rawboy.auto.ui

import android.graphics.Bitmap
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.PrimaryTabRow
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import app.rawboy.view.ExtendChips
import app.rawboy.view.PhotoWithControls
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.auto.AutoPhoto
import app.rawboy.auto.AutoViewModel
import app.rawboy.auto.LookMode
import app.rawboy.auto.UndoState
import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.FilmLooks
import app.rawboy.auto.looks.Look
import app.rawboy.auto.looks.LookApplier
import app.rawboy.auto.looks.Looks
import app.rawboy.develop.CropAspect
import app.rawboy.develop.CropMath
import app.rawboy.develop.ExtendSides
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.crop
import app.rawboy.develop.withCrop
import app.rawboy.develop.withoutCrop
import app.rawboy.gl.ShaderParams
import app.rawboy.session.SkinState
import app.rawboy.view.CompactSlider
import app.rawboy.view.CropOverlay
import app.rawboy.view.DevelopPreview
import app.rawboy.view.HelpButton
import app.rawboy.view.RedoIcon
import app.rawboy.view.UndoIcon
import app.rawboy.view.ZOOM_HINT_TEXT
import app.rawboy.view.rememberPanAndPinch
import app.rawboy.view.rememberZoomHint
import app.rawboy.view.zoomLabel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DetailScreen(
    vm: AutoViewModel,
    id: String,
    snackbar: SnackbarHostState,
    pickPreset: (Set<String>) -> Unit = {},
) {
    val photos by vm.photos.collectAsStateWithLifecycle()
    val photo = photos.firstOrNull { it.id == id } ?: return
    val analysis = photo.analysis ?: return
    val export by vm.export.collectAsStateWithLifecycle()
    val exportSettings by vm.exportSettings.collectAsStateWithLifecycle()
    var exportSheet by remember { mutableStateOf(false) }
    val ready by vm.sessionReady.collectAsStateWithLifecycle()
    val cached by vm.cachedPreview.collectAsStateWithLifecycle()
    val session = vm.session
    val preview by session.preview.collectAsStateWithLifecycle()
    val zoomCenter by session.zoomCenter.collectAsStateWithLifecycle()
    val zoomScale by session.zoomScale.collectAsStateWithLifecycle()
    val detail by session.detail.collectAsStateWithLifecycle()
    val lutData by session.lutData.collectAsStateWithLifecycle()
    val filmData by session.filmData.collectAsStateWithLifecycle()
    val lensInfo by session.lensInfo.collectAsStateWithLifecycle()
    val base by session.base.collectAsStateWithLifecycle()
    val bloomSources by session.bloomSources.collectAsStateWithLifecycle()
    val bokehSource by session.bokehSource.collectAsStateWithLifecycle()
    val flareSource by session.flareSource.collectAsStateWithLifecycle()
    val skin by session.skin.collectAsStateWithLifecycle()
    val retouchMap by session.retouchMap.collectAsStateWithLifecycle()
    val skinMask = (skin as? SkinState.Ready)?.mask
    val undoStates by vm.undoStates.collectAsStateWithLifecycle()
    val frameColor by vm.frameColor.collectAsStateWithLifecycle()
    val framePx = with(LocalDensity.current) { FRAME_WIDTH.roundToPx() }
    val scope = rememberCoroutineScope()
    var showAuto by remember { mutableStateOf(false) }
    var pickingWhite by remember { mutableStateOf(false) }
    var shortSideSprockets by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(id) { pickingWhite = false }
    // Crop & rotate: the photo shows whole with a crop frame on it. The shape lock is UI only (portrait null = follow the frame).
    var cropping by rememberSaveable { mutableStateOf(false) }
    val cropAspect by vm.cropAspect.collectAsStateWithLifecycle() // kept for the session: the next photo opens with it
    var cropPortrait by rememberSaveable { mutableStateOf<Boolean?>(null) }
    // Extend: the tool shows the frame with room around the chosen sides and the crop may reach into it (the canvas is filled).
    var cropSideBits by rememberSaveable { mutableIntStateOf(0) }
    val sidesNow = ExtendSides.fromBits(cropSideBits).union(photo.adjust.crop?.sides ?: ExtendSides.NONE)
    val extendOn = sidesNow.any
    LaunchedEffect(id) {
        cropping = false
        cropPortrait = null
        cropSideBits = 0
    }
    val loaded = ready == id
    val cropFrame = if (loaded) photo.params?.let { session.lensFor(it.withoutCrop()) } else null
    val cropPortraitNow = cropPortrait ?: (cropFrame?.let { it.frameHeight > it.frameWidth } ?: false)
    val cropRatio = cropFrame?.let { cropAspect.ratio(it.frameWidth, it.frameHeight, cropPortraitNow) }
    // Photos that can be opened, in grid order.
    val pages = remember(photos) { photos.filter { it.analysis != null } }
    // The pager reads pages through this state: its page count and keys update at different times as photos finish
    // analysing, so a captured list can be shorter than the count it is asked for.
    val currentPages by rememberUpdatedState(pages)
    val pagerState = rememberPagerState(pages.indexOfFirst { it.id == id }.coerceAtLeast(0)) { currentPages.size }
    val currentId by rememberUpdatedState(id)
    // A swipe opens its photo once it settles, so passing photos aren't decoded.
    LaunchedEffect(pagerState) {
        snapshotFlow { pagerState.settledPage }.collect { page ->
            currentPages.getOrNull(page)?.id?.let { if (it != currentId) vm.openDetail(it) }
        }
    }
    // Keep the pager on the selected photo (e.g. when photos before it finish analysing).
    LaunchedEffect(id, pages) {
        val index = pages.indexOfFirst { it.id == id }
        if (index >= 0 && index != pagerState.currentPage && !pagerState.isScrollInProgress) {
            pagerState.scrollToPage(index)
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = vm::closeDetail) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                title = {
                    Column {
                        Text(photo.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        val index = pages.indexOfFirst { it.id == id }
                        if (pages.size > 1 && index >= 0) {
                            Text(
                                "${index + 1} / ${pages.size}",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                },
                actions = {
                    val undo = undoStates[id] ?: UndoState()
                    IconButton(onClick = { vm.undo(id) }, enabled = export == null && undo.canUndo) {
                        Icon(UndoIcon, contentDescription = "Undo")
                    }
                    IconButton(onClick = { vm.redo(id) }, enabled = export == null && undo.canRedo) {
                        Icon(RedoIcon, contentDescription = "Redo")
                    }
                    // Apply to all and Remove share a menu: the bar is full on phones and the name needs the room.
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        IconButton(onClick = { menu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "More")
                        }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            DropdownMenuItem(
                                text = { Text("Crop & rotate") },
                                onClick = {
                                    menu = false
                                    if (zoomCenter != null) session.exitZoom() // the crop tool works on the fit view
                                    cropping = true
                                    // A remembered shape other than Original / Free shapes the frame at once, so the chip and the frame agree.
                                    val f = cropFrame
                                    if (f != null && photo.adjust.crop == null && cropAspect != CropAspect.FREE && cropAspect != CropAspect.ORIGINAL) {
                                        val ratio = cropAspect.ratio(f.frameWidth, f.frameHeight, cropPortraitNow)
                                        vm.setCrop(id, CropMath.withAspect(CropMath.FULL, ratio, f.frameWidth, f.frameHeight, sidesNow), force = true)
                                    }
                                },
                                enabled = loaded && export == null,
                            )
                            DropdownMenuItem(
                                text = { Text("Apply RawBoy preset…") },
                                onClick = { menu = false; pickPreset(setOf(id)) },
                                enabled = export == null,
                            )
                            DropdownMenuItem(
                                text = { Text("Apply to all") },
                                onClick = { menu = false; vm.applyLookToAll(id) },
                                enabled = export == null && photos.size > 1,
                            )
                            DropdownMenuItem(
                                text = { Text("Remove from batch") },
                                onClick = { menu = false; vm.removeOpened(id) },
                                leadingIcon = { Icon(Icons.Default.Delete, contentDescription = null) },
                                enabled = export == null,
                            )
                        }
                    }
                    Button(onClick = { exportSheet = true }, enabled = loaded && export == null) { Text("Export") }
                    HelpButton("RawBoy Auto", AUTO_HELP, licences = true)
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        // The looks and sliders under the photo in portrait, beside it in landscape.
        PhotoWithControls(
            maxPanelHeight = SLIDER_ROW * 3 + 8.dp,
            fixedPanelHeight = true,
            modifier = Modifier
                .padding(padding)
                .fillMaxSize(),
            photo = { photoModifier ->
                // Swipe between the batch's photos. Only the shown photo is decoded (one GL surface);
                // neighbours show their grid thumbnails until they settle and open.
                Box(
                    photoModifier
                        .background(Color(0xFF121212))
                        .onSizeChanged { session.setViewSize(it.width, it.height, framePx) },
                ) {
                    HorizontalPager(
                        state = pagerState,
                        modifier = Modifier.fillMaxSize(),
                        // Drags pan the zoomed view; an export holds the photo still.
                        userScrollEnabled = zoomCenter == null && export == null && !cropping,
                        key = { currentPages.getOrNull(it)?.id ?: it },
                    ) { page ->
                        val pagePhoto = currentPages.getOrNull(page) ?: return@HorizontalPager
                        // Until the raw is decoded, the photo's cached preview shows its develop (no 100% view yet).
                        val cachedImage = cached?.takeIf { pagePhoto.id == id && !loaded && it.first == id }?.second
                        val shownParams = (if (showAuto && loaded) analysis.autoBase else photo.params ?: analysis.autoBase)
                            .let { if (cropping) it.withCrop(CropMath.extendedView(sidesNow)) else it }
                        val cachedParams by produceState<ShaderParams?>(null, cachedImage, shownParams) {
                            value = cachedImage?.let { vm.cachedShaderParams(id, shownParams) }
                        }
                        // Inset by the frame so the photo doesn't move when the decoded preview replaces it,
                        // and framed as the preview will be, so the frame doesn't blink out while it renders.
                        val thumbnail = @Composable {
                            pagePhoto.thumbnail?.let {
                                Box(Modifier.fillMaxSize().padding(FRAME_WIDTH), contentAlignment = Alignment.Center) {
                                    Image(
                                        it.asImageBitmap(), pagePhoto.name,
                                        Modifier
                                            .aspectRatio(it.width.toFloat() / it.height)
                                            .drawBehind {
                                                val f = framePx.toFloat()
                                                drawRect(
                                                    Color(frameColor.level, frameColor.level, frameColor.level),
                                                    topLeft = Offset(-f, -f), size = Size(size.width + 2 * f, size.height + 2 * f),
                                                )
                                            },
                                        contentScale = ContentScale.Fit,
                                    )
                                }
                            }
                        }
                        Box(Modifier.fillMaxSize()) {
                            val live = pagePhoto.id == id && loaded
                            val quickParams = cachedParams.takeIf { cachedImage != null }
                            if (live || quickParams != null) {
                                // One call site for both, so the GL view stays when the decoded preview replaces the cached one.
                                val shaderParams = if (live) {
                                    // Press and hold shows the auto develop without the look.
                                    val shown = shownParams
                                    remember(shown, lutData, filmData, lensInfo, base, bloomSources, bokehSource, flareSource, skinMask, retouchMap) {
                                        session.shaderParams(
                                            shown, analysis.defaults, lutData.takeIf { shown.lut != null },
                                            film = filmData.takeIf { shown.film != null },
                                        )
                                    }
                                } else {
                                    quickParams!!
                                }
                                DevelopPreview(
                                    if (live) preview else cachedImage, shaderParams, zoomCenter.takeIf { live }, detail.takeIf { live },
                                    framePx, frameColor, Modifier.fillMaxSize(), zoomScale = zoomScale,
                                    // Each photo swiped to gets a new GL view, empty until it has built its program
                                    // and drawn: the thumbnail stays over it until then, so the photo doesn't blink out.
                                    placeholder = {
                                        Box(Modifier.fillMaxSize().background(Color(0xFF121212))) { thumbnail() }
                                    },
                                )
                                if (live && cropping && zoomCenter == null) {
                                    CropOverlay(
                                        shaderParams.lens.outputWidth, shaderParams.lens.outputHeight,
                                        CropMath.toView(photo.adjust.crop ?: CropMath.FULL, sidesNow),
                                        cropRatio, framePx, { vm.setCrop(id, CropMath.fromView(it, sidesNow)) }, Modifier.matchParentSize(),
                                        snapTo = if (extendOn) CropMath.toView(CropMath.FULL, sidesNow) else null,
                                    )
                                }
                            }
                            if (!live && quickParams != null) {
                                CircularProgressIndicator(
                                    Modifier
                                        .align(Alignment.TopEnd)
                                        .padding(12.dp)
                                        .size(20.dp),
                                    strokeWidth = 2.dp,
                                )
                            } else if (live && cropping) {
                                // The crop frame takes the touches; no zoom, compare or tap-to-pick meanwhile.
                            } else if (live) {
                                val zoomed = zoomCenter != null
                                // One finger pans only while zoomed: otherwise the drag belongs to the pager. Two fingers
                                // pinch-zoom from the whole photo too.
                                val panAndPinch = rememberPanAndPinch(zoomed, session::pan) { x, y, f -> session.zoomBy(x, y, f, framePx) }
                                Box(
                                    Modifier
                                        .matchParentSize()
                                        .pointerInput(framePx) {
                                            detectTapGestures(
                                                onDoubleTap = { session.toggleZoom(it.x, it.y, framePx) },
                                                onTap = {
                                                    if (pickingWhite) {
                                                        pickingWhite = false
                                                        vm.pickWhite(id, it.x, it.y, framePx)
                                                    } else {
                                                        vm.onPreviewTap(it.x, it.y, framePx)
                                                    }
                                                },
                                                onPress = {
                                                    val compare = scope.launch {
                                                        delay(COMPARE_DELAY_MS)
                                                        showAuto = true
                                                    }
                                                    tryAwaitRelease()
                                                    compare.cancel()
                                                    showAuto = false
                                                },
                                            )
                                        }
                                        .then(panAndPinch),
                                )
                                if (showAuto || zoomed) {
                                    Label(
                                        when {
                                            !showAuto -> zoomLabel(zoomScale)
                                            photo.edits != null -> "Without edits"
                                            photo.preset != null -> "Without preset"
                                            else -> "Without look"
                                        },
                                        Modifier.align(Alignment.TopStart),
                                    )
                                }
                                // Qualified: inside this Box the ColumnScope overload would win.
                                androidx.compose.animation.AnimatedVisibility(
                                    rememberZoomHint(preview, zoomCenter),
                                    Modifier.align(Alignment.BottomCenter),
                                    enter = fadeIn(),
                                    exit = fadeOut(),
                                ) {
                                    Label(ZOOM_HINT_TEXT, Modifier)
                                }
                            } else {
                                // Until the raw is decoded, show the grid thumbnail.
                                thumbnail()
                                if (pagePhoto.id == id) CircularProgressIndicator(Modifier.align(Alignment.Center))
                            }
                        }
                    }
                    export?.let { e ->
                        LinearProgressIndicator(
                            progress = { e.current },
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .fillMaxWidth(),
                        )
                    }
                }
            },
        ) { panel ->
            if (cropping) {
                CropPanel(
                    photo.adjust, cropAspect, cropPortraitNow, sidesNow,
                    onSides = { next ->
                        cropSideBits = next.bits
                        if (next != sidesNow) photo.adjust.crop?.let { vm.setCrop(id, CropMath.within(it, next), force = true) }
                    },
                    modifier = panel,
                    onAspect = { aspect, toPortrait ->
                        vm.setCropAspect(aspect)
                        cropPortrait = toPortrait
                        cropFrame?.let { f ->
                            val ratio = aspect.ratio(f.frameWidth, f.frameHeight, toPortrait)
                            vm.setCrop(id, CropMath.withAspect(photo.adjust.crop ?: CropMath.FULL, ratio, f.frameWidth, f.frameHeight, sidesNow), force = true)
                        }
                    },
                    onRotate = {
                        vm.rotate(setOf(id), it)
                        cropPortrait = cropPortrait?.not() // a locked shape turns with the picture
                    },
                    onStraighten = { vm.setStraighten(id, it) },
                    onReset = {
                        cropSideBits = 0
                        vm.setCropAspect(CropAspect.ORIGINAL)
                        cropPortrait = null
                        vm.resetCrop(id)
                    },
                    onDone = { cropping = false },
                )
                return@PhotoWithControls
            }
            val preset = photo.preset
            if (photo.edits != null) {
                // RawBoy's own develop of this photo, crop, masks and light leaks included, in place of the look strip.
                ReplacedLook(AutoPhoto.EDITS_NAME, "Sent from RawBoy · ${editsSummary(photo.edits)}") {
                    TextButton(onClick = { vm.removeEdits(id) }, enabled = export == null) { Text("Use a look") }
                }
            } else if (preset != null) {
                // A RawBoy preset develops this photo in place of the look strip.
                ReplacedLook(preset.name, "RawBoy preset · ${groupSummary(preset)}") {
                    Row {
                        TextButton(onClick = { pickPreset(setOf(id)) }, enabled = export == null) { Text("Change") }
                        TextButton(onClick = { vm.removePhotoPreset(id) }, enabled = export == null) { Text("Use a look") }
                    }
                }
            } else {
                // Each photo keeps one pick per mode.
                ModeSwitch(
                    photo.mode, { vm.setMode(id, it) },
                    Modifier
                        .fillMaxWidth()
                        .padding(start = 12.dp, end = 12.dp, top = 8.dp),
                )
                LookStrip(vm, photo)
            }
            // Look: the look and the two everyday controls; Adjust: every adjustment (those two again, then the offsets from the auto develop).
            // The tab stays when swiping to another photo.
            var tab by rememberSaveable { mutableIntStateOf(0) }
            // Copy previous sits at the tabs' end, by the controls it changes (the top bar is full on phones).
            Row(verticalAlignment = Alignment.CenterVertically) {
                PrimaryTabRow(selectedTabIndex = tab, modifier = Modifier.weight(1f)) {
                    SmallTab("Look", tab == 0) { tab = 0; pickingWhite = false }
                    SmallTab("Adjust", tab == 1) { tab = 1; pickingWhite = false }
                }
                TextButton(
                    onClick = { vm.copyPrevious(id) },
                    enabled = export == null && vm.previousPhoto(id) != null,
                    modifier = Modifier.height(36.dp),
                    contentPadding = PaddingValues(horizontal = 12.dp),
                ) { Text("Copy previous", style = MaterialTheme.typography.labelLarge) }
            }
            // Under the photo, room for three sliders (the Look tab); Adjust scrolls. The photo keeps the rest of the
            // screen. Beside it, the rest of the panel's height.
            val scrollStates = List(2) { rememberScrollState() }
            Column(
                Modifier
                    .navigationBarsPadding()
                    .then(panel)
                    .verticalScroll(scrollStates[tab])
                    .padding(horizontal = 16.dp, vertical = 4.dp),
            ) {
                val a = photo.adjust
                if (tab == 0) {
                    if (preset == null && photo.edits == null) {
                        AutoSlider("Strength", photo.strength, 0f..100f, LookApplier.DEFAULT_STRENGTH) { vm.setStrength(id, it) }
                    }
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                    ) {
                        TextButton(onClick = { vm.rollFilmLeak(id, shortSideSprockets) }) { Text("🎲 Leak") }
                        FilterChip(
                            selected = shortSideSprockets,
                            onClick = { shortSideSprockets = !shortSideSprockets },
                            label = { Text("Short-side sprockets") },
                        )
                        if (photo.filmLeaks.isNotEmpty()) {
                            TextButton(onClick = { vm.clearFilmLeaks(id) }) { Text("Clear leak") }
                        }
                    }
                    AutoSlider("Brightness", a.brightness, -100f..100f, 0f) { v -> vm.setAdjust(id) { it.copy(brightness = v) } }
                    AutoSlider("Warmth", a.warmth, -100f..100f, 0f) { v -> vm.setAdjust(id) { it.copy(warmth = v) } }
                } else {
                    // Light and colour in pairs, side by side.
                    SliderPair(
                        { m -> AutoSlider("Brightness", a.brightness, -100f..100f, 0f, m) { v -> vm.setAdjust(id) { it.copy(brightness = v) } } },
                        { m -> AutoSlider("Contrast", a.contrast, -50f..50f, 0f, m) { v -> vm.setAdjust(id) { it.copy(contrast = v) } } },
                    )
                    AutoSlider("Luma contrast", a.lumaContrast, -50f..50f, 0f) { v -> vm.setAdjust(id) { it.copy(lumaContrast = v) } }
                    FilterChip(
                        selected = pickingWhite,
                        onClick = { pickingWhite = !pickingWhite },
                        label = { Text(if (pickingWhite) "Tap something neutral grey" else "Pick white balance") },
                    )
                    SliderPair(
                        { m -> AutoSlider("Warmth", a.warmth, -100f..100f, 0f, m) { v -> vm.setAdjust(id) { it.copy(warmth = v) } } },
                        { m -> AutoSlider("Tint", a.tint, -50f..50f, 0f, m) { v -> vm.setAdjust(id) { it.copy(tint = v) } } },
                    )
                    AutoSlider("Saturation", a.saturation, -100f..100f, 0f) { v -> vm.setAdjust(id) { it.copy(saturation = v) } }
                    AutoSlider("Grain", a.grain, -50f..50f, 0f) { v -> vm.setAdjust(id) { it.copy(grain = v) } }
                    AutoSlider("Denoise", a.denoise, -100f..100f, 0f) { v -> vm.setAdjust(id) { it.copy(denoise = v) } }
                }
            }
        }
    }

    if (exportSheet) {
        ExportSheet(
            count = 1,
            hasFilm = photo.mode == LookMode.FILM,
            settings = exportSettings,
            onChange = vm::setExportSettings,
            onDismiss = { exportSheet = false },
            onExport = {
                exportSheet = false
                vm.exportSelected()
            },
        )
    }
}

/** What develops the photo in place of the look strip (a RawBoy preset or RawBoy edits): [name], [detail], and [action]. */
@Composable
private fun ReplacedLook(name: String, detail: String, action: @Composable () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(start = 12.dp, end = 12.dp, top = 8.dp)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, MaterialTheme.shapes.small)
            .padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                detail,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        action()
    }
}

/** The photo-specific parts RawBoy edits carry, for the edits card ("crop, 2 masks, 1 light leak"). */
private fun editsSummary(e: DevelopParams): String {
    fun count(n: Int, one: String) = if (n == 1) "1 $one" else "$n ${one}s"
    val parts = buildList {
        if (e.crop != CropMath.FULL || e.straighten != 0f || e.perspectiveVertical != 0f || e.perspectiveHorizontal != 0f) add("crop")
        val masks = e.masks.count { !it.isIdentity && it.hasMask }
        if (masks > 0) add(count(masks, "mask"))
        if (e.masks.any { it.enabled && it.opacity > 0f && it.adjust.lensBlur > 0f }) add("lens blur")
        val leaks = e.leaks.count { !it.isIdentity }
        if (leaks > 0) add(count(leaks, "light leak"))
    }
    return parts.joinToString().ifEmpty { "every slider as set there" }
}

@Composable
private fun LookStrip(vm: AutoViewModel, photo: AutoPhoto) {
    val state = rememberLazyListState()
    val looks = if (photo.mode == LookMode.FILM) FilmLooks.ALL else Looks.ALL
    // Colour, experimental and black and white looks in sections (Looks.sections): the first chip of each carries
    // the section's heading, and a divider stands between them.
    val sections = Looks.sections(looks)
    val sectioned = sections.size > 1
    val ordered = sections.flatMap { it.second }
    LaunchedEffect(photo.id, photo.mode) {
        val i = ordered.indexOf(photo.activeLook).coerceAtLeast(0)
        // Each earlier section's divider is a list item too.
        val dividers = if (sectioned) sections.indexOfFirst { (_, l) -> photo.activeLook in l }.coerceAtLeast(0) else 0
        state.scrollToItem(i + dividers)
    }
    LazyRow(
        state = state,
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        sections.forEachIndexed { s, (group, list) ->
            if (s > 0) {
                item(key = "divider-${group.name}") { VerticalDivider(Modifier.height(LOOK_SIZE + LOOK_HEADING + 32.dp)) }
            }
            list.forEachIndexed { i, look ->
                val heading = when {
                    !sectioned -> null
                    i > 0 -> ""
                    else -> group.label
                }
                item(key = look.id) { LookChip(vm, photo, look, heading) }
            }
        }
    }
}

/** [heading]: the section's name above the first chip of a section, "" above the others, null with no sections. */
@Composable
private fun LookChip(vm: AutoViewModel, photo: AutoPhoto, look: Look, heading: String? = null) {
    // Keeps showing the previous thumbnail while a slider moves; re-renders once it rests.
    val thumb by produceState<Bitmap?>(null, photo.id, look.id, photo.adjust) {
        if (!vm.hasCurrentLookThumbnail(photo.id, look)) delay(400)
        value = vm.lookThumbnail(photo.id, look)
    }
    val selected = photo.activeLook.id == look.id
    Column(
        Modifier
            .width(LOOK_SIZE)
            .clickable { vm.setLook(photo.id, look) },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (heading != null) {
            // Wider than the chip: drawn on past its right edge, over the next chips' empty headings.
            Box(Modifier.fillMaxWidth().height(LOOK_HEADING)) {
                Text(
                    heading,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.primary,
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier.wrapContentWidth(Alignment.Start, unbounded = true),
                )
            }
        }
        Box(
            Modifier
                .size(LOOK_SIZE)
                .background(Color(0xFF1E1E1E))
                .border(
                    if (selected) BorderStroke(2.dp, MaterialTheme.colorScheme.primary) else BorderStroke(0.dp, Color.Transparent),
                ),
            contentAlignment = Alignment.Center,
        ) {
            thumb?.let { Image(it.asImageBitmap(), look.name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            val suggested = if (photo.mode == LookMode.FILM) photo.suggestedFilm else photo.suggested
            if (suggested.id == look.id) {
                Text(
                    "Suggested",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onPrimary,
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.85f))
                        .padding(vertical = 1.dp),
                    maxLines = 1,
                )
            }
        }
        // Two lines, so long stock names ("Double-X 5222") aren't cut off; always two so the strip doesn't jump.
        Text(
            look.name,
            style = MaterialTheme.typography.labelSmall,
            color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
            textAlign = TextAlign.Center,
            minLines = 2,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Slider with its value; double-tap the slider or tap the value to reset. */
@Composable
private fun AutoSlider(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    default: Float,
    pair: Modifier? = null,
    onChange: (Float) -> Unit,
) = if (pair != null) {
    CompactSlider(label, value, range, default, pair, rowHeight = SLIDER_PAIR_ROW, stacked = true, onChange = onChange)
} else {
    CompactSlider(label, value, range, default, rowHeight = SLIDER_ROW, labelWidth = 88.dp, valueWidth = 44.dp, onChange = onChange)
}

/** Two stacked sliders side by side; each gets the modifier that gives it half the row. */
@Composable
private fun SliderPair(left: @Composable (Modifier) -> Unit, right: @Composable (Modifier) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        left(Modifier.weight(1f))
        right(Modifier.weight(1f))
    }
}

@Composable
private fun SmallTab(text: String, selected: Boolean, onClick: () -> Unit) {
    Tab(
        selected = selected,
        onClick = onClick,
        modifier = Modifier.height(36.dp),
        text = { Text(text, style = MaterialTheme.typography.labelLarge) },
    )
}

@Composable
private fun Label(text: String, modifier: Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.labelMedium,
        modifier = modifier
            .padding(12.dp)
            .background(Color(0x99000000))
            .padding(horizontal = 8.dp, vertical = 4.dp),
    )
}

/** The frame around the photo in the fit view, as RawBoy's (grey, white or black: tap outside the photo). */
private val FRAME_WIDTH = 12.dp
private val LOOK_SIZE = 64.dp
private val LOOK_HEADING = 16.dp
private val SLIDER_ROW = 40.dp
private val SLIDER_PAIR_ROW = 48.dp
private const val COMPARE_DELAY_MS = 250L

/**
 * Auto's Crop & rotate: shapes, turning in quarter steps and the horizon slider; the frame is dragged on the photo.
 * Flip and perspective stay in RawBoy.
 */
@Composable
private fun CropPanel(
    adjust: Adjustments,
    aspect: CropAspect,
    portrait: Boolean,
    sides: ExtendSides,
    onSides: (ExtendSides) -> Unit,
    modifier: Modifier,
    onAspect: (CropAspect, Boolean) -> Unit,
    onRotate: (Int) -> Unit,
    onStraighten: (Float) -> Unit,
    onReset: () -> Unit,
    onDone: () -> Unit,
) {
    Column(
        Modifier
            .navigationBarsPadding()
            .then(modifier)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Crop & rotate", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            TextButton(onClick = onReset, enabled = adjust.crop != null || adjust.straighten != 0f || aspect != CropAspect.ORIGINAL || sides.any) { Text("Reset") }
            TextButton(onClick = onDone) { Text("Done") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(vertical = 4.dp)) {
            OutlinedButton(onClick = { onRotate(-1) }) { Text("↺  Left") }
            OutlinedButton(onClick = { onRotate(1) }) { Text("Right  ↻") }
            OutlinedButton(
                onClick = { onAspect(aspect, !portrait) },
                enabled = aspect != CropAspect.FREE && aspect != CropAspect.SQUARE,
            ) { Text(if (portrait) "Portrait" else "Landscape") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
            for (a in CropAspect.entries) {
                FilterChip(selected = a == aspect, onClick = { onAspect(a, portrait) }, label = { Text(a.label(portrait)) })
            }
        }
        ExtendChips(sides, onSides)
        CompactSlider(
            "Straighten", adjust.straighten, -45f..45f, 0f,
            rowHeight = SLIDER_ROW, labelWidth = 88.dp, valueWidth = 56.dp,
            format = { String.format(java.util.Locale.ROOT, "%+.1f°", if (kotlin.math.abs(it) < 0.05f) 0f else it) },
            onChange = onStraighten,
        )
        Text(
            "Drag the corners, edges or inside of the frame to crop. Straightening crops automatically so no empty corners show.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
