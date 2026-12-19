import CoreGraphics
import Foundation
import Metal

/** One frame of a video long exposure, copied before the accumulation took it over. */
public struct LongExposureSnapshot: @unchecked Sendable {
    /** `rgba16Float`, `.shared`, the linear viewfinder frame (upright, mirrored as shown, digitally zoomed). */
    public let texture: MTLTexture
    /** The tracked subject in `texture`, 0...1 from the top left. */
    public let point: CGPoint
    /** Time since the exposure's first frame. */
    public let seconds: Double
    /** `r16Float`, `.shared`, this frame's linear luma at a quarter of the size. */
    public let luma: MTLTexture
    /** The same of the very next frame, which shows what was moving just then; nil when none followed. */
    public var nextLuma: MTLTexture?
}

/** A snapshot with the person cut out of it: what the composite freezes over the long exposure. */
public struct LongExposureSubjectMoment: @unchecked Sendable {
    public let snapshot: MTLTexture
    /** `r8Unorm`, feathered; sampled with normalised coordinates. */
    public let mask: MTLTexture
    /** As `mask` without the parts that were moving, the face kept; nil when motion couldn't be judged. */
    public let stillMask: MTLTexture?
    public let seconds: Double
    public let sharpness: Double
    public let faceVisible: Bool

    public init?(snapshot: LongExposureSnapshot, mask: [UInt8], stillMask: [UInt8]? = nil, width: Int, height: Int,
                 sharpness: Double, faceVisible: Bool) {
        guard let whole = Self.texture(mask, width: width, height: height) else { return nil }
        self.snapshot = snapshot.texture
        self.mask = whole
        self.stillMask = stillMask.flatMap { Self.texture($0, width: width, height: height) }
        self.seconds = snapshot.seconds
        self.sharpness = sharpness
        self.faceVisible = faceVisible
    }

    private init(moment: LongExposureSubjectMoment, mask: MTLTexture) {
        snapshot = moment.snapshot
        self.mask = mask
        stillMask = moment.stillMask
        seconds = moment.seconds
        sharpness = moment.sharpness
        faceVisible = moment.faceVisible
    }

    /** What to composite: the whole person, or with `stillParts` only what held still (the whole without it). */
    public func keeping(stillParts: Bool) -> LongExposureSubjectMoment {
        stillParts ? stillMask.map { LongExposureSubjectMoment(moment: self, mask: $0) } ?? self : self
    }

    private static func texture(_ mask: [UInt8], width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard mask.count == width * height, let texture = MetalContext.shared.device.makeTexture(descriptor: d) else {
            return nil
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: mask, bytesPerRow: width)
        return texture
    }
}

/**
 * Keeps a few frames of a video long exposure while a subject is tracked: up to [maxSlots] spread evenly over the
 * planned duration, plus a recent one that is overwritten as the exposure runs (so a manual early stop still has one).
 * A frame is kept only while the tracker knows where the subject is.
 */
public final class LongExposureSnapshots: @unchecked Sendable {
    public static let maxSlots = 5
    /** The recent frame is replaced this often (frames), about 3 times a second. */
    public static let latestEvery = 10

    private let lock = NSLock()
    private let duration: Double
    /** Evenly spread frames to keep; worked out from the first frame's size when [availableMB] is given. */
    private var slots: Int
    private var availableMB: Double?
    private var point: CGPoint?
    private var start: Double?
    private var nextSlot = 0
    private var sinceLatest = 0
    private var taken: [LongExposureSnapshot] = []
    private var latest: LongExposureSnapshot?
    /** Snapshots taken on the last frame, still waiting for the next one's luma. */
    private var awaiting: [Int] = []
    private var latestAwaits = false
    /** Made up front: the frames are encoded under [lock] on the viewfinder's queue. */
    private let lumaPipeline: MTLComputePipelineState?

    public init(duration: Double, slots: Int) {
        self.duration = max(0.1, duration)
        self.slots = max(0, min(slots, Self.maxSlots))
        lumaPipeline = MetalContext.shared.library.makeFunction(name: "leSmallLumaKernel")
            .flatMap { try? MetalContext.shared.device.makeComputePipelineState(function: $0) }
    }

    /**
     * As many frames as `availableMB` of headroom allows at the size the frames turn out to have; nil when even one of
     * the largest (1440 x 1920) is too much.
     */
    public convenience init?(duration: Double, availableMB: Double) {
        guard Self.slots(availableMB: availableMB, width: 1440, height: 1920) != nil else { return nil }
        self.init(duration: duration, slots: 0)
        self.availableMB = availableMB
    }

