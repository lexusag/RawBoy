package app.rawboy.camera.edit

import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.CameraAccent
import app.rawboy.develop.crop
import app.rawboy.develop.withoutCrop
import app.rawboy.gl.FrameColor
import app.rawboy.view.CropOverlay
import app.rawboy.view.DevelopPreview
import app.rawboy.view.HistogramView
import app.rawboy.view.rememberPanAndPinch
import app.rawboy.view.zoomLabel
import kotlin.math.abs
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The photo of the editor with what lies on it: the masks, the graph, the faces and spots, and what can be said about it. */
@Composable
internal fun EditorPhoto(model: PhotoEditorModel, modifier: Modifier, onSwipe: (Int) -> Unit, placeholder: @Composable () -> Unit) {
    val session = model.session
    val edited by session.preview.collectAsStateWithLifecycle()
    val unhealed by session.unhealedPreview.collectAsStateWithLifecycle()
    val base by session.base.collectAsStateWithLifecycle()
    val lens by session.lensInfo.collectAsStateWithLifecycle()
    val lut by session.lutData.collectAsStateWithLifecycle()
    val film by session.filmData.collectAsStateWithLifecycle()
    val bloom by session.bloomSources.collectAsStateWithLifecycle()
    val halo by session.haloSource.collectAsStateWithLifecycle()
    val skin by session.skin.collectAsStateWithLifecycle()
    val faces by session.retouchMap.collectAsStateWithLifecycle()
    val spots by session.resolvedHealSources.collectAsStateWithLifecycle()
    val detail by session.detail.collectAsStateWithLifecycle()
    val zoomCenter by session.zoomCenter.collectAsStateWithLifecycle()
    val zoomScale by session.zoomScale.collectAsStateWithLifecycle()
    val state = model.state
    val layers = model.layers
    val cropping = model.tab == EditTab.CROP
    val unit = LocalDensity.current.density.toDouble()
    val scope = rememberCoroutineScope()
    var showShot by remember { mutableStateOf(false) }
    var view by remember { mutableStateOf(IntSize.Zero) }

    val swipe by rememberUpdatedState(onSwipe)
    Box(
        modifier.onSizeChanged {
            view = it
            model.setView(it.width, it.height)
        }
            // Under everything else on the photo: what moves it, or lies on it, has the finger first.
            .pointerInput(model) {
                var moved = 0f
                detectHorizontalDragGestures(
                    onDragStart = { moved = 0f },
                    onDragEnd = { if (abs(moved) > SWIPE_DP * density && model.swipes) swipe(if (moved < 0) 1 else -1) },
                ) { change, by ->
                    moved += by
                    if (model.swipes) change.consume()
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        if (state == null || edited == null) {
            placeholder()
            if (model.failed) PhotoPill(tr("This photo can't be opened")) else CircularProgressIndicator(color = CameraAccent)
            return@Box
        }
        val mask = layers.shownMask.takeIf { !cropping && !showShot }
        val blue = layers.tintsBlue
        val params = remember(state, cropping, showShot, mask, blue, lut, film, lens, base, bloom, halo, skin, faces) {
            // The crop tab has the whole photo, with the frame drawn over it; a film frame or stamp belongs to the finished picture.
            val p = if (cropping) state.params.withoutCrop().copy(imprint = null) else state.params
            if (showShot) model.shotParams(p) else model.shaderParams(p, lut, film, mask, blue)
        }
        // The healed photo has no unhealed pixels at full size.
        val before = showShot && state.params.healSpots.isNotEmpty()
        DevelopPreview(
            if (before) unhealed ?: edited else edited, params, zoomCenter, detail.takeIf { !before }, 0, FrameColor.BLACK, Modifier.fillMaxSize(),
            zoomScale = zoomScale, overOtherSurface = true, editor = true, clipWarning = model.clipping && model.showHistogram && !cropping && !showShot,
            clipLevels = model.clipLevels, placeholder = placeholder,
        )
        if (cropping && zoomCenter == null) {
            CropOverlay(
                params.lens.outputWidth, params.lens.outputHeight, state.params.crop, model.ratio(state.params), 0,
                model::setCrop, Modifier.matchParentSize(),
            )
        } else {
            val place = remember(state.params, zoomCenter, zoomScale, view, lens) { model.place() }
            if (place != null && !showShot) {
                if (model.tab == EditTab.ADJUST && layers.busy) MaskCanvas(model, place)
                if (model.tab == EditTab.RETOUCH) RetouchMarks(model, place, spots)
            }
            if (model.tone.active && !showShot) ToneGraph(model, view.width, view.height)
            val described = tr("Photo. Double tap for full size, hold for the photo as shot")
            Box(
                Modifier
                    .matchParentSize()
                    .semantics { contentDescription = described }
                    .pointerInput(model) {
                        detectTapGestures(
                            onDoubleTap = { if (!model.pickingWhite) session.toggleZoom(it.x, it.y, 0) },
                            onTap = { model.tapped(it.x, it.y, unit) },
                            onPress = {
                                val compare = scope.launch {
                                    delay(COMPARE_DELAY_MS)
                                    showShot = !model.pickingWhite && !model.turning
                                }
                                tryAwaitRelease()
                                compare.cancel()
                                showShot = false
                            },
                        )
                    }
                    .then(rememberPanAndPinch(zoomCenter != null, session::pan) { x, y, f -> session.zoomBy(x, y, f, 0) })
                    .editorTouches(model),
            )
            if (model.tone.active && !showShot) {
                ToneSwitches(model, view.width, view.height)
                ZoomPill(model.tone, view.width, view.height)
                val source = remember(state.params, lut, film, layers.layer?.id, model.tone.section) { model.tone.source(state.params) }
                LaunchedEffect(source, state.look, base, lut, film) {
                    delay(HISTOGRAM_DELAY_MS)
                    model.tone.load(source)
                }
            }
        }
        LayerHead(model, Modifier.align(Alignment.TopStart).padding(8.dp).takeUnlessBusy(model.turning))
        if (model.showHistogram && !model.tone.active) {
            LaunchedEffect(state, lut, film, base, bloom) {
                delay(HISTOGRAM_DELAY_MS)
                model.loadHistogram(model.shaderParams(state.params.copy(imprint = null), lut, film))
            }
            HistogramView(model.histogram, Modifier.align(Alignment.TopEnd).padding(8.dp).size(112.dp, 64.dp), active = model.clipping, onClick = model::toggleClipping)
        }
        Column(
            Modifier.align(Alignment.BottomCenter).padding(12.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val note = when {
                model.message != null -> model.message
                showShot -> tr("As shot")
                model.pickingWhite -> tr("Tap something that should be white or grey")
                model.tone.active && model.tone.picking -> tr("Tap a tone in the photo")
                model.retouch.note != null -> model.retouch.note
                model.retouch.healing && model.retouch.spots.isEmpty() -> tr("Tap a blemish")
                zoomCenter != null -> zoomLabel(zoomScale)
                else -> null
            }
            note?.let { PhotoPill(it, Modifier.semantics { liveRegion = LiveRegionMode.Polite }) }
            if (!showShot && !model.turning) {
                PastedCard(model)
                val offered = remember(state, EditClipboard.edits) { model.offersPaste(state) }
                if (offered && !cropping && !layers.busy && !model.tone.active && zoomCenter == null) PhotoPill(tr("Paste edits"), onClick = model::paste)
                if (model.tab == EditTab.RETOUCH) RetouchPills(model, Modifier)
            }
        }
    }
}

private fun Modifier.takeUnlessBusy(busy: Boolean): Modifier = alpha(if (busy) 0f else 1f)

private const val SWIPE_DP = 64f
private const val COMPARE_DELAY_MS = 250L
private const val HISTOGRAM_DELAY_MS = 120L
