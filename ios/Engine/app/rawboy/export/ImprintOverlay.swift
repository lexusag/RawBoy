import Foundation

extension Imprint {
    /**
     * Draws it over the rows [y, y + rows) of a [width] x [height] picture (interleaved 16-bit RGB, display encoded), in place.
     * [scratch] is kept by the caller from band to band.
     */
    func draw(_ band: UnsafeMutablePointer<UInt16>, width: Int, height: Int, y: Int, rows: Int, monochrome: Bool, scratch: inout [UInt16]) {
        switch content {
        case let .date(text, style):
            DateStamp.imprint(band: band, width: width, height: height, bandY: y, bandRows: rows, text: text, monochrome: monochrome, style: style)
        case let .frame(info):
            let count = width * rows * 3
            if scratch.count < count { scratch = [UInt16](repeating: 0, count: count) }
            scratch.withUnsafeMutableBufferPointer { s in
                guard let photo = s.baseAddress else { return }
                photo.update(from: band, count: count)
                Pentax645Frame.coverBand(src: photo, dst: band, layout: Pentax645Frame.layout(photoWidth: width, photoHeight: height, style: info.style),
                                         y: y, rows: rows, monochrome: monochrome, info: info)
            }
        }
    }
}

/**
 * An imprint as a layer: every value of the picture under it becomes `value * mul + add`. That is all a frame or a stamp does (it
 * covers, or adds light), so what it does to black and to white says what it does to any picture. The preview and the small pictures
 * lay it over theirs; the exports draw the imprint itself, at the file's own size.
 */
final class ImprintOverlay: Sendable {
    struct Key: Equatable, Sendable {
        let imprint: Imprint
        let monochrome: Bool
        /** Of the whole picture as it is exported. */
        let width: Int
        let height: Int
    }

    let key: Key
    /** The size of the picture it was drawn for: the export's shape. */
    let width: Int
    let height: Int
    /** The part of that picture that isn't left as it was, and its RGBA pixels (alpha 255). */
    let rect: PixelRect
    let mul: [UInt8]
    let add: [UInt8]

    /** Long side of the picture a frame is drawn for, and a stamp, which is small and so may be finer. */
    private static let frameSide = 2560
    private static let stampSide = 4096

    init(_ key: Key) {
        self.key = key
        let side = key.imprint.kind == .dateStamp ? Self.stampSide : Self.frameSide
        let scale = min(1, Double(side) / Double(max(key.width, key.height, 1)))
        let w = max(1, Int((Double(key.width) * scale).rounded())), h = max(1, Int((Double(key.height) * scale).rounded()))
        width = w
        height = h
        let step = 64
        var black = [UInt16](repeating: 0, count: w * step * 3), white = black
        var scratch: [UInt16] = []
        // Rows from the first one that isn't left alone, whole; cut to the changed columns at the end.
        var first: Int?
        var last = 0, left = w, right = 0
        var mul: [UInt8] = [], add: [UInt8] = []
        for y in stride(from: 0, to: h, by: step) {
            let rows = min(step, h - y)
            black.withUnsafeMutableBufferPointer { b in
                b.update(repeating: 0)
                key.imprint.draw(b.baseAddress!, width: w, height: h, y: y, rows: rows, monochrome: key.monochrome, scratch: &scratch)
            }
            white.withUnsafeMutableBufferPointer { b in
                b.update(repeating: 65535)
                key.imprint.draw(b.baseAddress!, width: w, height: h, y: y, rows: rows, monochrome: key.monochrome, scratch: &scratch)
            }
            for r in 0..<rows {
                var changed = false
                for x in 0..<w {
                    let i = (r * w + x) * 3
                    if black[i] != 0 || black[i + 1] != 0 || black[i + 2] != 0 || white[i] != 65535 || white[i + 1] != 65535 || white[i + 2] != 65535 {
                        changed = true
                        left = min(left, x)
                        right = max(right, x + 1)
                    }
                }
                if changed {
                    if first == nil { first = y + r }
                    last = y + r + 1
                }
                guard first != nil else { continue }
                for x in 0..<w {
                    let i = (r * w + x) * 3
                    for c in 0..<3 {
                        mul.append(Exporter.to8(white[i + c] - min(black[i + c], white[i + c])))
                        add.append(Exporter.to8(black[i + c]))
                    }
                    mul.append(255)
                    add.append(255)
                }
            }
        }
        guard let first, right > left else {
            rect = PixelRect(x: 0, y: 0, width: 0, height: 0)
            self.mul = []
            self.add = []
            return
        }
        let part = PixelRect(x: left, y: first, width: right - left, height: last - first)
        rect = part
        func cut(_ px: [UInt8]) -> [UInt8] {
            if part.width == w { return Array(px.prefix(part.height * w * 4)) }
            var out: [UInt8] = []
            out.reserveCapacity(part.width * part.height * 4)
            for r in 0..<part.height { out += px[((r * w + left) * 4)..<((r * w + right) * 4)] }
            return out
        }
        self.mul = cut(mul)
        self.add = cut(add)
    }

    // MARK: - Kept

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: ImprintOverlay?

    /** The last one is kept: a photo's gallery picture has the overlay its preview had. Blocks while it is made. */
    static func of(_ key: Key) -> ImprintOverlay {
        if let known = lock.withLock({ kept }), known.key == key { return known }
        let made = ImprintOverlay(key)
        lock.withLock { kept = made }
        return made
    }

    // MARK: - On a small picture

    /** Lays it over [samples], a [w] x [h] copy (16-bit RGBA) of the whole picture. */
    func lay(over samples: UnsafeMutablePointer<UInt16>, _ w: Int, _ h: Int) {
        guard !mul.isEmpty else { return }
        let sx = Double(width) / Double(w), sy = Double(height) / Double(h)
        /** The overlay's pixels under pixel [i] of the copy. */
        func under(_ i: Int, _ s: Double, _ limit: Int) -> Range<Int> {
            let from = min(Int(Double(i) * s), limit - 1)
            return from..<min(max(from + 1, Int(Double(i + 1) * s)), limit)
        }
        for y in max(0, Int(Double(rect.y) / sy))..<min(h, Int(Double(rect.y + rect.height) / sy) + 1) {
            let rows = under(y, sy, height)
            for x in max(0, Int(Double(rect.x) / sx))..<min(w, Int(Double(rect.x + rect.width) / sx) + 1) {
                let cols = under(x, sx, width)
                var m = (0, 0, 0), a = (0, 0, 0), n = 0
                for v in rows where v >= rect.y && v < rect.y + rect.height {
                    for u in cols where u >= rect.x && u < rect.x + rect.width {
                        let i = ((v - rect.y) * rect.width + u - rect.x) * 4
                        m = (m.0 + Int(mul[i]), m.1 + Int(mul[i + 1]), m.2 + Int(mul[i + 2]))
                        a = (a.0 + Int(add[i]), a.1 + Int(add[i + 1]), a.2 + Int(add[i + 2]))
                        n += 1
                    }
                }
                let all = rows.count * cols.count, rest = (all - n) * 255
                let o = (y * w + x) * 4
                func put(_ c: Int, _ m: Int, _ a: Int) {
                    let v = (Float(samples[o + c]) * Float(m + rest) + Float(a) * 65535) / Float(all * 255)
                    samples[o + c] = UInt16(min(max(v.rounded(), 0), 65535))
                }
                put(0, m.0, a.0)
                put(1, m.1, a.1)
                put(2, m.2, a.2)
            }
        }
    }
}
