import AppKit
import AVFoundation
import RawBoyEngine
import SwiftUI
import XCTest

/**
 * Pictures of Video mode as it looks at work, for a review of its screens: an edit of a dozen drawn clips with titles, a logo,
 * captions, music and a voice-over, in the window sizes people have. Runs only with `RAWBOY_VIDEO_REVIEW=<folder>`.
 */
@MainActor
final class VideoReviewShots: XCTestCase {
    private var folder: URL!
    private var out: URL!
    private var store: UserDefaults!

    override func setUp() async throws {
        guard let to = ProcessInfo.processInfo.environment["RAWBOY_VIDEO_REVIEW"] else { throw XCTSkip("RAWBOY_VIDEO_REVIEW isn't set") }
        out = URL(fileURLWithPath: to, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-video-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = UserDefaults(suiteName: folder.lastPathComponent)
    }

    override func tearDown() async throws {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        store.removePersistentDomain(forName: folder.lastPathComponent)
    }

    private func wait(_ what: String, seconds: Double = 60, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return XCTFail("Waited too long: \(what)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: Drawn clips

    private enum Scene { case sea, talk, street, hills, stage, table }

    private static func gradient(_ c: CGContext, _ r: CGRect, _ a: (Double, Double, Double), _ b: (Double, Double, Double)) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let g = CGGradient(colorSpace: space, colorComponents: [a.0, a.1, a.2, 1, b.0, b.1, b.2, 1], locations: [0, 1], count: 2)!
        c.saveGState()
        c.clip(to: r)
        c.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
        c.restoreGState()
    }

    private static func fill(_ c: CGContext, _ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: a)) }

