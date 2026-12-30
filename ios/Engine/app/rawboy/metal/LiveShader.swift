import Foundation
import Metal
import os

/**
 * The develop shader without what a live picture doesn't use (viewfinder, video). Port of Android's LiveShader.
 *
 * The one shader has every slider in it and skips what is off as it runs. The skipping itself costs little, but the GPU
 * sets each pixel up for the largest effect in the program (registers, and with them how many pixels it works on at
 * once), whether that effect is on or not. So the live renderers draw with a version of the same shader in which the
 * uniforms of everything that is off are constants: Metal's compiler then leaves that code out. The maths that is left is
 * the shader's own, so the picture is the same.
 *
 * Android rewrites the GLSL; here the versions are Metal function constants that `shaders/gen.sh` puts in (its table says
 * which uniform each switch replaces, and by what). One version per combination of the effects a live look can have
 * (`init?`). A picture that uses anything else (masks, leaks, lens corrections...) is drawn by the whole shader.
 */
struct LiveShader: Hashable {
    enum Film {
        case off
        /** Blended with the tone mapper's picture (Strength below 100). */
        case mixed
        /** The film alone: no tone mapper. */
        case only
    }

    var film = Film.off
    var lut = false
    var bloom = false
    var grain = false
    var colorDenoise = false
    var clarity = false
    /** Halation gathered per pixel; false where `HalationPrepass` did it, or without any. */
    var haloSum = false
    /** Wide halation (`uFilmHalo`, FilmHalo.swift): live viewfinder Extreme halation or photo editor Halation. */
    var filmHalo = false
    /** 8-bit SDR video: its frames are display pixels taken back to scene light. */
    var displaySource = false
    /** Only in the frames of a RAW series: a live picture isn't sharpened. */
    var sharpen = false
    /** The file's lens correction; the live pictures come without one. */
    var warp = false

    /** The tone, colour and vignette sliders are in every version, so this is what a picture with nothing else on gets. */
    init() {}

    /**
     * The version that draws [p], or nil when only the whole shader can. [series]: a frame of a RAW series (FrameDeveloper), denoised
     * already and sharpened here.
     */
    init?(_ p: ShaderParams, series: Bool = false) {
        if Self.needsWhole(p, series: series) { return nil }
        film = p.film == nil || p.filmAmount <= 0 ? .off : p.filmAmount < 1 ? .mixed : .only
        lut = p.lut != nil && p.lutAmount > 0
        bloom = p.bloom > 0
        // The tone mapper's grain; the film has its own.
        grain = film != .only && p.grain > 0
        colorDenoise = !series && p.colorDenoise > 0
        sharpen = p.sharpening > 0
        warp = p.lens.warp != nil
        clarity = p.highpassContrast != 0
        haloSum = film != .off && p.halation > 0 && !HalationPrepass.applies(p)
        filmHalo = p.filmHalo[0] > 0
        displaySource = p.displaySource > 0
    }

    /** gen.sh's switches by name: false leaves the effect out. */
    var switches: [String: Bool] {
        ["kWhole": false, "kFilm": film != .off, "kToneMapper": film != .only, "kLut": lut, "kBloom": bloom, "kGrain": grain,
         "kColorDenoise": colorDenoise, "kClarity": clarity, "kHaloSum": haloSum, "kFilmHalo": filmHalo,
         "kDisplaySource": displaySource, "kSharpen": sharpen, "kWarp": warp]
    }

    /** Whether [p] has anything on that gen.sh's `kWhole` leaves out. */
    private static func needsWhole(_ p: ShaderParams, series: Bool) -> Bool {
        let l = p.lens
        if p.toneMapper != 0 || p.localContrast != 0 { return true }
        if !series, p.denoise > 0 || p.sharpening > 0 { return true }
        if p.skinRetouch > 0 || p.skinFix != 0 || p.anamorphic > 0 || p.curve != nil { return true }
        if p.tone != nil || p.finish != nil { return true }
        if p.colors != nil { return true }
        if p.layers.count > 0 || p.layers.view != 0 || p.bokehSource != nil || p.depthBlurPx > 0 { return true }
        if p.leaks.count > 0 || p.filmLeaks.count > 0 || p.flares.count > 0 || p.fx.count > 0 { return true }
        return (l.warp != nil && !series) || l.vignette != nil || l.undoShading || l.fisheyeT != 0 || l.clipFrame || l.fillOutside || l.hasManualCa
    }

    /** Compiles this version for a target of [format]; takes from a few milliseconds (Metal keeps what it made) to seconds. */
    func makePipeline(_ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let ctx = MetalContext.shared
        let constants = MTLFunctionConstantValues()
        for (name, on) in switches {
            guard let index = DevelopLayout.switches[name] else { throw MetalError(message: "no \(name) in the develop shader") }
            var value = on
            constants.setConstantValue(&value, type: .bool, index: index)
        }
        return try MetalContext.pipeline(ctx.device, ctx.library, fragment: "developFragment", format: format, constants: constants)
    }
}

/**
 * The develop pipelines of one live picture: the smallest one for each params. A new one is compiled on a thread of its own
 * and the whole shader, which is always there, draws the same picture until then, so a look switch never waits.
 */
final class LivePipelines: @unchecked Sendable {
    private static let compiler = DispatchQueue(label: "RawBoy-shaders", qos: .userInitiated)
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyViewfinder")
    /** For comparing GPU times on a phone: set RAWBOY_WHOLE_SHADER=1 at launch to draw with the whole shader only. */
    private static let wholeOnly = ProcessInfo.processInfo.environment["RAWBOY_WHOLE_SHADER"] != nil

    private let format: MTLPixelFormat
    private let whole: MTLRenderPipelineState
    private let lock = NSLock()
    private var made: [LiveShader: MTLRenderPipelineState] = [:]
    /** Being compiled, or couldn't be: not asked for again. */
    private var asked: Set<LiveShader> = []

    /** [whole]: the whole shader's pipeline for the same [format]. */
    init(_ format: MTLPixelFormat, whole: MTLRenderPipelineState) {
        self.format = format
        self.whole = whole
    }

    /** What to draw [p] with now (any thread). */
    func pipeline(for p: ShaderParams) -> MTLRenderPipelineState {
        guard !Self.wholeOnly, let shader = LiveShader(p) else { return whole }
        let (ready, isNew) = lock.withLock { (made[shader], made[shader] == nil && asked.insert(shader).inserted) }
        if isNew { Self.compiler.async { [weak self] in self?.make(shader) } }
        return ready ?? whole
    }

    /** Whether [pipeline] draws [p] with a version of its own (tests wait for it). */
    func isReady(for p: ShaderParams) -> Bool {
        LiveShader(p).map { shader in lock.withLock { made[shader] != nil } } ?? false
    }

    private func make(_ shader: LiveShader) {
        let start = Date()
        do {
            let pipeline = try shader.makePipeline(format)
            lock.withLock { made[shader] = pipeline }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            Self.log.notice("live shader \(String(describing: shader), privacy: .public) made in \(ms) ms")
        } catch {
            Self.log.error("live shader not made, the whole one stays: \(error.localizedDescription, privacy: .public)")
        }
    }
}
