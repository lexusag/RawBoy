#if os(macOS)
import AVFoundation
import CoreVideo
import Foundation
import RawBoyNative

/**
 * RawBoy Video's RAW takes (`take.rbraw` + `take.wav` in a `VID_…` folder) for the Desktop's Video mode: each frame is
 * developed as RawBoy Video's player and the web Video page develop it (`web/src/video/render.ts` RAW_FRAG: per-position
 * black, white level, 5x5 Malvar-He-Cutler demosaic, lens shading, as-shot white, blended clipped highlights, the take's
 * camera matrix to Rec.2020, base exposure and post-raw boost; keep in step) and written as Apple Log, BT.2020, ProRes 422
 * HQ, with the take's sound in sync. The result grades like any flat clip. macOS only (the reader is in the macOS slice).
 */
public enum RawTakeConverter {
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /** What a take holds, for the import's message. */
    public struct Info: Sendable {
        public let width: Int
        public let height: Int
        public let fps: Double
        public let frameCount: Int
        public let droppedFrames: Int
        public let camera: String
    }

    /**
     * How takes are developed, written into every converted file: raise it when the picture changes, and files made before
     * are developed again when their take is added. 2: blue's lens shading and the map's crop (files without it: yellow edges).
     */
    static let developVersion = 2
    private static let versionKey = "app.rawboy.take-develop"

    /** Whether [output] was developed as this build does it. */
    public static func isCurrent(_ output: URL) async -> Bool {
        guard let items = try? await AVURLAsset(url: output).load(.metadata) else { return false }
        for item in items where item.keySpace == .quickTimeMetadata && item.key as? String == versionKey {
            if let value = try? await item.load(.stringValue), let version = Int(value) { return version >= developVersion }
        }
        return false
    }

    /** Whether this build can read takes (the native reader is linked in). */
    public static let available = true

    /** Reads a take's header. */
    public static func info(_ take: URL) throws -> Info {
        var info = RBRawTakeInfo()
        let handle = try open(take, &info)
        rb_rbraw_close(handle)
        let upright = info.orientation % 180 == 0
        return Info(width: Int(upright ? info.width : info.height), height: Int(upright ? info.height : info.width),
                    fps: info.fps, frameCount: Int(info.frameCount), droppedFrames: Int(info.droppedFrames),
                    camera: cString(&info.cameraModel))
    }