    private static func draw(_ s: Scene, _ c: CGContext, _ w: CGFloat, _ h: CGFloat, _ t: Double) {
        let all = CGRect(x: 0, y: 0, width: w, height: h), u = min(w, h)
        switch s {
        case .sea:
            gradient(c, all, (0.2, 0.32, 0.5), (0.95, 0.62, 0.38))
            fill(c, 1, 0.86, 0.6)
            c.fillEllipse(in: CGRect(x: w * 0.62, y: h * (0.4 - 0.01 * t), width: u * 0.14, height: u * 0.14))
            gradient(c, CGRect(x: 0, y: 0, width: w, height: h * 0.4), (0.5, 0.42, 0.42), (0.1, 0.16, 0.24))
            fill(c, 0.07, 0.09, 0.12)
            let x = w * (0.2 + 0.02 * t)
            c.move(to: CGPoint(x: x, y: h * 0.37)); c.addLine(to: CGPoint(x: x + u * 0.3, y: h * 0.37)); c.addLine(to: CGPoint(x: x + u * 0.25, y: h * 0.31))
            c.addLine(to: CGPoint(x: x + u * 0.05, y: h * 0.31)); c.closePath(); c.fillPath()
            c.move(to: CGPoint(x: x + u * 0.14, y: h * 0.38)); c.addLine(to: CGPoint(x: x + u * 0.14, y: h * 0.68)); c.addLine(to: CGPoint(x: x + u * 0.28, y: h * 0.4)); c.closePath(); c.fillPath()
        case .talk:
            gradient(c, all, (0.55, 0.5, 0.44), (0.32, 0.28, 0.25))
            fill(c, 0.75, 0.72, 0.62)
            c.fill(CGRect(x: w * 0.06, y: h * 0.45, width: w * 0.2, height: h * 0.4))
            let m = w * 0.55 + CGFloat(sin(t * 2)) * u * 0.01
            fill(c, 0.16, 0.24, 0.32)
            c.addPath(CGPath(roundedRect: CGRect(x: m - u * 0.33, y: -u * 0.1, width: u * 0.66, height: h * 0.42 + u * 0.1), cornerWidth: u * 0.16, cornerHeight: u * 0.16, transform: nil)); c.fillPath()
            fill(c, 0.72, 0.52, 0.42)
            c.fill(CGRect(x: m - u * 0.06, y: h * 0.36, width: u * 0.12, height: u * 0.14))
            fill(c, 0.18, 0.12, 0.09)
            c.fillEllipse(in: CGRect(x: m - u * 0.155, y: h * 0.46, width: u * 0.31, height: u * 0.38))
            fill(c, 0.8, 0.6, 0.5)
            c.fillEllipse(in: CGRect(x: m - u * 0.125, y: h * 0.45, width: u * 0.25, height: u * 0.32))
            fill(c, 0.12, 0.09, 0.08)
            for d in [-0.05, 0.05] { c.fillEllipse(in: CGRect(x: m + u * d - u * 0.013, y: h * 0.45 + u * 0.18, width: u * 0.026, height: u * 0.018)) }
            fill(c, 0.62, 0.3, 0.28)
            c.fillEllipse(in: CGRect(x: m - u * 0.04, y: h * 0.45 + u * 0.065, width: u * 0.08, height: u * (0.014 + 0.012 * abs(sin(t * 7)))))
        case .street:
            gradient(c, all, (0.05, 0.07, 0.12), (0.12, 0.1, 0.1))
            for k in 0..<40 {
                let q = Double((k * 7919) % 1000) / 1000, z = Double((k * 104_729) % 997) / 997
                fill(c, 0.95, 0.55 + 0.35 * q, 0.25 + 0.5 * z, 0.35)
                let d = u * (0.04 + 0.08 * z)
                c.fillEllipse(in: CGRect(x: w * CGFloat((q + 0.02 * t).truncatingRemainder(dividingBy: 1)), y: h * (0.25 + 0.65 * z), width: d, height: d))
            }
            gradient(c, CGRect(x: 0, y: 0, width: w, height: h * 0.25), (0.16, 0.13, 0.12), (0.05, 0.05, 0.06))
        case .hills:
            gradient(c, all, (0.5, 0.66, 0.82), (0.88, 0.88, 0.82))
            for k in 0..<4 {
                let f = Double(k) / 3
                fill(c, 0.46 - 0.28 * f, 0.56 - 0.24 * f, 0.5 - 0.34 * f)
                c.move(to: .zero)
                for i in 0...40 {
                    let x = Double(i) / 40
                    c.addLine(to: CGPoint(x: w * x, y: h * (0.62 - 0.16 * Double(k) + 0.07 * sin(x * (5 + 3 * f) + Double(k) * 1.7 + 0.1 * t))))
                }
                c.addLine(to: CGPoint(x: w, y: 0)); c.closePath(); c.fillPath()
            }
        case .stage:
            gradient(c, all, (0.04, 0.03, 0.08), (0.16, 0.06, 0.14))
            for k in 0..<4 {
                fill(c, k % 2 == 0 ? 0.9 : 0.45, 0.4, k % 2 == 0 ? 0.45 : 0.95, 0.24)
                let x = w * (0.2 + 0.2 * Double(k)), s = CGFloat(sin(t + Double(k))) * w * 0.08
                c.move(to: CGPoint(x: x, y: h)); c.addLine(to: CGPoint(x: x + s - u * 0.16, y: 0)); c.addLine(to: CGPoint(x: x + s + u * 0.16, y: 0)); c.closePath(); c.fillPath()
            }
            fill(c, 0.02, 0.02, 0.03)
            c.fillEllipse(in: CGRect(x: w * 0.47, y: h * 0.5, width: u * 0.11, height: u * 0.13))
            c.addPath(CGPath(roundedRect: CGRect(x: w * 0.47 - u * 0.05, y: 0, width: u * 0.21, height: h * 0.52), cornerWidth: u * 0.06, cornerHeight: u * 0.06, transform: nil)); c.fillPath()
        case .table:
            gradient(c, all, (0.86, 0.83, 0.78), (0.66, 0.54, 0.42))
            fill(c, 0.96, 0.95, 0.92)
            c.fillEllipse(in: CGRect(x: w * 0.3, y: h * 0.18, width: u * 0.6, height: u * 0.5))
            fill(c, 0.3, 0.17, 0.1)
            c.fillEllipse(in: CGRect(x: w * 0.3 + u * 0.12, y: h * 0.18 + u * 0.1, width: u * 0.36, height: u * 0.3))
            fill(c, 0.75, 0.55, 0.38)
            c.fillEllipse(in: CGRect(x: w * 0.3 + u * (0.2 + 0.01 * t), y: h * 0.18 + u * 0.18, width: u * 0.18, height: u * 0.14))
        }
    }

