import Foundation

/**
 * Stores a RAW series' frame (Bayer or ProRAW) as lossy JPEG XL in its own place, once the series is over. The original goes only when the
 * compressed file was written, read back, decoded and found to hold the same picture, and the two change
 * places in one step: whatever stops it (a kill, a full disk, no memory), the frame is the original or the checked copy.
 */
public enum FrameCompress {
    public enum Outcome: Equatable, Sendable {
        /** Replaced: [saved] bytes fewer. */
        case compressed(saved: Int)
        /** Compressed already. */
        case done
        /** Stays as it is: no smaller, not a file this is done to, or the copy didn't show the same picture. */
        case kept
    }

    /** One of the two couldn't be decoded for the comparison: too little memory just then, or a file nothing here reads. */
    struct Unreadable: LocalizedError {
        var errorDescription: String? { "couldn't be decoded to compare" }
    }

    /**
     * [temporary]: a name on the frame's own disk, outside the frames' folder; what is there is removed. [proceed] is asked
     * right before the original goes: false throws CancellationError, and the frame is as it was. Throws as well when the
     * encoder or a decode fails, the disk can't take the file or the frame is gone: another time may go better. Blocking.
     */
    public static func compress(_ frame: URL, temporary: URL, proceed: () -> Bool = { true }) throws -> Outcome {
        try compress(frame, temporary: temporary, proceed: proceed, written: { _ in })
    }

    /** [written]: tests damage the copy there, or stop before the swap. */
    static func compress(_ frame: URL, temporary: URL, proceed: () -> Bool = { true }, written: (URL) throws -> Void) throws -> Outcome {
        let original = try Data(contentsOf: frame, options: .mappedIfSafe)
        if DngTags.isJxlRaw(original) { return .done }
        guard let small = try DngPreview.rewrite(dng: original, compress: true, priority: .utility),
              small.count < original.count else { return .kept }
        try? FileManager.default.removeItem(at: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            defer { try? handle.close() }
            try handle.write(contentsOf: small)
            // To the storage itself, not only out of the app: the original is deleted next.
            if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
        }
        try written(temporary)
        let back = try Data(contentsOf: temporary, options: .mappedIfSafe)
        guard back == small, try samePicture(original, back) else { return .kept }
        guard proceed() else { throw CancellationError() }
        // Only where the frame still is: a series deleted meanwhile doesn't come back.
        guard renamex_np(temporary.path, frame.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return .compressed(saved: original.count - small.count)
    }

    /**
     * Whether [b] holds [a]'s picture, by the means of small blocks: lossy noise averages out there, while a broken decode,
     * another level or shadows cut at black don't. A Bayer raw is read as the sensor's samples (64 x 64 blocks at each of
     * the colour filter's four sites), a demosaiced one (ProRAW) as RawBoy Camera opens it, with each channel's mean over
     * the whole picture held closer as well: in a dark one, what is little for a block is much for its shadows. Throws when
     * one of them can't be decoded.
     */
    static func samePicture(_ a: Data, _ b: Data) throws -> Bool {
        if DngTags.isLinearRaw(a) { return try sameDecoded(a, b) }
        let buffers = MetalPool()
        guard let x = blockMeans(a, buffers), let y = blockMeans(b, buffers) else { throw Unreadable() }
        guard x.width == y.width, x.height == y.height else { return false }
        return zip(x.means, y.means).allSatisfy { abs($0 - $1) <= 0.0006 + 0.02 * abs($0) }
    }

    /** Both decoded in full, one after the other: size, white, clip level and the means of blocks of about 64 x 64 pixels. */
    private static func sameDecoded(_ a: Data, _ b: Data) throws -> Bool {
        guard let x = decoded(a), let y = decoded(b) else { throw Unreadable() }
        guard x.width == y.width, x.height == y.height, x.means.count == y.means.count,
              zip(x.white, y.white).allSatisfy({ abs($0 - $1) < 0.001 }),
              abs(x.clip - y.clip) <= 0.02 * x.clip else { return false }
        for c in 0..<3 {
            let whole = { (means: [Float]) in stride(from: c, to: means.count, by: 3).reduce(0.0) { $0 + Double(means[$1]) } * 3 / Double(means.count) }
            let (from, to) = (whole(x.means), whole(y.means))
            guard abs(from - to) <= 0.00005 + 0.01 * abs(from) else { return false }
        }
        return zip(x.means, y.means).allSatisfy { abs($0 - $1) <= 0.0006 + 0.02 * abs($0) }
    }

    static func decoded(_ data: Data) -> (width: Int, height: Int, white: [Double], clip: Float, means: [Float])? {
        guard let image = try? RawImage.open(data: data, exactBlack: true, blackPedestal: -1, priority: .utility) else { return nil }
        defer { image.close() }
        let preview = image.createPreview(maxDimension: 1024)
        let block = 16, across = preview.width / block, down = preview.height / block
        guard across > 0, down > 0 else { return nil }
        var means = [Float](repeating: 0, count: across * down * 3)
        preview.pixels.withUnsafeBufferPointer { pixels in
            for y in 0..<(down * block) {
                for x in 0..<(across * block) {
                    for c in 0..<3 { means[((y / block) * across + x / block) * 3 + c] += Float(Float16(bitPattern: pixels[(y * preview.width + x) * 3 + c])) }
                }
            }
        }
        return (image.width, image.height, image.asShotWhite, image.clipLevel, means.map { $0 / Float(block * block) })
    }

    /** Samples as fractions of the white balanced range, over the visible area. */
    private static func blockMeans(_ data: Data, _ buffers: MetalPool) -> (width: Int, height: Int, means: [Float])? {
        guard let frame = MosaicFrame(data, exactBlack: true, blackPedestal: -1, buffers: buffers, priority: .utility) else { return nil }
        defer { frame.image.close() }
        let info = frame.info
        let width = Int(info.width), height = Int(info.height), block = 64
        let across = width / block, down = height / block
        guard across > 0, down > 0 else { return nil }
        let black = [info.black.0, info.black.1, info.black.2], gain = [info.gain.0, info.gain.1, info.gain.2]
        let colour = [info.colour.0, info.colour.1, info.colour.2, info.colour.3].map { min(2, max(0, Int($0))) }
        let samples = frame.samples.contents().assumingMemoryBound(to: UInt16.self)
        var sums = [Float](repeating: 0, count: across * down * 4)
        sums.withUnsafeMutableBufferPointer { sums in
            for y in 0..<(down * block) {
                let row = samples + (Int(info.top) + y) * frame.stride + Int(info.left)
                for side in 0..<2 {
                    let site = (y & 1) * 2 + side
                    let c = colour[site], zero = black[c], scale = gain[c]
                    for bx in 0..<across {
                        var sum: Int = 0
                        var x = bx * block + side
                        while x < (bx + 1) * block {
                            sum += Int(row[x])
                            x += 2
                        }
                        sums[((y / block) * across + bx) * 4 + site] += (Float(sum) - zero * Float(block / 2)) * scale
                    }
                }
            }
        }
        let each = Float(block * block / 4)
        return (width, height, sums.map { $0 / each })
    }
}
