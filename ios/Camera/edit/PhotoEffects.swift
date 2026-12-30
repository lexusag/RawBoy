import Foundation
import RawBoyEngine

/**
 * An effect that is in a finished JPEG or HEIC already: it is in the pixels, so it can't be taken off and mustn't be put on twice.
 * Written into the file when it is made, and into the app's own record of the shot. A photo without either says nothing: nil.
 */
enum BakedEffect: String, CaseIterable, Codable {
    /** Any look: a film, a LUT, black and white. */
    case film
    case grain, bloom, halation, leak, frame, date

    /** What a picture developed with [p] has in it. */
    static func of(_ p: DevelopParams) -> Set<BakedEffect> {
        var out: Set<BakedEffect> = []
        let film = p.film != nil && p.filmAmount > 0
        if film || (p.film == nil && p.lut != nil && p.lutAmount > 0) || p.monoFx || p.saturation <= -100 { out.insert(.film) }
        if (p.film != nil ? p.filmGrain : p.grain) > 0 { out.insert(.grain) }
        if p.bloom > 0 { out.insert(.bloom) }
        if p.filmHalo > 0 || p.extremeHalation || (film && p.halation > 0) { out.insert(.halation) }
        if p.filmLeaks.contains(where: { !FilmLeaks.isIdentity($0) }) { out.insert(.leak) }
        if let i = p.imprint, i.on { out.insert(i.kind == .dateStamp ? .date : .frame) }
        return out
    }

    // MARK: - In the file

    private static let head = "RawBoy effects:"

    /** For the photo's EXIF (ExportSettings.comment). An empty list is said too: this photo is known to have none. */
    static func comment(_ effects: Set<BakedEffect>) -> String {
        ([head] + allCases.filter(effects.contains).map(\.rawValue)).joined(separator: " ")
    }

    /** nil: the comment is somebody else's, or there is none. */
    static func parse(_ comment: String?) -> Set<BakedEffect>? {
        guard let comment, comment.hasPrefix(head) else { return nil }
        return Set(comment.dropFirst(head.count).split(separator: " ").compactMap { BakedEffect(rawValue: String($0)) })
    }

    static func read(_ file: URL) -> Set<BakedEffect>? { parse(ExifComment.read(file)) }
}

/** How frames and stamps are set up in the camera: what a new one is made with. */
struct ImprintStyle: Equatable {
    var dateFormat = DateStampFormat.dmy
    var dateStyle = DateStampStyle.classic
    var timeFormat = TimeStampFormat.h24
    var fields = Pentax645Field.defaultSet
    var order = Pentax645Field.defaultOrder
    var flipped = false
    var color = FilmFrameColor.amber
    var autoColor = false
    var matchColor = false

    /** nil for `.none`, and for a date stamp on a photo nobody knows the date of. An automatic colour still has to be picked (Pentax645Info.settled). */
    func imprint(_ kind: PhotoFrame, _ f: ImprintFacts) -> Imprint? {
        func has<T>(_ field: Pentax645Field, _ v: T?) -> T? { fields.contains(field) ? v : nil }
        switch kind {
        case .none: return nil
        case .dateStamp: return f.day.map { Imprint(.date(text: DateStamp.format($0, format: dateFormat), style: dateStyle)) }
        case .pentax645, .contax645:
            return Imprint(.frame(Pentax645Info(
                frameNumber: has(.frameNumber, f.frameNumber), mode: has(.mode, f.mode), exposureTime: has(.shutter, f.exposureTime),
                fNumber: has(.aperture, f.fNumber), compensationEv: has(.exposureComp, f.compensationEv), spotMetered: has(.metering, f.spotMetered),
                focalLengthMm: has(.focalLength, f.focalLength), iso: has(.iso, f.iso),
                date: has(.date, f.day.map { Pentax645Frame.formatDate($0, format: dateFormat) }),
                time: has(.time, f.day.map { Pentax645Frame.formatTime($0, format: timeFormat) }),
                flipped: flipped, fieldOrder: order.map(\.rawValue), color: color, autoColor: autoColor, matchColor: matchColor,
                style: kind == .contax645 ? .contax645 : .pentax645)))
        }
    }
}

extension FilmLeaks {
    /** The camera's random leak for a photo [width] x [height] with [crop]: drawn for the picture's own shape and laid into the crop, so that one from an edge is at its edge. */
    static func shot(seed: Double, width: Int, height: Int, crop: CropRect, shortSideSprockets: Bool) -> FilmLeak {
        let aspect = Float(width) / Float(max(height, 1)) * (crop.right - crop.left) / max(crop.bottom - crop.top, 1e-3)
        let leak = randomForCamera(aspect: aspect, seed: seed, shortSideSprockets: shortSideSprockets)
        return fitToCrop(leak, left: crop.left, top: crop.top, right: crop.right, bottom: crop.bottom)
    }
}

/** The leak of the photo editor: the shot's own, or a random one. */
extension DevelopParams {
    /** Of a leak that is added in the editor. */
    static let newLeakStrength: Float = 60

    /** There is one, on or off. */
    var hasLeak: Bool { !filmLeaks.isEmpty }
    var leakOn: Bool { filmLeaks.contains(where: \.enabled) }
    /** 0...100; the shot's own leak has 100. */
    var leakStrength: Float { filmLeaks.first?.strength ?? 0 }

    /** Turning it switches it on; without a leak nothing happens ([addLeak]). */
    mutating func setLeakStrength(_ v: Float) {
        for i in filmLeaks.indices {
            filmLeaks[i].strength = min(max(v, 0), 100)
            filmLeaks[i].enabled = true
        }
    }

    /** Off keeps the leak and its strength. */
    mutating func setLeak(on: Bool) {
        for i in filmLeaks.indices { filmLeaks[i].enabled = on }
    }

    /**
     * Another random leak in place of the one there is, as strong as that; the first one for a photo without. [width] x [height]: the whole
     * photo as it was decoded (LensTransform.width and height). It is laid into the photo's crop.
     */
    mutating func anotherLeak(width: Int, height: Int, shortSideSprockets: Bool, seed: Double = FilmLeaks.newSeed()) {
        var leak = FilmLeaks.shot(seed: seed, width: width, height: height, crop: crop, shortSideSprockets: shortSideSprockets)
        leak.strength = hasLeak ? leakStrength : Self.newLeakStrength
        // Of its own seed, so that the same edit read back is the same one (Edits.decodeFull).
        leak.id = "leak-0"
        filmLeaks = [leak]
    }

    /** The eye of the frame or stamp. */
    mutating func setImprint(on: Bool) { imprint?.on = on }
}
