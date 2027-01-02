package app.rawboy.camera.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.capture.DialMath
import app.rawboy.camera.capture.InfoReadout
import app.rawboy.camera.capture.ManualControl
import app.rawboy.camera.capture.ManualExposure
import app.rawboy.camera.capture.ManualWhite
import app.rawboy.camera.capture.VideoExposure
import app.rawboy.camera.i18n.tr
import app.rawboy.lens.FrameAspect
import app.rawboy.rawvideo.RawVideoFormat
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.roundToInt

/** Names, automatic values and AUTO while off: lighter than a plain grey, still apart from the white of held ones. */
private val AUTO_GREY = Color.White.copy(alpha = 0.8f)

private val DIAL_HEIGHT = 78.dp

/** A value the camera hasn't given yet. */
private const val NONE = "—"

private val ShadowedText = Shadow(Color.Black.copy(alpha = 0.9f), Offset.Zero, 6f)

/**
 * The manual panel (port of iOS `ManualPanel.swift`, design page 09): ISO, shutter speed, white balance, Exposure and
 * the photo's shape (FRAME, [FramePicker]: no dial, the shapes between the grid's and the level's switches); under them the selected one's dial, and under that a row of its usual values with its lock and AUTO. The selected
 * value's name and number are yellow; the others are white while held by hand or locked, and grey with a small "A" while
 * automatic. A tap on a name selects it; a tap on the selected one's name puts it back to auto.
 *
 * The dial's pointer stands still and the ticks move under it with the finger. Dragging ISO or shutter speed takes both
 * over from auto exposure (EV is off meanwhile). Video from the ISP has no ISO and shutter; RAW video has both, the
 * shutter never longer than a frame and its usual values as shutter angles. With the flash on, on a lens without RAW,
 * or in Street or Easy mode, ISO and shutter only show.
 */
