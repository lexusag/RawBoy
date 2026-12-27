package app.rawboy.camera.timelapse

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.BatteryManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.NoticeCritical
import app.rawboy.camera.ui.NoticeSurface
import app.rawboy.camera.ui.NoticeWarning
import app.rawboy.camera.ui.OnSelected
import app.rawboy.camera.ui.SelectedFill
import kotlin.math.ceil
import kotlin.math.max
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private val PillFill = Color(0xE61F1F1F)
private val SheetFill = Color(0xFF212121)
private val Quiet = Color.White.copy(alpha = 0.72f)

private fun words(size: TextUnit, weight: FontWeight = FontWeight.Normal, shadow: Boolean = false) = TextStyle(
    fontSize = size, fontWeight = weight, fontFeatureSettings = "tnum",
    shadow = if (shadow) Shadow(Color.Black.copy(alpha = 0.6f), Offset(0f, 1f), 5f) else null,
)

/** [IntervalRecorder.now], read again every [ms] milliseconds. */
@Composable
private fun ticking(ms: Long): Double {
    var now by remember { mutableDoubleStateOf(IntervalRecorder.now()) }
    LaunchedEffect(ms) {
        while (true) {
            now = IntervalRecorder.now()
            delay(ms)
        }
    }
    return now
}

private enum class SetupRow { STEP, TOTAL }

/**
 * Everything that is chosen before a series: how often, how long and in what each frame is kept, and under it what comes of it:
 * frames, clip, size and the free space. A tap on the first two pills puts their choices in the pills' place; the third opens
 * [SeriesFormatMenu]. Port of iOS `IntervalSetup`.
 */
@Composable
internal fun IntervalSetup(vm: CameraViewModel, onFormats: () -> Unit, modifier: Modifier = Modifier) {
    val interval = vm.interval
    val s by interval.settings.collectAsStateWithLifecycle()
    val free by interval.free.collectAsStateWithLifecycle()
    val context = LocalContext.current
    var open by remember { mutableStateOf<SetupRow?>(null) }
    var unplugged by remember { mutableStateOf(false) }
    val lens by vm.settings.collectAsStateWithLifecycle()
    val noRaw = remember(s.format, lens.lens, lens.front) { vm.seriesFormatMissing(s.format) }
    LaunchedEffect(s.format) {
        while (true) {
            unplugged = context.getSystemService(BatteryManager::class.java)?.isCharging == false
            interval.refreshFree()
            delay(5_000)
        }
    }
    val room = free
    val missing = if (room == null) 0L else IntervalForecast.missing(if (s.endless) s.bytesPerFrame(s.format) else s.bytes(s.format), room)
    val blocked = missing > 0
    Column(modifier.fillMaxWidth().padding(horizontal = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        when (open) {
            SetupRow.STEP -> Choices(IntervalSettings.INTERVALS.filter { it >= s.format.minInterval }, s.step, IntervalText::step) { v ->
                interval.change { it.copy(interval = v) }
                open = null
            }
            SetupRow.TOTAL -> Choices(IntervalSettings.TOTALS, s.total, IntervalText::total) { v ->
                interval.change { it.copy(total = v) }
                open = null
            }
            null -> Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SetupPill(tr("every %s", IntervalText.step(s.step))) { open = SetupRow.STEP }
                SetupPill(if (s.endless) tr("until stopped") else IntervalText.total(s.total)) { open = SetupRow.TOTAL }
                // Orange with a sign: this lens doesn't have the format.
                SetupPill(
                    IntervalText.name(s.format), if (noRaw) NoticeWarning else Color.White, if (noRaw) Icons.Filled.Warning else null,
                    label = tr("How each frame is kept") + ": " + IntervalText.name(s.format), onClick = onFormats,
                )
            }
        }
        Column(Modifier.semantics(mergeDescendants = true) {}, horizontalAlignment = Alignment.CenterHorizontally) {
            val alarm = if (blocked) NoticeWarning else Color.White
            Line(forecast(s))
            Line(space(context, s, room, blocked), alarm)
            rest(context, s, room, missing)?.let { Line(it, if (blocked) NoticeWarning else Quiet) }
            // One warning, the most pressing one; too little space has said its own.
            when {
                blocked -> Unit
                noRaw -> Line(tr("This lens can't shoot %s", IntervalText.name(s.format)), NoticeWarning)
                unplugged && (s.endless || s.total >= 3600) -> Line(tr("Not charging · locking or leaving ends the series"), NoticeWarning)
                else -> Line(tr("Locking or leaving RawBoy ends the series"), Quiet)
            }
        }
    }
}

