import CoreGraphics
import CoreVideo

/**
 * The pure rules of depth (the iPhone's LiDAR) in tap-to-track, here with TrackPixels for the same reason: its pixel
 * loops are too slow in the app's unoptimised Debug build. Without depth, or where it is invalid, every rule here
 * leaves tracking exactly as it is without it.
 */

/** A depth picture in metres of the whole picture, upright as the viewfinder shows it, row 0 = top. */
public struct SceneDepth: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let metres: [Float]

    /** What LiDAR reads: nearer it can't, farther is noise. */
    public static let range: ClosedRange<Float> = 0.1...6

    public init(width: Int, height: Int, metres: [Float]) {
        self.width = width
        self.height = height
        self.metres = metres
    }

    public static func valid(_ z: Float) -> Bool { z.isFinite && range.contains(z) }

    /**
     * A DepthFloat32 buffer upright: `rotation` clockwise quarter turns and `mirror` as TrackPixels.grey turns the
     * video's frames, so a point of the picture is the same point here. Nil for another format.
     */
    public static func upright(_ buffer: CVPixelBuffer, rotation: Int, mirror: Bool) -> SceneDepth? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var values = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w { values[y * w + x] = base.load(fromByteOffset: y * stride + x * 4, as: Float.self) }
        }
        return turned(values, width: w, height: h, rotation: rotation, mirror: mirror)
    }

    /** A width x height buffer of values turned upright: rotation 1 takes (v, 1 - u), 2 (1 - u, 1 - v), 3 (1 - v, u). */
    public static func turned(_ values: [Float], width: Int, height: Int, rotation: Int, mirror: Bool) -> SceneDepth {
        let k = ((rotation % 4) + 4) % 4
        let w = k % 2 == 1 ? height : width
        let h = k % 2 == 1 ? width : height
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let u = mirror ? w - 1 - x : x
                let (bx, by): (Int, Int) = switch k {
                case 1: (y, height - 1 - u)
                case 2: (width - 1 - u, height - 1 - y)
                case 3: (width - 1 - y, u)
                default: (u, y)
                }
                out[y * w + x] = values[by * width + bx]
            }
        }
        return SceneDepth(width: w, height: h, metres: out)
    }

    /** The value at a point of the picture (0...1), invalid or not. */
    func value(_ p: CGPoint) -> Float {
        let x = min(max(Int(p.x * CGFloat(width)), 0), width - 1)
        let y = min(max(Int(p.y * CGFloat(height)), 0), height - 1)
        return metres[y * width + x]
    }

    /**
     * The distance of what is at `point` (0...1): the nearer side (30th percentile) of a 5 x 5 window, since what is
     * tapped or followed stands in front of what is around it. Nil when the point is off the picture or less than half
     * of the window reads.
     */
    public func near(_ point: CGPoint) -> Float? {
        guard width > 0, height > 0, (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let cx = min(Int(point.x * CGFloat(width)), width - 1), cy = min(Int(point.y * CGFloat(height)), height - 1)
        var found: [Float] = []
        var total = 0
        for y in max(0, cy - 2)...min(height - 1, cy + 2) {
            for x in max(0, cx - 2)...min(width - 1, cx + 2) {
                total += 1
                let z = metres[y * width + x]
                if Self.valid(z) { found.append(z) }
            }
        }
        guard found.count * 2 >= total else { return nil }
        found.sort()
        return found[found.count * 3 / 10]
    }

    /** The largest depth step between neighbouring cells of one surface, at `distance`. */
    static func step(_ distance: Float) -> Float { max(0.015, 0.025 * distance) }

    /** The fewest mask cells a cut may leave, and the share of the mask's part at the tap it must take off. */
    static let leastCells = 12
    static let leastCut = 0.1

    /**
     * A mask (width x height bits over `place` of the picture, shares of it) cut by depth: the part under `point` (the
     * mask's own shares) that hangs together in depth, so a thing in front of another loses what is behind it even
     * where the mask joined them. A slanted surface changes little from cell to cell and stays whole. The bits come
     * back unchanged when depth doesn't read, or the cut would leave next to nothing or take off next to nothing.
     */
    public func cut(_ bits: [Bool], width w: Int, height h: Int, over place: CGRect, at point: CGPoint) -> [Bool] {
        guard w > 0, h > 0, bits.count >= w * h else { return bits }
        func inPicture(_ x: Int, _ y: Int) -> CGPoint {
            CGPoint(x: place.minX + (CGFloat(x) + 0.5) / CGFloat(w) * place.width,
                    y: place.minY + (CGFloat(y) + 0.5) / CGFloat(h) * place.height)
        }
        let tap = CGPoint(x: place.minX + point.x * place.width, y: place.minY + point.y * place.height)
        guard let d = near(tap) else { return bits }
        var z = [Float](repeating: .nan, count: w * h)
        var on = 0, read = 0
        for y in 0..<h {
            for x in 0..<w where bits[y * w + x] {
                on += 1
                let v = value(inPicture(x, y))
                if Self.valid(v) {
                    z[y * w + x] = v
                    read += 1
                }
            }
        }
        // Holes (glass, black gloss) would cut a whole object to pieces.
        guard read * 10 >= on * 7 else { return bits }
        // The mask's cell nearest the tap that is at the tapped distance (ObjectShape.find's slack).
        let px = min(max(Int(point.x * CGFloat(w)), 0), w - 1), py = min(max(Int(point.y * CGFloat(h)), 0), h - 1)
        let slack = max(1, min(w, h) / 32)
        let tolerance = max(0.04, 0.06 * d)
        var seed: Int?
        var closest = Int.max
        for y in max(0, py - slack)...min(h - 1, py + slack) {
            for x in max(0, px - slack)...min(w - 1, px + slack) {
                let i = y * w + x
                guard bits[i], abs(z[i] - d) <= tolerance else { continue }
                let away = (x - px) * (x - px) + (y - py) * (y - py)
                if away < closest {
                    closest = away
                    seed = i
                }
            }
        }
        guard let seed else { return bits }
        let step = Self.step(d)
        let part = Self.grow(from: seed, width: w, height: h) { _, to in bits[to] }
        let surface = Self.grow(from: seed, width: w, height: h) { from, to in bits[to] && abs(z[to] - z[from]) <= step }
        guard surface.count >= Self.leastCells,
              Double(part.count - surface.count) >= Self.leastCut * Double(part.count) else { return bits }
        var out = [Bool](repeating: false, count: w * h)
        for i in surface { out[i] = true }
        return out
    }

    /** The farthest a thing is found by depth alone, and the most of the picture its box may take. */
    static let regionRange: Float = 3
    static let regionArea: CGFloat = 0.35

    /**
     * The thing at `point` by depth alone, when no mask has it: the cells around it that hang together in depth and
     * stay near its distance. Nil when that isn't a thing standing out: too far, too small, or much of the picture (a
     * wall, a table seen from above).
     */
    public func region(at point: CGPoint) -> ObjectShape? {
        guard let d = near(point), d <= Self.regionRange else { return nil }
        let band = max(0.04, 0.08 * d)
        let step = Self.step(d)
        let px = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let py = min(max(Int(point.y * CGFloat(height)), 0), height - 1)
        var seed: Int?
        var closest = Int.max
        for y in max(0, py - 2)...min(height - 1, py + 2) {
            for x in max(0, px - 2)...min(width - 1, px + 2) where abs(metres[y * width + x] - d) <= band / 2 {
                let away = (x - px) * (x - px) + (y - py) * (y - py)
                if away < closest {
                    closest = away
                    seed = y * width + x
                }
            }
        }
        guard let seed else { return nil }
        let surface = Self.grow(from: seed, width: width, height: height) { from, to in
            abs(metres[to] - d) <= band && abs(metres[to] - metres[from]) <= step
        }
        guard surface.count >= Self.leastCells else { return nil }
        var bits = [Bool](repeating: false, count: width * height)
        for i in surface { bits[i] = true }
        guard let shape = ObjectShape.find(width: width, height: height, bits: bits, at: point),
              shape.box.width * shape.box.height <= Self.regionArea, shape.box.width < 0.9,
              shape.box.height < 0.9 else { return nil }
        return shape
    }

    /** The cells reached from `seed` going to a 4-neighbour while `joins(from, to)`. */
    private static func grow(from seed: Int, width: Int, height: Int, joins: (Int, Int) -> Bool) -> [Int] {
        var seen = [Bool](repeating: false, count: width * height)
        seen[seed] = true
        var part = [seed]
        var next = 0
        while next < part.count {
            let i = part[next]
            next += 1
            let x = i % width, y = i / width
            func add(_ j: Int) {
                if !seen[j] && joins(i, j) {
                    seen[j] = true
                    part.append(j)
                }
            }
            if x > 0 { add(i - 1) }
            if x < width - 1 { add(i + 1) }
            if y > 0 { add(i - width) }
            if y < height - 1 { add(i + width) }
        }
        return part
    }
}

