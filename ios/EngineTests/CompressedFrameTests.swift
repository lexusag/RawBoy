import CoreVideo
import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * A timelapse frame compressed after its series (lossy JPEG XL, `DngPreview.rewrite(compress:)`) has to develop as the
 * original did: a clip is rendered again from whichever of the two each frame is by then. Both go through the video's own
 * develop (`FrameDeveloper`), as shot and with the shadows pushed up. Needs `.raw/jxl/Bayer-test.dng` (a Bayer frame) and
 * `.raw/jxl/IMG_20261128_183140.dng` (ProRAW); RAWBOY_PARITY_DIR adds every DNG of a folder.
 */
final class CompressedFrameTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".raw/jxl")
    private static let real = folder.appendingPathComponent("Bayer-test.dng")
    private static let proRaw = folder.appendingPathComponent("IMG_20261128_183140.dng")

    private var frames: [URL] {
        var all = [Self.real, Self.proRaw]
        if let dir = ProcessInfo.processInfo.environment["RAWBOY_PARITY_DIR"] {
            let extra = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            all += extra.filter { $0.pathExtension == "dng" && !$0.lastPathComponent.hasSuffix("-jxl.dng") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        return all
    }

    /** A rendered frame's BGRA bytes without the alpha. */
    private struct Picture {
        var width = 0, height = 0
        var rgb: [UInt8] = []

        /** Mean of each channel, and the standard deviation of green about its 16 x 16 block's mean (the grain). */
        var stats: (mean: [Double], grain: Double) {
            var mean = [0.0, 0, 0]
            for i in 0..<(width * height) { for c in 0..<3 { mean[c] += Double(rgb[i * 3 + c]) } }
            var sum = 0.0, count = 0.0
            for by in stride(from: 0, to: height - 15, by: 16) {
                for bx in stride(from: 0, to: width - 15, by: 16) {
                    var m = 0.0, s = 0.0
                    for y in by..<(by + 16) {
                        for x in bx..<(bx + 16) {
                            let v = Double(rgb[(y * width + x) * 3 + 1])
                            m += v
                            s += v * v
                        }
                    }
                    sum += max(0, s / 256 - (m / 256) * (m / 256))
                    count += 1
                }
            }
            return (mean.map { $0 / Double(width * height) }, (sum / max(1, count)).squareRoot())
        }

        /** The largest and the mean difference of 16 x 16 block means, levels of 255. */
        func blocks(_ other: Picture) -> (worst: Double, mean: Double) {
            var worst = 0.0, total = 0.0, count = 0.0
            for by in stride(from: 0, to: height - 15, by: 16) {
                for bx in stride(from: 0, to: width - 15, by: 16) {
                    for c in 0..<3 {
                        var d = 0.0
                        for y in by..<(by + 16) {
                            for x in bx..<(bx + 16) { d += Double(rgb[(y * width + x) * 3 + c]) - Double(other.rgb[(y * width + x) * 3 + c]) }
                        }
                        worst = max(worst, abs(d / 256))
                        total += abs(d / 256)
                        count += 1
                    }
                }
            }
            return (worst, total / max(1, count))
        }
    }

    /** As RawBoy Camera reads its own frames (CameraViewModel.renderContext). */
    private static func context(proRaw: Bool) -> RenderContext {
        var context = RenderContext()
        context.exactBlack = true
        context.blackPedestal = -1
        if !proRaw {
            context.shadowGreyLow = 0.5
            context.shadowGreyHigh = 8
        }
        return context
    }

    /** The linear means of the full decode the editor, the covers and the thumbnails show. */
    private func decodedMean(_ url: URL, proRaw: Bool) throws -> [Double] {
        let image = try Self.context(proRaw: proRaw).open(url)
        defer { image.close() }
        let preview = image.createPreview(maxDimension: 1024)
        var mean = [0.0, 0, 0]
        for i in 0..<(preview.width * preview.height) {
            for c in 0..<3 { mean[c] += Double(Float16(bitPattern: preview.pixels[i * 3 + c])) }
        }
        return mean.map { $0 / Double(preview.width * preview.height) }
    }

    private func render(_ developer: FrameDeveloper, _ url: URL, proRaw: Bool, exposure: Float) throws -> Picture {
        let context = Self.context(proRaw: proRaw)
        let frame = try developer.prepare(url, context, limit: .init(short: 1080, long: 1920)) { defaults in
            var p = defaults
            p.exposure = exposure
            return .init(params: p, lut: nil, film: nil)
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, frame.size.width, frame.size.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let made = try XCTUnwrap(buffer)
        try developer.render(frame, into: made)
        CVPixelBufferLockBaseAddress(made, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(made, .readOnly) }
        var picture = Picture(width: frame.size.width, height: frame.size.height, rgb: [])
        picture.rgb.reserveCapacity(picture.width * picture.height * 3)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(made)).assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(made)
        for y in 0..<picture.height {
            for x in 0..<picture.width { for c in 0..<3 { picture.rgb.append(base[y * row + x * 4 + 2 - c]) } }
        }
        return picture
    }

    func testCompressedFrameDevelopsAsTheOriginal() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        try XCTSkipUnless([Self.real, Self.proRaw].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "needs .raw/jxl")
        let developer = try FrameDeveloper()
        let compressedURL = FileManager.default.temporaryDirectory.appendingPathComponent("frame-\(UUID().uuidString).dng")
        let originalURL = compressedURL.deletingPathExtension().appendingPathExtension("original.dng")
        defer {
            try? FileManager.default.removeItem(at: compressedURL)
            try? FileManager.default.removeItem(at: originalURL)
        }
        for url in frames {
            let original = try Data(contentsOf: url)
            let compressed = try XCTUnwrap(DngPreview.rewrite(dng: original, compress: true), url.lastPathComponent)
            try compressed.write(to: compressedURL)
            let proRaw = DngTags.isLinearRaw(original)
            if !proRaw {
                // The same fast way as the original: it is a mosaic still, not a full decode's.
                let mosaic = MosaicFrame(compressed, exactBlack: true, blackPedestal: -1, buffers: MetalPool())
                XCTAssertNotNil(mosaic, url.lastPathComponent)
                mosaic?.image.close()
            }
            try original.write(to: originalURL)
            let (decoded, decodedSmall) = (try decodedMean(originalURL, proRaw: proRaw), try decodedMean(compressedURL, proRaw: proRaw))
            print("DECODE \(url.lastPathComponent): \(decoded) -> \(decodedSmall)")
            // The full decode reads a compressed file by another way (the DNG SDK's, with another demosaic). On the camera's own
            // frame the two agree to a thousandth; on one that is nearly all noise a channel is up to a tenth off, as its
            // shadows' noise is measured, and greyed, differently. The video doesn't go that way.
            for c in 0..<3 {
                let close = url == Self.real || url == Self.proRaw
                XCTAssertEqual(decodedSmall[c], decoded[c], accuracy: decoded[c] * (close ? 0.01 : 0.12), url.lastPathComponent)
            }
            XCTAssertTrue(try FrameCompress.samePicture(original, compressed), url.lastPathComponent)
            for exposure in [Float(0), 3] {
                let a = try render(developer, url, proRaw: proRaw, exposure: exposure)
                let b = try render(developer, compressedURL, proRaw: proRaw, exposure: exposure)
                XCTAssertEqual(a.width, b.width)
                XCTAssertEqual(a.height, b.height)
                let (from, to) = (a.stats, b.stats)
                let blocks = a.blocks(b)
                print(String(format: "PARITY %@ %+.0f EV: %d -> %d bytes, mean %.2f %.2f %.2f -> %.2f %.2f %.2f, grain %.2f -> %.2f, block diff mean %.3f worst %.2f",
                             url.lastPathComponent, exposure, original.count, compressed.count, from.mean[0], from.mean[1], from.mean[2],
                             to.mean[0], to.mean[1], to.mean[2], from.grain, to.grain, blocks.mean, blocks.worst))
                // About a level of 255 at most, on a frame that is nearly all noise pushed 3 EV; the camera's own frame moves by
                // hundredths of one. The grain stays.
                for c in 0..<3 { XCTAssertEqual(from.mean[c], to.mean[c], accuracy: 1.2, "\(url.lastPathComponent) channel \(c) at \(exposure) EV") }
                XCTAssertLessThan(blocks.mean, 1.2, url.lastPathComponent)
                XCTAssertEqual(to.grain, from.grain, accuracy: from.grain * 0.05, url.lastPathComponent)
            }
        }
    }
}