    /**
     * Evenly spread frames the memory headroom allows (0...[maxSlots], the recent one comes on top), or nil when even
     * one frame is too much. A quarter of what is left above 500 MB may go to the frames.
     */
    public static func slots(availableMB: Double, width: Int, height: Int) -> Int? {
        let frameMB = Double(width * height * 8) / 1_048_576.0
        guard availableMB.isFinite, frameMB > 0 else { return nil }
        let frames = Int(max(0, availableMB - 500) / 4 / frameMB)
        return frames < 1 ? nil : min(frames - 1, maxSlots)
    }

    /** Where the subject is (0...1 of the unzoomed viewfinder), or nil while the tracker doesn't see it. */
    public func setPoint(_ point: CGPoint?) {
        lock.withLock { self.point = point }
    }

    /** Copies `input` when a frame is due. `zoom`: the digital zoom `input` was made with. */
    func encode(commandBuffer: MTLCommandBuffer, input: MTLTexture, time: Double, zoom: Double) {
        lock.withLock {
            if let availableMB {
                slots = Self.slots(availableMB: availableMB, width: input.width, height: input.height) ?? 0
                self.availableMB = nil
            }
            // An invalid CMTime arrives as NaN: treat it as no time passing.
            let time = time.isFinite ? time : (start ?? 0)
            let first = start ?? time
            start = first
            let elapsed = time - first
            let dueRaw = elapsed * Double(slots) / duration + 0.5
            let due = slots == 0 || !dueRaw.isFinite ? 0 : min(slots, Int(max(0, dueRaw).rounded(.down)))
            let latestDue = latest == nil || sinceLatest + 1 >= Self.latestEvery
            sinceLatest += 1
            var small: MTLTexture?
            func luma() -> MTLTexture? {
                if small == nil { small = smallLuma(input, commandBuffer: commandBuffer) }
                return small
            }
            if !awaiting.isEmpty || latestAwaits, let next = luma() {
                for i in awaiting { taken[i].nextLuma = next }
                if latestAwaits { latest?.nextLuma = next }
                awaiting = []
                latestAwaits = false
            }
            guard let p = point, due > nextSlot || latestDue else { return }
            let zoom = max(1, zoom)
            let q = CGPoint(x: 0.5 + (p.x - 0.5) * zoom, y: 0.5 + (p.y - 0.5) * zoom)
            guard (0...1).contains(q.x), (0...1).contains(q.y) else { return }

            if due > nextSlot, let own = luma(), let texture = copy(input, into: nil, commandBuffer: commandBuffer) {
                taken.append(LongExposureSnapshot(texture: texture, point: q, seconds: elapsed, luma: own))
                awaiting.append(taken.count - 1)
                nextSlot = due
            }
            if latestDue, let own = luma(),
               let texture = copy(input, into: latest?.texture, commandBuffer: commandBuffer) {
                latest = LongExposureSnapshot(texture: texture, point: q, seconds: elapsed, luma: own)
                latestAwaits = true
                sinceLatest = 0
            }
        }
    }

    /** The kept frames in time order, after the GPU has written them. Blocks: call off the main thread. */
    public func snapshots() -> [LongExposureSnapshot] {
        // The copies were committed on the shared queue: an empty buffer behind them completes after them.
        if let fence = MetalContext.shared.queue.makeCommandBuffer() {
            fence.commit()
            fence.waitUntilCompleted()
        }
        return lock.withLock {
            guard let latest, latest.seconds > (taken.last?.seconds ?? -1) else { return taken }
            return taken + [latest]
        }
    }

    public func release() {
        lock.withLock {
            taken.removeAll()
            latest = nil
            point = nil
            awaiting = []
            latestAwaits = false
        }
    }

