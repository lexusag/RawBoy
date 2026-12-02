import Foundation
#if canImport(CoreML)
import CoreML
#endif

/**
 * Optional 512x512 per-face semantic parser (CelebAMask-HQ 19-class schema) run via Core ML (`FaceParsing.mlmodelc`),
 * matching web's `FaceParser.ts`.
 *
 * When `FaceParsing.mlmodelc` is bundled in `LutRepository.resourceBundle` (exported via
 * `tools/face_parsing/export_model.py`), every detected face is cropped with generous padding, resized to 512x512,
 * and parsed into skin/nose/ears/neck vs hair/glasses/eyes/brows/lips/mouth/cloth/hat. This replaces Vision's
 * heuristic forehead cap + colour-model approximation inside each face with pixel-accurate semantic boundaries.
 *
 * When the optional Core ML model is not bundled yet, `refineFaces` silently returns `false` and `SkinSegmenter`
 * falls back to Vision + the 3-channel colour guided filter.
 */
public enum FaceParser {
    public static let inputSize = 512
    private static let mean: (Float, Float, Float) = (0.485, 0.456, 0.406)
    private static let std: (Float, Float, Float) = (0.229, 0.224, 0.225)

    /** Canonical CelebAMask-HQ 19-class indices. */
    public enum FaceClass {
        public static let background = 0
        public static let skin = 1
        public static let leftBrow = 2
        public static let rightBrow = 3
        public static let leftEye = 4
        public static let rightEye = 5
        public static let eyeglasses = 6
        public static let leftEar = 7
        public static let rightEar = 8
        public static let earring = 9
        public static let nose = 10
        public static let innerMouth = 11
        public static let upperLip = 12
        public static let lowerLip = 13
        public static let neck = 14
        public static let necklace = 15
        public static let cloth = 16
        public static let hair = 17
        public static let hat = 18
    }

    public struct CropBox: Equatable, Sendable {
        public let x0: Int
        public let y0: Int
        public let size: Int
        public init(x0: Int, y0: Int, size: Int) {
            self.x0 = x0
            self.y0 = y0
            self.size = size
        }
    }

    public struct ParsedMasks: Sendable {
        public let width: Int
        public let height: Int
        public let faceSkin: [Float]
        public let neckSkin: [Float]
    }

    /** Computes a padded square crop box in pixel coordinates around a normalized [0..1] face bounding box (y down). */
    public static func cropBox(minX: Float, minY: Float, maxX: Float, maxY: Float, width w: Int, height h: Int) -> CropBox? {
        let px0 = minX * Float(w), px1 = maxX * Float(w)
        let py0 = minY * Float(h), py1 = maxY * Float(h)
        let span = max(px1 - px0, py1 - py0)
        guard span > 8, w > 0, h > 0 else { return nil }
        let cx = (px0 + px1) * 0.5
        // Bias slightly upward so high foreheads and hairlines stay inside the crop.
        let cy = (py0 + py1) * 0.5 - span * 0.08
        let size = min(max(w, h), max(64, Int((span * 2.15).rounded())))
        let x0 = max(0, min(w - size, Int((cx - Float(size) * 0.5).rounded())))
        let y0 = max(0, min(h - size, Int((cy - Float(size) * 0.5).rounded())))
        let clampedSize = max(16, min(size, min(w - x0, h - y0)))
        return CropBox(x0: x0, y0: y0, size: clampedSize)
    }

