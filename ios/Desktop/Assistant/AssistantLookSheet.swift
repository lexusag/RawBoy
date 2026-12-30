import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/**
 * In-memory JPEG contact-sheet composer for `video_look`.
 * Draws frames in the exact order requested onto whole pixels in sRGB with timecodes underneath
 * (never file names), and encodes to JPEG in memory with zero metadata. Writes nothing to disk or logs.
 */
enum AssistantLookSheet {
    static let minSize = 400
    static let maxSize = 1568
    static let defaultSize = 1568
    static let maxFrames = 12
    static let defaultClipCount = 6

    struct Layout: Equatable, Sendable {
        let cols: Int
        let rows: Int
        let cellWidth: Int
        let cellHeight: Int
        let sheetWidth: Int
        let sheetHeight: Int
        let pad: Int
        let gap: Int
        let labelHeight: Int

        /** Even-pixel long side to ask `renderFrames` for so 4K footage isn't decoded at full size needlessly. */
        var renderMaxLongSide: Int {
            let need = max(cellWidth, cellHeight)
            return max(64, ((need + 1) / 2) * 2)
        }
    }

    struct Composed: Sendable {
        let jpegData: Data
        let width: Int
        let height: Int
        let layout: Layout
    }

    enum Failure: LocalizedError {
        case empty
        case contextFailed
        case encodeFailed

        var errorDescription: String? {
            switch self {
            case .empty: "No frames to compose."
            case .contextFailed: "Could not create sRGB graphics context for contact sheet."
            case .encodeFailed: "Could not encode JPEG contact sheet."
            }
        }
    }