/** "3600 frames · video 2 min". */
private fun forecast(s: IntervalSettings): String {
    val frames = s.frames ?: return tr("an hour gives %s of video", IntervalText.length(IntervalForecast.clipSeconds(3600 / s.step)))
    return IntervalText.frames(frames) + " · " + tr("video %s", IntervalText.length(IntervalForecast.clipSeconds(frames)))
}

/** "RAW ≈ 35 GB · 128 GB free on the phone". */
private fun space(context: Context, s: IntervalSettings, free: Long?, blocked: Boolean): String {
    val size = IntervalText.name(s.format) + " ≈ " + IntervalText.size(context, s.bytes(s.format)) + if (s.endless) " " + tr("an hour") else ""
    if (free == null) return size
    val bytes = IntervalText.size(context, free)
    return if (blocked) tr("%s, but only %s free", size, bytes) else size + " · " + tr("%s free on the phone", bytes)
}

/** What is missing and how long there is room for, when it doesn't fit; without an end always how long. */
private fun rest(context: Context, s: IntervalSettings, free: Long?, missing: Long): String? {
    if (free == null) return null
    val fit = IntervalForecast.framesThatFit(free, s.bytesPerFrame(s.format))
    val span = IntervalText.span((fit.toLong() * s.step).coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
    if (missing <= 0) return if (s.endless) tr("ends by itself when the space does, in %s", span) else null
    val short = tr("%s missing", IntervalText.size(context, missing))
    return if (fit == 0) short else short + " · " + tr("room for %s", span)
}

@Composable
private fun Line(text: String, color: Color = Color.White) = Text(
    text, color = color, style = words(13.sp, FontWeight.SemiBold, shadow = true), textAlign = TextAlign.Center, maxLines = 2,
    overflow = TextOverflow.Ellipsis,
)

@Composable
private fun SetupPill(text: String, color: Color = Color.White, icon: ImageVector? = null, label: String = text, onClick: () -> Unit) {
    // Tall enough for a finger; the pill itself is smaller.
    Box(
        Modifier.heightIn(min = 44.dp).clickable(remember { MutableInteractionSource() }, null, role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier.clip(CircleShape).background(PillFill).heightIn(min = 32.dp).padding(start = 14.dp, end = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) Icon(icon, null, Modifier.padding(end = 6.dp).size(14.dp), tint = color)
            Text(text, color = color, style = words(13.sp, FontWeight.SemiBold), maxLines = 1)
            Icon(Icons.Filled.ArrowDropDown, null, Modifier.size(20.dp), tint = color)
        }
    }
}

@Composable
private fun Choices(values: List<Int>, picked: Int, text: (Int) -> String, onPick: (Int) -> Unit) {
    Row(Modifier.widthIn(max = 420.dp).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        for (v in values) {
            val on = v == picked
            val label = if (v == 0) tr("until stopped") else text(v)
            Box(
                Modifier.weight(1f).heightIn(min = 44.dp).selectable(on, remember { MutableInteractionSource() }, null, role = Role.RadioButton) { onPick(v) }
                    .semantics { contentDescription = label },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    Modifier.fillMaxWidth().clip(CircleShape).background(if (on) SelectedFill else PillFill).heightIn(min = 32.dp),
                    contentAlignment = Alignment.Center,
                ) { Text(text(v), color = if (on) OnSelected else Color.White, style = words(13.sp, FontWeight.SemiBold), maxLines = 1) }
            }
        }
    }
}

