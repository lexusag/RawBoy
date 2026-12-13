import CoreGraphics
import CoreVideo
import Foundation
import os
import RawBoyEngine
import Vision

/**
 * The object under a tap in one upright picture, and its name. In a square around the tap first, so a small thing stands
 * out: iOS 27's segmentation seeded at the tap when its model is on the phone, else (older iOS, model not there yet,
 * nothing found) the foreground mask. A square whose side cuts the object (a tall thing tapped near one end) is searched
 * again around the part it saw; then the whole picture; then the part the square saw; then Vision's objectness boxes.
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
            #if compiler(>=6.4) // Xcode 27
            if #available(iOS 27.0, *) { _ = await segmented(blank, at: middle) }
            #endif
            _ = foreground(blank, at: middle)
            _ = objectness(blank, at: middle, crop: CGRect(x: 0, y: 0, width: 256, height: 256),
                           of: CGSize(width: 256, height: 256))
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
     * whole picture. `current` false: the tap has been superseded, so the next, costlier step isn't started. `depth`
     * (LiDAR, nil without): the depth picture of the tap, which cuts each mask apart where it jumps and, when no mask
     * has the object, finds it by itself.
     */
    static func find(in image: CGImage, part: CGImage, rect: CGRect, of size: CGSize, at point: CGPoint,
                     depth: @escaping @Sendable () -> SceneDepth? = { nil },
                     current: () -> Bool) async -> (shape: ObjectShape?, trace: String) {
        let started = ProcessInfo.processInfo.systemUptime
        // What each step saw, for the log (no names, no pictures).
        var steps: [String] = []
        func ms() -> Int { Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }
        func percent(_ b: CGRect) -> String { "\(Int((b.width * 100).rounded()))x\(Int((b.height * 100).rounded()))%" }
        func inSquare(_ square: CGRect) -> CGPoint {
            CGPoint(x: (point.x * size.width - square.minX) / square.width,
                    y: (point.y * size.height - square.minY) / square.height)
        }
        // The part of the object the last square's side cut (searched again around), the one the tap's own square saw
        // (the fallback), and a whole picture's mask of nearly everything.
        var cut: ObjectShape?
        var tapCut: ObjectShape?
        var everything: ObjectShape?
        /** A square's mask as a shape of the picture: nil when the square's side cuts it (then kept in `cut`). */
        func uncut(_ found: Found, square: CGRect, step: String) -> ObjectShape? {
            guard let mask = found.shape else {
                steps.append("\(step): \(found.note) none@\(ms())ms")
                return nil
            }
            if let shape = SubjectPick.uncrop(mask, crop: square, in: size) {
                steps.append("\(step): \(found.note) ok \(percent(shape.box))@\(ms())ms")
                return shape
            }
            let part = SubjectPick.uncrop(mask, crop: square, in: size, allowCut: true)
            // A mask filling its square is the desk or the wall the thing stands on: nothing to grow or frame.
            guard let part, !SubjectPick.nearlyWhole(mask.box) else {
                steps.append("\(step): \(found.note) cut, fills the square@\(ms())ms")
                return nil
            }
            cut = part
            if square == rect { tapCut = part }
            steps.append("\(step): \(found.note) cut \(percent(part.box))@\(ms())ms")
            return nil
        }
        func object(_ found: Found, step: String) -> ObjectShape? {
            guard let mask = found.shape else {
                steps.append("\(step): \(found.note) none@\(ms())ms")
                return nil
            }
            guard SubjectPick.nearlyWhole(mask.box) else {
                steps.append("\(step): \(found.note) ok \(percent(mask.box))@\(ms())ms")
                return mask
            }
            everything = everything ?? mask
            steps.append("\(step): \(found.note) nearly whole@\(ms())ms")
            return nil
        }
        /** The square `square` of the picture, cut from the whole picture's copy. */
        func copy(_ square: CGRect) -> CGImage? {
            let k = CGFloat(image.width) / size.width
            return image.cropping(to: CGRect(x: square.minX * k, y: square.minY * k, width: square.width * k,
                                             height: square.height * k).integral)
        }
        /** The part of the picture `square` (pixels) is, as shares of it. */
        func place(_ square: CGRect) -> CGRect {
            CGRect(x: square.minX / size.width, y: square.minY / size.height, width: square.width / size.width,
                   height: square.height / size.height)
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        // The tap-seeded segmentation is in the iOS 27 SDK only; an older Xcode builds without it.
        #if compiler(>=6.4) // Xcode 27
        var segReady = false
        if #available(iOS 27.0, *) { segReady = true }
        #endif
        /** The segmentation (when its model is there) then the foreground mask of `square`, seeded at the tap. */
        func search(_ picture: CGImage, _ square: CGRect, _ name: String) async -> ObjectShape? {
            let at = inSquare(square)
            #if compiler(>=6.4) // Xcode 27
            if segReady, #available(iOS 27.0, *) {
                let found = await segmented(picture, at: at, depth: depth, over: place(square))
                if found.note == "model not ready" || found.note == "model unavailable" { segReady = false }
                if let shape = uncut(found, square: square, step: "seg \(name)") { return shape }
            }
            #endif
            guard current() else { return nil }
            return uncut(foreground(picture, at: at, depth: depth, over: place(square)), square: square,
                         step: "fg \(name)")
        }
        var shape = await search(part, rect, "crop")
        // The square cut the object (a tall thing tapped near one end): searched again in one around what was seen.
        var square = rect
        for round in 1...2 where shape == nil && current() {
            guard let seen = cut else { break }
            let grown = SubjectPick.grownSquare(around: seen.box, in: size, least: square.width)
            guard grown != square, let picture = copy(grown) else { break }
            square = grown
            shape = await search(picture, grown, "regrown\(round)")
        }
        #if compiler(>=6.4) // Xcode 27
        if shape == nil, segReady, current(), #available(iOS 27.0, *) {
            shape = object(await segmented(image, at: point, depth: depth, over: whole), step: "seg picture")
        }
        #endif
        if shape == nil, current() {
            shape = object(foreground(image, at: point, depth: depth, over: whole), step: "fg picture")
        }
        // The part a square holds is better than nothing: the frame hugs what is seen of the object.
        if shape == nil, let tapCut {
            steps.append("use cut")
            shape = tapCut
        }
        if shape == nil, current(), let map = depth() {
            shape = map.region(at: point)
            steps.append("depth region\(shape.map { " ok \(percent($0.box))" } ?? " none")@\(ms())ms")
        }
        if shape == nil, current() {
            let found = objectness(part, at: inSquare(rect), crop: rect, of: size)
            steps.append("objectness: \(found.note)\(found.shape.map { " ok \(percent($0.box))" } ?? " none")@\(ms())ms")
            shape = found.shape
        }
        if shape == nil, let everything {
            steps.append("use nearly whole")
            shape = everything
        }
        let trace = steps.joined(separator: "; ") + "; total \(ms())ms"
        guard let shape, current() else {
            log.notice("object: none under the tap: \(trace, privacy: .public)")
            return (nil, trace)
        }
        log.notice("object: box \(percent(shape.box), privacy: .public): \(trace, privacy: .public)")
        return (shape, trace)
    }

    /** A mask's object under the tap, and what the request saw, for the log. */
    private struct Found {
        var shape: ObjectShape?
        var note: String
    }

    /**
     * Vision's objectness boxes in the square around the tap: the smallest holding the tap, a box without a mask's
     * outline. Cheap (no model to download); the last resort.
     */
    private static func objectness(_ part: CGImage, at point: CGPoint, crop: CGRect, of size: CGSize) -> Found {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        do {
            try VNImageRequestHandler(cgImage: part).perform([request])
        } catch {
            return Found(note: "error")
        }
        // Vision's boxes have their origin at the bottom left.
        let boxes = (request.results?.first?.salientObjects ?? []).map {
            CGRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY, width: $0.boundingBox.width,
                   height: $0.boundingBox.height)
        }
        return Found(shape: SubjectPick.smallestBox(boxes, holding: point, crop: crop, in: size),
                     note: "\(boxes.count) boxes")
    }

    #if compiler(>=6.4) // Xcode 27
    /**
     * iOS 27's segmentation seeded at the tap; nil when its model isn't on the phone (the download is started, the tap
     * doesn't wait for it). Vision's points have their origin at the bottom left.
     */
    @available(iOS 27.0, *)
    private static func segmented(_ image: CGImage, at point: CGPoint,
                                  depth: @Sendable () -> SceneDepth? = { nil },
                                  over place: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) async -> Found {
        let request = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: point.x, y: 1 - point.y))
        request.qualityLevel = .balanced
        switch await request.assetStatus {
        case .ready:
            break
        case .notReady:
            download(at: point)
            return Found(note: "model not ready")
        default:
            return Found(note: "model unavailable")
        }
        do {
            guard let mask = try await request.perform(on: image) else { return Found(note: "no mask") }
            let long = max(image.width, image.height)
            let w = max(1, image.width * maskDimension / long), h = max(1, image.height * maskDimension / long)
            // Against the mask's own top value: its range isn't documented. A top this low is no object, only noise.
            let (top, bits) = TrackPixels.upperHalf(values(mask, width: w, height: h), floor: maskFloor)
            let note = String(format: "top %.2f", top)
            guard let bits else { return Found(note: note + " (under floor)") }
            let on = bits.reduce(0) { $1 ? $0 + 1 : $0 }
            let (kept, cut) = byDepth(bits, width: w, height: h, at: point, depth: depth, over: place)
            return Found(shape: ObjectShape.find(width: w, height: h, bits: kept, at: point),
                         note: note + String(format: " on %.1f%%", 100 * Double(on) / Double(w * h)) + cut)
        } catch {
            log.error("segmentation: \(error.localizedDescription, privacy: .public)")
            return Found(note: "error")
        }
    }
    #endif

    /** The mask cut by depth (SceneDepth.cut), and what that took off, for the log. */
    private static func byDepth(_ bits: [Bool], width: Int, height: Int, at point: CGPoint,
                                depth: @Sendable () -> SceneDepth?, over place: CGRect) -> ([Bool], String) {
        // Asked only once there is a mask: LiDAR's first picture after the tap has had its time to come.
        guard let depth = depth() else { return (bits, "") }
        let kept = depth.cut(bits, width: width, height: height, over: place, at: point)
        let before = bits.reduce(0) { $1 ? $0 + 1 : $0 }, after = kept.reduce(0) { $1 ? $0 + 1 : $0 }
        return (kept, after == before ? "" : " depth cut \(before)>\(after)")
    }

    #if compiler(>=6.4) // Xcode 27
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
    #endif

    /** The smallest foreground instance under `point`, or nil. */
    private static func foreground(_ image: CGImage, at point: CGPoint,
                                   depth: @Sendable () -> SceneDepth? = { nil },
                                   over place: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> Found {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        do {
            try handler.perform([request])
            guard let result = request.results?.first else { return Found(note: "0 instances") }
            var best: ObjectShape?
            var under = 0
            var cutNote = ""
            for instance in result.allInstances {
                // Scaled to the picture's own size: the raw instance mask's geometry isn't the picture's.
                let mask = try result.generateScaledMaskForImage(forInstances: [instance], from: handler)
                guard let (w, h, bits) = TrackPixels.bits(mask, maxDimension: maskDimension) else { continue }
                let (kept, cut) = byDepth(bits, width: w, height: h, at: point, depth: depth, over: place)
                guard let shape = ObjectShape.find(width: w, height: h, bits: kept, at: point) else { continue }
                under += 1
                if shape.box.width * shape.box.height < best.map({ $0.box.width * $0.box.height }) ?? .infinity {
                    best = shape
                    cutNote = cut
                }
            }
            return Found(shape: best, note: "\(result.allInstances.count) instances, \(under) under tap" + cutNote)
        } catch {
            log.error("object mask: \(error.localizedDescription, privacy: .public)")
            return Found(note: "error")
        }
    }

    /**
     * Debug builds: one line per tracking tap appended to Documents/debug/track.log (pulled with devicectl), what the
     * finder tried and what became of its answer. Numbers only: no pictures, no names.
     */
    static func record(_ line: @autoclosure () -> String) {
        #if DEBUG
        let text = line()
        let stamp = ISO8601DateFormatter().string(from: Date())
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        recordQueue.async {
            let fm = FileManager.default
            guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let dir = docs.appendingPathComponent("debug", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("track.log")
            guard let data = "\(stamp) thermal=\(thermal) \(text)\n".data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
        #endif
    }

    #if DEBUG
    private static let recordQueue = DispatchQueue(label: "RawBoy-tracklog", qos: .utility)
    #endif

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
