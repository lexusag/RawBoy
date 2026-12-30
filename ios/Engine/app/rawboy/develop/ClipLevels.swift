import CoreGraphics
import Foundation

/**
 * From where on the clipping warning marks a pixel (shaders/clip_look.glsl): by default the file's own white and black, else
 * those of the look, since a film's paper white and deepest black lie inside them.
 */
public struct ClipLevels: Equatable, Sendable {
    /** Display values, red, green, blue. */
    public let white: SIMD3<Float>
    public let black: SIMD3<Float>

    public static let file = ClipLevels(white: SIMD3(repeating: 254.5 / 255), black: SIMD3(repeating: 1.5 / 255))

    init(white: SIMD3<Float>, black: SIMD3<Float>) {
        self.white = white
        self.black = black
    }

    /** What is lost with [p]: the most and the least light there can be, sent through the same develop. */
    @MainActor
    public static func of(_ p: DevelopParams, asShot: DevelopParams, lut: LutData?, film: FilmData?, renderer: ThumbnailRenderer) async -> ClipLevels? {
        var flat = p
        // Only what a tone goes through: nothing that looks at its surroundings or its place.
        for path in [\DevelopParams.grain, \.filmGrain, \.halation, \.filmHalo, \.bloom, \.anamorphic, \.localContrast, \.highpassContrast, \.lumaContrast,
                     \.denoise, \.sharpening, \.skinRetouch, \.vignetteAmount, \.portraitRetouch, \.depthBlur, \.straighten,
                     \.perspectiveVertical, \.perspectiveHorizontal, \.lensDistortion, \.lensAnamorphic, \.lensFisheye, \.caRed, \.caBlue,
                     \.cropLeft, \.cropTop] { flat[keyPath: path] = 0 }
        flat.cropRight = 1
        flat.cropBottom = 1
        flat.rotation = 0
        flat.extremeHalation = false
        flat.colorDenoise = nil
        flat.masks = []
        flat.leaks = []
        flat.filmLeaks = []
        flat.flares = []
        flat.fx = []
        let w = 32, h = 16
        let image = PreviewImage(width: w, height: h, pixels: (0..<w * h * 3).map { Float16($0 / 3 % w < w / 2 ? 64 : 0).bitPattern }, fullWidth: w, fullHeight: h)
        let s = ShaderParams.from(flat, asShot: asShot, lut: lut, lens: LensTransform(info: .none(width: w, height: h), params: flat), base: image,
                                  bloomSources: nil, skinMask: nil, film: film)
        guard let out = try? await renderer.render(s, preview: image, maxDimension: w), out.bitsPerPixel == 32,
              let data = out.dataProvider?.data as Data? else { return nil }
        func at(_ share: CGFloat) -> SIMD3<Float> {
            let o = out.height / 2 * out.bytesPerRow + Int(CGFloat(out.width) * share) * 4
            let at = data.startIndex + o
            let sum = SIMD3<Float>(Float(data[at]), Float(data[at + 1]), Float(data[at + 2]))
            return sum / 255
        }
        let white = at(0.25), black = at(0.75)
        // An inverted curve or the like: there is no white to speak of.
        guard (white - black).min() > 0.2 else { return .file }
        let step = SIMD3<Float>(repeating: 1.5 / 255)
        return ClipLevels(white: pointwiseMin(white - step, ClipLevels.file.white), black: pointwiseMax(black + step, ClipLevels.file.black))
    }
}
