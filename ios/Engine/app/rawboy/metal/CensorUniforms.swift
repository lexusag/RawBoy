import Foundation

/** The censor layers packed for censor.frag, with what the pass reads (nil in ShaderParams = nothing to censor). Port of web's CensorPass.ts `packCensor`. */
public struct CensorUniforms: @unchecked Sendable {
    /** Everything the picture depends on besides the source copy and the painted coverage (which has versions of its own). */
    struct Values: Equatable {
        var count = 0
        /** maxLayers x vec4: effect, the cover's radius px, mosaic shape, seed. */
        var kind = [Float](repeating: 0, count: Censor.maxLayers * 4)
        /** maxLayers x vec4: size px, strength, first shape, shapes. */
        var param = [Float](repeating: 0, count: Censor.maxLayers * 4)
        /** maxLayers x maxShapes x vec4: centre px, half sizes px. */
        var shape = [Float](repeating: 0, count: Censor.maxLayers * Censor.maxShapes * 4)
        /** As shape: cos, sin, soft edge, 0 ellipse / 1 rounded rectangle. */
        var turn = [Float](repeating: 0, count: Censor.maxLayers * Censor.maxShapes * 4)
        /** maxLayers x vec4: glass colour, contrast, keep colour (0..1), lens blur's blades. */
        var extra = [Float](repeating: 0, count: Censor.maxLayers * 4)
        /** Per layer: how far its shapes fade out past their outline (fraction of their radius). */
        var edge = [Float](repeating: 0, count: Censor.maxLayers)
        /** Column-major 3x3, and the develop's exposure and contrast: they turn picked colours into scene light. */
        var invWhiteBalance: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        var exposure: Float = 1
        var contrast: Float = 1
        /** The leaks and flares that hide what is under them, and how far the photo is averaged there (full-res px). */
        var hideLeaks = FilmLeakUniforms.none
        var hideFlares = FlareUniforms.none
        var hidePx: Float = 0
    }

    let values: Values
    /** Painted coverage of each packed layer (nil = no strokes); slot i of the atlases. */
    let rasters: [CensorRaster?]
    /** Whole-image copy the effects average (the session preview). */
    let source: PreviewImage
    /** The cover is shown in red (its soft edge yellow) in the preview: the Censor panel's Show cover. */
    let view: Bool

    /** How far the photo is averaged under light that hides it (fraction of the long side). */
    private static let hideSize: Float = 0.05

    /**
     * The active ones of `layers` for an image `imageWidth` x `imageHeight` (full resolution), with the `leaks` and `flares`
     * of the Light tool that hide what is under them, or nil when nothing hides anything or there is no `source` copy yet.
     * `whiteBalance` (column-major), `exposure`, `contrast`: the develop's.
     */
    static func pack(_ layers: [CensorLayer], imageWidth: Int, imageHeight: Int, rasterFor: (CensorLayer) -> CensorRaster?,
                     source: PreviewImage?, whiteBalance: [Float], exposure: Float, contrast: Float, leaks: [FilmLeak] = [],
                     flares: [LensFlare] = [], view: Bool = false) -> CensorUniforms? {
        let used = Censor.active(layers)
        let hiding = leaks.filter(\.hide)
        let hidingFlares = flares.filter(\.hide)
        guard let source, !used.isEmpty || !hiding.isEmpty || !hidingFlares.isEmpty else { return nil }
        let (w, h) = (Float(imageWidth), Float(imageHeight))
        let long = max(w, h)
        var v = Values()
        v.count = used.count
        v.invWhiteBalance = inverted(whiteBalance)
        v.exposure = exposure
        v.contrast = contrast
        v.hideLeaks = FilmLeaks.pack(hiding, imageWidth: imageWidth, imageHeight: imageHeight)
        v.hideFlares = LensFlares.pack(hidingFlares, imageWidth: imageWidth, imageHeight: imageHeight)
        v.hidePx = hideSize * long
        if used.isEmpty && v.hideLeaks.count == 0 && v.hideFlares.count == 0 { return nil }
        var next = 0
        var rasters: [CensorRaster?] = []
        for (i, l) in used.enumerated() {
            let o = i * 4..<i * 4 + 4
            v.edge[i] = Censor.fadeMax * l.softness / 100
            let cover = Censor.coverRadius(l) * long
            v.kind.replaceSubrange(o, with: [l.effect.shaderId, cover, l.mosaicShape.shaderId, Float(l.seed)])
            v.extra.replaceSubrange(o, with: [l.glassColour / 100, l.contrast / 100, l.keepColour / 100, Float(l.blades)])
            let size = l.effect == .blur ? blurRadius(l.size, cover: cover, long: long) : max(2, l.size * long)
            v.param.replaceSubrange(o, with: [size, l.strength / 100, Float(next), Float(l.shapes.count)])
            for e in l.shapes {
                let s = next * 4..<next * 4 + 4
                let rx = max(1, e.rx * long), ry = max(1, e.ry * long)
                let a = e.angle * .pi / 180
                v.shape.replaceSubrange(s, with: [e.cx * w, e.cy * h, rx, ry])
                // Soft edge: 15% of the radius, at least 2 px.
                v.turn.replaceSubrange(s, with: [cos(a), sin(a), min(0.9, max(0.15, 2 / min(rx, ry))), e.kind == .rect ? 1 : 0])
                next += 1
            }
            rasters.append(l.strokes.isEmpty ? nil : rasterFor(l))
        }
        return CensorUniforms(values: v, rasters: rasters, source: source, view: view)
    }

    /**
     * A lens blur's disc for a layer covering `cover` pixels: Size goes from about the cover's radius to 2.6 times it, so
     * a small cover is always blurred enough. Over a large one it stops at what a lens does to a photo (2.8% to 8% of the
     * long side, 4.7% by default; blurs made by hand for posting measured 2% to 3.5%, but at 2% a small detail still showed).
     */
    static func blurRadius(_ size: Float, cover: Float, long: Float) -> Float {
        let t = log(size.clamped(Censor.sizeMin, Censor.sizeMax) / Censor.sizeMin) / log(Censor.sizeMax / Censor.sizeMin)
        return max(2, size * long, min(cover * (0.9 + 1.7 * t), long * 0.028 * pow(0.08 / 0.028, t)))
    }

    private static func inverted(_ m: [Float]) -> [Float] {
        let row = [0, 3, 6, 1, 4, 7, 2, 5, 8].map { Double(m[$0]) }
        let det = row[0] * (row[4] * row[8] - row[5] * row[7]) - row[1] * (row[3] * row[8] - row[5] * row[6])
            + row[2] * (row[3] * row[7] - row[4] * row[6])
        return det == 0 ? [1, 0, 0, 0, 1, 0, 0, 0, 1] : Mat3.toGlColumnMajor(Mat3.inverse(row))
    }
}
