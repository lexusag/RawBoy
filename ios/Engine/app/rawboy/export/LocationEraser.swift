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
