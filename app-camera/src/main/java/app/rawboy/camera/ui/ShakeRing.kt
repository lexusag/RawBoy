package app.rawboy.camera.ui

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.provider.Settings
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.rawboy.camera.capture.ShakeMeter

/** Animations are off in the phone's settings (accessibility): the ring fades instead of jittering. */
@Composable
internal fun rememberReduceMotion(): Boolean {
    val context = LocalContext.current
    return remember { Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
}

/**
 * The shake level, 0 (steady) to 1 (shaking hard), from the gyroscope and linear acceleration while [active]; sensors
 * run only then (the merge ring is showing), at game rate. 0 without a gyroscope.
 */
@Composable
internal fun rememberShakeLevel(active: Boolean): Float {
    val context = LocalContext.current
    var level by remember { mutableFloatStateOf(0f) }
    DisposableEffect(active) {
        val manager = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val gyro = manager?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        if (!active || manager == null || gyro == null) {
            level = 0f
            return@DisposableEffect onDispose {}
        }
        val meter = ShakeMeter()
        val listener = object : SensorEventListener {
            override fun onSensorChanged(e: SensorEvent) {
                if (e.sensor.type == Sensor.TYPE_LINEAR_ACCELERATION) {
                    meter.accel(e.timestamp, e.values[0] / G, e.values[1] / G, e.values[2] / G)
                } else {
                    meter.gyro(e.timestamp, e.values[0], e.values[1], e.values[2])?.let { level = it }
                }
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        manager.registerListener(listener, gyro, SensorManager.SENSOR_DELAY_GAME)
        manager.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)?.let { manager.registerListener(listener, it, SensorManager.SENSOR_DELAY_GAME) }
        onDispose {
            manager.unregisterListener(listener)
            level = 0f
        }
    }
    return level
}

private const val G = 9.80665f

/**
 * The merge ring: a closed circle while steady; as the phone shakes it opens into three arcs that drift apart and
 * jitter, and closes again when the hand settles. With [reduceMotion] it stays one circle and fades to half.
 */
@Composable
internal fun ShakeRing(color: Color, level: Float, reduceMotion: Boolean, size: Dp, modifier: Modifier = Modifier) {
    var nanos by remember { mutableLongStateOf(0L) }
    LaunchedEffect(level > 0f && !reduceMotion) {
        if (level > 0f && !reduceMotion) {
            while (true) withFrameNanos { nanos = it }
        }
    }
    Canvas(modifier.size(size)) {
        val w = 4.dp.toPx()
        val ringSize = Size(this.size.width - w, this.size.height - w)
        val topLeft = Offset(w / 2, w / 2)
        if (level <= 0f || reduceMotion) {
            drawCircle(color.copy(alpha = if (reduceMotion) 1f - 0.5f * level else 1f), radius = (this.size.minDimension - w) / 2, style = Stroke(w))
            return@Canvas
        }
        val t = nanos / 1e9
        val gap = ShakeMeter.gapDegrees(level)
        for (i in 0 until 3) {
            val (dx, dy) = ShakeMeter.offset(level, t, i, radius = 6.dp.toPx())
            drawArc(
                color, startAngle = -90f + i * 120f + gap / 2, sweepAngle = 120f - gap, useCenter = false,
                topLeft = topLeft + Offset(dx, dy), size = ringSize, style = Stroke(w, cap = StrokeCap.Round),
            )
        }
    }
}
