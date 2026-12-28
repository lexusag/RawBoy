import AVFoundation
import CoreLocation
import ImageIO
import XCTest
@testable import RawBoyEngine

/** What an export promises and keeps: the file's size before it is made, its EXIF, and no place when none is wanted. */
final class ExportSampleTests: XCTestCase {
    private func settings(_ format: ExportFormat, _ quality: Int = 90, side: Int? = nil) -> ExportSettings {
        ExportSettings(format: format, jpegQuality: quality, jpegEncoder: .jpegli, maxLongSide: side, downscaleSharpen: side == nil ? 0 : 0.5)
    }

    private func weigh(_ image: RawImage, _ params: ShaderParams, _ name: String, budget: Int, within: Double) throws {
        for side in [nil, 3000, 2048, 1280] as [Int?] {
            let sample = try Exporter().sample(image, params: params, settings: settings(.jpeg, side: side), budget: budget)
            let cases: [ExportSettings] = side == nil || side == 2048
                ? [settings(.jpeg, 100, side: side), settings(.jpeg, side: side), settings(.jpeg, 50, side: side), settings(.heic, side: side),
                   settings(.png, side: side), settings(.tiff, side: side)]
                : [settings(.jpeg, side: side)]
            for s in cases {
                let url = try Exporter().export(image, sourceName: name, params: params, settings: s)
                defer { try? FileManager.default.removeItem(at: url) }
                let real = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
                let promised = try sample.bytes(s)
                let off = Double(promised) / Double(real) - 1
                print("SIZE \(name) \(s.format.rawValue) q\(s.jpegQuality) \(side ?? 0): \(promised) for \(real), \(String(format: "%+.1f%%", off * 100))")
                XCTAssertLessThan(abs(off), within, "\(name) \(s.format) \(side ?? 0)")
            }
        }
    }

