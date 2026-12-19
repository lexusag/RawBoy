import CoreGraphics
import Foundation

/**
 * Tracking-aware parts of RawBoy Camera's Bayer burst merge (iOS only, active only while a subject is tracked at the
 * shutter): which of the first frames is the reference (the one where the subject is sharpest), and the subject mask
 * that puts the reference's own pixels back over movers after the merge.
 *
 * The native merge (`BurstMerger`) takes no per-pixel weights and always treats the first frame it is given as the
 * reference, so both ideas work around it in Swift: the window below holds the first few frames and hands the sharpest
 * to the merger first; `protect` blends the reference's pixels over the merged ones where the subject moved. The
 * merged image is in the reference's own pixel grid, so no shift is needed for the blend.
 *
 * Pure functions on 16-bit Bayer planes, in the engine because the loops are slow in the apps' unoptimised Debug builds.
 * Coordinates: "upright" is the viewfinder's (portrait, as shown), "sensor" the Bayer plane's landscape frame
 * (origin top left, the autofocus point's space), "display" the sensor turned by an EXIF orientation.
 */
public enum BurstSubject {
    /** The tracked subject as the viewfinder shows it (upright, before digital zoom); `size` nil = only a point. */
    public struct Seed: Equatable, Sendable {
        public var centre: CGPoint
        public var size: CGSize?

        public init(centre: CGPoint, size: CGSize? = nil) {
            self.centre = centre
            self.size = size
        }
    }

    /** Plane geometry and levels of one burst's frames. */
    public struct Layout: Sendable {
        public let width: Int
        public let height: Int
        /** Per-site black levels, row-major 2x2. */
        public let black: [Float]
        public let white: Float
        /** 2x2 channel map (0 R, 1 G, 2 B), row-major. */
        public let cfa: [Int32]
        /** As-shot camera neutral [R, G, B]. */
        public let neutral: [Float]

        public init(width: Int, height: Int, black: [Float], white: Float, cfa: [Int32], neutral: [Float]) {
            self.width = width
            self.height = height
            self.black = black.count == 4 ? black : [0, 0, 0, 0]
            self.white = white
            self.cfa = cfa.count == 4 ? cfa : [0, 1, 1, 2]
            self.neutral = neutral.count == 3 ? neutral : [1, 1, 1]
        }

        var range: Float { max(1, white - black.reduce(0, +) / 4) }
    }

    // MARK: Coordinates

    /** Box side (share of the picture) used when the tracker gave a point only. */
    static let defaultBox = 0.3

    /** An upright point in the sensor's frame: the rule `CameraController.focusAt` uses (the selfie camera mirrored). */
    public static func sensorPoint(upright p: CGPoint, front: Bool) -> CGPoint {
        front ? CGPoint(x: p.y, y: p.x) : CGPoint(x: p.y, y: 1 - p.x)
    }

    /** An upright rectangle in the sensor's frame. */
    public static func sensorRect(upright r: CGRect, front: Bool) -> CGRect {
        front
            ? CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
            : CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
    }

