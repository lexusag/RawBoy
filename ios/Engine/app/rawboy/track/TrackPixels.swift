import CoreGraphics
import CoreVideo

/**
 * The pixel loops of the camera's tracking, here because the engine is optimised in Debug too and the apps aren't: built
 * into the app at -Onone the grey copy took about 220 ms a frame on a Mac (4 ms optimised), so a subject was followed a
 * few times a second.
 */
public enum TrackPixels {
    /**
     * A camera frame as an upright grey copy at most maxDimension px on the long side: each pixel the mean of a 4 x 4
     * grid of buffer samples over its footprint (point samples alias into noise the tracker would chase; fewer where the
     * footprint is under 4 buffer pixels across). Supports
     * 32-bit BGRA (photo viewfinder / SDR video) and 10-bit bi-planar YUV (`x420` plane 0 luma, Apple Log / HLG video).
     * `rotation`: clockwise quarter turns from the buffer to upright; `mirror` for the selfie camera. `zoom`: only the
     * middle 1 / zoom of the picture, at the same size (digital zoom shows that part).
     */
    public static func grey(_ buffer: CVPixelBuffer, rotation: Int, mirror: Bool, maxDimension: Int,
                            zoom: Double = 1) -> (Int, Int, [UInt8])? {
        GreyCopier().grey(buffer, rotation: rotation, mirror: mirror, maxDimension: maxDimension, zoom: zoom)
    }

    /**
     * Makes TrackPixels.grey's copies frame after frame without working out the sample places again or allocating
     * while nothing changes: the places are byte offsets into the buffer, one list per axis (turning a buffer by
     * quarter turns keeps each axis of the copy on one axis of the buffer), and the copy's array is reused once the
     * last one has been let go. Not thread-safe: one caller at a time.
     */
    public final class GreyCopier {
        /** What the offsets were worked out for. */
        private struct Layout: Equatable {
            let format: OSType
            let width: Int
            let height: Int
            let stride: Int
            let rotation: Int
            let mirror: Bool
            let maxDimension: Int
            let zoom: Double
        }

        private var layout: Layout?
        private var w = 0
        private var h = 0
        private var sub = 4
        /** Byte offsets of the samples along the copy's x and y; a sample is at offU[x] + offV[y]. */
        private var offU: [Int] = []
        private var offV: [Int] = []
        private var out: [UInt8] = []

        public init() {}

        /** As TrackPixels.grey. */
        public func grey(_ buffer: CVPixelBuffer, rotation: Int, mirror: Bool, maxDimension: Int,
                         zoom: Double = 1) -> (Int, Int, [UInt8])? {
            let fmt = CVPixelBufferGetPixelFormatType(buffer)
            let isYuv10 = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            guard fmt == kCVPixelFormatType_32BGRA || isYuv10 else { return nil }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = isYuv10 ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0)
                    : CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let bw = isYuv10 ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
            let bh = isYuv10 ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
            let stride = isYuv10 ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
            let now = Layout(format: fmt, width: bw, height: bh, stride: stride, rotation: rotation % 4, mirror: mirror,
                             maxDimension: maxDimension, zoom: zoom)
            if layout != now {
                plan(now, bytes: isYuv10 ? 2 : 4)
                layout = now
            }
            let (w, h, sub) = (self.w, self.h, self.sub)
            if out.count != w * h { out = [UInt8](repeating: 0, count: w * h) }
            let px = UnsafeRawPointer(base)
            let n = sub * sub
            offU.withUnsafeBufferPointer { us in
                offV.withUnsafeBufferPointer { vs in
                    out.withUnsafeMutableBufferPointer { o in
                        for y in 0..<h {
                            for x in 0..<w {
                                var sum = 0
                                for j in 0..<sub {
                                    let row = vs[y * sub + j]
                                    for i in 0..<sub {
                                        let at = row + us[x * sub + i]
                                        if isYuv10 {
                                            // Plane 0: 10-bit luma left-aligned in UInt16; its top 8 bits are 0..255.
                                            sum += Int(px.load(fromByteOffset: at, as: UInt16.self) >> 8)
                                        } else {
                                            // BGRA; Rec.709 luma weights in 8-bit fixed point.
                                            let p = px.advanced(by: at).assumingMemoryBound(to: UInt8.self)
                                            sum += (Int(p[2]) * 54 + Int(p[1]) * 183 + Int(p[0]) * 19) >> 8
                                        }
                                    }
                                }
                                o[y * w + x] = UInt8(sum / n)
                            }
                        }
                    }
                }
            }
            return (w, h, out)
        }

