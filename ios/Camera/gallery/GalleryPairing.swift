import CoreGraphics
import Foundation

/** Filter tabs in the internal gallery grid. */
enum GalleryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case photos
    case raw
    case video
    /** Marked Keep (PhotoMarks.filter). */
    case kept
    /** Without a copy in Photos. */
    case onlyInRawBoy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .photos: return "Photos"
        case .raw: return "RAW"
        case .video: return "Video"
        case .kept: return "Kept"
        case .onlyInRawBoy: return "Only in RawBoy"
        }
    }
}

/** Media shape of a gallery entry after pairing RAW + JPEG/HEIC captures. */
enum GalleryMediaKind: Equatable, Sendable {
    case photo
    case raw
    case rawPlusPhoto
    case video
}

/** One raw Photos asset before pairing. */
struct GalleryRawEntry: Equatable, Sendable {
    let id: String
    let displayName: String
    let dateAddedSeconds: Double
    let isRaw: Bool
    let isVideo: Bool
    let fileExtension: String
    let durationSeconds: Double
    /**
     * File name of the DNG kept inside this same Photos asset as its RAW alternate (a RAW+JPEG pair saved as one
     * asset), else nil. Such an entry is a whole pair by itself.
     */
    let rawAlternate: String?
    /** Kept in the app (InAppLibrary) and not in Photos as well: this is the only copy. */
    let onlyInRawBoy: Bool

    init(
        id: String,
        displayName: String,
        dateAddedSeconds: Double,
        isRaw: Bool,
        isVideo: Bool,
        fileExtension: String,
        durationSeconds: Double = 0,
        rawAlternate: String? = nil,
        onlyInRawBoy: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.dateAddedSeconds = dateAddedSeconds
        self.isRaw = isRaw
        self.isVideo = isVideo
        self.fileExtension = fileExtension
        self.durationSeconds = durationSeconds
        self.rawAlternate = rawAlternate
        self.onlyInRawBoy = onlyInRawBoy
    }
}

/** One item shown in the gallery (a single photo/video/DNG, or a paired JPEG/HEIC + DNG shot). */
struct GalleryItemGroup: Identifiable, Equatable, Sendable {
    let primary: GalleryRawEntry
    let raw: GalleryRawEntry?
    let kind: GalleryMediaKind
    let dateAddedSeconds: Double

    var id: String { primary.id }

    /** There is no copy of it in Photos. */
    var onlyInRawBoy: Bool { primary.onlyInRawBoy }
    /** Its files are the app's own, whether or not Photos has a copy. */
    var inApp: Bool { InAppLibrary.owns(primary.id) }

    /** Whether the RAW is a resource of the primary asset itself (one-asset RAW+JPEG), not an asset of its own. */
    var rawInsidePrimary: Bool { kind == .rawPlusPhoto && raw?.id == primary.id }

    /** Every underlying asset ID belonging to this item (both JPEG and DNG when paired). */
    var allIds: [String] {
        if let raw, raw.id != primary.id { return [primary.id, raw.id] }
        return [primary.id]
    }
}

/**
 * Pairs RawBoy Camera's developed photos (JPEG/HEIC) with their matching DNGs by capture filename stem,
 * sorts newest-first, and derives short format badges. Pure Foundation logic mirrored in Android `GalleryPairing.kt`.
 */
