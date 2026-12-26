import Foundation
import ImageIO

/**
 * The film frame or the date stamp over a finished photo, as RawBoy Camera shot it or as its editor added it: every text in it is
 * settled already, so it looks the same whatever the camera's settings are by then. Metal and the exports draw it from here
 * (ShaderParams.imprint); not in presets or sidecars.
 */
public struct Imprint: Codable, Equatable, Sendable {
    public enum Content: Codable, Equatable, Sendable {
        case date(text: String, style: DateStampStyle)
        case frame(Pentax645Info)
    }

    public var content: Content
    /** Off keeps it, and leaves the picture without it. */
    public var on = true

    public init(_ content: Content, on: Bool = true) {
        self.content = content
        self.on = on
    }

    /** What the camera's settings call it. */
    public var kind: PhotoFrame {
        switch content {
        case .date: .dateStamp
        case let .frame(info): info.style == .contax645 ? .contax645 : .pentax645
        }
    }

    // MARK: - JSON

    public func toJson() -> Any? {
        (try? JSONEncoder().encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    /** nil when it isn't one, or holds what no camera writes: it may come out of a file from elsewhere. */
    public static func parse(_ value: Any?) -> Imprint? {
        guard let value = value as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: value),
              let it = try? JSONDecoder().decode(Imprint.self, from: data) else { return nil }
        switch it.content {
        case let .date(text, _): return text.count <= maxText ? it : nil
        case let .frame(i):
            let numbers = [i.fNumber, i.focalLengthMm, i.iso, i.compensationEv.map(Double.init), i.frameNumber.map(Double.init)].compactMap { $0 }
            let texts = [i.mode, i.date, i.time, i.dateTime].compactMap { $0 }
            guard numbers.allSatisfy({ abs($0) < 1e7 }), texts.allSatisfy({ $0.count <= maxText }),
                  i.exposureTime.map({ $0 == 0 || (1e-6...1e6).contains($0) }) ?? true, (i.fieldOrder?.count ?? 0) <= 32,
                  i.ledOverride.map({ $0.count == 3 && $0.allSatisfy { (0...1).contains($0) } }) ?? true else { return nil }
            return it
        }
    }

    private static let maxText = 24
}

/** What a film frame or a date stamp can say of a shot. Unknown: nil. */
public struct ImprintFacts: Codable, Equatable, Sendable {
    /** "YYYY:MM:DD HH:MM:SS" where the photo was taken, as EXIF has it: another time zone later doesn't change it. */
    public var date: String?
    public var frameNumber: Int?
    /** "FILM", "LOOK", "BW". */
    public var mode: String?
    /** 0: the camera didn't say, and the frame shows dashes. */
    public var exposureTime: Double?
    public var fNumber: Double?
    /** 35 mm equivalent. */
    public var focalLength: Double?
    public var iso: Double?
    public var compensationEv: Float?
    public var spotMetered: Bool?

    public init() {}

    /** From the camera's own shot. */
    public init(date: Date, exposureTime: Double, fNumber: Double, focalLength: Double, iso: Double) {
        func known(_ v: Double) -> Double { v.isFinite ? v : 0 }
        self.date = Self.text(date)
        self.exposureTime = known(exposureTime)
        self.fNumber = known(fNumber)
        self.focalLength = known(focalLength)
        self.iso = known(iso)
    }

    /** From the EXIF of a photo. */
    public init(_ file: URL) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        func number(_ k: CFString) -> Double? {
            guard let n = (exif[k] as? NSNumber)?.doubleValue, n.isFinite, n > 0 else { return nil }
            return n
        }
        date = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        exposureTime = number(kCGImagePropertyExifExposureTime)
        fNumber = number(kCGImagePropertyExifFNumber)
        focalLength = number(kCGImagePropertyExifFocalLenIn35mmFilm) ?? number(kCGImagePropertyExifFocalLength)
        iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.doubleValue
    }

    /** When it was taken, for this phone's calendar. */
    public var day: Date? { DateStamp.parseExifDate(date) }

    public static func text(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d:%02d:%02d %02d:%02d:%02d", c.year ?? 0, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
