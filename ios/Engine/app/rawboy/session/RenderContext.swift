import Foundation
import ImageIO

/**
 * How a photo's file is decoded and rendered besides its DevelopParams: what RawBoy Camera does to its own raws at the
 * shot (exact black, colourless deep shadows, its grain, local tone) and Pro, Auto and Desktop don't. Kept with the
 * photo's edits, so that it opens later as it was saved. The defaults are what every other app renders with.
 */
public struct RenderContext: Codable, Equatable, Sendable {
    /** RawImage.open's black handling for Bayer DNGs. */
    public var exactBlack = false
    public var blackPedestal: Float = 0
    /** RawImage.desaturateShadows' range in noise sigmas; high 0 = not run. */
    public var shadowGreyLow: Float = 0
    public var shadowGreyHigh: Float = 0
    /** EV the saved DNG's BaselineExposure was raised by after the shot was developed (DR): taken off again on opening. */
    public var addedBaselineEv: Float = 0
    /** ShaderParams.from's grain factors. */
    public var grainSizeScale: Float = 1
    public var grainStrength: Float = 1
    /** LocalToneMap.build's strength; 0 = off. */
    public var localTone: Float = 0

    public init() {}

    /** The file's pixels depend on these; the rest only changes how they are developed. */
    var decodeKey: String { "\(exactBlack)|\(blackPedestal)|\(shadowGreyLow)|\(shadowGreyHigh)|\(addedBaselineEv)" }

    /** Decodes [url] as this context asks. Blocking. */
    public func open(_ url: URL) throws -> RawImage {
        let image: RawImage
        if addedBaselineEv != 0 {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let plain = try DngTags.shiftedBaseline(data, by: -addedBaselineEv)
                ?? DngPreview.rewrite(dng: data, baselineExposureDelta: -addedBaselineEv) ?? data
            image = try RawImage.open(data: plain, exactBlack: exactBlack, blackPedestal: blackPedestal)
        } else {
            image = try RawImage.open(url: url, exactBlack: exactBlack, blackPedestal: blackPedestal)
        }
        if shadowGreyHigh > 0, !image.displayReferred { image.desaturateShadows(low: shadowGreyLow, high: shadowGreyHigh) }
        return image
    }
}

/** The few tags of a DNG the photo editor reads or changes itself, where the DNG SDK would encode the raw again. */
public enum DngTags {
    /** Whether the file is a DNG whose raw is already demosaiced (Linear Raw: ProRAW, burst merges of other cameras). */
    public static func isLinearRaw(_ file: Data) -> Bool {
        guard let dng = Tiff(file) else { return false }
        return dng.directories.contains { dng.value(262, in: $0) == 34892 }
    }

    /** Whether the DNG's raw is stored as JPEG XL (DNG 1.7), as RawBoy Camera compresses it. */
    public static func isJxlRaw(_ file: Data) -> Bool {
        guard let dng = Tiff(file) else { return false }
        return dng.directories.contains { [32803, 34892].contains(dng.value(262, in: $0) ?? 0) && dng.value(259, in: $0) == 52546 }
    }

    /** [file] with its BaselineExposure moved by [ev] in place; nil when IFD0 has no such tag. */
    static func shiftedBaseline(_ file: Data, by ev: Float) -> Data? {
        guard let dng = Tiff(file), let entry = dng.entry(50730, in: dng.first), dng.u(entry + 2, 2) == 10,
              let at = dng.u(entry + 8, 4), let n = dng.u(at, 4), let d = dng.u(at + 4, 4) else { return nil }
        let num = Double(Int32(truncatingIfNeeded: n)), den = Double(Int32(truncatingIfNeeded: d))
        guard den != 0 else { return nil }
        var out = file
        func put(_ v: Int32, _ at: Int) {
            withUnsafeBytes(of: dng.little ? v.littleEndian : v.bigEndian) {
                out.replaceSubrange((out.startIndex + at)..<(out.startIndex + at + 4), with: $0)
            }
        }
        put(Int32(((num / den + Double(ev)) * 10000).rounded()), at)
        put(10000, at + 4)
        return out
    }

    /**
     * The app's own block in a DNG: one private tag of IFD0, which other apps skip. The number is outside of those in use; what is in
     * the block says whose it is.
     */
    private static let appTag = 55221

