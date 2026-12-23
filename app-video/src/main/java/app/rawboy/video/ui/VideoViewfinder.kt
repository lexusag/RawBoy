package app.rawboy.video.ui

import android.graphics.SurfaceTexture
import android.opengl.GLSurfaceView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ViewfinderRenderer

/**
 * Lightweight Compose host for `:engine`'s [ViewfinderRenderer] running in pure RAW mode
 * (`Frame.raw = true`, `pauseAnalysis = true` so recording and playback pay zero readback overhead).
 */
@Composable
fun VideoViewfinder(
    frame: ViewfinderRenderer.Frame?,
    params: ShaderParams?,
    rawFrames: RawPreviewFrames,
    onSurfaceTexture: (SurfaceTexture) -> Unit = {},
    turns: Int = 0,
    animateGrain: Boolean = true,
    /** Small grey copies of the frames (GL thread) for following a subject; null makes none, so they cost nothing. */
    onTrackLuma: ((width: Int, height: Int, luma: ByteArray) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val stCallback = rememberUpdatedState(onSurfaceTexture)
    val view = remember { arrayOfNulls<GLSurfaceView>(1) }
    val renderer = remember {
        ViewfinderRenderer(
            onSurfaceTexture = { stCallback.value(it) },
            requestRender = { view[0]?.requestRender() },
            onBase = { _, _, _, _, _ -> },
            queueGlEvent = { action -> view[0]?.queueEvent(action) },
        ).apply {
            pauseAnalysis = true
            this.animateGrain = animateGrain
        }
    }

    AndroidView(
        modifier = modifier.clipToBounds(),
        factory = { context ->
            GLSurfaceView(context).apply {
                setEGLContextClientVersion(3)
                preserveEGLContextOnPause = true
                setRenderer(renderer)
                renderMode = GLSurfaceView.RENDERMODE_WHEN_DIRTY
            }.also { view[0] = it }
        },
    )

    LaunchedEffect(rawFrames) {
        renderer.rawFrames = rawFrames
    }
    LaunchedEffect(frame) {
        renderer.frame = frame
        view[0]?.requestRender()
    }
    LaunchedEffect(params) {
        renderer.params = params
        view[0]?.requestRender()
    }
    LaunchedEffect(turns) {
        renderer.turns = turns
        view[0]?.requestRender()
    }
    LaunchedEffect(animateGrain) {
        renderer.animateGrain = animateGrain
    }
    LaunchedEffect(onTrackLuma) {
        renderer.onTrackLuma = onTrackLuma
    }

    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> view[0]?.onResume()
                Lifecycle.Event.ON_PAUSE -> view[0]?.onPause()
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            view[0]?.onPause()
            renderer.release()
        }
    }
}