@Composable
internal fun ManualPanel(
    vm: CameraViewModel,
    selected: ManualControl,
    onSelect: (ManualControl) -> Unit,
    modifier: Modifier = Modifier,
) {
    val settings by vm.settings.collectAsStateWithLifecycle()
    val video by vm.videoMode.collectAsStateWithLifecycle()
    val readout by vm.readout.collectAsStateWithLifecycle()
    val manual by vm.manualExposure.collectAsStateWithLifecycle()
    val white by vm.manualWhite.collectAsStateWithLifecycle()
    val canSetExposure by vm.canSetExposure.collectAsStateWithLifecycle()
    val aeLocked by vm.exposureLocked.collectAsStateWithLifecycle()
    val haptics = LocalHapticFeedback.current
    val tick = { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove) }

    val engine by vm.videoEngine.collectAsStateWithLifecycle()
    // RAW video: ISO and shutter like photo mode, at the video's frame rate.
    val rawVideoFps = if (video && engine?.raw == true) vm.videoFrameRate() else null
    // Only video from the ISP leaves ISO and shutter out.
    val ispVideo = video && rawVideoFps == null
    val controls = ManualControl.offered(ispVideo)
    val current = ManualControl.current(selected, ispVideo)
    // By hand only where it applies now: with the flash on, held values wait (and the dials show the camera's).
    val byHand = manual != null && canSetExposure
    val ev = settings.exposureEv
    fun isOff(c: ManualControl) = c == ManualControl.EV && byHand
    fun isManual(c: ManualControl) = when (c) {
        ManualControl.ISO, ManualControl.SHUTTER -> byHand || aeLocked || ev != 0f
        ManualControl.WB -> white != null
        ManualControl.EV -> ev != 0f || aeLocked
        ManualControl.FRAME -> if (video) settings.videoShape != FrameAspect.SIXTEEN_NINE else settings.frameAspect != FrameAspect.FULL
    }
    fun text(c: ManualControl): String = when (c) {
        ManualControl.ISO -> readout.iso?.toString() ?: NONE
        ManualControl.SHUTTER -> readout.exposureNs?.let(InfoReadout::shutterText) ?: NONE
        ManualControl.WB -> readout.kelvin?.let(InfoReadout::kelvinText) ?: NONE
        ManualControl.EV -> if (video) VideoExposure.formatEvShort(ev) else formatExposure(ev)
        ManualControl.FRAME -> (if (video) settings.videoShape else settings.frameAspect).panelLabel
    }
    fun returnToAuto(c: ManualControl) {
        when (c) {
            ManualControl.ISO, ManualControl.SHUTTER -> {
                vm.releaseManualExposure()
                vm.setExposure(0f)
                vm.setExposureLock(false)
            }
            ManualControl.WB -> vm.setWhiteBalanceLock(false)
            ManualControl.EV -> {
                vm.setExposure(0f)
                vm.setExposureLock(false)
            }
            ManualControl.FRAME -> if (video) vm.setVideoAspect(FrameAspect.SIXTEEN_NINE) else vm.setFrameAspect(FrameAspect.FULL)
        }
    }
    val scale = if (current == ManualControl.FRAME) null
    else scaleOf(current, vm, readout, byHand, canSetExposure, ev, isOff(ManualControl.EV), tick, rawVideoFps, video)

    Column(
        modifier
            .fillMaxWidth()
            .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.55f), Color.Black.copy(alpha = 0.7f))))
            .padding(top = 8.dp),
    ) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp)) {
            for (c in controls) {
                val isSelected = c == current
                val off = isOff(c)
                val manualNow = isManual(c)
                val value = text(c)
                val known = value != NONE
                val spoken = spokenName(c, video)
                Column(
                    Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .alpha(if (off) 0.35f else 1f)
                        .clickable(enabled = !off, role = Role.Button) {
                            tick()
                            if (ManualControl.tapReturnsToAuto(c, selected, ispVideo)) returnToAuto(c) else onSelect(c)
                        }
                        .semantics(mergeDescendants = true) {
                            contentDescription = spoken
                            stateDescription = if (c == ManualControl.FRAME) value else "$value, " + when {
                                off -> tr("Off while ISO and shutter are set by hand")
                                !manualNow -> tr("Auto")
                                c == ManualControl.ISO || c == ManualControl.SHUTTER -> if (byHand) tr("Set by hand") else tr("Locked")
                                c == ManualControl.EV -> if (ev != 0f) tr("Set by hand") else tr("Locked")
                                else -> tr("Set by hand")
                            }
                            this.selected = isSelected
                            if (!off && c != ManualControl.FRAME) customActions = listOf(CustomAccessibilityAction(tr("Automatic %s", spoken)) { returnToAuto(c); true })
                        },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    Text(
                        name(c),
                        style = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, shadow = ShadowedText),
                        color = if (isSelected) HeldYellow else AUTO_GREY,
                    )
                    Row(verticalAlignment = Alignment.Top) {
                        Text(
                            value,
                            style = TextStyle(
                                // Five values need a smaller type on a narrow phone.
                                fontSize = if (controls.size > 4) 15.sp else 17.sp,
                                fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                                fontFeatureSettings = "tnum",
                                shadow = ShadowedText,
                            ),
                            color = when {
                                isSelected -> HeldYellow
                                known && manualNow -> Color.White
                                else -> AUTO_GREY
                            },
                            maxLines = 1,
                        )
                        if (!manualNow && !off && c != ManualControl.FRAME) {
                            Text(
                                "A",
                                style = TextStyle(fontSize = 9.sp, fontWeight = FontWeight.SemiBold, shadow = ShadowedText),
                                color = if (isSelected) HeldYellow else AUTO_GREY,
                                modifier = Modifier.padding(start = 1.dp),
                            )
                        }
                    }
                }
            }
        }
        if (scale == null) {
            // As tall as a dial with its row, so that the panel doesn't jump.
            FramePicker(vm, video, tick, Modifier.fillMaxWidth().height(DIAL_HEIGHT + 44.dp))
            return@Column
        }
        // A dial of its own for each value, so a drag never carries over to the next one.
        androidx.compose.runtime.key(current) {
            Dial(
                position = scale.position,
                steps = scale.steps,
                major = scale.major,
                text = text(current),
                label = scale.label,
                onMove = scale.set,
                onMoveContinuous = scale.setContinuous,
                onReset = if (scale.set == null) null else scale.reset,
                modifier = Modifier
                    .alpha(if (isOff(current)) 0.35f else 1f)
                    .semantics {
                        contentDescription = spokenName(current, video)
                        stateDescription = text(current)
                    },
            )
        }
        Row(
            Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val held = isManual(current)
            val now = if (held || current == ManualControl.EV) {
                scale.presets.firstOrNull { kotlin.math.abs(it.first - scale.position) < 0.5f }?.first
            } else null
            Row(Modifier.weight(1f).alpha(if (scale.set == null) 0.35f else 1f)) {
                for ((step, title) in scale.presets) {
                    val on = step == now
                    Box(
                        Modifier
                            .weight(1f)
                            .height(44.dp)
                            .clickable(enabled = scale.set != null, role = Role.Button) { scale.set?.invoke(step) }
                            .semantics { contentDescription = "${spokenName(current, video)} $title"; this.selected = on },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            title,
                            style = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum", shadow = ShadowedText),
                            color = if (on && held) HeldYellow else Color.White,
                            maxLines = 1,
                            overflow = TextOverflow.Clip,
                            modifier = Modifier
                                .clip(RoundedCornerShape(14.dp))
                                .background(if (on) Color.White.copy(alpha = 0.18f) else Color.Transparent)
                                .padding(horizontal = 4.dp, vertical = 5.dp),
                        )
                    }
                }
            }
            if (current == ManualControl.WB) {
                LockToggle(
                    locked = white != null,
                    lockLabel = tr("Lock white balance"),
                    unlockLabel = tr("Unlock white balance"),
                    enabled = readout.kelvin != null,
                ) { on -> tick(); vm.setWhiteBalanceLock(on) }
            }
            if (current == ManualControl.EV) {
                LockToggle(
                    locked = aeLocked,
                    lockLabel = tr("Lock exposure"),
                    unlockLabel = tr("Unlock exposure"),
                    enabled = !isOff(ManualControl.EV),
                ) { on -> tick(); vm.setExposureLock(on) }
            }
            // Filled while automatic holds; yellow stays for held values.
            val autoOn = !isManual(current) && !isOff(current)
            Text(
                tr("AUTO"),
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                color = if (autoOn) Color.Black else AUTO_GREY,
                maxLines = 1,
                modifier = Modifier
                    .widthIn(min = 48.dp)
                    .alpha(if (isOff(current)) 0.35f else 1f)
                    .clip(RoundedCornerShape(16.dp))
                    .clickable(enabled = !isOff(current), role = Role.Button, onClickLabel = tr("Automatic %s", spokenName(current, video))) {
                        tick()
                        returnToAuto(current)
                    }
                    .background(if (autoOn) LensSelected else Color.Transparent)
                    .padding(horizontal = 10.dp, vertical = 6.dp)
                    .semantics { this.selected = autoOn },
            )
        }
    }
}

