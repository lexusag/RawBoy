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
    struct Found {
        let shape: ObjectShape
        /** English; nil when nothing is sure enough. */
        let name: String?
    }

    /** Long side the masks are read at. */
    private static let maskDimension = 256
    private static let maskFloor: Float = 0.25
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "Track")
    /** The segmentation model's download is asked for once per process. */
    private static let downloadAsked = OSAllocatedUnfairLock(initialState: false)

    /** `current` false: the tap has been superseded, so the next, costlier step isn't started. */
    static func find(in image: CGImage, at point: CGPoint, current: () -> Bool) async -> Found? {
        let started = ProcessInfo.processInfo.systemUptime
        var method = "segmentation"
        var shape: ObjectShape?
        if #available(iOS 27.0, *) { shape = await segmented(image, at: point) }
        let size = CGSize(width: image.width, height: image.height)
        if shape == nil, current() {
            method = "foreground, crop"
            let crop = SubjectPick.cropRect(around: point, in: size)
            if let part = image.cropping(to: crop) {
                let inside = CGPoint(x: (point.x * size.width - crop.minX) / crop.width,
                                     y: (point.y * size.height - crop.minY) / crop.height)
                shape = foreground(part, at: inside).flatMap { SubjectPick.uncrop($0, crop: crop, in: size) }
            }
        }
        if shape == nil, current() {
            method = "foreground, picture"
            shape = foreground(image, at: point)
        }
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        guard let shape, current() else {
            log.notice("object: none under the tap, \(ms) ms")
            return nil
        }
        let label = name(image, shape.box)
        log.notice("object: \(method, privacy: .public) in \(ms) ms, box \(Int(shape.box.width * 100))x\(Int(shape.box.height * 100))%, name \(label ?? "none", privacy: .public)")
        return Found(shape: shape, name: label)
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
            var values = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    values[y * w + x] = mask.pixel(at: NormalizedPoint(x: (Double(x) + 0.5) / Double(w),
                                                                       y: 1 - (Double(y) + 0.5) / Double(h)))
                }
            }
            // Against the mask's own top value: its range isn't documented. A top this low is no object, only noise.
            let top = values.max() ?? 0
            log.notice("segmentation: mask top \(top, privacy: .public)")
            guard top >= maskFloor else { return nil }
            return ObjectShape.find(width: w, height: h, bits: values.map { $0 > top / 2 }, at: point)
        } catch {
            log.error("segmentation: \(error.localizedDescription, privacy: .public)")
            return nil
        }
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

    /** The object's name from a classification of its box, with a little around it. */
    private static func name(_ image: CGImage, _ box: CGRect) -> String? {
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