    /** Uneven on purpose: noise that grows to one side, over a gradient. */
    func testPromisedSizeIsTheFilesSize() throws {
        let w = 3200, h = 2400
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        var seed: UInt32 = 7
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let noise = Int(seed >> 24) * x / w / 4
                    rgba[(y * w + x) * 4 + c] = UInt8(min(255, 40 + y * 120 / h + noise))
                }
            }
        }
        let url = ProcessScratch.temporary.appendingPathComponent("noise-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try ThumbnailRenderer.cgImage(rgba, w, h), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext())
        try weigh(image, copy.shaderParams(copy.defaults, lut: nil, film: nil), "noise", budget: 2_000_000, within: 0.12)
    }

    /** Stopped between two tiles, an export or a sample ends there and leaves no file. */
    func testStoppedExportEndsAtTheNextTile() throws {
        let w = 3200, h = 2400
        let url = ProcessScratch.temporary.appendingPathComponent("stop-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try ThumbnailRenderer.cgImage([UInt8](repeating: 120, count: w * h * 4), w, h), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext()), params = copy.shaderParams(copy.defaults, lut: nil, film: nil)
        for format in [ExportFormat.jpeg, .heic, .png, .tiff] {
            for side in [nil, 2048] as [Int?] {
                let exporter = Exporter(), name = "stopped-\(UUID().uuidString)"
                var asked = 0
                exporter.stopped = {
                    asked += 1
                    return asked > 3
                }
                XCTAssertThrowsError(try exporter.export(image, sourceName: name, params: params, settings: settings(format, side: side))) {
                    XCTAssertTrue($0 is CancellationError, "\(format)")
                }
                XCTAssertEqual(asked, 4)
                let left = try FileManager.default.contentsOfDirectory(atPath: ProcessScratch.temporary.path).filter { $0.hasPrefix(name) }
                XCTAssertEqual(left, [])
            }
        }
        // A sample at the photo's own size is made of some of its tiles only.
        let exporter = Exporter()
        var tiles = 0
        exporter.stopped = {
            tiles += 1
            return false
        }
        _ = try exporter.sample(image, params: params, settings: settings(.jpeg), budget: 2_000_000)
        XCTAssertLessThan(tiles, 12, "of the 20 there are")
    }

    /** RAWBOY_SIZE_FILES=a.dng:b.raf, real photos. */
    func testPromisedSizeOfPhotos() throws {
        let files = ProcessInfo.processInfo.environment["RAWBOY_SIZE_FILES"]?.split(separator: ":") ?? []
        try XCTSkipIf(files.isEmpty)
        for f in files {
            let url = URL(fileURLWithPath: String(f))
            let image = try RawImage.open(url: url)
            defer { image.close() }
            let copy = WorkingCopy(image, context: RenderContext())
            var p = copy.defaults
            p.wideColor = true
            try weigh(image, copy.shaderParams(p, lut: nil, film: nil), url.lastPathComponent, budget: 4_000_000, within: 0.15)
        }
    }

    /** A JPEG with a camera, a date and a place. */
    private func placed() throws -> URL {
        let url = ProcessScratch.temporary.appendingPathComponent("placed-\(UUID().uuidString).jpg")
        let image = try ThumbnailRenderer.cgImage([UInt8](repeating: 128, count: 640 * 480 * 4), 640, 480)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 15 Pro Max"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:24 09:12:00", kCGImagePropertyExifISOSpeedRatings: [100],
                                             kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifExposureTime: 0.004],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50.45, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 30.52, kCGImagePropertyGPSLongitudeRef: "E"],
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func testEveryFormatKeepsItsExifAndLeavesThePlaceOutWhenAsked() throws {
        let source = try placed()
        defer { try? FileManager.default.removeItem(at: source) }
        let image = try RawImage.open(url: source)
        defer { image.close() }
        XCTAssertNotNil(image.metadata.gps)
        let copy = WorkingCopy(image, context: RenderContext())
        for format in ExportFormat.allCases {
            for place in [true, false] {
                var s = settings(format)
                s.includeLocation = place
                let url = try Exporter().export(image, sourceName: "placed", params: copy.shaderParams(copy.defaults, lut: nil, film: nil), settings: s,
                                                naming: OutputNaming(suffix: "\(place)"))
                defer { try? FileManager.default.removeItem(at: url) }
                XCTAssertEqual(url.pathExtension, format.fileExtension)
                let read = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                XCTAssertEqual(CGImageSourceGetType(read) as String?, format.uti)
                XCTAssertNotNil(CGImageSourceCreateImageAtIndex(read, 0, nil), "\(format)")
                let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(read, 0, nil) as? [CFString: Any])
                let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel] as? String, "iPhone 15 Pro Max", "\(format)")
                XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal] as? String, "2026:12:24 09:12:00", "\(format)")
                XCTAssertEqual((exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first, 100, "\(format)")
                let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any]
                XCTAssertEqual((gps?[kCGImagePropertyGPSLatitude] as? Double).map { ($0 * 100).rounded() }, place ? 5045 : nil, "\(format) \(place)")
                if !place { XCTAssertNil(try RawImage.open(url: url).metadata.gps, "\(format)") }
            }
        }
    }

    func testPngExifStandsBeforeThePixelsOnce() throws {
        XCTAssertNil(ExifWriter.insertPngExif(Data([1, 2, 3]), [1]))
        let url = ProcessScratch.temporary.appendingPathComponent("exif-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try ThumbnailRenderer.cgImage([UInt8](repeating: 9, count: 16 * 16 * 4), 16, 16), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let png = try Data(contentsOf: url)
        let once = try XCTUnwrap(ExifWriter.insertPngExif(png, [1, 2, 3])), twice = try XCTUnwrap(ExifWriter.insertPngExif(once, [1, 2, 3]))
        XCTAssertEqual(once, twice)
        let exif = try XCTUnwrap(once.range(of: Data("eXIf".utf8)))
        XCTAssertNil(once.range(of: Data("eXIf".utf8), in: exif.upperBound..<once.count), "ImageIO's own one goes")
        XCTAssertNotNil(CGImageSourceCreateWithData(once as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let pixels = try XCTUnwrap(once.range(of: Data("IDAT".utf8)))
        XCTAssertLessThan(exif.lowerBound, pixels.lowerBound)
    }

    func testSidecarHoldsTheEdits() throws {
        let dir = ProcessScratch.temporary.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("IMG_1.dng")
        try Data([0]).write(to: photo)
        XCTAssertNil(try DevelopSidecar.write(beside: photo, params: DevelopParams(), defaults: DevelopParams()))
        var p = DevelopParams()
        p.exposure = 1.25
        p.wideColor = true
        let file = try XCTUnwrap(DevelopSidecar.write(beside: photo, params: p, defaults: DevelopParams()))
        XCTAssertEqual(file.lastPathComponent, "IMG_1.xmp")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("rawboy:Develop") && text.contains("1.25"))
    }

    /** Levels and curves go the whole way: saved edits, the file, its promised size and the XMP file for a computer. */
    @MainActor func testLevelsAndCurveAreInTheFile() async throws {
        let w = 800, h = 600
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<w * h { for c in 0..<3 { rgba[i * 4 + c] = UInt8(30 + (i % w) * 190 / w - c * 8) } }
        let dir = ProcessScratch.temporary.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ramp.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try ThumbnailRenderer.cgImage(rgba, w, h), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let session = PhotoSession(onMessage: { _ in })
        defer { session.close() }
        let opened = try await session.open(url) { $0 }
        var p = opened.defaults
        p.tone[levels: .rgb] = LevelsSetting(black: 40, mid: 1.4, white: 230)
        p.tone[curve: .blue] = [CurvePoint(0, 0.2), CurvePoint(1, 0.8)]
        // As the queue does it: from the saved edits.
        let saved = try JSONSerialization.data(withJSONObject: Edits.encodeFull(p))
        let edits = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let read = try XCTUnwrap(Edits.decodeFull(edits, defaults: opened.defaults))
        XCTAssertEqual(read.tone, p.tone)

        func pixels(_ p: DevelopParams) async throws -> [UInt8] {
            let file = try await session.export(p, defaults: opened.defaults, sourceName: "ramp.png", settings: settings(.png), directory: dir) { _ in }
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            var out = [UInt8](repeating: 0, count: w * h * 4)
            let space = try XCTUnwrap(image.colorSpace)
            out.withUnsafeMutableBytes {
                CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return out
        }
        let plain = try await pixels(opened.defaults), toned = try await pixels(read)
        for x in stride(from: 40, to: w, by: 80) {
            let i = (h / 2 * w + x) * 4
            func levels(_ v: UInt8) -> Double { pow(min(max((Double(v) - 40) / 190, 0), 1), 1 / 1.4) }
            for c in 0..<3 {
                let v = levels(plain[i + c]), want = c == 2 ? 0.2 + 0.6 * v : v
                XCTAssertEqual(Double(toned[i + c]), want * 255, accuracy: 3, "x \(x), channel \(c)")
            }
        }
        // Layers: a painted one and a radial, each with its own levels, five others that do nothing; elsewhere the photo is as it was.
        var layered = opened.defaults
        layered.masks = (0..<5).map { MaskLayer(id: "idle\($0)", name: "Idle", shape: .radial(cx: 0.5, cy: 0.5, rx: 0.4, ry: 0.4, angle: 0, feather: 50)) }
        var lifted = LayerAdjust(), cut = LayerAdjust()
        lifted.tone[levels: .rgb] = LevelsSetting(black: 0, mid: 2, white: 255)
        cut.tone[levels: .rgb] = LevelsSetting(outWhite: 0)
        var painted = MaskLayer(id: "painted", name: "Painted", shape: .brush, adjust: lifted)
        painted.strokes = [BrushStroke(id: "s", erase: false, auto: true, radius: 0.08, hardness: 90, flow: 100, points: [0.3, 0.5, 0.31, 0.5])]
        layered.masks += [painted, MaskLayer(id: "round", name: "Round", shape: .radial(cx: 0.75, cy: 0.5, rx: 0.1, ry: 0.1, angle: 0, feather: 10), adjust: cut)]
        let kept = try JSONSerialization.data(withJSONObject: Edits.encodeFull(layered))
        let again = try XCTUnwrap(Edits.decodeFull(try XCTUnwrap(JSONSerialization.jsonObject(with: kept) as? [String: Any]), defaults: opened.defaults))
        XCTAssertEqual(again.masks, layered.masks)
        let withLayers = try await pixels(again)
        func green(_ of: [UInt8], _ x: Double, _ y: Double) -> Double { Double(of[(Int(y * Double(h)) * w + Int(x * Double(w))) * 4 + 1]) }
        XCTAssertEqual(green(withLayers, 0.3, 0.5), pow(green(plain, 0.3, 0.5) / 255, 0.5) * 255, accuracy: 3)
        XCTAssertLessThan(green(withLayers, 0.75, 0.5), 3)
        for (x, y) in [(0.3, 0.1), (0.75, 0.9), (0.5, 0.5)] { XCTAssertEqual(green(withLayers, x, y), green(plain, x, y), accuracy: 1) }

        let sample = try await session.exportSample(read, defaults: opened.defaults, settings: settings(.jpeg))
        XCTAssertGreaterThan(try sample.bytes(settings(.jpeg)), 1000)
        let sidecar = try XCTUnwrap(DevelopSidecar.write(beside: url, params: read, defaults: opened.defaults))
        XCTAssertTrue(try String(contentsOf: sidecar, encoding: .utf8).contains("tone"))
    }

    func testAPlaceIsWipedAndNothingElse() throws {
        let file = try placed()
        defer { try? FileManager.default.removeItem(at: file) }
        let before = try Data(contentsOf: file)
        XCTAssertTrue(LocationEraser.hasPlace(file))
        XCTAssertTrue(LocationEraser.clear(file))
        XCTAssertFalse(LocationEraser.hasPlace(file))
        let after = try Data(contentsOf: file)
        XCTAssertEqual(before.count, after.count)
        XCTAssertLessThan(zip(before, after).filter { $0 != $1 }.count, 200)
        let read = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(read, 0, nil) as? [CFString: Any])
        XCTAssertNil((props[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude])
        XCTAssertEqual((props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String, "iPhone 15 Pro Max")
        let image = try RawImage.open(url: file)
        defer { image.close() }
        XCTAssertNil(image.metadata.gps)
        XCTAssertEqual(image.metadata.dateTimeOriginal, "2026:12:24 09:12:00")
        var other = Data("no picture here".utf8)
        XCTAssertFalse(LocationEraser.erase(&other))
        // A TIFF, as a DNG is one: our own with a place in it.
        let source = try placed()
        defer { try? FileManager.default.removeItem(at: source) }
        let full = try RawImage.open(url: source)
        defer { full.close() }
        let copy = WorkingCopy(full, context: RenderContext())
        let tiff = try Exporter().export(full, sourceName: "place", params: copy.shaderParams(copy.defaults, lut: nil, film: nil), settings: settings(.tiff))
        defer { try? FileManager.default.removeItem(at: tiff) }
        XCTAssertNotNil(try RawImage.open(url: tiff).metadata.gps)
        XCTAssertTrue(try LocationEraser.erase(tiff))
        XCTAssertNil(try RawImage.open(url: tiff).metadata.gps)
    }


    // MARK: - Videos

    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let n = UInt32(body.count + 8)
        return [UInt8(n >> 24), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + type.unicodeScalars.map { UInt8($0.value) } + body
    }

    /** A real video of a few frames with [metadata]. */
    private func video(_ type: AVFileType, _ metadata: [AVMetadataItem]) async throws -> URL {
        let url = ProcessScratch.temporary.appendingPathComponent("placed-\(UUID().uuidString).\(type == .mov ? "mov" : "mp4")")
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.metadata = metadata
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<5 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: Int64(i), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    private func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /** Wiped where it stands: the same length, the same pictures, the camera's name still there. */
    func testAVideosPlaceIsWipedAndNothingElse() async throws {
        let place = "+50.4501+030.5234+179.000/"
        let cases: [(AVFileType, [AVMetadataItem])] = [
            (.mov, [item(.quickTimeMetadataLocationISO6709, place), item(.quickTimeMetadataModel, "iPhone 15 Pro Max")]),
            (.mov, [item(.quickTimeUserDataLocationISO6709, place), item(.quickTimeUserDataModel, "iPhone 15 Pro Max")]),
        ]
        for (type, metadata) in cases {
            let file = try await video(type, metadata)
            defer { try? FileManager.default.removeItem(at: file) }
            let before = try Data(contentsOf: file)
            XCTAssertNotNil(before.range(of: Data("+50.4501".utf8)), "the place is in the file to begin with")
            XCTAssertTrue(VideoLocationEraser.hasPlace(file))
            XCTAssertEqual(try Data(contentsOf: file), before, "only asked")
            XCTAssertTrue(VideoLocationEraser.clear(file))
            XCTAssertFalse(VideoLocationEraser.hasPlace(file))
            let after = try Data(contentsOf: file)
            XCTAssertEqual(after.count, before.count)
            XCTAssertNil(after.range(of: Data("50.4501".utf8)))
            XCTAssertLessThan(zip(before, after).filter { $0 != $1 }.count, 200)
            let asset = AVURLAsset(url: file)
            var values: [String] = []
            for format in try await asset.load(.availableMetadataFormats) {
                for item in try await asset.loadMetadata(for: format) { if let v = try await item.load(.stringValue) { values.append(v) } }
            }
            XCTAssertFalse(values.contains { $0.contains("50.45") })
            XCTAssertTrue(values.contains("iPhone 15 Pro Max"))
            let duration = try await asset.load(.duration).seconds
            XCTAssertEqual(duration, 5.0 / 30, accuracy: 0.05)
        }
    }

    func testAVideosPlaceInOtherBoxes() throws {
        func file(_ bytes: [UInt8]) throws -> URL {
            let url = ProcessScratch.temporary.appendingPathComponent("boxes-\(UUID().uuidString).mp4")
            try Data(bytes).write(to: url)
            return url
        }
        let ftyp = box("ftyp", Array("isom".utf8)), place = Array("+50.4501+030.5234/".utf8)
        // Android's and 3GPP's tags, a terminated list, the index after a box with a 64 bit size.
        let long: [UInt8] = [0, 0, 0, 1] + Array("mdat".utf8) + [0, 0, 0, 0, 0, 0, 0, 20] + [1, 2, 3, 4]
        let tags = box("udta", box("\u{A9}xyz", [0, 18, 0x15, 0xC7] + place) + box("loci", [0, 0, 0, 0] + place) + box("name", [7, 7]) + [0, 0, 0, 0])
        var url = try file(ftyp + long + box("moov", box("trak", tags) + tags))
        XCTAssertTrue(VideoLocationEraser.clear(url))
        var after = try Data(contentsOf: url)
        XCTAssertNil(after.range(of: Data("50.45".utf8)))
        XCTAssertNil(after.range(of: Data("loci".utf8)))
        XCTAssertNotNil(after.range(of: Data(box("name", [7, 7]))))
        // Nothing to wipe: not a byte changes.
        let clean = ftyp + box("moov", box("udta", box("name", [1])))
        url = try file(clean)
        XCTAssertFalse(VideoLocationEraser.hasPlace(url))
        XCTAssertTrue(VideoLocationEraser.clear(url))
        after = try Data(contentsOf: url)
        XCTAssertEqual(after, Data(clean))
        // What can't be wiped is said: a track of places, XMP, half a file, no video at all.
        let stsd = box("trak", box("mdia", box("minf", box("stbl", box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + box("gpmd", [0, 0, 0, 0]))))))
        for bad in [ftyp + box("moov", stsd), clean + box("uuid", Array("<exif:GPSLatitude>50".utf8)), Array(clean.dropLast(3)), Array("no video here".utf8), []] {
            url = try file(bad)
            XCTAssertFalse(VideoLocationEraser.clear(url))
            XCTAssertTrue(VideoLocationEraser.hasPlace(url))
        }
    }
}