    /** The sensor-frame box the subject sits in, clamped to the picture. */
    public static func region(for seed: Seed, front: Bool) -> CGRect {
        let w: CGFloat = seed.size?.width ?? CGFloat(defaultBox), h: CGFloat = seed.size?.height ?? CGFloat(defaultBox)
        let upright = CGRect(x: seed.centre.x - w / 2, y: seed.centre.y - h / 2, width: w, height: h)
        return sensorRect(upright: upright, front: front).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /** A sensor-frame point as it lies in the picture turned by EXIF `orientation` (1...8), both 0...1. */
    public static func toDisplay(_ p: CGPoint, orientation: Int) -> CGPoint {
        let x = p.x, y = p.y
        switch orientation {
        case 2: return CGPoint(x: 1 - x, y: y)
        case 3: return CGPoint(x: 1 - x, y: 1 - y)
        case 4: return CGPoint(x: x, y: 1 - y)
        case 5: return CGPoint(x: y, y: x)
        case 6: return CGPoint(x: 1 - y, y: x)
        case 7: return CGPoint(x: 1 - y, y: 1 - x)
        case 8: return CGPoint(x: y, y: 1 - x)
        default: return p
        }
    }

    /** The inverse of `toDisplay`. */
    public static func toSensor(_ p: CGPoint, orientation: Int) -> CGPoint {
        let u = p.x, v = p.y
        switch orientation {
        case 2: return CGPoint(x: 1 - u, y: v)
        case 3: return CGPoint(x: 1 - u, y: 1 - v)
        case 4: return CGPoint(x: u, y: 1 - v)
        case 5: return CGPoint(x: v, y: u)
        case 6: return CGPoint(x: v, y: 1 - u)
        case 7: return CGPoint(x: 1 - v, y: 1 - u)
        case 8: return CGPoint(x: 1 - v, y: u)
        default: return p
        }
    }

    /** Orientations 5...8 turn the picture a quarter, so width and height swap. */
    public static func swapsAxes(_ orientation: Int) -> Bool { orientation >= 5 && orientation <= 8 }

    // MARK: Reference choice

    /**
     * How many of the first frames to hold before choosing, from the memory the process still has: each held frame is a
     * whole Bayer plane, and the merge's own buffers come on top. 1 = no room, the caller keeps the plain path.
     */
    public static func windowSize(width: Int, height: Int, availableMB: Double, maxWindow: Int = 3) -> Int {
        let frameMB = Double(width * height * 2) / 1_048_576
        guard frameMB > 0 else { return 1 }
        let spare = availableMB - 500
        let fit = Int((spare / (frameMB * 2)).rounded(.down))
        return min(max(1, maxWindow), max(1, fit))
    }

    /**
     * The index of the frame to merge on: the sharpest among those exposed like frame 0 (gain within `gainTolerance`,
     * so a -2 EV highlight frame is never the base), and only if it beats frame 0 by `margin` (frame 0 otherwise: a
     * tie is noise). `scores`: higher = sharper.
     */
    /**
     * A frame's sharpness judged together with the gyroscope's estimate of its smear (px, nil = unknown): the pixels
     * judge texture, the gyroscope a flat or dark scene where the Laplacian of noise says little. 2 px of smear halves
     * the score.
     */
    public static func combinedScore(sharpness: Double, blurPx: Double?) -> Double {
        guard let blurPx, blurPx.isFinite, blurPx > 0 else { return sharpness }
        let k = blurPx / 2
        return sharpness / (1 + k * k)
    }

    public static func pickReference(scores: [Double], gains: [Double], gainTolerance: Double = 1.15,
                                     margin: Double = 1.05) -> Int {
        guard scores.count == gains.count, let first = scores.first, let g0 = gains.first, g0 > 0 else { return 0 }
        var best = 0
        var bestScore = first
        for i in 1..<scores.count {
            let ratio = gains[i] / g0
            guard ratio >= 1 / gainTolerance, ratio <= gainTolerance, scores[i].isFinite else { continue }
            if scores[i] > bestScore { best = i; bestScore = scores[i] }
        }
        guard best != 0, first.isFinite, bestScore > first * margin else { return 0 }
        return best
    }

    /**
     * Subject sharpness of a Bayer plane: the variance of the Laplacian of its 2x2-binned grey inside `region` (sensor
     * frame; the whole frame when nil or too small), over the mean grey squared so frames a little apart in exposure
     * compare. Motion blur and shake lower it; the binning keeps some of the noise out.
     */
    public static func sharpness(_ px: UnsafeBufferPointer<UInt16>, width: Int, height: Int, black: [Float], white: Float,
                                 region: CGRect?) -> Double {
        let bw = width / 2, bh = height / 2
        guard bw >= 8, bh >= 8, px.count >= width * height else { return 0 }
        var x0 = 0, y0 = 0, x1 = bw, y1 = bh
        if let r = region {
            let cx0 = max(0, Int((r.minX * Double(bw)).rounded(.down))), cx1 = min(bw, Int((r.maxX * Double(bw)).rounded(.up)))
            let cy0 = max(0, Int((r.minY * Double(bh)).rounded(.down))), cy1 = min(bh, Int((r.maxY * Double(bh)).rounded(.up)))
            if cx1 - cx0 >= 8, cy1 - cy0 >= 8 { (x0, y0, x1, y1) = (cx0, cy0, cx1, cy1) }
        }
        let b = black.count == 4 ? black : [0, 0, 0, 0]
        let blackSum = b[0] + b[1] + b[2] + b[3]
        let range = max(1, white - blackSum / 4)
        let w = x1 - x0, h = y1 - y0
        var grey = [Float](repeating: 0, count: w * h)
        var mean = 0.0
        for y in 0..<h {
            let r0 = (2 * (y0 + y)) * width + 2 * x0
            let r1 = r0 + width
            for x in 0..<w {
                let s = Float(px[r0 + 2 * x]) + Float(px[r0 + 2 * x + 1]) + Float(px[r1 + 2 * x]) + Float(px[r1 + 2 * x + 1])
                let g = (s - blackSum) / (4 * range)
                grey[y * w + x] = g
                mean += Double(g)
            }
        }
        mean /= Double(w * h)
        var sum = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let l = 4 * grey[i] - grey[i - 1] - grey[i + 1] - grey[i - w] - grey[i + w]
                sum += Double(l * l)
            }
        }
        let variance = sum / Double((w - 2) * (h - 2))
        return variance / max(mean * mean, 1e-4)
    }

    // MARK: Subject mask

    /**
     * A subject mask in the sensor frame at low resolution (row 0 = top), 0...1. Read by position, so its size does
     * not need to match the plane's.
     */
    public struct Mask: Sendable {
        public let width: Int
        public let height: Int
        public var values: [Float]

        public init(width: Int, height: Int, values: [Float]) {
            precondition(values.count == width * height)
            self.width = width
            self.height = height
            self.values = values
        }

        /** Bilinear read at a sensor-frame position (0...1 on both axes). */
        public func sample(_ x: Double, _ y: Double) -> Float {
            guard width > 0, height > 0, x.isFinite, y.isFinite else { return 0 }
            let fx = min(max(x * Double(width) - 0.5, 0), Double(width - 1))
            let fy = min(max(y * Double(height) - 0.5, 0), Double(height - 1))
            let ix = min(Int(fx), width - 1), iy = min(Int(fy), height - 1)
            let jx = min(ix + 1, width - 1), jy = min(iy + 1, height - 1)
            let tx = Float(fx - Double(ix)), ty = Float(fy - Double(iy))
            let top = values[iy * width + ix] * (1 - tx) + values[iy * width + jx] * tx
            let bottom = values[jy * width + ix] * (1 - tx) + values[jy * width + jx] * tx
            return top * (1 - ty) + bottom * ty
        }

        /** The share of the mask above 0.5. */
        public var coverage: Double {
            Double(values.reduce(0) { $0 + ($1 > 0.5 ? 1 : 0) }) / Double(max(1, values.count))
        }

        /** Grown by `radius` mask pixels (a person mask sits a little inside the person, and motion blur is outside). */
        public func dilated(radius: Int) -> Mask {
            guard radius > 0 else { return self }
            return Mask(width: width, height: height, values: Self.slide(
                Self.slide(values, width: width, height: height, radius: radius, horizontal: true, take: max),
                width: width, height: height, radius: radius, horizontal: false, take: max))
        }

        /** Softened by a box of `radius` mask pixels (twice, a tent). */
        public func feathered(radius: Int) -> Mask {
            guard radius > 0 else { return self }
            var v = values
            for _ in 0..<2 {
                v = Self.mean(Self.mean(v, width: width, height: height, radius: radius, horizontal: true),
                              width: width, height: height, radius: radius, horizontal: false)
            }
            return Mask(width: width, height: height, values: v)
        }

        private static func slide(_ v: [Float], width: Int, height: Int, radius: Int, horizontal: Bool,
                                  take: (Float, Float) -> Float) -> [Float] {
            var out = v
            let length = horizontal ? width : height, lines = horizontal ? height : width
            for line in 0..<lines {
                for i in 0..<length {
                    var m = -Float.infinity
                    for j in max(0, i - radius)...min(length - 1, i + radius) {
                        m = take(m, horizontal ? v[line * width + j] : v[j * width + line])
                    }
                    if horizontal { out[line * width + i] = m } else { out[i * width + line] = m }
                }
            }
            return out
        }

        private static func mean(_ v: [Float], width: Int, height: Int, radius: Int, horizontal: Bool) -> [Float] {
            var out = v
            let length = horizontal ? width : height, lines = horizontal ? height : width
            for line in 0..<lines {
                for i in 0..<length {
                    var s: Float = 0
                    let lo = max(0, i - radius), hi = min(length - 1, i + radius)
                    for j in lo...hi { s += horizontal ? v[line * width + j] : v[j * width + line] }
                    let m = s / Float(hi - lo + 1)
                    if horizontal { out[line * width + i] = m } else { out[i * width + line] = m }
                }
            }
            return out
        }
    }

    /** A soft ellipse inside a sensor-frame rectangle: the stand-in where no person mask was found. */
    public static func ellipseMask(rect: CGRect, width: Int, height: Int) -> Mask {
        var values = [Float](repeating: 0, count: width * height)
        let cx = rect.midX, cy = rect.midY
        let rx = max(1e-4, rect.width / 2), ry = max(1e-4, rect.height / 2)
        for y in 0..<height {
            for x in 0..<width {
                let dx = ((Double(x) + 0.5) / Double(width) - cx) / rx
                let dy = ((Double(y) + 0.5) / Double(height) - cy) / ry
                let d = (dx * dx + dy * dy).squareRoot()
                // Whole inside 70% of the radius, gone at the rim.
                let t = min(max((1 - d) / 0.3, 0), 1)
                values[y * width + x] = Float(t * t * (3 - 2 * t))
            }
        }
        return Mask(width: width, height: height, values: values)
    }

    /** A mask drawn on the picture turned by `orientation` (`width` x `height` display pixels) as a sensor-frame one. */
    public static func sensorMask(display: [Float], width dw: Int, height dh: Int, orientation: Int) -> Mask {
        let swap = swapsAxes(orientation)
        let sw = swap ? dh : dw, sh = swap ? dw : dh
        var out = [Float](repeating: 0, count: sw * sh)
        for y in 0..<sh {
            for x in 0..<sw {
                let d = toDisplay(CGPoint(x: (Double(x) + 0.5) / Double(sw), y: (Double(y) + 0.5) / Double(sh)),
                                  orientation: orientation)
                let ix = min(dw - 1, max(0, Int(d.x * Double(dw)))), iy = min(dh - 1, max(0, Int(d.y * Double(dh))))
                out[y * sw + x] = display[iy * dw + ix]
            }
        }
        return Mask(width: sw, height: sh, values: out)
    }

    /**
     * The plane as an upright RGBA picture at most `maxDimension` px on the long side, for Vision: each output pixel is
     * the mean of a few 2x2 blocks (R, G, B by the CFA), white balanced by the as-shot neutral, brightened to a mid grey
     * key and gamma encoded. Not a develop: only enough for a person to be found in it.
     */
    public static func preview(_ px: UnsafeBufferPointer<UInt16>, layout: Layout, orientation: Int,
                               maxDimension: Int) -> (width: Int, height: Int, rgba: [UInt8])? {
        let bw = layout.width / 2, bh = layout.height / 2
        guard bw >= 2, bh >= 2, px.count >= layout.width * layout.height, maxDimension >= 8 else { return nil }
        let swap = swapsAxes(orientation)
        let fullW = swap ? bh : bw, fullH = swap ? bw : bh
        let scale = min(1, Double(maxDimension) / Double(max(fullW, fullH)))
        let pw = max(1, Int((Double(fullW) * scale).rounded())), ph = max(1, Int((Double(fullH) * scale).rounded()))
        let range = layout.range
        let nG = max(layout.neutral[1], 1e-6)
        let gains = (0..<3).map { nG / max(layout.neutral[$0], 1e-6) }
        var lin = [Float](repeating: 0, count: pw * ph * 3)
        var luma = 0.0
        for j in 0..<ph {
            for i in 0..<pw {
                var sum = SIMD3<Float>(), count = SIMD3<Float>()
                for q in 0..<4 {
                    let oy = q < 2 ? 0.25 : 0.75, ox = q % 2 == 0 ? 0.25 : 0.75
                    let d = CGPoint(x: (Double(i) + ox) / Double(pw), y: (Double(j) + oy) / Double(ph))
                    let s = toSensor(d, orientation: orientation)
                    let bx = min(bw - 1, max(0, Int(s.x * Double(bw)))), by = min(bh - 1, max(0, Int(s.y * Double(bh))))
                    for site in 0..<4 {
                        let at = (2 * by + site / 2) * layout.width + 2 * bx + site % 2
                        let c = Int(layout.cfa[site])
                        guard c >= 0, c < 3 else { continue }
                        sum[c] += max(0, (Float(px[at]) - layout.black[site]) / range)
                        count[c] += 1
                    }
                }
                let o = (j * pw + i) * 3
                for c in 0..<3 { lin[o + c] = count[c] > 0 ? sum[c] / count[c] * gains[c] : 0 }
                luma += Double(0.2126 * lin[o] + 0.7152 * lin[o + 1] + 0.0722 * lin[o + 2])
            }
        }
        luma /= Double(pw * ph)
        let lift = Float(min(max(0.18 / max(luma, 1e-5), 1), 32))
        var rgba = [UInt8](repeating: 255, count: pw * ph * 4)
        for p in 0..<(pw * ph) {
            for c in 0..<3 {
                let v = min(max(lin[p * 3 + c] * lift, 0), 1)
                rgba[p * 4 + c] = UInt8((pow(v, 1 / 2.2) * 255).rounded())
            }
        }
        return (pw, ph, rgba)
    }

    // MARK: Protecting the subject

    /** The levels a highlight-extended merge writes (`BurstMerger.OutputLevels`). */
    public struct Output: Sendable {
        public let black: [Float]
        public let white: Float
        public let extraBaselineEv: Float

        public init(black: [Float], white: Float, extraBaselineEv: Float) {
            self.black = black
            self.white = white
            self.extraBaselineEv = extraBaselineEv
        }
    }

    /**
     * The merge's noise reduction over the whole picture once a share `blended` of it is one frame again: the DNG
     * claims one noise level, so the variances (1 / frames) are averaged.
     */
    public static func effectiveFrames(_ merged: Float, blended: Double) -> Float {
        let b = Float(min(max(blended, 0), 1))
        return 1 / ((1 - b) / max(merged, 1) + b)
    }

    /**
     * `merged` with the reference's own pixels put back where the subject moved: per 2x2 block the reference is blended in
     * by the mask times a motion gate (the block's mean differs from the merged one by more than the noise two frames
     * would show), so a still subject keeps the merge's lower noise and only movers, which the merge can only ghost or
     * smear, become one clean frame's worth. All four sites of a block take the same weight, so no colour fringes.
     * After a highlight extension (`output`), `merged` is in the output's levels: the noise gate compares in the
     * reference's units and the reference is mapped into the output's. Blocks where the reference is near clipping
     * keep the merge, which recovered highlights there.
     *
     * - Returns: the new plane and the mask-weighted share of blocks that took reference pixels.
     */
    public static func protect(merged: UnsafePointer<UInt16>, reference: UnsafeBufferPointer<UInt16>, layout: Layout,
                               noiseScale: Float, noiseOffset: Float, mask: Mask,
                               output: Output? = nil) -> (pixels: [UInt16], blended: Double) {
        let width = layout.width, height = layout.height
        var out = Array(UnsafeBufferPointer(start: merged, count: width * height))
        let bw = width / 2, bh = height / 2
        guard bw > 0, bh > 0, reference.count >= width * height else { return (out, 0) }
        let range = layout.range
        let blackSum = layout.black.reduce(0, +)
        let haveNoise = noiseScale > 0 || noiseOffset > 0
        var blended = 0.0
        // `merged = outBlack + (reference - black) * scale`, per site; identity without a highlight extension
        // (the same mapping as `BurstMerger::finish` in burst_merge.cpp).
        let extended = output.map { $0.extraBaselineEv > 0 && $0.black.count == 4 } ?? false
        var black = SIMD4<Float>(), outBlack = SIMD4<Float>(), scale = SIMD4<Float>(repeating: 1)
        for k in 0..<4 {
            black[k] = layout.black[k]
            outBlack[k] = black[k]
            if extended, let output {
                outBlack[k] = output.black[k]
                scale[k] = (output.white - output.black[k]) / (range * exp2(output.extraBaselineEv))
            }
        }
        let clip = extended ? black + (SIMD4<Float>(repeating: layout.white) - black) * 0.85
                            : SIMD4<Float>(repeating: .infinity)
        for by in 0..<bh {
            let ny = (Double(by) + 0.5) / Double(bh)
            for bx in 0..<bw {
                let m = mask.sample((Double(bx) + 0.5) / Double(bw), ny)
                if m < 0.01 { continue }
                let r0 = 2 * by * width + 2 * bx
                let sites = SIMD4<Int>(r0, r0 + 1, r0 + width, r0 + width + 1)
                var mSum: Float = 0, rSum: Float = 0
                var clipped = false
                for k in 0..<4 {
                    let r = Float(reference[sites[k]])
                    mSum += extended ? (Float(out[sites[k]]) - outBlack[k]) / scale[k] : Float(out[sites[k]])
                    rSum += r
                    if r >= clip[k] { clipped = true }
                }
                if clipped { continue }
                if extended { mSum += blackSum }
                let diff = abs(mSum - rSum) / (4 * range)
                let level = max(0, rSum - blackSum) / (4 * range)
                // The block mean of 4 sites has a quarter of one site's variance; the merge's own noise is lower but not 0.
                let sigma = haveNoise
                    ? (max(1e-9, noiseScale * level + noiseOffset) / 4).squareRoot() * 1.25
                    : 0.004
                let t = min(max((diff - 2 * sigma) / (2 * sigma), 0), 1)
                let w = m * (t * t * (3 - 2 * t))
                if w <= 0 { continue }
                blended += Double(w)
                for k in 0..<4 {
                    let s = sites[k]
                    let r = extended ? outBlack[k] + (Float(reference[s]) - black[k]) * scale[k] : Float(reference[s])
                    let v = Float(out[s]) + w * (r - Float(out[s]))
                    out[s] = UInt16(min(max(v.rounded(), 0), 65535))
                }
            }
        }
        return (out, blended / Double(bw * bh))
    }
}

