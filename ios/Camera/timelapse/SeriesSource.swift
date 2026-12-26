import CoreGraphics
import Foundation
import ImageIO
import RawBoyEngine
import UniformTypeIdentifiers

/**
 * The frames of a RAW series and their develop. One state (`Edits.encodeFull`) holds for every frame; what differs from frame
 * to frame is only its own as-shot white (the camera held one) and, with smooth exposure, the little the shutter and ISO missed
 * the ramp's aim by (`IntervalFrame.ev`). Nothing here meters a frame by itself: that is what makes a timelapse flicker. Only a
 * series of finished photos, which the phone has metered one by one, is evened out (`SeriesLevel`).
 * Thread-safe; decodes block.
 */
final class SeriesSource: @unchecked Sendable {
    let id: String
    let files: [URL]
    let format: IntervalFormat
    private let folder: SeriesFolder
    private let log: [Int: IntervalFrame]
    /** Finished photos only: what evens out the phone's own changes from frame to frame. */
    private let level: [Int: Double]
    private let context: RenderContext
    private let stored: String?

    private let lock = NSLock()
    private var madeShot: String?
    private var copies: [(index: Int, copy: WorkingCopy)] = []
    private var light: [Int: WorkingCopy] = [:]
    private var looks: (key: String, lut: LutData?, film: FilmData?)?
    private let renderer = ThumbnailRenderer()
    /** Decoded previews kept (~20 MB each). */
    private static let kept = 4
    /** Light copies kept for the strip and for playing (~2 MB each). */
    static let lightKept = 60
    private static let lightSide = 640

    /** Nil when there is nothing to open: no frames, or their drive isn't connected. */
    init?(_ manifest: TimelapseManifest) {
        guard let series = manifest.series, let folder = SeriesFolder(manifest) else { return nil }
        let files = TimelapseStore.frames(in: folder.url)
        guard !files.isEmpty else { return nil }
        id = manifest.id
        self.folder = folder
        self.files = files
        format = series.format
        log = TimelapseStore.frameLog(manifest.id)
        level = SeriesLevel.corrections(log)
        stored = series.shot
        context = series.context.flatMap { try? JSONDecoder().decode(RenderContext.self, from: Data($0.utf8)) } ?? {
            var c = RenderContext()
            c.exactBlack = true
            c.blackPedestal = -1
            return c
        }()
    }

    var count: Int { files.count }

    // MARK: - Params

    /** The camera's develop of the series; worked out from the first frame when the app ended before it was noted. */
    func shot() throws -> String {
        if let have = stored ?? lock.withLock({ madeShot }) { return have }
        let a = try firstCopy().analyze(noiseIsoScale: 4, meter: .centre(0.5))
        let data = try JSONSerialization.data(withJSONObject: Edits.encodeFull(a.autoBase))
        let made = String(decoding: data, as: UTF8.self)
        lock.withLock { madeShot = made }
        return made
    }

    static func decode(_ state: String, _ defaults: DevelopParams) throws -> DevelopParams {
        guard let json = try JSONSerialization.jsonObject(with: Data(state.utf8)) as? [String: Any],
              let p = Edits.decodeFull(json, defaults: defaults) else { throw CocoaError(.fileReadCorruptFile) }
        return p
    }

    /** The same params always give the same text: a finished export is known by it. */
    static func encode(_ p: DevelopParams) -> String? {
        (try? JSONSerialization.data(withJSONObject: Edits.encodeFull(p), options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
    }

    /** What frame [index] is developed with, over its file's own [defaults]. */
    private func params(_ state: String, _ index: Int, _ defaults: DevelopParams) throws -> DevelopParams {
        var p = try Self.decode(state, defaults)
        let n = Int(files[index].deletingPathExtension().lastPathComponent)
        p.exposure += Float(n.map { (log[$0]?.ev ?? 0) + (level[$0] ?? 0) } ?? 0)
        return p
    }

    private func look(_ p: DevelopParams) throws -> (LutData?, FilmData?) {
        let key = "\(p.lut ?? "-")|\(p.film ?? "-")"
        if let looks = lock.withLock({ looks }), looks.key == key { return (looks.lut, looks.film) }
        let lut = p.film == nil ? try p.lut.map { try LutLoader.load($0) } : nil
        let film = try p.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) }
        lock.withLock { looks = (key, lut, film) }
        return (lut, film)
    }

    // MARK: - Pictures

    /** A frame decoded for the screen. */
    func copy(_ index: Int) throws -> WorkingCopy {
        if let have = lock.withLock({ copies.first { $0.index == index }?.copy }) { return have }
        let image = try context.open(files[index])
        defer { image.close() }
        let made = WorkingCopy(image, context: context)
        lock.withLock {
            copies.append((index, made))
            if copies.count > Self.kept { copies.removeFirst() }
        }
        return made
    }

    /** The first frame that opens: a broken one at the start doesn't shut the whole series (`SeriesGaps`). */
    func firstCopy() throws -> WorkingCopy {
        var failure: Error?
        for index in 0..<min(files.count, SeriesGaps<Int>.inARow + 1) {
            do { return try copy(index) } catch { failure = error }
        }
        throw failure ?? CocoaError(.fileReadCorruptFile)
    }