/** One value's scale: steps are its ticks, and [set] takes one (null where it can't be set now: the dial only shows). */
private class Scale(
    val position: Float,
    val steps: IntRange,
    /** A number stands under every [major]th tick. */
    val major: Int,
    val label: (Int) -> String,
    val set: ((Int) -> Unit)?,
    val reset: () -> Unit,
    /** The steps of the usual values, with what the row writes for each. */
    val presets: List<Pair<Int, String>>,
    /** Optional continuous position callback for smooth video EV dragging. */
    val setContinuous: ((Float) -> Unit)? = null,
)

/** Full-stop shutter speeds for the dial's numbers; index 0 is 1/8000 s, every third stop. */
private val SHUTTER_LABELS = listOf(
    "1/8000", "1/4000", "1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60", "1/30", "1/15", "1/8", "1/4", "1/2", "1\"", "2\"",
)

private fun scaleOf(
    current: ManualControl,
    vm: CameraViewModel,
    readout: CameraViewModel.Readout,
    byHand: Boolean,
    canSetExposure: Boolean,
    ev: Float,
    evOff: Boolean,
    tick: () -> Unit,
    /** RAW video's frame rate: the shutter's usual values are angles then. Null in photo mode. */
    rawVideoFps: Int? = null,
    video: Boolean = false,
): Scale = when (current) {
    ManualControl.ISO -> {
        // Thirds of a stop; steps index ISO_STOPS.
        val stops = ManualExposure.ISO_STOPS
        val range = readout.isoRange?.let { ManualExposure.isoIndices(it.first, it.last) } ?: stops.indices
        val iso = readout.iso ?: 100
        // By hand the pointer is on the value's tick; automatic it goes where the camera's own value lies.
        val position = if (byHand) ManualExposure.nearestIsoStop(iso).toFloat()
        else 3f * log2(max(iso, 1) / 100f) + ManualExposure.ISO_100_STOP
        Scale(
            position, range, 3, { stops[it].toString() },
            set = if (!canSetExposure) null else fun(step: Int) {
                val before = vm.manualExposure.value
                vm.setManualIso(stops[step.coerceIn(range)])
                if (vm.manualExposure.value != before) tick()
            },
            reset = vm::releaseManualExposure,
            presets = DialMath.presets(DialMath.ISO_PRESETS, range) { v -> stops.indexOf(v).takeIf { it >= 0 } }.map { it to stops[it].toString() },
        )
    }
    ManualControl.SHUTTER -> {
        // Thirds of a stop; steps index SHUTTER_STOPS_NS, of which ONE_SECOND_STOP is 1 s.
        val stops = ManualExposure.SHUTTER_STOPS_NS
        val range = readout.exposureRangeNs?.let { ManualExposure.shutterIndices(it.first, it.last) } ?: stops.indices
        val ns = readout.exposureNs ?: 15_625_000L
        val position = if (byHand) ManualExposure.nearestShutterStop(ns).toFloat()
        else 3f * log2(max(ns.toFloat(), 1f) / 1e9f) + ManualExposure.ONE_SECOND_STOP
        Scale(
            position, range, 3, { SHUTTER_LABELS[(it / 3).coerceIn(0, SHUTTER_LABELS.size - 1)] },
            set = if (!canSetExposure) null else fun(step: Int) {
                val before = vm.manualExposure.value
                vm.setManualShutter(stops[step.coerceIn(range)])
                if (vm.manualExposure.value != before) tick()
            },
            reset = vm::releaseManualExposure,
            presets = if (rawVideoFps != null) {
                // The film camera's angles at this frame rate: 180° is 1/48 s at 24 fps, 1/60 s at 30.
                DialMath.VIDEO_ANGLE_PRESETS.mapNotNull { angle ->
                    ManualExposure.nearestShutterStop(RawVideoFormat.exposureForAngle(angle, rawVideoFps))
                        .takeIf { it in range }?.let { it to "$angle°" }
                }.distinctBy { it.first }
            } else {
                DialMath.presets(DialMath.SHUTTER_PRESETS, range) { d -> ManualExposure.nearestShutterStop(1_000_000_000L / d) }
                    .map { it to InfoReadout.shutterText(stops[it]) }
            },
        )
    }
    ManualControl.WB -> {
        // A tick every 100 K, a number every 500 K.
        val step = ManualWhite.STEP.toInt()
        val range = ManualWhite.MIN_KELVIN.toInt() / step..ManualWhite.MAX_KELVIN.toInt() / step
        Scale(
            (readout.kelvin ?: 5000f) / step, range, 5, { "${it * step}" },
            set = if (readout.kelvin == null) null else fun(s: Int) {
                val before = vm.manualWhite.value
                vm.setWhiteBalanceKelvin((s * step).toFloat())
                if (vm.manualWhite.value != before) tick()
            },
            reset = { vm.setWhiteBalanceLock(false) },
            presets = DialMath.presets(DialMath.KELVIN_PRESETS, range) { it / step }.map { it to "${it * step}K" },
        )
    }
    ManualControl.EV, ManualControl.FRAME -> {
        val thirds = CameraSettings.EXPOSURE_STEPS_PER_EV
        val max = (CameraSettings.EXPOSURE_RANGE_EV * thirds).roundToInt()
        val range = -max..max
        Scale(
            ev * thirds, range, thirds, InfoReadout::evText,
            set = if (evOff) null else fun(s: Int) {
                val before = vm.settings.value.exposureEv
                vm.setExposure(s.toFloat() / thirds)
                if (vm.settings.value.exposureEv != before) tick()
            },
            reset = { vm.setExposure(0f) },
            presets = DialMath.presets(DialMath.EV_PRESETS, range) { it * thirds }.map { it to InfoReadout.evText(it) },
            setContinuous = if (evOff || !video) null else fun(pos: Float) {
                val prevThird = (vm.settings.value.exposureEv * thirds).roundToInt()
                val nextThird = pos.roundToInt()
                vm.setExposure(pos / thirds)
                if (nextThird != prevThird) tick()
            },
        )
    }
}