/** Smooth exposure: off unless asked for. Switching it on says what it will do, until ✕, off, or the series' start. */
@Composable
internal fun SmoothExposureSwitch(vm: CameraViewModel, modifier: Modifier = Modifier) {
    val interval = vm.interval
    val s by interval.settings.collectAsStateWithLifecycle()
    val hint by interval.smoothHint.collectAsStateWithLifecycle()
    val manual by vm.manualExposure.collectAsStateWithLifecycle()
    val can = vm.smoothAvailable(manual)
    val on = s.smooth && can
    Column(modifier) {
        Box(
            Modifier.heightIn(min = 44.dp).toggleable(on, remember { MutableInteractionSource() }, null, enabled = can, role = Role.Switch) { interval.toggleSmooth() },
            contentAlignment = Alignment.CenterStart,
        ) {
            val color = if (on) OnSelected else Color.White
            Row(
                Modifier.alpha(if (can) 1f else 0.5f).clip(CircleShape).background(if (on) SelectedFill else NoticeSurface).heightIn(min = 26.dp).padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Canvas(Modifier.size(13.dp, 9.dp)) {
                    val curve = Path().apply {
                        moveTo(0f, size.height)
                        cubicTo(size.width / 2, size.height, size.width / 2, 0f, size.width, 0f)
                    }
                    drawPath(curve, color, style = Stroke(1.6.dp.toPx(), cap = StrokeCap.Round))
                }
                Spacer(Modifier.width(6.dp))
                Text(tr("Smooth exposure"), color = color, style = words(12.sp, FontWeight.SemiBold), maxLines = 1)
            }
        }
        if (!can) {
            Text(
                tr("ISO or shutter is set by hand"), color = Color.White, style = words(11.sp),
                modifier = Modifier.clip(CircleShape).background(NoticeSurface).padding(horizontal = 10.dp, vertical = 4.dp),
            )
        }
        if (hint && on) {
            Row(Modifier.widthIn(max = 270.dp).clip(RoundedCornerShape(12.dp)).background(Color(0xF0141414)), verticalAlignment = Alignment.Top) {
                Text(
                    tr("When it gets dark, the camera adds light little by little. The brightness doesn't jump."),
                    color = Color.White, style = words(12.sp), modifier = Modifier.weight(1f).padding(start = 12.dp, top = 10.dp, bottom = 10.dp),
                )
                IconButton({ interval.smoothHint.value = false }) { Icon(Icons.Filled.Close, tr("Close the hint"), Modifier.size(18.dp), tint = Color.White) }
            }
        }
    }
}

/** While a series runs: free space, and what the rest of the series takes of it. */
@Composable
internal fun SeriesSpaceWidget(run: IntervalRecorder.Run, free: Long?, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val room = free ?: return
    val planned = run.planned
    val each = if (run.taken > 0) run.bytes / run.taken else run.bytesPerFrame
    val detail = if (planned == null) tr("taken %s", IntervalText.size(context, run.bytes))
    else tr("the rest takes %s", "≈ " + IntervalText.size(context, max(0, planned - run.taken) * each))
    Column(modifier.clip(RoundedCornerShape(10.dp)).background(NoticeSurface).padding(horizontal = 8.dp, vertical = 4.dp), horizontalAlignment = Alignment.End) {
        Text(tr("%s free", IntervalText.size(context, room)), color = Color.White, style = words(11.sp, FontWeight.SemiBold))
        Text(detail, color = Quiet, style = words(11.sp))
    }
}

/** How each frame is kept: what every format is good for, and what the whole series takes and its export lasts in it. */
@Composable
internal fun SeriesFormatMenu(vm: CameraViewModel, onClose: () -> Unit, modifier: Modifier = Modifier) {
    val interval = vm.interval
    val s by interval.settings.collectAsStateWithLifecycle()
    val context = LocalContext.current
    Column(modifier.widthIn(max = 320.dp).clip(RoundedCornerShape(14.dp)).background(SheetFill).padding(bottom = 6.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp)) {
            Text(tr("How each frame is kept"), color = Quiet, style = words(11.sp), modifier = Modifier.weight(1f))
            Text(if (s.endless) tr("an hour") else tr("the whole series"), color = Quiet, style = words(11.sp))
        }
        for (f in IntervalFormat.entries.reversed()) {
            val on = f == s.format
            val missing = vm.seriesFormatMissing(f)
            Row(
                Modifier.fillMaxWidth().selectable(on, enabled = !missing, role = Role.RadioButton) {
                    vm.setSeriesFormat(f)
                    onClose()
                }.heightIn(min = 52.dp).padding(horizontal = 12.dp, vertical = 6.dp),
            ) {
                Icon(Icons.Filled.Check, null, Modifier.padding(end = 10.dp, top = 2.dp).size(16.dp), tint = if (on) HeldYellow else Color.Transparent)
                Column(Modifier.weight(1f)) {
                    Row {
                        Text(IntervalText.name(f), color = Color.White.copy(alpha = if (missing) 0.4f else 1f), style = words(15.sp, FontWeight.SemiBold), modifier = Modifier.weight(1f))
                        Text("≈ " + IntervalText.size(context, s.bytes(f)), color = Quiet, style = words(13.sp))
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(if (missing) tr("This camera has no RAW") else IntervalText.about(f), color = Quiet, style = words(11.sp), modifier = Modifier.weight(1f))
                        if (!missing) {
                            val seconds = interval.pace.seconds(f, SeriesExportKind.FINAL, s.frameCount(f))
                            Text(tr("4K export %s", IntervalText.time(seconds)), color = Quiet, style = words(11.sp))
                        }
                    }
                }
            }
        }
    }
}

