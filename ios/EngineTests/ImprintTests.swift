import XCTest
@testable import RawBoyEngine

/** The film frame and date stamp of a photo: the same in the file, in the gallery's picture and on the screen. */
final class ImprintTests: XCTestCase {
    static let info = Pentax645Info(frameNumber: 12, mode: "FILM", exposureTime: 0.008, fNumber: 1.78, compensationEv: 0.3, spotMetered: false,
                                    focalLengthMm: 24, iso: 125, date: "25.12.26", time: "14:05")

    private static var all: [(String, Imprint, Bool)] {
        let contax = Pentax645Info(frameNumber: 7, exposureTime: 0.5, fNumber: 2, iso: 800, date: "25.12.26", ledOverride: [0.3, 1, 0.6], style: .contax645)
        return [("date", Imprint(.date(text: "25 12 '26", style: .classic)), false), ("red date", Imprint(.date(text: "25 12 '26", style: .redLed)), false),
                ("mono date", Imprint(.date(text: "'26 12 25", style: .classic)), true), ("pentax", Imprint(.frame(info)), false),
                ("mono pentax", Imprint(.frame(info)), true), ("contax", Imprint(.frame(contax)), false)]
    }

    /** What the layer makes of a picture is what the imprint itself makes of it. */
    func testLayerIsTheImprint() {
        for (w, h) in [(1200, 900), (900, 1200)] {
            var seed: UInt32 = 7
            let picture = (0..<(w * h * 3)).map { _ -> UInt16 in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return UInt16(seed >> 16)
            }
            for (name, imprint, mono) in Self.all {
                var direct = picture, scratch: [UInt16] = []
                direct.withUnsafeMutableBufferPointer { b in
                    for y in stride(from: 0, to: h, by: 100) {
                        imprint.draw(b.baseAddress! + y * w * 3, width: w, height: h, y: y, rows: 100, monochrome: mono, scratch: &scratch)
                    }
                }
                var laid = [UInt16](repeating: 65535, count: w * h * 4)
                for i in 0..<(w * h) { for c in 0..<3 { laid[i * 4 + c] = picture[i * 3 + c] } }
                laid.withUnsafeMutableBufferPointer {
                    ImprintOverlay(.init(imprint: imprint, monochrome: mono, width: w, height: h)).lay(over: $0.baseAddress!, w, h)
                }
                var worst = 0, changed = 0
                for i in 0..<(w * h) {
                    for c in 0..<3 {
                        worst = max(worst, abs(Int(direct[i * 3 + c]) - Int(laid[i * 4 + c])))
                        if direct[i * 3 + c] != picture[i * 3 + c] { changed += 1 }
                    }
                }
                XCTAssertLessThanOrEqual(worst, 2 * 257, "\(name) \(w)x\(h)")
                XCTAssertGreaterThan(changed, 500, name)
            }
        }
    }

    /** On screen, fitted and zoomed in, it is where the gallery's picture has it. */
    func testScreenIsThePicture() async throws {
        let copy = FilmHaloTests.scene()
        for (name, imprint, mono) in Self.all {
            var p = copy.defaults
            p.saturation = mono ? -100 : 0
            p.imprint = imprint
            let shader = copy.shaderParams(p, lut: nil, film: nil)
            let picture = try await copy.image(p, lut: nil, film: nil, maxDimension: 1200, renderer: ThumbnailRenderer())
            let bare = try await copy.image(p, lut: nil, film: nil, maxDimension: 1200, imprint: false, renderer: ThumbnailRenderer())
            let data = try XCTUnwrap(picture.dataProvider?.data as Data?), plain = try XCTUnwrap(bare.dataProvider?.data as Data?)
            XCTAssertNotEqual(data, plain, name)
            p.imprint = nil
            let without = copy.shaderParams(p, lut: nil, film: nil)
            for zoom in [Float?.none, 2] {
                let canvas = StagedDevelopTests.Canvas(copy, staged: true, width: 1200, height: 800)
                canvas.renderer.frameWidth = 0
                if let zoom {
                    canvas.renderer.zoomCenter = (900, 600)
                    canvas.renderer.zoomScale = zoom
                }
                let screen = canvas.draw(shader), clean = canvas.draw(without)
                // What the imprint changed, in the bottom right quarter, over blocks of 8 px: how each scales the photo itself doesn't count.
                var worst: Float = 0, most: Float = 0
                for by in stride(from: 400, to: 800, by: 8) {
                    // Not over the hard edge of the scene's sky (x 800), which the two scale differently.
                    for bx in stride(from: 600, to: 1200, by: 8) where bx != 792 && bx != 800 {
                        var a: Float = 0, b: Float = 0
                        for y in by..<(by + 8) {
                            for x in bx..<(bx + 8) {
                                let at = (y * 1200 + x) * 4
                                a += Float(data[at]) - Float(plain[at])
                            }
                        }
                        let k = zoom == nil ? 1 : 2, x0 = zoom == nil ? bx : (bx - 600) * 2, y0 = zoom == nil ? by : (by - 400) * 2
                        for y in y0..<(y0 + 8 * k) {
                            for x in x0..<(x0 + 8 * k) {
                                let at = (y * 1200 + x) * 4 + 2
                                b += Float(screen[at]) - Float(clean[at])
                            }
                        }
                        worst = max(worst, abs(a / 64 - b / Float(64 * k * k)))
                        most = max(most, abs(a / 64))
                    }
                }
                print("\(name), zoom \(zoom ?? 0): \(worst) of \(most)")
                XCTAssertGreaterThan(most, 20, name)
                XCTAssertLessThan(worst, 4, "\(name), zoom \(zoom ?? 0)")
            }
        }
    }

