import CoreGraphics
import Foundation
import os
#if canImport(MediaPipeTasksVision)
import MediaPipeTasksVision
import UIKit
#endif

/**
 * Where the skin is, as a 0..1 map over the whole image (display orientation),
 * plus the smoothing scale for the faces in it.
 */
public struct SkinMask: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let data: [Float]
    /** Edge-aware smoothing sigma in full-resolution pixels, scaled to the face size. */
    public let sigmaPx: Float
    public let hasSkin: Bool
    /** Estimated face diameter in full-resolution pixels (0 if no face). */
    public let faceDiameterPx: Float
    /** Face-skin confidence alone (same size as [data]); Portrait retouch. nil: none (the skin mask stands in). */
    public let face: [Float]?
    /** What Portrait retouch needs of each face found (FaceShape); empty if the segmenter has no landmarks. */
    public let faces: [FaceShape]
    /** Raw MediaPipe 478-point meshes (flat x, y pairs in image fractions), when detected; PortraitRetouch prefers these for Web parity. */
    public let meshes: [[Float]]

    public init(width: Int, height: Int, data: [Float], sigmaPx: Float, hasSkin: Bool, faceDiameterPx: Float,
                face: [Float]? = nil, faces: [FaceShape] = [], meshes: [[Float]] = []) {
        self.face = face
        self.faces = faces
        self.meshes = meshes
        self.width = width
        self.height = height
        self.data = data
        self.sigmaPx = sigmaPx
        self.hasSkin = hasSkin
        self.faceDiameterPx = faceDiameterPx
    }
}

public struct SkinSegmenterError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

#if canImport(MediaPipeTasksVision)
/**
 * Finds skin with MediaPipe's selfie multiclass segmentation model (Apache 2.0):
 * categories 0 background, 1 hair, 2 body-skin, 3 face-skin, 4 clothes, 5 others.
 * The same models as Android and web (bundled from engine/src/main/assets/models), via MediaPipe Tasks for iOS
 * (ios/mediapipe/fetch.sh).
 */
public enum SkinSegmenter {
    private static let logger = Logger(subsystem: "app.rawboy", category: "RawBoy")
    private static let model = "selfie_multiclass_256x256"
    private static let landmarkModel = "face_landmarker"

    // MediaPipe face mesh landmark indices (face_mesh_connections) for the features
    // that must never be smoothed or "healed": they are dark/pink shapes inside skin.
    private static let rightEye = [33, 7, 163, 144, 145, 153, 154, 155, 133, 246, 161, 160, 159, 158, 157, 173]
    private static let leftEye = [263, 249, 390, 373, 374, 380, 381, 382, 362, 466, 388, 387, 386, 385, 384, 398]
    private static let rightBrow = [46, 53, 52, 65, 55, 70, 63, 105, 66, 107]
    private static let leftBrow = [276, 283, 282, 295, 285, 300, 293, 334, 296, 336]
    public static let lips = [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 409, 270, 269, 267, 0, 37, 39, 40, 185]
    private static let nostrils = [64, 98, 97, 2, 326, 327, 294, 240, 460, 75, 305, 79, 309, 166, 392]

    /** Feature outlines and how far to grow them (eye corners and tear ducts sit just outside the lid line). */
    private static let features: [([Int], Float)] = [
        (rightEye, 1.6), (leftEye, 1.6), (rightBrow, 1.25), (leftBrow, 1.25), (lips, 1.2), (nostrils, 1.35),
    ]
    private static let bodySkin = 2
    private static let faceSkin = 3

    /**
     * Both models stay loaded after first use (loading them took a few hundred ms per photo; together
     * they hold ~25 MB). MediaPipe tasks aren't thread-safe, so [segment] runs one call at a time.
     */
    private static let lock = NSLock()
    /** On the CPU. */
    nonisolated(unsafe) private static var segmenter: ImageSegmenter?
    nonisolated(unsafe) private static var gpuSegmenter: ImageSegmenter?
    /** [Foreground.leaves] when [gpuSegmenter] was made. */
    nonisolated(unsafe) private static var gpuLeaves = 0
    nonisolated(unsafe) private static var landmarker: FaceLandmarker?
    nonisolated(unsafe) private static var gpuFailures = 0
    private static let maxGPUFailures = 3
    nonisolated(unsafe) private static var wantsGPU = false

