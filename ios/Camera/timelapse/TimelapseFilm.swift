import CoreGraphics
import Foundation
import RawBoyEngine

/**
 * A film look developed over the pictures of a finished clip: each picture is opened as a display source (the same open
 * as a JPEG: no edits means the file itself), put through the look's develop (film negative, print, grain, halation) and
 * handed back as an sRGB picture. One develop at a time, blocking; the stock's LUTs are read once.
 */
final class TimelapseFilm: @unchecked Sendable {
    /** The film looks on offer (the stocks of Film mode in the viewfinder). */
    static var looks: [Look] {
        FilmLooks.all.filter { $0.film != nil }.map(cameraLook)
    }

    /** Camera's film grain, as its viewfinder and photos have it. */
    static func cameraLook(_ look: Look) -> Look {
        var look = look
        if look.film != nil { look.filmGrain = FilmLooks.cameraFilmGrain }
        return look
    }

    private let look: Look
    private let data: FilmData
    private let renderer = ThumbnailRenderer()

    init(look id: String) throws {
        look = Self.cameraLook(FilmLooks.byId(id))
        guard let stockId = look.film, let stock = try FilmStocks.byId(stockId) else {
            throw TimelapseFrames.Failure(message: "Unknown film look")
        }
        data = try FilmStocks.load(stock)
    }

    /** [frame] developed: same size, sRGB. */
    func develop(_ frame: CGImage, strength: Int) async throws -> CGImage {
        let image = try RawImage.open(displayImage: frame)
        defer { image.close() }
        let analysis = AutoAnalysis.analyze(image, label: "timelapse", detectSkin: false).asIs()
        let params = LookApplier.apply(analysis.defaults, look: look, strength: Float(min(100, max(0, strength))), adjust: .none, hasFace: false)
        let side = max(frame.width, frame.height)
        let preview = image.createPreview(maxDimension: side)
        let shader = ShaderParams.from(params, asShot: analysis.defaults, lut: nil,
                                       lens: LensTransform(info: analysis.lens, params: params),
                                       base: analysis.base, bloomSources: analysis.bloom, skinMask: nil, film: data)
        return try await renderer.render(shader, preview: preview, maxDimension: side)
    }

    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var cached: (id: String, film: TimelapseFilm)?

    /** The last look's film: every preview render of the same look reuses it (reading the stock's LUTs is the slow part). */
    static func shared(look id: String) throws -> TimelapseFilm {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached, cached.id == id { return cached.film }
        let film = try TimelapseFilm(look: id)
        cached = (id, film)
        return film
    }

    /** A stage for `TimelapseFrames`: nil when [edits] has no film. Reads the stock now, so a missing one fails early. */
    static func stage(for edits: TimelapseEdits) throws -> TimelapseFrames.FilmStage? {
        guard let id = edits.film else { return nil }
        let film = try shared(look: id)
        let strength = edits.filmStrength
        return { try await film.develop($0, strength: strength) }
    }
}
