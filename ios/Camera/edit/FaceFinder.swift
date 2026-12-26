import CoreGraphics
import CoreML
import Foundation
import os
import RawBoyEngine
import simd
import Vision

/**
 * The faces of one open photo and their masks. Nothing runs until it is asked: `find` when the face tool opens, `masks`
 * for a face whose settings are used. Both are kept until the photo is closed and this goes with it.
 *
 * Apple's Vision finds the faces (it sees the small ones, which MediaPipe misses in a whole picture); MediaPipe's models,
 * the ones the camera already uses, then look at each face by itself (SkinSegmenter), so a face in a group gets as good a
 * mask as a portrait. Works on the editor's preview, so no raw is decoded for it.
 */
actor FaceFinder {
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "RawBoyFaces")
    /** More faces than this is a crowd: the largest are kept. */
    static let maxFaces = 20
    /** Smaller boxes (preview pixels) are not worth a retouch. */
    static let smallestBox: CGFloat = 20
    /** The sides of a face's cut: its pixels, within what the model and the mask's edges need. */
    static let cutSide = 256...640

    private let preview: PreviewImage
    private(set) var roster: FaceRoster
    /** The numbers of the faces there are now; nil before the first `find`. */
    private var found: [Int]?
    private var made: [Int: FaceMasks] = [:]

    /** [roster]: the faces saved with the photo's edits. */
    init(preview: PreviewImage, roster: FaceRoster = FaceRoster()) {
        self.preview = preview
        self.roster = roster
    }

    /** The faces in the photo, from left to right, with those marked by hand. */
    func find() throws -> [FaceRecord] {
        if found == nil {
            let start = Date()
            let places = try Self.detect(preview)
            try Task.checkCancellation()
            found = roster.update(places)
            Self.log.notice("\(places.count) face(s) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }
        return shown()
    }

    /** A face the user marked at [box]. */
    func add(_ box: CGRect) -> FaceRecord? {
        let before = Set(shown().map(\.id)), id = roster.add(box)
        // The neighbours give up the skin that is this face's.
        if !before.contains(id) { made = [:] }
        return roster[id]
    }

    /** A face the user tapped at [point] (fractions of the picture); nil when nothing there looks like one. */
    func add(at point: CGPoint) throws -> FaceRecord? {
        _ = try find()
        guard let box = try Self.look(at: point, preview) else { return nil }
        return add(box)
    }

    /** The masks of face [id], made on first use; nil when that face isn't in the photo. */
    func masks(_ id: Int) throws -> FaceMasks? {
        if let known = made[id] { return known }
        // An edited photo opened again asks for its saved faces without the tool having been opened.
        let faces = try find()
        guard let face = faces.first(where: { $0.id == id }) else { return nil }
        try Task.checkCancellation()
        let start = Date()
        let m = try Self.masks(face, others: faces.filter { $0.id != id }.map(\.place), preview)
        made[id] = m
        Self.log.notice("masks of face \(id): \(Int(Date().timeIntervalSince(start) * 1000)) ms, \(m.byteCount / 1024) KB")
        return m
    }

    private func shown() -> [FaceRecord] {
        let now = Set(found ?? [])
        return roster.faces.filter { now.contains($0.id) || $0.byHand }.sorted { ($0.place.box.midX, $0.id) < ($1.place.box.midX, $1.id) }
    }

    // MARK: - Finding

    static func detect(_ image: PreviewImage) throws -> [FacePlace] {
        let picture = try displayed(image)
        let request = VNDetectFaceRectanglesRequest()
        // Fixed, so that the boxes of a photo stay where they were after a system update.
        request.revision = VNDetectFaceRectanglesRequestRevision3
        useCPUInSimulator(request)
        try VNImageRequestHandler(cgImage: picture, orientation: .up).perform([request])
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let places = (request.results ?? []).map { o -> FacePlace in
            let b = o.boundingBox  // from the bottom left
            // The roll grows counterclockwise.
            let quarters = Int((-(o.roll?.doubleValue ?? 0) / (.pi / 2)).rounded())
            return FacePlace(box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height).intersection(whole),
                             turns: ((quarters % 4) + 4) % 4)
        }
        return Array(places.filter { !$0.box.isNull && $0.box.width * CGFloat(image.width) >= smallestBox }
            .sorted { $0.box.width * $0.box.height > $1.box.width * $1.box.height }.prefix(maxFaces))
    }

    /**
     * The face around [point], looked for closer and closer: a small face fills one of the cuts, whatever its size is. First
     * whole faces, then, for one that is turned away or half covered, the patch of face skin under the finger.
     */
    static func look(at point: CGPoint, _ image: PreviewImage) throws -> CGRect? {
        let w = CGFloat(image.width), h = CGFloat(image.height), at = CGPoint(x: point.x * w, y: point.y * h)
        var patch: CGRect?
        for part in [0.7, 0.45, 0.28, 0.17, 0.1] as [CGFloat] {
            try Task.checkCancellation()
            let side = Int(min(w, h) * part)
            guard side >= Int(smallestBox) * 2 else { break }
            let area = PixelRect(x: min(max(Int(at.x) - side / 2, 0), image.width - side), y: min(max(Int(at.y) - side / 2, 0), image.height - side),
                                 width: side, height: side)
            let n = min(max(side, cutSide.lowerBound), cutSide.upperBound), k = CGFloat(side) / CGFloat(n)
            func place(_ r: CGRect) -> CGRect {
                CGRect(x: (r.minX * k + CGFloat(area.x)) / w, y: (r.minY * k + CGFloat(area.y)) / h, width: r.width * k / w, height: r.height * k / h)
            }
            let tap = CGPoint(x: (at.x - CGFloat(area.x)) / k, y: (at.y - CGFloat(area.y)) / k)
            func isTapped(_ r: CGRect) -> Bool { r.insetBy(dx: -r.width * 0.25, dy: -r.height * 0.25).contains(tap) }
            let cut = FaceCrop.cut(image, area, width: n, height: n), all = CGFloat(n)
            let boxes = try detect(cut).map { CGRect(x: $0.box.minX * all, y: $0.box.minY * all, width: $0.box.width * all, height: $0.box.height * all) }
            if let box = boxes.first(where: isTapped) { return place(box) }
            let lit = FaceParts.balanced(cut, CGRect(x: tap.x, y: tap.y, width: 0, height: 0).insetBy(dx: -all * 0.2, dy: -all * 0.2))
            let skin = try SkinSegmenter.segment(lit, fullWidth: cut.fullWidth, fullHeight: cut.fullHeight)
            for mesh in skin.meshes where mesh.count >= 6 {
                let xs = stride(from: 0, to: mesh.count, by: 2).map { CGFloat(mesh[$0]) * all }, ys = stride(from: 1, to: mesh.count, by: 2).map { CGFloat(mesh[$0]) * all }
                let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                if isTapped(box) { return place(box) }
            }
            if patch == nil, let face = skin.face, let box = blob(face, n, tap) { patch = place(box) }
        }
        return patch
    }

    /** The bounds of the face skin (confidences of an [n] x [n] cut) that hangs together around [tap]; nil when it is a speck or fills the cut. */
    static func blob(_ face: [Float], _ n: Int, _ tap: CGPoint) -> CGRect? {
        guard face.count == n * n else { return nil }
        let start = min(max(Int(tap.y), 0), n - 1) * n + min(max(Int(tap.x), 0), n - 1)
        guard face[start] > 0.5 else { return nil }
        var seen = [Bool](repeating: false, count: n * n), stack = [start], x0 = n, y0 = n, x1 = 0, y1 = 0
        seen[start] = true
        while let i = stack.popLast() {
            let x = i % n, y = i / n
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            for (j, inside) in [(i - 1, x > 0), (i + 1, x < n - 1), (i - n, y > 0), (i + n, y < n - 1)] where inside && !seen[j] && face[j] > 0.5 {
                seen[j] = true
                stack.append(j)
            }
        }
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        guard min(w, h) >= n / 8, max(w, h) < n * 9 / 10 else { return nil }
        return CGRect(x: x0, y: y0, width: w, height: h)
    }

    /** The simulator has no Neural Engine, and Vision can fail there unless it is told to use the CPU. */
    private static func useCPUInSimulator(_ request: VNRequest) {
        #if targetEnvironment(simulator)
        if let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { true } else { false } }) {
            request.setComputeDevice(cpu, for: .main)
        }
        #endif
    }

    /** The linear preview as an ordinary-looking sRGB picture: its log-average at middle grey, with a soft shoulder. */
    private static func displayed(_ image: PreviewImage) throws -> CGImage {
        let n = image.width * image.height
        var rgb = [SIMD3<Float>](repeating: .zero, count: n)
        var logs = 0.0
        image.pixels.withUnsafeBufferPointer { p in
            for i in 0..<n {
                let c = SIMD3(Float(Float16(bitPattern: p[i * 3])), Float(Float16(bitPattern: p[i * 3 + 1])),
                              Float(Float16(bitPattern: p[i * 3 + 2])))
                logs += Double(logf(max((c * SIMD3(0.2627, 0.6780, 0.0593)).sum(), 1e-5)))
                // Rec.2020 to sRGB's primaries.
                rgb[i] = SIMD3((c * SIMD3(1.6605, -0.5876, -0.0728)).sum(), (c * SIMD3(-0.1246, 1.1329, -0.0083)).sum(),
                               (c * SIMD3(-0.0182, -0.1006, 1.1187)).sum())
            }
        }
        let k = Float(0.18 / exp(logs / Double(max(n, 1))))
        // The curve from x / (1 + x), which is all the picture needs: 8 bits come out.
        let curve = (0...4096).map { i -> UInt8 in
            let t = Float(i) / 4096 * 1.6
            return UInt8(min(t <= 0.0031308 ? t * 12.92 : 1.055 * powf(t, 1 / 2.4) - 0.055, 1) * 255 + 0.5)
        }
        var bytes = Data(count: n * 4)
        bytes.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            for i in 0..<n {
                let v = simd_max(rgb[i] * k, .zero)
                let t = v / (1 + v) * 4096
                out[i * 4] = curve[Int(t.x)]
                out[i * 4 + 1] = curve[Int(t.y)]
                out[i * 4 + 2] = curve[Int(t.z)]
                out[i * 4 + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let picture = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw CocoaError(.featureUnsupported) }
        return picture
    }

    // MARK: - One face

    static func masks(_ face: FaceRecord, others: [FacePlace], _ image: PreviewImage) throws -> FaceMasks {
        let area = FaceCrop.square(face.place, image.width, image.height)
        let side = min(max(area.width, cutSide.lowerBound), cutSide.upperBound)
        let cut = FaceCrop.cut(image, area, width: side, height: side)
        // To pixels of the cut.
        func local(_ p: FacePlace) -> FacePlace {
            let b = p.box
            let s = CGFloat(side) / CGFloat(area.width)
            return FacePlace(box: CGRect(x: (b.minX * CGFloat(image.width) - CGFloat(area.x)) * s, y: (b.minY * CGFloat(image.height) - CGFloat(area.y)) * s,
                          width: b.width * CGFloat(image.width) * s, height: b.height * CGFloat(image.height) * s), turns: p.turns)
        }
        let own = local(face.place), rest = others.map(local)
        // The models know upright faces: the cut is turned for them, and what they find is turned back.
        let turns = face.place.turns, back = (4 - turns) % 4
        let lit = FaceParts.balanced(cut, own.box)
        let upright = turns == 0 ? lit : PreviewImage(width: side, height: side, pixels: FaceCrop.turned(lit.pixels, side, channels: 3, back),
                                                      fullWidth: cut.fullWidth, fullHeight: cut.fullHeight)
        let skin = try SkinSegmenter.segment(upright, fullWidth: cut.fullWidth, fullHeight: cut.fullHeight)
        try Task.checkCancellation()
        var data = [UInt8](repeating: 0, count: side * side)
        let allSkin = FaceCrop.turned(skin.data, side, turns), faceSkin = skin.face.map { FaceCrop.turned($0, side, turns) } ?? allSkin
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                // `allSkin` has the fine edges but the neck too, `face` tells the face from it.
                let v = allSkin[i] * FaceParts.smoothstep(0.15, 0.5, faceSkin[i])
                guard v > 0.002 else { continue }
                data[i] = UInt8(v * FaceParts.share(SIMD2(Float(x) + 0.5, Float(y) + 0.5), own, others: rest) * 255 + 0.5)
            }
        }

        var mesh = FaceParts.mesh(of: own.box, in: skin.meshes.map { FaceCrop.turned(points: $0, turns) }, side) ?? []
        if let beard = FaceParts.beard(data, cut, mesh: mesh) {
            for i in data.indices where beard[i] > 0 { data[i] = UInt8(Float(data[i]) * (1 - beard[i]) + 0.5) }
        }
        for i in stride(from: 0, to: mesh.count, by: 2) {
            mesh[i] = (mesh[i] * Float(area.width) + Float(area.x)) / Float(image.width)
            mesh[i + 1] = (mesh[i + 1] * Float(area.height) + Float(area.y)) / Float(image.height)
        }
        let tone = FaceParts.tone(data, cut)
        if mesh.isEmpty { data = FaceParts.careful(data, cut, tone: tone, size: Float(max(own.box.width, own.box.height))) }
        let patch = MaskPatch(rect: FaceCrop.fractions(area, image.width, image.height), width: side, height: side, data: data)
        return FaceMasks(id: face.id, skin: patch,
                         eyes: FaceParts.eyes(mesh, image, skin: patch, tone: tone), teeth: FaceParts.teeth(mesh, image, tone: tone), mesh: mesh, tone: tone,
                         sigmaPx: skin.sigmaPx, faceDiameterPx: skin.faceDiameterPx)
    }
}