        /** The copy's size, samples per side and the offsets for `layout`. */
        private func plan(_ l: Layout, bytes: Int) {
            let turned = l.rotation % 2 == 1
            let uw = turned ? l.height : l.width
            let uh = turned ? l.width : l.height
            let scale = min(1, Double(l.maxDimension) / Double(max(uw, uh)))
            w = max(1, Int((Double(uw) * scale).rounded()))
            h = max(1, Int((Double(uh) * scale).rounded()))
            // A 4 x 4 grid of samples per pixel, fewer where that would sample buffer pixels more than once (digital
            // zoom shows fewer of them per copy pixel): the same mean then, at less cost.
            let footprint = Double(max(uw, uh)) / max(1, l.zoom) / Double(max(w, h))
            sub = min(4, max(1, Int(footprint.rounded(.up))))
            func inside(_ u: Double) -> Double { 0.5 + (u - 0.5) / max(1, l.zoom) }
            func bx(_ t: Double) -> Int { min(l.width - 1, Int(t * Double(l.width))) * bytes }
            func by(_ t: Double) -> Int { min(l.height - 1, Int(t * Double(l.height))) * l.stride }
            // Buffer position that lands at (u, v) after turning clockwise (linearizeFragment's rule): rotation 1 takes
            // (v, 1 - u), 2 (1 - u, 1 - v), 3 (1 - v, u), each a sum of a part from u and a part from v.
            offU = (0..<(w * sub)).map { i in
                var u = inside((Double(i) + 0.5) / Double(w * sub))
                if l.mirror { u = 1 - u }
                switch l.rotation {
                case 1: return by(1 - u)
                case 2: return bx(1 - u)
                case 3: return by(u)
                default: return bx(u)
                }
            }
            offV = (0..<(h * sub)).map { j in
                let v = inside((Double(j) + 0.5) / Double(h * sub))
                switch l.rotation {
                case 1: return bx(v)
                case 2: return by(1 - v)
                case 3: return bx(1 - v)
                default: return by(v)
                }
            }
        }
    }

    /**
     * A one-component mask (8-bit as 0...1, half or full float) sampled at width x height (nearest), row 0 as the
     * buffer's: nil for another format.
     */
    public static func values(_ mask: CVPixelBuffer, width: Int, height: Int) -> [Float]? {
        let format = CVPixelBufferGetPixelFormatType(mask)
        guard width > 0, height > 0, format == kCVPixelFormatType_OneComponent32Float
                || format == kCVPixelFormatType_OneComponent16Half || format == kCVPixelFormatType_OneComponent8 else {
            return nil
        }
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let bw = CVPixelBufferGetWidth(mask), bh = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = base + min(bh - 1, (2 * y + 1) * bh / (2 * height)) * stride
            for x in 0..<width {
                let bx = min(bw - 1, (2 * x + 1) * bw / (2 * width))
                switch format {
                case kCVPixelFormatType_OneComponent32Float:
                    out[y * width + x] = row.load(fromByteOffset: bx * 4, as: Float.self)
                case kCVPixelFormatType_OneComponent16Half:
                    out[y * width + x] = Float(row.load(fromByteOffset: bx * 2, as: Float16.self))
                default:
                    out[y * width + x] = Float(row.load(fromByteOffset: bx, as: UInt8.self)) / 255
                }
            }
        }
        return out
    }

    /** The places above half of the largest value, and that value; no bits when it is under `floor` (noise only). */
    public static func upperHalf(_ values: [Float], floor: Float) -> (top: Float, bits: [Bool]?) {
        var top: Float = 0
        for v in values where v > top { top = v }
        guard top >= floor else { return (top, nil) }
        return (top, values.map { $0 > top / 2 })
    }

    /**
     * A one-component float mask (Vision's) as set / unset bits at most maxDimension px on the long side (nearest
     * sample): nil for another format.
     */
    public static func bits(_ mask: CVPixelBuffer, maxDimension: Int) -> (Int, Int, [Bool])? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent32Float,
              let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let bw = CVPixelBufferGetWidth(mask), bh = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        let scale = min(1, Double(maxDimension) / Double(max(bw, bh)))
        let w = max(1, Int((Double(bw) * scale).rounded())), h = max(1, Int((Double(bh) * scale).rounded()))
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let row = min(bh - 1, Int((Double(y) + 0.5) / Double(h) * Double(bh))) * stride
            for x in 0..<w {
                let bx = min(bw - 1, Int((Double(x) + 0.5) / Double(w) * Double(bw)))
                out[y * w + x] = base.load(fromByteOffset: row + bx * 4, as: Float.self) > 0.5
            }
        }
        return (w, h, out)
    }
}