enum GalleryPairing {
    /** The name of an untouched file's copy: with the file's own, a copied JPEG could take the RAW from its original. */
    static func copyName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        return (name as NSString).deletingPathExtension + "-copy" + (ext.isEmpty ? "" : "." + ext)
    }

    /**
     * The name, without its extension, of the edited picture that goes into Photos with a shot kept in the app ([main]: the file
     * the shot is shown by). A RAW alone ([hasPhoto] false) has no photo of its own, so the edited one takes that place and
     * pairs with it. Beside a photo it must never do that: the shot's own files go untouched, and the edited picture is one more.
     */
    /**
     * What to show once `id` left the list: the next one of `before` (the list as it was) that is still there
     * (`left`), else the nearest earlier one; nil when none of them is left.
     */
    static func neighbour(of id: String, in before: [String], left: Set<String>) -> String? {
        guard let at = before.firstIndex(of: id) else { return nil }
        if let next = before[(at + 1)...].first(where: left.contains) { return next }
        return before[..<at].last(where: left.contains)
    }

    static func editedCopyName(of main: String, hasPhoto: Bool, jpegSuffix: String = "camera") -> String {
        let base = (main as NSString).deletingPathExtension
        return hasPhoto ? base + "-edited" : jpegSuffix.isEmpty ? base : base + "-" + jpegSuffix
    }

    /**
     * Extracts the shared capture stem from a camera filename so `IMG_…-camera.jpg` and `IMG_….dng`
     * (including conflict counters like `IMG_…-camera-001.jpg` and `IMG_…-001.dng`) map to the same key.
     */
    static func stem(of displayName: String, jpegSuffix: String = "camera") -> String {
        let file = (displayName as NSString).lastPathComponent
        let withoutExt = (file as NSString).deletingPathExtension
        let (beforeCounter, counter) = splitCounter(withoutExt)
        let suffixToken = jpegSuffix.isEmpty ? "" : "-\(jpegSuffix)"
        let root: String
        if !suffixToken.isEmpty && beforeCounter.lowercased().hasSuffix(suffixToken.lowercased()) {
            root = String(beforeCounter.dropLast(suffixToken.count))
        } else {
            root = beforeCounter
        }
        return (root + counter).lowercased()
    }

    private static func splitCounter(_ name: String) -> (String, String) {
        guard name.count > 4 else { return (name, "") }
        let suffix = name.suffix(4)
        let idx = suffix.startIndex
        if suffix[idx] == "-", suffix.dropFirst().allSatisfy(\.isNumber) {
            return (String(name.dropLast(4)), String(suffix))
        }
        return (name, "")
    }

    /**
     * Pairs developed photos with matching DNGs and returns all items sorted newest-first. A photo that carries its DNG
     * as a RAW alternate (`rawAlternate`) is a pair on its own.
     */
    static func pair(_ entries: [GalleryRawEntry], jpegSuffix: String = "camera") -> [GalleryItemGroup] {
        var result: [GalleryItemGroup] = []
        result.reserveCapacity(entries.count)
        var photosByStem: [String: [GalleryRawEntry]] = [:]
        var rawsByStem: [String: [GalleryRawEntry]] = [:]
        var stemOrder: [String] = []
        var seenStems: Set<String> = []

        func recordStem(_ key: String) {
            if seenStems.insert(key).inserted { stemOrder.append(key) }
        }

        for entry in entries {
            if !entry.isVideo, !entry.isRaw, let alternate = entry.rawAlternate {
                // One asset holding both: its DNG shares the asset's id, so sharing the RAW reads its alternate resource.
                let raw = GalleryRawEntry(id: entry.id, displayName: alternate, dateAddedSeconds: entry.dateAddedSeconds,
                                          isRaw: true, isVideo: false, fileExtension: (alternate as NSString).pathExtension.lowercased())
                result.append(GalleryItemGroup(primary: entry, raw: raw, kind: .rawPlusPhoto, dateAddedSeconds: entry.dateAddedSeconds))
            } else if entry.isVideo {
                result.append(GalleryItemGroup(primary: entry, raw: nil, kind: .video, dateAddedSeconds: entry.dateAddedSeconds))
            } else if entry.isRaw {
                let key = stem(of: entry.displayName, jpegSuffix: jpegSuffix)
                recordStem(key)
                rawsByStem[key, default: []].append(entry)
            } else {
                let key = stem(of: entry.displayName, jpegSuffix: jpegSuffix)
                recordStem(key)
                photosByStem[key, default: []].append(entry)
            }
        }

        for key in stemOrder {
            let photos = photosByStem[key] ?? []
            let raws = rawsByStem[key] ?? []
            let pairCount = min(photos.count, raws.count)
            for i in 0..<pairCount {
                let p = photos[i]
                let r = raws[i]
                result.append(GalleryItemGroup(
                    primary: p,
                    raw: r,
                    kind: .rawPlusPhoto,
                    dateAddedSeconds: max(p.dateAddedSeconds, r.dateAddedSeconds)
                ))
            }
            if pairCount < photos.count {
                for p in photos[pairCount...] {
                    result.append(GalleryItemGroup(primary: p, raw: nil, kind: .photo, dateAddedSeconds: p.dateAddedSeconds))
                }
            }
            if pairCount < raws.count {
                for r in raws[pairCount...] {
                    result.append(GalleryItemGroup(primary: r, raw: r, kind: .raw, dateAddedSeconds: r.dateAddedSeconds))
                }
            }
        }

        return sorted(result)
    }

    private static func sorted(_ items: [GalleryItemGroup]) -> [GalleryItemGroup] {
        items.sorted { a, b in
            if a.dateAddedSeconds != b.dateAddedSeconds { return a.dateAddedSeconds > b.dateAddedSeconds }
            if a.primary.displayName != b.primary.displayName { return a.primary.displayName > b.primary.displayName }
            return a.primary.id > b.primary.id
        }
    }

    /**
     * What the gallery shows: the shots kept in the app among those of Photos. Files of the two never make a pair together, and a
     * shot with a copy in Photos ([InAppLibrary.Shot.copies]) is shown once, as the one here. [found] are the copies that Photos has
     * of all that were asked for, nil when it can't be asked: then its word that it took them has to do.
     */
    static func merge(_ photos: [GalleryRawEntry], _ shots: [InAppLibrary.Shot], found: Set<String>?, jpegSuffix: String = "camera") -> [GalleryItemGroup] {
        let copies = Set(shots.flatMap(\.copies))
        let inApp = shots.map { shot in
            let copied = !shot.copies.isEmpty && (found.map { found in shot.copies.allSatisfy(found.contains) } ?? shot.copied)
            let ext = shot.main.pathExtension.lowercased()
            let entry = GalleryRawEntry(id: shot.id, displayName: shot.main.lastPathComponent, dateAddedSeconds: shot.date.timeIntervalSince1970,
                                        isRaw: shot.photo == nil && shot.raw != nil, isVideo: shot.video != nil, fileExtension: ext,
                                        durationSeconds: shot.seconds ?? 0, rawAlternate: shot.photo == nil ? nil : shot.raw?.lastPathComponent,
                                        onlyInRawBoy: !copied)
            return pair([entry], jpegSuffix: jpegSuffix)[0]
        }
        return sorted(pair(photos.filter { !copies.contains($0.id) }, jpegSuffix: jpegSuffix) + inApp)
    }

    /** Filters paired items by [filter]; `kept` needs the marks (PhotoMarks.filter), without them it is everything. */
    static func filter(_ items: [GalleryItemGroup], by filter: GalleryFilter) -> [GalleryItemGroup] {
        switch filter {
        case .all, .kept: return items
        case .photos: return items.filter { $0.kind == .photo || $0.kind == .rawPlusPhoto }
        case .raw: return items.filter { $0.kind == .raw || $0.kind == .rawPlusPhoto }
        case .video: return items.filter { $0.kind == .video }
        case .onlyInRawBoy: return items.filter(\.onlyInRawBoy)
        }
    }

    /** The formats of an item's files, the one on screen first; [raw]: of a pair that is the RAW. */
    static func files(of item: GalleryItemGroup, raw: Bool) -> [String] {
        let ext = item.primary.fileExtension.lowercased()
        let photo = ext == "heic" || ext == "heif" ? "HEIC" : ext == "png" ? "PNG" : ext == "tif" || ext == "tiff" ? "TIFF" : "JPEG"
        switch item.kind {
        case .video: return ["VIDEO"]
        case .raw: return ["RAW"]
        case .rawPlusPhoto: return raw ? ["RAW", photo] : [photo, "RAW"]
        case .photo: return [photo]
        }
    }

    /** Formats a video duration in seconds as `m:ss` (or `h:mm:ss`). */
    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