/** Over the picture's foot while a series runs: frames, what is left, what the clip would be now. No animations: they heat the phone. */
@Composable
internal fun SeriesProgress(run: IntervalRecorder.Run, free: Long?, darkAt: () -> Double, modifier: Modifier = Modifier) {
    val now = ticking(1000)
    val context = LocalContext.current
    val clip = tr("clip now %s", IntervalForecast.clock(run.clipSeconds))
    val left = run.left(now)
    val detail = when {
        left != null -> tr("%s left", IntervalText.span(left)) + " · " + clip
        free != null -> tr("%s free", IntervalText.size(context, free)) + " · " + clip
        else -> clip
    }
    Column(modifier.semantics(mergeDescendants = true) {}, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            run.planned?.let { tr("%s of %s frames", run.taken, it) } ?: IntervalText.frames(run.taken),
            color = Color.White, style = words(17.sp, FontWeight.SemiBold, shadow = true),
        )
        Text(detail, color = Color.White, style = words(13.sp, shadow = true), textAlign = TextAlign.Center)
        run.done?.let { SeriesBar(it, Modifier.padding(top = 8.dp).width(210.dp).height(3.dp)) }
        val dark = max(0, ceil(darkAt() - now).toInt())
        Text(
            tr("The screen goes dark in %s s. The series goes on.", dark), color = Quiet, style = words(11.sp, shadow = true),
            textAlign = TextAlign.Center, modifier = Modifier.padding(top = 8.dp),
        )
        Text(tr("Locking or leaving RawBoy ends the series"), color = Quiet, style = words(11.sp, shadow = true), textAlign = TextAlign.Center)
    }
}

@Composable
internal fun SeriesBar(done: Float, modifier: Modifier = Modifier, color: Color = Color.White) {
    Box(modifier.clip(CircleShape).background(Color.White.copy(alpha = 0.25f))) {
        Box(Modifier.fillMaxHeight().fillMaxWidth(done.coerceIn(0f, 1f)).background(color, CircleShape))
    }
}

/** ● and the time since the series began. */
@Composable
internal fun SeriesTimer(run: IntervalRecorder.Run, modifier: Modifier = Modifier) {
    val now = ticking(1000)
    Text("● " + IntervalForecast.clock((now - run.start).toInt()), color = NoticeCritical, style = words(13.sp, FontWeight.SemiBold), maxLines = 1, modifier = modifier)
}

/** The shutter while a series runs, [size] across: a ring that fills up to the next frame around the stop square. */
@Composable
internal fun SeriesStopButton(run: IntervalRecorder.Run, size: Dp, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val now = ticking(500)
    val left = max(0.0, run.nextAt - now)
    val label = tr("Stop the series")
    val state = tr("next frame in %s s", ceil(left).toInt())
    Box(
        modifier.size(size).clip(CircleShape).clickable(role = Role.Button, onClick = onClick).semantics {
            contentDescription = label
            stateDescription = state
        },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.fillMaxSize().padding(4.dp)) {
            val ring = Stroke(4.dp.toPx(), cap = StrokeCap.Round)
            drawCircle(Color.White.copy(alpha = 0.25f), style = ring)
            val done = (1 - left / max(1, run.step)).coerceIn(0.0, 1.0).toFloat()
            drawArc(Color.White, -90f, 360f * done, false, Offset.Zero, Size(this.size.width, this.size.height), style = ring)
        }
        Box(Modifier.size(size * 0.36f).clip(RoundedCornerShape(6.dp)).background(NoticeCritical), contentAlignment = Alignment.Center) {
            Text(ceil(left).toInt().toString(), color = Color.White, style = words(12.sp, FontWeight.SemiBold), maxLines = 1)
        }
    }
}