    /** Frame [index] with [state], at most [side] px long. */
    func image(_ index: Int, _ state: String, side: Int) async throws -> CGImage {
        let copy = try copy(index)
        let p = try params(state, index, copy.defaults)
        let (lut, film) = try look(p)
        return try await copy.image(p, lut: lut, film: film, maxDimension: side, renderer: renderer)
    }

    /** The frames that have a light copy. */
    var lightFrames: [Int] { lock.withLock { Array(light.keys) } }

    /** Frame [index] small, from a light copy: made once, then a develop takes milliseconds. */
    func thumb(_ index: Int, _ state: String) async throws -> CGImage {
        let copy = try lightCopy(index)
        let p = try params(state, index, copy.defaults)
        let (lut, film) = try look(p)
        return try await copy.image(p, lut: lut, film: film, maxDimension: Self.lightSide, renderer: renderer)
    }

    private func lightCopy(_ index: Int) throws -> WorkingCopy {
        if let have = lock.withLock({ light[index] }) { return have }
        let image = try context.open(files[index])
        defer { image.close() }
        let whole = WorkingCopy(image, context: context)
        let made = WorkingCopy(preview: image.createPreview(maxDimension: Self.lightSide), snapshot: whole.snapshot, context: context)
        lock.withLock {
            // Any one goes when there are too many: they are spread over the series anyway.
            if light.count >= Self.lightKept, let old = light.keys.first { light[old] = nil }
            light[index] = made
        }
        return made
    }

    /** Frame [index] for a video, on the GPU of [developer]. Several at once. */
    func frame(_ index: Int, _ state: String, limit: FrameDeveloper.Limit, on developer: FrameDeveloper) throws -> FrameDeveloper.Frame {
        try developer.prepare(files[index], context, limit: limit) { defaults in
            let p = try params(state, index, defaults)
            let (lut, film) = try look(p)
            return FrameDeveloper.Develop(params: p, lut: lut, film: film)
        }
    }

    /** Frame [index] from its original's full resolution, as a photo is exported: what `frame`'s picture is measured against. */
    func full(_ index: Int, _ state: String, side: Int, gpu: ExportGpu) throws -> CGImage {
        let image = try context.open(files[index])
        defer { image.close() }
        let a = AutoAnalysis.analyze(image, label: "series", detectSkin: false)
        let p = try params(state, index, a.defaults)
        let (lut, film) = try look(p)
        let shader = ShaderParams.from(p, asShot: a.defaults, lut: lut, lens: LensTransform(info: image.lens, params: p), base: a.base,
                                       bloomSources: a.bloom, skinMask: nil, grainSizeScale: context.grainSizeScale,
                                       grainStrength: context.grainStrength, film: film)
        shader.localTone = LocalToneMap.build(base: a.base, strength: context.localTone)
        return try Exporter().renderCGImage(image, params: shader, maxLongSide: side, gpu: gpu)
    }

    /** The gallery's cover: the first frame, as edited. */
    func cover(_ state: String? = nil) async -> Data? {
        guard let state = try? state ?? shot(), let image = try? await image(0, state, side: 720) else { return nil }
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(to) ? data as Data : nil
    }
}

/** A folder on a drive that the person picked for series, open for as long as this lives. */
final class SeriesDrive: @unchecked Sendable {
    let url: URL
    let bookmark: Data
    let name: String

    /** From the folder just picked. */
    init?(picked: URL) {
        guard picked.startAccessingSecurityScopedResource() else { return nil }
        guard let data = try? picked.bookmarkData() else {
            picked.stopAccessingSecurityScopedResource()
            return nil
        }
        url = picked
        bookmark = data
        name = Self.name(of: picked)
    }

    /** From a bookmark kept; nil while the drive isn't connected. */
    init?(bookmark: Data) {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return nil }
        guard (try? url.checkResourceIsReachable()) == true else {
            url.stopAccessingSecurityScopedResource()
            return nil
        }
        self.url = url
        self.bookmark = bookmark
        name = Self.name(of: url)
    }

    deinit { url.stopAccessingSecurityScopedResource() }

    private static func name(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? url.lastPathComponent
    }
}

/** Where a series' frames are: in its package, or in a folder on a drive the person picked, open for as long as this lives. */
final class SeriesFolder: @unchecked Sendable {
    let url: URL
    private let scoped: URL?

    /** Nil when the drive isn't connected. */
    init?(_ manifest: TimelapseManifest) {
        guard let bookmark = manifest.series?.drive else {
            url = TimelapseStore.framesURL(manifest.id)
            scoped = nil
            return
        }
        var stale = false
        guard let picked = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
              picked.startAccessingSecurityScopedResource() else { return nil }
        let folder = picked.appendingPathComponent(manifest.id, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            picked.stopAccessingSecurityScopedResource()
            return nil
        }
        url = folder
        scoped = picked
    }

    /** Deletes the frames of a series that are on a drive; false when it isn't connected. Those in the package go with it. */
    static func deleteOriginals(_ manifest: TimelapseManifest) -> Bool {
        guard manifest.series?.drive != nil else { return true }
        guard let folder = SeriesFolder(manifest) else { return false }
        return (try? FileManager.default.removeItem(at: folder.url)) != nil
    }

    deinit { scoped?.stopAccessingSecurityScopedResource() }
}
