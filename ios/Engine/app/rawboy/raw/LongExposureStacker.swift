import Foundation
import RawBoyNative

/**
 * Running Bayer long-exposure stacker backed by `rawboy::LongExposure` (`long_exposure.h`).
 *
 * Folds each 16-bit Bayer frame into a fixed per-pixel accumulator (memory does not grow with frame count; at 12 MP:
 * ~48 MB `.average`, ~24 MB `.lighten`, ~168 MB `.sigmaClip`, ~72 MB `.triple`, +~72 MB lazily during `-2 EV` tail):
 * - `.average`: running integer mean (smooth water/clouds, √N noise reduction).
 * - `.lighten`: per-sample maximum (light & star trails).
 * - `.sigmaClip`: 2-cluster majority outlier-rejecting mean (Remove People & tripod night stacking).
 * - `.triple`: running `mean`, `max`, and `diff` (`max - mean`) buffers.
 *
 * Optionally enables Bayer-safe 4-level grey pyramid micro-shake alignment (`alignMicroShake`) and `-2 EV` static
 * highlight recovery (`extendHighlights` + `addHighlightFrame`).
 */
public final class LongExposureStacker {
    public enum Mode: Int32, Equatable, Sendable {
        case average = 0
        case lighten = 1
        case sigmaClip = 2
        case triple = 3
    }

    public struct OutputLevels: Equatable, Sendable {
        public let black: [Float]
        public let white: Float
        public let extraBaselineEv: Float
    }

    public let width: Int
    public let height: Int
    public let mode: Mode
    public var lighten: Bool { mode == .lighten }
    public let alignMicroShake: Bool
    public let extendHighlights: Bool
    private var handle: OpaquePointer?

    public convenience init?(width: Int, height: Int, lighten: Bool = false) {
        self.init(width: width, height: height, mode: lighten ? .lighten : .average)
    }

    public init?(
        width: Int,
        height: Int,
        mode: Mode,
        black: [Float]? = nil,
        white: Float = 0,
        noiseScale: Float = 0,
        noiseOffset: Float = 0,
        alignMicroShake: Bool = false,
        extendHighlights: Bool = false,
        sigmaK: Float = 3.5
    ) {
        guard width >= 2, height >= 2 else { return nil }
        let useSimple = (mode == .average || mode == .lighten) && !alignMicroShake && !extendHighlights
            && black == nil && white <= 0
        let h: OpaquePointer?
        if useSimple {
            h = rb_long_exposure_create(Int32(width), Int32(height), mode == .lighten)
        } else if let black, black.count >= 4 {
            h = black.withUnsafeBufferPointer { bp in
                rb_long_exposure_create_ex(
                    Int32(width), Int32(height), mode.rawValue, bp.baseAddress, white,
                    noiseScale, noiseOffset, alignMicroShake, extendHighlights, sigmaK
                )
            }
        } else {
            h = rb_long_exposure_create_ex(
                Int32(width), Int32(height), mode.rawValue, nil, white,
                noiseScale, noiseOffset, alignMicroShake, extendHighlights, sigmaK
            )
        }
        guard let h else { return nil }
        if extendHighlights { rb_long_exposure_detect_clip(h) }
        self.width = width
        self.height = height
        self.mode = mode
        self.alignMicroShake = alignMicroShake
        self.extendHighlights = extendHighlights
        self.handle = h
    }

    deinit {
        close()
    }

    /** Releases the native stacker immediately (safe to call more than once). */
    public func close() {
        if let h = handle {
            handle = nil
            rb_long_exposure_destroy(h)
        }
    }

    /** Folds one 16-bit Bayer plane (`rowStride` bytes per row) into the stack; returns total frame count or -1. */
    @discardableResult
    public func addFrame(bytes: UnsafeRawPointer, rowStride: Int) -> Int {
        guard let h = handle else { return -1 }
        return Int(rb_long_exposure_add_frame(h, bytes.assumingMemoryBound(to: UInt8.self), Int32(rowStride)))
    }

