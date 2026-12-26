#if canImport(MediaPipeTasksVision)
import ImageIO
import simd
import UniformTypeIdentifiers
import XCTest
@testable import RawBoyEngine

/**
 * Faces and their masks in real portraits: RAWBOY_FACES=<folder of raws> (skipped without it; the portraits are not ours to
 * publish and never go to git). Prints counts, times and memory; RAWBOY_FACES_OUT=<folder> gets a sheet per photo to look at.
 */
final class FaceFinderTests: XCTestCase {
    func testPortraits() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["RAWBOY_FACES"] else { throw XCTSkip("RAWBOY_FACES not set") }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { ["dng", "arw", "raf", "cr3"].contains($0.pathExtension.lowercased()) }
            .filter { env["RAWBOY_FACES_ONLY"].map($0.lastPathComponent.contains) ?? true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            let image = try RawImage.open(url: file)
            var preview = image.createPreview(maxDimension: PhotoSession.previewMaxDimension)
            for _ in 0..<(env["RAWBOY_FACES_TURN"].flatMap(Int.init) ?? 0) { preview = Self.turned(preview) }
            image.close()
            let before = Self.footprintMB()
            var t = Date()
            let finder = FaceFinder(preview: preview)
            let faces = try await finder.find()
            let finding = Self.ms(t)
            var all: [FaceMasks] = [], times: [Int] = []
            for f in faces {
                t = Date()
                let m = try await finder.masks(f.id)
                all.append(try XCTUnwrap(m))
                times.append(Self.ms(t))
            }
            print("FACES \(file.lastPathComponent) \(preview.width)x\(preview.height): \(faces.count) in \(finding) ms, masks \(times) ms,",
                  "\(all.map(\.byteCount).reduce(0, +) / 1024) KB kept, memory \(before) -> \(Self.footprintMB()) MB, peak \(Self.peakMB()) MB")
            for (f, m) in zip(faces, all) {
                let on = m.skin.data.reduce(0) { $0 + Int($1) } / 255
                let r = m.skin.rect, w = CGFloat(preview.width), h = CGFloat(preview.height)
                let cut = FaceCrop.cut(preview, PixelRect(x: Int((r.minX * w).rounded()), y: Int((r.minY * h).rounded()),
                                                          width: Int((r.width * w).rounded()), height: Int((r.height * h).rounded())),
                                       width: m.skin.width, height: m.skin.height)
                XCTAssertNotNil(PortraitRetouch.analyze(cut, m.engineMask()), "the engine's retouch takes face \(f.id)")
                print("  #\(f.id) box \(Int(f.place.box.width * CGFloat(preview.width))) px, skin \(on) of \(m.skin.data.count), turns \(f.place.turns), mesh \(!m.mesh.isEmpty), eyes \(m.eyes.count), teeth \(m.teeth != nil)")
            }
            // The same photo again, with the saved faces: the same numbers, and masks without a `find` of one's own.
            let again = FaceFinder(preview: preview, roster: await finder.roster)
            if let last = faces.last {
                let m = try await again.masks(last.id)
                XCTAssertEqual(m?.skin, all.last?.skin)
            }
            let second = try await again.find()
            XCTAssertEqual(second.map(\.id), faces.map(\.id))
            if let out = env["RAWBOY_FACES_OUT"] {
                try Self.sheet(preview, all, URL(fileURLWithPath: out).appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".jpg"))
            }
        }
    }

    /** A quarter turn, for people lying down and phones held the wrong way. */
    private static func turned(_ p: PreviewImage) -> PreviewImage {
        var px = [UInt16](repeating: 0, count: p.pixels.count)
        for y in 0..<p.height { for x in 0..<p.width { for c in 0..<3 {
            px[(x * p.height + p.height - 1 - y) * 3 + c] = p.pixels[(y * p.width + x) * 3 + c]
        } } }
        return PreviewImage(width: p.height, height: p.width, pixels: px, fullWidth: p.fullHeight, fullHeight: p.fullWidth)
    }

    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

    private static func vmInfo() -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return info
    }

    static func footprintMB() -> Int { Int(vmInfo().phys_footprint / 1_048_576) }
    static func peakMB() -> Int { Int(vmInfo().ledger_phys_footprint_peak / 1_048_576) }

    /** Per face: the cut, the skin in red, then eyes (whites green, iris blue) and teeth (yellow) enlarged, without and with the mask. */
    private static func sheet(_ preview: PreviewImage, _ all: [FaceMasks], _ url: URL) throws {
        let cell = 400
        let sheetW = cell * 5, sheetH = max(all.count, 1) * cell
        let c = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (row, m) in all.enumerated() {
            func put(_ col: Int, _ rect: CGRect, _ marks: [(MaskPatch, SIMD3<Float>)]) throws {
                let r = PixelRect(x: max(Int(rect.minX * CGFloat(preview.width)), 0), y: max(Int(rect.minY * CGFloat(preview.height)), 0),
                                  width: max(Int(rect.width * CGFloat(preview.width)), 2), height: max(Int(rect.height * CGFloat(preview.height)), 2))
                let k = Double(cell) / Double(max(r.width, r.height))
                let w = Int(Double(r.width) * k), h = Int(Double(r.height) * k)
                let px = FaceParts.colours(FaceCrop.cut(preview, r, width: w, height: h))
                let y = px.map { ($0 * SIMD3(0.2627, 0.678, 0.0593)).sum() }.sorted()
                let gain = 0.25 / max(y[y.count / 2], 1e-4)
                var bytes = [UInt8](repeating: 255, count: w * h * 4)
                for j in 0..<h { for i in 0..<w {
                    var v = px[j * w + i] * gain
                    v = simd_max(v, .zero) / (1 + simd_max(v, .zero)) * 1.5
                    v = SIMD3(powf(v.x, 0.45), powf(v.y, 0.45), powf(v.z, 0.45))
                    let px0: CGFloat = CGFloat(r.x) + (CGFloat(i) + 0.5) / CGFloat(k), py0: CGFloat = CGFloat(r.y) + (CGFloat(j) + 0.5) / CGFloat(k)
                    let p = CGPoint(x: px0 / CGFloat(preview.width), y: py0 / CGFloat(preview.height))
                    for (patch, colour) in marks where patch.rect.contains(p) {
                        let mx = min(Int((p.x - patch.rect.minX) / patch.rect.width * CGFloat(patch.width)), patch.width - 1)
                        let my = min(Int((p.y - patch.rect.minY) / patch.rect.height * CGFloat(patch.height)), patch.height - 1)
                        let a = Float(patch.data[my * patch.width + mx]) / 255 * 0.55
                        v = v * (1 - a) + colour * a
                    }
                    for ch in 0..<3 { bytes[(j * w + i) * 4 + ch] = UInt8(min(max(v[ch], 0), 1) * 255) }
                } }
                let cg = try ThumbnailRenderer.cgImage(bytes, w, h)
                c.draw(cg, in: CGRect(x: col * cell, y: sheetH - row * cell - h, width: w, height: h))
            }
            try put(0, m.skin.rect, [])
            try put(1, m.skin.rect, [(m.skin, SIMD3(1, 0, 0))])
            var marks: [(MaskPatch, SIMD3<Float>)] = m.eyes.flatMap { [($0.whites, SIMD3(0, 1, 0)), ($0.iris, SIMD3(0, 0.3, 1))] }
            for (i, e) in m.eyes.prefix(1).enumerated() {
                let both = m.eyes.reduce(e.whites.rect) { $0.union($1.whites.rect) }
                try put(2 + i, both, [])
                try put(3 + i, both, marks)
            }
            if let t = m.teeth {
                marks = [(t, SIMD3(1, 1, 0))]
                try put(4, t.rect, marks)
            }
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, c.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
#endif
