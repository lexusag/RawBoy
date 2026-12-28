import CoreVideo
import Foundation

/** A clip's denoise: off, at the amounts RawBoy picks, or at the sliders' (all 0..1). How much noise there is comes from the frame itself. */
struct VideoClipDenoise: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable, CaseIterable {
        case off, auto, manual
    }

    var mode = Mode.off
    var luma = VideoClipDenoise.picked.luma
    var color = VideoClipDenoise.picked.color
    var temporal = VideoClipDenoise.picked.temporal

    /** What Auto uses, and where Manual's sliders start. */
    static let picked: (luma: Double, color: Double, temporal: Double) = (0.45, 0.8, 0.75)

    init(mode: Mode = .off) { self.mode = mode }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(Mode.self, forKey: .mode)) ?? .off
        luma = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .luma) ?? Self.picked.luma))
        color = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .color) ?? Self.picked.color))
        temporal = min(1, max(0, try c.decodeIfPresent(Double.self, forKey: .temporal) ?? Self.picked.temporal))
    }

    var amounts: (luma: Double, color: Double, temporal: Double) { mode == .manual ? (luma, color, temporal) : Self.picked }
    var isOn: Bool { mode != .off && (mode == .auto || luma > 0 || color > 0 || temporal > 0) }
}

/** The noise of a frame, as standard deviations in its own signal (0..1): of the brightness and of the colour differences. */
struct VideoNoiseLevel: Equatable, Sendable {
    var luma: Float
    var chroma: Float

    /**
     * Immerkaer's estimate over small blocks spread across the frame: the second difference in both directions cancels
     * gradients and straight edges, and of the blocks the quieter ones count, so that texture isn't taken for noise.
     * [pixel] gives R, G, B at x, y.
     */
    static func estimate(width: Int, height: Int, pixel: (Int, Int) -> (Float, Float, Float)) -> VideoNoiseLevel {
        // Colour is stored at half size in video files: its second difference is taken two pixels apart.
        let side = 8, colourSide = 16, across = 32, down = 18
        guard width >= colourSide, height >= colourSide else { return VideoNoiseLevel(luma: 0, chroma: 0) }
        var lumas: [Float] = [], chromas: [Float] = []
        var block = [(Float, Float, Float)](repeating: (0, 0, 0), count: side * side)
        for j in 0..<down {
            for i in 0..<across {
                let x0 = (width - colourSide) * i / (across - 1), y0 = (height - colourSide) * j / (down - 1)
                func read(_ step: Int) {
                    for y in 0..<side {
                        for x in 0..<side {
                            let (r, g, b) = pixel(x0 + x * step, y0 + y * step)
                            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                            block[y * side + x] = (l, r - l, b - l)
                        }
                    }
                }
                func second(_ channel: KeyPath<(Float, Float, Float), Float>) -> Float {
                    var sum: Float = 0
                    for y in 1..<(side - 1) {
                        for x in 1..<(side - 1) {
                            func at(_ dx: Int, _ dy: Int) -> Float { block[(y + dy) * side + x + dx][keyPath: channel] }
                            let corners = at(-1, -1) + at(1, -1) + at(-1, 1) + at(1, 1)
                            let sides = at(-1, 0) + at(1, 0) + at(0, -1) + at(0, 1)
                            sum += abs(corners - 2 * sides + 4 * at(0, 0))
                        }
                    }
                    // sqrt(pi / 2) / 6, over the block's inner points.
                    return sum * 0.20888 / Float((side - 2) * (side - 2))
                }
                read(1)
                let mean = block.reduce(0) { $0 + $1.0 } / Float(block.count)
                // Black and burnt-out parts have their noise cut off.
                guard mean > 0.03, mean < 0.97 else { continue }
                lumas.append(second(\.0))
                read(2)
                chromas.append((second(\.1) + second(\.2)) / 2)
            }
        }
        func quiet(_ v: [Float]) -> Float {
            guard !v.isEmpty else { return 0 }
            // The quietest fifth is a little under the truth.
            return min(0.08, v.sorted()[v.count / 5] * 1.15)
        }
        return VideoNoiseLevel(luma: quiet(lumas), chroma: quiet(chromas))
    }

    /** Of a decoded frame (32BGRA or 64RGBAHalf); nil for another format. */
    static func estimate(_ buffer: CVPixelBuffer) -> VideoNoiseLevel? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_64RGBAHalf else { return nil }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        if format == kCVPixelFormatType_32BGRA {
            return estimate(width: width, height: height) { x, y in
                let p = (base + y * row + x * 4).assumingMemoryBound(to: UInt8.self)
                return (Float(p[2]) / 255, Float(p[1]) / 255, Float(p[0]) / 255)
            }
        }
        return estimate(width: width, height: height) { x, y in
            let p = (base + y * row + x * 8).assumingMemoryBound(to: Float16.self)
            return (Float(p[0]), Float(p[1]), Float(p[2]))
        }
    }
}