/** The object a mask has at a point: its box and a place on it, as shares of the picture (top left origin). */
public struct ObjectShape: Equatable, Sendable {
    public let box: CGRect
    /** The object's centroid, or its nearest pixel where the centroid is off it (a ring, a bent arm). */
    public let seed: CGPoint
    /** Places along the object's edge, at most about `outlineLimit`. */
    public let outline: [CGPoint]
    static let outlineLimit = 200

    public init(box: CGRect, seed: CGPoint, outline: [CGPoint] = []) {
        self.box = box
        self.seed = seed
        self.outline = outline
    }

    /**
     * The connected part of a mask (width x height bits, row 0 = top) under `point`, or nil when the mask is empty there
     * (within 1/32 of the short side) or that part covers nearly the whole picture, nothing to frame.
     */
    public static func find(width: Int, height: Int, bits: [Bool], at point: CGPoint) -> ObjectShape? {
        guard width > 0, height > 0, bits.count >= width * height else { return nil }
        let px = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let py = min(max(Int(point.y * CGFloat(height)), 0), height - 1)
        let slack = max(1, min(width, height) / 32)
        var start: Int?
        var near = Int.max
        for y in max(0, py - slack)...min(height - 1, py + slack) {
            for x in max(0, px - slack)...min(width - 1, px + slack) where bits[y * width + x] {
                let d = (x - px) * (x - px) + (y - py) * (y - py)
                if d < near {
                    near = d
                    start = y * width + x
                }
            }
        }
        guard let start else { return nil }
        var seen = [Bool](repeating: false, count: width * height)
        seen[start] = true
        var part = [start]
        var next = 0
        var minX = width, maxX = -1, minY = height, maxY = -1
        var sumX = 0, sumY = 0
        while next < part.count {
            let i = part[next]
            next += 1
            let x = i % width, y = i / width
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
            sumX += x
            sumY += y
            func add(_ j: Int) {
                if bits[j] && !seen[j] {
                    seen[j] = true
                    part.append(j)
                }
            }
            if x > 0 { add(i - 1) }
            if x < width - 1 { add(i + 1) }
            if y > 0 { add(i - width) }
            if y < height - 1 { add(i + width) }
        }
        let box = CGRect(x: CGFloat(minX) / CGFloat(width), y: CGFloat(minY) / CGFloat(height),
                         width: CGFloat(maxX - minX + 1) / CGFloat(width),
                         height: CGFloat(maxY - minY + 1) / CGFloat(height))
        guard box.width < 0.95 || box.height < 0.95 else { return nil }
        let cx = Double(sumX) / Double(part.count), cy = Double(sumY) / Double(part.count)
        func distance(_ i: Int) -> Double {
            let dx = Double(i % width) - cx, dy = Double(i / width) - cy
            return dx * dx + dy * dy
        }
        let middle = Int(cy.rounded()) * width + Int(cx.rounded())
        let seed = seen[middle] ? middle : part.min { distance($0) < distance($1) }!
        func place(_ i: Int) -> CGPoint {
            CGPoint(x: (CGFloat(i % width) + 0.5) / CGFloat(width), y: (CGFloat(i / width) + 0.5) / CGFloat(height))
        }
        // The part's pixels beside one that isn't the object's, in row order so that a share of them spreads round it.
        let edge = part.sorted().filter { i in
            let x = i % width, y = i / width
            return (x > 0 && !bits[i - 1]) || (x < width - 1 && !bits[i + 1])
                || (y > 0 && !bits[i - width]) || (y < height - 1 && !bits[i + width])
        }
        let every = max(1, (edge.count + outlineLimit - 1) / outlineLimit)
        return ObjectShape(box: box, seed: place(seed),
                           outline: stride(from: 0, to: edge.count, by: every).map { place(edge[$0]) })
    }
}
