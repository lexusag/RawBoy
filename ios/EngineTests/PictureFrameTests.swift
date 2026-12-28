import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RawBoyEngine

/** A HEIC or JPEG frame of a timelapse on the GPU is the picture the full decode gives. */
final class PictureFrameTests: XCTestCase {
    private let w = 256, h = 192

    /** Greys and colours in blocks of 32, so that a compressor and half a pixel don't matter in their middles. */
    private func file(_ type: UTType, orientation: Int) throws -> URL {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = x / 32, j = y / 32, o = (y * w + x) * 4
                let g = UInt8(i * 36)
                let c: (UInt8, UInt8, UInt8) = switch j {
                case 0, 1: (g, g, g)
                case 2: (g, 40, 60)
                case 3: (200, g, 50)
                case 4: (30, 90, g)
                default: (255 - g, g, 128)
                }
                (px[o], px[o + 1], px[o + 2]) = c
            }
        }
        let image = try XCTUnwrap(px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() })
        let url = ProcessScratch.temporary.appendingPathComponent("frame-\(UUID().uuidString).\(type.preferredFilenameExtension ?? "x")")
        let to = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(to, image, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        guard CGImageDestinationFinalize(to) else { throw XCTSkip("no \(type) encoder here") }
        return url
    }

    func testMatchesTheFullDecode() throws {
        let mosaic = try MosaicDevelop()
        for type in [UTType.jpeg, .heic] {
            for orientation in [1, 6, 8, 3] {
                let url = try file(type, orientation: orientation)
                defer { try? FileManager.default.removeItem(at: url) }
                let image = try RawImage.open(url: url)
                defer { image.close() }
                let photo = try XCTUnwrap(PictureFrame(Data(contentsOf: url)))
                XCTAssertEqual([photo.width, photo.height, photo.lens.orientation], [image.width, image.height, image.lens.orientation])
                XCTAssertTrue(photo.defaults.displaySource)
                XCTAssertEqual(photo.defaults.temperature, PhotoSession.asShotDefaults(image).temperature)
                XCTAssertEqual(photo.defaults.clipLevel, PhotoSession.asShotDefaults(image).clipLevel)
                let gpu = try mosaic.picture(photo, width: photo.width, height: photo.height).base
                let cpu = try mosaic.picture(image, width: image.width, height: image.height).base
                XCTAssertEqual([gpu.width, gpu.height], [cpu.width, cpu.height])
                for y in stride(from: 16, to: cpu.height, by: 32) {
                    for x in stride(from: 16, to: cpu.width, by: 32) {
                        for c in 0..<3 {
                            let i = (y * cpu.width + x) * 3 + c
                            let a = Float(Float16(bitPattern: gpu.pixels[i])), b = Float(Float16(bitPattern: cpu.pixels[i]))
                            // Two decoders: a level or two of 255, which is a lot of light near black and at white.
                            XCTAssertEqual(a, b, accuracy: 0.06 * b + 0.002, "\(type) \(orientation) \(x),\(y) \(c)")
                        }
                    }
                }
            }
        }
    }

    /** As light as the exposure that made it so: a stop is a stop, in either format. */
    func testLight() throws {
        for type in [UTType.jpeg, .heic] {
            let a = try XCTUnwrap(PictureFrame.light(Data(contentsOf: grey(type, 60)))), b = try XCTUnwrap(PictureFrame.light(Data(contentsOf: grey(type, 120))))
            let table = try XCTUnwrap(PictureFrame.toScene)
            func at(_ v: Double) -> Double { Double(table[Int((pow(pow((v / 255 + 0.055) / 1.055, 2.4), 1 / 2.2) * Double(table.count - 1)).rounded())]) }
            XCTAssertEqual(b - a, at(120) - at(60), accuracy: 0.03)
        }
        XCTAssertNil(PictureFrame.light(Data([1, 2, 3])))
    }

    private func grey(_ type: UTType, _ v: UInt8) throws -> URL {
        var px = [UInt8](repeating: v, count: 1024 * 768 * 4)
        let image = try XCTUnwrap(px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: 1024, height: 768, bitsPerComponent: 8, bytesPerRow: 4096,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() })
        let url = ProcessScratch.temporary.appendingPathComponent("grey-\(UUID().uuidString).\(type.preferredFilenameExtension ?? "x")")
        let to = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        guard CGImageDestinationFinalize(to) else { throw XCTSkip("no \(type) encoder here") }
        return url
    }


    /** Bloom and halation of a series from finished photos: its white scatters as in the photo, not as a light six stops over grey. */
    func testLightToScatterIsTheFullDecodes() throws {
        let url = try file(.jpeg, orientation: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let mosaic = try MosaicDevelop(), photo = try XCTUnwrap(PictureFrame(Data(contentsOf: url)))
        let cpu = PhotoSession.bloomSourcesOf(image).halo
        for gpu in [try mosaic.picture(photo, width: w, height: h).bloom.halo, try mosaic.picture(image, width: w, height: h).bloom.halo] {
            var most: Float = 0
            for y in stride(from: 16, to: h, by: 32) {
                for x in stride(from: 16, to: w, by: 32) {
                    for c in 0..<3 {
                        let a = Float(Float16(bitPattern: gpu.pixels[(y * gpu.height / h * gpu.width + x * gpu.width / w) * 3 + c]))
                        let b = Float(Float16(bitPattern: cpu.pixels[(y * cpu.height / h * cpu.width + x * cpu.width / w) * 3 + c]))
                        XCTAssertEqual(a, b, accuracy: 0.12 * b + 0.002, "\(x),\(y) \(c)")
                        most = max(most, a)
                    }
                }
            }
            XCTAssertLessThanOrEqual(most, 17.6)
            XCTAssertGreaterThan(most, 5)
        }
    }
}
