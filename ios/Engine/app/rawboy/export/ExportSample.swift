import Foundation

/**
 * Part of a finished picture, from Exporter.sample: enough to say what its file will weigh in any format and quality, by
 * writing that part with the same encoders. The picture's size and colour are fixed; other ones need another sample.
 */
public struct ExportSample: Sendable {
    /** The whole picture's size. */
    public let width: Int
    public let height: Int
    let size: (Int, Int)
    let pixels: [UInt16]
    let p3: Bool
    let metadata: PhotoMetadata

    /** What the whole file will weigh, about. Blocking: writes a small file into the temporary folder. */
    public func bytes(_ settings: ExportSettings) throws -> Int {
        let url = ProcessScratch.temporary.appendingPathComponent("rb-size-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Exporter.encode(to: url, size, settings, metadata: metadata, p3: p3) { consume in
            // Bands, as an export hands them over.
            let step = 256
            var band = [UInt16](repeating: 0, count: size.0 * step * 3)
            for y in stride(from: 0, to: size.1, by: step) {
                let rows = min(step, size.1 - y), n = size.0 * 3
                try band.withUnsafeMutableBufferPointer { b in
                    _ = b.update(fromContentsOf: pixels[(y * n)..<((y + rows) * n)])
                    try consume(y, rows, b.baseAddress!)
                }
            }
        }
        let written = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return Int(Double(written) * Double(width * height) / Double(size.0 * size.1))
    }
}

/**
 * Keeps evenly spread tiles of the rows that stream by and lays them side by side: each row of tiles is cut into equal parts and
 * gives one tile of each, at a place that moves from row to row, so no part of the picture is left out. Tiles are whole coding
 * blocks of every encoder here, so their seams cost next to nothing.
 */
final class ExportSampler {
    private static let tile = 128
    private let width: Int
    private let height: Int
    private let size: (Int, Int)
    /** For each row of tiles, the picture's columns its tiles start at. nil: the whole picture. */
    private let columns: [[Int]]?
    private var pixels: [UInt16]
    /** Of the export's own tiles, every how many of a row are read, one further along in each next row; 1: all. */
    private let every: Int

    /** [tile]: the size of the tiles the rows are made of, whole multiples of this one's, where those nobody reads needn't be made. */
    init(width: Int, height: Int, budget: Int, tile made: (width: Int, height: Int)? = nil) {
        self.width = width
        self.height = height
        let tile = Self.tile
        let every = (width * height + budget - 1) / budget
        let across = width / tile, down = height / tile
        if every <= 1 || across == 0 || down == 0 {
            columns = nil
            size = (width, height)
            self.every = 1
        } else {
            let count = max(1, across / every)
            /** The columns of a row of tiles there are to choose from, when only one in [n] of the export's tiles is made. */
            func there(_ n: Int, _ y: Int) -> [Int] {
                guard n > 1, let made else { return Array(0..<across) }
                return (0..<across).filter { Self.isRead($0 * tile / made.width, y * tile / made.height, n) }
            }
            let skip = made == nil ? 1 : [3, 2].first { n in (0..<n).allSatisfy { there(n, $0 * (made?.height ?? 0) / tile).count >= count } } ?? 1
            columns = (0..<down).map { y in
                let place = (Double(y) * 0.618034).truncatingRemainder(dividingBy: 1), choice = there(skip, y)
                let part = Double(choice.count) / Double(count)
                return (0..<count).map { choice[min(choice.count - 1, Int((Double($0) + place) * part))] * tile }
            }
            self.every = skip
            size = (count * tile, down * tile)
        }
        pixels = [UInt16](repeating: 0, count: size.0 * size.1 * 3)
    }

    private static func isRead(_ column: Int, _ row: Int, _ every: Int) -> Bool { (column + row) % every == 0 }

    /** Whether anything is read of the export's tile at [column] and [row]. */
    func reads(_ column: Int, _ row: Int) -> Bool { Self.isRead(column, row, every) }

    func take(_ y: Int, _ rows: Int, _ band: UnsafeMutablePointer<UInt16>) {
        let tile = Self.tile
        pixels.withUnsafeMutableBufferPointer { out in
            for r in 0..<rows where y + r < size.1 {
                let from = band + r * width * 3, to = out.baseAddress! + (y + r) * size.0 * 3
                guard let columns else {
                    to.update(from: from, count: width * 3)
                    continue
                }
                for (i, x) in columns[(y + r) / tile].enumerated() { (to + i * tile * 3).update(from: from + x * 3, count: tile * 3) }
            }
        }
    }

    func sample(p3: Bool, metadata: PhotoMetadata) -> ExportSample {
        ExportSample(width: width, height: height, size: size, pixels: pixels, p3: p3, metadata: metadata)
    }
}
