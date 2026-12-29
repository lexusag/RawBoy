import Foundation
import RawBoyNative

/**
 * Streaming multi-frame Bayer RAW merger backed by `rawboy::BurstMerger` (`burst_merge.cpp`).
 *
 * Aligns and merges incoming 16-bit Bayer frames on a background C++ worker thread as soon as their exposure gains
 * and the reference's levels are known, freeing each alternate frame immediately so peak memory stays bounded.
 * Call `close()` or let the instance deallocate to release native buffers.
 */
public final class BurstMerger {
    /** Levels of the finished 16-bit merged buffer (native sensor levels unless highlights were extended). */
    public struct OutputLevels: Equatable, Sendable {
        public let black: [Float]
        public let white: Float
        /** Extra EV to add to DNG `BaselineExposure` (0 when output kept native sensor levels). */
        public let extraBaselineEv: Float

        public init(black: [Float], white: Float, extraBaselineEv: Float) {
            self.black = black
            self.white = white
            self.extraBaselineEv = extraBaselineEv
        }
    }

    public let width: Int
    public let height: Int
    private var handle: OpaquePointer?

    /**
     * - Parameters:
     *   - width: Bayer plane width in pixels (must be >= 2).
     *   - height: Bayer plane height in pixels (must be >= 2).
     *   - black: 4 per-CFA-site black levels in row-major 2x2 order.
     *   - white: Sensor white/clip level.
     *   - noiseScale: Sensor noise model scale (`variance = scale * signal + offset`); 0 = estimate from frames.
     *   - noiseOffset: Sensor noise model offset; 0 = estimate from frames.
     *   - levelsKnown: `false` defers merging until `setLevels(...)` is called.
     *   - extendHighlights: `true` enables two-bucket highlight recovery from underexposed tail frames.
     */
    public init?(
        width: Int,
        height: Int,
        black: [Float],
        white: Float,
        noiseScale: Float = 0,
        noiseOffset: Float = 0,
        levelsKnown: Bool = true,
        extendHighlights: Bool = false
    ) {
        guard width >= 2, height >= 2, black.count == 4 else { return nil }
        let h = black.withUnsafeBufferPointer { ptr in
            rb_burst_create(
                Int32(width), Int32(height), ptr.baseAddress, white,
                noiseScale, noiseOffset, levelsKnown, extendHighlights
            )
        }
        guard let h else { return nil }
        // iPhone Bayer can stop below the DNG's WhiteLevel: find the real clip in the reference, or highlights go pink.
        if extendHighlights { rb_burst_detect_clip(h) }
        self.width = width
        self.height = height
        self.handle = h
    }

    deinit {
        close()
    }

    /** Releases the native merger immediately (safe to call more than once). */
    public func close() {
        if let h = handle {
            handle = nil
            rb_burst_destroy(h)
        }
    }

    /** Copies one 16-bit Bayer plane (`rowStride` bytes per row) into the merger; returns frame index (0 = reference) or -1. */
    @discardableResult
    public func addFrame(bytes: UnsafeRawPointer, rowStride: Int, gain: Double = 0) -> Int {
        guard let h = handle else { return -1 }
        return Int(rb_burst_add_frame(h, bytes.assumingMemoryBound(to: UInt8.self), Int32(rowStride), gain))
    }