    /** The app's block in [file]; nil when there is none. */
    public static func appData(_ file: URL) -> Data? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let dng = Tiff(data), let entry = dng.entry(appTag, in: dng.first),
              dng.u(entry + 2, 2) == 7, let count = dng.u(entry + 4, 4), let at = dng.u(entry + 8, 4), count > 4, count <= maxAppData,
              at + count <= data.count else { return nil }
        return data.subdata(in: (data.startIndex + at)..<(data.startIndex + at + count))
    }

    private static let maxAppData = 4_000_000

    /**
     * Puts [block] into the DNG [file]: the block and a copy of IFD0 that has it go to the end, and the header points at that copy.
     * Nothing that was in the file moves or changes, the raw least of all. It is done to a copy, which takes the file's place in one
     * step and only once it was read back: whatever goes wrong before (a full disk, a crash), [file] is as it was. False: it isn't a DNG
     * this can be done to, or the copy didn't read back right. [written]: tests damage the copy there.
     */
    public static func setAppData(_ block: Data, in file: URL) throws -> Bool { try setAppData(block, in: file) { _ in } }

    static func setAppData(_ block: Data, in file: URL, written: (URL) throws -> Void) throws -> Bool {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        // A depth map is found from the file's end.
        guard block.count > 4, block.count <= maxAppData, let dng = Tiff(data), dng.entry(50706, in: dng.first) != nil,
              let count = dng.u(dng.first, 2), let next = dng.u(dng.first + 2 + count * 12, 4), !data.suffix(4).elementsEqual("RBDP".utf8),
              data.count + block.count + count * 12 + 64 < Int(UInt32.max) else { return false }
        func bytes(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * (dng.little ? $0 : n - 1 - $0))) } }
        let start = data.count + data.count % 2
        var end = Data(count: start - data.count)
        end.append(block)
        if end.count % 2 != data.count % 2 { end.append(0) }
        let ifd = data.count + end.count
        var entries = (0..<count).map { i -> (tag: Int, bytes: Data) in
            let at = data.startIndex + dng.first + 2 + i * 12
            return (dng.u(dng.first + 2 + i * 12, 2) ?? 0, data.subdata(in: at..<(at + 12)))
        }.filter { $0.tag != appTag }
        // Tags go up, and a reader may rely on that.
        entries.insert((appTag, Data(bytes(appTag, 2) + bytes(7, 2) + bytes(block.count, 4) + bytes(start, 4))),
                       at: entries.firstIndex { $0.tag > appTag } ?? entries.count)
        end.append(contentsOf: bytes(entries.count, 2))
        for e in entries { end.append(e.bytes) }
        end.append(contentsOf: bytes(next, 4))
        // Not beside the file: what a crash leaves there would be taken for a shot. On the same disk, so it is a clone, not 75 MB more.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("rb-dng-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: file, to: copy)
        let handle = try FileHandle(forUpdating: copy)
        do {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: end)
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: Data(bytes(ifd, 4)))
            try handle.synchronize()
        }
        try written(copy)
        guard try isSame(copy, as: data, with: block, ifd: ifd, end: end) else { return false }
        guard rename(copy.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return true
    }

    /** Whether [copy] is all of [data] but for where its first IFD is, then [end], and opens as the original does. */
    private static func isSame(_ copy: URL, as data: Data, with block: Data, ifd: Int, end: Data) throws -> Bool {
        let new = try Data(contentsOf: copy, options: .mappedIfSafe)
        guard new.count == data.count + end.count, new.prefix(4) == data.prefix(4), Tiff(new)?.first == ifd,
              new.dropFirst(8).prefix(data.count - 8) == data.dropFirst(8), new.suffix(end.count) == end, appData(copy) == block else { return false }
        func pictures(_ d: Data) -> Int { CGImageSourceCreateWithData(d as CFData, nil).map(CGImageSourceGetCount) ?? 0 }
        return pictures(new) == pictures(data)
    }

    /** A TIFF's directories, read in place; every read is bounds-checked (the file may be cut short). */
    private struct Tiff {
        let data: Data
        let little: Bool
        private(set) var first = 0

        init?(_ data: Data) {
            guard data.count > 8 else { return nil }
            let a = data[data.startIndex], b = data[data.startIndex + 1]
            guard a == b, a == 0x49 || a == 0x4D else { return nil }
            self.data = data
            little = a == 0x49
            guard u(2, 2) == 42, let ifd = u(4, 4) else { return nil }
            first = ifd
        }

        func u(_ at: Int, _ bytes: Int) -> Int? {
            guard at >= 0, at + bytes <= data.count else { return nil }
            return (0..<bytes).reduce(0) { $0 << 8 | Int(data[data.startIndex + at + (little ? bytes - 1 - $1 : $1)]) }
        }

        /** Where [tag]'s 12 bytes are. */
        func entry(_ tag: Int, in ifd: Int) -> Int? {
            guard let count = u(ifd, 2) else { return nil }
            return (0..<count).map { ifd + 2 + $0 * 12 }.first { u($0, 2) == tag }
        }

        /** A single SHORT or LONG. */
        func value(_ tag: Int, in ifd: Int) -> Int? {
            guard let e = entry(tag, in: ifd), let type = u(e + 2, 2) else { return nil }
            return u(e + 8, type == 3 ? 2 : 4)
        }

        /** IFD0 and its SubIFDs. */
        var directories: [Int] {
            guard let e = entry(330, in: first), let count = u(e + 4, 4), count > 0, count < 64 else { return [first] }
            if count == 1 { return [first, u(e + 8, 4) ?? first] }
            guard let at = u(e + 8, 4) else { return [first] }
            return [first] + (0..<count).compactMap { u(at + $0 * 4, 4) }
        }
    }
}