/**
 * The first frames of a burst held until the reference is chosen. The native merger takes its reference first, so
 * nothing can stream in before the choice; holding `capacity` frames (`BurstSubject.windowSize`) is the price of
 * picking the subject's sharpest one, and the rest of the burst streams as before.
 */
public final class BurstReferenceWindow {
    public struct Frame {
        public var pixels: [UInt16]
        public let gain: Double
        /** Where the subject was when the frame arrived; nil = not tracked at that moment. */
        public let seed: BurstSubject.Seed?
        /** The gyroscope's estimate of the frame's smear in raw pixels; nil = no motion data. */
        public let blurPx: Double?
    }

    /** The frames with the chosen one first and the others in capture order. */
    public struct Resolved {
        public var frames: [Frame]
        /** The chosen frame's index in capture order (0 = the first frame was kept). */
        public let chosen: Int
        /** Sharpness of each frame in capture order. */
        public let scores: [Double]
        /** The chosen frame's gyroscope smear (px), nil without motion data. */
        public var chosenBlurPx: Double? = nil
    }

    public let capacity: Int
    public let layout: BurstSubject.Layout
    public let front: Bool
    private var frames: [Frame] = []

    public init(capacity: Int, layout: BurstSubject.Layout, front: Bool) {
        self.capacity = max(1, capacity)
        self.layout = layout
        self.front = front
    }