    /** The take's sound: `take.wav` (or `<name>.wav`) next to it. */
    public static func soundFile(for take: URL) -> URL? {
        let folder = take.deletingLastPathComponent()
        for name in [take.deletingPathExtension().lastPathComponent + ".wav", "take.wav"] {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /**
     * Where a take's converted file goes: next to it, named after its folder (`VID_…-flat.mov`, which Video mode reads as
     * Apple Log).
     */
    public static func outputURL(for take: URL) -> URL {
        let folder = take.deletingLastPathComponent()
        let base = take.deletingPathExtension().lastPathComponent == "take" ? folder.lastPathComponent
                                                                            : take.deletingPathExtension().lastPathComponent
        return folder.appendingPathComponent(base + "-flat.mov")
    }

    private static func cString<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[0..<end], as: UTF8.self)
        }
    }

    private static func open(_ take: URL, _ info: inout RBRawTakeInfo) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 256)
        let capacity = error.count
        guard let handle = rb_rbraw_open(take.path, &info, &error, capacity) else {
            throw Failure(message: String(cString: error))
        }
        guard info.width > 4, info.height > 4, info.frameCount > 0 else {
            rb_rbraw_close(handle)
            throw Failure(message: "The take has no frames")
        }
        return handle
    }

    /**
     * Converts [take] to [output]. [progress] gets 0...1 from a background thread; [isCancelled] is polled between frames.
     * The file is written under a hidden name beside [output] and takes its place only when it is complete: a cancelled or
     * failed conversion leaves the file that was there.
     */
    public static func convert(_ take: URL, to output: URL, progress: @escaping @Sendable (Double) -> Void,
                               isCancelled: @escaping @Sendable () -> Bool) async throws {
        var info = RBRawTakeInfo()
        let handle = try open(take, &info)
        let job = Job(handle: handle, info: info)
        defer { rb_rbraw_close(handle) }
        let partial = output.deletingLastPathComponent().appendingPathComponent("." + output.lastPathComponent)
        try? FileManager.default.removeItem(at: partial)
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        let version = AVMutableMetadataItem()
        version.keySpace = .quickTimeMetadata
        version.key = versionKey as NSString
        version.value = String(developVersion) as NSString
        writer.metadata = [version]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422HQ,
            AVVideoWidthKey: job.outWidth, AVVideoHeightKey: job.outHeight,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64ARGB,
            kCVPixelBufferWidthKey as String: job.outWidth, kCVPixelBufferHeightKey as String: job.outHeight,
        ])
        guard writer.canAdd(video) else { throw Failure(message: "Cannot write ProRes at \(job.outWidth) × \(job.outHeight)") }
        writer.add(video)

        // The sound, shifted by the take's measured offset (negative: the WAV starts before frame 0).
        var soundReader: AVAssetReader?
        var soundOut: AVAssetReaderAudioMixOutput?
        var soundIn: AVAssetWriterInput?
        if let wav = soundFile(for: take) {
            let asset = AVURLAsset(url: wav)
            if let track = try await asset.loadTracks(withMediaType: .audio).first {
                let length = try await asset.load(.duration)
                let offset = Double(info.audioOffsetUs) / 1e6
                let comp = AVMutableComposition()
                if let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let skip = CMTime(seconds: max(0, -offset), preferredTimescale: 48_000)
                    if CMTimeCompare(skip, length) < 0 {
                        try t.insertTimeRange(CMTimeRange(start: skip, end: length), of: track,
                                              at: CMTime(seconds: max(0, offset), preferredTimescale: 48_000))
                        let r = try AVAssetReader(asset: comp)
                        let pcm: [String: Any] = [
                            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                            AVLinearPCMIsNonInterleaved: false,
                        ]
                        let o = AVAssetReaderAudioMixOutput(audioTracks: [t], audioSettings: pcm)
                        let i = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm)
                        i.expectsMediaDataInRealTime = false
                        if r.canAdd(o), writer.canAdd(i) {
                            r.add(o)
                            writer.add(i)
                            soundReader = r
                            soundOut = o
                            soundIn = i
                        }
                    }
                }
            }
        }

        guard writer.startWriting() else { throw writer.error ?? Failure(message: "Cannot start writing") }
        writer.startSession(atSourceTime: .zero)
        if let soundReader, !soundReader.startReading() { soundIn?.markAsFinished() }

        let failed = LockedBox<String?>(nil)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            group.enter()
            let done = Box(false)
            let next = Box(0)
            let first = rb_rbraw_timestamp(handle, 0)
            video.requestMediaDataWhenReady(on: DispatchQueue(label: "RawBoy-rbraw-video")) {
                guard !done.value else { return }
                while video.isReadyForMoreMediaData {
                    let index = next.value
                    if index >= job.frameCount || isCancelled() || failed.value != nil {
                        done.value = true
                        video.markAsFinished()
                        group.leave()
                        return
                    }
                    guard let pool = adaptor.pixelBufferPool else {
                        failed.value = "No pixel buffers"
                        continue
                    }
                    var buffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    guard let buffer else {
                        failed.value = "No pixel buffer"
                        continue
                    }
                    do {
                        try job.develop(index, into: buffer)
                    } catch {
                        failed.value = error.localizedDescription
                        continue
                    }
                    let ts = rb_rbraw_timestamp(handle, Int32(index))
                    let time = first >= 0 && ts >= first
                        ? CMTime(value: CMTimeValue(ts - first), timescale: 1_000_000_000)
                        : CMTime(seconds: Double(index) / max(1, info.fps), preferredTimescale: 600_000)
                    if !adaptor.append(buffer, withPresentationTime: time) {
                        failed.value = writer.error?.localizedDescription ?? "Cannot write frame \(index + 1)"
                        continue
                    }
                    next.value = index + 1
                    progress(Double(index + 1) / Double(job.frameCount))
                }
            }
            if let soundIn, let soundOut, soundReader?.status == .reading {
                group.enter()
                let soundDone = Box(false)
                soundIn.requestMediaDataWhenReady(on: DispatchQueue(label: "RawBoy-rbraw-sound")) {
                    guard !soundDone.value else { return }
                    while soundIn.isReadyForMoreMediaData {
                        if isCancelled() || failed.value != nil {
                            soundDone.value = true
                            soundIn.markAsFinished()
                            group.leave()
                            return
                        }
                        guard let sample = soundOut.copyNextSampleBuffer(), soundIn.append(sample) else {
                            soundDone.value = true
                            soundIn.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }
            group.notify(queue: .global()) { continuation.resume() }
        }
        soundReader?.cancelReading()
        if isCancelled() || failed.value != nil {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: partial)
            if let message = failed.value { throw Failure(message: message) }
            throw CancellationError()
        }
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: partial)
            throw writer.error ?? Failure(message: "Writing the file failed")
        }
        do {
            if FileManager.default.fileExists(atPath: output.path) {
                _ = try FileManager.default.replaceItemAt(output, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: output)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        progress(1)
    }

    /** A value the writer callbacks share on one serial queue (they may not capture a mutable var). */
    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /** A value shared across the video and sound writer queues. */
    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T
        init(_ value: T) { self.storage = value }
        var value: T {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    /**
     * Where a recorded frame lies on the lens shading map, which covers the whole sensor: a 16:9 take is a crop of the 4:3
     * sensor, so the map's corners are outside it.
     */
    struct ShadingArea {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        /** The frame [width] x [height] at [cropX], [cropY]; a header without a usable sensor size counts as uncropped. */
        init(sensorWidth: Int, sensorHeight: Int, cropX: Int, cropY: Int, width: Int, height: Int) {
            guard cropX >= 0, cropY >= 0, width > 0, height > 0, cropX + width <= sensorWidth, cropY + height <= sensorHeight
            else {
                (x, y, self.width, self.height) = (0, 0, 1, 1)
                return
            }
            x = Double(cropX) / Double(sensorWidth)
            y = Double(cropY) / Double(sensorHeight)
            self.width = Double(width) / Double(sensorWidth)
            self.height = Double(height) / Double(sensorHeight)
        }
    }

    /**
     * The shading gains (red, green, blue) at [u], [v] of the recorded frame (0...1). [map] holds R, G averaged, B, 1 per
     * point (docs/raw-video.md), its outer points on the sensor's edges.
     */
    @inline(__always)
    static func shadingGain(_ map: UnsafePointer<Float>, cols: Int, rows: Int, area: ShadingArea, u: Double,
                            v: Double) -> (Float, Float, Float) {
        let fx = (area.x + u * area.width) * Double(cols - 1), fy = (area.y + v * area.height) * Double(rows - 1)
        let ix = min(Int(fx), cols - 2), iy = min(Int(fy), rows - 2)
        let tx = Float(fx - Double(ix)), ty = Float(fy - Double(iy))
        let top = map + (iy * cols + ix) * 4, bottom = top + cols * 4
        @inline(__always) func gain(_ k: Int) -> Float {
            let a = top[k] + (top[k + 4] - top[k]) * tx
            let b = bottom[k] + (bottom[k + 4] - bottom[k]) * tx
            return a + (b - a) * ty
        }
        return (gain(0), gain(1), gain(2))
    }

    /** One take being developed: its reader, scratch planes and the colour maths fixed for the take. */
    private final class Job: @unchecked Sendable {
        let handle: OpaquePointer
        let info: RBRawTakeInfo
        let width: Int
        let height: Int
        let turns: Int
        let outWidth: Int
        let outHeight: Int
        let frameCount: Int
        /** Colour (0 R, 1 G, 2 B) at each 2x2 position, row-major (web `colourOf`). */
        let colourAt: [Int]
        let shadingArea: ShadingArea
        private var raw: [UInt16]
        private var plane: [Float]
        private var shading: [Float]

        init(handle: OpaquePointer, info: RBRawTakeInfo) {
            self.handle = handle
            self.info = info
            width = Int(info.width)
            height = Int(info.height)
            turns = ((Int(info.orientation) / 90) % 4 + 4) % 4
            outWidth = (turns % 2 == 0 ? width : height) / 2 * 2
            outHeight = (turns % 2 == 0 ? height : width) / 2 * 2
            frameCount = Int(info.frameCount)
            shadingArea = ShadingArea(sensorWidth: Int(info.sensorWidth), sensorHeight: Int(info.sensorHeight),
                                      cropX: Int(info.cropX), cropY: Int(info.cropY), width: width, height: height)
            switch info.cfa {
            case 1: colourAt = [1, 0, 2, 1]  // GRBG
            case 2: colourAt = [1, 2, 0, 1]  // GBRG
            case 3: colourAt = [2, 1, 1, 0]  // BGGR
            default: colourAt = [0, 1, 1, 2]  // RGGB
            }
            raw = [UInt16](repeating: 0, count: width * height)
            plane = [Float](repeating: 0, count: width * height)
            shading = [Float](repeating: 0, count: 64 * 64 * 4)
        }

        /** sRGB -> Rec.2020 (web `SRGB_TO_REC2020`), row-major. */
        static let srgbTo2020: [Float] = [0.627404, 0.329282, 0.0433136, 0.069097, 0.91954, 0.0113612, 0.0163916, 0.0880132,
                                          0.895595]

        func develop(_ index: Int, into buffer: CVPixelBuffer) throws {
            var frame = RBRawFrameInfo()
            var error = [CChar](repeating: 0, count: 256)
            let capacity = error.count
            let ok = raw.withUnsafeMutableBufferPointer { r in
                shading.withUnsafeMutableBufferPointer { s in
                    rb_rbraw_read(handle, Int32(index), r.baseAddress, &frame, s.baseAddress, s.count, &error, capacity)
                }
            }
            guard ok else { throw Failure(message: String(cString: error)) }

            // White balance from the as-shot neutral (largest multiplier 1) and camera -> Rec.2020 (web `colourOf2020`).
            let neutral = [frame.asShotNeutral.0, frame.asShotNeutral.1, frame.asShotNeutral.2]
            let mul = neutral.map { $0 > 1e-6 ? 1 / $0 : 1 }
            let top = mul.max() ?? 1
            let wb = mul.map { $0 / top }
            let m = withUnsafeBytes(of: info.cameraToSrgb) { Array($0.bindMemory(to: Float.self)) }
            var to2020 = [Float](repeating: 0, count: 9)
            for r in 0..<3 { for c in 0..<3 {
                var s: Float = 0
                for k in 0..<3 { s += Self.srgbTo2020[r * 3 + k] * m[k * 3 + c] }
                to2020[r * 3 + c] = s
            } }
            let boost = min(8, max(1, Float(frame.postRawBoost > 0 ? frame.postRawBoost : 100) / 100))
            let scale = Float(pow(2.0, 0.7)) * boost  // ShaderParams.BASE_EXPOSURE_EV, then the ISP's boost
            let blacks = [frame.blackLevel.0, frame.blackLevel.1, frame.blackLevel.2, frame.blackLevel.3]
            let white = Float(info.whiteLevel)
            let ranges = blacks.map { 1 / max(1, white - $0) }
            let extra = info.extraBlack
            let w = width, h = height
            let cols = Int(frame.shadingCols), rows = Int(frame.shadingRows)

            // Normalised samples, then the demosaic reads floats.
            raw.withUnsafeBufferPointer { r in
                plane.withUnsafeMutableBufferPointer { p in
                    let rp = r.baseAddress!, pp = p.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        let q0 = (y & 1) * 2
                        let b0 = blacks[q0], b1 = blacks[q0 + 1], r0 = ranges[q0], r1 = ranges[q0 + 1]
                        let row = y * w
                        for x in 0..<w {
                            let v = Float(rp[row + x])
                            pp[row + x] = (x & 1) == 0 ? (v - b0) * r0 - extra : (v - b1) * r1 - extra
                        }
                    }
                }
            }

            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure(message: "No frame memory") }
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let ow = outWidth, oh = outHeight, turns = turns, colourAt = colourAt, area = shadingArea
            let out = UnsafeMutableRawPointer(base)
            plane.withUnsafeBufferPointer { p in
                shading.withUnsafeBufferPointer { s in
                    let pp = p.baseAddress!, sp = s.baseAddress!
                    @inline(__always) func at(_ x: Int, _ y: Int) -> Float {
                        pp[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)]
                    }
                    DispatchQueue.concurrentPerform(iterations: oh) { oy in
                        let dst = (out + oy * stride).assumingMemoryBound(to: UInt16.self)
                        for ox in 0..<ow {
                            // Upright output pixel -> the recorded frame.
                            let u = (Double(ox) + 0.5) / Double(ow), v = (Double(oy) + 0.5) / Double(oh)
                            var bu = u, bv = v
                            switch turns {
                            case 1: bu = v; bv = 1 - u
                            case 2: bu = 1 - u; bv = 1 - v
                            case 3: bu = 1 - v; bv = u
                            default: break
                            }
                            let x = min(max(Int(bu * Double(w)), 0), w - 1)
                            let y = min(max(Int(bv * Double(h)), 0), h - 1)
                            let c = colourAt[(y & 1) * 2 + (x & 1)]
                            let C = at(x, y)
                            let N = at(x, y - 1), S = at(x, y + 1), W = at(x - 1, y), E = at(x + 1, y)
                            let NW = at(x - 1, y - 1), NE = at(x + 1, y - 1), SW = at(x - 1, y + 1), SE = at(x + 1, y + 1)
                            let N2 = at(x, y - 2), S2 = at(x, y + 2), W2 = at(x - 2, y), E2 = at(x + 2, y)
                            var cam: (Float, Float, Float)
                            if c == 0 || c == 2 {
                                let g = (4 * C + 2 * (N + S + E + W) - (N2 + S2 + E2 + W2)) * 0.125
                                let opp = (6 * C + 2 * (NW + NE + SW + SE) - 1.5 * (N2 + S2 + E2 + W2)) * 0.125
                                cam = c == 0 ? (C, g, opp) : (opp, g, C)
                            } else {
                                let hCol = colourAt[(y & 1) * 2 + ((x + 1) & 1)]
                                let horiz = (5 * C + 4 * (E + W) - (NW + NE + SW + SE + E2 + W2) + 0.5 * (N2 + S2)) * 0.125
                                let vert = (5 * C + 4 * (N + S) - (NW + NE + SW + SE + N2 + S2) + 0.5 * (E2 + W2)) * 0.125
                                cam = hCol == 0 ? (horiz, C, vert) : (vert, C, horiz)
                            }
                            var gr = wb[0], gg = wb[1], gb = wb[2]
                            if cols > 1, rows > 1 {
                                let s = shadingGain(sp, cols: cols, rows: rows, area: area, u: bu, v: bv)
                                gr *= s.0
                                gg *= s.1
                                gb *= s.2
                            }
                            let (r, gC, b) = Self.blendClipped(max(cam.0, 0) * gr, max(cam.1, 0) * gg, max(cam.2, 0) * gb,
                                                               gr, gg, gb)
                            let r0 = max(r, 0), g0 = max(gC, 0), b0 = max(b, 0)
                            let lr = (to2020[0] * r0 + to2020[1] * g0 + to2020[2] * b0) * scale
                            let lg = (to2020[3] * r0 + to2020[4] * g0 + to2020[5] * b0) * scale
                            let lb = (to2020[6] * r0 + to2020[7] * g0 + to2020[8] * b0) * scale
                            // b64a: alpha, red, green, blue, 16-bit big-endian.
                            let o = ox * 4
                            dst[o] = UInt16(65535).bigEndian
                            dst[o + 1] = Self.encode(lr)
                            dst[o + 2] = Self.encode(lg)
                            dst[o + 3] = Self.encode(lb)
                        }
                    }
                }
            }
        }

        /** Apple Log (Apple's published curve, as the grade's `appleLogEncode`), as a 16-bit big-endian sample. */
        @inline(__always) static func encode(_ x: Float) -> UInt16 {
            let r0: Float = -0.05641088, rt: Float = 0.01, lc: Float = 47.28711236, lb: Float = 0.00964052
            let lg: Float = 0.08550479, beta: Float = 0.69336945
            let p: Float
            if x >= rt {
                p = lg * log2(x + lb) + beta
            } else if x >= r0 {
                p = lc * (x - r0) * (x - r0)
            } else {
                p = 0
            }
            return UInt16(min(max(p, 0), 1) * 65535 + 0.5).bigEndian
        }

        /** The decoders' blendClipped (render.ts / color_math.h; keep in step): blown highlights go neutral near clip. */
        @inline(__always) static func blendClipped(_ r: Float, _ g: Float, _ b: Float, _ cr: Float, _ cg: Float,
                                                   _ cb: Float) -> (Float, Float, Float) {
            let clr = max(cr, 1e-6), clg = max(cg, 1e-6), clb = max(cb, 1e-6)
            let rMax = max(r / clr, g / clg, b / clb)
            let lowest = min(clr, clg, clb)
            let rMin = min(r, g, b) / lowest
            let u = min(max((rMax - 0.9) / 0.1, 0), 1) * min(max((rMin - 0.5) / 0.3, 0), 1)
            let t = u * u * (3 - 2 * u)
            guard t > 0 else { return (r, g, b) }
            let kr = min(r, lowest), kg = min(g, lowest), kb = min(b, lowest)
            let a0 = 1.7320508 * (r - g), b0 = 2 * b - r - g
            let a1 = 1.7320508 * (kr - kg), b1 = 2 * kb - kr - kg
            let s0 = a0 * a0 + b0 * b0
            let ratio = s0 > 0 ? ((a1 * a1 + b1 * b1) / s0).squareRoot() : 1
            let l = (r + g + b) / 3, a = a0 * ratio / 3, bb = b0 * ratio / 3
            let br = l + 0.8660254 * a - 0.5 * bb, bg = l - 0.8660254 * a - 0.5 * bb, bl = l + bb
            return (r + (br - r) * t, g + (bg - g) * t, b + (bl - b) * t)
        }
    }
}
#endif