/** The last depth pictures by their frames' time: depth comes at about half the video's rate, on its own queue. */
public struct DepthHistory: Sendable {
    /** A depth picture this far from a frame in time still belongs to it (a little over one depth frame at 15 fps). */
    public static let tolerance: Double = 0.1
    private var items: [(time: Double, map: SceneDepth)] = []
    private let capacity: Int

    public init(capacity: Int = 6) {
        self.capacity = capacity
    }

    public mutating func add(_ map: SceneDepth, time: Double) {
        // A clock that went back (the session restarted).
        if let last = items.last, time < last.time { items.removeAll() }
        items.append((time, map))
        if items.count > capacity { items.removeFirst() }
    }

    /** The picture nearest `time` and no farther than `within` from it. */
    public func nearest(_ time: Double, within: Double = DepthHistory.tolerance) -> SceneDepth? {
        items.filter { abs($0.time - time) <= within }.min { abs($0.time - time) < abs($1.time - time) }?.map
    }

    public mutating func clear() {
        items.removeAll()
    }
}

/**
 * How far the followed subject is, and whether a place at another distance can still be it. Unknown, or a depth that
 * doesn't read, accepts everything.
 */
public struct SubjectDistance: Sendable, Equatable {
    public private(set) var metres: Float?

    public init(_ metres: Float? = nil) {
        self.metres = metres
    }

    /**
     * Whether a match at `z` metres is clearly not the subject. While followed, something clearly nearer is covering
     * it, something clearly farther is what is behind it. A subject being found again (`relock`) may have come closer
     * or gone farther meanwhile, so more is allowed.
     */
    public func refuses(_ z: Float?, relock: Bool) -> Bool {
        guard let d = metres, let z, SceneDepth.valid(z) else { return false }
        if relock { return z < d - max(0.3, 0.45 * d) || z > d + max(0.5, 0.75 * d) }
        return z < d - max(0.15, 0.25 * d) || z > d + max(0.3, 0.4 * d)
    }

    /** The subject was seen at `z`: eased towards it, a reading that doesn't pass `refuses` left out. */
    public mutating func follow(_ z: Float?) {
        guard let z, SceneDepth.valid(z), !refuses(z, relock: false) else { return }
        metres = metres.map { $0 + 0.3 * (z - $0) } ?? z
    }

    /** The subject was found again, or is taken anew: its distance is this one. */
    public mutating func reset(_ z: Float?) {
        metres = z.flatMap { SceneDepth.valid($0) ? $0 : nil }
    }
}
