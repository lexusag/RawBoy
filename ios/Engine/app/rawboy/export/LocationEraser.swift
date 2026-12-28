import Foundation
import ImageIO

/**
 * Takes the place out of a copy of a finished JPEG or a DNG without touching anything else in it: the EXIF GPS block is wiped where
 * it stands, down to its version number, so the picture isn't compressed again and no other tag moves.
 */
public enum LocationEraser {
    /** Whether [file] says where it was taken, in the EXIF of any of its pictures or in its XMP. */
    public static func hasPlace(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return true }
        if data.range(of: Data("GPSLatitude".utf8)) != nil { return true }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return true }
        return (0..<CGImageSourceGetCount(source)).contains { i in
            let gps = (CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] as? [CFString: Any]
            return gps?[kCGImagePropertyGPSLatitude] != nil || gps?[kCGImagePropertyGPSDestLatitude] != nil
        }
    }

    /** Makes sure that [file] doesn't say where it was taken. False: it can't be done without writing the picture anew. */
    public static func clear(_ file: URL) -> Bool {
        if !hasPlace(file) { return true }
        return (try? erase(file)) == true && !hasPlace(file)
    }

    /** Wipes [file]'s place in the file itself. False: it may still say where (another kind of file, places kept elsewhere). */
    public static func erase(_ file: URL) throws -> Bool {
        var data = try Data(contentsOf: file)
        guard erase(&data) else { return false }
        try data.write(to: file, options: .atomic)
        return true
    }

    static func erase(_ data: inout Data) -> Bool {
        guard data.count > 12 else { return false }
        if data[0] == 0xff, data[1] == 0xd8 {
            // A picture after the first one (MPF) or an XMP packet can hold the place too: not for us.
            guard let segments = jpegSegments(data) else { return false }
            for s in segments where s.marker == 0xe1 || s.marker == 0xe2 {
                let head = data[s.range].prefix(6)
                if s.marker == 0xe2, head.starts(with: Array("MPF\0".utf8)) { return false }
                if s.marker == 0xe1, head.elementsEqual(Array("Exif\0\0".utf8)) {
                    if !eraseTiff(&data, s.range.lowerBound + 6, s.range.upperBound) { return false }
                } else if s.marker == 0xe1, data.range(of: Data("GPSL".utf8), in: s.range) != nil {
                    return false
                }
            }
            return true
        }
        guard data.prefix(2).elementsEqual([0x49, 0x49]) || data.prefix(2).elementsEqual([0x4d, 0x4d]) else { return false }
        if data.range(of: Data("GPSLatitude".utf8)) != nil { return false }  // XMP
        return eraseTiff(&data, 0, data.count)
    }

    private static func jpegSegments(_ data: Data) -> [(marker: UInt8, range: Range<Int>)]? {
        var out: [(UInt8, Range<Int>)] = []
        var at = 2
        while at + 4 <= data.count {
            guard data[at] == 0xff else { return nil }
            let marker = data[at + 1]
            if marker == 0xda { return out }  // the pixels
            let end = at + 2 + (Int(data[at + 2]) << 8 | Int(data[at + 3]))
            guard end <= data.count, end >= at + 4 else { return nil }
            out.append((marker, (at + 4)..<end))
            at = end
        }
        return nil
    }

    /** The TIFF block at [base], ending before [end]: every GPS IFD its first IFD points at keeps only its version. */
    private static func eraseTiff(_ data: inout Data, _ base: Int, _ end: Int) -> Bool {
        guard base + 8 <= end else { return false }
        let little = data[base] == 0x49
        func u16(_ at: Int) -> Int { little ? Int(data[at]) | Int(data[at + 1]) << 8 : Int(data[at]) << 8 | Int(data[at + 1]) }
        func u32(_ at: Int) -> Int { little ? u16(at) | u16(at + 2) << 16 : u16(at) << 16 | u16(at + 2) }
        let ifd = base + u32(base + 4)
        guard ifd + 2 <= end, ifd + 2 + u16(ifd) * 12 <= end else { return false }
        for i in 0..<u16(ifd) {
            let entry = ifd + 2 + i * 12
            guard u16(entry) == 0x8825 else { continue }
            let gps = base + u32(entry + 8)
            guard gps + 2 <= end else { return false }
            let count = u16(gps)
            guard count > 0, gps + 2 + count * 12 + 4 <= end else { return false }
            let sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8]
            for k in 0..<count {
                let e = gps + 2 + k * 12
                let size = (sizes[u16(e + 2)] ?? 1) * u32(e + 4)
                if size > 4 {
                    let from = base + u32(e + 8)
                    guard from >= base, from + size <= end else { return false }
                    data.resetBytes(in: from..<(from + size))
                }
            }
            data.resetBytes(in: (gps + 2)..<(gps + 2 + count * 12 + 4))
            // One entry: GPSVersionID, four bytes, 2.3.0.0.
            let one: [UInt8] = little ? [1, 0, 0, 0, 1, 0, 4, 0, 0, 0] : [0, 1, 0, 0, 0, 1, 0, 0, 0, 4]
            data.replaceSubrange(gps..<(gps + 14), with: one + [2, 3, 0, 0])
        }
        return true
    }
}