    public var count: Int { frames.count }
    public var isFull: Bool { frames.count >= capacity }

    public func add(pixels: [UInt16], gain: Double, seed: BurstSubject.Seed?, blurPx: Double? = nil) {
        frames.append(Frame(pixels: pixels, gain: gain, seed: seed, blurPx: blurPx))
    }

    /** Scores the held frames inside the subject's box and empties the window. */
    public func resolve() -> Resolved {
        let held = frames
        frames = []
        guard !held.isEmpty else { return Resolved(frames: [], chosen: 0, scores: []) }
        // A frame the tracker had lost uses the nearest frame's box, so every score is of the subject's place.
        let seeds = held.map(\.seed)
        let scores: [Double] = held.indices.map { i in
            let near = seeds.indices.compactMap { j in seeds[j].map { (abs(j - i), $0) } }.min { $0.0 < $1.0 }?.1
            let region = near.map { BurstSubject.region(for: $0, front: front) }
            let sharp = held[i].pixels.withUnsafeBufferPointer {
                BurstSubject.sharpness($0, width: layout.width, height: layout.height, black: layout.black,
                                       white: layout.white, region: region)
            }
            return BurstSubject.combinedScore(sharpness: sharp, blurPx: held[i].blurPx)
        }
        let chosen = BurstSubject.pickReference(scores: scores, gains: held.map(\.gain))
        var ordered = held
        let first = ordered.remove(at: chosen)
        ordered.insert(first, at: 0)
        return Resolved(frames: ordered, chosen: chosen, scores: scores, chosenBlurPx: first.blurPx)
    }
}
