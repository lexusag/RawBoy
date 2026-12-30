package app.rawboy.session

import android.content.Context
import android.net.Uri
import android.util.Half
import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.color.WhiteBalance
import app.rawboy.color.WhitePicker
import app.rawboy.diagnostics.CrashLog
import app.rawboy.develop.CropRect
import app.rawboy.develop.BrushGuide
import app.rawboy.develop.BrushRaster
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FaceRetouch
import app.rawboy.develop.FaceRoster
import app.rawboy.develop.HealSpots
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.Masks
import app.rawboy.develop.crop
import app.rawboy.export.DepthMap
import app.rawboy.export.ExportSettings
import app.rawboy.export.Exporter
import app.rawboy.export.OutputNaming
import app.rawboy.film.FilmData
import app.rawboy.gl.BloomSources
import app.rawboy.gl.BloomTail
import app.rawboy.gl.BokehTexture
import app.rawboy.gl.DetailTile
import app.rawboy.gl.FilmHalo
import app.rawboy.gl.FlareSource
import app.rawboy.gl.PixelRect
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.WaveletDenoise
import app.rawboy.gl.ZoomMath
import app.rawboy.lens.FisheyeCircle
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.lut.LutData
import app.rawboy.lut.LutLoader
import app.rawboy.raw.RawImage
import app.rawboy.raw.ShotInfo
import app.rawboy.retouch.FaceWork
import app.rawboy.retouch.PortraitBasis
import app.rawboy.retouch.PortraitRetouch
import app.rawboy.retouch.PortraitWeights
import app.rawboy.retouch.RetouchMap
import app.rawboy.retouch.SkinMask
import app.rawboy.retouch.SkinSegmenter
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * One open photo and everything the develop pipeline needs for it: the decoded raw,
 * its preview and whole-image textures, skin mask, blemish healing, the 100% view's
 * tiles, LUTs and export. Holds no UI state; apps keep their own and pass the
 * current [DevelopParams] in through [setParams].
 *
 * Runs its work in [scope] (a ViewModel's scope); call from the main thread.
 */
class PhotoSession(
    private val context: Context,
    private val scope: CoroutineScope,
    /** Soft failures to show the user (e.g. skin detection failing). */
    private val onMessage: (String) -> Unit,
    lutCacheSize: Int = 4,
    /** Loads LUTs; apps with their own LUT cache pass it so a LUT is loaded only once. */
    private val lutLoader: (suspend (String) -> LutData)? = null,
    /** Loads film stocks (DevelopParams.film) with both LUTs; null = the session can't show film looks. */
    private val filmLoader: (suspend (String) -> FilmData)? = null,
) : AutoCloseable {
    private val _preview = MutableStateFlow<PreviewImage?>(null)
    val preview = _preview.asStateFlow()

    /** Unhealed preview from decode, kept for true Before/After Compare when healing strokes are active. */
    private val _unhealedPreview = MutableStateFlow<PreviewImage?>(null)
    val unhealedPreview = _unhealedPreview.asStateFlow()

    /** ~512 px copy of the whole image: the wide blur behind high-pass contrast. */
    private val _base = MutableStateFlow<PreviewImage?>(null)
    val base = _base.asStateFlow()

    /** Skin mask for the current photo; computed the first time skin/portrait retouch or skin check is used. */
    private val _skin = MutableStateFlow<SkinState>(SkinState.NotComputed)
    val skin = _skin.asStateFlow()
    private var skinJob: Job? = null

    /** Healing brush & automatic blemish removal state for the current photo. */
    private val _blemish = MutableStateFlow(BlemishState())
    val blemish = _blemish.asStateFlow()
    private var blemishJob: Job? = null
    /** (x, y, radius, score) per candidate, most obvious first; detected once per photo. */
    private var blemishSpots: FloatArray? = null
    /** Key of what is currently healed in [image] (auto blemish count + manual healSpots). */
    private var healedKey = NOTHING_HEALED

    /** Auto-resolved source anchor [sx, sy] (image fractions) per healSpot id, for canvas overlay & "Nudge auto source". */
    private val _resolvedHealSources = MutableStateFlow<Map<String, Pair<Float, Float>>>(emptyMap())
    val resolvedHealSources = _resolvedHealSources.asStateFlow()

    /** Live modular Portrait retouch map (RGBA16F: R = skin mask, GBA = log2 RGB gains). */
    private val _retouchMap = MutableStateFlow<RetouchMap?>(null)
    val retouchMap = _retouchMap.asStateFlow()

    private val _retouchWorking = MutableStateFlow(false)
    val retouchWorking = _retouchWorking.asStateFlow()

    /** The last Portrait retouch analysis or compose for this photo failed (e.g. out of memory); shown under the sliders. */
    private val _retouchFailed = MutableStateFlow(false)
    val retouchFailed = _retouchFailed.asStateFlow()

    /** The photo's faces, one by one (RawBoy Camera's editor); null until something asks for them. */
    private var faceWork: FaceWork? = null
    private var facesJob: Job? = null
    private var facesFor: Pair<PreviewImage, FaceRetouch>? = null

    private var retouchJob: Job? = null
    private var retouchBasis: Pair<PreviewImage, PortraitBasis?>? = null
    private var retouchFor: Pair<PreviewImage, PortraitWeights>? = null
    private var retouchAnalyzing = false
    private var retouchAgain = false
    /** A fast-path compose loop is running (see [scheduleRetouch]). */
    private var composing = false

    /** Highlight-boosted small copies that bloom scatters light from. */
    private val _bloomSources = MutableStateFlow<BloomSources?>(null)
    val bloomSources = _bloomSources.asStateFlow()
    /** True when a small heal patched preview/base while bloom was off, so bloom copies need rebuilding when bloom turns on. */
    private var bloomStale = false
    private var bloomRefreshJob: Job? = null

    /** ~1536 px copy the masks' lens blur works from; made the first time a layer blurs. */
    private val _bokehSource = MutableStateFlow<PreviewImage?>(null)
    val bokehSource = _bokehSource.asStateFlow()
    private var bokehJob: Job? = null

    /** What the anamorphic flare scatters light from ([FlareSource]); made the first time the flare is on. */
    private val _flareSource = MutableStateFlow<PreviewImage?>(null)
    val flareSource = _flareSource.asStateFlow()
    private var flareJob: Job? = null

    /** What the Halation effect takes its light from ([FilmHalo.source] of the preview); made the first time it is on. */
    private val _haloSource = MutableStateFlow<PreviewImage?>(null)
    val haloSource = _haloSource.asStateFlow()
    private var haloJob: Job? = null

    /** Centre of the zoomed view in full-resolution pixels; null = fit to view. */
    private val _zoomCenter = MutableStateFlow<Pair<Float, Float>?>(null)
    val zoomCenter = _zoomCenter.asStateFlow()

    /** View pixels per full-resolution pixel while zoomed: 1 = 100% (double tap), others from a pinch. */
    private val _zoomScale = MutableStateFlow(1f)
    val zoomScale = _zoomScale.asStateFlow()

    /** Full-resolution region around the zoom centre, uploaded for the 100% view. */
    private val _detail = MutableStateFlow<DetailTile?>(null)
    val detail = _detail.asStateFlow()

    private val _lensInfo = MutableStateFlow(LensInfo.none())
    val lensInfo = _lensInfo.asStateFlow()

    /** The loaded LUT for the selected id (null while loading or when none is selected). */
    private val _lutData = MutableStateFlow<LutData?>(null)
    val lutData = _lutData.asStateFlow()
    private var selectedLut: String? = null

    /** The loaded film stock for the selected id (null while loading or when none is selected). */
    private val _filmData = MutableStateFlow<FilmData?>(null)
    val filmData = _filmData.asStateFlow()
    private var selectedFilm: String? = null

    /** Recently used LUTs, so switching back and forth is instant. */
    private val lutCache = object : LinkedHashMap<String, LutData>(lutCacheSize, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, LutData>) = size > lutCacheSize
    }

    private var image: RawImage? = null
    private var params = DevelopParams()
    private var render = RenderContext.DEFAULT
    private var viewWidth = 0
    private var viewHeight = 0

    /** The frame the 100% view keeps around the photo, pixels (ZoomMath's [frame]). */
    private var viewFrame = 0
    /** Painted masks by layer id (see [brushRaster]); UI thread only. */
    private val brushes = HashMap<String, BrushRaster>()
    private var guide: BrushGuide? = null
    private var guideSource: PreviewImage? = null
    private var tileJob: Job? = null

    val hasImage get() = image != null

    /** ISO of the open photo, 0 if unknown or nothing is open. */
    val iso: Float get() = image?.iso ?: 0f

    /** Cached noise level for the currently open [image]; cleared when another photo opens or closes. */
    @Volatile
    private var measuredNoise: NoiseLevel? = null

    /** Cached noise level if already measured for this photo, else null. */
    val cachedNoise: NoiseLevel? get() = measuredNoise

    /** The open photo's measured noise (see [RawImage.measureNoise]); cached per photo (~30 ms on first call). */
    fun measureNoise(): NoiseLevel {
        measuredNoise?.let { return it }
        val img = image ?: return NoiseLevel.NONE
        return img.measureNoise().also { if (image === img) measuredNoise = it }
    }

    /** Whether the open photo carries the camera's own exposure (see [AutoTone.cameraMetered]). */
    val cameraMetered: Boolean get() = image?.let { AutoTone.cameraMetered(it.make, it.baselineExposure) } ?: false

    /** The skin mask, computed now if it hasn't been (for face metering); null if there is none or it failed. */
    suspend fun skinMask(): SkinMask? {
        ensureSkinMask(force = true)
        skinJob?.join()
        return (_skin.value as? SkinState.Ready)?.mask
    }

    /** Starts computing the skin mask now (for the Skin mask check overlay before any Portrait slider moves). */
    fun requestSkinMask() {
        ensureSkinMask(force = true)
    }

    /**
     * Decodes [uri] and swaps it in. [initialParams] maps the file's as-shot defaults
     * to the params to start with (e.g. carrying edits over from the previous photo).
     * Throws on failure; the previous photo stays open then. [render]: how the file is decoded and grained besides its
     * params, where another app developed it first (RawBoy Camera's own shots).
     */
    suspend fun open(uri: Uri, render: RenderContext = RenderContext.DEFAULT, initialParams: (defaults: DevelopParams) -> DevelopParams): Opened {
        val loaded = withContext(Dispatchers.Default) { load(context, uri, render) }
        this.render = render
        exitZoom()
        image?.close()
        image = loaded.image
        measuredNoise = null
        _lensInfo.value = loaded.image.lens

        val defaults = asShotDefaults(loaded.image)
        _preview.value = loaded.preview
        _unhealedPreview.value = loaded.preview
        _base.value = loaded.base
        _bloomSources.value = loaded.bloom
        bloomStale = false
        bloomRefreshJob?.cancel()
        bloomRefreshJob = null
        bokehJob?.cancel()
        _bokehSource.value = null
        flareJob?.cancel()
        _flareSource.value = null
        haloJob?.cancel()
        _haloSource.value = null
        skinJob?.cancel()
        _skin.value = SkinState.NotComputed
        blemishJob?.cancel()
        blemishSpots = null
        healedKey = NOTHING_HEALED
        _blemish.value = BlemishState()
        _resolvedHealSources.value = emptyMap()
        retouchJob?.cancel()
        retouchJob = null
        retouchBasis = null
        retouchFor = null
        retouchAnalyzing = false
        retouchAgain = false
        _retouchMap.value = null
        facesJob?.cancel()
        faceWork = null
        facesFor = null
        _retouchWorking.value = false
        _retouchFailed.value = false
        brushes.clear()
        guide = null
        guideSource = null
        params = initialParams(defaults)
        ensureSkinMask()
        if (params.faces.isActive) scheduleFaces()
        if (params.blemishRemoval > 0f || params.bumpRemoval > 0f || params.healSpots.isNotEmpty()) scheduleBlemishes()
        ensureBokehSource()
        ensureFlareSource()
        ensureHaloSource()
        // Camera and exposure (ISO, shutter, aperture, focal length); the decoder's summary if none of it is known.
        return Opened(loaded.image.shotInfo.line().ifEmpty { loaded.image.description }, defaults, params)
    }

    /** What the open photo's file says of the shot; null while none is open. */
    val shotInfo: ShotInfo? get() = image?.shotInfo

    /** The grain's size and strength factors from here on (RawBoy Camera: they go with the look). Call [shaderParams] again. */
    fun setGrain(size: Float, strength: Float) {
        render = render.copy(grainSize = size, grainStrength = strength)
    }

    /** Applies new slider values: starts skin detection / healing / live portrait retouch and keeps the zoom tile valid. */
    fun setParams(newParams: DevelopParams) {
        val before = params
        params = newParams
        val needSkin = newParams.skinRetouch > 0f || newParams.blemishRemoval > 0f || newParams.bumpRemoval > 0f || effectiveRetouchWeights(newParams) != null
        if (needSkin) ensureSkinMask()
        if (newParams.blemishRemoval != before.blemishRemoval || newParams.bumpRemoval != before.bumpRemoval || newParams.healSpots != before.healSpots) {
            scheduleBlemishes()
        }
        if (bloomStale && (newParams.bloom > 0f || newParams.film != null)) refreshBloom()
        if (newParams.faces.isActive) {
            scheduleFaces()
        } else if (effectiveRetouchWeights(newParams) != null) {
            scheduleRetouch(waitMs = 0L)
        } else {
            retouchJob?.cancel()
            retouchJob = null
            _retouchWorking.value = false
        }
        ensureBokehSource()
        ensureFlareSource()
        ensureHaloSource()
        // A 90 degree turn or a new crop changes the output shape, and a flip moves the content, so the zoom position
        // no longer applies.
        val flipChanged = newParams.flipHorizontal != before.flipHorizontal || newParams.flipVertical != before.flipVertical
        if (newParams.rotation != before.rotation || newParams.crop != before.crop || flipChanged) exitZoom() else recheckZoomTile()
    }

    /** Uniforms for [p] with this photo's current textures; [maskView]: the layer whose mask is shown in red. */
    fun shaderParams(
        p: DevelopParams,
        defaults: DevelopParams,
        lut: LutData? = _lutData.value,
        maskView: String? = null,
        maskBlue: Boolean = false,
        film: FilmData? = _filmData.value,
        checkView: Int = 0,
    ): ShaderParams =
        ShaderParams.from(
            p, defaults, lut, lensFor(p), _base.value, _bloomSources.value, (_skin.value as? SkinState.Ready)?.mask,
            grainSizeScale = render.grainSize, grainStrength = render.grainStrength,
            maskView = maskView, maskBlue = maskBlue, brushFor = ::brushRaster, film = film, bokehSource = _bokehSource.value,
            flareSource = _flareSource.value, haloSource = _haloSource.value,
            retouchMap = _retouchMap.value, checkView = checkView,
            depthMap = depthMap, depthBlurPx = depthBlurPx(p), depthFocus = (p.depthFocus / 100f).coerceIn(0f, 1f),
            depthFalloff = (p.depthFalloff / 100f).coerceIn(0f, 1f), depthEdge = (p.depthEdge / 100f).coerceIn(0f, 1f),
        )

    /** The photo's portrait depth map (RawBoy Camera DNG), or null: the Portrait blur controls need one. */
    val depthMap: DepthMap? get() = image?.depth

    /** Portrait blur's largest disc radius in full-resolution pixels (`uDepthBlur.x`), like a mask layer's lens blur. */
    fun depthBlurPx(p: DevelopParams): Float {
        val img = image ?: return 0f
        return p.depthBlur / 100f * Masks.MAX_LENS_BLUR * max(img.width, img.height)
    }

    /** Starts making the lens blur's source copy once a mask layer of [p] or Portrait blur blurs (see BokehTexture). */
    private fun ensureBokehSource(p: DevelopParams = params) {
        val img = image ?: return
        if (_bokehSource.value != null || bokehJob?.isActive == true) return
        val depthBlurs = p.depthBlur > 0f && depthMap != null
        if (!depthBlurs && p.masks.none { it.enabled && it.opacity > 0f && it.adjust.lensBlur > 0f }) return
        bokehJob = scope.launch {
            try {
                val source = withContext(Dispatchers.Default) {
                    img.createPreview(BokehTexture.SOURCE_MAX_DIMENSION)
                }
                if (image === img) _bokehSource.value = source
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onMessage("Lens blur failed: ${e.message}")
            }
        }
    }

    /** Starts making the anamorphic flare's source once the flare is on (see [FlareSource]). */
    private fun ensureFlareSource(p: DevelopParams = params) {
        val img = image ?: return
        if (_flareSource.value != null || flareJob?.isActive == true || p.anamorphic <= 0f) return
        flareJob = scope.launch {
            try {
                val source = withContext(Dispatchers.Default) {
                    FlareSource.make(img.createPreview(FlareSource.SOURCE_MAX_DIMENSION, boostHighlights = true))
                }
                if (image === img) _flareSource.value = source
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onMessage("Anamorphic flare failed: ${e.message}")
            }
        }
    }

    /** Starts making what the Halation effect sends back once it is on (see [FilmHalo]). */
    private fun ensureHaloSource(p: DevelopParams = params) {
        val img = image ?: return
        val from = _preview.value ?: return
        if (_haloSource.value != null || haloJob?.isActive == true || (p.filmHalo <= 0f && !p.extremeHalation)) return
        haloJob = scope.launch {
            try {
                val source = withContext(Dispatchers.Default) { FilmHalo.source(from, p.clipLevel, p.displaySource) }
                if (image === img) _haloSource.value = source
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                onMessage("Halation failed: ${e.message}")
            }
        }
    }

    /**
     * The painted mask of [layer] brought up to its strokes (incrementally while a stroke grows), or null without
     * strokes. Rasters are the preview's size and live as long as the photo. Call on the UI thread.
     */
    fun brushRaster(layer: MaskLayer): BrushRaster? {
        val preview = _preview.value
        if (layer.strokes.isEmpty() || preview == null) {
            brushes.remove(layer.id)
            return null
        }
        var r = brushes[layer.id]
        if (r == null || r.width != preview.width || r.height != preview.height) {
            r = BrushRaster(preview.width, preview.height) { brushGuide(preview) }
            brushes[layer.id] = r
        }
        r.sync(layer.strokes)
        return r
    }

    /** Forgets a deleted layer's painted mask. */
    fun dropBrush(layerId: String) {
        brushes.remove(layerId)
    }

    /** Auto mask guide, made from the preview the first time an Auto mask stroke needs it (blemish healing replaces the preview). */
    private fun brushGuide(preview: PreviewImage): BrushGuide {
        val g = guide
        if (g != null && guideSource === preview) return g
        return BrushGuide.of(preview).also {
            guide = it
            guideSource = preview
        }
    }

    fun setViewSize(width: Int, height: Int, frame: Int = 0) {
        viewWidth = width
        viewHeight = height
        viewFrame = frame
        _zoomCenter.value?.let { setZoomCenter(it.first, it.second) }
    }

    /** Fit-view position -> full-resolution output pixel, or null outside the photo. */
    fun fitToImage(viewX: Float, viewY: Float, frameWidth: Int): Pair<Float, Float>? {
        if (image == null || viewWidth <= 0 || viewHeight <= 0) return null
        val lens = lensFor(params)
        return ZoomMath.fitToImage(viewX, viewY, viewWidth, viewHeight, lens.outputWidth, lens.outputHeight, frameWidth)
    }

    /**
     * White balance picker at a point of the preview (fit or 100% view; [frameWidth] as for [fitToImage]): the decoded
     * pixels shown there, found through crop, rotation and lens correction, averaged before any develop step.
     * Null when the point is outside the photo or nothing is open.
     */
    suspend fun pickWhite(viewX: Float, viewY: Float, frameWidth: Int, defaults: DevelopParams): WhitePicker.Pick? {
        val img = image ?: return null
        if (viewWidth <= 0 || viewHeight <= 0) return null
        val lens = lensFor(params)
        val w = lens.outputWidth
        val h = lens.outputHeight
        val zoom = _zoomCenter.value
        val r = if (zoom != null) {
            ZoomMath.zoomedRect(zoom.first, zoom.second, viewWidth, viewHeight, w, h, _zoomScale.value, viewFrame)
        } else {
            ZoomMath.fitRect(viewWidth, viewHeight, w, h, frameWidth)
        }
        val outX = (viewX - r[0]) / r[2] * w
        val outY = (viewY - r[1]) / r[3] * h
        if (outX !in 0f..w.toFloat() || outY !in 0f..h.toFloat()) return null
        val src = lens.source(outX.toDouble(), outY.toDouble())
        if (lens.clipFrame && (src[0] < 0.0 || src[1] < 0.0 || src[0] > img.width || src[1] > img.height)) return null
        val box = WhitePicker.box(src[0].toFloat(), src[1].toFloat(), img.width, img.height)
        val bw = box[1] - box[0]
        val bh = box[3] - box[2]
        return withContext(Dispatchers.Default) {
            val buf = ByteBuffer.allocateDirect(bw * bh * RawImage.BYTES_PER_PIXEL).order(ByteOrder.nativeOrder())
            img.copyTile(box[0], box[2], bw, bh, buf)
            val halves = buf.asShortBuffer()
            val rgb = FloatArray(bw * bh * 3) { Half.toFloat(halves.get(it)) }
            WhitePicker.pick(rgb, defaults.temperature, defaults.tint)
        }
    }

    /**
     * Auto white balance for an area of the photo ([rect], fractions 0..1 of the visible output picture).
     * Solves for temperature and tint so the non-clipped pixels in the area render neutral grey.
     */
    suspend fun autoWhite(rect: CropRect, defaults: DevelopParams): WhitePicker.Pick? {
        val img = image ?: return null
        val b = _base.value ?: return null
        if (viewWidth <= 0 || viewHeight <= 0) return null
        val lens = lensFor(params)
        val w = lens.outputWidth
        val h = lens.outputHeight
        val minX = rect.left.coerceIn(0f, 1f) * w
        val maxX = rect.right.coerceIn(0f, 1f) * w
        val minY = rect.top.coerceIn(0f, 1f) * h
        val maxY = rect.bottom.coerceIn(0f, 1f) * h
        if (maxX <= minX || maxY <= minY) return null

        return withContext(Dispatchers.Default) {
            val buf = b.pixels.duplicate().order(ByteOrder.nativeOrder()).asShortBuffer()
            val stepsX = maxOf(1, minOf(64, (maxX - minX).toInt()))
            val stepsY = maxOf(1, minOf(64, (maxY - minY).toInt()))
            val dx = (maxX - minX) / stepsX
            val dy = (maxY - minY) / stepsY
            var sumR = 0.0
            var sumG = 0.0
            var sumB = 0.0
            var n = 0
            for (iy in 0..stepsY) {
                val outY = (minY + iy * dy).toDouble()
                for (ix in 0..stepsX) {
                    val outX = (minX + ix * dx).toDouble()
                    val src = lens.source(outX, outY)
                    if (lens.clipFrame && (src[0] < 0.0 || src[1] < 0.0 || src[0] > img.width || src[1] > img.height)) continue
                    val bx = (src[0] / img.width * b.width).toInt().coerceIn(0, b.width - 1)
                    val by = (src[1] / img.height * b.height).toInt().coerceIn(0, b.height - 1)
                    val idx = (by * b.width + bx) * 3
                    val r = Half.toFloat(buf.get(idx))
                    val g = Half.toFloat(buf.get(idx + 1))
                    val bVal = Half.toFloat(buf.get(idx + 2))
                    if (r < 0f || g < 0f || bVal < 0f || r >= WhitePicker.CLIP || g >= WhitePicker.CLIP || bVal >= WhitePicker.CLIP) continue
                    sumR += r
                    sumG += g
                    sumB += bVal
                    n++
                }
            }
            WhitePicker.pickFromSum(sumR, sumG, sumB, n, defaults.temperature, defaults.tint)
        }
    }

    /** Double tap: zoom to 100% at the tapped point of the fit view, or back out. */
    fun toggleZoom(viewX: Float, viewY: Float, frameWidth: Int) {
        if (image == null) return
        if (_zoomCenter.value != null) {
            exitZoom()
            return
        }
        val p = fitToImage(viewX, viewY, frameWidth) ?: return
        setZoomCenter(p.first, p.second, 1f)
    }

    /**
     * Pinch: scales the view by [factor] keeping the photo point under ([viewX], [viewY]) in place, from the fit view
     * up to ZoomMath.MAX_SCALE and down to [ZoomMath.MIN_OUT] times the fit scale. Passing 100% or the fit view stops there once. Port of
     * the web's wheel zoom (PhotoSession.ts zoomBy).
     */
    fun zoomBy(viewX: Float, viewY: Float, factor: Float, frameWidth: Int) {
        val vw = viewWidth
        val vh = viewHeight
        if (image == null || vw <= 0 || vh <= 0) return
        val lens = lensFor(params)
        val w = lens.outputWidth
        val h = lens.outputHeight
        val fit = ZoomMath.fitScale(vw, vh, w, h, frameWidth)
        val c = _zoomCenter.value
        val from = if (c != null) _zoomScale.value else fit
        val r = if (c != null) ZoomMath.zoomedRect(c.first, c.second, vw, vh, w, h, from, viewFrame) else ZoomMath.fitRect(vw, vh, w, h, frameWidth)
        val x = (viewX - r[0]) / r[2] * w
        val y = (viewY - r[1]) / r[3] * h
        var to = (from * factor).coerceIn(fit * ZoomMath.MIN_OUT, ZoomMath.MAX_SCALE)
        if ((from < 1f && to > 1f) || (from > 1f && to < 1f)) to = 1f
        // Passing the fit view stops there once (like 100%); below it the photo is smaller than the view, so masks,
        // leaks and effects can be placed and reached beyond its edges.
        if ((from > fit * 1.001f && to < fit) || (from < fit * 0.999f && to > fit)) to = fit
        if (abs(to / fit - 1f) < 0.001f) {
            exitZoom()
            return
        }
        if (c != null && to == from) return
        setZoomCenter(x - (viewX - vw / 2f) / to, y - (viewY - vh / 2f) / to, to)
    }

    /** Drag in the zoomed view, in screen pixels. */
    fun pan(dx: Float, dy: Float) {
        val c = _zoomCenter.value ?: return
        val s = _zoomScale.value
        setZoomCenter(c.first - dx / s, c.second - dy / s)
    }

    /** Shows the place ([cx], [cy]) of the finished photo, in its full-resolution pixels, at [scale]. */
    fun zoomTo(cx: Float, cy: Float, scale: Float) = setZoomCenter(cx, cy, scale)

    fun exitZoom() {
        tileJob?.cancel()
        tileJob = null
        _zoomCenter.value = null
        _zoomScale.value = 1f
        _detail.value = null
    }

    private fun setZoomCenter(cx: Float, cy: Float, scale: Float = _zoomScale.value) {
        val img = image ?: return
        val lens = lensFor(params)
        val c = ZoomMath.clampCenter(cx, cy, viewWidth, viewHeight, lens.outputWidth, lens.outputHeight, scale, viewFrame)
        _zoomScale.value = scale
        _zoomCenter.value = c
        ensureDetail(img, c)
    }

    /** Loads a new tile only when the visible region leaves the current one (none while the preview is enough). */
    private fun ensureDetail(img: RawImage, c: Pair<Float, Float>) {
        if (tileJob?.isActive == true) return
        val scale = _zoomScale.value
        val preview = _preview.value
        if (preview != null && ZoomMath.previewSuffices(scale, preview.width, preview.fullWidth)) return
        val lens = lensFor(params)
        val view = ZoomMath.viewRect(c.first, c.second, viewWidth, viewHeight, lens.outputWidth, lens.outputHeight, scale, viewFrame)
        // Source pixels the view needs, through rotation and lens geometry, plus the denoise halo.
        val needed = lens.sourceBounds(view, spatialMargin(params))
        val current = _detail.value
        if (current != null && current.rect.contains(needed)) return

        val rect = ZoomMath.tileAround(needed, img.width, img.height)
        tileJob = scope.launch {
            val tile = try {
                withContext(Dispatchers.Default) { img.createTile(rect) }
            } catch (e: Exception) {
                return@launch // image closed or replaced meanwhile
            } catch (e: OutOfMemoryError) {
                return@launch
            }
            tileJob = null
            if (image !== img || _zoomCenter.value == null) return@launch
            _detail.value = tile
            // The user may have panned past this tile while it loaded.
            _zoomCenter.value?.let { ensureDetail(img, it) }
        }
    }

    /** Lens geometry changes can move the view's source outside the loaded tile. */
    private fun recheckZoomTile() {
        val img = image ?: return
        _zoomCenter.value?.let { ensureDetail(img, it) }
    }

    /** Runs skin segmentation once per photo, when Skin/Portrait retouch or Skin mask check is first used (or [force]d). */
    private fun ensureSkinMask(force: Boolean = false) {
        val p = params
        val need = p.skinRetouch > 0f || p.blemishRemoval > 0f || p.bumpRemoval > 0f || effectiveRetouchWeights(p) != null
        if ((!force && !need) || _skin.value != SkinState.NotComputed) return
        val img = image ?: return
        val base = _base.value ?: return
        _skin.value = SkinState.Computing
        skinJob = scope.launch {
            _skin.value = try {
                val mask = withContext(Dispatchers.Default) {
                    SkinSegmenter.segment(context, base, img.width, img.height)
                }
                if (image === img) SkinState.Ready(mask) else return@launch
            } catch (e: Throwable) {
                // Errors too (e.g. a native library failing to initialise): fail softly, never crash.
                if (e is kotlinx.coroutines.CancellationException) throw e
                onMessage("Skin detection failed: ${e.message ?: e.javaClass.simpleName}")
                SkinState.Failed
            }
            recheckZoomTile() // the skin smoothing radius widens the tiles the view needs
            scheduleBlemishes()
            scheduleRetouch(waitMs = 0L)
        }
    }

    /**
     * Heals what the open params ask for (healing brush strokes, Auto spots, Auto bumps) and waits for it. Also runs when the
     * image is still healed but the params no longer ask for it (Clear all, Auto healing back to 0), so an export
     * started right after never sees the old healing.
     */
    suspend fun healNow() {
        val wanted = params.blemishRemoval > 0f || params.bumpRemoval > 0f || params.healSpots.isNotEmpty() || healedKey != NOTHING_HEALED
        if (!wanted) {
            blemishJob?.join()
            return
        }
        if (params.blemishRemoval > 0f || params.bumpRemoval > 0f) {
            ensureSkinMask(force = true)
            skinJob?.join()
        }
        scheduleBlemishes(waitMs = 0L)
        blemishJob?.join()
    }

    /**
     * Heals the user's retouch strokes (and any automatic spots/bumps) incrementally ~100 ms after edits settle,
     * patching only the dirty rectangle of the previews and 100% zoom tile instead of rebuilding the whole image.
     */
    private fun scheduleBlemishes(waitMs: Long = 100L) {
        // Runs wait for the one before: each patches the previews it finds after healing, so starting before the
        // previous run stored its patched previews would put that run's area back to unhealed pixels.
        val previous = blemishJob
        blemishJob?.cancel()
        blemishJob = scope.launch {
            previous?.join()
            if (waitMs > 0L) delay(waitMs)
            // Past the wait a run is never cancelled: syncHeal changes the full-resolution image incrementally, so the
            // previews it patches must be stored too, or the next run (which only patches its own dirty area) would
            // leave this run's area unhealed on screen. A cancelled withContext(Dispatchers.Default) discards its result.
            val img = image
            try {
                withContext(NonCancellable) { healPending() }
            } catch (e: Throwable) {
                // Another photo was opened and this one closed mid-heal: nothing to report.
                if (image !== img && e is IllegalStateException) return@launch
                if (e is kotlinx.coroutines.CancellationException) throw e
                _blemish.update { it.copy(working = false) }
                CrashLog.nonFatal(context, "Healing failed", e)
                onMessage(if (e is OutOfMemoryError) "Healing ran out of memory" else "Healing failed: ${e.message ?: e.javaClass.simpleName}")
            }
        }
    }

    /** One heal run of [scheduleBlemishes]: heals the full-resolution image and stores the patched previews. */
    private suspend fun healPending() {
        val img = image ?: return
        val spotLevel = params.blemishRemoval
        val bumpLevel = params.bumpRemoval
        val brush = params.healSpots
        val skinMask = (_skin.value as? SkinState.Ready)?.mask
        val wanted: FloatArray = if (spotLevel > 0f || bumpLevel > 0f) {
            if (skinMask != null && skinMask.hasSkin) {
                val spots = blemishSpots ?: run {
                    _blemish.update { it.copy(working = true) }
                    withContext(Dispatchers.Default) { img.detectBlemishes(skinMask) }.also { blemishSpots = it }
                }
                blemishesToHeal(spots, spotLevel, bumpLevel)
            } else if (brush.isEmpty()) {
                return // runs again when the mask is ready
            } else {
                FloatArray(0)
            }
        } else {
            FloatArray(0)
        }
        val count = wanted.size / 4
        var bumps = 0
        for (i in 0 until count) if (wanted[i * 4 + 2] < 0f) bumps++
        val key = "${count - bumps}|$bumps|${HealSpots.key(brush)}"
        if (key == healedKey) {
            _blemish.update { it.copy(working = false) }
            return
        }
        val packed = HealSpots.packStrokes(brush, img.width, img.height)
        val curPreview = _preview.value
        val curBase = _base.value
        val curBloom = _bloomSources.value
        val curDetail = _detail.value
        val hasBloom = params.bloom > 0f || params.film != null || curBloom == null
        _blemish.update { it.copy(working = true) }
        // Not cancellable: the full-resolution image and its previews must stay in step.
        val rebuilt = healAndPatch(img, wanted, packed, brush.size, skinMask, curPreview, curBase, curBloom, curDetail, hasBloom)
        if (image !== img) return
        healedKey = key
        val resolvedMap = LinkedHashMap<String, Pair<Float, Float>>(brush.size)
        for (i in 0 until min(brush.size, rebuilt.resolved.size)) {
            resolvedMap[brush[i].id] = rebuilt.resolved[i]
        }
        _resolvedHealSources.value = resolvedMap
        if (rebuilt.dirty) {
            bloomStale = !rebuilt.rebuiltBloom
            _preview.value = rebuilt.preview
            _base.value = rebuilt.base
            _bloomSources.value = rebuilt.bloom
            bokehJob?.cancel() // made again from the healed image
            _bokehSource.value = null
            flareJob?.cancel()
            _flareSource.value = null
            haloJob?.cancel()
            _haloSource.value = null
            ensureBokehSource()
            ensureFlareSource()
            ensureHaloSource()
            _detail.value = rebuilt.detail
            if (params.faces.isActive) scheduleFaces() else scheduleRetouch(waitMs = 0L) // the healed preview changes what's left to retouch
            recheckZoomTile()
        }
        _blemish.value = BlemishState(working = false, healed = count, detected = (blemishSpots?.size ?: 0) / 4)
    }

    /** [healPending]'s work off the main thread: heals [img] and patches (or rebuilds) the previews from it. */
    private suspend fun healAndPatch(
        img: RawImage,
        wanted: FloatArray,
        packed: FloatArray,
        strokeCount: Int,
        skinMask: SkinMask?,
        curPreview: PreviewImage?,
        curBase: PreviewImage?,
        curBloom: BloomSources?,
        curDetail: DetailTile?,
        hasBloom: Boolean,
    ): HealRebuilt = withContext(NonCancellable + Dispatchers.Default) {
        CrashLog.note("Heal: ${wanted.size / 4} blemishes, $strokeCount strokes on ${img.width}x${img.height}")
        val res = img.syncHeal(wanted, packed, strokeCount, skinMask)
        val dirty = res.dirty
        if (dirty == null) {
            return@withContext HealRebuilt(
                dirty = false, preview = curPreview, base = curBase, bloom = curBloom,
                rebuiltBloom = false, detail = curDetail, resolved = res.resolvedSources,
            )
        }
        val small = dirty.width.toLong() * dirty.height < (img.width.toLong() * img.height * 45L) / 100L
        val nextPreview = (if (small) curPreview?.let { img.patchPreview(it, dirty) } else null)
            ?: img.createPreview(PREVIEW_MAX_DIMENSION)
        val nextBase = (if (small) curBase?.let { img.patchPreview(it, dirty) } else null)
            ?: img.createPreview(BASE_MAX_DIMENSION)
        val rebuildBloom = !small || hasBloom
        val nextBloom = if (rebuildBloom) bloomSourcesOf(img) else curBloom
        var nextDetail = curDetail
        if (curDetail != null && rectsOverlap(curDetail.rect, dirty)) {
            nextDetail = img.createTile(curDetail.rect)
        }
        HealRebuilt(
            dirty = true, preview = nextPreview, base = nextBase, bloom = nextBloom,
            rebuiltBloom = rebuildBloom, detail = nextDetail, resolved = res.resolvedSources,
        )
    }

    /** Rebuilds bloom copies from the healed image (see [bloomStale]), after any heal run in flight. */
    private fun refreshBloom() {
        bloomStale = false
        val previous = blemishJob
        val img = image ?: return
        bloomRefreshJob?.cancel()
        bloomRefreshJob = scope.launch {
            previous?.join()
            val bloom = withContext(Dispatchers.Default) { bloomSourcesOf(img) }
            if (image === img) _bloomSources.value = bloom
        }
    }

    /**
     * Composes the Portrait retouch map for the current modular weights.
     * Once Stage 1 [PortraitBasis] is cached for the current preview, every slider move composes synchronously (< 5 ms)
     * with zero debounce; only the initial per-photo analysis runs off the UI thread.
     */
    private fun scheduleRetouch(waitMs: Long = 0L) {
        val img = image ?: return
        val preview = _preview.value ?: return
        val weights = effectiveRetouchWeights(params) ?: return
        val mask = (_skin.value as? SkinState.Ready)?.mask ?: return
        retouchFor?.let { (p, w) -> if (p === preview && w == weights) return }

        // Fast path: cached basis for this preview. Composing a whole preview-sized map takes tens of ms on a phone,
        // so it runs off the main thread, one at a time: after each, the newest slider values are composed if they
        // changed meanwhile (steps in between are skipped, never queued).
        retouchBasis?.let { (p, basis) ->
            if (p === preview) {
                if (basis == null) {
                    retouchJob?.cancel()
                    retouchJob = null
                    _retouchMap.value = null
                    retouchFor = preview to weights
                    _retouchWorking.value = false
                    return
                }
                if (composing && retouchJob?.isActive == true) return // the running loop picks the new values up
                retouchJob?.cancel()
                composing = true
                retouchJob = scope.launch {
                    try {
                        while (true) {
                            if (image !== img || _preview.value !== preview) return@launch
                            val w = effectiveRetouchWeights(params) ?: return@launch
                            if (retouchFor?.let { (fp, fw) -> fp === preview && fw == w } == true) return@launch
                            val forParams = params
                            val map = withContext(Dispatchers.Default) { composeFor(basis, w, forParams) }
                            if (image !== img || _preview.value !== preview) return@launch
                            _retouchMap.value = map
                            _retouchFailed.value = false
                            retouchFor = preview to w
                        }
                    } catch (e: Throwable) {
                        if (e is kotlinx.coroutines.CancellationException) throw e
                        retouchFailed(e)
                    } finally {
                        composing = false
                        _retouchWorking.value = false
                    }
                }
                return
            }
        }

        // Slow path (once per photo or after healing updates preview): one analysis at a time.
        if (retouchAnalyzing) {
            retouchAgain = true
            return
        }
        retouchJob?.cancel()
        retouchJob = scope.launch {
            if (waitMs > 0L) delay(waitMs)
            if (image !== img || _preview.value !== preview) return@launch
            _retouchWorking.value = true
            retouchAnalyzing = true
            retouchAgain = false
            CrashLog.note("Portrait retouch: analysing ${preview.width}x${preview.height}")
            val basis = try {
                withContext(Dispatchers.Default) { PortraitRetouch.analyze(preview, mask) }
            } catch (e: Throwable) {
                // Out of memory or a bug in the analysis: report it and leave the photo unretouched, never crash.
                if (e is kotlinx.coroutines.CancellationException) throw e
                retouchBasis = preview to null
                retouchFor = preview to weights
                _retouchMap.value = null
                retouchFailed(e)
                return@launch
            } finally {
                retouchAnalyzing = false
            }
            CrashLog.note("Portrait retouch: analysed, work ${basis?.w ?: 0}x${basis?.h ?: 0} of map ${basis?.mapW ?: 0}x${basis?.mapH ?: 0}")
            if (retouchAgain) {
                retouchAgain = false
                scheduleRetouch(waitMs = 0L)
            }
            if (image !== img || _preview.value !== preview) return@launch
            retouchBasis = preview to basis
            val latest = effectiveRetouchWeights(params)
            if (latest == null) {
                _retouchWorking.value = false
                return@launch
            }
            _retouchMap.value = try {
                basis?.let { withContext(Dispatchers.Default) { composeFor(it, latest, params) } }
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                retouchFailed(e)
                return@launch
            }
            retouchFor = preview to latest
            _retouchFailed.value = false
            _retouchWorking.value = false
        }
    }

    /** The open photo's faces, to be found, masked and marked; null without a photo. [roster]: those saved with its edits. */
    fun faces(roster: FaceRoster = params.faces.roster): FaceWork? =
        faceWork ?: _preview.value?.let { p -> FaceWork(context, p, roster).also { faceWork = it } }

    /** Makes the map of [DevelopParams.faces]: one at a time, always of the newest values. */
    private fun scheduleFaces() {
        if (facesJob?.isActive == true) return // it picks the new values up
        val img = image ?: return
        facesJob = scope.launch {
            try {
                while (true) {
                    val wanted = params.faces
                    val preview = _preview.value ?: return@launch
                    if (!wanted.isActive || facesFor?.let { it.first === preview && it.second == wanted } == true) return@launch
                    _retouchWorking.value = true
                    val map = faces()?.map(preview, wanted, (_skin.value as? SkinState.Ready)?.mask)
                    if (image !== img) return@launch
                    _retouchMap.value = map
                    _retouchFailed.value = false
                    facesFor = preview to wanted
                }
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                facesFor = _preview.value?.let { it to params.faces }
                _retouchMap.value = null
                retouchFailed(e)
            } finally {
                _retouchWorking.value = false
            }
        }
    }

    /** Waits until the retouch of the newest params is in [shaderParams]: healed spots and faces. */
    suspend fun retouchNow() {
        healNow()
        if (params.faces.isActive) {
            scheduleFaces()
            facesJob?.join()
        }
    }

    private fun retouchFailed(e: Throwable) {
        _retouchWorking.value = false
        _retouchFailed.value = true
        CrashLog.nonFatal(context, "Portrait retouch failed", e)
        onMessage(if (e is OutOfMemoryError) "Portrait retouch ran out of memory" else "Portrait retouch failed: ${e.message ?: e.javaClass.simpleName}")
    }

    /** The Portrait retouch map for exporting [p]: reuses current map or cached basis when valid, else builds now. */
    private suspend fun retouchMapFor(p: DevelopParams): RetouchMap? {
        if (p.faces.isActive) {
            val preview = _preview.value ?: return null
            facesFor?.let { if (it.first === preview && it.second == p.faces) return _retouchMap.value }
            return faces(p.faces.roster)?.map(preview, p.faces, (_skin.value as? SkinState.Ready)?.mask)
        }
        val weights = effectiveRetouchWeights(p) ?: return null
        val mask = skinMask()?.takeIf { it.hasSkin } ?: return null
        val preview = _preview.value ?: return null
        retouchFor?.let { (prev, w) -> if (prev === preview && w == weights) return _retouchMap.value }
        retouchBasis?.let { (prev, basis) -> if (prev === preview) return basis?.let { composeFor(it, weights, p) } }
        val strength = if (PortraitRetouch.hasModular(p)) 100f else weights.blemishes
        val map = withContext(Dispatchers.Default) { PortraitRetouch.buildMap(preview, mask, weights) }
        return map?.withStrength(strength)
    }

    /** Source pixels needed around a region for the spatial effects (see ShaderParams.spatialMargin). */
    private fun spatialMargin(params: DevelopParams): Int {
        val mask = (_skin.value as? SkinState.Ready)?.mask
        val retouch = if (params.skinRetouch > 0f && mask?.hasSkin == true) (mask.sigmaPx * 2.4f).toInt() + 4 else 0
        val wide = if (ShaderParams.wideDenoise(maxOf(params.denoise, params.effectiveColorDenoise)) > 0f) ShaderParams.WIDE_DENOISE_MARGIN else 0
        val prePass = if (maxOf(params.denoise, params.effectiveColorDenoise) > 0f) WaveletDenoise.MARGIN else 0
        return maxOf(ZoomMath.HALO, retouch, wide) + prePass
    }

    private var lensCache: Triple<List<Any?>, CropRect, LensTransform>? = null

    /** Lens geometry for [params] on the current image; cached while the lens sliders are unchanged. */
    fun lensFor(params: DevelopParams): LensTransform {
        val info = _lensInfo.value
        val key = listOf(
            info, params.lensProfile, params.lensDistortion, params.lensAnamorphic, params.lensCrop,
            params.lensFisheye, params.lensFisheyeFov, params.lensFisheyeAuto, info.fisheyeCircle, params.lensFisheyeCircle, params.lensFisheyeX, params.lensFisheyeY,
            params.caRed, params.caBlue, params.vignetteAmount, params.vignetteMidpoint,
            params.rotation, params.flipHorizontal, params.flipVertical, params.straighten, params.perspectiveVertical, params.perspectiveHorizontal, params.scale,
        )
        val crop = params.crop
        lensCache?.let { (k, c, t) ->
            if (k == key && c == crop) return t
            // Only the crop changed: the auto scale is computed on the full frame, so reuse it.
            if (k == key) return LensTransform(info, params, knownZoom = t.zoom).also { lensCache = Triple(key, crop, it) }
        }
        return LensTransform(info, params).also { lensCache = Triple(key, crop, it) }
    }

    /**
     * Shows LUT [id] (null = none) once it is loaded. On failure [onError] runs, unless
     * another LUT was selected meanwhile.
     */
    fun selectLut(id: String?, onError: (String) -> Unit) {
        if (id == selectedLut && (id == null || _lutData.value?.id == id)) return // already shown
        selectedLut = id
        if (id == null) return
        scope.launch {
            try {
                val data = loadLut(id)
                if (selectedLut == id) _lutData.value = data
            } catch (e: Exception) {
                if (selectedLut == id) onError("Could not load LUT: ${e.message}")
            } catch (e: OutOfMemoryError) {
                if (selectedLut == id) onError("LUT is too large")
            }
        }
    }

    /** Shows film stock [id] (null = none) once it is loaded, as [selectLut]. Needs a filmLoader. */
    fun selectFilm(id: String?, onError: (String) -> Unit) {
        if (id == selectedFilm && (id == null || _filmData.value?.stock?.id == id)) return
        selectedFilm = id
        val loader = filmLoader
        if (id == null || loader == null) return
        scope.launch {
            try {
                val data = loader(id)
                if (selectedFilm == id) _filmData.value = data
            } catch (e: Exception) {
                if (selectedFilm == id) onError("Could not load film: ${e.message}")
            }
        }
    }

    suspend fun loadLut(id: String): LutData {
        lutLoader?.let { return it(id) }
        // One load at a time, so repeated requests for a LUT that is loading wait for it.
        return lutLock.withLock {
            lutCache[id] ?: withContext(Dispatchers.IO) { LutLoader.load(context, id) }.also { lutCache[id] = it }
        }
    }
    private val lutLock = Mutex()

    /** Develops the full-resolution photo with [p] and saves it; returns the saved file's name. */
    suspend fun export(
        p: DevelopParams,
        defaults: DevelopParams,
        sourceUri: Uri?,
        sourceName: String,
        settings: ExportSettings,
        naming: OutputNaming = OutputNaming(),
        onProgress: (Float) -> Unit,
    ): String = exportFile(p, defaults, sourceUri, sourceName, settings, naming, onProgress).name

    /** As [export], also returning the file's MediaStore item. */
    suspend fun exportFile(
        p: DevelopParams,
        defaults: DevelopParams,
        sourceUri: Uri?,
        sourceName: String,
        settings: ExportSettings,
        naming: OutputNaming = OutputNaming(),
        onProgress: (Float) -> Unit,
    ): Exporter.Exported {
        val exportParams = exportParams(p, defaults)
        val img = image ?: throw IllegalStateException("No photo open")
        return withContext(Dispatchers.Default) {
            Exporter(context).exportFile(
                image = img,
                source = sourceUri,
                sourceName = sourceName,
                params = exportParams,
                settings = settings,
                naming = naming,
                onProgress = onProgress,
            )
        }
    }

    /** As [exportFile], into [target] instead of the phone's gallery. */
    suspend fun exportTo(target: File, p: DevelopParams, defaults: DevelopParams, sourceUri: Uri?, settings: ExportSettings, onProgress: (Float) -> Unit) {
        val exportParams = exportParams(p, defaults)
        val img = image ?: throw IllegalStateException("No photo open")
        withContext(Dispatchers.Default) { Exporter(context).exportTo(target, img, sourceUri, exportParams, settings, onProgress = onProgress) }
    }

    /** What an export draws with, once everything it is made from is there. */
    private suspend fun exportParams(p: DevelopParams, defaults: DevelopParams): ShaderParams {
        healNow()
        if (bloomStale && (p.bloom > 0f || p.film != null)) refreshBloom()
        bloomRefreshJob?.join()
        val lut = p.lut?.takeIf { p.film == null }?.let { loadLut(it) }
        val film = p.film?.let { id -> filmLoader?.invoke(id) }
        val retouch = retouchMapFor(p)
        ensureBokehSource(p)
        ensureFlareSource(p)
        ensureHaloSource(p)
        bokehJob?.join()
        flareJob?.join()
        haloJob?.join()
        return ShaderParams.from(
            p, defaults, lut, lensFor(p), _base.value, _bloomSources.value, (_skin.value as? SkinState.Ready)?.mask,
            grainSizeScale = render.grainSize, grainStrength = render.grainStrength,
            brushFor = ::brushRaster, film = film, bokehSource = _bokehSource.value, flareSource = _flareSource.value,
            haloSource = _haloSource.value, retouchMap = retouch,
            depthMap = depthMap, depthBlurPx = depthBlurPx(p), depthFocus = (p.depthFocus / 100f).coerceIn(0f, 1f),
            depthFalloff = (p.depthFalloff / 100f).coerceIn(0f, 1f), depthEdge = (p.depthEdge / 100f).coerceIn(0f, 1f),
        )
    }

    override fun close() {
        image?.close()
        image = null
        measuredNoise = null
    }

    /** What [open] found in the file. */
    class Opened(val description: String, val defaults: DevelopParams, val params: DevelopParams)

    private class HealRebuilt(
        val dirty: Boolean,
        val preview: PreviewImage?,
        val base: PreviewImage?,
        val bloom: BloomSources?,
        val rebuiltBloom: Boolean,
        val detail: DetailTile?,
        val resolved: List<Pair<Float, Float>>,
    )

    companion object {
        // GLES 3.0 guarantees 2048px textures; plenty for an on-screen preview.
        const val PREVIEW_MAX_DIMENSION = 2048
        const val BASE_MAX_DIMENSION = 512
        const val BLOOM_TAIL_MAX_DIMENSION = 64
        /** [healedKey] when nothing is healed: no automatic blemishes, no strokes. */
        private const val NOTHING_HEALED = "0|"

        internal fun rectsOverlap(a: PixelRect, b: PixelRect): Boolean =
            a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y

        /** Effective Portrait retouch weights to compose (mirrors Swift's PhotoSession.effectiveRetouchWeights). */
        fun effectiveRetouchWeights(p: DevelopParams): PortraitWeights? {
            // Under 6 GB the analysis (and its MediaPipe models) is hidden: edits or presets that carry it stay unapplied.
            if (!app.rawboy.device.DeviceMemory.heavyFeatures) return null
            if (PortraitRetouch.hasModular(p)) return PortraitWeights.of(p)
            val s = max(p.portraitRetouch, Masks.maxLayerRetouch(p.masks))
            return if (s > 0f) PortraitWeights.fromMaster(s) else null
        }

        /** Composes [basis] at [w] with the reference strength [p] expects (100 for modular, else master strength). */
        fun composeFor(basis: PortraitBasis, w: PortraitWeights, p: DevelopParams): RetouchMap {
            val m = PortraitRetouch.compose(basis, w)
            val strength = if (PortraitRetouch.hasModular(p)) 100f else w.blemishes
            return m.withStrength(strength)
        }

        /** The file's own white balance as slider defaults; everything else untouched. */
        fun asShotDefaults(image: RawImage): DevelopParams {
            val white = image.asShotWhite
            val (kelvin, tint) = WhiteBalance.tempTintFromXY(white[0], white[1]).let { it[0] to it[1] }
            return DevelopParams(
                temperature = kelvin.toFloat(), tint = tint.toFloat(), displaySource = image.displayReferred,
                clipLevel = image.clipLevel,
                // Portrait blur's focus starts on what the camera focused on (a RawBoy Camera DNG's depth map).
                depthFocus = image.depth?.let { (it.focusDepth.coerceIn(0f, 1f) * 100f).roundToInt().toFloat() }
                    ?: DevelopParams().depthFocus,
            )
        }

        /** The highlight-boosted halo (512 px) and tail (64 px, already scattered) copies bloom scatters light from. */
        fun bloomSourcesOf(image: RawImage) = BloomSources(
            halo = image.createPreview(BASE_MAX_DIMENSION, boostHighlights = true),
            tail = BloomTail.scatter(image.createPreview(BLOOM_TAIL_MAX_DIMENSION, boostHighlights = true)),
        )

        /** Builds the 512 px base and bloom sources (512 px halo + scattered 64 px tail) in one pass over [image]. */
        fun copiesOf(image: RawImage): Pair<PreviewImage, BloomSources> {
            val (base, halo, tail) = image.createCopies(BASE_MAX_DIMENSION, BLOOM_TAIL_MAX_DIMENSION)
            return base to BloomSources(halo = halo, tail = BloomTail.scatter(tail))
        }

        /** Builds the highlight-boosted source copy for [FilmHalo] (1024 px long side, lamps boosted and large blown skies damped). */
        fun haloSourceOf(image: RawImage, clip: Float, display: Boolean): PreviewImage =
            FilmHalo.source(image.createPreview(FilmHalo.SOURCE_MAX_DIMENSION), clip, display)

        private fun load(context: Context, uri: Uri, render: RenderContext): Loaded {
            val img = RawImage.open(context, uri, render.extraBlack, render.black)
            try {
                val (base, bloom) = copiesOf(img)
                img.lens.fisheyeCircle = FisheyeCircle.detect(base)
                return Loaded(
                    image = img,
                    preview = img.createPreview(PREVIEW_MAX_DIMENSION),
                    base = base,
                    bloom = bloom,
                )
            } catch (t: Throwable) {
                img.close()
                throw t
            }
        }
    }
}

