package app.rawboy.camera.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.capture.InfoReadout
import app.rawboy.camera.capture.ManualExposure
import app.rawboy.camera.capture.VideoExposure
import kotlin.math.abs

/**
 * Where the viewfinder's vertical swipe stands: Exposure in thirds (or continuous EV in [video] mode; or, with
 * [shutter], a stop of `ManualExposure.SHUTTER_STOPS_NS`), and the ticks' position while a finger holds them.
 */
data class SwipeValue(
    val index: Int,
    val range: IntRange,
    /** Between two steps too while the finger holds the ticks; null = at [index]. */
    val position: Float? = null,
    /** The shutter, set by hand, instead of Exposure. */
    val shutter: Boolean = false,
    /** Video mode: continuous EV readout in tenths (e.g. "+0.4 EV"). */
    val video: Boolean = false,
)

private fun SwipeValue.label(i: Int): String =
    if (shutter) InfoReadout.shutterText(ManualExposure.SHUTTER_STOPS_NS[i]) else formatExposure(i / 3f)

private fun SwipeValue.bubbleText(): String = when {
    shutter -> label(index)
    video -> VideoExposure.formatEv((position ?: index.toFloat()) / 3f)
    else -> label(index) + " EV"
}

/**
 * The swipe's ruler at the viewfinder's right edge (port of iOS `SwipeRuler`): a yellow mark and its value stay at the
 * middle, and the third-stop ticks move past them with the finger (up = higher values, which wait below), whole stops
 * written beside the long ones. The ticks fade towards the top and the bottom; a shadow keeps them readable on a bright
 * picture. It takes no touches.
 */
@Composable
fun SwipeRuler(value: SwipeValue, modifier: Modifier = Modifier) {
    val measurer = rememberTextMeasurer()
    val labelStyle = TextStyle(
        color = Color.White,
        fontSize = 11.sp,
        fontWeight = FontWeight.SemiBold,
        fontFeatureSettings = "tnum",
        shadow = Shadow(Color.Black.copy(alpha = 0.9f), blurRadius = 3f),
    )
    Box(modifier.width(140.dp).fillMaxHeight(), contentAlignment = Alignment.CenterEnd) {
        Canvas(
            Modifier
                .width(RULER_WIDTH)
                .fillMaxHeight()
                // Full only at the middle.
                .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                .drawWithContent {
                    drawContent()
                    drawRect(
                        Brush.verticalGradient(listOf(Color.Transparent, Color.Black, Color.Transparent)),
                        blendMode = BlendMode.DstIn,
                    )
                },
        ) {
            val spacing = ViewfinderSwipe.DP_PER_STEP.dp.toPx()
            val position = value.position ?: value.index.toFloat()
            val middle = size.height / 2
            val shown = ViewfinderSwipe.visible(position, spacing, middle + 12.dp.toPx(), value.range) ?: return@Canvas
            val long = LONG_TICK.toPx()
            val short = SHORT_TICK.toPx()
            val thick = 1.5.dp.toPx()
            for (i in shown) {
                val y = middle + ViewfinderSwipe.offset(i, position, spacing)
                val major = i % 3 == 0
                val length = if (major) long else short
                // A dark edge for bright pictures, then the tick.
                drawRect(Color.Black.copy(alpha = 0.5f), Offset(size.width - length - 1f, y - thick / 2 - 1f),
                    Size(length + 1f, thick + 2f))
                drawRect(Color.White.copy(alpha = if (major) 1f else 0.75f), Offset(size.width - length, y - thick / 2),
                    Size(length, thick))
                // The number beside the bubble is the bubble's.
                if (major && abs(y - middle) > 18.dp.toPx()) {
                    val text = measurer.measure(value.label(i), labelStyle)
                    drawText(text, topLeft = Offset(size.width - long - 4.dp.toPx() - text.size.width,
                        y - text.size.height / 2f))
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(
                value.bubbleText(),
                style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                fontWeight = FontWeight.SemiBold,
                color = Color.Black,
                maxLines = 1,
                modifier = Modifier
                    .clip(RoundedCornerShape(13.dp))
                    .background(RULER_YELLOW)
                    .padding(horizontal = 10.dp, vertical = 3.dp),
            )
            Box(Modifier.size(width = 20.dp, height = 2.5.dp).background(RULER_YELLOW))
        }
    }
}

private val RULER_WIDTH = 60.dp
private val LONG_TICK = 14.dp
private val SHORT_TICK = 8.dp

/** The lock chip's yellow. */
private val RULER_YELLOW = Color(0xFFFFD54F)