private fun name(c: ManualControl): String = when (c) {
    ManualControl.ISO -> "ISO"
    ManualControl.SHUTTER -> tr("SHUTTER")
    ManualControl.WB -> tr("WB")
    ManualControl.EV -> "EV"
    ManualControl.FRAME -> tr("FRAME")
}

private fun spokenName(c: ManualControl, video: Boolean): String = when (c) {
    ManualControl.ISO -> "ISO"
    ManualControl.SHUTTER -> tr("Shutter speed")
    ManualControl.WB -> tr("White balance")
    ManualControl.EV -> tr("Exposure")
    ManualControl.FRAME -> tr(if (video) "Video shape" else "Photo shape")
}

/**
 * The panel's FRAME: the photo's shapes, scrolling between the grid's and the level's switches. The same settings as Settings ›
 * Grid, Level and Photo (or Video) shape. With Enhanced stabilization video has no shapes: two wide switches. Port of iOS
 * `FramePicker` (which has no video shapes yet).
 */
@Composable
private fun FramePicker(vm: CameraViewModel, video: Boolean, tick: () -> Unit, modifier: Modifier) {
    val settings by vm.settings.collectAsStateWithLifecycle()
    // Enhanced stabilization records 16:9 only: no shapes to pick.
    val switchesOnly = video && settings.videoMotionData
    @Composable
    fun switches(grid: Boolean) = FrameSwitch(
        if (grid) tr("Grid") else tr("Level"), grid, if (grid) settings.showGrid else settings.showLevel, wide = switchesOnly,
    ) { on ->
        tick()
        if (grid) vm.setShowGrid(on) else vm.setShowLevel(on)
    }
    // A take keeps the shape it started with.
    val recording = vm.recordingMs.collectAsStateWithLifecycle().value != null
    val locked = video && recording
    if (switchesOnly) {
        Row(modifier, Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Alignment.CenterVertically) {
            switches(true)
            switches(false)
        }
        return
    }
    val picked = if (video) settings.videoShape else settings.frameAspect
    val views = remember { FrameAspect.PANEL_ORDER.associateWith { BringIntoViewRequester() } }
    LaunchedEffect(picked) { views[picked]?.bringIntoView() }
    Row(modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        switches(true)
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(horizontal = 6.dp), Arrangement.spacedBy(6.dp)) {
            for (shape in FrameAspect.PANEL_ORDER) {
                val on = picked == shape
                val spoken = tr(if (video) "Video shape" else "Photo shape") + ", " + shape.panelLabel
                Box(
                    Modifier
                        .bringIntoViewRequester(views.getValue(shape))
                        .heightIn(min = 48.dp)
                        .widthIn(min = 44.dp)
                        .alpha(if (locked) 0.35f else 1f)
                        .selectable(on, enabled = !locked, role = Role.RadioButton) {
                            tick()
                            if (video) vm.setVideoAspect(shape) else vm.setFrameAspect(shape)
                        }
                        .semantics { contentDescription = spoken },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        shape.panelLabel,
                        style = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum"),
                        color = if (on) Color.Black else Color.White,
                        maxLines = 1,
                        modifier = Modifier.clip(CircleShape).background(if (on) HeldYellow else Color.White.copy(alpha = 0.16f)).padding(horizontal = 13.dp, vertical = 7.dp),
                    )
                }
            }
        }
        switches(false)
    }
}