/** The black screen of a long series: a few dim numbers that move about, so that they don't burn in. A touch lights the screen. */
@Composable
internal fun SeriesDarkScreen(run: IntervalRecorder.Run, onWake: () -> Unit) {
    val now = ticking(10_000)
    val turn = (now / 60).toInt()
    Box(
        Modifier.fillMaxSize().background(Color.Black).clickable(remember { MutableInteractionSource() }, null, onClickLabel = tr("Touch to light the screen"), onClick = onWake),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier.offset(((turn % 5 - 2) * 9).dp, ((turn % 7 - 3) * 14).dp).alpha(0.35f), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(run.planned?.let { "${run.taken} / $it" } ?: run.taken.toString(), color = Color.White, style = words(20.sp))
            run.left(now)?.let { Text(tr("%s left", IntervalText.span(it)), color = Color.White, style = words(13.sp)) }
            run.done?.let { SeriesBar(it, Modifier.width(180.dp).height(2.dp)) }
            Text(tr("Touch to light the screen"), color = Color.White, style = words(11.sp), modifier = Modifier.padding(top = 60.dp))
            // The power button is what people press to wake a dark phone, and it locks it.
            Text(tr("Don't press the power button: it ends the series"), color = Color.White, style = words(11.sp))
        }
    }
}

/** Asked before a series under way is ended. */
@Composable
internal fun StopSeriesDialog(run: IntervalRecorder.Run, onStop: () -> Unit, onGoOn: () -> Unit) {
    val clip = IntervalForecast.clock(run.clipSeconds)
    AlertDialog(
        onDismissRequest = onGoOn,
        title = { Text(tr("End the series?")) },
        text = {
            Text(
                run.planned?.let { tr("%s of %s frames taken: a clip of %s. The frames stay.", run.taken, it, clip) }
                    ?: tr("%s taken: a clip of %s. The frames stay.", IntervalText.frames(run.taken), clip),
            )
        },
        confirmButton = { TextButton(onStop) { Text(tr("End"), color = NoticeCritical) } },
        dismissButton = { TextButton(onGoOn) { Text(tr("Go on")) } },
    )
}

/** What the end of a series says; stays until it is closed, because the person may come back hours later. */
@Composable
internal fun SeriesNoteCard(note: CameraViewModel.SeriesNote, onOpen: (String) -> Unit, onClose: () -> Unit, modifier: Modifier = Modifier) {
    Row(modifier.widthIn(max = 360.dp).clip(RoundedCornerShape(14.dp)).background(SheetFill), verticalAlignment = Alignment.Top) {
        Icon(
            if (note.warning) Icons.Filled.Warning else Icons.Filled.Check, null, Modifier.padding(start = 12.dp, top = 13.dp).size(18.dp),
            tint = if (note.warning) NoticeWarning else HeldYellow,
        )
        Column(Modifier.weight(1f).padding(start = 10.dp, top = 12.dp, bottom = if (note.id == null) 12.dp else 0.dp)) {
            Text(note.text, color = Color.White, style = words(13.sp))
            note.id?.let { id -> TextButton({ onOpen(id) }) { Text(tr("Open"), color = HeldYellow, style = words(13.sp, FontWeight.SemiBold)) } }
        }
        IconButton(onClose) { Icon(Icons.Filled.Close, tr("Close"), Modifier.size(18.dp), tint = Color.White) }
    }
}

/** The first frame of the series that just ended, in the gallery button's place. */
@Composable
internal fun SeriesCover(store: TimelapseStore, id: String, modifier: Modifier = Modifier, onOpen: () -> Unit) {
    val cover by produceState<Bitmap?>(null, id) {
        // Made in the background after the first frame: a short series may be over sooner.
        repeat(20) {
            value = withContext(Dispatchers.IO) { BitmapFactory.decodeFile(store.coverFile(id).path) }
            if (value != null) return@produceState
            delay(1_000)
        }
    }
    val label = tr("The last series")
    Box(modifier.background(PillFill).clickable(role = Role.Button, onClick = onOpen).semantics { contentDescription = label }) {
        cover?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
    }
}
