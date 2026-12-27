package app.rawboy.gl

import android.opengl.GLES30

/**
 * The grain of a picture that doesn't move its grain (the photo viewfinder), drawn once and kept.
 *
 * `grainNoise` (shaders/develop.glsl) hashes up to 64 grains for every pixel, and a photo's grain depends on nothing but the
 * pixel's place: every frame of the viewfinder worked out the same numbers again, a third of its develop on the Pixel 9 Pro.
 * Here they are drawn once by the shader's own `grainField` into a texture as large as the picture on the screen, which the
 * develop then reads pixel for pixel (`uGrainHeld`). How strong the grain is and how it is skewed by the tone under it stay
 * the develop shader's, so the picture is the same.
 */
internal class GrainField {
    private var program: DevelopProgram? = null
    // 10 bits over -4..4 of the grain's standard deviation: far finer than the grain's strength in the picture needs.
    private val target = PassTarget(GLES30.GL_RGB10_A2, GLES30.GL_NEAREST)
    private var drawn: Place? = null

    /** To bind on the skin mask's unit, which no live picture uses. */
    val texture: Int get() = target.texture

    /** Everything the numbers depend on. */
    private data class Place(
        val width: Int, val height: Int, val viewport: PixelRect, val scaleX: Float, val scaleY: Float, val uvRect: List<Float>,
        val output: PixelRect, val grainSize: Float, val roughness: Float,
    )

    /**
     * The grain for a picture drawn by `DevelopProgram.bind` with the same [p], [g], [scaleX], [scaleY] and [uvRect] into
     * [viewport] of a [width] x [height] target. Binds its own framebuffer when it draws.
     */
    fun update(
        quad: FullscreenQuad, p: ShaderParams, g: SampleGeometry, scaleX: Float, scaleY: Float, width: Int, height: Int,
        viewport: PixelRect = PixelRect(0, 0, width, height), uvRect: FloatArray = DevelopProgram.FULL_UV_RECT,
    ) {
        val place = Place(
            width, height, viewport, scaleX, scaleY, uvRect.toList(), g.output, g.grainSize * p.grainSizeScale, p.grainRoughness,
        )
        if (place == drawn && texture != 0) return
        val program = program ?: DevelopProgram(forExport = false, fragment = SOURCE).also { program = it }
        target.bindForDrawing(width, height)
        GLES30.glViewport(viewport.x, viewport.y, viewport.width, viewport.height)
        program.bind(p, g, scaleX, scaleY, flipY = true, uvRect = uvRect)
        quad.draw()
        drawn = place
    }

    fun release() {
        program?.release()
        program = null
        target.release()
        drawn = null
    }

    companion object {
        internal val SOURCE: String by lazy {
            Shaders.fragmentWithMain(
                """
void main() {
    fragColor = vec4(grainField(uOutOrigin + vUv * uOutSpan) / GRAIN_HELD_RANGE + 0.5, 1.0);
}
""",
            )
        }
    }
}
