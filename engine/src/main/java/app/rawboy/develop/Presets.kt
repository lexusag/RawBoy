package app.rawboy.develop

import app.rawboy.auto.looks.Looks
import app.rawboy.auto.looks.RetiredLooks
import app.rawboy.color.ChannelOrder
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Groups of sliders a preset can hold. Geometry (rotation, flips, straighten, crop) belongs to one photo and is
 * never part of a preset. [key] is the name in preset files (shared with RawBoy Web's Presets.ts).
 */
enum class PresetGroup(val key: String, val label: String, val fields: List<String>) {
    // The film fields belong to the tone mapper: Film is its fourth choice (film != null).
    LIGHT(
        "light", "Light",
        listOf(
            "toneMapper", "film", "filmAmount", "filmGrain", "halation",
            "exposure", "contrast", "lumaContrast", "highlights", "shadows", "whites", "blacks",
        ),
    ),
    WHITE_BALANCE("whiteBalance", "White balance", listOf("temperature", "tint")),
    CURVES("curves", "Curves", listOf("curves")),
    COLOR(
        "color", "Color",
        listOf(
            "saturation", "channelOrder", "redHue", "redPurity", "greenHue", "greenPurity", "blueHue", "bluePurity",
            "tintHue", "tintPurity",
        ),
    ),
    DETAIL(
        "detail", "Detail",
        listOf(
            "localContrast", "highpassContrast",
            "grain", "grainSize", "grainRoughness", "grainColor", "bloom", "anamorphic", "anamorphicColor", "anamorphicGhosts",
            "depthBlur", "depthFalloff", "depthEdge",
        ),
    ),
    // Its own group, off by default: RawBoy Auto measures denoise and sharpening on each photo (its ISO and noise), and
    // a preset overrides that only when it holds this group.
    DENOISE("denoise", "Denoise & sharpening", listOf("denoise", "colorDenoise", "sharpening")),
    RETOUCH(
        "retouch", "Retouch",
        listOf(
            "skinRetouch", "portraitRetouch",
            "retouchBlemishes", "retouchSkinEven", "retouchRedness",
            "retouchUnderEye", "retouchLines", "retouchShine",
        ),
    ),
    HEALING("healing", "Healing (found on each photo)", listOf("blemishRemoval", "bumpRemoval")),
    LUT("lut", "LUT", listOf("lut", "lutAmount")),
    LENS("lens", "Lens", listOf("lensProfile", "lensDistortion", "lensAnamorphic", "lensFisheye", "lensFisheyeFov", "lensFisheyeAuto", "lensFisheyeCircle", "lensFisheyeX", "lensFisheyeY", "lensCrop", "caRed", "caBlue", "vignetteAmount", "vignetteMidpoint")),
    MASKS("masks", "Masks (gradients only)", listOf("masks")),
    LEAKS("leaks", "Light leaks (generated)", listOf("filmLeaks")),
    ;

    companion object {
        fun ofKey(key: String): PresetGroup? = entries.firstOrNull { it.key == key }

        /**
         * What the save dialog ticks first: lens corrections are usually specific to one camera and lens, masks to one
         * composition, denoise to one photo's noise (Auto measures it per photo), and Detail (grain, bloom, flare) is a
         * look rather than a correction, so it is a deliberate choice.
         */
        val DEFAULT: Set<PresetGroup> = entries.toSet() - LENS - MASKS - DENOISE - DETAIL - LEAKS
    }
}

/**
 * A named set of slider values. [values] holds only the fields of [groups] (by DevelopParams property name);
 * applying it overrides those and leaves everything else as it is. [id] is local to one device. [lens] is the lens
 * name of the photo it was saved on ("" = the file names none), null for presets from before it was recorded.
 */
data class Preset(
    val id: String,
    val name: String,
    val groups: Set<PresetGroup>,
    val values: Map<String, Any?>,
    val lens: String? = null,
) {
    /**
     * A lens preset holds the Lens group alone: RawBoy Auto keeps it for photos taken with [lens] and applies it on top
     * of their look (or RawBoy preset), changing only the lens corrections.
     */
    val isLensPreset: Boolean get() = groups == setOf(PresetGroup.LENS)

    /**
     * The preset makes photos black and white: Saturation -100, or a bundled monochrome LUT at full strength (and no
     * film stock, which drops the LUT). Preset lists show these in their own section.
     */
    val isMonochrome: Boolean get() {
        if ((values["saturation"] as? Float ?: 0f) <= -100f) return true
        return values["film"] == null && Looks.isMonochromeLut(values["lut"] as? String) &&
            (values["lutAmount"] as? Float ?: 100f) >= 100f
    }
}

/** Capturing, applying and the JSON file format of [Preset]s (mirrored in web's Presets.ts). */
object Presets {
    const val FORMAT = "rawboy-preset"
    const val VERSION = 1

    fun capture(name: String, params: DevelopParams, groups: Set<PresetGroup>, lens: String? = null): Preset {
        val values = LinkedHashMap<String, Any?>()
        for (g in PresetGroup.entries) if (g in groups) for (f in g.fields) values[f] = get(params, f)
        return Preset(newId(), name.trim(), groups, values, lens?.trim())
    }

    /**
     * A lens preset ([Preset.isLensPreset]) of [params]' lens corrections for the lens named [lens], called [name] (by
     * default after the lens, or "Lens preset" when the file names none). Manual lenses record no name: their presets
     * are named by hand and picked in Auto ([chosenLensPreset]).
     */
    fun captureLens(params: DevelopParams, lens: String, name: String = lens): Preset =
        capture(name.trim().ifBlank { lens.trim().ifBlank { "Lens preset" } }, params, setOf(PresetGroup.LENS), lens.trim().ifBlank { null })

    /** Whether [preset] was made for the lens named [lens]: same name, ignoring case and outer spaces; never a blank one. */
    fun isFor(preset: Preset, lens: String): Boolean =
        lens.isNotBlank() && preset.lens?.trim().equals(lens.trim(), ignoreCase = true)

    /**
     * [presets] in sections for a list: colour ones, then black and white ones ([Preset.isMonochrome]) under their own
     * heading. With no black and white preset there is one section without a heading (null).
     */
    fun sections(presets: List<Preset>): List<Pair<String?, List<Preset>>> {
        val (mono, color) = presets.partition { it.isMonochrome }
        if (mono.isEmpty()) return listOf(null to presets)
        return listOfNotNull(if (color.isEmpty()) null else "Color" to color, "Black & white" to mono)
    }

    /**
     * [presets] by what they hold, for Pro's list: Lens (lens presets), Detail (only the Detail and Denoise &
     * sharpening groups) and Mixed (everything else). Empty types are left out.
     */
    fun typeSections(presets: List<Preset>): List<Pair<String, List<Preset>>> {
        val byType = presets.groupBy {
            when {
                it.isLensPreset -> "Lens"
                it.groups.isNotEmpty() && it.groups.all { g -> g == PresetGroup.DETAIL || g == PresetGroup.DENOISE } -> "Detail"
                else -> "Mixed"
            }
        }
        return listOf("Lens", "Detail", "Mixed").mapNotNull { label -> byType[label]?.let { label to it } }
    }

    /**
     * The lens preset among [presets] for the lens named [lens] (the last one when there are several); null if none or
     * the file names no lens (a manual lens: its presets are picked by hand, [chosenLensPreset]).
     */
    fun lensPresetFor(presets: List<Preset>, lens: String): Preset? = presets.lastOrNull { it.isLensPreset && isFor(it, lens) }

    /** [chosenLensPreset]'s choice for "no lens preset". */
    const val NO_LENS_PRESET = "none"

    /**
     * The lens preset a photo taken with [lens] gets for [choice]: null = by its lens ([lensPresetFor]),
     * [NO_LENS_PRESET] = none, else the lens preset with that id (none if it was removed).
     */
    fun chosenLensPreset(presets: List<Preset>, choice: String?, lens: String): Preset? = when (choice) {
        null -> lensPresetFor(presets, lens)
        NO_LENS_PRESET -> null
        else -> presets.firstOrNull { it.isLensPreset && it.id == choice }
    }

    /**
     * [presets] with [lensPreset] in place of the one it updates, keeping its id and position; else added at the end.
     * It updates the one of the same name for the same lens (or for no lens, as manual lenses record), so one photo can
     * save several named lens presets side by side.
     */
    fun putLensPreset(presets: List<Preset>, lensPreset: Preset): List<Preset> {
        val lens = lensPreset.lens?.trim().orEmpty()
        val old = presets.lastOrNull {
            it.isLensPreset && (if (lens.isNotEmpty()) isFor(it, lens) else it.lens.isNullOrBlank()) &&
                it.name.trim().equals(lensPreset.name.trim(), ignoreCase = true)
        } ?: return presets + lensPreset
        return presets.map { if (it === old) lensPreset.copy(id = old.id) else it }
    }

    /**
     * [preset] without its Denoise & sharpening group (null when nothing else is left); [preset] itself when it has
     * none. RawBoy Auto's "Auto denoise all" uses it so the measured values win again. Port of web's withoutDenoise.
     */
    fun withoutDenoise(preset: Preset): Preset? {
        if (PresetGroup.DENOISE !in preset.groups) return preset
        val groups = preset.groups - PresetGroup.DENOISE
        if (groups.isEmpty()) return null
        return preset.copy(groups = groups, values = preset.values - PresetGroup.DENOISE.fields.toSet())
    }

    /**
     * [copied] with [own]'s Lens group in place of its own (none when [own] has none); null when nothing is left.
     * RawBoy Auto's "Copy previous" uses it, so a photo keeps its lens corrections. Port of web's keepingLens.
     */
    fun keepingLens(copied: Preset?, own: Preset?): Preset? {
        val lens = own?.takeIf { PresetGroup.LENS in it.groups }
        val fields = PresetGroup.LENS.fields.toSet()
        if (lens == null) {
            if (copied == null || PresetGroup.LENS !in copied.groups) return copied
            val groups = copied.groups - PresetGroup.LENS
            return if (groups.isEmpty()) null else copied.copy(groups = groups, values = copied.values - fields)
        }
        val values = lens.values.filterKeys { it in fields }
        val base = keepingLens(copied, null) ?: return lens.copy(groups = setOf(PresetGroup.LENS), values = values)
        return base.copy(groups = base.groups + PresetGroup.LENS, values = base.values + values)
    }

    /** [params] with the preset's stored fields; fields it doesn't hold (or doesn't know) stay. */
    fun apply(preset: Preset, params: DevelopParams): DevelopParams =
        preset.values.entries.fold(params) { p, (field, value) -> set(p, field, value) }

    fun newId(): String = UUID.randomUUID().toString()

    fun toJson(p: Preset): JSONObject = JSONObject().apply {
        put("format", FORMAT)
        put("version", VERSION)
        put("name", p.name)
        p.lens?.let { put("lens", it) }
        put("groups", JSONArray(PresetGroup.entries.filter { it in p.groups }.map { it.key }))
        put(
            "values",
            JSONObject().apply {
                // Floats via their shortest decimal, so 0.1 is written as 0.1, not 0.10000000149011612.
                for ((k, v) in p.values) {
                    @Suppress("UNCHECKED_CAST")
                    put(
                        k,
                        when {
                            k == "masks" -> Masks.toJson(v as? List<MaskLayer> ?: emptyList())
                            k == "filmLeaks" -> FilmLeaks.toJson(v as? List<FilmLeak> ?: emptyList())
                            v is ToneCurves -> v.toJson()
                            v is Float -> v.toString().toDouble()
                            else -> v ?: JSONObject.NULL
                        },
                    )
                }
            },
        )
    }

    /** One preset as an object, several as an array (what "Export all" writes). */
    fun encode(presets: List<Preset>): String =
        if (presets.size == 1) toJson(presets[0]).toString(2) else JSONArray(presets.map(::toJson)).toString(2)

    /**
     * Presets in [text] (an object or an array of them), each with a fresh [Preset.id]. Unknown groups and
     * fields are skipped, so files from newer versions still load. Throws on text that isn't a preset file.
     */
    fun decode(text: String): List<Preset> {
        val trimmed = text.trim()
        val objects = if (trimmed.startsWith("[")) {
            val a = JSONArray(trimmed)
            List(a.length()) { a.getJSONObject(it) }
        } else {
            listOf(JSONObject(trimmed))
        }
        return objects.map(::fromJson)
    }

    private fun fromJson(o: JSONObject): Preset {
        require(o.optString("format") == FORMAT) { "Not a RawBoy preset" }
        val groupKeys = o.optJSONArray("groups") ?: JSONArray()
        val v = o.optJSONObject("values") ?: JSONObject()
        val groups = List(groupKeys.length()) { PresetGroup.ofKey(groupKeys.optString(it)) }.filterNotNull().toMutableSet()
        if (PresetGroup.RETOUCH in groups && v.has("blemishRemoval")) groups += PresetGroup.HEALING
        // Before denoise had its own group it was part of Detail. A preset with Detail but no Light (a denoise or grain
        // preset) keeps its denoise; one with Light leaves denoise to Auto, as it did (web's Presets.ts does the same).
        val oldDetail = PresetGroup.DETAIL in groups && PresetGroup.DENOISE !in groups &&
            PresetGroup.DENOISE.fields.any { v.has(it) }
        if (oldDetail && PresetGroup.LIGHT !in groups) groups += PresetGroup.DENOISE
        val known = groups.flatMap { it.fields }.toSet()
        val values = LinkedHashMap<String, Any?>()
        for (f in known) {
            if (!v.has(f)) continue
            val raw = v.get(f)
            values[f] = when {
                f == "masks" -> Masks.parseLayers(raw)
                f == "filmLeaks" -> FilmLeaks.parseLeaks(raw)
                f == "curves" -> ToneCurves.parse(raw) ?: continue
                raw == JSONObject.NULL -> null
                raw is Number -> raw.toFloat()
                else -> raw
            }
        }
        // Presets from before the separate colour denoise had one denoise for both: colour follows it.
        if ("denoise" in values && "colorDenoise" in known && !v.has("colorDenoise")) values["colorDenoise"] = null
        val lens = if (o.has("lens") && !o.isNull("lens")) o.optString("lens") else null
        return Preset(newId(), o.optString("name").ifBlank { "Preset" }, groups.toSet(), values, lens)
    }

    internal fun get(p: DevelopParams, field: String): Any? = when (field) {
        "toneMapper" -> p.toneMapper.key
        "film" -> p.film
        "filmAmount" -> p.filmAmount
        "filmGrain" -> p.filmGrain
        "halation" -> p.halation
        "curves" -> p.curves
        "exposure" -> p.exposure
        "contrast" -> p.contrast
        "lumaContrast" -> p.lumaContrast
        "highlights" -> p.highlights
        "shadows" -> p.shadows
        "whites" -> p.whites
        "blacks" -> p.blacks
        "temperature" -> p.temperature
        "tint" -> p.tint
        "saturation" -> p.saturation
        "channelOrder" -> p.channelOrder.key
        "redHue" -> p.redHue
        "redPurity" -> p.redPurity
        "greenHue" -> p.greenHue
        "greenPurity" -> p.greenPurity
        "blueHue" -> p.blueHue
        "bluePurity" -> p.bluePurity
        "tintHue" -> p.tintHue
        "tintPurity" -> p.tintPurity
        "denoise" -> p.denoise
        "colorDenoise" -> p.colorDenoise
        "sharpening" -> p.sharpening
        "localContrast" -> p.localContrast
        "highpassContrast" -> p.highpassContrast
        "grain" -> p.grain
        "grainSize" -> p.grainSize
        "grainRoughness" -> p.grainRoughness
        "grainColor" -> p.grainColor
        "bloom" -> p.bloom
        "anamorphic" -> p.anamorphic
        "anamorphicColor" -> p.anamorphicColor.key
        "anamorphicGhosts" -> p.anamorphicGhosts
        "depthBlur" -> p.depthBlur
        "depthFalloff" -> p.depthFalloff
        "depthEdge" -> p.depthEdge
        "skinRetouch" -> p.skinRetouch
        "blemishRemoval" -> p.blemishRemoval
        "bumpRemoval" -> p.bumpRemoval
        "portraitRetouch" -> p.portraitRetouch
        "retouchBlemishes" -> p.retouchBlemishes
        "retouchSkinEven" -> p.retouchSkinEven
        "retouchRedness" -> p.retouchRedness
        "retouchUnderEye" -> p.retouchUnderEye
        "retouchLines" -> p.retouchLines
        "retouchShine" -> p.retouchShine
        "lut" -> p.lut
        "lutAmount" -> p.lutAmount
        "lensProfile" -> p.lensProfile
        "lensDistortion" -> p.lensDistortion
        "lensAnamorphic" -> p.lensAnamorphic
        "lensFisheye" -> p.lensFisheye
        "lensFisheyeFov" -> p.lensFisheyeFov
        "lensFisheyeAuto" -> p.lensFisheyeAuto
        "lensFisheyeCircle" -> p.lensFisheyeCircle
        "lensFisheyeX" -> p.lensFisheyeX
        "lensFisheyeY" -> p.lensFisheyeY
        "lensCrop" -> p.lensCrop
        "caRed" -> p.caRed
        "caBlue" -> p.caBlue
        "vignetteAmount" -> p.vignetteAmount
        "vignetteMidpoint" -> p.vignetteMidpoint
        "masks" -> Masks.forPreset(p.masks) // strokes stay with the photo
        "filmLeaks" -> p.filmLeaks
        else -> throw IllegalArgumentException(field)
    }

    /** A value of the wrong type (a hand-edited file) leaves the field unchanged. */
    internal fun set(p: DevelopParams, field: String, value: Any?): DevelopParams {
        if (field == "lut") return if (value == null || value is String) p.copy(lut = (value as String?)?.let(RetiredLooks::lut)) else p
        if (field == "film") return if (value == null || value is String) p.copy(film = (value as String?)?.let(RetiredLooks::stock)) else p
        if (field == "colorDenoise" && value == null) return p.copy(colorDenoise = null)
        if (field == "anamorphicGhosts") return if (value is Boolean) p.copy(anamorphicGhosts = value) else p
        if (field == "lensProfile") return if (value is Boolean) p.copy(lensProfile = value) else p
        if (field == "lensFisheyeAuto") return if (value is Boolean) p.copy(lensFisheyeAuto = value) else p
        if (field == "toneMapper") return ToneMapper.fromKey(value as? String)?.let { p.copy(toneMapper = it) } ?: p
        if (field == "channelOrder") return ChannelOrder.fromKey(value as? String)?.let { p.copy(channelOrder = it) } ?: p
        if (field == "anamorphicColor") return AnamorphicColor.fromKey(value as? String)?.let { p.copy(anamorphicColor = it) } ?: p
        if (field == "curves") return if (value is ToneCurves) p.copy(curves = value) else p
        if (field == "masks") {
            // Fresh ids, so two photos never share a layer id.
            val layers = (value as? List<*>)?.filterIsInstance<MaskLayer>() ?: return p
            return p.copy(masks = layers.take(Masks.MAX_LAYERS).map { it.copy(id = Masks.newId()) })
        }
        if (field == "filmLeaks") {
            val fl = (value as? List<*>)?.filterIsInstance<FilmLeak>() ?: return p
            return p.copy(filmLeaks = fl.take(FilmLeaks.MAX_LEAKS).map { it.copy(id = Masks.newId()) })
        }
        val f = (value as? Number)?.toFloat()?.takeIf { it.isFinite() } ?: return p
        return when (field) {
            "filmAmount" -> p.copy(filmAmount = f)
            "filmGrain" -> p.copy(filmGrain = f)
            "halation" -> p.copy(halation = f)
            "exposure" -> p.copy(exposure = f)
            "contrast" -> p.copy(contrast = f)
            "lumaContrast" -> p.copy(lumaContrast = f)
            "highlights" -> p.copy(highlights = f)
            "shadows" -> p.copy(shadows = f)
            "whites" -> p.copy(whites = f)
            "blacks" -> p.copy(blacks = f)
            "temperature" -> p.copy(temperature = f)
            "tint" -> p.copy(tint = f)
            "saturation" -> p.copy(saturation = f)
            "redHue" -> p.copy(redHue = f)
            "redPurity" -> p.copy(redPurity = f)
            "greenHue" -> p.copy(greenHue = f)
            "greenPurity" -> p.copy(greenPurity = f)
            "blueHue" -> p.copy(blueHue = f)
            "bluePurity" -> p.copy(bluePurity = f)
            "tintHue" -> p.copy(tintHue = f)
            "tintPurity" -> p.copy(tintPurity = f)
            "denoise" -> p.copy(denoise = f)
            "colorDenoise" -> p.copy(colorDenoise = f)
            "sharpening" -> p.copy(sharpening = f)
            "localContrast" -> p.copy(localContrast = f)
            "highpassContrast" -> p.copy(highpassContrast = f)
            "grain" -> p.copy(grain = f)
            "grainSize" -> p.copy(grainSize = f)
            "grainRoughness" -> p.copy(grainRoughness = f)
            "grainColor" -> p.copy(grainColor = f)
            "bloom" -> p.copy(bloom = f)
            "anamorphic" -> p.copy(anamorphic = f)
            "depthBlur" -> p.copy(depthBlur = f)
            "depthFalloff" -> p.copy(depthFalloff = f)
            "depthEdge" -> p.copy(depthEdge = f)
            "skinRetouch" -> p.copy(skinRetouch = f)
            "blemishRemoval" -> p.copy(blemishRemoval = f)
            "bumpRemoval" -> p.copy(bumpRemoval = f)
            "portraitRetouch" -> p.copy(portraitRetouch = f)
            "retouchBlemishes" -> p.copy(retouchBlemishes = f)
            "retouchSkinEven" -> p.copy(retouchSkinEven = f)
            "retouchRedness" -> p.copy(retouchRedness = f)
            "retouchUnderEye" -> p.copy(retouchUnderEye = f)
            "retouchLines" -> p.copy(retouchLines = f)
            "retouchShine" -> p.copy(retouchShine = f)
            "lutAmount" -> p.copy(lutAmount = f)
            "lensDistortion" -> p.copy(lensDistortion = f)
            "lensAnamorphic" -> p.copy(lensAnamorphic = f)
            "lensFisheye" -> p.copy(lensFisheye = f)
            "lensFisheyeFov" -> p.copy(lensFisheyeFov = f)
            "lensFisheyeCircle" -> p.copy(lensFisheyeCircle = f)
            "lensFisheyeX" -> p.copy(lensFisheyeX = f)
            "lensFisheyeY" -> p.copy(lensFisheyeY = f)
            "lensCrop" -> p.copy(lensCrop = f)
            "caRed" -> p.copy(caRed = f)
            "caBlue" -> p.copy(caBlue = f)
            "vignetteAmount" -> p.copy(vignetteAmount = f)
            "vignetteMidpoint" -> p.copy(vignetteMidpoint = f)
            else -> p
        }
    }
}