    /** `input`'s luma, each pixel the mean of 4 x 4, into a new texture. */
    private func smallLuma(_ input: MTLTexture, commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        let device = MetalContext.shared.device
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: (input.width + 3) / 4, height: (input.height + 3) / 4, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        guard let lumaPipeline, let out = device.makeTexture(descriptor: d),
              let enc = commandBuffer.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(lumaPipeline)
        enc.setTexture(input, index: 0)
        enc.setTexture(out, index: 1)
        enc.dispatchThreadgroups(MTLSize(width: (out.width + 15) / 16, height: (out.height + 15) / 16, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
        return out
    }

    private func copy(_ input: MTLTexture, into existing: MTLTexture?, commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        var target = existing
        if target?.width != input.width || target?.height != input.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: input.width, height: input.height, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            target = MetalContext.shared.device.makeTexture(descriptor: d)
        }
        guard let target, let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
        // Level 0 only: the viewfinder's linear texture has mipmaps, the snapshot doesn't.
        blit.copy(from: input, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: input.width, height: input.height, depth: 1),
                  to: target, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        return target
    }
}

/** The pixel work around the person mask: orientation, a picture for Vision, feathering, sharpness and the choice. */
public enum LongExposureSubjectImage {
    /** Where a place (0...1) of a stored picture lands once its EXIF `orientation` (1...8) is applied. */
    public static func upright(_ p: CGPoint, orientation: Int) -> CGPoint {
        switch orientation {
        case 2: CGPoint(x: 1 - p.x, y: p.y)
        case 3: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 4: CGPoint(x: p.x, y: 1 - p.y)
        case 5: CGPoint(x: p.y, y: p.x)
        case 6: CGPoint(x: 1 - p.y, y: p.x)
        case 7: CGPoint(x: 1 - p.y, y: 1 - p.x)
        case 8: CGPoint(x: p.y, y: 1 - p.x)
        default: p
        }
    }

    /** The reverse of [upright]. */
    public static func stored(_ p: CGPoint, orientation: Int) -> CGPoint {
        upright(p, orientation: orientation == 6 ? 8 : orientation == 8 ? 6 : orientation)
    }