/**
 * The same for a copy of a video (MOV or MP4): the tags that say where it was shot are wiped where they stand, so nothing is encoded
 * again, no other tag moves and only the file's index is read, however long the video is.
 */
public enum VideoLocationEraser {
    /** Boxes whose children are looked through. */
    private static let parents: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "udta"]
    /** Tracks of action cameras and drones that record the place all along the video. */
    private static let tracks: Set<String> = ["gpmd", "camm", "djmd"]
    /** An index is a few megabytes; more is no video of ours to hold in memory. */
    private static let maxIndex: UInt64 = 256 << 20

    /** Makes sure that [file] doesn't say where it was shot. False: it still may (places kept elsewhere, another kind of file). */
    public static func clear(_ file: URL) -> Bool { (try? scan(file, erase: true))?.clean == true }

    /** Whether [file] says where it was shot, or can't be known not to. */
    public static func hasPlace(_ file: URL) -> Bool { (try? scan(file, erase: false)).map { $0.place || !$0.clean } ?? true }

    /** place: a tag that says where was there. clean: nothing is left when the tags are wiped. */
    private static func scan(_ file: URL, erase: Bool) throws -> (place: Bool, clean: Bool) {
        let handle = try erase ? FileHandle(forUpdating: file) : FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var at: UInt64 = 0, found = false, place = false
        while at < end {
            try handle.seek(toOffset: at)
            let head = [UInt8](try handle.read(upToCount: 16) ?? Data())
            guard let box = Box(head, 0, end: end - at) else { return (place, false) }
            if ["moov", "moof", "udta", "meta", "uuid"].contains(box.type) {
                guard UInt64(box.size) <= maxIndex else { return (place, false) }
                try handle.seek(toOffset: at)
                guard let data = try handle.read(upToCount: box.size), data.count == box.size else { return (place, false) }
                var bytes = [UInt8](data)
                guard wipe(&bytes) else { return (place, false) }
                if bytes != [UInt8](data) {
                    place = true
                    if erase {
                        try handle.seek(toOffset: at)
                        try handle.write(contentsOf: bytes)
                    }
                }
                if box.type == "moov" { found = true }
            }
            at += UInt64(box.size)
        }
        return (place, found)
    }

    /** Whole boxes, one after another. False: they still may say where. */
    static func wipe(_ bytes: inout [UInt8]) -> Bool {
        guard walk(&bytes, 0, bytes.count) else { return false }
        // Whatever isn't a tag of its own: XMP, a track of places along the video.
        return ["com.apple.quicktime.location", "GPSLatitude"].allSatisfy { Data(bytes).range(of: Data($0.utf8)) == nil }
    }

    private struct Box {
        let type: String
        let start: Int
        /** Where its contents begin, and its length with the header. */
        let body: Int
        let size: Int
        var end: Int { start + size }

        /** The box at [at] of [b]; nil when it doesn't fit in the [end] bytes there are. */
        init?(_ b: [UInt8], _ at: Int, end: UInt64) {
            guard at + 8 <= b.count else { return nil }
            var size = UInt64(VideoLocationEraser.u32(b, at)), header = 8
            if size == 1 {
                guard at + 16 <= b.count else { return nil }
                size = UInt64(VideoLocationEraser.u32(b, at + 8)) << 32 | UInt64(VideoLocationEraser.u32(b, at + 12))
                header = 16
            } else if size == 0 {
                size = end  // to the end of the file
            }
            guard size >= UInt64(header), size <= end else { return nil }
            // Latin letters, © among them.
            type = String(String.UnicodeScalarView(b[(at + 4)..<(at + 8)].map { Unicode.Scalar($0) }))
            start = at
            body = at + header
            self.size = Int(size)
        }
    }

    private static func u32(_ b: [UInt8], _ at: Int) -> UInt32 { b[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }

    /** The boxes between [from] and [to]; nil when they make no sense. */
    private static func boxes(_ b: [UInt8], _ from: Int, _ to: Int) -> [Box]? {
        var out: [Box] = [], at = from
        // QuickTime may end a list with four zeros.
        while at + 8 <= to, u32(b, at) != 0 {
            guard let box = Box(b, at, end: UInt64(to - at)) else { return nil }
            out.append(box)
            at = box.end
        }
        return out
    }

    private static func walk(_ b: inout [UInt8], _ from: Int, _ to: Int) -> Bool {
        guard let all = boxes(b, from, to) else { return false }
        for box in all {
            switch box.type {
            case _ where parents.contains(box.type):
                guard walk(&b, box.body, box.end) else { return false }
            case "meta":
                guard wipeMeta(&b, box) else { return false }
            case "stsd":
                // Version and count, then a box for each kind of sample.
                guard box.body + 8 <= box.end, let kinds = boxes(b, box.body + 8, box.end), !kinds.contains(where: { tracks.contains($0.type) }) else { return false }
            case "©xyz", "loci":
                drop(&b, box)
            default: break
            }
        }
        return true
    }

    /** Tags by the names in `keys` (Apple) or by their own type (iTunes). */
    private static func wipeMeta(_ b: inout [UInt8], _ meta: Box) -> Bool {
        // MP4 has a version before the boxes, QuickTime hasn't.
        let bare = meta.body + 8 <= meta.end && b[(meta.body + 4)..<(meta.body + 8)].elementsEqual("hdlr".utf8)
        let from = meta.body + (bare ? 0 : 4)
        guard from <= meta.end, let all = boxes(b, from, meta.end) else { return false }
        var places: Set<UInt32> = []
        for keys in all where keys.type == "keys" {
            guard keys.body + 8 <= keys.end else { return false }
            var at = keys.body + 8
            for n in 0..<u32(b, keys.body + 4) {
                guard at + 8 <= keys.end else { return false }
                let size = Int(u32(b, at))
                guard size >= 8, at + size <= keys.end else { return false }
                let name = (at + 8)..<(at + size)
                if String(decoding: b[name], as: UTF8.self).lowercased().contains("location") {
                    places.insert(n + 1)
                    for i in name { b[i] = UInt8(ascii: "x") }
                }
                at += size
            }
        }
        for list in all where list.type == "ilst" {
            guard let items = boxes(b, list.body, list.end) else { return false }
            for item in items {
                if item.type == "©xyz" {
                    drop(&b, item)
                } else if places.contains(u32(b, item.start + 4)) {
                    guard let parts = boxes(b, item.body, item.end) else { return false }
                    // The value, after its type and language.
                    for data in parts where data.type == "data" && data.body + 8 < data.end {
                        for i in (data.body + 8)..<data.end { b[i] = UInt8(ascii: " ") }
                    }
                }
            }
        }
        return true
    }

    /** Becomes empty room of the same size. */
    private static func drop(_ b: inout [UInt8], _ box: Box) {
        for (i, c) in "free".utf8.enumerated() { b[box.start + 4 + i] = c }
        for i in box.body..<box.end { b[i] = 0 }
    }
}
