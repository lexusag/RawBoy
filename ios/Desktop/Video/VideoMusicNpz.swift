import Compression
import Foundation

/**
 * Reads a NumPy `.npz` (a zip of `.npy` files) as it lies on the disk: memory-mapped, so a stored array costs no copy
 * until it is used. Stored and deflated entries, zip64. Only little-endian C-order arrays, which is all a model file holds.
 */
struct VideoMusicNpz {
    struct Array {
        /** NumPy's: "<f2", "<f4", "|u1"… */
        let type: String
        let shape: [Int]
        let data: Data
        var count: Int { shape.reduce(1, *) }
    }

    private struct Entry {
        let method: UInt16
        let packed: Int
        let size: Int
        let header: Int
    }

    private let file: Data
    private let entries: [String: Entry]
    var names: [String] { entries.keys.sorted() }

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    init(data: Data) throws {
        file = data.startIndex == 0 ? data : Data(data)
        entries = try Self.directory(file)
    }

    subscript(_ name: String) -> Array? { try? array(name) }

    func array(_ name: String) throws -> Array {
        guard let e = entries[name] else { throw Self.failure("\(name) is missing") }
        // The local header's own name and extra field come before the data; their lengths may differ from the directory's.
        let start = e.header + 30 + Int(try Self.number(file, e.header + 26, 2)) + Int(try Self.number(file, e.header + 28, 2))
        guard try Self.number(file, e.header, 4) == 0x0403_4b50, start >= 0, e.packed >= 0, start + e.packed <= file.count else {
            throw Self.failure("\(name) is cut short")
        }
        let body: Data
        switch e.method {
        case 0: body = file[start..<start + e.packed]
        case 8: body = try Self.inflate(file[start..<start + e.packed], size: e.size)
        default: throw Self.failure("\(name) is packed in an unknown way")
        }
        return try Self.npy(body, name: name)
    }

    private static func failure(_ what: String) -> VideoMusicFailure { VideoMusicFailure(message: "Model file damaged: \(what).") }

    private static func number(_ d: Data, _ at: Int, _ bytes: Int) throws -> UInt64 {
        guard at >= 0, at + bytes <= d.count else { throw failure("it ends early") }
        var v: UInt64 = 0
        for i in 0..<bytes { v |= UInt64(d[d.startIndex + at + i]) << (8 * i) }
        return v
    }

    private static func directory(_ d: Data) throws -> [String: Entry] {
        // The end record sits at the end, before a comment of at most 64 KiB.
        var end = d.count - 22
        while end >= 0, d.count - end < 22 + 0x10000 {
            if try number(d, end, 4) == 0x0605_4b50 { break }
            end -= 1
        }
        guard end >= 0, try number(d, end, 4) == 0x0605_4b50 else { throw failure("it is not an .npz") }
        var count = try number(d, end + 10, 2)
        var at = try number(d, end + 16, 4)
        if count == 0xFFFF || at == 0xFFFF_FFFF {
            guard try number(d, end - 20, 4) == 0x0706_4b50 else { throw failure("its zip64 record is missing") }
            let record = Int(truncatingIfNeeded: try number(d, end - 12, 8))
            guard try number(d, record, 4) == 0x0606_4b50 else { throw failure("its zip64 record is missing") }
            count = try number(d, record + 32, 8)
            at = try number(d, record + 48, 8)
        }
        var out: [String: Entry] = [:]
        var p = Int(truncatingIfNeeded: at)
        for _ in 0..<count {
            guard try number(d, p, 4) == 0x0201_4b50 else { throw failure("its directory is broken") }
            let method = UInt16(try number(d, p + 10, 2))
            var packed = try number(d, p + 20, 4), size = try number(d, p + 24, 4), header = try number(d, p + 42, 4)
            let nameLength = Int(try number(d, p + 28, 2)), extra = Int(try number(d, p + 30, 2)), comment = Int(try number(d, p + 32, 2))
            guard p + 46 + nameLength + extra <= d.count else { throw failure("it ends early") }
            var name = String(decoding: d[p + 46..<p + 46 + nameLength], as: UTF8.self)
            if name.hasSuffix(".npy") { name.removeLast(4) }
            var x = p + 46 + nameLength
            let extraEnd = x + extra
            while x + 4 <= extraEnd {
                let id = try number(d, x, 2), length = Int(try number(d, x + 2, 2))
                if id == 1 {
                    // Only the values that didn't fit are there, in this order.
                    var q = x + 4
                    if size == 0xFFFF_FFFF { size = try number(d, q, 8); q += 8 }
                    if packed == 0xFFFF_FFFF { packed = try number(d, q, 8); q += 8 }
                    if header == 0xFFFF_FFFF { header = try number(d, q, 8) }
                }
                x += 4 + length
            }
            guard packed <= UInt64(d.count), header < UInt64(d.count), size < 1 << 33 else { throw failure("its directory is broken") }
            out[name] = Entry(method: method, packed: Int(packed), size: Int(size), header: Int(header))
            p = extraEnd + comment
        }
        return out
    }

    private static func inflate(_ packed: Data, size: Int) throws -> Data {
        var out = Data(count: size)
        let done = out.withUnsafeMutableBytes { to in
            packed.withUnsafeBytes { from in
                compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, size, from.bindMemory(to: UInt8.self).baseAddress!,
                                          packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard done == size else { throw failure("an array does not unpack") }
        return out
    }

    private static func npy(_ d: Data, name: String) throws -> Array {
        let base = d.startIndex
        guard d.count > 12, d[base] == 0x93, String(decoding: d[base + 1..<base + 6], as: UTF8.self) == "NUMPY" else {
            throw failure("\(name) is not an array")
        }
        let long = d[base + 6] > 1
        let length = Int(try number(d, 8, long ? 4 : 2)), from = long ? 12 : 10
        guard from + length <= d.count else { throw failure("\(name) is cut short") }
        let header = String(decoding: d[base + from..<base + from + length], as: UTF8.self)
        func value(_ key: String, _ pattern: String) -> String? {
            guard let r = header.range(of: "'\(key)':\\s*\(pattern)", options: .regularExpression) else { return nil }
            return String(header[r])
        }
        guard let descr = value("descr", "'[^']*'")?.split(separator: "'").last.map(String.init),
              value("fortran_order", "False") != nil,
              let shapeText = value("shape", "\\([^)]*\\)")?.split(separator: "(").last
        else { throw failure("\(name) has a header that is not understood") }
        let shape = shapeText.dropLast().split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let width = descr.last.flatMap({ Int(String($0)) }), descr.first != ">" else { throw failure("\(name) has type \(descr)") }
        let data = d[(base + from + length)...]
        guard shape.allSatisfy({ $0 >= 0 && $0 < 1 << 31 }), data.count == shape.reduce(1, *) * width else { throw failure("\(name) is cut short") }
        return Array(type: descr, shape: shape, data: data)
    }
}