    /** The half floats of an `rgba16Float` `.shared` texture. */
    public static func halves(_ texture: MTLTexture) -> [UInt16] {
        let w = texture.width, h = texture.height
        var out = [UInt16](repeating: 0, count: w * h * 4)
        texture.getBytes(&out, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return out
    }

    /** The half float `bits` as a value, negatives as 0. */
    private static func value(_ bits: UInt16) -> Float {
        bits & 0x8000 != 0 ? 0 : Float(Float16(bitPattern: bits))
    }

    /**
     * The exposure gain for a frame, taken from around the tracked `point` (0...1) and not the whole picture: at night
     * a few lamps would otherwise leave the person black. The box's 90th percentile lands a little under white.
     */
    public static func gain(halves: [UInt16], width: Int, height: Int, around point: CGPoint) -> Float {
        let reach = 0.12
        guard point.x.isFinite, point.y.isFinite, width > 0, height > 0 else { return 0.8 }
        // Clamped: a point far outside the picture would overflow Int().
        let point = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        let x0 = max(0, Int((point.x - reach) * Double(width))), x1 = min(width, Int((point.x + reach) * Double(width)) + 1)
        let y0 = max(0, Int((point.y - reach) * Double(height))), y1 = min(height, Int((point.y + reach) * Double(height)) + 1)
        var peaks: [Float] = []
        for y in stride(from: y0, to: y1, by: 3) {
            for x in stride(from: x0, to: x1, by: 3) {
                let i = (y * width + x) * 4
                let v = max(value(halves[i]), value(halves[i + 1]), value(halves[i + 2]))
                if v.isFinite { peaks.append(v) }
            }
        }
        peaks.sort()
        let white = peaks.isEmpty ? 1 : peaks[min(peaks.count - 1, peaks.count * 9 / 10)]
        return 0.8 / max(white, 1.0 / 256)
    }

    /**
     * An upright 8-bit RGBX picture of linear half floats for Vision, scaled by `gain` (see [gain]), with a
     * square-root tone curve.
     */
    public static func displayPicture(halves: [UInt16], width: Int, height: Int, orientation: Int,
                                      gain: Float) -> (width: Int, height: Int, pixels: [UInt8]) {
        let turned = orientation >= 5
        let uw = turned ? height : width
        let uh = turned ? width : height
        var out = [UInt8](repeating: 255, count: uw * uh * 4)
        for y in 0..<uh {
            for x in 0..<uw {
                let at = stored(CGPoint(x: (Double(x) + 0.5) / Double(uw), y: (Double(y) + 0.5) / Double(uh)),
                                orientation: orientation)
                let sx = min(width - 1, Int(at.x * Double(width)))
                let sy = min(height - 1, Int(at.y * Double(height)))
                for c in 0..<3 {
                    let v = value(halves[(sy * width + sx) * 4 + c]) * gain
                    out[(y * uw + x) * 4 + c] = v.isFinite ? UInt8(min(1, v).squareRoot() * 255 + 0.5) : 255
                }
            }
        }
        return (uw, uh, out)
    }

    /** A mask of the upright picture, as a `width` x `height` mask of the stored one (nearest sample). */
    public static func restore(mask: [Float], maskWidth: Int, maskHeight: Int, orientation: Int,
                               width: Int, height: Int) -> [Float] {
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let at = upright(CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height)),
                                 orientation: orientation)
                let mx = min(maskWidth - 1, Int(at.x * Double(maskWidth)))
                let my = min(maskHeight - 1, Int(at.y * Double(maskHeight)))
                out[y * width + x] = mask[my * maskWidth + mx]
            }
        }
        return out
    }

    /** Two box blurs of `radius` px (a soft edge about `4 * radius` wide) into 8 bits. */
    public static func feather(_ mask: [Float], width: Int, height: Int, radius: Int) -> [UInt8] {
        var a = mask
        var b = mask
        func blur(_ source: [Float], _ target: inout [Float], lines: Int, length: Int, step: Int, lineStep: Int) {
            for line in 0..<lines {
                let base = line * lineStep
                func at(_ i: Int) -> Float { source[base + min(max(i, 0), length - 1) * step] }
                var sum: Float = 0
                for i in -radius...radius { sum += at(i) }
                for i in 0..<length {
                    target[base + i * step] = sum / Float(2 * radius + 1)
                    sum += at(i + radius + 1) - at(i - radius)
                }
            }
        }
        if radius > 0 {
            for _ in 0..<2 {
                blur(a, &b, lines: height, length: width, step: 1, lineStep: width)
                blur(b, &a, lines: width, length: height, step: width, lineStep: 1)
            }
        }
        return a.map { UInt8(min(max($0, 0), 1) * 255 + 0.5) }
    }

    /**
     * The person mask with a wide soft edge that lies inside the person: around the frozen subject the picture is the
     * long exposure alone, so none of the single frame's background rings it. The width follows the frame's size, less
     * for a small subject so that it doesn't fade out.
     */
    public static func softEdge(_ mask: [Float], width: Int, height: Int) -> [UInt8] {
        let area = mask.reduce(into: 0) { if $1 > 0.5 { $0 += 1 } }
        let radius = max(1, min(max(width, height) / 75, Int(Double(area).squareRoot()) / 20))
        // Two box blurs leave 0.5 on the mask's own edge: up to there nothing is frozen, and the rest rises over about
        // 1.2 radii.
        return feather(mask, width: width, height: height, radius: radius).map { value in
            let t = min(max((Float(value) / 255 - 0.5) / 0.42, 0), 1)
            return UInt8(t * t * (3 - 2 * t) * 255 + 0.5)
        }
    }

    /** The values of an `r16Float` `.shared` texture. */
    public static func luma(_ texture: MTLTexture) -> [Float] {
        let w = texture.width, h = texture.height
        var half = [UInt16](repeating: 0, count: w * h)
        texture.getBytes(&half, bytesPerRow: w * 2, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return half.map(value)
    }

    /**
     * What moved between a frame and the next, 0 (still) to 1, from their linear lumas. The threshold follows the
     * difference outside the person (`person` under 0.5: noise, shake), and the result is grown and softened so that
     * a moving part goes as a whole, without a hard edge.
     */
    public static func motion(current: [Float], next: [Float], person: [Float], width: Int, height: Int,
                              gain: Float) -> [Float] {
        func tone(_ values: [Float]) -> [Float] {
            box(values.map { min(1, max(0, $0 * gain)).squareRoot() }, width: width, height: height, radius: 1)
        }
        let a = tone(current), b = tone(next)
        let difference = a.indices.map { abs(a[$0] - b[$0]) }
        var outside: [Float] = []
        for i in stride(from: 0, to: difference.count, by: 7) where person[i] < 0.5 { outside.append(difference[i]) }
        outside.sort()
        let low = max(0.03, outside.isEmpty ? 0 : 3 * outside[outside.count / 2])
        let high = low * 2.5
        let moving = difference.map { d -> Float in
            let t = min(1, max(0, (d - low) / (high - low)))
            return t * t * (3 - 2 * t)
        }
        let radius = max(1, max(width, height) / 120)
        // Grown by one radius and softened over twice that: a wide ramp into what stays.
        return box(grown(moving, width: width, height: height, radius: radius),
                   width: width, height: height, radius: 2 * radius)
    }

    /**
     * `whole` (the person mask) without what moves (`motion`, any smaller size), except in `faces` (0...1 of the
     * picture), which stay with a soft edge around them.
     */
    public static func still(whole: [UInt8], width: Int, height: Int, motion: [Float], motionWidth: Int,
                             motionHeight: Int, faces: [CGRect]) -> [UInt8] {
        var out = whole
        for y in 0..<height {
            let v = (Double(y) + 0.5) / Double(height)
            let my = min(max(v * Double(motionHeight) - 0.5, 0), Double(motionHeight - 1))
            let y0 = Int(my), y1 = min(y0 + 1, motionHeight - 1)
            let fy = Float(my) - Float(y0)
            for x in 0..<width where whole[y * width + x] > 0 {
                let u = (Double(x) + 0.5) / Double(width)
                let mx = min(max(u * Double(motionWidth) - 0.5, 0), Double(motionWidth - 1))
                let x0 = Int(mx), x1 = min(x0 + 1, motionWidth - 1)
                let fx = Float(mx) - Float(x0)
                let top = motion[y0 * motionWidth + x0] * (1 - fx) + motion[y0 * motionWidth + x1] * fx
                let bottom = motion[y1 * motionWidth + x0] * (1 - fx) + motion[y1 * motionWidth + x1] * fx
                var move = top * (1 - fy) + bottom * fy
                for face in faces {
                    // 1 inside the face, falling to 0 a quarter of its size away.
                    let dx = max(0, max(face.minX - u, u - face.maxX) / max(face.width / 4, 1e-6))
                    let dy = max(0, max(face.minY - v, v - face.maxY) / max(face.height / 4, 1e-6))
                    move *= Float(min(1, (dx * dx + dy * dy).squareRoot()))
                }
                out[y * width + x] = UInt8(Float(whole[y * width + x]) * (1 - min(max(move, 0), 1)) + 0.5)
            }
        }
        return out
    }

    private static func box(_ values: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        filtered(values, width: width, height: height, radius: radius) { window in
            window.reduce(0, +) / Float(window.count)
        }
    }

    private static func grown(_ values: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        filtered(values, width: width, height: height, radius: radius) { $0.max() ?? 0 }
    }

    /** A separable filter over `2 * radius + 1` values, the edges repeated; for the small motion maps only. */
    private static func filtered(_ values: [Float], width: Int, height: Int, radius: Int,
                                 _ combine: (ArraySlice<Float>) -> Float) -> [Float] {
        var out = values
        var window = [Float](repeating: 0, count: 2 * radius + 1)
        func pass(_ source: [Float], lines: Int, length: Int, step: Int, lineStep: Int) {
            for line in 0..<lines {
                for i in 0..<length {
                    for k in -radius...radius {
                        window[k + radius] = source[line * lineStep + min(max(i + k, 0), length - 1) * step]
                    }
                    out[line * lineStep + i * step] = combine(window[...])
                }
            }
        }
        pass(values, lines: height, length: width, step: 1, lineStep: width)
        pass(out, lines: width, length: height, step: width, lineStep: 1)
        return out
    }

    /**
     * Variance of the Laplacian of `grey` where `mask` is set, the higher the sharper; the mask's own edge is left out.
     * 0 where there are too few such pixels to judge.
     */
    public static func sharpness(grey: [UInt8], mask: [Bool], width: Int, height: Int) -> Double {
        guard width > 2, height > 2 else { return 0 }
        var sum = 0.0, squares = 0.0, count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                guard mask[i], mask[i - 1], mask[i + 1], mask[i - width], mask[i + width] else { continue }
                let l = Double(4 * Int(grey[i]) - Int(grey[i - 1]) - Int(grey[i + 1])
                    - Int(grey[i - width]) - Int(grey[i + width]))
                sum += l
                squares += l * l
                count += 1
            }
        }
        guard count >= 50 else { return 0 }
        let mean = sum / Double(count)
        return squares / Double(count) - mean * mean
    }

    /**
     * The moment to show first: the sharpest one with a face, as long as it is at least half as sharp as the sharpest
     * of all, else the sharpest.
     */
    public static func best(_ moments: [(sharpness: Double, faceVisible: Bool)]) -> Int? {
        guard let top = moments.map(\.sharpness).max() else { return nil }
        let faces = moments.indices.filter { moments[$0].faceVisible && moments[$0].sharpness >= top / 2 }
        return (faces.isEmpty ? Array(moments.indices) : faces).max { moments[$0].sharpness < moments[$1].sharpness }
    }
}
