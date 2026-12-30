package app.rawboy.camera.edit

import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.auto.analysis.SceneAnalyzer
import app.rawboy.auto.analysis.SceneLight
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.Edition
import app.rawboy.camera.ShotDevelop
import app.rawboy.camera.capture.ManualWhite
import app.rawboy.camera.platform.CameraPlatform
import app.rawboy.color.BwFilter
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.develop.ImprintFacts
import app.rawboy.develop.withCrop
import app.rawboy.lens.FrameAspect
import app.rawboy.gl.PreviewImage
import app.rawboy.session.RenderContext
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * How a photo was shot, kept in the app's own files beside its edit ([PhotoEditStore]): the camera's develop with every value,
 * how the raw's black was taken off, and the look as it was picked. "As shot" and Revert in the editor come from this, whatever
 * the camera's settings are by then. A finished JPEG's record has only what is in its pixels already ([baked]). Counterpart
 * of iOS `CaptureRecipe.swift`.
 */
internal data class CaptureRecipe(
    val pick: Pick,
    /** How the raw is decoded; its grain factors go with the look ([LookBases.grain]). */
    val render: RenderContext = RenderContext.DEFAULT,
    /** null for a raw that was saved without a develop (Pure RAW): [developed] the first time it is opened. */
    val scene: Scene? = null,
    val undeveloped: Undeveloped? = null,
    /** Effects in a JPEG's or HEIC's pixels; null for a raw. */
    val baked: Set<BakedEffect>? = null,
    /** What a frame or stamp added later can say of the shot; null: only what the file says. */
    val facts: ImprintFacts? = null,
) {
    /** The look and the sliders as they were set in the camera. */
    data class Pick(
        val look: LookPick,
        /** Film was on too with black and white. */
        val filmMono: Boolean = false,
        val exposureEv: Float = 0f,
        val warmth: Float = 0f,
        val filter: BwFilter = BwFilter.NONE,
        val grain: Boolean = true,
        val extremeHalation: Boolean = false,
    ) {
        /** Camera settings that develop with this look, and nothing else of the camera's. */
        fun settings(): CameraSettings = look.applied(
            CameraSettings(
                exposureEv = exposureEv, warmth = warmth, grain = grain, filter = filter, film = filmMono,
                mono = look.kind == LookPick.Kind.MONO, extremeHalation = extremeHalation,
            ),
        )

        companion object {
            fun of(s: CameraSettings) = Pick(LookPick.of(s), s.filmMono, s.exposureEv, s.warmth, s.filter, s.grain, s.extremeHalation)
        }
    }

    /** The photo's own part of its develop: what every look starts from. JSON of [Edits.encodeFull]. */
    data class Scene(
        /** The develop the photo was saved with, crop and all: "As shot". */
        val shot: JSONObject,
        /** The auto develop before the look, with an exposure or white held by hand. */
        val base: JSONObject,
        /** The same without what was held by hand; null when nothing was. What Auto goes to. */
        val free: JSONObject? = null,
        val hasFace: Boolean = false,
        val floors: ShotDevelop.Floors = ShotDevelop.Floors(),
    )

    /** What the camera knew about a raw it didn't develop. The defaults suit a raw nobody recorded. */
    data class Undeveloped(
        val noiseScale: Float? = null,
        val captureEv: Float = 0f,
        val lockedEv: Float? = null,
        val flash: Boolean = false,
        val white: ManualWhite? = null,
        val iso: Float = 0f,
        val exposureSeconds: Float = 0f,
        val postRawBoost: Float = 1f,
        val aspect: FrameAspect = FrameAspect.FULL,
        val zoom: Float = 1f,
    )

    /**
     * This record with the [scene] of a raw the camera didn't develop, worked out as the camera would have: [base] is the
     * opened photo's 512 px copy, [defaults] its as-shot values.
     */
    fun developed(base: PreviewImage, iso: Float, defaults: DevelopParams, noise: NoiseLevel, platform: CameraPlatform): CaptureRecipe {
        val u = undeveloped ?: Undeveloped()
        val scale = u.noiseScale ?: ShotDevelop.noiseIsoScale(platform.noise, front = false, effectiveFrames = 1f)
        val stats = SceneAnalyzer.analyze(base, null, if (iso > 0f) iso else u.iso, CameraViewModel.METER_CENTRE)
        val metered = AutoTone.develop(stats, defaults, scale, false, NoiseLevel.NONE, !u.flash, u.captureEv, false)
        val light = SceneLight(u.exposureSeconds, u.postRawBoost, u.captureEv)
        val free = ShotDevelop.autoBase(metered, stats, light, u.flash, null)
        val held = ShotDevelop.withWhite(ShotDevelop.autoBase(metered, stats, light, u.flash, u.lockedEv), u.white)
        val floors = ShotDevelop.floors(stats, scale, noise)
        val e = FrameAspect.cropEdges(u.aspect, base.fullWidth, base.fullHeight, u.zoom)
        val shot = develop(pick.settings(), held, stats.hasFace, floors, platform).copy(
            cropLeft = e.left, cropTop = e.top, cropRight = e.right, cropBottom = e.bottom,
        )
        return copy(scene = sceneOf(shot, held, free, stats.hasFace, floors), undeveloped = null)
    }

    fun toJson(): JSONObject {
        val o = JSONObject().put("format", FORMAT).put("version", VERSION)
        o.put(
            "pick",
            JSONObject().put("look", pick.look.text).put("filmMono", pick.filmMono).put("exposureEv", num(pick.exposureEv))
                .put("warmth", num(pick.warmth)).put("filter", pick.filter.key).put("grain", pick.grain)
                .apply { if (pick.extremeHalation) put("extremeHalation", true) },
        )
        o.put("render", render.toJson())
        scene?.let { s ->
            val j = JSONObject().put("shot", s.shot).put("base", s.base).put("hasFace", s.hasFace)
                .put("denoise", num(s.floors.denoise)).put("shadows", num(s.floors.shadows))
                .put("noiseLuma", num(s.floors.noise.luma)).put("noiseChroma", num(s.floors.noise.chroma))
            s.free?.let { j.put("free", it) }
            o.put("scene", j)
        }
        undeveloped?.let { u ->
            val j = JSONObject().put("captureEv", num(u.captureEv)).put("flash", u.flash).put("iso", num(u.iso))
                .put("exposureSeconds", num(u.exposureSeconds)).put("postRawBoost", num(u.postRawBoost))
                .put("aspect", u.aspect.id).put("zoom", num(u.zoom))
            u.noiseScale?.let { j.put("noiseScale", num(it)) }
            u.lockedEv?.let { j.put("lockedEv", num(it)) }
            u.white?.let { j.put("kelvin", num(it.kelvin)).put("tint", num(it.tint)) }
            o.put("undeveloped", j)
        }
        baked?.let { b -> o.put("baked", JSONArray(b.map { it.key })) }
        facts?.let { o.put("facts", it.toJson()) }
        return o
    }

    companion object {
        private const val FORMAT = "rawboy-capture"
        private const val VERSION = 1

        /** The camera's develop of a raw: the look on the auto [base], the phone's own look and the scene's [floors]. */
        fun develop(s: CameraSettings, base: DevelopParams, hasFace: Boolean, floors: ShotDevelop.Floors, platform: CameraPlatform): DevelopParams =
            ShotDevelop.floored(ShotDevelop.looked(s, base, hasFace, platform), floors)

        fun sceneOf(shot: DevelopParams, base: DevelopParams, free: DevelopParams, hasFace: Boolean, floors: ShotDevelop.Floors) = Scene(
            Edits.encodeFull(shot), Edits.encodeFull(base), if (free == base) null else Edits.encodeFull(free), hasFace, floors,
        )

        /** null when [text] isn't a record, or one of a later version. */
        fun parse(text: String?): CaptureRecipe? {
            val o = try {
                JSONObject(text ?: return null)
            } catch (_: JSONException) {
                return null
            }
            if (o.optString("format") != FORMAT || o.optInt("version") > VERSION) return null
            val p = o.optJSONObject("pick") ?: return null
            fun JSONObject.f(key: String, or: Float = 0f) = optDouble(key).toFloat().takeIf { it.isFinite() } ?: or
            fun JSONObject.orNull(key: String) = optDouble(key).toFloat().takeIf { it.isFinite() }
            val pick = Pick(
                LookPick.parse(p.optString("look")) ?: return null, p.optBoolean("filmMono"), p.f("exposureEv"), p.f("warmth"),
                BwFilter.fromKey(p.optString("filter")) ?: BwFilter.NONE, p.optBoolean("grain", true), p.optBoolean("extremeHalation"),
            )
            val scene = o.optJSONObject("scene")?.let { s ->
                val shot = s.optJSONObject("shot")
                val base = s.optJSONObject("base")
                if (shot == null || base == null) null else Scene(
                    shot, base, s.optJSONObject("free"), s.optBoolean("hasFace"),
                    ShotDevelop.Floors(s.f("denoise"), s.f("shadows"), NoiseLevel(s.f("noiseLuma"), s.f("noiseChroma"))),
                )
            }
            val undeveloped = o.optJSONObject("undeveloped")?.let { u ->
                val kelvin = u.orNull("kelvin")
                Undeveloped(
                    u.orNull("noiseScale"), u.f("captureEv"), u.orNull("lockedEv"), u.optBoolean("flash"),
                    kelvin?.let { ManualWhite(it, u.f("tint")) }, u.f("iso"), u.f("exposureSeconds"), u.f("postRawBoost", 1f),
                    FrameAspect.byId(u.optString("aspect")), u.f("zoom", 1f).coerceAtLeast(1f),
                )
            }
            val baked = o.optJSONArray("baked")?.let { a -> (0 until a.length()).mapNotNull { BakedEffect.byKey(a.optString(it)) }.toSet() }
            return CaptureRecipe(pick, RenderContext.parse(o.optJSONObject("render")), scene, undeveloped, baked, ImprintFacts.parse(o.optJSONObject("facts")))
        }

        private val NOTE = Regex("""cameraMode=(\w+) lut=(\S+)""")

        /**
         * For a photo nobody recorded (shot before there was an editor): the look its ImageDescription names
         * ([CameraSettings.descriptionNote]), else the one the camera has now ([current]).
         */
        fun unrecorded(description: String?, raw: Boolean, current: CameraSettings, render: RenderContext): CaptureRecipe {
            val m = description?.let { NOTE.find(it) }
            val look = m?.let { found ->
                val id = found.groupValues[2]
                when (found.groupValues[1]) {
                    "film" -> LookPick(LookPick.Kind.FILM, id).takeIf { Edition.filmLooks.any { l -> l.id == id } }
                    "bw" -> LookPick(LookPick.Kind.MONO, id).takeIf { Edition.monoLooks.any { l -> l.id == id } }
                    else -> LookPick(LookPick.Kind.LUT, id).takeIf { Edition.looks.any { l -> l.id == id } }
                }
            }
            val pick = if (look != null) Pick(look) else Pick.of(current).copy(exposureEv = 0f, warmth = 0f)
            // Of an older JPEG only the look is known to be in it.
            return CaptureRecipe(pick, render, baked = if (raw) null else if (look != null) setOf(BakedEffect.FILM) else emptySet())
        }

        /** Floats via their shortest decimal, so 0.1 is written as 0.1 and read back the same. */
        private fun num(f: Float): Double = f.toString().toDouble()
    }
}