    /** An H.264 clip of a drawn scene, with a sound that comes and goes like speech when [loud] is above 0. */
    private func film(_ name: String, _ scene: Scene, _ seconds: Double, tall: Bool = false, loud: Float = 0.4) async throws -> URL {
        let url = folder.appendingPathComponent(name), w = tall ? 1080 : 1920, h = tall ? 1920 : 1080, fps = 25
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        if loud > 0 { writer.add(sound) }
        guard writer.startWriting() else { throw try XCTUnwrap(writer.error) }
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps)), total = loud > 0 ? Int(seconds * 48_000) : 0
        var f = 0, at = 0
        let end = Date().addingTimeInterval(60)
        while f < frames || at < total {
            if Date() > end { return url }
            if f < frames, input.isReadyForMoreMediaData {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
                let b = try XCTUnwrap(buffer)
                CVPixelBufferLockBaseAddress(b, [])
                if let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                    Self.draw(scene, c, CGFloat(w), CGFloat(h), Double(f) / Double(fps))
                }
                CVPixelBufferUnlockBaseAddress(b, [])
                XCTAssertTrue(adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))))
                f += 1
                if f == frames { input.markAsFinished() }
            } else if at < total, sound.isReadyForMoreMediaData {
                let n = min(4800, total - at)
                XCTAssertTrue(sound.append(try Self.speech(at, n, loud)))
                at += n
                if at == total { sound.markAsFinished() }
            } else {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }

    private static func level(_ t: Double) -> Double { max(0.02, abs(sin(t * 5.1) * sin(t * 1.3 + 0.4)) * (sin(t * 0.7) > -0.6 ? 1 : 0.05)) }

    private static func speech(_ at: Int, _ n: Int, _ loud: Float) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let samples = (0..<n).map { i -> Float in
            let t = Double(at + i) / 48_000
            return loud * Float(sin(2 * .pi * 220 * t) * level(t))
        }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                           dataLength: n * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let b = try XCTUnwrap(block)
        samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: b, offsetIntoDestination: 0, dataLength: n * 4) }
        var made: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: b, formatDescription: try XCTUnwrap(format), sampleCount: n,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &made)
        return try XCTUnwrap(made)
    }

    private func tune(_ name: String, _ seconds: Double, _ level: @escaping (Double) -> Double) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let n = Int(seconds * 24_000)
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)))
        b.frameLength = AVAudioFrameCount(n)
        let p = try XCTUnwrap(b.floatChannelData)[0]
        for i in 0..<n {
            let t = Double(i) / 24_000
            p[i] = Float(sin(2 * .pi * 330 * t) * level(t))
        }
        try file.write(from: b)
        return url
    }

    private func logo() throws -> URL {
        let url = folder.appendingPathComponent("studio-logo.png")
        let c = try XCTUnwrap(CGContext(data: nil, width: 600, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        Self.fill(c, 1, 1, 1, 0.92)
        c.addPath(CGPath(roundedRect: CGRect(x: 10, y: 10, width: 580, height: 220), cornerWidth: 40, cornerHeight: 40, transform: nil)); c.fillPath()
        Self.fill(c, 0.1, 0.1, 0.1)
        c.fillEllipse(in: CGRect(x: 50, y: 60, width: 120, height: 120))
        c.fill(CGRect(x: 210, y: 130, width: 320, height: 34)); c.fill(CGRect(x: 210, y: 78, width: 220, height: 24))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(c.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    // MARK: Pictures

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /** The picture of a window of our own as the system draws it, the player's picture included. */
    private static let capture: Capture? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Capture.self) }

    private func write(_ image: CGImage, _ name: String) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(out.appendingPathComponent(name + ".png") as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        print("VIDEO-REVIEW \(name) \(image.width)x\(image.height)")
    }

    /** Shows [view] in a window and keeps its picture twice: as the system shows it and as the views draw themselves. */
    private func show<V: View>(_ name: String, _ w: CGFloat, _ h: CGFloat, _ m: VideoEditorModel?, _ view: V, then act: ((NSView) async throws -> Void)? = nil) async throws {
        let size = CGSize(width: w, height: h)
        let host = NSHostingView(rootView: view.frame(width: w, height: h).background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark).tint(RawBoyColors.amber))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        window.orderFrontRegardless()
        for _ in 0..<25 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if let act {
            try await act(host)
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        if let image = Self.capture?(.null, 8, UInt32(window.windowNumber), 9)?.takeRetainedValue() { try write(image, name) } else { print("VIDEO-REVIEW \(name): the system gave no picture") }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let image = bitmap.cgImage { try write(image, name + "-drawn") }
        if let m, !m.project.clips.isEmpty { await m.writeFrame(to: out.appendingPathComponent(name + "-frame.jpg"), quiet: true) }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func canvas(in v: NSView) -> VideoTimelineCanvas? {
        if let c = v as? VideoTimelineCanvas { return c }
        for s in v.subviews { if let c = canvas(in: s) { return c } }
        return nil
    }

    func testReviewShots() async throws {
        let model = { VideoEditorModel(store: self.store, recovery: self.folder.appendingPathComponent("Autosave", isDirectory: true)) }
        try await show("a1-empty", 1440, 848, nil, VideoEditorView(model: model()))

        let m = model()
        let files: [(String, Scene, Double, Bool, Float)] = [
            ("C0412.mov", .sea, 6, false, 0.1), ("C0415.mov", .talk, 9, false, 0.5), ("PXL_20261219_151312345.mov", .street, 4, false, 0.2),
            ("C0417.mov", .talk, 7, false, 0.5), ("PXL_20261219_153020118.mov", .hills, 5, false, 0.1), ("C0421.mov", .stage, 6, false, 0.6),
            ("Backstage portrait.mov", .talk, 5, true, 0.3), ("C0423.mov", .table, 4, false, 0), ("C0424.mov", .stage, 5, false, 0.6),
            ("PXL_20261220_091544002.mov", .sea, 4, false, 0.1), ("C0430.mov", .street, 3, false, 0.2), ("C0431.mov", .talk, 8, false, 0.5),
        ]
        var urls: [URL] = []
        for f in files { urls.append(try await film(f.0, f.1, f.2, tall: f.3, loud: f.4)) }
        m.addFiles(urls)
        try await wait("the clips") { m.project.clips.count == files.count }
        m.addAudio(try tune("Night drive (master).wav", 40) { 0.5 * (0.35 + 0.65 * abs(sin($0 * 6.6))) }, at: 0)
        try await wait("music") { m.project.audio.count == 1 }
        m.addAudio(try tune("Voice-over 1.wav", 9) { 0.7 * Self.level($0) }, at: 21, voice: true)
        try await wait("voice") { m.project.audio.count == 2 }
        m.addAbove([try logo()], at: 2)
        try await wait("logo") { m.project.overlays.count == 1 }
        let ids = m.project.clips.map(\.id)
        m.edit { p in
            p.audio[0].duck = 0.35
            p.clips[1].transition = VideoTransition(kind: .fade, duration: 0.8)
            p.clips[4].transition = VideoTransition(kind: .leak, duration: 0.6)
            p.clips[4].speed = 0.5
            p.clips[7].hidden = true
            p.markers = [VideoMarker(time: 0, name: "Intro"), VideoMarker(time: 14.2, name: "How we met"), VideoMarker(time: 33, name: "On stage"), VideoMarker(time: 47, name: "")]
            p.overlays[0].place = VideoPlace(x: 0.88, y: 0.12, width: 0.16)
            let said = "We started this band in a garage in Lviv with two guitars and a very old amp".split(separator: " ").map(String.init)
            for k in [1, 3, 11] {
                let step = p.clips[k].sourceDuration / Double(said.count + 1)
                p.transcripts[p.clips[k].path] = VideoTranscript(language: "en", words: said.enumerated().map {
                    VideoWord(from: 0.2 + Double($0.offset) * step, to: 0.2 + Double($0.offset + 1) * step - 0.03, text: $0.element)
                })
            }
            p.captions.burnIn = true
        }
        m.seek(to: 8)
        m.addTitle(.lowerThird)
        m.typingTitle = nil
        let name = try XCTUnwrap(m.project.titles.first?.id)
        m.editTitle(name) { $0.text = "Olena Koval\nSinger"; $0.duration = 4 }
        m.seek(to: 0.4)
        m.addTitle(.headline)
        m.typingTitle = nil
        let head = try XCTUnwrap(m.project.titles.last?.id)
        m.editTitle(head) { $0.text = "Backstage" }
        m.addVersion("Vertical 9:16", 1080, 1920)
        m.addVersion("Square", 1080, 1080)
        m.versionID = nil
        m.seek(to: 9.5)
        try await wait("the preview") { !m.isRebuilding }

        m.selected = nil
        try await show("a2-nothing-selected", 1440, 848, m, VideoEditorView(model: m))
        m.selected = ids[1]
        try await show("a3-clip", 1440, 848, m, VideoEditorView(model: m))
        try await show("a4-clip-large", 2300, 1240, m, VideoEditorView(model: m))
        try await show("a5-clip-small", 1100, 680, m, VideoEditorView(model: m))
        m.selected = name
        try await show("a6-title", 1440, 848, m, VideoEditorView(model: m))
        m.typingTitle = name
        try await show("a7-typing", 1440, 848, m, VideoEditorView(model: m))
        m.typingTitle = nil

        m.selected = ids[1]
        m.editSelected { $0.grade.kind = .look; $0.grade.choice = m.looks.dropFirst(3).first?.id; $0.grade.exposureEv = 0.4; $0.grade.temperature = 0.2 }
        m.toggleDivider()
        m.aids.clipping = true
        m.scopesShown = true
        try await wait("the look") { !m.isRebuilding }
        try await show("a8-scopes", 1440, 848, m, VideoEditorView(model: m))
        m.toggleDivider()
        m.aids.clipping = false
        m.scopesShown = false

        // A trim under way, by the timeline's own mouse methods.
        try await show("a9-trim", 1440, 848, m, VideoEditorView(model: m)) { host in
            guard let c = self.canvas(in: host), let r = c.layout.items.first(where: { $0.id == ids[3] })?.rect else { return XCTFail("no timeline") }
            let from = CGPoint(x: r.maxX - 3, y: r.midY)
            c.press(from)
            for k in 1...8 { c.drag(to: CGPoint(x: from.x - CGFloat(k) * 5, y: from.y), snap: false) }
        }
        m.cancelDrag()
        m.endPeek()

        m.selected = ids[1]
        m.found = []
        try await show("b1-picking", 1440, 848, m, VideoEditorView(model: m)) { _ in m.startPicking(.cover(.blur)) }
        m.picking = nil

        m.coverFinder = { _, parts in
            let at: [VideoBodyPart: (Double, Double, Double, Double)] = [.face: (0.55, 0.36, 0.14, 0.3), .chest: (0.55, 0.75, 0.24, 0.24), .groin: (0.55, 0.95, 0.16, 0.12)]
            return VideoCoverFinds(found: parts.compactMap { q in at[q].map { VideoFound(part: q, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: $0.0, y: $0.1, w: $0.2, h: $0.3)])) } }, from: 0, to: 60)
        }
        m.setAutoCover(.both)
        try await wait("Auto Cover") { m.project.unsearched.isEmpty }
        m.selected = nil
        try await show("b2-auto-cover", 1440, 848, m, VideoEditorView(model: m))
        m.selected = ids[1]
        for (n, p) in [("Writing captions, C0415.mov", 0.35), ("Looking for faces in C0417.mov", 0.6), ("Making frames in between for PXL_20261219_153020118.mov", 0.1)] {
            var line = VideoTaskLine(name: n, work: VideoWork())
            line.progress = p
            m.works.append(line)
        }
        m.missing = [m.project.clips[5].path]
        try await show("b3-covers-and-work", 1440, 848, m, VideoEditorView(model: m))
        m.works = []
        m.missing = []

        m.versionID = m.project.versions.first?.id
        m.safeAreaOf = "reels"
        m.selected = ids[1]
        try await wait("the vertical version") { !m.isRebuilding }
        try await show("b4-vertical", 1440, 848, m, VideoEditorView(model: m))
        m.versionID = nil
        m.safeAreaOf = nil
        try await wait("the main version") { !m.isRebuilding }

        // The whole panel, longer than any window.
        m.selected = ids[4]
        m.editSelected { c in
            c.grade.kind = .look
            c.grade.choice = m.looks.first?.id
            VideoEditorModel.setRamp(&c, .slowMiddle, 0.3)
        }
        for tab in VideoClipTab.allCases {
            m.clipTab = tab
            try await show("c1-\(tab)", 312, 900, nil, VStack(spacing: 6) { VideoPanelHead(model: m); VideoInspector(model: m); Spacer(minLength: 0) }.frame(width: 282).padding(14))
        }
        m.clipTab = .covers
        try await show("c1-clip-panel", 312, 900, nil, VStack(spacing: 6) { VideoPanelHead(model: m); VideoInspector(model: m); Spacer(minLength: 0) }.frame(width: 282).padding(14))
        m.selected = ids[1]
        try await show("c2-cover-panel", 312, 3000, nil, VStack(spacing: 6) { VideoPanelHead(model: m); VideoInspector(model: m); Spacer(minLength: 0) }.frame(width: 282).padding(14))
        m.selected = nil
        try await show("c3-video-panel", 312, 2000, nil, VStack(spacing: 6) { VideoPanelHead(model: m); VideoInspector(model: m); Spacer(minLength: 0) }.frame(width: 282).padding(14))
        m.selected = m.project.audio[0].id
        try await show("c4-sound-panel", 312, 700, nil, VStack(spacing: 6) { VideoPanelHead(model: m); VideoInspector(model: m); Spacer(minLength: 0) }.frame(width: 282).padding(14))

        m.siteChoice.sites = ["youtube", "shorts", "reels"]
        try await show("d1-export-sites", 560, 980, nil, VideoExportSheet(model: m))
        UserDefaults.standard.set(false, forKey: "desktop.video.exportForSites")
        for (k, s) in [VideoExportJob.State.done("212 MB, 1 pass"), .running(progress: 0.42, pass: 2), .waiting].enumerated() {
            var j = VideoExportJob(url: folder.appendingPathComponent(["Backstage YouTube.mp4", "Backstage Shorts.mp4", "Backstage Reels.mp4"][k]), project: m.project,
                                   settings: m.exportSettings, material: m.material, range: (0, 10))
            j.state = s
            m.jobs.append(j)
        }
        m.exportSettings.rateMode = .fileSize
        try await show("d2-export-file", 560, 700, nil, VideoExportSheet(model: m))
        UserDefaults.standard.removeObject(forKey: "desktop.video.exportForSites")
        m.jobs = []
        try await show("d3-montage", 500, 480, nil, VideoMontageSheet(model: m))
        m.seek(to: 9.5)
        m.selected = ids[4]
        m.clipTab = .look
        try await show("d4-large", 1440, 848, m, VideoEditorView(model: m).environment(\.interfaceScale, 1.25))
        XCTAssertNil(m.message)
    }
}
