package app.rawboy.camera.edit

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.progressSemantics
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.ui.HeldYellow
import kotlin.math.abs

/**
 * The editor's one ruler: the ticks of [scale] move under a yellow pointer with the finger, whatever is picked above it.
 * A tick is felt where the value passes [home]. [onTurn] gets the value as it is under the finger and, with `true`, once more
 * at the end, to be put on a whole step.
 */
@Composable
internal fun EditRuler(
    scale: RulerScale,
    title: String,
    value: Float,
    home: Float,
    range: ClosedFloatingPointRange<Float>,
    enabled: Boolean,
    onStart: () -> Unit,
    onTurn: (Float, Boolean) -> Unit,
    onEnd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val measurer = rememberTextMeasurer()
    val haptic = LocalHapticFeedback.current
    val now by rememberUpdatedState(value)
    val limits by rememberUpdatedState(range)
    val zero by rememberUpdatedState(home)
    val start by rememberUpdatedState(onStart)
    val turn by rememberUpdatedState(onTurn)
    val end by rememberUpdatedState(onEnd)
    val label = remember { TextStyle(color = Color(0xFF9E9E9E), fontSize = 10.sp, fontFeatureSettings = "tnum") }
    val gestures = if (!enabled) Modifier else Modifier.pointerInput(scale) {
        var from = 0f
        var travel = 0f
        var at = 0f
        fun finish() {
            turn(at, true)
            end()
        }
        detectHorizontalDragGestures(
            onDragStart = {
                from = now
                at = now
                travel = 0f
                start()
            },
            onDragEnd = ::finish,
            onDragCancel = ::finish,
        ) { change, dx ->
            change.consume()
            travel -= dx / density
            val to = scale.dragged(from, travel, limits)
            if (to != at) {
                if ((at - zero) * (to - zero) <= 0f && at != zero) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                at = to
                turn(to, false)
            }
        }
    }
    Canvas(
        modifier
            .fillMaxWidth()
            .height(44.dp)
            .progressSemantics(value.coerceIn(range), range)
            .semantics {
                contentDescription = title
                stateDescription = scale.text(value)
                if (enabled) {
                    // A screen reader asks for a place on the range; it moves by the dial's own small step.
                    setProgress { target ->
                        val to = (if (target > now) now + scale.nudge else now - scale.nudge).coerceIn(limits)
                        if (target == now || to == now) return@setProgress false
                        turn(to, true)
                        true
                    }
                } else {
                    disabled()
                }
            }
            .then(gestures),
    ) {
        val middle = size.width / 2
        val alpha = if (enabled) 1f else 0.3f
        for (tick in scale.ticks(value.coerceIn(range), middle / density, range)) {
            val x = middle + tick.x * density
            // Towards the ends the ticks go out.
            val fade = (1.2f - abs(x - middle) / middle * 1.1f).coerceIn(0f, 1f) * alpha
            val length = (if (tick.label != null) 14.dp else 8.dp).toPx()
            drawLine(
                Color.White.copy(alpha = fade * if (tick.label != null) 0.9f else 0.45f), Offset(x, 2.dp.toPx()), Offset(x, 2.dp.toPx() + length),
                1.5.dp.toPx(),
            )
            tick.label?.let {
                val text = measurer.measure(it, label)
                drawText(text, alpha = fade, topLeft = Offset(x - text.size.width / 2f, 24.dp.toPx()))
            }
        }
        drawLine(HeldYellow.copy(alpha = alpha), Offset(middle, 0f), Offset(middle, 20.dp.toPx()), 2.5.dp.toPx())
    }
}
