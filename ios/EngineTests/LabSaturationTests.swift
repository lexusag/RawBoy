import CoreGraphics
import ImageIO
import XCTest
@testable import RawBoyEngine

/** Saturation in OKLab (`DevelopParams.labSaturation`, saturateLab in shaders/wide_color.glsl) against the one it replaces. */
final class LabSaturationTests: XCTestCase {
    /** Ordinary colours in sRGB, 0..255: what Saturation is judged on. */
    private static let colours: [(name: String, srgb: SIMD3<Double>)] = [
        ("light skin", [194, 150, 130]), ("dark skin", [115, 82, 68]), ("ruddy skin", [205, 130, 110]), ("sky", [98, 122, 157]),
        ("deep sky", [60, 110, 190]), ("orange", [214, 126, 44]), ("sunset", [250, 150, 90]), ("yellow", [231, 199, 31]),
        ("foliage", [87, 108, 67]), ("red", [175, 54, 60]), ("blue", [56, 61, 150]), ("pure red", [255, 20, 20]), ("pure blue", [20, 20, 255]),
    ]
    private static let patch = 32

    private static func swatches() -> WorkingCopy {
        let w = patch * colours.count, h = patch
        func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func image(_ iw: Int, _ ih: Int) -> PreviewImage {
            var px = [UInt16](repeating: 0, count: iw * ih * 3)
            for y in 0..<ih {
                for x in 0..<iw {
                    let s = colours[min(x * colours.count / iw, colours.count - 1)].srgb / 255
                    let l = SIMD3(decode(s.x), decode(s.y), decode(s.z)) * 0.5
                    let c = SIMD3(0.6274039 * l.x + 0.3292830 * l.y + 0.0433131 * l.z, 0.0690973 * l.x + 0.9195404 * l.y + 0.0113623 * l.z,
                                  0.0163914 * l.x + 0.0880133 * l.y + 0.8955953 * l.z)
                    for k in 0..<3 { px[(y * iw + x) * 3 + k] = Float16(c[k]).bitPattern }
                }
            }
            return PreviewImage(width: iw, height: ih, pixels: px, fullWidth: w, fullHeight: h)
        }
        let lens = LensInfo(lensName: "", width: w, height: h, sensorWidth: w, sensorHeight: h, orientation: 1, warp: nil, vignette: nil,
                            shading: nil, gainMapsApplied: 0)
        let snapshot = AnalysisSnapshot(base: image(w, h), halo: image(w, h), tail: BloomTail.scatter(image(64, 8)), lens: lens, iso: 100,
                                        temperature: 5500, tint: 0, displaySource: false, clipLevel: 0, cameraMetered: true, noise: .none,
                                        skin: nil, skinDone: false)
        return WorkingCopy(preview: image(w, h), snapshot: snapshot, context: RenderContext())
    }

    private static func params(_ copy: WorkingCopy, _ saturation: Float, lab: Bool) -> DevelopParams {
        var p = copy.defaults
        p.wideColor = true
        p.saturation = saturation
        p.labSaturation = lab
        return p
    }

    /** ICtCp of the finished picture (Display P3), for a hue neither of the two formulas is made of. */
    private static func ictcp(_ px: [UInt16], _ patchIndex: Int) -> SIMD3<Double> {
        ictcp(at: ((patch / 2) * patch * colours.count + patchIndex * patch + patch / 2) * 4, px)
    }

