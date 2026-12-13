import CoreGraphics
import CoreVideo
import Foundation
import os
import RawBoyEngine
import Vision

/**
 * The object under a tap in one upright picture, and its name. iOS 27's segmentation seeded at the tap when its model is
 * on the phone; else (older iOS, model not there yet, nothing found) the foreground mask of a square around the tap, so
 * a small thing stands out, then of the whole picture.
 */
enum ObjectFinder {
    /** Long side the masks are read at. */
    private static let maskDimension = 256
    private static let maskFloor: Float = 0.25
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "Track")
    /** The segmentation model's download is asked for once per process. */
    private static let downloadAsked = OSAllocatedUnfairLock(initialState: false)

    /** The warm-up is done once per process. */
    private static let warmed = OSAllocatedUnfairLock(initialState: false)

    /**
     * Gets the models ready before a tap needs them: asks for the segmentation model's download and runs each request
     * once on a blank picture (the first run of a Vision model loads it). Once per process, at low priority.
     */
    static func warmUp() {
        let done = warmed.withLock { was -> Bool in
            defer { was = true }
            return was
        }
        guard !done else { return }
        Task.detached(priority: .utility) {
            // After the camera's own start.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let blank = blankImage() else { return }
            let started = ProcessInfo.processInfo.systemUptime
            let middle = CGPoint(x: 0.5, y: 0.5)
            if #available(iOS 27.0, *) { _ = await segmented(blank, at: middle) }
            _ = foreground(blank, at: middle)
            _ = name(blank, CGRect(x: 0, y: 0, width: 1, height: 1))
            log.notice("tracking models warmed in \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms")
        }
    }

    private static func blankImage() -> CGImage? {
        let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        return context?.makeImage()
    }

    /**
     * The object's shape, without its name (`name` takes longer than the tracking frame should wait). `part` is the
     * square `rect` of the camera's full picture of `size` around the tap, `image` the whole picture: the square is
     * searched first, so a small thing is seen with all its pixels; an object its side cuts is searched for in the
     * whole picture. `current` false: the tap has been superseded, so the next, costlier step isn't started.
     */
    static func find(in image: CGImage, part: CGImage, rect: CGRect, of size: CGSize, at point: CGPoint,
                     current: () -> Bool) async -> ObjectShape? {
        let started = ProcessInfo.processInfo.systemUptime
        let inside = CGPoint(x: (point.x * size.width - rect.minX) / rect.width,
                             y: (point.y * size.height - rect.minY) / rect.height)
        // The square's mask when its side cuts the object, and a whole picture's mask of nearly everything.
        var cut: ObjectShape?
        var everything: ObjectShape?
        func uncut(_ mask: ObjectShape?) -> ObjectShape? {
            guard let mask else { return nil }
            cut = cut ?? SubjectPick.uncrop(mask, crop: rect, in: size, allowCut: true)
            return SubjectPick.uncrop(mask, crop: rect, in: size)
        }
        func object(_ mask: ObjectShape?) -> ObjectShape? {
            guard let mask, SubjectPick.nearlyWhole(mask.box) else { return mask }
            everything = everything ?? mask
            return nil
        }
        var method = "segmentation, crop"
        var shape: ObjectShape?
        if #available(iOS 27.0, *) {
            shape = uncut(await segmented(part, at: inside))
            if shape == nil, current() {
                method = "segmentation, picture"
                shape = object(await segmented(image, at: point))
            }
        }
        if shape == nil, current() {
            method = "foreground, crop"
            shape = uncut(foreground(part, at: inside))
        }
        if shape == nil, current() {
            method = "foreground, picture"
            shape = object(foreground(image, at: point))
        }
        if shape == nil, let everything {
            method = cut == nil ? "nearly everything" : "crop, cut"
            shape = cut ?? everything
        }
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        guard let shape, current() else {
            log.notice("object: none under the tap, \(ms) ms")
            return nil
        }
        log.notice("object: \(method, privacy: .public) in \(ms) ms, box \(Int(shape.box.width * 100))x\(Int(shape.box.height * 100))%")
        return shape
    }

    /**
     * iOS 27's segmentation seeded at the tap; nil when its model isn't on the phone (the download is started, the tap
     * doesn't wait for it). Vision's points have their origin at the bottom left.
     */
    @available(iOS 27.0, *)
    private static func segmented(_ image: CGImage, at point: CGPoint) async -> ObjectShape? {
        let request = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: point.x, y: 1 - point.y))
        request.qualityLevel = .balanced
        switch await request.assetStatus {
        case .ready:
            break
        case .notReady:
            download(at: point)
            return nil
        default:
            return nil
        }
        do {
            guard let mask = try await request.perform(on: image) else { return nil }
            let long = max(image.width, image.height)
            let w = max(1, image.width * maskDimension / long), h = max(1, image.height * maskDimension / long)
            // Against the mask's own top value: its range isn't documented. A top this low is no object, only noise.
            let (top, bits) = TrackPixels.upperHalf(values(mask, width: w, height: h), floor: maskFloor)
            log.notice("segmentation: mask top \(top, privacy: .public)")
            guard let bits else { return nil }
            return ObjectShape.find(width: w, height: h, bits: bits, at: point)
        } catch {
            log.error("segmentation: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /**
     * The mask sampled at width x height, row 0 = top. Read from its buffer in one go (tens of thousands of `pixel(at:)`
     * calls took far longer); the buffer's row order isn't documented, so a few points are checked against `pixel(at:)`,
     * and everything is read that way if neither order agrees.
     */
    @available(iOS 27.0, *)
    private static func values(_ mask: PixelBufferObservation, width w: Int, height h: Int) -> [Float] {
        func pixel(_ x: Int, _ y: Int) -> Float {
            mask.pixel(at: NormalizedPoint(x: (Double(x) + 0.5) / Double(w), y: 1 - (Double(y) + 0.5) / Double(h)))
        }
        if let read = mask.pixelBuffer.withUnsafeBuffer({ TrackPixels.values($0, width: w, height: h) }) {
            let steps = 8
            let probes = (0..<steps).flatMap { j in
                (0..<steps).map { i -> (x: Int, y: Int, value: Float) in
                    let x = (2 * i + 1) * w / (2 * steps), y = (2 * j + 1) * h / (2 * steps)
                    return (x, y, pixel(x, y))
                }
            }
            let straight = probes.reduce(Float(0)) { $0 + abs(read[$1.y * w + $1.x] - $1.value) } / Float(probes.count)
            let flipped = probes.reduce(Float(0)) { $0 + abs(read[(h - 1 - $1.y) * w + $1.x] - $1.value) }
                / Float(probes.count)
            if min(straight, flipped) < 0.05 {
                if straight <= flipped { return read }
                log.notice("segmentation: the mask's rows run bottom up")
                return (0..<h).flatMap { read[(h - 1 - $0) * w..<(h - $0) * w] }
            }
            log.error("segmentation: buffer disagrees with pixel(at:) by \(min(straight, flipped), privacy: .public)")
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w { out[y * w + x] = pixel(x, y) }
        }
        return out
    }

    @available(iOS 27.0, *)
    private static func download(at point: CGPoint) {
        let asked = downloadAsked.withLock { done -> Bool in
            defer { done = true }
            return done
        }
        guard !asked else { return }
        Task.detached(priority: .utility) {
            let request = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: point.x, y: 1 - point.y))
            do {
                try await request.downloadAssets()
                log.notice("segmentation model downloaded")
            } catch {
                log.error("segmentation model: \(error.localizedDescription, privacy: .public)")
                // A later tap asks again (no network this time).
                downloadAsked.withLock { $0 = false }
            }
        }
    }

    /** The smallest foreground instance under `point`, or nil. */
    private static func foreground(_ image: CGImage, at point: CGPoint) -> ObjectShape? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        do {
            try handler.perform([request])
            guard let result = request.results?.first else { return nil }
            var best: ObjectShape?
            for instance in result.allInstances {
                // Scaled to the picture's own size: the raw instance mask's geometry isn't the picture's.
                let mask = try result.generateScaledMaskForImage(forInstances: [instance], from: handler)
                guard let (w, h, bits) = TrackPixels.bits(mask, maxDimension: maskDimension),
                      let shape = ObjectShape.find(width: w, height: h, bits: bits, at: point) else { continue }
                if shape.box.width * shape.box.height < best.map({ $0.box.width * $0.box.height }) ?? .infinity {
                    best = shape
                }
            }
            return best
        } catch {
            log.error("object mask: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /** The object's name from a classification of its box, with a little around it; English, nil when unsure. */
    static func name(_ image: CGImage, _ box: CGRect) -> String? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let padded = box.insetBy(dx: -box.width * 0.1, dy: -box.height * 0.1)
        let rect = CGRect(x: padded.minX * w, y: padded.minY * h, width: padded.width * w, height: padded.height * h)
        guard let part = image.cropping(to: rect.intersection(CGRect(x: 0, y: 0, width: w, height: h))) else { return nil }
        let request = VNClassifyImageRequest()
        do {
            try VNImageRequestHandler(cgImage: part).perform([request])
        } catch {
            log.error("classify: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Vision's own measure of a class it can be trusted on, and then a plain confidence floor.
        let sure = (request.results ?? []).filter { $0.hasMinimumPrecision(0.7, forRecall: 0.01) }
        return SubjectPick.name(classes: sure.map { (identifier: $0.identifier, confidence: $0.confidence) })
    }
}