/**
 * Painted masks of [layers] rasterised on [image] (a whole-image copy) for a develop outside a session: Auto's grid
 * thumbnails (its 512 px base) and batch export (the session preview's size, see [editTexturesOf]). Each layer with
 * strokes gets its raster once; the Auto mask guide is made from [image] the first time a stroke needs it.
 */
fun brushLookup(image: PreviewImage, layers: List<MaskLayer>): (MaskLayer) -> BrushRaster? {
    var guide: BrushGuide? = null
    val rasters = HashMap<String, BrushRaster>()
    for (l in layers) {
        if (l.strokes.isEmpty()) continue
        rasters[l.id] = BrushRaster(image.width, image.height) { guide ?: BrushGuide.of(image).also { guide = it } }
            .apply { sync(l.strokes) }
    }
    return { rasters[it.id] }
}

/** What exporting RawBoy edits needs besides the analysis's small copies (see [editTexturesOf]). */
class EditTextures(val brushFor: (MaskLayer) -> BrushRaster?, val bokehSource: PreviewImage?, val flareSource: PreviewImage?)

/**
 * The painted masks and the lens blur source for exporting [p] from [image] without a session (Auto's batch export),
 * made as [PhotoSession] makes them (brush rasters at the preview's size, the bokeh source copy), so the export
 * matches what RawBoy showed. Call after any blemish healing: the session makes them from the healed image too.
 */