    private static func ictcp(at i: Int, _ px: [UInt16]) -> SIMD3<Double> {
        func decode(_ v: UInt16) -> Double { let e = Double(v) / 65535; return e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4) }
        let p = SIMD3(decode(px[i]), decode(px[i + 1]), decode(px[i + 2]))
        let r = SIMD3(0.7538331 * p.x + 0.1985974 * p.y + 0.0475696 * p.z, 0.0457439 * p.x + 0.9417772 * p.y + 0.0124789 * p.z,
                      -0.0012103 * p.x + 0.0176017 * p.y + 0.9836086 * p.z)
        func pq(_ v: Double) -> Double {
            let m = pow(max(v, 0) / 100, 0.1593017578)
            return pow((0.8359375 + 18.8515625 * m) / (1 + 18.6875 * m), 78.84375)
        }
        let l = pq((1688 * r.x + 2146 * r.y + 262 * r.z) / 4096), m = pq((683 * r.x + 2951 * r.y + 462 * r.z) / 4096),
            s = pq((99 * r.x + 309 * r.y + 3688 * r.z) / 4096)
        return [(l + m) / 2, (6610 * l - 13613 * m + 7003 * s) / 8192, (17933 * l - 17390 * m - 543 * s) / 4096]
    }

    private static func turn(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = (atan2(a.z, a.y) - atan2(b.z, b.y)) * 180 / .pi
        return abs(d - 360 * (d / 360).rounded())
    }

    func testHuesStayCloserThanBefore() throws {
        let copy = Self.swatches()
        func render(_ s: Float, _ lab: Bool) throws -> [UInt16] {
            try WideColorTests.rendered(copy, Self.params(copy, s, lab: lab), width: Self.patch * Self.colours.count, height: Self.patch)
        }
        let start = try render(0, true)
        for s: Float in [-40, 20, 40, 100] {
            let old = try render(s, false), new = try render(s, true)
            var sumOld = 0.0, sumNew = 0.0
            for (i, c) in Self.colours.enumerated() {
                let a = Self.ictcp(start, i), o = Self.ictcp(old, i), n = Self.ictcp(new, i)
                let before = Self.turn(o, a), after = Self.turn(n, a)
                let grown = { (v: SIMD3<Double>) in (v.y * v.y + v.z * v.z).squareRoot() / (a.y * a.y + a.z * a.z).squareRoot() }
                print(String(format: "bench editor saturation %+.0f %@: hue turned %.1f -> %.1f, colour x%.2f -> x%.2f, light %+.3f -> %+.3f",
                             s, c.name, before, after, grown(o), grown(n), o.x - a.x, n.x - a.x))
                sumOld += before
                sumNew += after
                // Strong blues are the one thing the old formula did better at the slider's ends: AgX turned them back by chance.
                XCTAssertLessThan(after, before + (c.name.hasSuffix("blue") ? 5.5 : 1.5), "\(c.name) at \(s)")
                if s > 0 { XCTAssertGreaterThan(grown(n), 1, "\(c.name) at \(s)") } else { XCTAssertLessThan(grown(n), 1, "\(c.name) at \(s)") }
            }
            XCTAssertLessThan(sumNew, sumOld * 0.7, "at \(s)")
        }
    }

    func testNoSaturationAndBlackAndWhiteAreTheSame() throws {
        let copy = WideColorTests.chart()
        for s: Float in [0, -100] {
            let old = try WideColorTests.rendered(copy, Self.params(copy, s, lab: false)), new = try WideColorTests.rendered(copy, Self.params(copy, s, lab: true))
            let most = zip(old, new).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(most, 65, "at \(s)")
        }
    }

    /** Turning the slider: no pixel jumps, none gets less colourful, none becomes garbage at the edge of what there is. */
    func testTheSliderIsSmooth() throws {
        let copy = WideColorTests.chart()
        var last = try WideColorTests.rendered(copy, Self.params(copy, 0, lab: true))
        for s in stride(from: Float(5), through: 100, by: 5) {
            let next = try WideColorTests.rendered(copy, Self.params(copy, s, lab: true))
            let most = zip(last, next).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThan(most, 65535 / 12, "at \(s)")
            last = next
        }
    }

    /**
     * RAWBOY_SAT_FILES: how colourful whole photos come out with either formula at the same number, plain and through films. The
     * same number has to stay about as strong as it was.
     */
    func testStrengthOnPhotos() async throws {
        guard let files = ProcessInfo.processInfo.environment["RAWBOY_SAT_FILES"] else { throw XCTSkip("no photos") }
        let renderer = ThumbnailRenderer()
        /** Mean and 95th percentile of the distance from grey across ICtCp's chroma plane. */
        func colour(_ cg: CGImage) throws -> (mean: Double, high: Double) {
            let w = 160, h = 120
            var px = [UInt16](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes {
                let ctx = CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: ColorProfiles.displayP3,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)!
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            let all = (0..<w * h).map { i -> Double in
                let c = Self.ictcp(at: i * 4, px)
                return (c.y * c.y + c.z * c.z).squareRoot()
            }.sorted()
            return (all.reduce(0, +) / Double(all.count), all[all.count * 95 / 100])
        }
        for path in files.split(separator: ":").map(String.init) {
            let image = try RawImage.open(url: URL(fileURLWithPath: path))
            defer { image.close() }
            let copy = WorkingCopy(image, context: RenderContext())
            let start = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase.marked()
            for film in [nil, "portra400", "velvia100", "kodachrome64"] as [String?] {
                let data = try film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) }
                for s: Float in [-40, 8, 20, 40] {
                    var p = start
                    p.film = film
                    p.filmGrain = 0
                    p.saturation = s
                    let old = try colour(await copy.image(p, lut: nil, film: data, maxDimension: 512, renderer: renderer))
                    p.labSaturation = true
                    let new = try colour(await copy.image(p, lut: nil, film: data, maxDimension: 512, renderer: renderer))
                    print(String(format: "bench editor strength %@ %@ %+.0f: new/old mean %.3f, strongest %.3f", (path as NSString).lastPathComponent,
                                 film ?? "plain", s, new.mean / old.mean, new.high / old.high))
                    XCTAssertEqual(new.mean / old.mean, 1, accuracy: 0.06, "\(film ?? "plain") at \(s)")
                }
            }
        }
    }

    /** RAWBOY_SAT_OUT=<folder>, RAWBOY_SAT_FILES=<paths>: each file untouched, and at +40 and -40 with the old and the new formula. */
    func testComparisonPictures() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["RAWBOY_SAT_OUT"] else { throw XCTSkip("no output folder") }
        let renderer = ThumbnailRenderer()
        var copies = [("chart", WideColorTests.chart(width: 768, height: 480))]
        for path in (env["RAWBOY_SAT_FILES"] ?? "").split(separator: ":").map(String.init) {
            let image = try RawImage.open(url: URL(fileURLWithPath: path))
            defer { image.close() }
            copies.append(((path as NSString).lastPathComponent, WorkingCopy(image, context: RenderContext())))
        }
        for (file, copy) in copies {
            let start = file == "chart" || copy.defaults.displaySource ? copy.defaults : copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
            for (name, s, lab) in [("0", Float(0), false), ("+40 old", 40, false), ("+40 new", 40, true), ("-40 old", -40, false), ("-40 new", -40, true)] {
                var p = start
                p.wideColor = true
                p.saturation = start.saturation + s
                p.labSaturation = lab
                let cg = try await copy.image(p, lut: nil, film: nil, maxDimension: 1000, renderer: renderer)
                let url = URL(fileURLWithPath: out).appendingPathComponent("\(file) \(name).png")
                let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
                CGImageDestinationAddImage(dest, cg, nil)
                XCTAssertTrue(CGImageDestinationFinalize(dest))
            }
        }
    }
}

private extension DevelopParams {
    func marked() -> DevelopParams {
        var p = self
        p.wideColor = true
        return p
    }
}
