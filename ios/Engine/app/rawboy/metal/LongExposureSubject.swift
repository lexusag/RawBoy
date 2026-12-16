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
}

/** A snapshot with the person cut out of it: what the composite freezes over the long exposure. */
public struct LongExposureSubjectMoment: @unchecked Sendable {
    public let snapshot: MTLTexture
    /** `r8Unorm`, feathered; sampled with normalised coordinates. */
    public let mask: MTLTexture
    public let seconds: Double
    public let sharpness: Double
    public let faceVisible: Bool

    public init?(snapshot: LongExposureSnapshot, mask: [UInt8], width: Int, height: Int,
                 sharpness: Double, faceVisible: Bool) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard mask.count == width * height, let texture = MetalContext.shared.device.makeTexture(descriptor: d) else {
            return nil
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: mask, bytesPerRow: width)
        self.snapshot = snapshot.texture
        self.mask = texture
        self.seconds = snapshot.seconds
        self.sharpness = sharpness
        self.faceVisible = faceVisible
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
    private let slots: Int
    private var point: CGPoint?
    private var start: Double?
    private var nextSlot = 0
    private var sinceLatest = 0
    private var taken: [LongExposureSnapshot] = []
    private var latest: LongExposureSnapshot?

    public init(duration: Double, slots: Int) {
        self.duration = max(0.1, duration)
        self.slots = max(0, min(slots, Self.maxSlots))
    }

    /**
     * Evenly spread frames the memory headroom allows (0...[maxSlots], the recent one comes on top), or nil when even
     * one frame is too much. A quarter of what is left above 500 MB may go to the frames.
     */
    public static func slots(availableMB: Double, width: Int = 1080, height: Int = 1920) -> Int? {
        let frameMB = Double(width * height * 8) / 1_048_576.0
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
            let first = start ?? time
            start = first
            let elapsed = time - first
            let due = slots == 0 ? 0 : min(slots, Int((elapsed * Double(slots) / duration + 0.5).rounded(.down)))
            let latestDue = latest == nil || sinceLatest + 1 >= Self.latestEvery
            sinceLatest += 1
            guard let p = point, due > nextSlot || latestDue else { return }
            let zoom = max(1, zoom)
            let q = CGPoint(x: 0.5 + (p.x - 0.5) * zoom, y: 0.5 + (p.y - 0.5) * zoom)
            guard (0...1).contains(q.x), (0...1).contains(q.y) else { return }

            if due > nextSlot, let texture = copy(input, into: nil, commandBuffer: commandBuffer) {
                taken.append(LongExposureSnapshot(texture: texture, point: q, seconds: elapsed))
                nextSlot = due
            }
            if latestDue, let texture = copy(input, into: latest?.texture, commandBuffer: commandBuffer) {
                latest = LongExposureSnapshot(texture: texture, point: q, seconds: elapsed)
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
        }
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

    /**
     * An upright 8-bit RGBX picture of linear half floats for Vision: exposed so that the 99th percentile is white
     * (a night scene would be black otherwise), with a square-root tone curve.
     */
    public static func displayPicture(halves: [UInt16], width: Int, height: Int,
                                      orientation: Int) -> (width: Int, height: Int, pixels: [UInt8]) {
        func value(_ bits: UInt16) -> Float { bits & 0x8000 != 0 ? 0 : Float(Float16(bitPattern: bits)) }
        var peaks: [Float] = []
        for i in stride(from: 0, to: width * height, by: 31) {
            let v = max(value(halves[i * 4]), value(halves[i * 4 + 1]), value(halves[i * 4 + 2]))
            if v.isFinite { peaks.append(v) }
        }
        peaks.sort()
        let white = peaks.isEmpty ? 1 : peaks[min(peaks.count - 1, peaks.count * 99 / 100)]
        let gain = 1 / max(white, 1.0 / 64)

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
