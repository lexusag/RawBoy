package app.rawboy.gl

import android.opengl.GLES30
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.pow

/**
 * Bloom's halo and tail for the live renderers (viewfinder, video), gathered once per frame on the ~512 px boosted copy
 * instead of per output pixel.
 *
 * `bloomScatter` (shaders/develop.glsl) reads 49 texels of the copy and 8 of the tail for every pixel: half of what the
 * viewfinder's develop cost with a LUT look on the Pixel 9 Pro. Both change only as fast as the copy does. The halo's taps lie
 * a whole copy texel apart, so the sum for a pixel between texels is the bilinear blend of the sums at the texels: gathered at
 * the texels and read with one bilinear tap (`uBloomPre`) it is the same sum, but for the knee being taken before the
 * blending instead of after. The tail is eight times coarser still. The core (9 taps of the picture itself) stays per pixel.
 *
 * The tail is scattered for this frame's exposure alone, not for [BloomTail]'s six bands: the shader's blend of the two
 * either side of the exposure is linear, so it can be taken before the scattering.
 */
internal class BloomPrepass {
    private val knee = Pass(HalationPrepass.KNEE_FRAGMENT)
    private val box = Pass(BOX_FRAGMENT)
    private val scatter = Pass(SCATTER_FRAGMENT)
    private val gather = Pass(GATHER_FRAGMENT)
    private val taps = taps()

    private val kneed = PassTarget()
    private val small = PassTarget()
    private val tail = PassTarget()
    private val gathered = PassTarget()

    /** 0.25 x halo + 0.45 x tail at the copy's size, to bind on the tail's unit; 0 before the first [draw]. */
    val texture: Int get() = gathered.texture