    /** Picks the grid `(cols, rows)` and whole-pixel cell dimensions that maximize frame area within `targetLongSide`. */
    static func layout(frameCount: Int, frameAspect: Double, targetLongSide: Int) -> Layout {
        let count = max(1, min(maxFrames, frameCount))
        let target = max(minSize, min(maxSize, targetLongSide))
        let aspect = (frameAspect.isFinite && frameAspect > 0.05 && frameAspect < 20) ? frameAspect : (16.0 / 9.0)
        let pad = 8
        let gap = 8
        let labelH = 22

        var best: Layout?
        for cols in 1...count {
            let rows = (count + cols - 1) / cols
            let fixedW = 2 * pad + (cols - 1) * gap
            let fixedH = 2 * pad + (rows - 1) * gap + rows * labelH
            let availW = target - fixedW
            let availH = target - fixedH
            guard availW >= cols, availH >= rows else { continue }

            let maxCellWByW = Double(availW) / Double(cols)
            let maxCellWByH = Double(availH) / Double(rows) * aspect
            var cellW = max(1, Int(floor(min(maxCellWByW, maxCellWByH))))
            var cellH = max(1, Int(round(Double(cellW) / aspect)))
            while fixedW + cols * cellW > target && cellW > 1 { cellW -= 1 }
            while fixedH + rows * cellH > target && cellH > 1 { cellH -= 1 }
            // Keep aspect consistent if cellH had to shrink.
            let adjustedW = min(cellW, max(1, Int(round(Double(cellH) * aspect))))
            if fixedW + cols * adjustedW <= target { cellW = adjustedW }

            let sheetW = fixedW + cols * cellW
            let sheetH = fixedH + rows * cellH
            let candidate = Layout(
                cols: cols,
                rows: rows,
                cellWidth: cellW,
                cellHeight: cellH,
                sheetWidth: sheetW,
                sheetHeight: sheetH,
                pad: pad,
                gap: gap,
                labelHeight: labelH
            )
            if let prev = best {
                let area = cellW * cellH
                let prevArea = prev.cellWidth * prev.cellHeight
                if area > prevArea || (area == prevArea && abs(sheetW - sheetH) < abs(prev.sheetWidth - prev.sheetHeight)) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        return best ?? Layout(
            cols: 1, rows: 1,
            cellWidth: target - 16, cellHeight: target - 38,
            sheetWidth: target, sheetHeight: target,
            pad: 8, gap: 8, labelHeight: 22
        )
    }

    /** Formats a timeline second value as a timecode string (never includes any file name). */
    static func timecode(_ seconds: Double) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        let total = Int(s)
        let h = total / 3600
        let m = (total % 3600) / 60
        let rem = s - Double(h * 3600 + m * 60)
        if h > 0 {
            return String(format: "%d:%02d:%05.2f", h, m, rem)
        }
        return String(format: "%d:%05.2f", m, rem)
    }

    /** Composes [frames] with their [times] into a single sRGB JPEG contact sheet in memory with zero metadata. */
    static func compose(
        frames: [CGImage],
        times: [Double],
        targetLongSide: Int = defaultSize,
        quality: Double = 0.82
    ) throws -> Composed {
        guard !frames.isEmpty, frames.count == times.count else { throw Failure.empty }
        let frameAspect = Double(max(1, frames[0].width)) / Double(max(1, frames[0].height))
        let layout = Self.layout(frameCount: frames.count, frameAspect: frameAspect, targetLongSide: targetLongSide)

        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: layout.sheetWidth,
                height: layout.sheetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw Failure.contextFailed }

        ctx.interpolationQuality = .high
        ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: layout.sheetWidth, height: layout.sheetHeight))

        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 12, nil)
        let textColor = CGColor(colorSpace: sRGB, components: [0.94, 0.94, 0.94, 1.0])!

        for i in 0..<frames.count {
            let col = i % layout.cols
            let row = i / layout.cols
            let x = layout.pad + col * (layout.cellWidth + layout.gap)
            let topY = layout.pad + row * (layout.cellHeight + layout.labelHeight + layout.gap)
            // CoreGraphics origin is bottom-left; row 0 sits at the top.
            let imgY = layout.sheetHeight - topY - layout.cellHeight
            let imgRect = CGRect(x: x, y: imgY, width: layout.cellWidth, height: layout.cellHeight)
            let labelRect = CGRect(x: x, y: imgY - layout.labelHeight, width: layout.cellWidth, height: layout.labelHeight)

            ctx.draw(frames[i], in: imgRect)

            ctx.setFillColor(red: 0.13, green: 0.13, blue: 0.13, alpha: 1.0)
            ctx.fill(labelRect)

            let text = timecode(times[i])
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: textColor,
            ]
            let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let textX = floor(labelRect.minX + max(4, (labelRect.width - textWidth) / 2))
            let textY = floor(labelRect.minY + (labelRect.height - (ascent + descent)) / 2 + descent)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: textX, y: textY)
            CTLineDraw(line, ctx)
        }

        guard let sheetImage = ctx.makeImage() else { throw Failure.contextFailed }
        guard let mutable = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.encodeFailed }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationEmbedThumbnail: false,
        ]
        CGImageDestinationAddImage(dest, sheetImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.encodeFailed }

        let cleanJPEG = stripMetadataSegments(from: mutable as Data)
        return Composed(
            jpegData: cleanJPEG,
            width: layout.sheetWidth,
            height: layout.sheetHeight,
            layout: layout
        )
    }

    /**
     * Strips EXIF/XMP (APP1), IPTC/Photoshop (APP13), comments (COM) and any non-essential APPn segments from a
     * JPEG byte stream while keeping SOI, JFIF (APP0), sRGB ICC profile (APP2), Adobe (APP14), frame/quant/Huffman
     * tables, scan data, and EOI. Needed because macOS ImageIO automatically embeds an APP1 EXIF segment.
     */
    static func stripMetadataSegments(from jpeg: Data) -> Data {
        let bytes = [UInt8](jpeg)
        let n = bytes.count
        guard n >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return jpeg }

        var out = Data()
        out.reserveCapacity(n)
        out.append(contentsOf: [0xFF, 0xD8])

        var i = 2
        while i < n {
            // Expect marker prefix 0xFF (skip any fill 0xFF bytes).
            if bytes[i] != 0xFF {
                out.append(contentsOf: bytes[i..<n])
                break
            }
            var mIdx = i + 1
            while mIdx < n && bytes[mIdx] == 0xFF { mIdx += 1 }
            guard mIdx < n else { break }
            let marker = bytes[mIdx]

            // EOI: copy and stop.
            if marker == 0xD9 {
                out.append(contentsOf: [0xFF, 0xD9])
                break
            }
            // Start of Scan: copy rest of stream (entropy-coded image data + EOI) untouched.
            if marker == 0xDA {
                out.append(contentsOf: bytes[i..<n])
                break
            }
            // Standalone markers without length (RST0..RST7, SOI, TEM).
            if (marker >= 0xD0 && marker <= 0xD8) || marker == 0x01 {
                out.append(contentsOf: [0xFF, marker])
                i = mIdx + 1
                continue
            }

            // Markers with 2-byte big-endian length (includes the 2 length bytes).
            guard mIdx + 2 < n else {
                out.append(contentsOf: bytes[i..<n])
                break
            }
            let segLen = (Int(bytes[mIdx + 1]) << 8) | Int(bytes[mIdx + 2])
            let segEnd = mIdx + 1 + segLen
            guard segLen >= 2, segEnd <= n else {
                out.append(contentsOf: bytes[i..<n])
                break
            }

            // Strip APP1 (EXIF/XMP), APP13 (IPTC/IRB), COM (comment), and other unused APPn.
            // Keep APP0 (JFIF), APP2 (ICC_PROFILE for sRGB), and APP14 (Adobe).
            let shouldStrip = marker == 0xFE
                || marker == 0xE1
                || marker == 0xED
                || (marker >= 0xE3 && marker <= 0xEC)
                || marker == 0xEF
            if !shouldStrip {
                out.append(0xFF)
                out.append(marker)
                out.append(contentsOf: bytes[(mIdx + 1)..<segEnd])
            }
            i = segEnd
        }

        return out
    }
}