/** The kind of one file (resource) inside a Photos asset, without Photos: PHAssetResourceType's few cases that matter. */
enum GalleryResourceKind: Equatable, Sendable {
    case photo
    case video
    case fullSizePhoto
    case alternatePhoto
    case other
}

/** One resource of a Photos asset, as the gallery sees it. */
struct GalleryResource: Equatable, Sendable {
    let kind: GalleryResourceKind
    let filename: String
}

/**
 * Which resource of a Photos asset is its picture, and which is a RAW+JPEG pair's DNG. PhotoKit's resource list has no
 * promised order: a one-asset pair can list its DNG (`.alternatePhoto`) first, and taking the first entry then made the
 * gallery treat the DNG as the photo. Here the picture is the `.photo` resource, then `.video`, never the alternate.
 */
enum GalleryResources {
    /** Indices into [resources]: the asset's picture (nil: none) and its RAW alternate (only beside a `.photo`). */
    static func pick(_ resources: [GalleryResource]) -> (main: Int?, rawAlternate: Int?) {
        let main = resources.firstIndex { $0.kind == .photo }
            ?? resources.firstIndex { $0.kind == .video }
            ?? resources.firstIndex { $0.kind == .fullSizePhoto }
            ?? resources.firstIndex { $0.kind != .alternatePhoto }
            ?? (resources.isEmpty ? nil : 0)
        guard let main, resources[main].kind == .photo else { return (main, nil) }
        let raw = resources.firstIndex { $0.kind == .alternatePhoto && isRawName($0.filename) }
        return (main, raw)
    }