    /** A colour photo with its saturation turned all the way down is black and white, and so is what is printed on it. */
    func testNoColourOnAGreyPhoto() async throws {
        let copy = FilmHaloTests.scene()
        var p = copy.defaults
        p.imprint = Imprint(.date(text: "25 12 '26", style: .redLed))
        func colour() async throws -> Int {
            let i = try await copy.image(p, lut: nil, film: nil, maxDimension: 1200, renderer: ThumbnailRenderer())
            let d = try XCTUnwrap(i.dataProvider?.data as Data?)
            // The stamp's corner.
            var most = 0
            for y in i.height * 3 / 4..<i.height {
                for x in i.width / 2..<i.width {
                    let at = (y * i.width + x) * 4
                    most = max(most, abs(Int(d[at]) - Int(d[at + 2])))
                }
            }
            return most
        }
        let red = try await colour()
        XCTAssertGreaterThan(red, 40)
        p.saturation = -100
        XCTAssertFalse(p.monoFx)
        let grey = try await colour()
        XCTAssertLessThanOrEqual(grey, 2)
    }

    /** A small picture has the frame of the full one, not a thicker one of its own. */
    func testSmallPictureHasTheSameFrame() async throws {
        let copy = FilmHaloTests.scene()
        var p = copy.defaults
        p.imprint = Imprint(.frame(Self.info))
        func left(_ side: Int) async throws -> Float {
            let i = try await copy.image(p, lut: nil, film: nil, maxDimension: side, renderer: ThumbnailRenderer())
            let d = try XCTUnwrap(i.dataProvider?.data as Data?)
            // Columns of the white sky at the right that the frame has darkened.
            let end = i.height / 2 * i.width + i.width - 1
            var dark: Float = 0
            for x in 0..<i.width / 4 { dark += 255 - Float(d[(end - x) * 4]) }
            return dark / Float(i.width)
        }
        let big = try await left(1200), small = try await left(200)
        XCTAssertEqual(big, small, accuracy: big * 0.25 + 0.1)
    }

    func testExportHasIt() throws {
        let w = 1280, h = 960
        let url = ProcessScratch.temporary.appendingPathComponent("imprint-\(UUID().uuidString).dng")
        try SyntheticBayerDng.build(width: w, height: h, pixels: [UInt16](repeating: 1800, count: w * h), white: 4095).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext())
        func file(_ p: DevelopParams, _ s: ExportSettings) throws -> Data {
            let out = try Exporter().export(image, sourceName: "imprint", params: copy.shaderParams(p, lut: nil, film: nil), settings: s)
            defer { try? FileManager.default.removeItem(at: out) }
            return try Data(contentsOf: out)
        }
        var p = copy.defaults
        let none = try file(p, ExportSettings(format: .png))
        p.imprint = Imprint(.frame(Self.info))
        // The camera used to pass it in the export's settings: the picture is the same to the last bit.
        XCTAssertEqual(try file(p, ExportSettings(format: .png)), try file(copy.defaults, ExportSettings(format: .png, pentax645: Self.info)))
        p.imprint = Imprint(.date(text: "25 12 '26", style: .redLed))
        XCTAssertEqual(try file(p, ExportSettings(format: .png)),
                       try file(copy.defaults, ExportSettings(format: .png, dateStamp: "25 12 '26", dateStampStyle: .redLed)))
        p.setImprint(on: false)
        XCTAssertEqual(try file(p, ExportSettings(format: .png)), none)
    }
}
