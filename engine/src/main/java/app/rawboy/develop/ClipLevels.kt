package app.rawboy.develop

import app.rawboy.film.FilmData
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ThumbnailRenderer
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.lut.LutData
import app.rawboy.retouch.PortraitRetouch
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * From where on the photo editor's clipping warning marks a pixel (shaders/clip_look.glsl): by default the file's own white and black,
 * else those of the look, since a film's paper white and deepest black lie inside them. Display values: red, green, blue.
 */
data class ClipLevels(val white: List<Float>, val black: List<Float>) {
    companion object {
        val FILE = ClipLevels(List(3) { 254.5f / 255f }, List(3) { 1.5f / 255f })
        private const val WIDTH = 32
        private const val HEIGHT = 16
        private const val STEP = 1.5f / 255f

        /** [p] with only what a tone goes through: nothing that looks at its surroundings or its place. */
        internal fun flat(p: DevelopParams) = p.copy(
            grain = 0f, filmGrain = 0f, halation = 0f, filmHalo = 0f, extremeHalation = false, bloom = 0f, anamorphic = 0f, localContrast = 0f, highpassContrast = 0f,
            lumaContrast = 0f, denoise = 0f, colorDenoise = null, sharpening = 0f, skinRetouch = 0f, vignetteAmount = 0f, portraitRetouch = 0f,
            depthBlur = 0f, straighten = 0f, perspectiveVertical = 0f, perspectiveHorizontal = 0f, lensDistortion = 0f, lensAnamorphic = 0f,
            lensFisheye = 0f, caRed = 0f, caBlue = 0f, scale = 100f, cropLeft = 0f, cropTop = 0f, cropRight = 1f, cropBottom = 1f, rotation = 0,
            masks = emptyList(), leaks = emptyList(), filmLeaks = emptyList(), fx = emptyList(), healSpots = emptyList(), imprint = null,
        )

        /** What is lost with [p]: the most and the least light there can be, sent through the same develop. */
        suspend fun of(p: DevelopParams, asShot: DevelopParams, lut: LutData?, film: FilmData?, renderer: ThumbnailRenderer): ClipLevels {
            val flat = flat(p)
            val pixels = ByteBuffer.allocateDirect(WIDTH * HEIGHT * 6).order(ByteOrder.nativeOrder())
            val most = PortraitRetouch.floatToHalf(64f)
            for (i in 0 until WIDTH * HEIGHT * 3) pixels.putShort(i * 2, if (i / 3 % WIDTH < WIDTH / 2) most else 0)
            val image = PreviewImage(WIDTH, HEIGHT, pixels, WIDTH, HEIGHT)
            val s = ShaderParams.from(
                flat, asShot, lut, LensTransform(LensInfo.none(WIDTH, HEIGHT), flat), image, bloomSources = null, skinMask = null, film = film,
            )
            val out = renderer.render(s, image, WIDTH)
            fun at(x: Int): List<Float> {
                val v = out.getPixel(x, out.height / 2)
                return listOf(16, 8, 0).map { ((v shr it) and 0xff) / 255f }
            }
            return from(at(out.width / 4), at(out.width * 3 / 4))
        }

        internal fun from(white: List<Float>, black: List<Float>): ClipLevels {
            // An inverted curve or the like: there is no white to speak of.
            if ((0 until 3).any { white[it] - black[it] <= 0.2f }) return FILE
            return ClipLevels(List(3) { minOf(white[it] - STEP, FILE.white[it]) }, List(3) { maxOf(black[it] + STEP, FILE.black[it]) })
        }
    }
}