    /**
     * Whether the app is in front, and how often it has left. iOS refuses GPU work in the background, and MediaPipe
     * then returns a wrong mask without an error. A lock of its own: [lock] is held while a model runs.
     */
    private struct Foreground {
        var active = true
        var leaves = 0
    }
    private static let foreground = OSAllocatedUnfairLock(initialState: Foreground())
    private static let watchForeground: Void = {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in
            foreground.withLock {
                $0.active = false
                $0.leaves += 1
            }
        }
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            foreground.withLock { $0.active = true }
        }
    }()

    /**
     * Runs the segmentation model on the GPU (27 vs 156 ms on an iPhone 15 Pro Max). RawBoy Camera turns it on at
     * launch. Pro and Auto stay on the CPU: GPU masks differ a little, and theirs match web and Android.
     * The landmarker stays on the CPU (no faster on the GPU). The CPU takes over while the app isn't in front, and if
     * the GPU fails.
     */
    public static var segmentOnGPU: Bool {
        get { lock.lock(); defer { lock.unlock() }; return wantsGPU }
        set {
            lock.lock()
            defer { lock.unlock() }
            #if !targetEnvironment(simulator)
            _ = watchForeground
            if !newValue { gpuSegmenter = nil }
            wantsGPU = newValue
            #endif
        }
    }

    private static func modelPath(_ name: String, _ ext: String) throws -> String {
        guard let path = LutRepository.resourceBundle.path(forResource: name, ofType: ext) else {
            throw SkinSegmenterError(message: "model \(name).\(ext) missing")
        }
        return path
    }

    private static func makeSegmenter(gpu: Bool) throws -> ImageSegmenter {
        let options = ImageSegmenterOptions()
        options.baseOptions.modelAssetPath = try modelPath(model, "tflite")
        options.baseOptions.delegate = gpu ? .GPU : .CPU
        options.runningMode = .image
        options.shouldOutputConfidenceMasks = true
        options.shouldOutputCategoryMask = false
        return try ImageSegmenter(options: options)
    }

    private typealias Channels = (face: [Float], body: [Float], width: Int, height: Int)

    /** Copies the two skin channels out of the result (nil: the model gave none). */
    private static func channels(_ result: ImageSegmenterResult) -> Channels? {
        guard let masks = result.confidenceMasks, masks.count > faceSkin else { return nil }
        func read(_ index: Int) -> [Float] {
            let mask = masks[index]
            return Array(UnsafeBufferPointer(start: mask.float32Data, count: mask.width * mask.height))
        }
        return (read(faceSkin), read(bodySkin), masks[faceSkin].width, masks[faceSkin].height)
    }

    /**
     * The skin channels. On the GPU only while the app stays in front for the whole call; otherwise, and after a GPU
     * failure, on the CPU. After [maxGPUFailures] the process stays on the CPU.
     */
    private static func runSegmenter(_ image: MPImage) throws -> Channels? {
        let before = foreground.withLock { $0 }
        if wantsGPU && gpuFailures < maxGPUFailures && before.active {
            do {
                // A GPU segmenter made before a stay in the background isn't trusted.
                if gpuLeaves != before.leaves { gpuSegmenter = nil }
                let s = try gpuSegmenter ?? makeSegmenter(gpu: true)
                gpuSegmenter = s
                gpuLeaves = before.leaves
                let out = channels(try s.segment(image: image))
                if foreground.withLock({ $0.leaves }) == before.leaves { return out }
                logger.notice("skin: left the front while on the GPU, redoing on the CPU")
            } catch {
                logger.error("skin: GPU segmentation failed, using the CPU: \(error.localizedDescription, privacy: .public)")
                if foreground.withLock({ $0.leaves }) == before.leaves { gpuFailures += 1 }
            }
            gpuSegmenter = nil
        }
        let s = try segmenter ?? makeSegmenter(gpu: false)
        segmenter = s
        return channels(try s.segment(image: image))
    }

    private static func getLandmarker() throws -> FaceLandmarker {
        if let landmarker { return landmarker }
        let options = FaceLandmarkerOptions()
        options.baseOptions.modelAssetPath = try modelPath(landmarkModel, "task")
        options.runningMode = .image
        options.numFaces = 4
        options.minFaceDetectionConfidence = 0.3
        let l = try FaceLandmarker(options: options)
        landmarker = l
        return l
    }

    nonisolated(unsafe) private static var warmed = false

    /** Lets go of both models once no call uses them; the next one loads them again. Blocking, as the calls are. */
    public static func release() {
        lock.lock()
        defer { lock.unlock() }
        segmenter = nil
        gpuSegmenter = nil
        landmarker = nil
        warmed = false
    }

    /**
     * Loads both models ahead of the first photo with a face (the first GPU load after an install takes 1.6 s). Once per
     * process; blocking, so call it off the main thread.
     */
    public static func prewarm() {
        lock.lock()
        defer { lock.unlock() }
        if warmed { return }
        warmed = true
        // A black image in the same pixel format as [toDisplayImage]'s.
        if let provider = CGDataProvider(data: Data(count: 256 * 256 * 4) as CFData),
           let blank = CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256 * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
           let image = try? MPImage(uiImage: UIImage(cgImage: blank)) {
            _ = try? runSegmenter(image)
        }
        _ = try? getLandmarker()
    }

    /** [image]: the small linear Rec.2020 copy of the photo; [fullWidth]/[fullHeight]: full-resolution size. */
    /** [features] false skips the face landmarks: nothing retouches the skin, so eyes and lips need not be cut out. */
    public static func segment(_ image: PreviewImage, fullWidth: Int, fullHeight: Int, features: Bool = true) throws -> SkinMask {
        lock.lock()
        defer { lock.unlock() }
        let start = Date()
        let w = image.width
        let h = image.height
        let (cgImage, rgb) = try toDisplayImage(image)
        let mpImage = try MPImage(uiImage: UIImage(cgImage: cgImage))

        var skin = [Float](repeating: 0, count: w * h)
        var faceArea = 0.0
        var skinArea = 0.0
        guard let out = try runSegmenter(mpImage) else { return empty(w, h) }
        func sized(_ mask: [Float]) -> [Float] {
            out.width == w && out.height == h ? mask : resize(mask, out.width, out.height, w, h)
        }
        var face = sized(out.face)
        let body = sized(out.body)
        for i in skin.indices {
            skin[i] = min(max(face[i] + body[i], 0), 1)
            // Count only confident face pixels: summed, the model's faint confidence everywhere
            // else adds up to a "face" of about 2% of every frame.
            if face[i] > 0.5 { faceArea += 1 }
            skinArea += Double(skin[i])
        }
        let tSeg = Date()

        let scale = Double(fullWidth) / Double(w)
        let longEdge = Double(max(fullWidth, fullHeight))
        var hasSkin = skinArea > 0.002 * Double(w * h)
        if !hasSkin {
            let faceDiameter = faceArea > 4 ? 2 * (faceArea / .pi).squareRoot() * scale : 0
            let sigma = faceArea > 4 ? min(max(0.012 * faceDiameter, 3), 40) : min(max(0.002 * longEdge, 3), 40)
            logger.debug("skin: segmentation \(Int(tSeg.timeIntervalSince(start) * 1000)) ms (no skin)")
            return SkinMask(width: w, height: h, data: skin, sigmaPx: Float(sigma),
                            hasSkin: false, faceDiameterPx: Float(faceDiameter))
        }

        // Detect 478-point face meshes for anatomical Portrait retouch regions, optional 512x512 face parsing,
        // and cutting eyes, brows, lips and nostrils out of the mask.
        let (faceShapes, faceMeshes, crops, softKeep) = features ? detectFacialFeatures(mpImage, w, h) : ([], [], [], nil)
        let tLandmarks = Date()

        // Optional 512x512 Core ML semantic face parser (when FaceParsing.mlmodelc is bundled).
        let parsed = FaceParser.refineFaces(rgb: rgb, width: w, height: h, crops: crops, faceMask: &face, skinMask: &skin)

        // Snap the low-resolution mask to full RGB colour boundaries (hairline, brows, jaw, glasses, collars).
        var refined = Filters.guidedFilterColor(rgb, skin, w, h, radius: 4, eps: 1e-3)
        if let soft = softKeep {
            for i in refined.indices {
                refined[i] *= soft[i]
                face[i] *= soft[i]
            }
        }
        if parsed {
            faceArea = 0
            skinArea = 0
            for i in refined.indices {
                if face[i] > 0.5 { faceArea += 1 }
                skinArea += Double(refined[i])
            }
            hasSkin = skinArea > 0.002 * Double(w * h)
        }
        logger.debug("skin (MediaPipe, gpu=\(wantsGPU && gpuFailures == 0 && foreground.withLock(\.active)), faceParser=\(parsed)): segmentation \(Int(tSeg.timeIntervalSince(start) * 1000)) ms, landmarks \(Int(tLandmarks.timeIntervalSince(tSeg) * 1000)) ms, refine \(Int(Date().timeIntervalSince(tLandmarks) * 1000)) ms, faces=\(faceShapes.count)")

        // Smoothing scale from the face size: ~1.2% of the face diameter.
        let faceDiameter = faceArea > 4 ? 2 * (faceArea / .pi).squareRoot() * scale : 0
        let sigma = faceArea > 4 ? min(max(0.012 * faceDiameter, 3), 40) : min(max(0.002 * longEdge, 3), 40)
        return SkinMask(width: w, height: h, data: refined, sigmaPx: Float(sigma),
                        hasSkin: hasSkin, faceDiameterPx: Float(faceDiameter), face: face, faces: faceShapes,
                        meshes: faceMeshes)
    }

    /**
     * Finds 478-point face meshes for Portrait retouch regions ([FaceShape] and raw meshes), crop boxes for optional
     * [FaceParser.refineFaces], and a soft exclusion map zeroing eyes, brows, lips and nostrils.
     */
    private static func detectFacialFeatures(_ image: MPImage, _ w: Int, _ h: Int)
        -> ([FaceShape], [[Float]], [FaceParser.CropBox], [Float]?) {
        guard let faces = try? getLandmarker().detect(image: image).faceLandmarks else { return ([], [], [], nil) }
        logger.debug("Face landmarker: \(faces.count) face(s); protecting eyes, brows, lips, nostrils")
        if faces.isEmpty { return ([], [], [], nil) }
        var keep = [Float](repeating: 1, count: w * h)
        var shapes: [FaceShape] = []
        var meshes: [[Float]] = []
        var crops: [FaceParser.CropBox] = []
        for face in faces {
            var mesh = [Float]()
            mesh.reserveCapacity(face.count * 2)
            var minX = Float.infinity, maxX = -Float.infinity
            var minY = Float.infinity, maxY = -Float.infinity
            for lm in face {
                mesh.append(lm.x)
                mesh.append(lm.y)
                minX = min(minX, lm.x)
                maxX = max(maxX, lm.x)
                minY = min(minY, lm.y)
                maxY = max(maxY, lm.y)
            }
            meshes.append(mesh)
            if let shape = FaceShape(mesh: mesh) { shapes.append(shape) }
            if let crop = FaceParser.cropBox(minX: minX, minY: minY, maxX: maxX, maxY: maxY, width: w, height: h) {
                crops.append(crop)
            }
            for (indices, grow) in features {
                var xs = indices.map { face[$0].x * Float(w) }
                var ys = indices.map { face[$0].y * Float(h) }
                let cx = xs.reduce(0, +) / Float(xs.count)
                let cy = ys.reduce(0, +) / Float(ys.count)
                for i in xs.indices {
                    xs[i] = cx + (xs[i] - cx) * grow
                    ys[i] = cy + (ys[i] - cy) * grow
                }
                fillConvexHull(xs, ys, &keep, w, h)
            }
        }
        // Soften the cut so smoothing fades out instead of stopping at a hard line.
        return (shapes, meshes, crops, Filters.box(keep, w, h, 1))
    }

    /** Sets [keep] to 0 inside the convex hull of the points. */
    private static func fillConvexHull(_ xs: [Float], _ ys: [Float], _ keep: inout [Float], _ w: Int, _ h: Int) {
        // Monotone chain hull.
        let pts = xs.indices.sorted { xs[$0] != xs[$1] ? xs[$0] < xs[$1] : ys[$0] < ys[$1] }
        func cross(_ o: Int, _ a: Int, _ b: Int) -> Float { (xs[a] - xs[o]) * (ys[b] - ys[o]) - (ys[a] - ys[o]) * (xs[b] - xs[o]) }
        var hull: [Int] = []
        for p in pts {
            while hull.count >= 2 && cross(hull[hull.count - 2], hull[hull.count - 1], p) <= 0 { hull.removeLast() }
            hull.append(p)
        }
        let lower = hull.count + 1
        for p in pts.reversed() {
            while hull.count >= lower && cross(hull[hull.count - 2], hull[hull.count - 1], p) <= 0 { hull.removeLast() }
            hull.append(p)
        }
        hull.removeLast()
        if hull.count < 3 { return }
        let minX = Int(hull.map { xs[$0] }.min()!).clamped(0, w - 1)
        let maxX = Int(hull.map { xs[$0] }.max()!).clamped(0, w - 1)
        let minY = Int(hull.map { ys[$0] }.min()!).clamped(0, h - 1)
        let maxY = Int(hull.map { ys[$0] }.max()!).clamped(0, h - 1)
        for y in minY...maxY {
            for x in minX...maxX {
                let px = Float(x) + 0.5
                let py = Float(y) + 0.5
                // Inside a convex polygon = on the same side of every edge (either winding).
                var pos = false
                var neg = false
                for k in hull.indices {
                    let a = hull[k]
                    let b = hull[(k + 1) % hull.count]
                    let c = (xs[b] - xs[a]) * (py - ys[a]) - (ys[b] - ys[a]) * (px - xs[a])
                    if c > 0 { pos = true } else if c < 0 { neg = true }
                }
                if !(pos && neg) { keep[y * w + x] = 0 }
            }
        }
    }

    private static func empty(_ w: Int, _ h: Int) -> SkinMask {
        SkinMask(width: w, height: h, data: [Float](repeating: 0, count: w * h), sigmaPx: 3, hasSkin: false, faceDiameterPx: 0)
    }

    /** Linear Rec.2020 half floats -> an ordinary-looking sRGB image for the model, plus interleaved 0..1 sRGB floats. */
    private static func toDisplayImage(_ image: PreviewImage) throws -> (CGImage, [Float]) {
        let n = image.width * image.height
        let halves = image.pixels
        var rgb = [Float](repeating: 0, count: n * 3)
        var logSum = 0.0
        for i in 0..<n {
            let r = Float(Float16(bitPattern: halves[i * 3]))
            let g = Float(Float16(bitPattern: halves[i * 3 + 1]))
            let b = Float(Float16(bitPattern: halves[i * 3 + 2]))
            // Rec.2020 -> Rec.709/sRGB primaries
            rgb[i * 3] = 1.6605 * r - 0.5876 * g - 0.0728 * b
            rgb[i * 3 + 1] = -0.1246 * r + 1.1329 * g - 0.0083 * b
            rgb[i * 3 + 2] = -0.0182 * r - 0.1006 * g + 1.1187 * b
            logSum += log(max(0.2627 * Double(r) + 0.6780 * Double(g) + 0.0593 * Double(b), 1e-5))
        }
        // Auto exposure: put the log-average at middle grey, then a soft shoulder.
        let k = Float(0.18 / exp(logSum / Double(n)))
        var pixels = [UInt8](repeating: 255, count: n * 4)
        var srgb = [Float](repeating: 0, count: n * 3)
        for i in 0..<n {
            for ch in 0..<3 {
                let v = max(rgb[i * 3 + ch], 0) * k
                let t = (v / (1 + v)) * 1.6
                let e = t <= 0.0031308 ? t * 12.92 : 1.055 * powf(t, 1 / 2.4) - 0.055
                let e8 = Int(min(max(e, 0), 1) * 255 + 0.5)
                pixels[i * 4 + ch] = UInt8(e8)
                srgb[i * 3 + ch] = Float(e8) / 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw SkinSegmenterError(message: "cannot make the model's input image") }
        return (cg, srgb)
    }

    private static func resize(_ src: [Float], _ sw: Int, _ sh: Int, _ dw: Int, _ dh: Int) -> [Float] {
        var out = [Float](repeating: 0, count: dw * dh)
        for y in 0..<dh {
            let fy = min(max((Float(y) + 0.5) * Float(sh) / Float(dh) - 0.5, 0), Float(sh - 1))
            let y0 = max(min(Int(fy), sh - 2), 0)
            let ty = fy - Float(y0)
            for x in 0..<dw {
                let fx = min(max((Float(x) + 0.5) * Float(sw) / Float(dw) - 0.5, 0), Float(sw - 1))
                let x0 = max(min(Int(fx), sw - 2), 0)
                let tx = fx - Float(x0)
                let y1 = min(y0 + 1, sh - 1)
                let x1 = min(x0 + 1, sw - 1)
                let top = src[y0 * sw + x0] * (1 - tx) + src[y0 * sw + x1] * tx
                let bottom = src[y1 * sw + x0] * (1 - tx) + src[y1 * sw + x1] * tx
                out[y * dw + x] = top * (1 - ty) + bottom * ty
            }
        }
        return out
    }
}
#endif