    /**
     * The long side (pixels) to decode a picture of [width] x [height] at (EXIF [orientation] 5-8 turns it) so it covers
     * ([fill]) or fits [target]; never more than the picture's own long side.
     */
    static func decodeLongSide(width: Int, height: Int, orientation: Int, target: CGSize, fill: Bool) -> Int {
        let turned = (5...8).contains(orientation)
        let w = Double(turned ? height : width)
        let h = Double(turned ? width : height)
        guard w > 0, h > 0, target.width > 0, target.height > 0 else { return max(width, height) }
        let sx = Double(target.width) / w
        let sy = Double(target.height) / h
        let scale = min(1, fill ? max(sx, sy) : min(sx, sy))
        return max(1, Int((max(w, h) * scale).rounded(.up)))
    }

    /** RawBoy's RAW alternates are DNGs. */
    static func isRawName(_ filename: String) -> Bool {
        (filename as NSString).pathExtension.lowercased() == "dng"
    }
}

/** Result of a vertical swipe in the single-photo / video gallery pager (at 1× zoom). */
enum GalleryVerticalSwipe: Equatable, Sendable {
    case none
    case down
    case up
}

/** Pure gesture math for standard gallery swipes (swipe down → All Photos grid, swipe up → EXIF info). */
enum GalleryGestures {
    /**
     * Classifies a completed drag vector ([dx], [dy]) with release vertical velocity [velocityY]
     * (all in pt; positive Y is downward).
     */
    static func classifyVerticalSwipe(
        dx: Double,
        dy: Double,
        velocityY: Double = 0,
        downThreshold: Double = 90,
        upThreshold: Double = 70,
        velocityThreshold: Double = 650,
        minSlope: Double = 1.25
    ) -> GalleryVerticalSwipe {
        let absDy = abs(dy)
        let absDx = abs(dx)
        if absDy < absDx * minSlope { return .none }
        if dy >= downThreshold || (dy > 24 && velocityY >= velocityThreshold) {
            return .down
        }
        if dy <= -upThreshold || (dy < -24 && velocityY <= -velocityThreshold) {
            return .up
        }
        return .none
    }

    /** Subtle shrink while interactively dragging a photo downward toward the grid. */
    static func dragDownScale(_ dragY: Double) -> Double {
        guard dragY > 0 else { return 1 }
        return 1 - min(0.18, max(0, dragY / 1400))
    }

    /** Backdrop opacity while interactively dragging a photo downward toward the grid. */
    static func dragDownBackdropAlpha(_ dragY: Double) -> Double {
        guard dragY > 0 else { return 1 }
        return 1 - min(0.55, max(0, dragY / 420))
    }
}