/** The grid's or the level's switch: white with a black sign while on. */
@Composable
private fun FrameSwitch(name: String, grid: Boolean, on: Boolean, wide: Boolean, onSet: (Boolean) -> Unit) {
    val ink = if (on) Color.Black else Color.White
    Box(
        Modifier.size(width = if (wide) 128.dp else 48.dp, height = 48.dp).toggleable(on, role = Role.Switch, onValueChange = onSet)
            .semantics { contentDescription = name },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier.clip(CircleShape).background(if (on) Color.White else Color.White.copy(alpha = 0.14f)).then(if (wide) Modifier.fillMaxWidth().height(36.dp) else Modifier.size(34.dp)),
            Arrangement.Center, Alignment.CenterVertically,
        ) {
            Canvas(Modifier.size(16.dp)) {
                val w = 1.5.dp.toPx()
                if (grid) {
                    for (i in 1..2) {
                        drawLine(ink, Offset(size.width * i / 3, 0f), Offset(size.width * i / 3, size.height), w)
                        drawLine(ink, Offset(0f, size.height * i / 3), Offset(size.width, size.height * i / 3), w)
                    }
                } else {
                    // A horizon between two short marks.
                    drawCircle(ink, size.width * 0.2f, style = Stroke(w))
                    drawLine(ink, Offset(0f, center.y), Offset(size.width * 0.3f, center.y), w)
                    drawLine(ink, Offset(size.width * 0.7f, center.y), Offset(size.width, center.y), w)
                }
            }
            if (wide) Text(name, color = ink, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 8.dp))
        }
    }
}

