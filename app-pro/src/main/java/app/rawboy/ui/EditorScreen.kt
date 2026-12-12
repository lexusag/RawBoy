@file:OptIn(ExperimentalMaterial3Api::class)

package app.rawboy.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.IntSize
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.develop.CropRect
import app.rawboy.develop.CropAspect
import app.rawboy.develop.CropMath
import app.rawboy.develop.ExtendSides
import app.rawboy.develop.Preset
import app.rawboy.develop.crop
import app.rawboy.develop.withCrop
import app.rawboy.develop.withoutCrop
import app.rawboy.gl.ShaderParams
import androidx.compose.ui.platform.LocalDensity
import app.rawboy.lut.LutRepository
import app.rawboy.view.CropOverlay
import app.rawboy.view.DevelopPreview
import app.rawboy.view.HistogramView
import app.rawboy.view.PhotoWithControls
import app.rawboy.view.ZOOM_HINT_TEXT
import app.rawboy.view.rememberPanAndPinch
import app.rawboy.view.rememberZoomHint
import app.rawboy.view.zoomLabel
import app.rawboy.session.SkinState
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun EditorScreen(vm: EditorViewModel) {
    val state by vm.state.collectAsStateWithLifecycle()
    val preview by vm.preview.collectAsStateWithLifecycle()
    val unhealedPreview by vm.unhealedPreview.collectAsStateWithLifecycle()
    val exportSettings by vm.exportSettings.collectAsStateWithLifecycle()
    val zoomCenter by vm.zoomCenter.collectAsStateWithLifecycle()
    val zoomScale by vm.zoomScale.collectAsStateWithLifecycle()
    val detail by vm.detail.collectAsStateWithLifecycle()
    val lutData by vm.lutData.collectAsStateWithLifecycle()
    val filmData by vm.filmData.collectAsStateWithLifecycle()
    val lensInfo by vm.lensInfo.collectAsStateWithLifecycle()
    val base by vm.base.collectAsStateWithLifecycle()
    val bloomSources by vm.bloomSources.collectAsStateWithLifecycle()
    val bokehSource by vm.bokehSource.collectAsStateWithLifecycle()
    val flareSource by vm.flareSource.collectAsStateWithLifecycle()
    val skin by vm.skin.collectAsStateWithLifecycle()
    val blemish by vm.blemish.collectAsStateWithLifecycle()
    val resolvedHealSources by vm.resolvedHealSources.collectAsStateWithLifecycle()
    val retouchMap by vm.retouchMap.collectAsStateWithLifecycle()
    val retouchWorking by vm.retouchWorking.collectAsStateWithLifecycle()
    val retouchFailed by vm.retouchFailed.collectAsStateWithLifecycle()
    val skinMask = (skin as? SkinState.Ready)?.mask
    val luts by vm.luts.collectAsStateWithLifecycle()
    val presets by vm.presets.collectAsStateWithLifecycle()
    val histogram by vm.histogram.collectAsStateWithLifecycle()
    val clipWarning by vm.clipWarning.collectAsStateWithLifecycle()
    val presetImport = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let(vm::importPresets)
    }
    // The presets an export picker was opened for (one, or all).
    var presetsToExport by remember { mutableStateOf<List<Preset>>(emptyList()) }
    val presetExport = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri != null) vm.exportPresets(uri, presetsToExport)
    }
    val presetActions = remember(vm) {
        PresetActions(
            apply = vm::applyPreset,
            save = vm::savePreset,
            update = { vm.updatePreset(it.id) },
            rename = { p, name -> vm.renamePreset(p.id, name) },
            delete = { vm.deletePreset(it.id) },
            deleteBatch = vm::deletePresets,
            export = { list ->
                presetsToExport = list
                presetExport.launch(if (list.size == 1) "${list[0].name}.rawboy.json" else "RawBoy presets.rawboy.json")
            },
            import = { presetImport.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) },
            sendToAuto = vm::sendPresetToAuto,
        )
    }
    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { tree ->
        tree?.let(vm::setUserLutFolder)
    }
    val scope = rememberCoroutineScope()
    val frameColor by vm.frameColor.collectAsStateWithLifecycle()
    val controlsTab by vm.controlsTab.collectAsStateWithLifecycle()
    val framePx = with(LocalDensity.current) { FRAME_WIDTH.roundToPx() }

    var showExport by remember { mutableStateOf(false) }
    var showOriginal by remember { mutableStateOf(false) }
    var mode by rememberSaveable { mutableStateOf(EditorMode.NONE) }
    val geometryMode = mode == EditorMode.GEOMETRY
    val presetsMode = mode == EditorMode.PRESETS
    val masksMode = mode == EditorMode.MASKS
    val leaksMode = mode == EditorMode.LEAKS
    val fxMode = mode == EditorMode.FX
    val healMode = mode == EditorMode.HEAL
    // Handles on the photo, also beyond it (the margin), in any overlay tool.
    val shapesMode = masksMode || leaksMode || fxMode || healMode
    // The histogram sits above the slider tabs, so only while they show (the tools replace them).
    val histogramShown = state.hasImage && mode == EditorMode.NONE
    // White balance picker: armed from the Color tab, the next tap on the photo picks.
    var pickingWhite by remember { mutableStateOf(false) }
    // Auto white balance: armed from the Color tab with a draggable extendable rectangle.
    var autoWb by remember { mutableStateOf(false) }
    var autoWbRect by remember { mutableStateOf(CropRect(0.15f, 0.15f, 0.85f, 0.85f)) }
    // Healing brush & Visual Check views (UI state; strokes live in params.healSpots).
    var selectedHealState by rememberSaveable { mutableStateOf<String?>(null) }
    var healBrush by remember { mutableStateOf(HealBrush()) }
    var healPinVisibility by rememberSaveable { mutableStateOf(HealPinVisibility.AUTO) }
    var retouchCheckMode by rememberSaveable { mutableStateOf(RetouchCheckMode.OFF) }
    var spotSensitivity by rememberSaveable { mutableStateOf(55f) }
    var portraitCheckView by rememberSaveable { mutableIntStateOf(0) }
    var pickingHealSource by remember { mutableStateOf(false) }
    var liveHealStrokeId by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(mode, state.fileName) {
        pickingWhite = false
        autoWb = false
        if (mode != EditorMode.HEAL) {
            retouchCheckMode = RetouchCheckMode.OFF
            pickingHealSource = false
        }
    }
    LaunchedEffect(controlsTab) {
        if (controlsTab != 1) {
            pickingWhite = false
            autoWb = false
        }
        if (controlsTab != 2) portraitCheckView = 0
    }
    // Masks (UI state; the layers themselves are in the params).
    var selectedLayer by rememberSaveable { mutableStateOf<String?>(null) }
    var maskTool by rememberSaveable { mutableStateOf(MaskTool.MOVE) }
    var showMask by rememberSaveable { mutableStateOf(false) }
    var paintAt by remember { mutableStateOf<Offset?>(null) }
    var sizeRing by remember { mutableStateOf(false) }
    var sizeRingAt by remember { mutableLongStateOf(0L) }
    LaunchedEffect(sizeRingAt) {
        if (sizeRingAt == 0L) return@LaunchedEffect
        sizeRing = true
        delay(SIZE_RING_MS)
        sizeRing = false
    }
    val brush by vm.brush.collectAsStateWithLifecycle()
    val layers = state.params.masks
    val selectedId = selectedLayer?.takeIf { id -> layers.any { it.id == id } } ?: layers.firstOrNull()?.id
    val healSpots = state.params.healSpots
    val selectedHeal = selectedHealState?.takeIf { id -> healSpots.any { it.id == id } }
    // Light leaks (UI state; the leaks are in the params). The overlay draws and drags them as radial shapes.
    var selectedLeakState by rememberSaveable { mutableStateOf<String?>(null) }
    var selectedFilmLeakState by rememberSaveable { mutableStateOf<String?>(null) }
    val leaks = state.params.leaks
    val filmLeaks = state.params.filmLeaks
    val selectedFilmLeak = when {
        selectedFilmLeakState != null && filmLeaks.any { it.id == selectedFilmLeakState } -> selectedFilmLeakState
        selectedLeakState != null && leaks.any { it.id == selectedLeakState } -> null
        else -> filmLeaks.lastOrNull()?.id
    }
    val selectedLeak = if (selectedFilmLeak != null) null else selectedLeakState?.takeIf { id -> leaks.any { it.id == id } } ?: leaks.lastOrNull()?.id
    val leakShapes = remember(leaks) { leaks.map { MaskLayer(it.id, "", enabled = it.enabled, shape = it.shape) } }
    val leakForms = remember(leaks) { leaks.associate { it.id to LeakForm(it.kind, it.bend, it.taper) } }
    // Light effects, the same way: radial shapes (an ellipse round the effect's box, no feather ring).
    var selectedFxState by rememberSaveable { mutableStateOf<String?>(null) }
    val effects = state.params.fx
    val selectedFx = selectedFxState?.takeIf { id -> effects.any { it.id == id } } ?: effects.lastOrNull()?.id
    val fxShapes = remember(effects) { effects.map { MaskLayer(it.id, "", enabled = it.enabled, shape = it.shape) } }
    val marginPx = with(LocalDensity.current) { if (shapesMode) MASK_MARGIN.roundToPx() else 0 }
    var viewSize by remember { mutableStateOf(IntSize.Zero) }
    // Crop shape lock (UI only; the crop itself is in the params). Portrait null = follow the frame.
    var cropAspect by rememberSaveable { mutableStateOf(CropAspect.FREE) }
    var cropPortrait by rememberSaveable { mutableStateOf<Boolean?>(null) }
    // Extend: the tool shows the frame with room around the chosen sides and the crop may reach into it (the canvas is filled).
    var cropSideBits by rememberSaveable { mutableIntStateOf(0) }
    val sidesNow = ExtendSides.fromBits(cropSideBits).union(state.params.crop.sides)
    val extendOn = sidesNow.any
    LaunchedEffect(state.fileName) {
        cropAspect = CropAspect.FREE
        cropPortrait = null
        cropSideBits = 0
        selectedLayer = null
        selectedLeakState = null
        selectedFilmLeakState = null
        selectedFxState = null
        selectedHealState = null
        pickingHealSource = false
        retouchCheckMode = RetouchCheckMode.OFF
        portraitCheckView = 0
    }
    val frame = vm.lensFor(state.params.withoutCrop())
    val portrait = cropPortrait ?: (frame.frameHeight > frame.frameWidth)
    val cropRatio = cropAspect.ratio(frame.frameWidth, frame.frameHeight, portrait)
    val snackbar = remember { SnackbarHostState() }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        uri?.let(vm::open)
    }
    val openFile = { picker.launch(arrayOf("*/*")) } // raw MIME types are inconsistent across providers

    LaunchedEffect(state.message) {
        state.message?.let {
            snackbar.showSnackbar(it)
            vm.consumeMessage()
        }
    }

    Scaffold(
        topBar = {
            EditorTopBar(
                fileName = state.fileName,
                info = state.info,
                enabled = state.hasImage && !state.busy,
                mode = mode,
                onOpen = openFile,
                onMode = {
                    if (it == EditorMode.GEOMETRY) vm.exitZoom() // the crop tool works on the fit view
                    mode = it
                },
                onReset = vm::reset,
                onAuto = vm::applyAuto,
                canUndo = state.canUndo,
                canRedo = state.canRedo,
                onUndo = vm::undo,
                onRedo = vm::redo,
                onExport = { showExport = true },
                canOpen = !state.busy,
            )
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        // Controls under the photo in portrait, beside it in landscape.
        PhotoWithControls(
            maxPanelHeight = PANEL_MAX,
            modifier = Modifier
                .padding(padding)
                .fillMaxSize(),
            photo = { photoModifier ->
                Box(
                    photoModifier
                        .background(Color(0xFF121212))
                        .onSizeChanged {
                            viewSize = it
                            vm.setViewSize(it.width, it.height, framePx)
                        },
                ) {
                    // Compare keeps the current rotation, flips and crop so the frame doesn't jump.
                    val edited = if (showOriginal) {
                        state.defaults.copy(
                            rotation = state.params.rotation,
                            flipHorizontal = state.params.flipHorizontal,
                            flipVertical = state.params.flipVertical,
                            straighten = state.params.straighten,
                            perspectiveVertical = state.params.perspectiveVertical,
                            perspectiveHorizontal = state.params.perspectiveHorizontal,
                            scale = state.params.scale,
                        ).withCrop(state.params.crop)
                    } else {
                        state.params
                    }
                    // The crop tool shows the whole frame with the crop drawn over it.
                    val shown = if (geometryMode) edited.withCrop(CropMath.extendedView(sidesNow)) else edited
                    val maskView = if (masksMode && showMask && !showOriginal) selectedId else null
                    val checkView = if (!showOriginal && maskView == null) {
                        when {
                            healMode -> retouchCheckMode.shaderCode(spotSensitivity)
                            mode == EditorMode.NONE -> portraitCheckView
                            else -> 0
                        }
                    } else {
                        0
                    }
                    val shownPreview = if (showOriginal) (unhealedPreview ?: preview) else preview
                    val shaderParams = remember(
                        shown, state.defaults, lutData, filmData, lensInfo, base, bloomSources,
                        skinMask, retouchMap, maskView, checkView, shownPreview, bokehSource, flareSource,
                    ) {
                        ShaderParams.from(
                            shown, state.defaults, lutData, vm.lensFor(shown), base, bloomSources, skinMask,
                            maskView = maskView, brushFor = vm::brushRaster, film = filmData,
                            bokehSource = bokehSource, flareSource = flareSource,
                            retouchMap = if (showOriginal) null else retouchMap,
                            checkView = checkView,
                            depthMap = vm.depthMap, depthBlurPx = vm.depthBlurPx(shown), depthFocus = shown.depthFocus / 100f,
                            depthFalloff = shown.depthFalloff / 100f, depthEdge = shown.depthEdge / 100f,
                        )
                    }
                    DevelopPreview(
                        shownPreview, shaderParams, zoomCenter, if (showOriginal) null else detail, framePx, frameColor,
                        Modifier.fillMaxSize(), marginPx,
                        clipWarning = clipWarning && histogramShown && !showOriginal,
                        zoomScale = zoomScale,
                    )
                    // Histogram of the whole edit (crop applied, no mask view) from the 512 px base copy, once the
                    // params rest for a moment: a slider drag would otherwise queue a render per step.
                    val histogramBase = base.takeIf { histogramShown }
                    LaunchedEffect(edited, state.defaults, lutData, filmData, lensInfo, histogramBase, bloomSources, skinMask, retouchMap, bokehSource, flareSource) {
                        val b = histogramBase ?: return@LaunchedEffect
                        delay(HISTOGRAM_DELAY_MS)
                        val params = ShaderParams.from(
                            edited, state.defaults, lutData, vm.lensFor(edited), b, bloomSources, skinMask,
                            brushFor = vm::brushRaster, film = filmData, bokehSource = bokehSource, flareSource = flareSource,
                            retouchMap = retouchMap,
                            depthMap = vm.depthMap, depthBlurPx = vm.depthBlurPx(edited), depthFocus = edited.depthFocus / 100f,
                            depthFalloff = edited.depthFalloff / 100f, depthEdge = edited.depthEdge / 100f,
                        )
                        vm.updateHistogram(params, b)
                    }
                    val maskGestures = rememberMaskGestures(
                        shaderParams.lens, layers, selectedId, framePx + marginPx, framePx, zoomCenter,
                        if (selectedId != null) maskTool else MaskTool.MOVE, brush,
                        MaskActions(
                            onSelect = { selectedLayer = it },
                            onChange = { id, shape -> vm.updateLayer(id) { it.copy(shape = shape) } },
                            onStrokeBegin = vm::beginStroke,
                            onStrokeExtend = vm::extendStroke,
                            onStrokeCancel = vm::cancelStroke,
                            onPan = vm::pan,
                            onZoomBy = { x, y, f -> vm.zoomBy(x, y, f, marginPx) },
                        ),
                        onPaintAt = { paintAt = it },
                        zoomScale = zoomScale,
                    )
                    val leakGestures = rememberMaskGestures(
                        shaderParams.lens, leakShapes, selectedLeak, framePx + marginPx, framePx, zoomCenter, MaskTool.MOVE, brush,
                        MaskActions(
                            onSelect = { selectedLeakState = it; selectedFilmLeakState = null },
                            onChange = { id, shape -> if (shape is MaskShape.Radial) vm.updateLeak(id) { it.withShape(shape) } },
                            onStrokeBegin = { _, _ -> },
                            onStrokeExtend = { _, _, _ -> },
                            onStrokeCancel = {},
                            onPan = vm::pan,
                            onZoomBy = { x, y, f -> vm.zoomBy(x, y, f, marginPx) },
                        ),
                        onPaintAt = {},
                        grabInside = true,
                        leaks = leakForms,
                        onBend = { id, bend -> vm.updateLeak(id) { it.copy(bend = bend) } },
                        zoomScale = zoomScale,
                    )
                    val filmLeakGestures = rememberFilmLeakGestures(
                        shaderParams.lens, filmLeaks, selectedFilmLeak, framePx + marginPx, framePx, zoomCenter,
                        onSelect = { selectedFilmLeakState = it; selectedLeakState = null },
                        onChange = { id, change -> vm.updateFilmLeak(id, change = change) },
                        zoomScale = zoomScale,
                    )
                    val fxGestures = rememberMaskGestures(
                        shaderParams.lens, fxShapes, selectedFx, framePx + marginPx, framePx, zoomCenter, MaskTool.MOVE, brush,
                        MaskActions(
                            onSelect = { selectedFxState = it },
                            onChange = { id, shape -> if (shape is MaskShape.Radial) vm.updateEffect(id) { it.withShape(shape) } },
                            onStrokeBegin = { _, _ -> },
                            onStrokeExtend = { _, _, _ -> },
                            onStrokeCancel = {},
                            onPan = vm::pan,
                            onZoomBy = { x, y, f -> vm.zoomBy(x, y, f, marginPx) },
                        ),
                        onPaintAt = {},
                        grabInside = true,
                        zoomScale = zoomScale,
                    )
                    val healGestures = rememberHealGestures(
                        lens = shaderParams.lens,
                        spots = healSpots,
                        selectedId = selectedHeal,
                        resolvedSources = resolvedHealSources,
                        brush = healBrush,
                        pinVisibility = healPinVisibility,
                        pickingSource = pickingHealSource,
                        frame = framePx + marginPx,
                        zoomFrame = framePx,
                        zoomCenter = zoomCenter,
                        zoomScale = zoomScale,
                        actions = HealOverlayActions(
                            onSelect = { selectedHealState = it },
                            onPickSource = { x, y ->
                                pickingHealSource = false
                                healBrush = healBrush.copy(chooseSource = true, pickedSource = x to y)
                            },
                            onBegin = { x, y ->
                                var source: List<Float>? = null
                                if (healBrush.chooseSource) {
                                    val picked = healBrush.pickedSource
                                    if (picked != null) {
                                        source = listOf(picked.first.coerceIn(0f, 1f), picked.second.coerceIn(0f, 1f))
                                        healBrush = healBrush.copy(offsetX = picked.first - x, offsetY = picked.second - y, pickedSource = null)
                                    } else {
                                        source = listOf(
                                            (x + healBrush.offsetX).coerceIn(0f, 1f),
                                            (y + healBrush.offsetY).coerceIn(0f, 1f),
                                        )
                                    }
                                }
                                val spot = app.rawboy.develop.HealSpot(
                                    x = x, y = y, radius = healBrush.radius, source = source,
                                    feather = healBrush.feather, opacity = healBrush.opacity, mode = healBrush.mode,
                                )
                                vm.addHeal(spot)?.also { selectedHealState = it }
                            },
                            onExtend = vm::extendHeal,
                            onCancel = {
                                vm.cancelHeal()
                                selectedHealState = null
                            },
                            onSource = { id, x, y ->
                                healSpots.firstOrNull { it.id == id }?.let { s ->
                                    healBrush = healBrush.copy(offsetX = x - s.x, offsetY = y - s.y, pickedSource = null)
                                }
                                vm.updateHeal(id) { it.copy(source = listOf(x, y)) }
                            },
                            onMove = { id, dx, dy ->
                                vm.updateHeal(id) { s ->
                                    s.copy(
                                        x = (s.x + dx).coerceIn(0f, 1f),
                                        y = (s.y + dy).coerceIn(0f, 1f),
                                        path = s.path.mapIndexed { idx, v -> (v + if (idx % 2 == 0) dx else dy).coerceIn(0f, 1f) },
                                    )
                                }
                            },
                            onPan = vm::pan,
                            onZoomBy = { x, y, f -> vm.zoomBy(x, y, f, marginPx) },
                        ),
                        onLiveStroke = { liveHealStrokeId = it },
                    )
                    // Zoom and frame colour work on the cropped view; the crop tool shows the whole frame.
                    val panAndPinch = rememberPanAndPinch(true, vm::pan) { x, y, f -> if (!geometryMode) vm.zoomBy(x, y, f, marginPx) }

                    // Double tap: 100% at that point / back to fit. Drag: pan when zoomed. Pinch: zoom around the
                    // fingers, up to 400%. Press and hold: compare with the as-shot render (delayed so taps and drags
                    // don't flash it; a second finger ends it).
                    Box(
                        Modifier
                            .matchParentSize()
                            .pointerInput(geometryMode, shapesMode, marginPx) {
                                detectTapGestures(
                                    // Zoom and frame colour work on the cropped view; the crop tool shows the whole frame.
                                    // Masks and leaks zoom too (frame-colour taps stay off while they are open).
                                    onDoubleTap = { if (!geometryMode && !autoWb) vm.toggleZoom(it.x, it.y, marginPx) },
                                    onTap = {
                                        when {
                                            geometryMode || shapesMode || autoWb -> {}
                                            pickingWhite -> {
                                                pickingWhite = false
                                                vm.pickWhite(it.x, it.y)
                                            }
                                            else -> vm.onPreviewTap(it.x, it.y)
                                        }
                                    },
                                    onPress = {
                                        val compare = scope.launch {
                                            delay(COMPARE_DELAY_MS)
                                            showOriginal = true
                                        }
                                        tryAwaitRelease()
                                        compare.cancel()
                                        showOriginal = false
                                    },
                                )
                            }
                            .then(panAndPinch)
                            // Last, so it sees each touch first and takes only handles and paint strokes.
                            .then(if (masksMode && preview != null) maskGestures else Modifier)
                            .then(if (leaksMode && preview != null && filmLeaks.isNotEmpty()) filmLeakGestures else Modifier)
                            .then(if (leaksMode && preview != null && leaks.isNotEmpty()) leakGestures else Modifier)
                            .then(if (fxMode && preview != null) fxGestures else Modifier)
                            .then(if (healMode && preview != null) healGestures else Modifier),
                    )
                    if (masksMode && preview != null && !showOriginal) {
                        MaskOverlay(
                            shaderParams.lens, layers, selectedId, framePx + marginPx, framePx, zoomCenter,
                            if (selectedId != null) maskTool else MaskTool.MOVE, brush, paintAt, sizeRing,
                            Modifier.matchParentSize(), zoomScale = zoomScale,
                        )
                    }
                    if (leaksMode && preview != null && !showOriginal) {
                        if (leaks.isNotEmpty()) {
                            MaskOverlay(
                                shaderParams.lens, leakShapes, selectedLeak, framePx + marginPx, framePx, zoomCenter,
                                MaskTool.MOVE, brush, null, false, Modifier.matchParentSize(), leaks = leakForms, zoomScale = zoomScale,
                            )
                        }
                        if (filmLeaks.isNotEmpty()) {
                            FilmLeakOverlay(
                                shaderParams.lens, filmLeaks, selectedFilmLeak, framePx + marginPx, framePx, zoomCenter,
                                Modifier.matchParentSize(), zoomScale = zoomScale,
                            )
                        }
                    }
                    if (fxMode && preview != null && !showOriginal) {
                        MaskOverlay(
                            shaderParams.lens, fxShapes, selectedFx, framePx + marginPx, framePx, zoomCenter,
                            MaskTool.MOVE, brush, null, false, Modifier.matchParentSize(), zoomScale = zoomScale,
                        )
                    }
                    if (healMode && preview != null && !showOriginal) {
                        HealOverlay(
                            lens = shaderParams.lens,
                            spots = healSpots,
                            selectedId = selectedHeal,
                            resolvedSources = resolvedHealSources,
                            brush = healBrush,
                            pinVisibility = healPinVisibility,
                            liveStrokeId = liveHealStrokeId,
                            frame = framePx + marginPx,
                            zoomFrame = framePx,
                            zoomCenter = zoomCenter,
                            zoomScale = zoomScale,
                            modifier = Modifier.matchParentSize(),
                        )
                    }
                    if (geometryMode && zoomCenter == null && preview != null) {
                        CropOverlay(
                            shaderParams.lens.outputWidth, shaderParams.lens.outputHeight,
                            CropMath.toView(state.params.crop, sidesNow),
                            cropRatio, framePx, { vm.setCrop(CropMath.fromView(it, sidesNow)) }, Modifier.matchParentSize(),
                            snapTo = if (extendOn) CropMath.toView(CropMath.FULL, sidesNow) else null,
                        )
                    }
                    if (autoWb && !geometryMode && !shapesMode && zoomCenter == null && preview != null && !showOriginal) {
                        AutoWbOverlay(
                            shaderParams.lens.outputWidth, shaderParams.lens.outputHeight, autoWbRect,
                            framePx,
                            onRectChange = { newRect, force ->
                                autoWbRect = newRect
                                vm.autoWhiteBalance(newRect, force = force)
                            },
                            modifier = Modifier.matchParentSize(),
                        )
                    }

                    when {
                        state.loading -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                        preview == null -> Button(onClick = openFile, modifier = Modifier.align(Alignment.Center)) {
                            Text("Open a photo")
                        }
                    }
                    if ((zoomCenter != null || maskView != null) && !showOriginal) {
                        Text(
                            listOfNotNull(zoomLabel(zoomScale).takeIf { zoomCenter != null }, "Mask".takeIf { maskView != null }).joinToString(" · "),
                            style = MaterialTheme.typography.labelMedium,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .padding(12.dp)
                                .background(Color(0x99000000))
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                        )
                    }
                    if (showOriginal && preview != null) {
                        Text(
                            "Original",
                            style = MaterialTheme.typography.labelMedium,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .padding(12.dp)
                                .background(Color(0x99000000))
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                        )
                    }
                    // Zoom works on the cropped view only, so no hint while the crop tool is open.
                    // Qualified: inside this Box the ColumnScope overload would win.
                    androidx.compose.animation.AnimatedVisibility(
                        rememberZoomHint(preview, zoomCenter, !geometryMode),
                        Modifier.align(Alignment.BottomCenter),
                        enter = fadeIn(),
                        exit = fadeOut(),
                    ) {
                        Text(
                            ZOOM_HINT_TEXT,
                            style = MaterialTheme.typography.labelMedium,
                            modifier = Modifier
                                .padding(16.dp)
                                .background(Color(0x99000000))
                                .padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                    }
                    if (state.exporting) {
                        LinearProgressIndicator(
                            progress = { state.exportProgress },
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .fillMaxWidth(),
                        )
                    }
                }
            },
        ) { panel ->
            if (state.hasImage && geometryMode) {
                GeometryPanel(
                    params = state.params,
                    onChange = vm::update,
                    onRotate = {
                        vm.rotate(it)
                        cropPortrait = cropPortrait?.not() // a locked shape turns with the picture
                    },
                    onFlip = vm::flip,
                    aspect = cropAspect,
                    portrait = portrait,
                    sides = sidesNow,
                    onSides = { next ->
                        cropSideBits = next.bits
                        if (next != sidesNow) vm.setCrop(CropMath.within(state.params.crop, next))
                    },
                    onAspect = { aspect, toPortrait ->
                        cropAspect = aspect
                        cropPortrait = toPortrait
                        val ratio = aspect.ratio(frame.frameWidth, frame.frameHeight, toPortrait)
                        vm.setCrop(CropMath.withAspect(state.params.crop, ratio, frame.frameWidth, frame.frameHeight, sidesNow))
                    },
                    onResetCrop = {
                        cropSideBits = 0
                        cropAspect = CropAspect.FREE
                        cropPortrait = null
                        vm.setCrop(CropMath.FULL)
                    },
                    onDone = { mode = EditorMode.NONE },
                )
            } else if (state.hasImage && masksMode) {
                MasksPanel(
                    layers = layers,
                    selectedId = selectedId,
                    tool = maskTool,
                    brush = brush,
                    showMask = showMask,
                    zoomed = zoomCenter != null,
                    actions = MaskPanelActions(
                        onSelect = { selectedLayer = it },
                        onAdd = { kind ->
                            vm.addLayer(kind)?.let { selectedLayer = it }
                            maskTool = if (kind == MaskShape.Brush) MaskTool.BRUSH else MaskTool.MOVE
                        },
                        onUpdate = vm::updateLayer,
                        onRemove = vm::removeLayer,
                        onTool = { maskTool = it },
                        onBrush = vm::setBrush,
                        onSizeChanging = { sizeRingAt = System.nanoTime() },
                        onShowMask = { showMask = it },
                        onUndoStroke = vm::undoStroke,
                        onClearBrush = vm::clearBrush,
                        onToggleZoom = {
                            if (zoomCenter != null) vm.exitZoom() else vm.toggleZoom(viewSize.width / 2f, viewSize.height / 2f, marginPx)
                        },
                        onDone = { mode = EditorMode.NONE },
                    ),
                    modifier = panel,
                )
            } else if (state.hasImage && leaksMode) {
                val photoAspect = frame.frameWidth.toFloat() / frame.frameHeight.coerceAtLeast(1)
                LeaksPanel(
                    leaks = leaks,
                    selectedId = selectedLeak,
                    filmLeaks = filmLeaks,
                    selectedFilmId = selectedFilmLeak,
                    zoomed = zoomCenter != null,
                    onSelect = { selectedLeakState = it; selectedFilmLeakState = null },
                    onAdd = { kind -> vm.addLeak(kind)?.let { selectedLeakState = it; selectedFilmLeakState = null } },
                    onUpdate = vm::updateLeak,
                    onRemove = vm::removeLeak,
                    onSelectFilm = { selectedFilmLeakState = it; selectedLeakState = null },
                    onAddFilm = { type, shortSideSprockets ->
                        vm.addFilmLeak(type, photoAspect, shortSideSprockets)?.let { selectedFilmLeakState = it; selectedLeakState = null }
                    },
                    onRandomRoll = { shortSideSprockets ->
                        vm.randomFilmRoll(photoAspect, shortSideSprockets)?.let { selectedFilmLeakState = it; selectedLeakState = null }
                    },
                    onUpdateFilm = vm::updateFilmLeak,
                    onRemoveFilm = vm::removeFilmLeak,
                    onMode = { mode = it },
                    onToggleZoom = {
                        if (zoomCenter != null) vm.exitZoom() else vm.toggleZoom(viewSize.width / 2f, viewSize.height / 2f, marginPx)
                    },
                    onDone = { mode = EditorMode.NONE },
                    modifier = panel,
                )
            } else if (state.hasImage && fxMode) {
                FxPanel(
                    effects = effects,
                    selectedId = selectedFx,
                    aspect = frame.width.toFloat() / frame.height,
                    zoomed = zoomCenter != null,
                    onMode = { mode = it },
                    onSelect = { selectedFxState = it },
                    onAdd = { kind -> vm.addEffect(kind, frame.width.toFloat() / frame.height)?.let { selectedFxState = it } },
                    onUpdate = vm::updateEffect,
                    onRemove = vm::removeEffect,
                    onToggleZoom = {
                        if (zoomCenter != null) vm.exitZoom() else vm.toggleZoom(viewSize.width / 2f, viewSize.height / 2f, marginPx)
                    },
                    onDone = { mode = EditorMode.NONE },
                    modifier = panel,
                )
            } else if (state.hasImage && healMode) {
                HealPanel(
                    spots = healSpots,
                    selectedId = selectedHeal,
                    brush = healBrush,
                    resolvedSources = resolvedHealSources,
                    pinVisibility = healPinVisibility,
                    checkMode = retouchCheckMode,
                    spotSensitivity = spotSensitivity,
                    pickingSource = pickingHealSource,
                    working = blemish.working,
                    zoomed = zoomCenter != null,
                    actions = HealPanelActions(
                        onSelect = { selectedHealState = it },
                        onBrush = { healBrush = it },
                        onPinVisibility = { healPinVisibility = it },
                        onCheckMode = { retouchCheckMode = it },
                        onSpotSensitivity = { spotSensitivity = it },
                        onTogglePickSource = { pickingHealSource = !pickingHealSource },
                        onUpdate = vm::updateHeal,
                        onRemove = { id ->
                            vm.removeHeal(id)
                            if (id == selectedHealState) selectedHealState = null
                        },
                        onClear = {
                            vm.clearHeal()
                            selectedHealState = null
                        },
                        onToggleZoom = {
                            if (zoomCenter != null) vm.exitZoom() else vm.toggleZoom(viewSize.width / 2f, viewSize.height / 2f, marginPx)
                        },
                        onDone = { mode = EditorMode.NONE },
                    ),
                    modifier = panel,
                )
            } else if (state.hasImage && presetsMode) {
                PresetsPanel(
                    presets = presets,
                    actions = presetActions,
                    onDone = { mode = EditorMode.NONE },
                    modifier = panel,
                    hasStrokes = layers.any { it.strokes.isNotEmpty() },
                )
            } else if (state.hasImage) {
                HistogramView(
                    histogram,
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .height(HISTOGRAM_HEIGHT),
                    active = clipWarning,
                    onClick = vm::toggleClipWarning,
                )
                ControlsPanel(
                    params = state.params,
                    defaults = state.defaults,
                    onChange = vm::update,
                    luts = luts,
                    lutLoading = state.params.lut != null && lutData?.id != state.params.lut,
                    filmLoading = state.params.film != null && filmData?.stock?.id != state.params.film,
                    onToneMapper = vm::setToneMapper,
                    onFilm = vm::useFilm,
                    onSelectFilm = vm::selectFilm,
                    onSelectLut = vm::selectLut,
                    onLutsTabShown = vm::refreshLuts,
                    onChooseLutFolder = { folderPicker.launch(LutRepository.suggestedFolder) },
                    lens = lensInfo,
                    skin = skin,
                    blemish = blemish,
                    hasDepthMap = vm.depthMap != null,
                    retouchWorking = retouchWorking,
                    retouchReady = retouchMap != null,
                    retouchFailed = retouchFailed,
                    portraitCheckView = portraitCheckView,
                    onPortraitCheckView = { code ->
                        portraitCheckView = code
                        if (code == -1) vm.requestSkinMask()
                    },
                    modifier = panel,
                    pickingWhite = pickingWhite,
                    onPickWhite = {
                        val next = !pickingWhite
                        pickingWhite = next
                        if (next) autoWb = false
                    },
                    autoWb = autoWb,
                    onAutoWb = {
                        val next = !autoWb
                        autoWb = next
                        if (next) {
                            pickingWhite = false
                            vm.exitZoom()
                            vm.autoWhiteBalance(autoWbRect, force = true)
                        }
                    },
                    onResetWb = {
                        autoWb = false
                        pickingWhite = false
                        vm.resetWhiteBalance()
                    },
                    autoDenoise = state.autoDenoise,
                    onToggleAutoDenoise = vm::toggleAutoDenoise,
                    onSaveLensPreset = { name, send -> vm.saveLensPreset(name).let { if (send) vm.sendPresetToAuto(it) } },
                    chosenTab = controlsTab,
                    onTab = vm::setControlsTab,
                )
            }
        }
    }

    if (showExport) {
        ExportDialog(
            initial = exportSettings,
            sourceName = state.fileName ?: "image",
            film = state.params.film != null && state.params.filmAmount > 0f,
            onDismiss = { showExport = false },
            onExport = { settings ->
                showExport = false
                vm.export(settings)
            },
            onSendToAuto = {
                showExport = false
                vm.sendPhotoToAuto()
            },
        )
    }
}

private const val COMPARE_DELAY_MS = 250L

/** The histogram renders once the edit has rested this long. */
private const val HISTOGRAM_DELAY_MS = 150L

private val HISTOGRAM_HEIGHT = 56.dp

/** Slider panels' height cap under the photo (portrait): the rest of the screen goes to the photo. */
private val PANEL_MAX = 320.dp

/** Empty space around the frame while masking: handles can sit beyond the photo (portrait screens have more). */
private val MASK_MARGIN = 16.dp

/** How long the brush size shows over the photo after its slider moves. */
private const val SIZE_RING_MS = 900L

/** Frame around the photo in the fit view (tap outside the photo to change its colour). */
private val FRAME_WIDTH = 12.dp