fun editTexturesOf(image: RawImage, p: DevelopParams): EditTextures {
    val blurs = p.masks.any { it.enabled && it.opacity > 0f && it.adjust.lensBlur > 0f }
    val bokehSource = if (blurs) image.createPreview(BokehTexture.SOURCE_MAX_DIMENSION) else null
    val flareSource = if (p.anamorphic > 0f) FlareSource.make(image.createPreview(FlareSource.SOURCE_MAX_DIMENSION, boostHighlights = true)) else null
    if (p.masks.none { it.strokes.isNotEmpty() }) return EditTextures({ null }, bokehSource, flareSource)
    return EditTextures(brushLookup(image.createPreview(PhotoSession.PREVIEW_MAX_DIMENSION), p.masks), bokehSource, flareSource)
}

/** Everything decoded for one photo, swapped in together. */
private class Loaded(
    val image: RawImage,
    val preview: PreviewImage,
    val base: PreviewImage,
    val bloom: BloomSources,
)

sealed interface SkinState {
    data object NotComputed : SkinState
    data object Computing : SkinState
    data class Ready(val mask: SkinMask) : SkinState
    data object Failed : SkinState
}

/**
 * The detected [spots] (x, y, radius, score; strongest first) that Auto spots [spotLevel] and Auto bumps [bumpLevel]
 * (each 0..100) heal: dark/red spots (radius >= 0) follow [spotLevel], shadowed bumps (radius < 0) follow [bumpLevel],
 * each with threshold 5..3 standard deviations from surrounding skin texture.
 */
fun blemishesToHeal(spots: FloatArray, spotLevel: Float, bumpLevel: Float = 0f): FloatArray {
    val spotMin = if (spotLevel > 0f) 5f - 2f * spotLevel / 100f else Float.POSITIVE_INFINITY
    val bumpMin = if (bumpLevel > 0f) 5f - 2f * bumpLevel / 100f else Float.POSITIVE_INFINITY
    val keep = (0 until spots.size / 4).filter {
        val isBump = spots[it * 4 + 2] < 0f
        spots[it * 4 + 3] >= if (isBump) bumpMin else spotMin
    }
    return FloatArray(keep.size * 4) { spots[keep[it / 4] * 4 + it % 4] }
}

data class BlemishState(
    val working: Boolean = false,
    /** Spots currently healed in the image. */
    val healed: Int = 0,
    /** Candidates found on this photo. */
    val detected: Int = 0,
)