/** A round lock button in its own 44 dp hit area: yellow only while locked. */
@Composable
private fun LockToggle(locked: Boolean, lockLabel: String, unlockLabel: String, enabled: Boolean, onToggle: (Boolean) -> Unit) {
    Box(
        Modifier
            .size(44.dp)
            .alpha(if (enabled) 1f else 0.35f)
            .clickable(enabled = enabled, role = Role.Button, onClickLabel = if (locked) unlockLabel else lockLabel) { onToggle(!locked) }
            .semantics { contentDescription = if (locked) unlockLabel else lockLabel; selected = locked },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(28.dp)
                .clip(CircleShape)
                .background(if (locked) HeldYellow else Color.White.copy(alpha = 0.14f)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Filled.Lock, contentDescription = null, tint = if (locked) Color.Black else Color.White, modifier = Modifier.size(14.dp))
        }
    }
}

/**
 * The dial: a yellow pointer that stands at the middle with the value in a yellow bubble on it, and ticks (a number under
 * every [major]th) that move under it with the finger, fading towards both ends. With [onMove] a drag turns it (a double
 * tap resets); without it the dial only shows.
 */
@Composable
private fun Dial(
    position: Float,
    steps: IntRange,
    major: Int,
    text: String,
    label: (Int) -> String,
    onMove: ((Int) -> Unit)?,
    onReset: (() -> Unit)?,
    modifier: Modifier = Modifier,
    onMoveContinuous: ((Float) -> Unit)? = null,
) {
    val measurer = rememberTextMeasurer()
    // Where the finger has turned the dial to (between two ticks too) while it holds it.
    var dragTo by remember { mutableStateOf<Float?>(null) }
    val move by rememberUpdatedState(onMove)
    val moveContinuous by rememberUpdatedState(onMoveContinuous)
    val reset by rememberUpdatedState(onReset)
    val pos by rememberUpdatedState(position)
    val labelStyle = TextStyle(color = Color.White, fontSize = 11.sp, fontFeatureSettings = "tnum", shadow = ShadowedText)
    Box(
        modifier
            .fillMaxWidth()
            .height(DIAL_HEIGHT)
            .pointerInput(steps) {
                detectTapGestures(onDoubleTap = { reset?.invoke() })
            }
            .pointerInput(steps) {
                val spacing = DIAL_SPACING.toPx()
                var start = 0f
                var travel = 0f
                detectHorizontalDragGestures(
                    onDragStart = {
                        start = DialMath.clamp(pos, steps)
                        travel = 0f
                    },
                    onDragEnd = { dragTo = null },
                    onDragCancel = { dragTo = null },
                ) { change, dx ->
                    val mc = moveContinuous
                    val m = move
                    if (mc == null && m == null) return@detectHorizontalDragGestures
                    change.consume()
                    travel -= dx
                    val to = DialMath.position(start, travel, spacing, steps)
                    dragTo = to
                    if (mc != null) mc(to) else m?.invoke(DialMath.snap(to, steps))
                }
            },
    ) {
        Canvas(Modifier.matchParentSize()) {
            val spacing = DIAL_SPACING.toPx()
            val at = dragTo ?: DialMath.clamp(position, steps)
            val middle = size.width / 2
            val line = BUBBLE_HEIGHT.toPx() + 16.dp.toPx()
            val shown = DialMath.visible(at, spacing, middle + 24.dp.toPx(), steps) ?: return@Canvas
            for (i in shown) {
                val x = middle + DialMath.offset(i, at, spacing)
                // Full only at the middle, fading to nothing at both ends.
                val fade = (1f - kotlin.math.abs(x - middle) / middle).coerceIn(0f, 1f)
                val isMajor = i % major == 0
                val length = (if (isMajor) 16.dp else 8.dp).toPx()
                drawLine(
                    Color.White.copy(alpha = (if (isMajor) 0.9f else 0.55f) * fade),
                    Offset(x, line - length / 2), Offset(x, line + length / 2), strokeWidth = 1.5.dp.toPx(),
                )
                if (isMajor) {
                    val layout = measurer.measure(label(i), labelStyle.copy(color = Color.White.copy(alpha = fade)))
                    drawText(layout, topLeft = Offset(x - layout.size.width / 2f, line + 11.dp.toPx()))
                }
            }
            // The pointer, from under the bubble down to the ticks' foot.
            drawLine(HeldYellow, Offset(middle, BUBBLE_HEIGHT.toPx()), Offset(middle, line + 12.dp.toPx()), strokeWidth = 2.5.dp.toPx())
        }
        Text(
            text,
            style = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum"),
            color = Color.Black,
            maxLines = 1,
            modifier = Modifier
                .align(Alignment.TopCenter)
                .zIndex(1f)
                .width(64.dp)
                .height(BUBBLE_HEIGHT)
                .clip(RoundedCornerShape(11.dp))
                .background(HeldYellow)
                .padding(top = 2.dp),
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
    }
}

private val DIAL_SPACING = 16.dp
private val BUBBLE_HEIGHT = 22.dp

/** Material "tune" icon (Apache 2.0): the manual panel's button (iOS: SF Symbol "slider.horizontal.3"). */
private val TuneIcon: ImageVector by lazy {
    ImageVector.Builder("Tune", 24.dp, 24.dp, 24f, 24f)
        .addPath(
            pathData = addPathNodes(
                "M3,17v2h6v-2H3zM3,5v2h10V5H3zM13,21v-2h8v-2h-8v-2h-2v6h2zM7,9v2H3v2h4v2h2V9H7zM21,13v-2H11v2h10zM15,9h2V7h4V5h-4V3h-2v6z",
            ),
            fill = SolidColor(Color.Black),
        )
        .build()
}

/**
 * The manual panel's button at the shutter row's end, as on the iPhone: yellow while the panel is open. Whether a value is
 * held, the readout says.
 */
@Composable
internal fun ManualButton(open: Boolean, onToggle: () -> Unit) {
    Box(
        Modifier
            .size(56.dp)
            .clip(CircleShape)
            .semantics { contentDescription = tr("Manual controls") }
            .toggleable(value = open, role = Role.Switch, onValueChange = { onToggle() }),
        contentAlignment = Alignment.Center,
    ) {
        Icon(TuneIcon, contentDescription = null, tint = if (open) HeldYellow else Color.White, modifier = Modifier.size(26.dp))
    }
}

/**
 * The info readout (design page 15): shutter · ISO · kelvin, in photo and video. Upright it stands in the top bar, with
 * Exposure on a line of its own while it isn't 0 (four values don't fit between the buttons); sideways, [onPicture], it is
 * one line on a pill at the top of the picture. Held values (ISO and shutter by hand or under AE LOCK, a held white
 * balance) are yellow, with a ✕ that puts everything back to auto; a tap on the values opens the manual panel.
 */
@Composable
internal fun InfoReadoutBar(
    readout: CameraViewModel.Readout,
    state: InfoReadout,
    onOpen: () -> Unit,
    onAuto: () -> Unit,
    modifier: Modifier = Modifier,
    videoMode: Boolean = false,
    onPicture: Boolean = false,
) {
    val shutter = readout.exposureNs?.let(InfoReadout::shutterText) ?: NONE
    val iso = readout.iso?.let { "ISO $it" } ?: "ISO $NONE"
    val kelvin = readout.kelvin?.let(InfoReadout::kelvinText) ?: NONE
    val exposureColour = if (state.exposureHeld) HeldYellow else Color.White
    val ev = if (state.evHeld) {
        (if (videoMode) VideoExposure.formatEvShort(state.exposureEv) else formatExposure(state.exposureEv)) + " EV"
    } else {
        null
    }
    val values = buildAnnotatedString {
        withStyle(SpanStyle(color = exposureColour)) { append(shutter) }
        withStyle(SpanStyle(color = AUTO_GREY)) { append(" · ") }
        withStyle(SpanStyle(color = exposureColour)) { append(iso) }
        withStyle(SpanStyle(color = AUTO_GREY)) { append(" · ") }
        withStyle(SpanStyle(color = if (state.whiteBalanceHeld) HeldYellow else Color.White)) { append(kelvin) }
        if (ev != null && onPicture) {
            withStyle(SpanStyle(color = AUTO_GREY)) { append(" · ") }
            withStyle(SpanStyle(color = HeldYellow)) { append(ev) }
        }
    }
    val style = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium, fontFeatureSettings = "tnum")
    val height = if (onPicture) 26.dp else 48.dp
    Row(
        modifier
            .height(height)
            .then(if (onPicture) Modifier.clip(CircleShape).background(CameraSurface) else Modifier),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            Modifier
                .weight(1f, fill = false)
                .fillMaxHeight()
                .clickable(role = Role.Button, onClickLabel = tr("Manual controls"), onClick = onOpen)
                .padding(horizontal = if (onPicture) 10.dp else 2.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            // Between the bar's buttons a narrow phone has less room than the values take at full size.
            BasicText(
                values,
                style = style,
                maxLines = 1,
                softWrap = false,
                autoSize = if (onPicture) null else TextAutoSize.StepBased(minFontSize = 8.sp, maxFontSize = 12.sp, stepSize = 0.5.sp),
            )
            if (ev != null && !onPicture) BasicText(ev, style = style.copy(color = HeldYellow), maxLines = 1, softWrap = false)
        }
        if (state.held) {
            Box(
                Modifier
                    .size(width = 32.dp, height = height)
                    .clickable(role = Role.Button, onClickLabel = tr("All back to auto"), onClick = onAuto)
                    .semantics { contentDescription = tr("All back to auto") },
                contentAlignment = Alignment.Center,
            ) {
                Text("✕", style = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.SemiBold), color = HeldYellow)
            }
        }
    }
}

/** The one lock chip (design page 15): AF LOCK, AE/AF LOCK or TRACKING, with ✕ to release it. */
@Composable
internal fun LockChip(chip: InfoReadout.Chip, onRelease: () -> Unit, modifier: Modifier = Modifier) {
    Text(
        when (chip) {
            InfoReadout.Chip.TRACKING -> tr("TRACKING  ✕")
            InfoReadout.Chip.AE_AF_LOCK -> tr("AE/AF LOCK  ✕")
            InfoReadout.Chip.AF_LOCK -> tr("AF LOCK  ✕")
        },
        style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
        color = Color.Black,
        modifier = modifier
            .clip(RoundedCornerShape(16.dp))
            .background(HeldYellow)
            .clickable(role = Role.Button, onClick = onRelease)
            .padding(horizontal = 16.dp, vertical = 8.dp),
    )
}