    /**
     * Converts a CelebAMask-HQ `[1, C, H, W]` CHW logits buffer into clean `faceSkin` and `neckSkin` probabilities.
     * Matches web's `logitsToFaceSkinMask` 1:1.
     */
    public static func logitsToFaceSkinMask(_ logits: [Float], numClasses: Int, width: Int, height: Int) -> ParsedMasks {
        let n = width * height
        var faceSkin = [Float](repeating: 0, count: n)
        var neckSkin = [Float](repeating: 0, count: n)
        guard numClasses >= 15, logits.count >= numClasses * n else {
            return ParsedMasks(width: width, height: height, faceSkin: faceSkin, neckSkin: neckSkin)
        }
        for i in 0..<n {
            var maxV = -Float.infinity
            for c in 0..<numClasses {
                let v = logits[c * n + i]
                if v > maxV { maxV = v }
            }
            var sumExp: Float = 0, faceExp: Float = 0, neckExp: Float = 0, exclExp: Float = 0
            for c in 0..<numClasses {
                let e = expf(logits[c * n + i] - maxV)
                sumExp += e
                switch c {
                case FaceClass.skin, FaceClass.nose, FaceClass.leftEar, FaceClass.rightEar:
                    faceExp += e
                case FaceClass.neck:
                    neckExp += e
                case FaceClass.leftBrow, FaceClass.rightBrow, FaceClass.leftEye, FaceClass.rightEye,
                     FaceClass.eyeglasses, FaceClass.earring, FaceClass.innerMouth, FaceClass.upperLip,
                     FaceClass.lowerLip, FaceClass.necklace, FaceClass.cloth, FaceClass.hair, FaceClass.hat:
                    exclExp += e
                default:
                    break
                }
            }
            let inv: Float = sumExp > 0 ? 1 / sumExp : 0
            let pFace = faceExp * inv
            let pNeck = neckExp * inv
            let pExcl = exclExp * inv
            let guardW = max(0, 1 - pExcl * 1.15)
            faceSkin[i] = min(1, max(0, pFace * guardW))
            neckSkin[i] = min(1, max(0, pNeck * guardW))
        }
        return ParsedMasks(width: width, height: height, faceSkin: faceSkin, neckSkin: neckSkin)
    }

    /** Feathers a parsed per-face ROI back into the full-image `face` and `skin` masks with a cosine border ramp. */
    public static func mergeParsedFace(faceOut: inout [Float], skinOut: inout [Float], crop: CropBox,
                                       parsed: ParsedMasks, width w: Int, height h: Int) {
        let pw = parsed.width, ph = parsed.height
        let margin = max(Float(2), Float(crop.size) * 0.09)

        func sample(_ src: [Float], _ fx: Float, _ fy: Float) -> Float {
            let cx = min(Float(pw - 1), max(0, fx))
            let cy = min(Float(ph - 1), max(0, fy))
            let ix = min(max(pw - 2, 0), max(0, Int(cx)))
            let iy = min(max(ph - 2, 0), max(0, Int(cy)))
            let tx = cx - Float(ix), ty = cy - Float(iy)
            let ix1 = min(ix + 1, pw - 1), iy1 = min(iy + 1, ph - 1)
            let top = src[iy * pw + ix] * (1 - tx) + src[iy * pw + ix1] * tx
            let bot = src[iy1 * pw + ix] * (1 - tx) + src[iy1 * pw + ix1] * tx
            return top * (1 - ty) + bot * ty
        }

        for dy in 0..<crop.size {
            let y = crop.y0 + dy
            if y < 0 || y >= h { continue }
            let edgeY = Float(min(dy, crop.size - 1 - dy))
            let wy: Float = edgeY < margin ? 0.5 - 0.5 * cosf(.pi * edgeY / margin) : 1
            let fy = (Float(dy) + 0.5) * Float(ph) / Float(crop.size) - 0.5
            for dx in 0..<crop.size {
                let x = crop.x0 + dx
                if x < 0 || x >= w { continue }
                let edgeX = Float(min(dx, crop.size - 1 - dx))
                let wx: Float = edgeX < margin ? 0.5 - 0.5 * cosf(.pi * edgeX / margin) : 1
                let blend = wx * wy
                if blend <= 0 { continue }
                let fx = (Float(dx) + 0.5) * Float(pw) / Float(crop.size) - 0.5
                let fProb = sample(parsed.faceSkin, fx, fy)
                let nProb = sample(parsed.neckSkin, fx, fy)
                let sProb = min(1, fProb + nProb)
                let idx = y * w + x
                faceOut[idx] = faceOut[idx] * (1 - blend) + fProb * blend
                skinOut[idx] = skinOut[idx] * (1 - blend) + sProb * blend
            }
        }
    }

    #if canImport(CoreML)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: MLModel?
    nonisolated(unsafe) private static var probedMissing = false