    /** Copies a tightly packed `width * height` 16-bit Bayer frame into the merger; returns frame index or -1. */
    @discardableResult
    public func addFrame(samples: [UInt16], gain: Double = 0) -> Int {
        guard samples.count >= width * height else { return -1 }
        return samples.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return addFrame(bytes: base, rowStride: width * 2, gain: gain)
        }
    }

    /** Records a frame's exposure gain (`durationSeconds * iso`) once known; triggers streaming merge. */
    public func setGain(frame: Int, gain: Double) {
        guard let h = handle else { return }
        rb_burst_set_gain(h, Int32(frame), gain)
    }

    /** Updates reference black levels (`nil` keeps constructor values) and noise model, unblocking queued frames. */
    public func setLevels(black: [Float]?, noiseScale: Float, noiseOffset: Float) {
        guard let h = handle else { return }
        if let black, black.count == 4 {
            black.withUnsafeBufferPointer { ptr in
                rb_burst_set_levels(h, ptr.baseAddress, noiseScale, noiseOffset)
            }
        } else {
            rb_burst_set_levels(h, nil, noiseScale, noiseOffset)
        }
    }

    /** Sets 2x2 CFA channel map (`0=R, 1=G, 2=B`, row-major) and camera neutral `[nR, nG, nB]` for neutral clip fallback. */
    public func setColor(cfa: [Int32]?, neutral: [Float]?) {
        guard let h = handle else { return }
        let validCfa = (cfa?.count == 4) ? cfa : nil
        let validNeutral = (neutral?.count == 3) ? neutral : nil
        switch (validCfa, validNeutral) {
        case let (.some(c), .some(n)):
            c.withUnsafeBufferPointer { cp in
                n.withUnsafeBufferPointer { np in
                    rb_burst_set_color(h, cp.baseAddress, np.baseAddress)
                }
            }
        case let (.some(c), .none):
            c.withUnsafeBufferPointer { cp in rb_burst_set_color(h, cp.baseAddress, nil) }
        case let (.none, .some(n)):
            n.withUnsafeBufferPointer { np in rb_burst_set_color(h, nil, np.baseAddress) }
        case (.none, .none):
            break
        }
    }

    /**
     * Finishes merging and returns a pointer to `width * height` 16-bit samples owned by this merger (valid until
     * `close()` or deallocation), or `nil` if no frames were added. Use this to avoid copying when passing directly
     * into `MergedDngWriter`.
     */
    public func finishPointer() -> UnsafePointer<UInt16>? {
        guard let h = handle else { return nil }
        return rb_burst_finish(h)
    }

    /** Finishes merging and returns an owned copy of the `width * height` 16-bit merged samples, or `nil` if empty. */
    public func finish() -> [UInt16]? {
        guard let ptr = finishPointer() else { return nil }
        return Array(UnsafeBufferPointer(start: ptr, count: width * height))
    }

    /** Output black/white levels and extra `BaselineExposure` EV, valid after `finish()` / `finishPointer()`. */
    public func outputLevels() -> OutputLevels {
        guard let h = handle else {
            return OutputLevels(black: [0, 0, 0, 0], white: 0, extraBaselineEv: 0)
        }
        var out = [Float](repeating: 0, count: 6)
        out.withUnsafeMutableBufferPointer { rb_burst_output_levels(h, $0.baseAddress) }
        return OutputLevels(black: Array(out[0..<4]), white: out[4], extraBaselineEv: out[5])
    }

    /**
     * How far (EV) the underexposed frames reach above where the reference clips (0 without them), valid after `finish()`. More than
     * `extraBaselineEv` on a sensor that clips below the DNG's WhiteLevel.
     */
    public var recoveredEv: Float { handle.map(rb_burst_recovered_ev) ?? 0 }

    /** Mean tile weights (0...1) for each merged frame after the reference, in order. */
    public func frameWeights() -> [Float] {
        guard let h = handle else { return [] }
        let count = rb_burst_frame_weights(h, nil, 0)
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        _ = out.withUnsafeMutableBufferPointer { rb_burst_frame_weights(h, $0.baseAddress, count) }
        return out
    }

    /** Effective number of frames merged (`1 + sum(frameWeights)`). */
    public var effectiveFrames: Float {
        guard frames > 0 else { return 0 }
        return 1 + frameWeights().reduce(0, +)
    }

    /** Total frames submitted to the merger. */
    public var frames: Int {
        guard let h = handle else { return 0 }
        return Int(rb_burst_frames(h))
    }

    /** Peak number of frames waiting in the queue at once, for diagnostics. */
    public var maxQueued: Int {
        guard let h = handle else { return 0 }
        return Int(rb_burst_max_queued(h))
    }
}