    /** Gathers the bloom of [boosted] (the highlight-boosted copy, [width] x [height]) at [exposure]. Leaves its framebuffer bound. */
    fun draw(quad: FullscreenQuad, boosted: Int, width: Int, height: Int, exposure: Float) {
        kneed.bindForDrawing(width, height)
        knee.use(boosted)
        GLES30.glUniform1f(knee.at("uExposure"), exposure)
        quad.draw()

        val tw = max(1, width / TAIL_SCALE)
        val th = max(1, height / TAIL_SCALE)
        small.bindForDrawing(tw, th)
        box.use(boosted)
        GLES30.glUniform2f(box.at("uTexel"), 1f / width, 1f / height)
        GLES30.glUniform2f(box.at("uOutTexel"), 1f / tw, 1f / th)
        quad.draw()

        tail.bindForDrawing(tw, th)
        scatter.use(small.texture)
        GLES30.glUniform2f(scatter.at("uTexel"), 1f / tw, 1f / th)
        val bands = tailBands(exposure)
        GLES30.glUniform3f(scatter.at("uBands"), bands[0], bands[1], bands[2])
        quad.draw()

        gathered.bindForDrawing(width, height)
        gather.use(kneed.texture)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tail.texture)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glUniform1i(gather.at("uTail"), 1)
        GLES30.glUniform2f(gather.at("uTexel"), 1f / width, 1f / height)
        GLES30.glUniform2f(gather.at("uTailTexel"), 1f / tw, 1f / th)
        GLES30.glUniform3fv(gather.at("uTaps"), taps.size / 3, taps, 0)
        quad.draw()
    }

    fun release() {
        listOf(knee, box, scatter, gather).forEach { it.release() }
        listOf(kneed, small, tail, gathered).forEach { it.release() }
    }

    private class Pass(fragment: String) {
        private val id = GlUtil.createProgram(HalationPrepass.VERTEX, fragment)
        private val uniforms = HashMap<String, Int>()

        fun at(name: String): Int = uniforms.getOrPut(name) { GLES30.glGetUniformLocation(id, name) }

        fun use(source: Int) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, source)
            GLES30.glUniform1i(at("uSource"), 0)
        }

        fun release() = GLES30.glDeleteProgram(id)
    }

    companion object {
        /** The tail's copy is this many times smaller than the halo's (512 to 64 px). */
        private const val TAIL_SCALE = 8
        internal const val TAPS = 22

        // 8x box: 4x4 bilinear taps, each the mean of 2x2 source texels.
        internal const val BOX_FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform vec2 uTexel;
uniform vec2 uOutTexel;
out vec4 fragColor;
void main() {
    vec2 uv = gl_FragCoord.xy * uOutTexel;
    vec3 s = vec3(0.0);
    for (int j = 0; j < 4; ++j) {
        for (int i = 0; i < 4; ++i) s += texture(uSource, uv + vec2(float(2 * i - 3), float(2 * j - 3)) * uTexel).rgb;
    }
    fragColor = vec4(s * 0.0625, 1.0);
}
"""

        // BloomTail's kernel (keep the two in step), its light kneed (develop.glsl's bloomKnee) at two exposures and blended.
        internal const val SCATTER_FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform vec2 uTexel;
uniform vec3 uBands; // the two exposures, the share of the second
out vec4 fragColor;
void main() {
    vec2 uv = gl_FragCoord.xy * uTexel;
    vec3 s = vec3(0.0);
    float ws = 0.0;
    for (int j = -6; j <= 6; ++j) {
        for (int i = -6; i <= 6; ++i) {
            float r2 = float(i * i + j * j);
            float rim = 1.0 - r2 / 49.0;
            if (rim <= 0.0) continue;
            float w = pow(1.0 + sqrt(r2) / 0.6, -2.2) * rim * rim;
            vec3 c = texture(uSource, uv + vec2(i, j) * uTexel).rgb;
            vec2 k = smoothstep(vec2(0.36), vec2(1.44), max(c.r, max(c.g, c.b)) * uBands.xy);
            s += w * mix(k.x, k.y, uBands.z) * c;
            ws += w;
        }
    }
    fragColor = vec4(s / ws, 1.0);
}
"""

        // bloomScatter's halo and tail (develop.glsl) at this texel: keep them in step ([taps] has the halo's weights).
        internal const val GATHER_FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform sampler2D uTail;
uniform vec2 uTexel;
uniform vec2 uTailTexel;
uniform vec3 uTaps[$TAPS]; // offset in texels, weight
out vec4 fragColor;
// The cubic B-spline of develop.glsl's bloomTailBand.
vec3 tailAt(vec2 uv) {
    vec2 st = uv / uTailTexel - 0.5;
    vec2 i = floor(st);
    vec2 f = st - i;
    vec2 f2 = f * f;
    vec2 f3 = f2 * f;
    vec2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0;
    vec2 w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
    vec2 w3 = f3 / 6.0;
    vec2 g0 = w0 + w1;
    vec2 g1 = 1.0 - g0;
    vec2 h0 = (i - 0.5 + w1 / g0) * uTailTexel;
    vec2 h1 = (i + 1.5 + w3 / g1) * uTailTexel;
    return g0.y * (g0.x * texture(uTail, h0).rgb + g1.x * texture(uTail, vec2(h1.x, h0.y)).rgb)
         + g1.y * (g0.x * texture(uTail, vec2(h0.x, h1.y)).rgb + g1.x * texture(uTail, h1).rgb);
}
void main() {
    vec2 uv = gl_FragCoord.xy * uTexel;
    vec3 halo = vec3(0.0);
    for (int i = 0; i < $TAPS; ++i) halo += uTaps[i].z * texture(uSource, uv + uTaps[i].xy * uTexel).rgb;
    fragColor = vec4(0.25 * vec3(1.024, 1.004, 0.968) * halo + 0.45 * tailAt(uv), 1.0);
}
"""

        /** Which of [BloomTail]'s bands lie either side of [exposure]: their exposures and the share of the second. */
        internal fun tailBands(exposure: Float): FloatArray {
            val ev = (ln(max(exposure, 1e-6f)) / ln(2f)).coerceIn(0f, BloomTail.BANDS - 1f)
            val band = minOf(floor(ev), BloomTail.BANDS - 2f)
            return floatArrayOf(2f.pow(band), 2f.pow(band + 1f), ev - band)
        }

        /**
         * bloomScatter's halo weights, summing to 1, as (x, y, weight) of bilinear taps: two texels side by side are read by
         * one tap between them, which weighs them exactly.
         */
        internal fun taps(): FloatArray {
            fun weight(i: Int, j: Int): Float {
                val r2 = (i * i + j * j).toFloat()
                val rim = max(1f - r2 / 12.25f, 0f)
                return exp(-r2 / 2.88f) * rim * rim
            }
            val out = ArrayList<Float>()
            var sum = 0f
            for (j in -3..3) for (i in -3..3 step 2) {
                val a = weight(i, j)
                val b = if (i < 3) weight(i + 1, j) else 0f
                if (a + b <= 0f) continue
                out += listOf(i + b / (a + b), j.toFloat(), a + b)
                sum += a + b
            }
            return FloatArray(out.size) { if (it % 3 == 2) out[it] / sum else out[it] }
        }
    }
}

/** A texture of a live renderer's own pass and the framebuffer that draws into it, made anew when its size changes. */
internal class PassTarget(private val format: Int = GLES30.GL_RGBA16F, private val filter: Int = GLES30.GL_LINEAR) {
    var texture = 0
        private set
    private var framebuffer = 0
    private var width = 0
    private var height = 0

    /** For a pass that draws the whole target: its old picture isn't kept. */
    fun bindForDrawing(w: Int, h: Int) {
        if (texture == 0 || w != width || h != height) allocate(w, h)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        discardOldPicture()
        GLES30.glViewport(0, 0, w, h)
    }

    private fun allocate(w: Int, h: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        if (texture == 0) {
            texture = GlUtil.createTexture(filter)
            val ids = IntArray(1)
            GLES30.glGenFramebuffers(1, ids, 0)
            framebuffer = ids[0]
        }
        width = w
        height = h
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, format, w, h, 0, GLES30.GL_RGBA,
            if (format == GLES30.GL_RGB10_A2) GLES30.GL_UNSIGNED_INT_2_10_10_10_REV else GLES30.GL_HALF_FLOAT, null,
        )
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, texture, 0)
        val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        check(status == GLES30.GL_FRAMEBUFFER_COMPLETE) { "live pass FBO incomplete: 0x${status.toString(16)}" }
    }

    fun release() {
        if (texture != 0) {
            GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
            GLES30.glDeleteTextures(1, intArrayOf(texture), 0)
        }
        texture = 0
        framebuffer = 0
        width = 0
        height = 0
    }
}
