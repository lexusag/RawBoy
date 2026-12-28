import Foundation

/**
 * SentencePiece's BPE tokenizer for the music model's text encoder, from its serialised model, giving the same ids as the
 * library: no normalisation but spaces written as "▁", user-defined pieces taken whole (the longest first), the pair whose
 * joined piece scores highest merged first (the leftmost of equals), and a character with no piece spelled out in bytes.
 * Text is compared by its bytes, never by Swift's canonical equivalence.
 */
struct VideoMusicTokenizer {
    private typealias Bytes = [UInt8]

    private struct Piece {
        let score: Float
        let type: Int
    }

    private enum Kind { static let normal = 1, unknown = 2, control = 3, userDefined = 4, unused = 5, byte = 6 }

    private var ids: [Bytes: Int] = [:]
    private var pieces: [Piece] = []
    private var userDefined: [UInt8: [Bytes]] = [:]
    private var unknown = 0

    init(model: Data) throws {
        var bpe = false
        var id = 0
        ids.reserveCapacity(256_000)
        pieces.reserveCapacity(256_000)
        try Self.fields(model[...]) { field, value, bytes in
            if field == 1 {
                var text = Bytes(), score: Float = 0, type = Kind.normal
                try Self.fields(bytes) { f, v, b in
                    if f == 1 { text = Bytes(b) } else if f == 2 { score = Float(bitPattern: UInt32(truncatingIfNeeded: v)) } else if f == 3 { type = Int(v) }
                }
                ids[text] = id
                pieces.append(Piece(score: score, type: type))
                if type == Kind.unknown { unknown = id }
                if type == Kind.userDefined, let first = text.first { userDefined[first, default: []].append(text) }
                id += 1
            } else if field == 2 {
                try Self.fields(bytes) { f, v, _ in if f == 3 { bpe = v == 2 } }
            }
        }
        guard bpe, !pieces.isEmpty else { throw VideoMusicFailure(message: "Model file damaged: its tokenizer is not the expected one.") }
        for (first, list) in userDefined { userDefined[first] = list.sorted { $0.count > $1.count } }
    }

    /** The ids of [text], without beginning or end marks. */
    func encode(_ text: String) -> [Int] {
        var normal = Bytes()
        for b in text.utf8 {
            if b == 0x20 { normal += [0xE2, 0x96, 0x81] } else { normal.append(b) }
        }
        var symbols: [(text: Bytes, whole: Bool)] = []
        var i = 0
        while i < normal.count {
            if let match = userDefined[normal[i]]?.first(where: { normal[i...].starts(with: $0) }) {
                symbols.append((match, true))
                i += match.count
            } else {
                let lead = normal[i]
                let width = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
                symbols.append((Bytes(normal[i..<min(normal.count, i + width)]), false))
                i += width
            }
        }
        merge(&symbols)
        var out: [Int] = []
        for s in symbols {
            if let id = ids[s.text], pieces[id].type != Kind.unused {
                out.append(id)
            } else {
                for b in s.text {
                    let name = Bytes(String(format: "<0x%02X>", b).utf8)
                    out.append(ids[name] ?? unknown)
                }
            }
        }
        return out
    }

    /** The score of the piece [a] and [b] make, nil when they make none. */
    private func score(_ a: (text: Bytes, whole: Bool), _ b: (text: Bytes, whole: Bool)) -> Float? {
        guard !a.whole, !b.whole, let id = ids[a.text + b.text], id != unknown else { return nil }
        return pieces[id].score
    }

    private func merge(_ symbols: inout [(text: Bytes, whole: Bool)]) {
        // A prompt is a line or two: looking through every pair each time is quick enough.
        var scores: [Float?] = symbols.indices.dropLast().map { score(symbols[$0], symbols[$0 + 1]) }
        while true {
            var best: (at: Int, score: Float)?
            for (i, s) in scores.enumerated() {
                if let s, best.map({ s > $0.score }) ?? true { best = (i, s) }
            }
            guard let at = best?.at else { return }
            symbols[at] = (symbols[at].text + symbols[at + 1].text, false)
            symbols.remove(at: at + 1)
            scores.remove(at: at)
            if at > 0 { scores[at - 1] = score(symbols[at - 1], symbols[at]) }
            if at < scores.count { scores[at] = score(symbols[at], symbols[at + 1]) }
        }
    }

    /** Each field of a protocol buffer message: its number, its number value, its bytes. */
    private static func fields(_ d: Data.SubSequence, _ each: (Int, UInt64, Data.SubSequence) throws -> Void) throws {
        var i = d.startIndex
        let damaged = VideoMusicFailure(message: "Model file damaged: its tokenizer is cut short.")
        func varint() throws -> UInt64 {
            var v: UInt64 = 0, shift = 0
            while i < d.endIndex, shift < 64 {
                let b = d[i]
                i += 1
                v |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return v }
                shift += 7
            }
            throw damaged
        }
        while i < d.endIndex {
            let key = try varint()
            var value: UInt64 = 0
            var bytes = d[i..<i]
            switch key & 7 {
            case 0: value = try varint()
            case 1, 5:
                let width = key & 7 == 1 ? 8 : 4
                guard d.endIndex - i >= width else { throw damaged }
                for k in 0..<width { value |= UInt64(d[i + k]) << (8 * k) }
                i += width
            case 2:
                let length = try varint()
                guard length <= UInt64(d.endIndex - i) else { throw damaged }
                bytes = d[i..<i + Int(length)]
                i += Int(length)
            default: throw damaged
            }
            try each(Int(key >> 3), value, bytes)
        }
    }
}
