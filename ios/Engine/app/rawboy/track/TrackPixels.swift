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
     * grid of buffer samples over its footprint (point samples alias into noise the tracker would chase). Supports
     * 32-bit BGRA (photo viewfinder / SDR video) and 10-bit bi-planar YUV (`x420` plane 0 luma, Apple Log / HLG video).
     * `rotation`: clockwise quarter turns from the buffer to upright; `mirror` for the selfie camera. `zoom`: only the
     * middle 1 / zoom of the picture, at the same size (digital zoom shows that part).
     */
    public static func grey(_ buffer: CVPixelBuffer, rotation: Int, mirror: Bool, maxDimension: Int,
                            zoom: Double = 1) -> (Int, Int, [UInt8])? {
        let fmt = CVPixelBufferGetPixelFormatType(buffer)
        let isBgra = fmt == kCVPixelFormatType_32BGRA
        let isYuv10 = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        guard isBgra || isYuv10 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = isYuv10 ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        let bw = isYuv10 ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let bh = isYuv10 ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
        let stride = isYuv10 ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let turned = rotation % 2 == 1
        let uw = turned ? bh : bw
        let uh = turned ? bw : bh
        let scale = min(1, Double(maxDimension) / Double(max(uw, uh)))
        let w = max(1, Int((Double(uw) * scale).rounded()))
        let h = max(1, Int((Double(uh) * scale).rounded()))
        let px = base.assumingMemoryBound(to: UInt8.self)
        let sub = 4
        // The sample positions along each axis, worked out once instead of per pixel (the grid is the same on every row).
        func inside(_ u: Double) -> Double { 0.5 + (u - 0.5) / max(1, zoom) }
        let us: [Double] = (0..<(w * sub)).map { i in
            let u = inside((Double(i) + 0.5) / Double(w * sub))
            return mirror ? 1 - u : u
        }
        let vs: [Double] = (0..<(h * sub)).map { inside((Double($0) + 0.5) / Double(h * sub)) }
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for j in 0..<sub {
                    let v = vs[y * sub + j]
                    for i in 0..<sub {
                        let u = us[x * sub + i]
                        // Buffer position that lands at (u, v) after turning clockwise (linearizeFragment's rule).
                        let b: (Double, Double)
                        switch rotation {
                        case 1: b = (v, 1 - u)
                        case 2: b = (1 - u, 1 - v)
                        case 3: b = (1 - v, u)
                        default: b = (u, v)
                        }
                        let bx = min(bw - 1, Int(b.0 * Double(bw)))
                        let by = min(bh - 1, Int(b.1 * Double(bh)))
                        if isYuv10 {
                            // Plane 0: 10-bit luma left-aligned in UInt16; top 8 bits give 0..255 luma directly.
                            let row = base.advanced(by: by * stride).assumingMemoryBound(to: UInt16.self)
                            sum += Int(row[bx] >> 8)
                        } else {
                            let p = px + by * stride + bx * 4
                            // BGRA; Rec.709 luma weights in 8-bit fixed point.
                            sum += (Int(p[2]) * 54 + Int(p[1]) * 183 + Int(p[0]) * 19) >> 8
                        }
                    }
                }
                out[y * w + x] = UInt8(sum / (sub * sub))
            }
        }
        return (w, h, out)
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
