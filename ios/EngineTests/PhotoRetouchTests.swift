#if canImport(MediaPipeTasksVision)
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RawBoyEngine

/**
 * The Retouch tab's work on real portraits: RAWBOY_FACES=<folder of raws> (skipped without it; never to git). Prints times and
 * memory; RAWBOY_FACES_OUT=<folder> gets each face before and after.
 */
final class PhotoRetouchTests: XCTestCase {
    private var files: [URL] {
        get throws {
            let env = ProcessInfo.processInfo.environment
            guard let folder = env["RAWBOY_FACES"] else { throw XCTSkip("RAWBOY_FACES not set") }
            return try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
                .filter { ["dng", "arw", "raf", "cr3", "jpg"].contains($0.pathExtension.lowercased()) }
                .filter { env["RAWBOY_FACES_ONLY"].map($0.lastPathComponent.contains) ?? true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

    func testPortraits() async throws {
        let renderer = ThumbnailRenderer(keepsPreview: true)
        for file in try files {
            let image = try RawImage.open(url: file)
            let copy = WorkingCopy(image, context: RenderContext())
            image.close()
            var p = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
            let work = PhotoRetouch(copy, roster: FaceRoster())
            let none = try await work.ready(p)
            XCTAssertTrue(none.copy === copy)
            XCTAssertNil(none.faces)
            let (faces, roster) = try await work.find()
            let before = try await copy.image(p, lut: nil, film: nil, maxDimension: 2048, renderer: renderer)
            var shown: [(String, CGImage)] = [("before", before)]
            for (name, set) in Self.looks {
                p.faces = FaceRetouch(all: set, roster: roster)
                var t = Date()
                let r = try await work.ready(p)
                let first = Self.ms(t)
                t = Date()
                p.faces.set(.redness, min(set[.redness] + 1, 100), face: nil, roster: roster)
                _ = try await work.ready(p)
                print("FACES \(file.lastPathComponent) \(name): \(faces.count) face(s), first \(first) ms, next \(Self.ms(t)) ms, \(FaceFinderTests.footprintMB()) MB, peak \(FaceFinderTests.peakMB()) MB")
                if faces.isEmpty { XCTAssertNil(r.faces) }
                p.faces = FaceRetouch(all: set, roster: roster)
                shown.append((name, try await r.copy.image(p, lut: nil, film: nil, faces: r.faces, maxDimension: 2048, renderer: renderer)))
            }
            if let out = ProcessInfo.processInfo.environment["RAWBOY_FACES_OUT"], !faces.isEmpty {
                try Self.sheet(faces, shown, copy, URL(fileURLWithPath: out).appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".jpg"))
            }
        }
        SkinSegmenter.release()
        XCTAssertLessThan(FaceFinderTests.footprintMB(), 400)
        print("FACES released: \(FaceFinderTests.footprintMB()) MB")
    }

    private static let looks: [(String, FaceValues)] = [
        ("auto", { var v = FaceValues.none; v[.amount] = 40; return v }()),
        ("full", { var v = FaceValues.none; v[.amount] = 100; v[.shine] = 100; return v }()),
    ]

    /** Every value alone at its half and its most, as PNGs of the face for a closer look: RAWBOY_FACES_OUT. Prints how soon the first shows. */
    func testEveryValue() async throws {
        guard let out = ProcessInfo.processInfo.environment["RAWBOY_FACES_OUT"] else { throw XCTSkip("RAWBOY_FACES_OUT not set") }
        let renderer = ThumbnailRenderer(keepsPreview: true)
        for file in try files {
            let image = try RawImage.open(url: file)
            let copy = WorkingCopy(image, context: RenderContext())
            image.close()
            var p = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
            p.grain = 0
            let work = PhotoRetouch(copy, roster: FaceRoster())
            var t = Date()
            let (faces, roster) = try await work.find()
            guard let f = faces.max(by: { $0.place.box.width < $1.place.box.width }) else { continue }
            let masks = try await work.masks(f.id)
            print("FACES \(file.lastPathComponent): found in \(Self.ms(t)) ms, preview \(copy.preview.width)x\(copy.preview.height), face \(f.place.box)")
            var sets: [(String, [FaceValue: Float])] = [("none", [:]), ("auto", FaceRetouch.natural(.skin).merging(FaceRetouch.natural(.eyes)) { a, _ in a })]
            for v in FaceValue.allCases { sets += [("\(v.rawValue)-50", [v: 50]), ("\(v.rawValue)-100", [v: 100])] }
            // Healed spots, in fractions of the face's cut: RAWBOY_FACES_SPOTS="0.3,0.55;0.6,0.7".
            let cut = FaceCrop.square(f.place, copy.preview.width, copy.preview.height)
            for spot in (ProcessInfo.processInfo.environment["RAWBOY_FACES_SPOTS"] ?? "").split(separator: ";").map({ $0.split(separator: ",").compactMap { Float($0) } }) where spot.count == 2 {
                p.healSpots.append(await work.sourced(HealSpot(x: (Float(cut.x) + spot[0] * Float(cut.width)) / Float(copy.preview.width),
                                                               y: (Float(cut.y) + spot[1] * Float(cut.height)) / Float(copy.preview.height), radius: 0.008), over: p.healSpots))
            }
            if let m = masks?.skin { try Self.write(m, URL(fileURLWithPath: out).appendingPathComponent("\(file.deletingPathExtension().lastPathComponent)-mask.png")) }
            sets.append(("skin-all", Dictionary(uniqueKeysWithValues: RetouchSection.skin.dials.compactMap { $0.face.map { ($0, Float(100)) } })))
            let only = ProcessInfo.processInfo.environment["RAWBOY_FACES_VALUES"]?.split(separator: ",").map(String.init)
            for (name, set) in sets where only?.contains(name) ?? true {
                var v = FaceValues.none
                for (k, to) in set { v[k] = to }
                p.faces = FaceRetouch(all: v, roster: roster)
                t = Date()
                let r = try await work.ready(p)
                let took = Self.ms(t)
                let shown = try await r.copy.image(p, lut: nil, film: nil, faces: r.faces, maxDimension: max(copy.preview.width, copy.preview.height), renderer: renderer)
                let k = CGFloat(shown.width) / CGFloat(copy.preview.width), a = FaceCrop.square(f.place, copy.preview.width, copy.preview.height)
                let part = shown.cropping(to: CGRect(x: CGFloat(a.x) * k, y: CGFloat(a.y) * k, width: CGFloat(a.width) * k, height: CGFloat(a.height) * k).integral)!
                print("FACES \(name): \(took) ms, \(part.width)x\(part.height)")
                let url = URL(fileURLWithPath: out).appendingPathComponent("\(file.deletingPathExtension().lastPathComponent)-\(name).png")
                let to = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(to, part, nil)
                XCTAssertTrue(CGImageDestinationFinalize(to))
            }
        }
        SkinSegmenter.release()
    }

    private static func write(_ m: MaskPatch, _ url: URL) throws {
        let image = try XCTUnwrap(CGImage(width: m.width, height: m.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: m.width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: XCTUnwrap(CGDataProvider(data: Data(m.data) as CFData)),
                                          decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let to = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(to, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(to))
    }

    /** Eyes and teeth: RAWBOY_FACES_OUT gets them before, with AUTO and at full strength. Only the eyes and the mouth change. */
    func testEyesAndTeeth() async throws {
        let renderer = ThumbnailRenderer(keepsPreview: true)
        for file in try files {
            let image = try RawImage.open(url: file)
            let copy = WorkingCopy(image, context: RenderContext())
            image.close()
            var p = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
            let work = PhotoRetouch(copy, roster: FaceRoster())
            let (faces, roster) = try await work.find()
            guard !faces.isEmpty else { continue }
            var shown: [(String, CGImage)] = [("before", try await copy.image(p, lut: nil, film: nil, maxDimension: 2048, renderer: renderer))]
            if let f = faces.first, let m = try await FaceFinder(preview: copy.preview, roster: roster).masks(f.id) { print("FACES skin \(m.tone / FaceParts.luminance(m.tone)), paper \(EyeRetouch.paper(m.tone))") }
            let auto = FaceRetouch.natural(.eyes)
            for (name, k) in [("auto", nil), ("full", Float(100))] as [(String, Float?)] {
                var set = FaceValues.none
                for (v, to) in auto { set[v] = k ?? to }
                p.faces = FaceRetouch(all: set, roster: roster)
                let t = Date()
                let r = try await work.ready(p)
                print("FACES eyes \(file.lastPathComponent) \(name): \(Self.ms(t)) ms, map \(r.faces == nil ? "none" : "made")")
                if let halves = r.faces?.halves {
                    let changed = stride(from: 0, to: halves.count, by: 4).filter { halves[$0 + 1] != 0 || halves[$0 + 2] != 0 || halves[$0 + 3] != 0 }.count
                    let share: Double = faces.reduce(0.0) { $0 + Double($1.place.box.width * $1.place.box.height) }
                    XCTAssertLessThan(Double(changed), share * Double(halves.count / 4) * 0.35)
                    XCTAssertTrue(halves.allSatisfy(\.isFinite))
                }
                shown.append((name, try await r.copy.image(p, lut: nil, film: nil, faces: r.faces, maxDimension: 2048, renderer: renderer)))
            }
            if let out = ProcessInfo.processInfo.environment["RAWBOY_FACES_OUT"] {
                try Self.sheet(faces, shown, copy, URL(fileURLWithPath: out).appendingPathComponent("eyes-" + file.deletingPathExtension().lastPathComponent + ".jpg"), inset: 0.27)
            }
        }
    }

    /** A tap on a face finds that face without the first look over the whole picture. */
    func testTappedFaceIsFound() throws {
        for file in try files {
            let image = try RawImage.open(url: file)
            let preview = WorkingCopy(image, context: RenderContext()).preview
            image.close()
            let faces = try FaceFinder.detect(preview)
            var hit = 0
            for f in faces.prefix(4) {
                let t = Date()
                let box = try FaceFinder.look(at: CGPoint(x: f.box.midX, y: f.box.midY + f.box.height * 0.1), preview)
                let same = box.map { FaceRoster.overlap($0, f.box) } ?? 0
                if same >= FaceRoster.sameFace { hit += 1 }
                print("FACES tap in \(file.lastPathComponent): overlap \(same), \(Self.ms(t)) ms")
            }
            XCTAssertEqual(hit, min(faces.count, 4), file.lastPathComponent)
        }
    }

    func testPatchUnderTheFinger() {
        let n = 64
        var face = [Float](repeating: 0, count: n * n)
        for y in 20..<40 { for x in 10..<30 { face[y * n + x] = 0.9 } }
        for y in 20..<40 { for x in 40..<50 { face[y * n + x] = 0.9 } }
        XCTAssertEqual(FaceFinder.blob(face, n, CGPoint(x: 15, y: 25)), CGRect(x: 10, y: 20, width: 20, height: 20))
        XCTAssertNil(FaceFinder.blob(face, n, CGPoint(x: 2, y: 2)))
        XCTAssertNil(FaceFinder.blob([Float](repeating: 1, count: n * n), n, CGPoint(x: 5, y: 5)), "skin all over is no face")
    }

    /** Values pasted on a photo whose faces nobody has looked for yet; and all of it put back is the photo itself. */
    func testPastedOnAnUnopenedPhotoAndPutBack() async throws {
        guard let file = try files.first(where: { $0.pathExtension == "dng" }) else { throw XCTSkip("no DNG") }
        let image = try RawImage.open(url: file)
        let copy = WorkingCopy(image, context: RenderContext())
        image.close()
        let plain = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
        var v = FaceValues.none
        v[.amount] = 40
        v[.whites] = 30
        var p = plain
        p.faces = FaceRetouch(all: v)
        XCTAssertTrue(p.faces.roster.faces.isEmpty)
        let map = try await PhotoRetouch.ready(copy, p).faces
        XCTAssertNotNil(map?.halves)

        let work = PhotoRetouch(copy, roster: FaceRoster())
        let (faces, roster) = try await work.find()
        let box = try XCTUnwrap(faces.first).place.box
        p.faces.set(.teeth, 50, face: faces[0].id, roster: roster)
        p.healSpots = [await work.sourced(HealSpot(x: Float(box.midX), y: Float(box.midY), radius: 0.01), over: [])]
        let with = try await work.ready(p)
        XCTAssertFalse(with.copy === copy)
        XCTAssertNotNil(with.faces)
        for k in FaceValue.allCases { p.faces.set(k, 0, face: nil, roster: roster) }
        p.healSpots = []
        XCTAssertEqual(p, plain)
        let back = try await work.ready(p)
        XCTAssertNil(back.faces)
        XCTAssertEqual(back.copy.preview.pixels, copy.preview.pixels)
        XCTAssertEqual(back.copy.snapshot.base.pixels, copy.snapshot.base.pixels)
        let again = try await PhotoRetouch.ready(copy, p)
        XCTAssertTrue(again.copy === copy)
    }

    /** The preview's picture and the saved copy at full size agree with a healed spot and a retouched face in both. */
    @MainActor func testSavedCopyMatchesTheScreen() async throws {
        guard let file = try files.first(where: { $0.pathExtension == "dng" }) else { throw XCTSkip("no DNG") }
        let image = try RawImage.open(url: file)
        let copy = WorkingCopy(image, context: RenderContext())
        image.close()
        var p = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
        p.grain = 0
        // Cut, turned and mirrored: the faces stay where they are in the photo.
        p.rotation = 1
        p.flipHorizontal = true
        (p.cropLeft, p.cropTop, p.cropRight, p.cropBottom) = (0.04, 0.03, 0.97, 0.98)
        let work = PhotoRetouch(copy, roster: FaceRoster())
        let (faces, roster) = try await work.find()
        let box = try XCTUnwrap(faces.first).place.box
        let spot = await work.sourced(HealSpot(x: Float(box.midX), y: Float(box.midY), radius: 0.012), over: [])
        XCTAssertNotNil(spot.source)
        p.healSpots = [spot]
        for v in [FaceValue.amount, .shine, .redness, .sharpness, .whites] { p.faces.set(v, 100, face: faces[0].id, roster: roster) }
        let r = try await work.ready(p)
        XCTAssertFalse(r.copy === copy)
        let screen = try await r.copy.image(p, lut: nil, film: nil, faces: r.faces, maxDimension: 1024, renderer: ThumbnailRenderer())
        let session = PhotoSession(lutLoader: { _ in throw RawImageError(message: "none") }, filmLoader: { _ in throw RawImageError(message: "none") }, onMessage: { _ in })
        _ = try await session.open(file, context: copy.context) { [p] _ in p }
        let dir = FileManager.default.temporaryDirectory
        func save(_ p: DevelopParams, _ name: String) async throws -> CGImage {
            let out = try await session.export(p, defaults: copy.defaults, sourceName: name, settings: ExportSettings(format: .tiff, maxLongSide: 1024), directory: dir) { _ in }
            defer { try? FileManager.default.removeItem(at: out) }
            return try XCTUnwrap(CGImageSourceCreateWithData(Data(contentsOf: out) as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        }
        var untouched = p
        untouched.faces = .none
        untouched.healSpots = []
        let savedPlain = try await save(untouched, "plain")
        session.faceMap = r.faces
        let saved = try await save(p, "saved")
        session.close()
        // Another process, another run: the same faces, values and picture from what is kept.
        let kept = try XCTUnwrap(Edits.decodeFull(Edits.encodeFull(p), defaults: copy.defaults))
        let again = try await PhotoRetouch.ready(copy, kept)
        XCTAssertEqual(again.faces?.halves, r.faces?.halves)
        XCTAssertEqual(again.copy.preview.pixels, r.copy.preview.pixels)
        let place = try XCTUnwrap(RetouchPlace(lens: copy.lensFor(p), view: (screen.width, screen.height), density: 1, center: nil, zoom: 1))
        let area = place.screen(box).intersection(CGRect(x: 0, y: 0, width: screen.width, height: screen.height)).integral
        let plain = try await copy.image(p, lut: nil, film: nil, maxDimension: 1024, renderer: ThumbnailRenderer())
        // The preview's downscale differs a little from the export's with no retouch at all: what counts is the change it makes.
        let onScreen = Self.change(plain, screen, area), inFile = Self.change(savedPlain, saved, area)
        let done = Self.mean(onScreen), off = Self.mean(zip(onScreen, inFile).map { $0 - $1 })
        print("FACES \(screen.width)x\(screen.height) of \(copy.preview.width)x\(copy.preview.height), face \(area); retouch changes the screen by \(done), the file by \(Self.mean(inFile)), apart by \(off)")
        XCTAssertGreaterThan(done, 0.5)
        XCTAssertLessThan(off, done * 0.35)
    }

    /** What was changed from [a] to [b] within [area], in 8-bit levels, averaged over 5 x 5 pixels: noise and sharpening aside. */
    private static func change(_ a: CGImage, _ b: CGImage, _ area: CGRect) -> [Double] {
        let w = Int(area.width), h = Int(area.height), k = 5
        func bytes(_ i: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: w * h * 4)
            let c = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.draw(i, in: CGRect(x: -area.minX, y: area.maxY - CGFloat(i.height), width: CGFloat(i.width), height: CGFloat(i.height)))
            return out
        }
        let x = bytes(a), y = bytes(b)
        var out: [Double] = []
        for v in 0..<h / k { for u in 0..<w / k { for c in 0..<3 {
            var sum = 0
            for j in 0..<k { for i in 0..<k {
                let at = ((v * k + j) * w + u * k + i) * 4 + c
                sum += Int(y[at]) - Int(x[at])
            } }
            out.append(Double(sum) / Double(k * k))
        } } }
        return out
    }

    private static func mean(_ d: [Double]) -> Double { d.reduce(0) { $0 + abs($1) } / Double(max(d.count, 1)) }

    private static func sheet(_ faces: [FaceRecord], _ shown: [(String, CGImage)], _ copy: WorkingCopy, _ url: URL, inset: CGFloat = 0.18) throws {
        let cell = 640, rows = min(faces.count, 6)
        let c = CGContext(data: nil, width: cell * shown.count, height: cell * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        for (row, f) in faces.sorted(by: { $0.place.box.width > $1.place.box.width }).prefix(rows).enumerated() {
            for (col, s) in shown.enumerated() {
                let k = CGFloat(s.1.width) / CGFloat(copy.preview.width)
                let r = FaceCrop.square(f.place, copy.preview.width, copy.preview.height)
                let inner = CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.width), height: CGFloat(r.height)).insetBy(dx: CGFloat(r.width) * inset, dy: CGFloat(r.width) * inset)
                guard let part = s.1.cropping(to: CGRect(x: inner.minX * k, y: inner.minY * k, width: inner.width * k, height: inner.height * k)) else { continue }
                c.draw(part, in: CGRect(x: col * cell, y: (rows - 1 - row) * cell, width: cell, height: cell))
            }
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, c.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
#endif
