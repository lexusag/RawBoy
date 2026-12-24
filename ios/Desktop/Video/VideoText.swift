import CoreGraphics
import CoreText
import Foundation
import Metal

/**
 * Draws titles and captions with Core Text into textures the grade lays over the picture. Nothing here touches AppKit, so
 * the compositor may call it from its own threads. The last pictures are kept: a title that stands still is drawn once.
 */
enum VideoText {
    /** A drawn text: its size in fractions of the frame, and the height of its letters (what a "rise" moves by). */
    struct Picture: @unchecked Sendable {
        let texture: MTLTexture
        let width: Double
        let height: Double
        let letter: Double
    }

    /** RawBoy's amber, for the word being said. */
    static let accent = "#E8A33D"
    /** The yellow of film subtitles. */
    static let filmYellow = "#FFE11A"

    private static let lock = NSLock()
    private static var kept: [String: Picture] = [:]
    private static var order: [String] = []

    /** `#RRGGBB` as sRGB 0..1; black for anything else. */
    static func colour(_ hex: String) -> SIMD3<Float> {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return SIMD3(0, 0, 0) }
        return SIMD3(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255)) / 255
    }

    static func hex(_ c: SIMD3<Float>) -> String {
        func b(_ v: Float) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(c.x), b(c.y), b(c.z))
    }

    // MARK: Titles

    static func title(_ t: VideoTitle, letters: Int, width: Double, height: Double, renderer: VideoGradeRenderer) -> Picture? {
        guard !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let size = min(width, height) * t.style.size * max(0.2, t.scale)
        var look = Look(size: size, colour: colour(t.colour))
        look.family = t.font
        look.maxWidth = width * 0.88
        switch t.style {
        case .plain: break
        case .headline:
            look.weight = .heavy
            look.lineSpacing = 0.95
        case .lowerThird:
            look.weight = .semibold
            look.secondLineScale = 0.62
            look.centred = false
        case .caption: look.weight = .medium
        case .typewriter:
            if look.family == nil { look.family = "Courier New" }
            look.weight = .bold
        case .box:
            look.weight = .semibold
            look.panel = true
        }
        let shown = min(letters, t.text.count)
        let key = "t|\(t.text)|\(t.style.rawValue)|\(t.font ?? "")|\(size)|\(t.colour)|\(shown)|\(Int(width))x\(Int(height))"
        return picture(key, width: width, height: height, renderer: renderer) {
            draw([Run(text: t.text, colour: look.colour)], look, letters: shown)
        }
    }

    // MARK: Captions

    static func caption(_ c: VideoCaption, word: Int?, settings: VideoCaptionSettings, width: Double, height: Double,
                        renderer: VideoGradeRenderer) -> Picture? {
        var look = Look(size: min(width, height) * settings.style.size * max(0.2, settings.scale), colour: SIMD3(1, 1, 1))
        look.maxWidth = width * 0.92
        switch settings.style {
        case .outline:
            look.weight = .semibold
            look.outline = 0.09
        case .film:
            look.colour = colour(filmYellow)
            look.weight = .semibold
            look.outline = 0.13
            look.outlineAlpha = 1
        case .panel:
            look.weight = .medium
            look.panel = true
        case .bold:
            look.weight = .heavy
            look.outline = 0.11
        }
        // Amber doesn't stand out among yellow letters; white does.
        let said = settings.style == .film ? SIMD3<Float>(1, 1, 1) : colour(accent)
        var runs: [Run] = []
        for (i, w) in c.words.enumerated() {
            if i > 0 { runs.append(Run(text: c.words[i - 1].line == w.line ? " " : "\n", colour: look.colour)) }
            runs.append(Run(text: w.text, colour: i == word ? said : look.colour))
        }
        let key = "c|\(c.text)|\(word ?? -1)|\(settings.style.rawValue)|\(look.size)|\(Int(width))x\(Int(height))"
        return picture(key, width: width, height: height, renderer: renderer) { draw(runs, look, letters: .max) }
    }

    // MARK: Drawing

    private struct Run {
        var text: String
        var colour: SIMD3<Float>
    }

    private enum Weight: Double {
        case medium = 0.23, semibold = 0.3, bold = 0.4, heavy = 0.56
    }

    private struct Look {
        var size: Double
        var colour: SIMD3<Float>
        var family: String?
        var weight: Weight = .semibold
        var lineSpacing = 1.05
        /** Lines after the first are this large (a role under a name). */
        var secondLineScale = 1.0
        var centred = true
        var panel = false
        /** An outline this share of the letters' size; 0 = a soft shadow instead. */
        var outline = 0.0
        var outlineAlpha = 0.85
        var maxWidth = 1e6

        init(size: Double, colour: SIMD3<Float>) {
            self.size = size
            self.colour = colour
        }

        func font(_ size: Double) -> CTFont {
            let traits: [CFString: Any] = [kCTFontWeightTrait: weight.rawValue]
            let base: CTFontDescriptor
            if let family {
                base = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            } else {
                base = CTFontCopyFontDescriptor(CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil))
            }
            let d = CTFontDescriptorCreateCopyWithAttributes(base, [kCTFontTraitsAttribute: traits] as CFDictionary)
            return CTFontCreateWithFontDescriptor(d, size, nil)
        }
    }

    private static func cg(_ c: SIMD3<Float>, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: alpha)
    }

    private static func draw(_ runs: [Run], _ look: Look, letters: Int) -> CGContext? {
        let text = NSMutableAttributedString()
        var line = 0, counted = 0
        for r in runs {
            for part in r.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if part.offset > 0 {
                    text.append(NSAttributedString(string: "\n", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): look.font(look.size)]))
                    line += 1
                    counted += 1
                }
                let font = look.font(line == 0 ? look.size : look.size * look.secondLineScale)
                // Letters still to come take their room already, so the line doesn't shift while they appear.
                let visible = String(part.element.prefix(max(0, letters - counted))), waiting = String(part.element.dropFirst(visible.count))
                counted += part.element.count
                for (s, alpha) in [(visible, 1.0), (waiting, 0.0)] where !s.isEmpty {
                    text.append(NSAttributedString(string: s, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg(r.colour, alpha),
                    ]))
                }
            }
        }
        var alignment: CTTextAlignment = look.centred ? .center : .left
        var spacing = CGFloat(look.lineSpacing)
        let style = withUnsafePointer(to: &alignment) { a in
            withUnsafePointer(to: &spacing) { m in
                let settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: a),
                    CTParagraphStyleSetting(spec: .lineHeightMultiple, valueSize: MemoryLayout<CGFloat>.size, value: m),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        text.addAttribute(NSAttributedString.Key(kCTParagraphStyleAttributeName as String), value: style, range: NSRange(location: 0, length: text.length))
        let setter = CTFramesetterCreateWithAttributedString(text)
        let need = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: look.maxWidth, height: 1e6), nil)
        let pad = (look.panel ? 0.55 : max(0.35, look.outline * 2)) * look.size
        let w = Int((need.width + pad * 2).rounded(.up)) + 2, h = Int((need.height + pad * 2 * (look.panel ? 0.7 : 1)).rounded(.up)) + 2
        guard w > 0, h > 0, w < 8192, h < 8192, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        if look.panel {
            c.setFillColor(CGColor(srgbRed: 0.07, green: 0.07, blue: 0.07, alpha: 0.72))
            let r = min(look.size * 0.25, Double(h) / 3)
            c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
            c.fillPath()
        }
        let box = CGRect(x: (Double(w) - need.width) / 2 - 1, y: (Double(h) - need.height) / 2 - 1, width: need.width + 2, height: need.height + 2)
        let path = CGPath(rect: box, transform: nil)
        if look.outline > 0 {
            // The outline first and the letters over it: a stroke in one go would eat into them.
            let edge = NSMutableAttributedString(attributedString: text)
            let all = NSRange(location: 0, length: edge.length)
            edge.addAttribute(NSAttributedString.Key(kCTStrokeWidthAttributeName as String), value: look.outline * 200, range: all)
            edge.addAttribute(NSAttributedString.Key(kCTStrokeColorAttributeName as String), value: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: look.outlineAlpha), range: all)
            c.setLineJoin(.round)
            CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(edge), CFRange(), path, nil), c)
        } else if !look.panel {
            c.setShadow(offset: CGSize(width: 0, height: -look.size * 0.02), blur: look.size * 0.18, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
        }
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), c)
        return c
    }

    /** The kept picture under [key], or a new one. */
    private static func picture(_ key: String, width: Double, height: Double, renderer: VideoGradeRenderer, _ make: () -> CGContext?) -> Picture? {
        lock.lock()
        defer { lock.unlock() }
        if let p = kept[key] { return p }
        guard let c = make(), let t = renderer.texture(of: c) else { return nil }
        let p = Picture(texture: t, width: Double(c.width) / width, height: Double(c.height) / height, letter: Double(c.height) / height * 0.5)
        kept[key] = p
        order.append(key)
        if order.count > 96 { kept[order.removeFirst()] = nil }
        return p
    }
}