    /** Folds a tightly packed `width * height` 16-bit Bayer frame into the stack; returns total frame count or -1. */
    @discardableResult
    public func addFrame(samples: [UInt16]) -> Int {
        guard samples.count >= width * height else { return -1 }
        return samples.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return addFrame(bytes: base, rowStride: width * 2)
        }
    }

    /**
     * Folds one underexposed static highlight frame (`relGain = refGain / frameGain > 1.15`, e.g. `4.0` for `-2 EV`).
     * Returns total highlight frames folded so far or -1.
     */
    @discardableResult
    public func addHighlightFrame(bytes: UnsafeRawPointer, rowStride: Int, relGain: Float) -> Int {
        guard let h = handle else { return -1 }
        return Int(rb_long_exposure_add_highlight_frame(
            h, bytes.assumingMemoryBound(to: UInt8.self), Int32(rowStride), relGain
        ))
    }

    /** Folds a tightly packed `width * height` 16-bit underexposed highlight frame; returns highlight count or -1. */
    @discardableResult
    public func addHighlightFrame(samples: [UInt16], relGain: Float) -> Int {
        guard samples.count >= width * height else { return -1 }
        return samples.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return addHighlightFrame(bytes: base, rowStride: width * 2, relGain: relGain)
        }
    }

    /**
     * Returns a pointer to `width * height` stacked 16-bit samples owned by this stacker (valid until `close()` or
     * deallocation), or `nil` if no frames were added. In `.triple` mode this is the `mean` buffer.
     */
    public func finishPointer() -> UnsafePointer<UInt16>? {
        guard let h = handle else { return nil }
        return rb_long_exposure_finish(h)
    }

    /** Returns an owned copy of the `width * height` stacked 16-bit samples, or `nil` if no frames were added. */
    public func finish() -> [UInt16]? {
        guard let ptr = finishPointer() else { return nil }
        return Array(UnsafeBufferPointer(start: ptr, count: width * height))
    }

    /** In `.triple` (or `.lighten`) mode, returns a pointer to the `max` buffer after `finish()`, or `nil`. */
    public func finishMaxPointer() -> UnsafePointer<UInt16>? {
        guard let h = handle else { return nil }
        return rb_long_exposure_finish_max(h)
    }

    /** In `.triple` (or `.lighten`) mode, returns an owned copy of the `max` buffer, or `nil`. */
    public func finishMax() -> [UInt16]? {
        guard let ptr = finishMaxPointer() else { return nil }
        return Array(UnsafeBufferPointer(start: ptr, count: width * height))
    }

    /** In `.triple` mode, returns a pointer to the `diff` (`max - mean`) buffer after `finish()`, or `nil`. */
    public func finishDiffPointer() -> UnsafePointer<UInt16>? {
        guard let h = handle else { return nil }
        return rb_long_exposure_finish_diff(h)
    }

    /** In `.triple` mode, returns an owned copy of the `diff` (`max - mean`) buffer, or `nil`. */
    public func finishDiff() -> [UInt16]? {
        guard let ptr = finishDiffPointer() else { return nil }
        return Array(UnsafeBufferPointer(start: ptr, count: width * height))
    }

    /** Output black/white levels and extra `BaselineExposure` EV (valid after `finish()`). */
    public func outputLevels() -> OutputLevels {
        var raw = [Float](repeating: 0, count: 6)
        if let h = handle {
            raw.withUnsafeMutableBufferPointer { bp in
                rb_long_exposure_output_levels(h, bp.baseAddress)
            }
        }
        return OutputLevels(black: Array(raw[0..<4]), white: raw[4], extraBaselineEv: raw[5])
    }

    /** Number of 0 EV frames folded so far. */
    public var frames: Int {
        guard let h = handle else { return 0 }
        return Int(rb_long_exposure_frames(h))
    }

    /** Number of underexposed highlight-protection frames folded so far. */
    public var highlightFrames: Int {
        guard let h = handle else { return 0 }
        return Int(rb_long_exposure_highlight_frames(h))
    }
}