    private static func model() -> MLModel? {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        if probedMissing { return nil }
        guard let url = LutRepository.resourceBundle.url(forResource: "FaceParsing", withExtension: "mlmodelc") else {
            probedMissing = true
            return nil
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let m = try? MLModel(contentsOf: url, configuration: cfg) else {
            probedMissing = true
            return nil
        }
        loaded = m
        return m
    }

    /**
     * Runs the optional Core ML 512x512 face parser on every face [crops] in interleaved 0..1 sRGB [rgb] (`w x h x 3`),
     * refining [faceMask] and [skinMask] in place. Returns `true` if the model ran on at least one face.
     */
    public static func refineFaces(rgb: [Float], width w: Int, height h: Int, crops: [CropBox],
                                   faceMask: inout [Float], skinMask: inout [Float]) -> Bool {
        guard !crops.isEmpty, let model = model(),
              let inputName = model.modelDescription.inputDescriptionsByName.keys.first,
              let outputName = model.modelDescription.outputDescriptionsByName.keys.first else {
            return false
        }
        let sz = inputSize
        let plane = sz * sz
        var refinedAny = false
        for crop in crops {
            guard let array = try? MLMultiArray(shape: [1, 3, NSNumber(value: sz), NSNumber(value: sz)], dataType: .float32) else {
                continue
            }
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            for y in 0..<sz {
                let sy = min(Float(h - 1), max(0, Float(crop.y0) + (Float(y) + 0.5) * Float(crop.size) / Float(sz) - 0.5))
                let y0 = min(max(h - 2, 0), max(0, Int(sy))), y1 = min(y0 + 1, h - 1), ty = sy - Float(y0)
                for x in 0..<sz {
                    let sx = min(Float(w - 1), max(0, Float(crop.x0) + (Float(x) + 0.5) * Float(crop.size) / Float(sz) - 0.5))
                    let x0 = min(max(w - 2, 0), max(0, Int(sx))), x1 = min(x0 + 1, w - 1), tx = sx - Float(x0)
                    let dst = y * sz + x
                    let i00 = (y0 * w + x0) * 3, i10 = (y0 * w + x1) * 3
                    let i01 = (y1 * w + x0) * 3, i11 = (y1 * w + x1) * 3
                    let means = [mean.0, mean.1, mean.2]
                    let stds = [std.0, std.1, std.2]
                    for c in 0..<3 {
                        let top = rgb[i00 + c] * (1 - tx) + rgb[i10 + c] * tx
                        let bot = rgb[i01 + c] * (1 - tx) + rgb[i11 + c] * tx
                        ptr[c * plane + dst] = ((top * (1 - ty) + bot * ty) - means[c]) / stds[c]
                    }
                }
            }
            guard let provider = try? MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: array)]),
                  let out = try? model.prediction(from: provider),
                  let logitsArr = out.featureValue(for: outputName)?.multiArrayValue else {
                continue
            }
            let shape = logitsArr.shape.map(\.intValue)
            guard shape.count == 4 else { continue }
            let numClasses = shape[1], oh = shape[2], ow = shape[3]
            let count = numClasses * oh * ow
            var logits = [Float](repeating: 0, count: count)
            if logitsArr.dataType == .float32 {
                let src = logitsArr.dataPointer.assumingMemoryBound(to: Float.self)
                logits.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress?.update(from: src, count: count)
                }
            } else if logitsArr.dataType == .float16 {
                let src = logitsArr.dataPointer.assumingMemoryBound(to: UInt16.self)
                for i in 0..<count { logits[i] = Float(Float16(bitPattern: src[i])) }
            } else {
                for i in 0..<count { logits[i] = logitsArr[i].floatValue }
            }
            let parsed = logitsToFaceSkinMask(logits, numClasses: numClasses, width: ow, height: oh)
            mergeParsedFace(faceOut: &faceMask, skinOut: &skinMask, crop: crop, parsed: parsed, width: w, height: h)
            refinedAny = true
        }
        return refinedAny
    }
    #else
    public static func refineFaces(rgb: [Float], width w: Int, height h: Int, crops: [CropBox],
                                   faceMask: inout [Float], skinMask: inout [Float]) -> Bool {
        false
    }
    #endif
}
