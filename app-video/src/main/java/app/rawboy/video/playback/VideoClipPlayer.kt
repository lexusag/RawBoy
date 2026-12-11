package app.rawboy.video.playback

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.MediaPlayer
import android.net.Uri
import android.util.Log
import android.view.Surface

/**
 * Plays a [VideoClip] with sound into the viewfinder's [SurfaceTexture], where `ViewfinderRenderer` grades every frame
 * as it arrives (the same pass 1 + develop as the camera). The platform [MediaPlayer] keeps picture and sound in step and
 * seeks to the exact frame (`SEEK_CLOSEST`). Call from the main thread.
 */
class VideoClipPlayer(
    context: Context,
    val clip: VideoClip,
    private val onPrepared: (durationMs: Long) -> Unit,
    private val onPlayingChanged: (Boolean) -> Unit,
    private val onError: (String) -> Unit,
) : AutoCloseable {
    private val player = MediaPlayer()
    private var surface: Surface? = null
    private var prepared = false
    private var closed = false

    init {
        player.setDataSource(context, Uri.parse(clip.uri))
        player.setOnPreparedListener {
            prepared = true
            onPrepared(player.duration.toLong().coerceAtLeast(0L))
            // Show the first frame at once (a paused player otherwise draws nothing until it plays or seeks).
            player.seekTo(0L, MediaPlayer.SEEK_CLOSEST)
        }
        player.setOnCompletionListener { onPlayingChanged(false) }
        // No decoder for the picture: MediaPlayer plays the sound and only says so as info, the view stays empty.
        player.setOnInfoListener { _, what, _ ->
            if (what == MediaPlayer.MEDIA_INFO_VIDEO_NOT_PLAYING) {
                Log.w(TAG, "No picture for ${clip.displayName}")
                onError("The phone can't decode the picture of ${clip.displayName}")
            }
            false
        }
        player.setOnErrorListener { _, what, extra ->
            Log.w(TAG, "MediaPlayer error $what/$extra on ${clip.displayName}")
            onError("Can't play ${clip.displayName} (error $what)")
            onPlayingChanged(false)
            true
        }
        player.prepareAsync()
    }

    val isPlaying: Boolean get() = prepared && !closed && runCatching { player.isPlaying }.getOrDefault(false)

    val positionMs: Long get() = if (prepared && !closed) runCatching { player.currentPosition.toLong() }.getOrDefault(0L) else 0L

    /** The viewfinder's texture (a new one after its GL context is made again). */
    fun setSurfaceTexture(st: SurfaceTexture) {
        if (closed) return
        val old = surface
        val s = runCatching { Surface(st) }.onFailure { Log.w(TAG, "Texture already released", it) }.getOrNull() ?: return
        surface = s
        runCatching { player.setSurface(s) }.onFailure { Log.w(TAG, "setSurface failed", it) }
        old?.release()
        // Redraw the frame we were on into the new texture.
        if (prepared && !player.isPlaying) runCatching { player.seekTo(player.currentPosition.toLong(), MediaPlayer.SEEK_CLOSEST) }
    }

    fun play() {
        if (!prepared || closed) return
        if (player.currentPosition >= player.duration - 50) player.seekTo(0L, MediaPlayer.SEEK_CLOSEST)
        player.start()
        onPlayingChanged(true)
    }

    fun pause() {
        if (!prepared || closed) return
        if (player.isPlaying) player.pause()
        onPlayingChanged(false)
    }

    fun seekTo(ms: Long) {
        if (!prepared || closed) return
        player.seekTo(ms.coerceIn(0L, player.duration.toLong().coerceAtLeast(0L)), MediaPlayer.SEEK_CLOSEST)
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching { player.stop() }
        runCatching { player.release() }
        surface?.release()
        surface = null
    }

    private companion object {
        const val TAG = "VideoClipPlayer"
    }
}
