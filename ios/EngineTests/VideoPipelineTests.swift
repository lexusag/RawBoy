import AVFoundation
import CoreVideo
import RawBoyEngine
import Vision
import XCTest

/** Clips the Video mode tests make for themselves. */
enum VideoTestClip {
    /** The writer took nothing for a long time. */
    struct Stuck: Error {}

    /** A clip of [seconds] whose pixels [colour] gives (x, y in 0..1, time), with a tone of [volume] when above 0; the frames [left] are missing in it. */
    static func make(in folder: URL, _ name: String, width: Int = 320, height: Int = 180, fps: Int32 = 30, seconds: Double = 2, volume: Float = 0,
                     without left: Set<Int> = [], _ colour: @escaping (Double, Double, Double) -> SIMD3<Double>) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        if volume > 0 { writer.add(sound) }
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        func appendFrame(_ f: Int) throws {
            if left.contains(f) { return }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let b = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(b, [])
            let row = CVPixelBufferGetBytesPerRow(b)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(b))
            for y in 0..<height {
                let line = base.advanced(by: y * row).assumingMemoryBound(to: Float16.self)
                for x in 0..<width {
                    let c = colour((Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height), Double(f) / Double(fps))
                    line[x * 4] = Float16(c.x)
                    line[x * 4 + 1] = Float16(c.y)
                    line[x * 4 + 2] = Float16(c.z)
                    line[x * 4 + 3] = 1
                }
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            XCTAssertTrue(adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps)))
        }
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
                                               mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)
        func appendSound(at: Int, count n: Int) throws {
            let samples = (0..<n).flatMap { i -> [Float] in
                let v = volume * Float(sin(2 * .pi * 1000 * Double(at + i) / 48_000))
                return [v, v]
            }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 8, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: n * 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            let bb = try XCTUnwrap(block)
            samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: n * 8) }
            var out: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb, formatDescription: try XCTUnwrap(format),
                                                                 sampleCount: n, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 48_000),
                                                                 packetDescriptions: nil, sampleBufferOut: &out)
            XCTAssertTrue(sound.append(try XCTUnwrap(out)))
        }

        // Whichever of the two the writer takes next: it stops taking pictures until the sound has caught up, and the other way round.
        let frames = Int(seconds * Double(fps)), total = volume > 0 ? Int(seconds * 48_000) : 0
        var f = 0, at = 0
        var moved = Date()
        while f < frames || at < total {
            if f < frames, input.isReadyForMoreMediaData {
                try appendFrame(f)
                f += 1
                if f == frames { input.markAsFinished() }
                moved = Date()
            } else if at < total, sound.isReadyForMoreMediaData {
                let n = min(4800, total - at)
                try appendSound(at: at, count: n)
                at += n
                if at == total { sound.markAsFinished() }
                moved = Date()
            } else {
                guard Date().timeIntervalSince(moved) < 20 else {
                    writer.cancelWriting()
                    throw Stuck()
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }
}

/** Video mode's picture and sound pipeline on real AVFoundation and Metal, with clips made here (macOS only). */
final class VideoPipelineTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard VideoGradeRenderer.shared != nil else {
            // The shader is compiled at run time, so a mistake in it shows only here.
            XCTAssertNoThrow(try VideoGradeRenderer())
            throw XCTSkip("No Metal device")
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func makeClip(_ name: String, width: Int = 320, height: Int = 180, fps: Int32 = 30, seconds: Double = 2, volume: Float = 0,
                          without left: Set<Int> = [], _ colour: @escaping (Double, Double, Double) -> SIMD3<Double>) async throws -> URL {
        try await VideoTestClip.make(in: folder, name, width: width, height: height, fps: fps, seconds: seconds, volume: volume, without: left, colour)
    }

    /** With as many sounds read at once as Swift has threads, every one of them once waited for ever and the app stood still. */
    func testManySoundsAreReadAtOnce() async throws {
        let sound = try await makeClip("sound.mov", seconds: 1, volume: 0.3) { _, _, _ in SIMD3(repeating: 0.3) }
        let silent = try await makeClip("silent.mov", seconds: 1) { _, _, _ in SIMD3(repeating: 0.3) }
        let all = Task {
            try await withThrowingTaskGroup(of: Int.self) { group in
                for k in 0..<40 {
                    group.addTask { try await VideoTimeline.monoSamples(k % 8 == 7 ? silent : sound, sampleRate: 16_000).count }
                }
                return try await group.reduce(into: [Int]()) { $0.append($1) }
            }
        }
        let limit = Task {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            XCTFail("Reading the sounds stood still")
            all.cancel()
        }
        let counts = try await all.value
        limit.cancel()
        XCTAssertEqual(counts.filter { $0 == 0 }.count, 5)
        for n in counts where n > 0 { XCTAssertEqual(Double(n), 16_000, accuracy: 1_600) }
    }

    private func material(_ urls: [URL]) async throws -> VideoMaterial {
        var m = VideoMaterial()
        for u in urls { m.media[u.path] = try await VideoMedia.load(u) }
        m.filler = await VideoFiller.media()
        return m
    }

    private func project(_ urls: [URL], _ m: VideoMaterial, width: Int = 320, height: Int = 180) -> VideoProject {
        var p = VideoProject()
        p.automaticSize = false
        p.width = width
        p.height = height
        p.clips = urls.map { VideoClip(path: $0.path, sourceDuration: m.media[$0.path]?.duration ?? 0) }
        return p
    }

    private struct Read {
        var frames: [(time: Double, pixel: (Double, Double) -> SIMD3<Float>, row: (Double) -> [SIMD3<Float>])] = []
        var sound: [Float] = []
    }

    /** A written file's frames in half floats, and its sound. */
    private func read(_ url: URL) async throws -> Read {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let video = try await asset.loadTracks(withMediaType: .video).first
        let out = AVAssetReaderTrackOutput(track: try XCTUnwrap(video), outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf])
        reader.add(out)
        var audio: AVAssetReaderTrackOutput?
        if let track = try await asset.loadTracks(withMediaType: .audio).first {
            let a = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(a)
            audio = a
        }
        XCTAssertTrue(reader.startReading(), "\(String(describing: reader.error))")
        var result = Read()
        while let s = out.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetImageBuffer(s) else { continue }
            let p = Self.pixels(b)
            result.frames.append((CMSampleBufferGetPresentationTimeStamp(s).seconds, p.at, p.row))
        }
        while let s = audio?.copyNextSampleBuffer() { result.sound += VideoExporter.floats(s) }
        return result
    }

    /** A half-float or BGRA buffer's pixels, copied out. */
    private static func pixels(_ b: CVPixelBuffer) -> (at: (Double, Double) -> SIMD3<Float>, row: (Double) -> [SIMD3<Float>]) {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        var all = [SIMD3<Float>](repeating: .zero, count: w * h)
        guard let base = CVPixelBufferGetBaseAddress(b) else { return ({ _, _ in .zero }, { _ in [] }) }
        let half = CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_64RGBAHalf
        for y in 0..<h {
            let line = base.advanced(by: y * row)
            for x in 0..<w {
                if half {
                    let p = line.assumingMemoryBound(to: Float16.self)
                    all[y * w + x] = SIMD3(Float(p[x * 4]), Float(p[x * 4 + 1]), Float(p[x * 4 + 2]))
                } else {
                    let p = line.assumingMemoryBound(to: UInt8.self)
                    all[y * w + x] = SIMD3(Float(p[x * 4 + 2]), Float(p[x * 4 + 1]), Float(p[x * 4])) / 255
                }
            }
        }
        return ({ x, y in all[min(h - 1, Int(y * Double(h))) * w + min(w - 1, Int(x * Double(w)))] },
                { y in Array(all[(min(h - 1, Int(y * Double(h))) * w)..<((min(h - 1, Int(y * Double(h))) + 1) * w)]) })
    }

    private func export(_ p: VideoProject, _ m: VideoMaterial, _ s: VideoExportSettings, even: Bool = false, name: String = "out") async throws -> URL {
        let t = try VideoTimeline.build(p, m, deep: s.writesTenBit)
        let url = folder.appendingPathComponent(name + "." + s.codec.fileExtension)
        _ = try await VideoExporter().export(t, project: p, settings: s, range: CMTimeRange(start: .zero, duration: t.duration), evenLoudness: even,
                                             to: url) { _, _ in }
        return url
    }

    /** The timeline's frame at [t], drawn as the player draws it. */
    private func frame(_ p: VideoProject, _ m: VideoMaterial, at t: Double, aids: VideoPreviewAids = VideoPreviewAids(),
                       allowStaleBetween: Bool = false) async throws
        -> (at: (Double, Double) -> SIMD3<Float>, row: (Double) -> [SIMD3<Float>]) {
        let built = try VideoTimeline.build(p, m, aids: aids, allowStaleBetween: allowStaleBetween)
        let g = AVAssetImageGenerator(asset: built.composition)
        g.videoComposition = built.videoComposition
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        let image = try await g.image(at: VideoTimeline.time(t)).image
        let w = image.width, h = image.height
        let c = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let data = try XCTUnwrap(c.data).assumingMemoryBound(to: UInt8.self)
        var all = [SIMD3<Float>](repeating: .zero, count: w * h)
        for i in all.indices { all[i] = SIMD3(Float(data[i * 4]), Float(data[i * 4 + 1]), Float(data[i * 4 + 2])) / 255 }
        return ({ x, y in all[min(h - 1, Int(y * Double(h))) * w + min(w - 1, Int(x * Double(w)))] },
                { y in Array(all[(min(h - 1, Int(y * Double(h))) * w)..<((min(h - 1, Int(y * Double(h))) + 1) * w)]) })
    }

    private func assertNear(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ accuracy: Float, _ what: String = "", line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, "red \(what): \(a) \(b)", line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, "green \(what): \(a) \(b)", line: line)
        XCTAssertEqual(a.z, b.z, accuracy: accuracy, "blue \(what): \(a) \(b)", line: line)
    }

    // MARK: Skin retouch

    /**
     * Blemishes on a drawn face fade, while its eyes, the edge of its hair and everything around it stay, whatever the clip was
     * recorded as and however it is turned; at 0 nothing changes at all.
     */
    func testSkinIsSmoothedAndNothingElse() throws {
        let renderer = try XCTUnwrap(VideoGradeRenderer.shared)
        let w = 960, h = 540, cx = 480.0, cy = 260.0, half = 120.0, high = 160.0
        // Spots 12 pixels apart everywhere, a quarter of a stop darker: on the face, on the wall and in the eyes.
        func colour(_ x: Double, _ y: Double, log: Bool) -> SIMD3<Double> {
            let fx = (x - cx) / half, fy = (y - cy) / high
            var c = SIMD3(0.35, 0.5, 0.65)
            if fx * fx + fy * fy < 1 { c = fy < -0.75 ? SIMD3(0.2, 0.13, 0.1) : SIMD3(0.82, 0.62, 0.53) }
            for side in [-0.42, 0.42] where abs(fx - side) < 0.15 && abs(fy + 0.25) < 0.08 { c = SIMD3(0.15, 0.2, 0.25) }
            let sx = x.truncatingRemainder(dividingBy: 12) - 6, sy = y.truncatingRemainder(dividingBy: 12) - 6
            if sx * sx + sy * sy >= 5 { return c }
            return log ? c - SIMD3(repeating: 0.022) : c * 0.93
        }
        func picture(log: Bool) throws -> MTLTexture {
            let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let c = colour(Double(x), Double(y), log: log), i = y * context.bytesPerRow + x * 4
                    data[i] = UInt8((c.z * 255).rounded())
                    data[i + 1] = UInt8((c.y * 255).rounded())
                    data[i + 2] = UInt8((c.x * 255).rounded())
                    data[i + 3] = 255
                }
            }
            return try XCTUnwrap(renderer.texture(of: context))
        }
        let plain = try picture(log: false), log = try picture(log: true)
        let long = Double(w)
        let face = VideoFaceDraw(pose: VideoFacePose(middle: .init(cx / long, cy / long), halfWidth: half / long, halfHeight: high / long), weight: 1)
        func draw(_ amount: Float, source: VideoSourceFormat = .rec709, turns: Int = 0, divider: Double = 0) throws -> (Int, Int) -> SIMD3<Float> {
            var layer = VideoLayerDraw(source: .photo(source == .rec709 ? plain : log), grade: ResolvedVideoGrade(VideoGrade(), source: source), turns: turns)
            layer.faces = [face]
            layer.retouch = amount
            let (ow, oh) = turns % 2 == 0 ? (w, h) : (h, w)
            let b = try XCTUnwrap(renderer.still([layer], width: ow, height: oh, aids: VideoPreviewAids(divider: divider)))
            CVPixelBufferLockBaseAddress(b, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            let row = CVPixelBufferGetBytesPerRow(b), p = try XCTUnwrap(CVPixelBufferGetBaseAddress(b)).assumingMemoryBound(to: UInt8.self)
            let all = Array(UnsafeBufferPointer(start: p, count: row * oh))
            // Asked for by the place in the stored picture.
            return { x, y in
                let i = turns == 1 ? x * row + (h - 1 - y) * 4 : y * row + x * 4
                return SIMD3(Float(all[i + 2]), Float(all[i + 1]), Float(all[i]))
            }
        }
        /** How much the brightness varies around a place. */
        func spots(_ at: (Int, Int) -> SIMD3<Float>, _ x: Int, _ y: Int, _ r: Int = 18) -> Float {
            var v: [Float] = []
            for j in (y - r)..<(y + r) { for i in (x - r)..<(x + r) { v.append(at(i, j).y) } }
            let mean = v.reduce(0, +) / Float(v.count)
            return (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(v.count)).squareRoot()
        }
        let cheek = (Int(cx), Int(cy) + 20), wall = (120, 260), eye = (Int(cx - 0.42 * half), Int(cy - 0.25 * high))
        let kinds: [(VideoSourceFormat, Int)] = [(.rec709, 0), (.rec709, 1), (.appleLog, 0), (.hlg, 0)]
        for (source, turns) in kinds {
            let name = "\(source) \(turns)"
            let before = try draw(0, source: source, turns: turns), after = try draw(1, source: source, turns: turns)
            let was = spots(before, cheek.0, cheek.1), now = spots(after, cheek.0, cheek.1)
            print("VIDEO-TEST retouch \(name): spots \(was) -> \(now)")
            XCTAssertGreaterThan(was, 1, name)
            XCTAssertLessThan(now, was * 0.6, name)
            // As light as it was, and of the same colour.
            let (a, b) = (before(cheek.0 + 6, cheek.1 + 6), after(cheek.0 + 6, cheek.1 + 6))
            XCTAssertLessThan(abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z), 18, name)
            for j in -5...5 { for i in -5...5 { XCTAssertEqual(before(eye.0 + i, eye.1 + j), after(eye.0 + i, eye.1 + j), name) } }
            for j in stride(from: 0, to: h, by: 7) { for i in stride(from: 0, to: 300, by: 7) { XCTAssertEqual(before(i, j), after(i, j), name) } }
            XCTAssertGreaterThan(spots(after, wall.0, wall.1), 1, name)
            // The hairline is as sharp as it was.
            let line = Int(cy - 0.75 * high)
            let step = { (at: (Int, Int) -> SIMD3<Float>) in at(Int(cx) + 5, line + 4).y - at(Int(cx) + 5, line - 4).y }
            XCTAssertGreaterThan(step(after), step(before) * 0.85, name)
        }
        // Half of it does less.
        let whole = spots(try draw(1), cheek.0, cheek.1), some = spots(try draw(0.4), cheek.0, cheek.1)
        XCTAssertGreaterThan(some, whole)
        // Left of the divider the clip is as recorded.
        let before = try draw(0), split = try draw(1, divider: 0.6), after = try draw(1)
        XCTAssertEqual(spots(split, cheek.0, cheek.1), spots(before, cheek.0, cheek.1))
        XCTAssertEqual(split(585, cheek.1), after(585, cheek.1))
    }

    /** A 4K frame with a large face, retouched: quick enough to play. */
    func testRetouchIsQuickEnoughToPlay() throws {
        let renderer = try XCTUnwrap(VideoGradeRenderer.shared)
        let context = try XCTUnwrap(CGContext(data: nil, width: 3840, height: 2160, bitsPerComponent: 8, bytesPerRow: 3840 * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.6, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 3840, height: 2160))
        var layer = VideoLayerDraw(source: .photo(try XCTUnwrap(renderer.texture(of: context))))
        layer.faces = [VideoFaceDraw(pose: VideoFacePose(middle: .init(0.5, 0.28), halfWidth: 0.1, halfHeight: 0.13), weight: 1)]
        func time() -> Double {
            let start = Date()
            for _ in 0..<10 { _ = renderer.still([layer], width: 3840, height: 2160) }
            return Date().timeIntervalSince(start) * 100
        }
        _ = time()
        let none = time()
        layer.retouch = 1
        _ = time()
        let ms = time()
        print(String(format: "VIDEO-TEST 4K frame, retouch: %.1f ms (without %.1f)", ms, none))
        XCTAssertLessThan(ms, 200)
    }

    /** A clip without anybody in it is looked through once. */
    func testClipsAreLookedThroughForFaces() async throws {
        let url = try await makeClip("nobody.mov") { x, y, _ in SIMD3(0.3 + 0.2 * x, 0.5, 0.4 + 0.3 * y) }
        let m = try await material([url])
        let media = try XCTUnwrap(m.media[url.path])
        let faces = try VideoFaceFinder.analyse(media, from: 0, to: 1, known: nil, work: VideoWork())
        XCTAssertGreaterThan(faces.times.count, 12)
        XCTAssertFalse(faces.any(from: 0, to: 1))
        XCTAssertTrue(faces.missing(from: 0, to: 1).isEmpty)
        let more = try VideoFaceFinder.analyse(media, from: 0, to: media.duration, known: faces, work: VideoWork())
        XCTAssertGreaterThan(more.times.count, faces.times.count)
        XCTAssertEqual(more.spans.count, 1)
        XCTAssertEqual(try VideoFaceFinder.analyse(media, from: 0, to: media.duration, known: nil, work: VideoWork()), more)
        let stopped = VideoWork()
        stopped.cancel()
        XCTAssertThrowsError(try VideoFaceFinder.analyse(try XCTUnwrap(m.media[url.path]), from: 0, to: media.duration + 1, known: more, work: stopped))
    }

    // MARK: 10 bits

    func testTenBitExportsKeepLevelsAndSteps() async throws {
        // A sky: from 0.40 to 0.46 across the frame, about 15 steps in 8 bits and 60 in 10.
        let url = try await makeClip("sky.mov", width: 1280, height: 64, seconds: 0.5) { x, _, _ in SIMD3(repeating: 0.4 + 0.06 * x) }
        let m = try await material([url])
        let p = project([url], m, width: 1280, height: 64)
        func steps(_ row: [SIMD3<Float>]) -> Int { Set(row.map { Int(($0.y * 4096).rounded()) }).count }
        for s in [VideoExportSettings(codec: .proRes422HQ, rateMode: .quality), VideoExportSettings(codec: .hevc, rateMode: .bitrate, bitrateMbps: 20)] {
            let r = try await read(try await export(p, m, s, name: s.codec.rawValue))
            XCTAssertEqual(r.frames.count, 15)
            let f = try XCTUnwrap(r.frames.dropFirst(3).first)
            for x in [0.1, 0.5, 0.9] { assertNear(f.pixel(x, 0.5), SIMD3(repeating: Float(0.4 + 0.06 * x)), 0.004, "\(s.codec) \(x)") }
            print("VIDEO-TEST \(s.codec) steps \(steps(f.row(0.5)))")
            XCTAssertGreaterThan(steps(f.row(0.5)), 35, "\(s.codec)")
        }
        // The 8-bit way for comparison, and that its levels agree.
        let e = try await read(try await export(p, m, VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 20), name: "eight"))
        assertNear(e.frames[3].pixel(0.5, 0.5), SIMD3(repeating: 0.43), 0.006)
        let track = try await AVURLAsset(url: folder.appendingPathComponent("hevc.mp4")).loadTracks(withMediaType: .video)[0]
        let format = try await track.load(.formatDescriptions)[0]
        XCTAssertEqual(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
                       kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
        XCTAssertEqual((CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber)?.intValue ?? 10, 10)
    }

    func testBroadcastRateWritesEveryFrame() async throws {
        let url = try await makeClip("a.mov", seconds: 2) { _, _, t in SIMD3(repeating: t / 2) }
        let m = try await material([url])
        var p = project([url], m)
        p.fps = 29.97
        let out = try await export(p, m, VideoExportSettings(codec: .hevc, rateMode: .bitrate, bitrateMbps: 5))
        let track = try await AVURLAsset(url: out).loadTracks(withMediaType: .video)[0]
        let rate = try await track.load(.nominalFrameRate)
        XCTAssertEqual(Double(rate), 30_000 / 1001, accuracy: 0.02)
        let frames = try await read(out).frames.count
        XCTAssertEqual(Double(frames), 60, accuracy: 1)
    }

    // MARK: Timeline

    func testFreezeRampHiddenAndTransitions() async throws {
        let ramp = try await makeClip("ramp.mov", seconds: 4) { _, _, t in SIMD3(repeating: t / 4) }
        let red = try await makeClip("red.mov", seconds: 2) { _, _, _ in SIMD3(0.8, 0.1, 0.1) }
        let m = try await material([ramp, red])
        var p = project([ramp, red, red], m)
        p.clips[1].hidden = true
        var hold = p.clips[0]
        hold.id = UUID()
        hold.sourceIn = 2
        hold.hold = 1.5
        p.clips.insert(hold, at: 1)
        XCTAssertEqual(p.duration, 7.5, accuracy: 0.01)
        let a = try await frame(p, m, at: 1)
        assertNear(a.at(0.5, 0.5), SIMD3(repeating: 0.25), 0.02, "plain")
        for t in [4.1, 4.8, 5.4] {
            let f = try await frame(p, m, at: t)
            assertNear(f.at(0.5, 0.5), SIMD3(repeating: 0.5), 0.02, "held \(t)")
        }
        let r = try await frame(p, m, at: 6)
        assertNear(r.at(0.5, 0.5), SIMD3(0.8, 0.1, 0.1), 0.03, "after the hidden clip")
        // The ramp shows each source moment when the model says it does.
        p.clips[0].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.25, from: 0, to: 4)
        for t in [0.5, 2, 4, 6] {
            let f = try await frame(p, m, at: t)
            assertNear(f.at(0.5, 0.5), SIMD3(repeating: Float(p.clips[0].sourceTime(at: t) / 4)), 0.02, "ramp \(t)")
        }
        p.clips[0].ramp = nil
        // Halfway through each transition.
        p.clips.remove(at: 1)
        for kind in VideoTransitionKind.allCases where kind != .cut {
            p.clips[2].transition = VideoTransition(kind: kind, duration: 1)
            let at = p.starts[2] + 0.5
            let f = try await frame(p, m, at: at)
            let old = SIMD3<Float>(repeating: Float((4 - 0.5) / 4)), new = SIMD3<Float>(0.8, 0.1, 0.1)
            switch kind {
            case .fade, .zoom: assertNear(f.at(0.5, 0.5), (old + new) / 2, 0.04, kind.rawValue)
            case .dip: XCTAssertLessThan(f.at(0.5, 0.5).x, 0.1, kind.rawValue)
            case .white: XCTAssertGreaterThan(f.at(0.5, 0.5).y, 0.9, kind.rawValue)
            case .push: assertNear(f.at(0.8, 0.5), new, 0.03, kind.rawValue); assertNear(f.at(0.2, 0.5), old, 0.03, kind.rawValue)
            case .wipe: assertNear(f.at(0.2, 0.5), new, 0.03, kind.rawValue); assertNear(f.at(0.8, 0.5), old, 0.03, kind.rawValue)
            case .leak, .flare: XCTAssertGreaterThan(f.at(0.5, 0.5).x, ((old + new) / 2).x - 0.02, kind.rawValue)
            case .cut: break
            }
        }
    }

    // MARK: Framing

    func testFitOverBlurCropAndTrackedFrame() async throws {
        // Left third red, middle green, right blue; a white square runs along the middle.
        let url = try await makeClip("bars.mov", seconds: 2) { x, y, t in
            if abs(x - (0.2 + 0.3 * t)) < 0.05, abs(y - 0.5) < 0.1 { return SIMD3(1, 1, 1) }
            return x < 0.33 ? SIMD3(0.7, 0.1, 0.1) : x < 0.66 ? SIMD3(0.1, 0.6, 0.1) : SIMD3(0.1, 0.1, 0.7)
        }
        let m = try await material([url])
        var p = project([url], m, width: 180, height: 320)
        p.clips[0].fill = .colour
        p.background = "#336699"
        var f = try await frame(p, m, at: 1)
        assertNear(f.at(0.5, 0.1), SIMD3(0.2, 0.4, 0.6), 0.02, "colour above")
        assertNear(f.at(0.1, 0.45), SIMD3(0.7, 0.1, 0.1), 0.03, "whole picture")
        assertNear(f.at(0.9, 0.45), SIMD3(0.1, 0.1, 0.7), 0.03, "whole picture")
        p.clips[0].fill = .blur
        f = try await frame(p, m, at: 1)
        let above = f.at(0.5, 0.05)
        XCTAssertGreaterThan(above.y, above.x, "the blurred middle is green: \(above)")
        XCTAssertLessThan(above.y, 0.6)
        p.clips[0].fill = .crop
        p.clips[0].follow = VideoTrack(points: (0...20).map { VideoTrackPoint(t: Double($0) / 10, x: 0.2 + 0.03 * Double($0), y: 0.5, w: 0.1, h: 0.2) })
        p.clips[0].followOn = true
        for t in [0.6, 1.0, 1.4] {
            f = try await frame(p, m, at: t)
            assertNear(f.at(0.5, 0.5), SIMD3(1, 1, 1), 0.03, "followed \(t)")
        }
        // Turned and mirrored, the picture is what the person sees.
        p = project([url], m, width: 180, height: 320)
        p.clips[0].turns = 1
        f = try await frame(p, m, at: 0)
        assertNear(f.at(0.5, 0.1), SIMD3(0.7, 0.1, 0.1), 0.03, "turned right: the left side is on top")
        p.clips[0].turns = 0
        p.clips[0].flip = true
        p.width = 320
        p.height = 180
        f = try await frame(p, m, at: 0)
        assertNear(f.at(0.1, 0.1), SIMD3(0.1, 0.1, 0.7), 0.03, "mirrored")
    }

    /** Every look with every type of its light, as a cover over [track]. */
    private func everyLook(_ track: VideoTrack) -> [(name: String, cover: VideoCover)] {
        var out: [(name: String, cover: VideoCover)] = []
        for blur in [0.006, 0.022, 0.08] {
            var c = VideoCover.new(.blur, track, at: 0)
            c.blur = blur
            c.blades = blur == 0.08 ? 6 : 0
            out.append(("blur \(blur)", c))
        }
        for type in Censor.leakTypes {
            var c = VideoCover.new(.leak, track, at: 0)
            c.leak = VideoCoverLeak(Censor.leak(type, seed: 0.37))
            out.append(("leak \(type)", c))
        }
        for type in Censor.flareTypes {
            var c = VideoCover.new(.flare, track, at: 0)
            c.flare = VideoCoverFlare(Censor.flare(type, seed: 0.61))
            out.append(("flare \(type)", c))
        }
        return out
    }

    func testCoversLetNothingThrough() async throws {
        // Two clips that differ only in what a box holds: a black and white pattern, and its negative. Under a cover both
        // have to look the same.
        let inside: (Double, Double) -> Bool = { abs($0 - 0.5) < 0.12 && abs($1 - 0.5) < 0.2 }
        for cell in [12, 24] {
            var urls: [URL] = []
            for side in 0...1 {
                urls.append(try await makeClip("secret-\(cell)-\(side).mov", width: 640, height: 360, seconds: 0.5) { x, y, _ in
                    guard inside(x, y) else { return SIMD3(repeating: 0.5) }
                    return SIMD3(repeating: (Int(x * 640) / cell + Int(y * 360) / cell) % 2 == side ? 0.95 : 0.05)
                })
            }
            let m = try await material(urls)
            /** The largest difference inside the box, and the picture's far corner. */
            func compare(_ covers: [VideoCover]) async throws -> (secret: Float, corner: SIMD3<Float>) {
                var rows: [[SIMD3<Float>]] = [], corner = SIMD3<Float>()
                for u in urls {
                    var p = project([u], m, width: 640, height: 360)
                    p.clips[0].covers = covers
                    let f = try await frame(p, m, at: 0.2)
                    rows.append(stride(from: 0.31, to: 0.69, by: 0.02).flatMap { Array(f.row($0)[245..<395]) })
                    corner = f.at(0.02, 0.95)
                }
                return (zip(rows[0], rows[1]).map { ($0 - $1).max() }.max() ?? 1, corner)
            }
            let open = try await compare([])
            XCTAssertGreaterThan(open.secret, 0.8)
            let track = VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.24, h: 0.4)])
            for (name, var cover) in everyLook(track) {
                cover.size = 1.5
                let c = try await compare([cover])
                print("VIDEO-TEST cover \(name) cells \(cell) difference \(c.secret)")
                XCTAssertLessThan(c.secret, cell == 12 ? 0.05 : 0.12, "\(name), cells of \(cell)")
                if cover.kind == .blur { assertNear(c.corner, open.corner, 0.02, "outside \(name)") }
            }
            // A second cover whose soft edge lies across the first mustn't bring back what that one hides, whichever is on top.
            for first in VideoCoverKind.allCases {
                for second in VideoCoverKind.allCases {
                    var a = VideoCover.new(first, track, at: 0)
                    a.size = 1.5
                    var b = VideoCover.new(second, VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.15, y: 0.5, w: 0.4, h: 0.7)]), at: 0)
                    b.size = 1.5
                    b.edge = 100
                    for (order, covers) in [("over", [a, b]), ("under", [b, a])] {
                        let c = try await compare(covers)
                        print("VIDEO-TEST \(second) edge \(order) \(first), cells \(cell) difference \(c.secret)")
                        XCTAssertLessThan(c.secret, cell == 12 ? 0.05 : 0.12, "\(second) edge \(order) \(first), cells of \(cell)")
                    }
                }
            }
        }
    }

    func testCoversFollowInEveryPicture() async throws {
        // Flat, HLG and ordinary signals, turned and mirrored: the dot under the cover is gone, the one beside it stays.
        // The dots are about three stops over the wall in each of them; 0.75 in a flat signal would be a lamp, which stays a
        // bright disc behind a lens however far out of focus it is.
        func dots(_ name: String, _ level: Double) async throws -> URL {
            try await makeClip(name, width: 640, height: 360, seconds: 0.5) { x, y, _ in
                let near = hypot((x - 0.25) * 16 / 9, y - 0.3) < 0.02 || hypot((x - 0.75) * 16 / 9, y - 0.7) < 0.02
                return SIMD3(repeating: near ? level : 0.3)
            }
        }
        let ordinary = try await dots("dots.mov", 0.75), flat = try await dots("dots-flat.mov", 0.5)
        let m = try await material([ordinary, flat])
        for source in [VideoSourceFormat.rec709, .appleLog, .hlg, .sLog3Cine, .fLog2, .nLog] {
            let url = source == .rec709 || source == .hlg ? ordinary : flat
            for kind in VideoCoverKind.allCases {
                for turns in 0..<4 {
                    for flip in [false, true] {
                        var p = turns % 2 == 0 ? project([url], m, width: 640, height: 360) : project([url], m, width: 360, height: 640)
                        p.clips[0].grade.source = source
                        // As the app does it: found in the picture as it was, then turned and mirrored.
                        var c = VideoCover.new(kind, VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.25, y: 0.3, w: 0.09, h: 0.16)]), at: 0).turned(turns)
                        c.leak.type = "blob"
                        p.clips[0].turns = turns
                        p.clips[0].flip = flip
                        if flip { c = c.mirrored }
                        func place(_ x: Double, _ y: Double) -> (Double, Double) {
                            var q = VideoTrack(points: [VideoTrackPoint(t: 0, x: x, y: y, w: 0, h: 0)]).turned(turns)
                            if flip { q = q.mirrored }
                            return (q.points[0].x, q.points[0].y)
                        }
                        let (hx, hy) = place(0.25, 0.3), (ox, oy) = place(0.75, 0.7), (bx, by) = place(0.75, 0.2)
                        let name = "\(source) \(kind) turned \(turns) mirrored \(flip)"
                        var f = try await frame(p, m, at: 0.2)
                        let before = f.at(hx, hy).y - f.at(bx, by).y
                        XCTAssertGreaterThan(before, 0.05, name)
                        p.clips[0].covers = [c]
                        f = try await frame(p, m, at: 0.2)
                        if kind == .blur {
                            // A lens blur of a grey wall with a small dot on it is about the wall.
                            XCTAssertLessThan(f.at(hx, hy).y - f.at(bx, by).y, 0.35 * before, name)
                            XCTAssertGreaterThan(f.at(ox, oy).y - f.at(bx, by).y, 0.9 * before, name)
                        } else {
                            XCTAssertGreaterThan(f.at(hx, hy).y, f.at(bx, by).y + 0.1, "\(name): the light lies on it")
                        }
                    }
                }
            }
        }
    }

    func testSixteenCoversAreAllDrawn() async throws {
        let url = try await makeClip("sixteen.mov", width: 640, height: 360, seconds: 0.5) { x, y, _ in
            SIMD3(repeating: (Int(x * 640) / 6 + Int(y * 360) / 6) % 2 == 0 ? 0.8 : 0.1)
        }
        let m = try await material([url])
        var p = project([url], m, width: 640, height: 360)
        var places: [(x: Double, y: Double)] = []
        for row in 0..<4 {
            let y: Double = 0.14 + 0.24 * Double(row)
            for column in 0..<4 {
                let x: Double = 0.14 + 0.24 * Double(column)
                places.append((x: x, y: y))
            }
        }
        p.clips[0].covers = places.map { VideoCover.new(.blur, VideoTrack(points: [VideoTrackPoint(t: 0, x: $0.x, y: $0.y, w: 0.1, h: 0.16)]), at: 0) }
        // One that has nothing to cover now.
        p.clips[0].covers[15].track = VideoTrack(points: [VideoTrackPoint(t: 0, x: places[15].x, y: places[15].y, w: 0, h: 0)])
        let f = try await frame(p, m, at: 0.2)
        func contrast(_ c: (x: Double, y: Double)) -> Float {
            let row = f.row(c.y)[(Int(c.x * 640) - 12)..<(Int(c.x * 640) + 12)].map(\.y)
            return (row.max() ?? 1) - (row.min() ?? 0)
        }
        for k in 0..<15 { XCTAssertLessThan(contrast(places[k]), 0.12, "cover \(k)") }
        XCTAssertGreaterThan(contrast(places[15]), 0.5)
        XCTAssertEqual(VideoCover.most, 16)
    }

    /**
     * How long covers take on a 4K frame, and with RAWBOY_COVER_OUT=<folder> pictures of every look over
     * RAWBOY_COVER_PHOTO, to be judged by eye. RAWBOY_COVER_AT: where (x,y,w,h of the picture), several with ; between them.
     */
    func testCoversAreQuickEnoughToPlay() async throws {
        let renderer = try XCTUnwrap(VideoGradeRenderer.shared)
        let environment = ProcessInfo.processInfo.environment
        var source: MTLTexture?, size = (w: 3840, h: 2160)
        if let path = environment["RAWBOY_COVER_PHOTO"], let image = VideoStill.image(URL(fileURLWithPath: path), maxSide: 3840) {
            source = renderer.photo(path, maxSide: 3840)
            size = (image.width, image.height)
        } else if let c = CGContext(data: nil, width: size.w, height: size.h, bitsPerComponent: 8, bytesPerRow: size.w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            c.setFillColor(CGColor(gray: 0.4, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: size.w, height: size.h))
            source = renderer.texture(of: c)
        }
        let picture = try XCTUnwrap(source)
        let given = (environment["RAWBOY_COVER_AT"] ?? "").split(separator: ";").compactMap { at -> VideoTrack? in
            let v = at.split(separator: ",").compactMap { Double($0) }
            return v.count == 4 ? VideoTrack(points: [VideoTrackPoint(t: 0, x: v[0], y: v[1], w: v[2], h: v[3])]) : nil
        }
        let tracks = given.isEmpty ? [VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.45, y: 0.4, w: 0.12, h: 0.24)])] : given
        let track = tracks[0]
        func draw(_ covers: [VideoCover], _ times: Int) -> (ms: Double, frame: CVPixelBuffer?) {
            var layer = VideoLayerDraw(source: .photo(picture))
            layer.covers = covers.compactMap { $0.draw(at: 0, light: $0.track) }
            var out: CVPixelBuffer?
            let start = Date()
            for _ in 0..<times { out = renderer.still([layer], width: size.w, height: size.h) }
            return (Date().timeIntervalSince(start) * 1000 / Double(times), out)
        }
        _ = draw(everyLook(track).map(\.cover), 2)
        let none = draw([], 10).ms
        for (name, cover) in everyLook(track) {
            let all = tracks.map { t in
                var c = cover
                c.track = t
                c.faceLight(at: 0)
                return c
            }
            let (ms, out) = draw(all, 10)
            print(String(format: "VIDEO-TEST 4K frame, cover %@: %.1f ms (without %.1f)", name, ms, none))
            XCTAssertLessThan(ms, 200, name)
            if let folder = environment["RAWBOY_COVER_OUT"], let out {
                let image = CIImage(cvPixelBuffer: out, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
                    .transformed(by: CGAffineTransform(scaleX: 1600 / Double(size.w), y: 1600 / Double(size.w)))
                try CIContext().writeJPEGRepresentation(of: image, to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).jpg"),
                                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            }
        }
        print(String(format: "VIDEO-TEST 4K frame, eight lens blurs: %.1f ms", draw([VideoCover](repeating: everyLook(track)[1].cover, count: 8), 10).ms))
    }

    /** Somebody in a blue shirt, drawn, [n] × [n]: row by row from the top. */
    private func figure(_ n: Int) -> [SIMD3<Float>] {
        var picture = [SIMD3<Float>](repeating: .zero, count: n * n)
        func put(_ colour: SIMD3<Float>, _ inside: (Float, Float) -> Bool) {
            for j in 0..<n {
                for i in 0..<n {
                    let x = (Float(i) + 0.5) / Float(n), y = (Float(j) + 0.5) / Float(n)
                    if inside(x, y) { picture[j * n + i] = colour * (0.85 + 0.3 * (1 - x)) }
                }
            }
        }
        func disc(_ cx: Float, _ cy: Float, _ rx: Float, _ ry: Float) -> (Float, Float) -> Bool {
            { x, y in ((x - cx) / rx) * ((x - cx) / rx) + ((y - cy) / ry) * ((y - cy) / ry) < 1 }
        }
        for j in 0..<n {
            for i in 0..<n {
                let x = (Float(i) + 0.5) / Float(n), y = (Float(j) + 0.5) / Float(n)
                picture[j * n + i] = SIMD3(0.55 + 0.2 * y, 0.62 + 0.15 * y, 0.7 + 0.1 * x)
            }
        }
        let skin = SIMD3<Float>(0.85, 0.62, 0.5)
        put(SIMD3(0.22, 0.13, 0.08), disc(0.5, 0.25, 0.15, 0.19))
        put(skin) { x, y in abs(x - 0.5) < 0.06 && y > 0.35 && y < 0.55 }
        let shirt = disc(0.5, 0.82, 0.33, 0.36)
        put(SIMD3(0.15, 0.25, 0.55)) { x, y in shirt(x, y) && y > 0.46 }
        put(skin, disc(0.5, 0.46, 0.1, 0.09))
        put(skin, disc(0.5, 0.27, 0.105, 0.145))
        for side in [Float(-1), 1] {
            put(SIMD3(0.1, 0.08, 0.08), disc(0.5 + side * 0.04, 0.25, 0.016, 0.009))
            put(SIMD3(0.2, 0.12, 0.08), disc(0.5 + side * 0.04, 0.225, 0.022, 0.005))
            put(skin, disc(0.5 + side * 0.3, 0.75, 0.05, 0.25))
        }
        put(SIMD3(0.7, 0.25, 0.25), disc(0.5, 0.345, 0.035, 0.01))
        put(SIMD3(0.75, 0.5, 0.4), disc(0.5, 0.3, 0.012, 0.02))
        return picture
    }

    /** [picture] as an image, [light] times as bright. */
    private func image(_ picture: [SIMD3<Float>], width: Int, light: Float = 1) throws -> CGImage {
        let bytes = picture.flatMap { c in [c.x, c.y, c.z].map { UInt8(min(255, max(0, ($0 * light * 255).rounded()))) } + [255] }
        return try XCTUnwrap(CGImage(width: width, height: picture.count / width, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                     provider: XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /** The model that tells skin from clothes, on a drawn figure: what TensorFlow Lite sees in it (tools/clothes_parsing prints that). */
    func testTheModelTellsSkinFromClothes() throws {
        let n = 256
        let kinds = try XCTUnwrap(VideoFabricFinder.kinds(image(figure(n), width: n)), "the model is in the app").map(\.rawValue)
        var shares = [Double](repeating: 0, count: 6)
        for k in kinds { shares[k] += 1 / Double(kinds.count) }
        print("VIDEO-TEST kinds \(shares)")
        for (share, should) in zip(shares, [0.91, 0, 0.033, 0.011, 0.039, 0.007]) { XCTAssertEqual(share, should, accuracy: 0.012) }
        let expected = ["0000000000000000", "0000000500000000", "0000000000000000", "0000000000000000", "0000000000000000", "0000000000000000",
                        "0000000330000000", "0000002222000000", "0000044224400000", "0000400440040000", "0000000000042000", "0000000000002000",
                        "0000000000000000", "0000000000000000", "0000000000000000", "0000000000000000"].joined()
        let seen = (0..<256).map { String(kinds[(8 + 16 * ($0 / 16)) * n + 8 + 16 * ($0 % 16)]) }.joined()
        XCTAssertGreaterThanOrEqual(zip(seen, expected).filter { $0 == $1 }.count, 250, seen)
    }

    /** Where it looks: the figure stands off the middle, so that a picture turned or mirrored the wrong way shows the wall there. */
    func testSkinIsSeenWhereItIsWhicheverWayThePictureLies() throws {
        let n = 512, w = 800, h = 600
        let drawn = figure(n)
        var picture = (0..<w * h).map { SIMD3<Float>(0.55 + 0.2 * Float($0 / w) / Float(h), 0.62 + 0.15 * Float($0 / w) / Float(h), 0.7 + 0.1 * Float($0 % w) / Float(w)) }
        for j in 0..<n { for i in 0..<n { picture[(h - n + j) * w + 20 + i] = drawn[j * n + i] } }
        // The bare neck, and the same place on the other side.
        let neck = VideoRect(x: 0.3075, y: 0.5143, w: 0.075, h: 0.0667), wall = VideoRect(x: 0.6175, y: 0.5143, w: 0.075, h: 0.0667)
        // In half the light and less the model alone sees nobody.
        for light in [Float(1), 0.3, 0.1] {
            let there = VideoFabricFinder(try image(picture, width: w, light: light), turns: 0, flip: false)
            XCTAssertEqual(try XCTUnwrap(there.share(.chest, neck, seen: true), "\(light)"), 0, accuracy: 0.1)
            XCTAssertEqual(try XCTUnwrap(there.share(.chest, neck, seen: false), "\(light)"), 0, accuracy: 0.1)
            XCTAssertNil(there.share(.chest, wall, seen: true), "a body was seen there, so it may be missed: \(light)")
            XCTAssertEqual(there.share(.chest, wall, seen: false), 1, "nobody is there any more: \(light)")
        }
        XCTAssertNil(VideoFabricFinder(try image(picture, width: w, light: 0.02), turns: 0, flip: false).share(.chest, wall, seen: false), "too dark to tell")
        let mirrored = VideoFabricFinder(try image(picture, width: w), turns: 0, flip: true)
        XCTAssertEqual(try XCTUnwrap(mirrored.share(.chest, wall, seen: true)), 0, accuracy: 0.1)
        XCTAssertEqual(mirrored.share(.chest, neck, seen: false), 1)
        // Stored lying on its left side.
        var stored = picture
        for y in 0..<h { for x in 0..<w { stored[(w - 1 - x) * h + y] = picture[y * w + x] } }
        let turned = VideoFabricFinder(try image(stored, width: h), turns: 1, flip: false)
        XCTAssertEqual(try XCTUnwrap(turned.share(.chest, neck, seen: true)), 0, accuracy: 0.1)
        XCTAssertEqual(turned.share(.chest, wall, seen: false), 1)
    }

    /**
     * Finding people in RAWBOY_BODY_PHOTO (a picture with somebody in it, not kept here), in a photo and all through a clip
     * made of it; prints what was found and with RAWBOY_COVER_OUT draws it.
     */
    func testBodiesAreFoundInPicturesAndClips() async throws {
        guard let paths = ProcessInfo.processInfo.environment["RAWBOY_BODY_PHOTO"] else { throw XCTSkip("Set RAWBOY_BODY_PHOTO to pictures of people") }
        for path in paths.split(separator: ":").map(String.init) {
            let file = URL(fileURLWithPath: path)
            let image = try XCTUnwrap(VideoStill.image(file, maxSide: 1280))
            let seen = try VideoFinder.sightings(in: image, turns: 0, flip: false, Set(VideoBodyPart.allCases), fabric: true)
            print("VIDEO-TEST body \(file.lastPathComponent) \(image.width)x\(image.height): \(seen)")
            XCTAssertFalse(seen.isEmpty, path)
            let mirrored = try VideoFinder.sightings(in: image, turns: 0, flip: true, [.groin])
            if let a = seen.first(where: { $0.part == .groin }), seen.filter({ $0.part == .groin }).count == 1, let b = mirrored.first {
                XCTAssertEqual(a.rect.midX, 1 - b.rect.midX, accuracy: 0.03)
            }
            // The clip: the picture slides slowly to the left.
            let w = 640, h = Int(Double(image.height) / Double(image.width) * 640 / 2) * 2
            let c = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = [UInt8](UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
            let clip = try await makeClip("person-\(file.lastPathComponent).mov", width: w, height: h, seconds: 2) { x, y, t in
                let px = min(w - 1, max(0, Int((x + 0.05 * t) * Double(w)))), py = min(h - 1, Int(y * Double(h)))
                let o = (py * w + px) * 4
                return SIMD3(Double(bytes[o]), Double(bytes[o + 1]), Double(bytes[o + 2])) / 255
            }
            let media = try await VideoMedia.load(clip)
            let begun = Date()
            let found = try VideoFinder.find(Set(VideoBodyPart.allCases), in: media, turns: 0, flip: false, from: 0, to: 2, work: VideoWork())
            print(String(format: "VIDEO-TEST clip %@: %d tracks in %.2f s for 2 s", file.lastPathComponent, found.count, Date().timeIntervalSince(begun)))
            for f in found {
                print("VIDEO-TEST   \(f.part): \(f.track.points.count) points, unsure \(f.track.unsureSpans(from: 0, to: 2))")
                if let a = f.track.at(0.2), let b = f.track.at(1.7), !a.isAbsent, !b.isAbsent { XCTAssertEqual(a.x - b.x, 0.075, accuracy: 0.03, "\(f.part)") }
            }
            XCTAssertFalse(found.isEmpty)
            if let folder = ProcessInfo.processInfo.environment["RAWBOY_COVER_OUT"] {
                let m = try await material([clip])
                var p = project([clip], m, width: w, height: h)
                p.clips[0].covers = found.map {
                    var cover = VideoCover.new(.blur, $0.track, at: 0)
                    if $0.part != .face { cover.size = 1.2 }
                    return cover
                }
                for (name, kind) in [("blur", VideoCoverKind.blur), ("leak", .leak)] {
                    for i in p.clips[0].covers.indices { p.clips[0].covers[i].kind = kind }
                    let f = try await frame(p, m, at: 1)
                    let out = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                    let to = out.data!.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<h {
                        for (x, v) in f.row((Double(y) + 0.5) / Double(h)).enumerated() {
                            for k in 0..<3 { to[(y * w + x) * 4 + k] = UInt8(min(255, max(0, v[k] * 255))) }
                        }
                    }
                    let url = URL(fileURLWithPath: folder).appendingPathComponent("body-\(name)-\(file.lastPathComponent).png")
                    try CIContext().writePNGRepresentation(of: CIImage(cgImage: XCTUnwrap(out.makeImage())), to: url, format: .RGBA8,
                                                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                }
            }
        }
    }

    // MARK: Words and pictures above

    func testTitlesCaptionsAndLogosAreDrawn() async throws {
        let url = try await makeClip("grey.mov", width: 640, height: 360, seconds: 2, volume: 0.1) { _, _, _ in SIMD3(repeating: 0.2) }
        let m = try await material([url])
        var p = project([url], m, width: 640, height: 360)
        var title = VideoTitle(start: 0.5, text: "Привіт, RawBoy", style: .headline)
        title.duration = 1
        title.move = .none
        p.titles = [title]
        func bright(_ f: (at: (Double, Double) -> SIMD3<Float>, row: (Double) -> [SIMD3<Float>]), _ y: ClosedRange<Double>) -> Int {
            stride(from: y.lowerBound, to: y.upperBound, by: 1.0 / 360).reduce(0) { $0 + f.row($1).filter { $0.x > 0.9 }.count }
        }
        var f = try await frame(p, m, at: 1)
        XCTAssertGreaterThan(bright(f, 0.35...0.65), 300)
        XCTAssertEqual(bright(f, 0...0.25), 0)
        f = try await frame(p, m, at: 1.7)
        XCTAssertEqual(bright(f, 0...1), 0)
        p.titles = []
        p.transcripts[url.path] = VideoTranscript(language: "en", words: [VideoWord(from: 0.2, to: 0.8, text: "Hello"), VideoWord(from: 0.8, to: 1.4, text: "there.")])
        f = try await frame(p, m, at: 1)
        XCTAssertEqual(bright(f, 0...1), 0, "captions are drawn only when asked")
        p.captions.burnIn = true
        p.captions.highlight = true
        f = try await frame(p, m, at: 1)
        XCTAssertGreaterThan(bright(f, 0.7...0.86), 40)
        let amber = stride(from: 0.7, to: 0.86, by: 1.0 / 360).reduce(0) { $0 + f.row($1).filter { $0.x > 0.8 && $0.z < 0.45 }.count }
        XCTAssertGreaterThan(amber, 40, "the word being said")
        // Film subtitles: yellow letters with a black edge, the word being said in white.
        p.captions.style = .film
        for highlight in [false, true] {
            p.captions.highlight = highlight
            f = try await frame(p, m, at: 1)
            let dots = stride(from: 0.7, to: 0.86, by: 1.0 / 360).flatMap { f.row($0) }
            XCTAssertGreaterThan(dots.filter { $0.x > 0.9 && $0.y > 0.8 && $0.z < 0.3 }.count, 60, "yellow")
            XCTAssertGreaterThan(dots.filter { $0.max() < 0.04 }.count, 60, "black")
            XCTAssertEqual(dots.contains { $0.min() > 0.95 }, highlight, "white")
        }
        // A see-through logo: a red disc, nothing around it.
        let logo = folder.appendingPathComponent("logo.png")
        let c = try XCTUnwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        c.fillEllipse(in: CGRect(x: 10, y: 10, width: 80, height: 80))
        let d = try XCTUnwrap(CGImageDestinationCreateWithURL(logo as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(d, try XCTUnwrap(c.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        var mm = m
        mm.stills[logo.path] = try XCTUnwrap(VideoStill.load(logo))
        p.captions.burnIn = false
        var o = VideoOverlay(start: 0, clip: VideoClip(photo: logo.path, seconds: 2))
        o.place = VideoPlace(x: 0.25, y: 0.5, width: 0.2)
        o.opacity = 0.5
        o.fade = 0
        p.overlays = [o]
        f = try await frame(p, mm, at: 1)
        assertNear(f.at(0.25, 0.5), SIMD3(0.6, 0.1, 0.1), 0.02, "half a logo")
        assertNear(f.at(0.155, 0.5 - 0.17), SIMD3(repeating: 0.2), 0.02, "its corner")
        // A clip above, from its own track, and a light.
        let blue = try await makeClip("blue.mov", seconds: 1) { _, _, _ in SIMD3(0.1, 0.1, 0.8) }
        mm.media[blue.path] = try await VideoMedia.load(blue)
        var v = VideoOverlay(start: 0.5, clip: VideoClip(path: blue.path, sourceDuration: 1))
        v.place = VideoPlace(x: 0.75, y: 0.5, width: 0.3)
        v.fade = 0
        p.overlays = [v, VideoOverlay(light: .leak, start: 0, seconds: 0.5, seed: 3)]
        f = try await frame(p, mm, at: 1)
        assertNear(f.at(0.75, 0.5), SIMD3(0.1, 0.1, 0.8), 0.03, "picture in picture")
        assertNear(f.at(0.3, 0.5), SIMD3(repeating: 0.2), 0.02, "beside it")
        f = try await frame(p, mm, at: 0.25)
        XCTAssertGreaterThan(f.row(0.5).map(\.x).max() ?? 0, 0.5, "the leak")
        assertNear(f.at(0.75, 0.5), f.at(0.75, 0.5), 1)
    }

    // MARK: Colour

    func testLogClipsComeOutAsTheyWere() async throws {
        // A grey wedge and three colours recorded in each log come back near what a normal picture of them is.
        let patches: [SIMD3<Double>] = [SIMD3(repeating: 0.02), SIMD3(repeating: 0.18), SIMD3(repeating: 0.5), SIMD3(0.3, 0.12, 0.08), SIMD3(0.08, 0.2, 0.1), SIMD3(0.06, 0.1, 0.3)]
        func times(_ m: [[Double]], _ v: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3(m[0][0] * v.x + m[0][1] * v.y + m[0][2] * v.z, m[1][0] * v.x + m[1][1] * v.y + m[1][2] * v.z, m[2][0] * v.x + m[2][1] * v.y + m[2][2] * v.z)
        }
        for format in [VideoSourceFormat.sLog3Cine, .sLog3, .fLog, .fLog2, .nLog, .appleLog] {
            let toCamera = VideoLogCurve.multiply(VideoLogCurve.inverse(VideoLogCurve.toRec2020(format)), VideoLogCurve.toRec2020(.rec709))
            let url = try await makeClip("\(format.rawValue).mov", seconds: 0.2) { x, _, _ in
                let c = times(toCamera, patches[min(5, Int(x * 6))])
                return SIMD3(VideoLogCurve.encode(c.x, format), VideoLogCurve.encode(c.y, format), VideoLogCurve.encode(c.z, format))
            }
            let m = try await material([url])
            var p = project([url], m)
            p.clips[0].grade.source = format
            p.clips[0].grade.kind = .plain
            let f = try await frame(p, m, at: 0.1)
            for (i, c) in patches.enumerated() {
                func shown(_ v: Double) -> Float { Float(VideoLogCurve.encode(v * 1.1 / (1 + 0.1 * v), .rec709)) }
                assertNear(f.at((Double(i) + 0.5) / 6, 0.5), SIMD3(shown(c.x), shown(c.y), shown(c.z)), 0.02, "\(format) patch \(i)")
            }
        }
    }

    func testGradeControlsDoWhatTheySay() async throws {
        let url = try await makeClip("grey.mov", seconds: 0.2) { x, _, _ in x < 0.5 ? SIMD3(repeating: 0.2) : SIMD3(0.6, 0.45, 0.35) }
        let m = try await material([url])
        var p = project([url], m)
        let before = try await frame(p, m, at: 0.1)
        assertNear(before.at(0.25, 0.5), SIMD3(repeating: 0.2), 0.01)
        p.clips[0].grade.temperature = 0.5
        var f = try await frame(p, m, at: 0.1)
        XCTAssertGreaterThan(f.at(0.25, 0.5).x, f.at(0.25, 0.5).z + 0.02)
        p.clips[0].grade = VideoGrade()
        p.clips[0].grade.saturation = 0
        f = try await frame(p, m, at: 0.1)
        let g = f.at(0.75, 0.5)
        XCTAssertEqual(g.x, g.z, accuracy: 0.015)
        p.clips[0].grade = VideoGrade()
        p.clips[0].grade.shadows = 1
        f = try await frame(p, m, at: 0.1)
        XCTAssertGreaterThan(f.at(0.25, 0.5).x, 0.24)
        assertNear(f.at(0.75, 0.5), before.at(0.75, 0.5), 0.03, "lighter tones stay")
        // The divider shows the ungraded clip on its left.
        p.clips[0].grade = VideoGrade()
        p.clips[0].grade.exposureEv = 1
        f = try await frame(p, m, at: 0.1, aids: VideoPreviewAids(divider: 0.2))
        assertNear(f.at(0.1, 0.5), SIMD3(repeating: 0.2), 0.01, "left of the divider")
        XCTAssertGreaterThan(f.at(0.3, 0.5).x, 0.25)
    }

    /** Every codec, in one pass and in several, with each sound rate the app offers: the encoder refuses some only when the file is finished. */
    func testEveryCodecPassAndSoundRateIsWritten() async throws {
        let a = try await makeClip("codec.mov", width: 480, height: 270, seconds: 2, volume: 0.2) { x, y, t in SIMD3(x, y, 0.5 + 0.4 * sin(t * 6)) }
        let m = try await material([a])
        let rates = Set(VideoDestination.all.map(\.audioKbps) + [128, 192, 256, 320])
        for upright in [false, true] {
            let p = project([a], m, width: upright ? 270 : 480, height: upright ? 480 : 270)
            for codec in [VideoCodecChoice.h264, .hevc] {
                for multiPass in [false, true] {
                    for kbps in multiPass ? [256] : rates.sorted() {
                        let what = "\(codec) \(p.width)x\(p.height) passes \(multiPass) sound \(kbps)"
                        do {
                            let url = try await export(p, m, VideoExportSettings(codec: codec, rateMode: .bitrate, bitrateMbps: 2, audioKbps: kbps, multiPass: multiPass),
                                                       name: what)
                            let asset = AVURLAsset(url: url)
                            let picture = try await asset.loadTracks(withMediaType: .video), sound = try await asset.loadTracks(withMediaType: .audio)
                            let seconds = try await asset.load(.duration).seconds
                            XCTAssertEqual(picture.count, 1, what)
                            XCTAssertEqual(sound.count, 1, what)
                            XCTAssertEqual(seconds, 2, accuracy: 0.1, what)
                        } catch {
                            XCTFail("\(what): \(error as NSError)")
                        }
                    }
                }
            }
        }
    }

    /** Several clips in one file, with sound in all, some or none of them, at each kind of frame rate, in one pass and in several. */
    func testSeveralClipsAreWritten() async throws {
        let silent = try await makeClip("silent.mov", width: 160, height: 90, fps: 15, seconds: 1) { x, _, t in SIMD3(x, t, 0.4) }
        let loud = try await makeClip("loud.mov", width: 160, height: 90, fps: 15, seconds: 1, volume: 0.3) { x, _, t in SIMD3(0.4, x, t) }
        let m = try await material([silent, loud])
        let orders: [(String, [URL])] = [("sound in the middle", [silent, loud, silent]), ("sound first", [loud, silent]), ("sound last", [silent, loud]),
                                         ("sound in all", [loud, loud]), ("no sound", [silent, silent])]
        for (name, urls) in orders {
            for fps in [30, 24_000 / 1001.0] {
                var p = project(urls, m, width: 160, height: 90)
                p.fps = fps
                for multiPass in [false, true] {
                    let what = "\(name), \(String(format: "%.3f", fps)) fps, \(multiPass ? "multi-pass" : "one pass")"
                    do {
                        let url = try await export(p, m, VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 2, multiPass: multiPass), name: what)
                        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
                        XCTAssertEqual(seconds, Double(urls.count), accuracy: 0.12, what)
                    } catch {
                        XCTFail("\(what): \(error as NSError)")
                    }
                }
            }
        }
    }

    /** Several passes write the frames one pass does, also between marks that lie between two frames. */
    func testPassesWriteTheSameFrames() async throws {
        let a = try await makeClip("passes.mov", width: 160, height: 90, seconds: 3, volume: 0.2) { x, y, t in SIMD3(x, y, 0.5 + 0.4 * sin(t * 9)) }
        let m = try await material([a])
        for fps in [30, 24_000 / 1001.0] {
            var p = project([a], m, width: 160, height: 90)
            p.fps = fps
            for range in [CMTimeRange(start: .zero, end: VideoTimeline.time(3)), CMTimeRange(start: VideoTimeline.time(0.517), end: VideoTimeline.time(2.29))] {
                var times: [[Double]] = [], middles: [[Float]] = []
                for multiPass in [false, true] {
                    let url = folder.appendingPathComponent("passes-\(multiPass).mp4")
                    let t = try VideoTimeline.build(p, m)
                    _ = try await VideoExporter().export(t, project: p, settings: VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 2, multiPass: multiPass),
                                                         range: range, to: url) { _, _ in }
                    let written = try await read(url)
                    times.append(written.frames.map(\.time))
                    middles.append(written.frames.map { $0.pixel(0.5, 0.5).z })
                }
                XCTAssertGreaterThan(times[0].count, 30)
                XCTAssertEqual(times[0].count, times[1].count, "\(fps) fps")
                for (one, more) in zip(times[0], times[1]) { XCTAssertEqual(one, more, accuracy: 0.001) }
                for (one, more) in zip(middles[0], middles[1]) { XCTAssertEqual(one, more, accuracy: 0.05) }
            }
        }
    }

    /** Draws nothing much, and in the readers named in [silent] never answers after half a second: a reader that stands still, from outside. */
    private final class SilentCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
        private static let lock = NSLock()
        /** Unanswered, as long as the tests run. */
        nonisolated(unsafe) private static var kept: [AVAsynchronousVideoCompositionRequest] = []
        nonisolated(unsafe) private static var silent: @Sendable (Int) -> Bool = { _ in false }
        nonisolated(unsafe) private static var readers = 0
        private var number: Int?

        /** Counts the readers from 1 again; [silent] says which of them stop. */
        static func start(silent: @escaping @Sendable (Int) -> Bool) {
            lock.withLock {
                self.silent = silent
                readers = 0
            }
        }

        var sourcePixelBufferAttributes: [String: any Sendable]? { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
        var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
        func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
        func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
            let stops = Self.lock.withLock { () -> Bool in
                if number == nil {
                    Self.readers += 1
                    number = Self.readers
                }
                guard request.compositionTime.seconds >= 0.5, Self.silent(number ?? 0) else { return false }
                Self.kept.append(request)
                return true
            }
            if stops { return }
            guard let out = request.renderContext.newPixelBuffer() else { return request.finish(with: VideoTestClip.Stuck()) }
            request.finish(withComposedVideoFrame: out)
        }
    }

    /** A reader that stops answering, in the first pass or a later one, is replaced, and every frame is in the file once. */
    func testAStuckReaderIsReplaced() async throws {
        let a = try await makeClip("replaced.mov", width: 160, height: 90, seconds: 2, volume: 0.2) { _, _, _ in SIMD3(repeating: 0.4) }
        let m = try await material([a])
        for fps in [30, 24_000 / 1001.0] {
            var p = project([a], m, width: 160, height: 90)
            p.fps = fps
            var whole: [Double] = []
            // None, the first pass's, the second pass's, and two in a row.
            for silent in [[], [1], [2], [1, 2]] as [Set<Int>] {
                SilentCompositor.start { silent.contains($0) }
                let t = try VideoTimeline.build(p, m)
                t.videoComposition?.customVideoCompositorClass = SilentCompositor.self
                let url = folder.appendingPathComponent("replaced.mp4"), exporter = VideoExporter()
                exporter.waits = [1, 1, 5]
                let result = try await exporter.export(t, project: p, settings: VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 2, multiPass: true),
                                                       range: CMTimeRange(start: .zero, duration: t.duration), to: url) { _, _ in }
                let times = try await read(url).frames.map(\.time)
                if silent.isEmpty { whole = times }
                XCTAssertGreaterThan(times.count, 40)
                XCTAssertEqual(times.count, whole.count, "\(fps) fps, \(silent)")
                for (one, other) in zip(times, whole) { XCTAssertEqual(one, other, accuracy: 0.0005) }
                // An encoder that is content with one pass never opens a second reader.
                if result.passes > 1 || !silent.contains(2) { XCTAssertEqual(result.replaced, silent.count, "\(fps) fps, \(silent)") }
            }
        }
    }

    /** Gets a white picture of the frame after instead of the one at half a second, as often as [start] says. */
    private class EarlyCompositor: VideoGradeCompositor, @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var left = 0

        static func start(times: Int) { lock.withLock { left = times } }

        override func sourceFrame(_ request: AVAsynchronousVideoCompositionRequest, _ id: CMPersistentTrackID) -> CVPixelBuffer? {
            let frame = super.sourceFrame(request, id)
            guard let frame, abs(request.compositionTime.seconds - 0.5) < 0.001 else { return frame }
            let isWrong = Self.lock.withLock { () -> Bool in
                Self.left -= 1
                return Self.left >= 0
            }
            guard isWrong else { return frame }
            var white: CVPixelBuffer?
            CVPixelBufferCreate(nil, CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame), kCVPixelFormatType_64RGBAHalf,
                                [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &white)
            guard let white else { return frame }
            CVPixelBufferLockBaseAddress(white, [])
            let values = CVPixelBufferGetBytesPerRow(white) / 2 * CVPixelBufferGetHeight(white)
            CVPixelBufferGetBaseAddress(white)?.assumingMemoryBound(to: Float16.self).update(repeating: 1, count: values)
            CVPixelBufferUnlockBaseAddress(white, [])
            CVBufferSetAttachment(white, kCVBufferMovieTimeKey, [kCVBufferTimeValueKey: 16, kCVBufferTimeScaleKey: 30] as CFDictionary, .shouldPropagate)
            return white
        }
    }

    private final class EarlyDeepCompositor: EarlyCompositor, @unchecked Sendable {
        override var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
            [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf], kCVPixelBufferMetalCompatibilityKey as String: true]
        }
    }

    /** A picture that AVFoundation hands over a frame too soon is read again; one that stays wrong doesn't hold the export up. */
    func testAPictureOfALaterFrameIsReadAgain() async throws {
        let a = try await makeClip("early.mov", width: 160, height: 90, seconds: 1) { _, _, _ in SIMD3(repeating: 0.4) }
        let m = try await material([a]), p = project([a], m, width: 160, height: 90)
        for codec in [VideoCodecChoice.h264, .hevc, .proRes422HQ] {
            let s = VideoExportSettings(codec: codec, rateMode: .bitrate, bitrateMbps: 4, multiPass: codec == .h264)
            for (times, replaced) in [(0, 0), (1, 1), (2, 2), (3, 2)] {
                EarlyCompositor.start(times: times)
                let t = try VideoTimeline.build(p, m, deep: s.writesTenBit)
                t.videoComposition?.customVideoCompositorClass = s.writesTenBit ? EarlyDeepCompositor.self : EarlyCompositor.self
                let url = folder.appendingPathComponent(codec == .proRes422HQ ? "early.mov.out.mov" : "early.mp4")
                let result = try await VideoExporter().export(t, project: p, settings: s, range: CMTimeRange(start: .zero, duration: t.duration), to: url) { _, _ in }
                XCTAssertEqual(result.replaced, replaced, "\(codec), \(times)")
                let frames = try await read(url).frames
                XCTAssertEqual(frames.count, 30, "\(codec), \(times)")
                // With several passes the last one, which had no wrong picture, is in the file.
                let last = times == 3 && result.passes == 1
                for (k, frame) in frames.enumerated() { XCTAssertEqual(frame.pixel(0.5, 0.5).y, last && k == 15 ? 1 : 0.4, accuracy: 0.08, "\(codec), \(times), frame \(k)") }
            }
        }
    }

    /** An export whose readers all stop answering ends by itself, and at once when it is cancelled; either way no file stays. */
    func testAStuckExportEnds() async throws {
        let a = try await makeClip("stuck.mov", width: 160, height: 90, seconds: 2, volume: 0.2) { _, _, _ in SIMD3(repeating: 0.4) }
        let m = try await material([a])
        let p = project([a], m, width: 160, height: 90)
        for multiPass in [false, true] {
            for cancels in [false, true] {
                SilentCompositor.start { _ in true }
                let t = try VideoTimeline.build(p, m)
                t.videoComposition?.customVideoCompositorClass = SilentCompositor.self
                let url = folder.appendingPathComponent("stuck.mp4"), exporter = VideoExporter()
                exporter.waits = cancels ? [600] : [1, 1, 1]
                exporter.cancelPatience = 1
                let ended = expectation(description: "ended, passes \(multiPass), cancelled \(cancels)")
                Task {
                    do {
                        _ = try await exporter.export(t, project: p, settings: VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 2, multiPass: multiPass),
                                                      range: CMTimeRange(start: .zero, duration: t.duration), to: url) { _, _ in }
                        XCTFail("It can't have been written")
                    } catch {
                        XCTAssertTrue(cancels ? error is CancellationError : error is VideoExporter.Stalled, "\(error)")
                    }
                    ended.fulfill()
                }
                if cancels {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    exporter.cancel()
                }
                await fulfillment(of: [ended], timeout: 20)
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            }
        }
    }

    // MARK: Sound

    func testSoundIsEvenedOutAndDucksUnderSpeech() async throws {
        let quiet = try await makeClip("quiet.mov", seconds: 4, volume: 0.02) { _, _, _ in SIMD3(repeating: 0.3) }
        let m = try await material([quiet])
        var p = project([quiet], m)
        let s = VideoExportSettings(codec: .hevc, rateMode: .bitrate, bitrateMbps: 2)
        let r = try await read(try await export(p, m, s, even: true))
        var meter = VideoLoudness()
        meter.add(r.sound)
        XCTAssertEqual(try XCTUnwrap(meter.integrated), VideoLoudness.target, accuracy: 0.6)
        XCTAssertEqual(Double(r.sound.count) / 2 / 48_000, 4, accuracy: 0.1)
        // Music under the first two seconds, where someone speaks, and at its full level after them.
        var a = VideoAudio(path: quiet.path)
        a.duck = 0.1
        a.fadeOut = 0
        p.audio = [a]
        p.clips[0].volume = 0.0001
        p.speech = [quiet.path: [[0, 2]]]
        let d = try await read(try await export(p, m, s, name: "duck"))
        func level(_ from: Double, _ to: Double) -> Float { d.sound[Int(from * 96_000)..<Int(to * 96_000)].map(abs).max() ?? 0 }
        XCTAssertEqual(level(0.5, 1.5), 0.002, accuracy: 0.001)
        XCTAssertEqual(level(2.8, 3.6), 0.02, accuracy: 0.004)
    }

    // MARK: Speed

    /** [p]'s first clip with the copy its choice of frames in between needs, as the editor makes it. */
    private func withCopy(_ p: VideoProject, _ m: VideoMaterial) async throws -> (VideoProject, VideoMaterial) {
        var p = p, m = m
        let c = p.clips[0], media = try XCTUnwrap(m.media[c.path])
        let url = folder.appendingPathComponent("\(UUID().uuidString).mov")
        try await VideoRetime.make(media, c.between, times: c.shownMoments(from: 0, to: media.duration, fps: p.fps), from: 0, to: media.duration,
                                   to: url, work: VideoWork())
        p.clips[0].smooth = VideoSmoothCopy(path: url.path, from: 0, to: media.duration, recipe: c.betweenRecipe(fps: p.fps))
        m.media[url.path] = try await VideoMedia.load(url)
        return (p, m)
    }

    func testBlendedFramesMoveEvenlyAndBlurWhatIsLeftOut() async throws {
        // Brighter from frame to frame: what a frame shows says which moment it is.
        let url = try await makeClip("rise.mov", fps: 10, seconds: 2) { _, _, t in SIMD3(repeating: 0.2 + 0.3 * t) }
        let m = try await material([url])
        var p = project([url], m)
        p.fps = 30
        p.clips[0].speed = 0.7
        p.clips[0].between = .blend
        let (q, n) = try await withCopy(p, m)
        for k in [4, 5, 11, 20, 31, 44, 60] {
            let t = (Double(k) + 0.5) / 30, source = Double(k) / 30 * 0.7
            let f = try await frame(q, n, at: t)
            assertNear(f.at(0.5, 0.5), SIMD3(repeating: Float(0.2 + 0.3 * source)), 0.012, "frame \(k)")
        }
        // Along a ramp, too.
        p.clips[0].speed = 1
        p.clips[0].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.2, from: 0, to: 2)
        let (r, o) = try await withCopy(p, m)
        for k in [6, 25, 48, 70, 95] {
            let source = r.clips[0].sourceTime(at: Double(k) / 30)
            let f = try await frame(r, o, at: (Double(k) + 0.5) / 30)
            assertNear(f.at(0.5, 0.5), SIMD3(repeating: Float(0.2 + 0.3 * source)), 0.015, "ramp \(k)")
        }
        // Four times as fast, every shown frame is the mean of four recorded ones.
        let flicker = try await makeClip("flicker.mov", seconds: 2) { x, _, t in
            SIMD3(repeating: Int((t * 30).rounded()) % 2 == 0 ? 0.2 : 0.8)
        }
        let fm = try await material([flicker])
        var fast = project([flicker], fm)
        fast.fps = 30
        fast.clips[0].speed = 4
        fast.clips[0].between = .blend
        let (g, h) = try await withCopy(fast, fm)
        for t in [0.1, 0.25, 0.4] {
            let f = try await frame(g, h, at: t)
            assertNear(f.at(0.5, 0.5), SIMD3(repeating: 0.5), 0.02, "blurred \(t)")
        }
    }

    /** After raising the project rate, a stale blended copy is ignored when the recording needs none, while a usable slow-mo copy still stands in for preview. */
    func testStaleSmoothCopyIsIgnoredWhenRateNoLongerGains() async throws {
        // 60 fps alternating bright/dark frames: blended at 30 fps they become 0.5 grey; at 60 fps the original alternates 0.8 and 0.2.
        let flicker = try await makeClip("flicker60.mov", fps: 60, seconds: 1) { _, _, t in
            SIMD3(repeating: Int((t * 60).rounded()) % 2 == 0 ? 0.8 : 0.2)
        }
        let m = try await material([flicker])
        var p = project([flicker], m)
        p.fps = 30
        p.clips[0].between = .blend
        let (q0, n) = try await withCopy(p, m)
        var q = q0
        assertNear(try await frame(q, n, at: 10.5 / 60).at(0.5, 0.5), SIMD3(repeating: 0.5), 0.03, "30 fps blended")

        // Raise project rate to 60 fps while the old 30 fps smooth copy is still attached.
        q.fps = 60
        XCTAssertFalse(VideoTimeline.hasBetween(q.clips[0], n, fps: 60, allowStale: false))
        XCTAssertFalse(VideoTimeline.hasBetween(q.clips[0], n, fps: 60, allowStale: true))
        for allowStale in [false, true] {
            assertNear(try await frame(q, n, at: 10.5 / 60, allowStaleBetween: allowStale).at(0.5, 0.5), SIMD3(repeating: 0.8), 0.03, "even frame \(allowStale)")
            assertNear(try await frame(q, n, at: 11.5 / 60, allowStaleBetween: allowStale).at(0.5, 0.5), SIMD3(repeating: 0.2), 0.03, "odd frame \(allowStale)")
        }

        // Slow-mo copy made at 24 fps for a 10 fps clip (48 source-fps > 10): still stands in for preview at 30 fps, not for strict export.
        let rise = try await makeClip("rise10.mov", fps: 10, seconds: 1) { _, _, t in SIMD3(repeating: 0.2 + 0.6 * t) }
        let rm = try await material([rise])
        var rp = project([rise], rm)
        rp.fps = 24
        rp.clips[0].speed = 0.5
        rp.clips[0].between = .blend
        let (rq0, rn) = try await withCopy(rp, rm)
        var rq = rq0
        rq.fps = 30
        // At t = 0.1 s (source 0.05 s, halfway between 0.0 and 0.1 s frames): recording holds 0.20, blended stand-in is ~0.23.
        let preview = try await frame(rq, rn, at: 0.1 + 0.5 / 30, allowStaleBetween: true).at(0.5, 0.5)
        let strict = try await frame(rq, rn, at: 0.1 + 0.5 / 30, allowStaleBetween: false).at(0.5, 0.5)
        XCTAssertGreaterThan(preview.x, strict.x + 0.015)
        assertNear(strict, SIMD3(repeating: 0.2), 0.012, "strict ignores stale copy")
    }

    /** Every third frame of a known movement is kept; what is drawn in between is held against the frames left out. */
    func testDrawnFramesAreWhereThingsWouldHaveBeen() async throws {
        try XCTSkipUnless(VideoRetime.canDraw, "This Mac cannot draw frames")
        let w = 1280, h = 720
        func picture(_ x: Double, _ y: Double, _ t: Double) -> SIMD3<Double> {
            // A slowly moving, textured wall, and a lighter disc that crosses it.
            let u = x + 0.04 * t, wall = 0.3 + 0.08 * sin(u * 47) * cos(y * 31) + 0.05 * sin(u * 13 + y * 17)
            let dx = (x - 0.25 - 0.5 * t) * 16 / 9, dy = y - 0.5
            return hypot(dx, dy) < 0.13 ? SIMD3(0.85, 0.8, 0.6) - 0.15 * SIMD3(repeating: sin(dx * 60) * cos(dy * 60)) : SIMD3(wall, wall * 0.9, wall * 0.8)
        }
        let kept = try await makeClip("kept.mov", width: w, height: h, fps: 10, seconds: 0.7, picture)
        let m = try await material([kept])
        var p = project([kept], m, width: w, height: h)
        p.fps = 30
        p.clips[0].speed = 1
        func error(_ between: VideoBetween) async throws -> Double {
            p.clips[0].between = between
            let (q, n) = between == .recorded ? (p, m) : try await withCopy(p, m)
            var sum = 0.0, count = 0.0
            for k in [4, 5, 7, 8, 10, 11] {
                let f = try await frame(q, n, at: (Double(k) + 0.5) / 30)
                for j in 0..<36 {
                    let y = (Double(j) + 0.5) / 36, row = f.row(y)
                    for i in stride(from: 2, to: w, by: 5) {
                        let truth = picture((Double(i) + 0.5) / Double(w), (floor(y * Double(h)) + 0.5) / Double(h), Double(k) / 30)
                        sum += abs(Double(row[i].x) - truth.x)
                        count += 1
                    }
                }
            }
            return sum / count
        }
        let repeated = try await error(.recorded), blended = try await error(.blend), drawn = try await error(.drawn)
        print(String(format: "Frames left out, mean error: repeated %.4f, blended %.4f, drawn %.4f", repeated, blended, drawn))
        XCTAssertLessThan(blended, repeated)
        XCTAssertLessThan(drawn, blended * 0.6)
    }

    func testNothingIsDrawnAcrossACut() async throws {
        try XCTSkipUnless(VideoRetime.canDraw, "This Mac cannot draw frames")
        let url = try await makeClip("cut.mov", width: 1280, height: 720, fps: 10, seconds: 0.8) { x, _, t in
            t < 0.35 ? SIMD3(0.7 + 0.1 * x, 0.1, 0.1) : SIMD3(0.1, 0.1, 0.2 + 0.1 * x)
        }
        let m = try await material([url])
        var p = project([url], m, width: 1280, height: 720)
        p.fps = 30
        p.clips[0].speed = 0.5
        p.clips[0].between = .drawn
        let (q, n) = try await withCopy(p, m)
        for k in 17..<26 {
            let c = try await frame(q, n, at: (Double(k) + 0.5) / 30).at(0.5, 0.5)
            XCTAssertTrue(max(c.x, c.z) < 0.35 || c.x > 0.65, "frame \(k) mixes both pictures: \(c)")
        }
    }

    /** Frames the camera left out or repeated are found, and every frame of the video is where it belongs again. */
    func testDroppedFramesArePatched() async throws {
        // Brighter from frame to frame: what a frame shows says which moment it is. 20 and 21 are left out, 40 repeats 39.
        func light(_ frame: Double) -> Double { 0.2 + 0.01 * frame }
        let url = try await makeClip("drops.mov", without: [20, 21]) { _, _, t in
            let f = (t * 30).rounded()
            return SIMD3(repeating: light(f == 40 ? 39 : f))
        }
        var m = try await material([url])
        let media = try XCTUnwrap(m.media[url.path])
        // The times alone tell of those left out.
        let gaps = try XCTUnwrap(VideoDropFinder.gaps(media))
        XCTAssertEqual(gaps.holes.map(\.missing), [2])
        XCTAssertEqual(gaps.holes[0].from, 19.0 / 30, accuracy: 1e-3)
        let drops = try VideoDropFinder.analyse(media, work: VideoWork())
        XCTAssertEqual(drops.holes.map(\.missing), [2, 1])
        XCTAssertEqual(drops.holes.last?.from ?? 0, 39.0 / 30, accuracy: 1e-3)

        var p = project([url], m)
        p.fps = 30
        func check(_ p: VideoProject, _ m: VideoMaterial, _ frames: [Int], speed: Double = 1, _ accuracy: Float, _ what: String) async throws {
            for k in frames {
                let f = try await frame(p, m, at: (Double(k) + 0.5) / 30)
                assertNear(f.at(0.5, 0.5), SIMD3(repeating: Float(light(Double(k) * speed))), accuracy, "\(what), frame \(k)")
            }
        }
        let shown = try await frame(p, m, at: 21.5 / 30).at(0.5, 0.5)
        XCTAssertEqual(shown.x, Float(light(19)), accuracy: 0.005, "the test's clip should lack the frame")

        let w = try XCTUnwrap(drops.wanted(from: 0, to: media.duration, length: media.duration, handle: 0.25))
        let copy = VideoPatchCopy(path: folder.appendingPathComponent("patch.mov").path, from: w.from, to: w.to, holes: w.holes)
        try await VideoRetime.patch(media, copy, to: URL(fileURLWithPath: copy.path), work: VideoWork())
        let made = try await VideoMedia.load(URL(fileURLWithPath: copy.path))
        XCTAssertLessThan(made.duration, 1, "only the places round the holes are copied")
        m.media[copy.path] = made
        p.clips[0].patches = true
        p.clips[0].patched = copy
        try await check(p, m, [0, 17, 18, 19, 20, 21, 22, 23, 24, 37, 38, 39, 40, 41, 42, 58], 0.005, "patched")
        // Trimmed into the middle of a hole, and slowed down.
        p.clips[0].sourceIn = 20.0 / 30
        for k in [0, 1, 2, 3, 20, 21] {
            let f = try await frame(p, m, at: (Double(k) + 0.5) / 30)
            assertNear(f.at(0.5, 0.5), SIMD3(repeating: Float(light(Double(k + 20)))), 0.005, "trimmed, frame \(k)")
        }
        p.clips[0].sourceIn = 0
        p.clips[0].speed = 0.5
        try await check(p, m, [38, 40, 42, 44, 46, 78, 80, 82, 84], speed: 0.5, 0.005, "at half speed")
        // Frames mixed for the speed go by the patched recording too.
        p.clips[0].between = .blend
        let c = p.clips[0], url2 = folder.appendingPathComponent("slow.mov")
        try await VideoRetime.make(media, .blend, times: c.shownMoments(from: 0, to: media.duration, fps: 30), from: 0, to: media.duration,
                                   holes: drops.holes, to: url2, work: VideoWork())
        p.clips[0].smooth = VideoSmoothCopy(path: url2.path, from: 0, to: media.duration, recipe: c.betweenRecipe(fps: 30))
        m.media[url2.path] = try await VideoMedia.load(url2)
        try await check(p, m, Array(36...46) + Array(76...85), speed: 0.5, 0.008, "mixed at half speed")
    }

    /** Across a cut nothing is mixed: each new frame is one of the two beside it. */
    func testNothingIsMixedAcrossACut() async throws {
        let url = try await makeClip("cut drops.mov", seconds: 1, without: [14, 15, 16]) { x, _, t in
            t < 0.5 ? SIMD3(0.7 + 0.1 * x, 0.1, 0.1) : SIMD3(0.1, 0.1, 0.7 + 0.1 * x)
        }
        var m = try await material([url])
        let media = try XCTUnwrap(m.media[url.path])
        let drops = try VideoDropFinder.analyse(media, work: VideoWork())
        XCTAssertEqual(drops.holes.map(\.missing), [3])
        let copy = VideoPatchCopy(path: folder.appendingPathComponent("patch.mov").path, from: 0, to: 1, holes: drops.holes)
        try await VideoRetime.patch(media, copy, to: URL(fileURLWithPath: copy.path), work: VideoWork())
        m.media[copy.path] = try await VideoMedia.load(URL(fileURLWithPath: copy.path))
        var p = project([url], m)
        p.fps = 30
        p.clips[0].patches = true
        p.clips[0].patched = copy
        for k in 12..<19 {
            let c = try await frame(p, m, at: (Double(k) + 0.5) / 30).at(0.5, 0.5)
            XCTAssertTrue((c.x > 0.65 && c.z < 0.2) || (c.z > 0.65 && c.x < 0.2), "frame \(k) mixes both pictures: \(c)")
            if k == 14 { XCTAssertGreaterThan(c.x, 0.65) }
            if k == 16 { XCTAssertGreaterThan(c.z, 0.65) }
        }
    }

    func testPitchStaysOrGoesWithTheSpeed() async throws {
        let url = try await makeClip("tone.mov", seconds: 2, volume: 0.3) { _, _, _ in SIMD3(repeating: 0.4) }
        var m = try await material([url])
        var p = project([url], m)
        p.clips[0].speed = 0.5
        var s = VideoExportSettings()
        s.codec = .proRes422HQ
        func tone(_ name: String) async throws -> Double {
            for w in VideoTape.wanted(p, m) {
                try await w.tape.make(from: w.source)
                m.media[w.tape.file(for: w.source).path] = try await VideoMedia.load(w.tape.file(for: w.source))
            }
            let sound = try await read(try await export(p, m, s, name: name)).sound
            // Left samples of the middle two seconds, how often they rise through zero.
            let left = stride(from: 96_000, to: 288_000, by: 2).map { sound[$0] }
            return Double(zip(left, left.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count) / 2
        }
        let kept = try await tone("kept")
        XCTAssertEqual(kept, 1000, accuracy: 30)
        p.clips[0].keepPitch = false
        let tape = try await tone("tape")
        XCTAssertEqual(tape, 500, accuracy: 15)
        // Along a ramp the pitch goes down and comes back, and the sound still ends with the picture.
        p.clips[0].speed = 1
        p.clips[0].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.25, from: 0, to: 2)
        _ = try await tone("ramp")
        let r = try await read(folder.appendingPathComponent("ramp.mov")).sound
        XCTAssertEqual(Double(r.count) / 96_000, p.clips[0].duration, accuracy: 0.05)
        func hertz(_ from: Double, _ to: Double) -> Double {
            let left = stride(from: Int(from * 48_000) * 2, to: Int(to * 48_000) * 2, by: 2).map { r[$0] }
            return Double(zip(left, left.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count) / (to - from)
        }
        let middle = p.clips[0].duration / 2
        XCTAssertEqual(hertz(0.05, 0.25), 1000, accuracy: 30)
        XCTAssertEqual(hertz(middle - 0.2, middle + 0.2), 250, accuracy: 15)
    }

    /** `RAWBOY_VIDEO_BENCH=1`: how long a second of 1080p and 4K takes to blend and to draw (the first drawing loads the model). */
    func testRetimeTimings() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RAWBOY_VIDEO_BENCH"] != nil, "Set RAWBOY_VIDEO_BENCH=1")
        for (w, h) in [(1920, 1080), (3840, 2160)] {
            let url = try await makeClip("bench\(w).mov", width: w, height: h, seconds: 0.5) { x, y, t in SIMD3(0.3 + 0.2 * sin(x * 40 + t), 0.4 + 0.1 * y, 0.3) }
            let m = try await material([url])
            for (between, speed) in [(VideoBetween.blend, 0.25), (.drawn, 0.5), (.drawn, 0.5), (.drawn, 0.25), (.blend, 4)] where between != .drawn || VideoRetime.canDraw {
                var p = project([url], m, width: w, height: h)
                p.fps = 30
                p.clips[0].between = between
                p.clips[0].speed = speed
                let start = Date()
                _ = try await withCopy(p, m)
                let shown = p.clips[0].duration
                print(String(format: "%@ %dx%d at %.0f%%: %.1f s for each second shown", between.rawValue, w, h, speed * 100, Date().timeIntervalSince(start) / shown))
            }
        }
    }
}
