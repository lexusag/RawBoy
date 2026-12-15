import Foundation
import RawBoyNative

/**
 * Running Bayer long-exposure stacker backed by `rawboy::LongExposure` (`long_exposure.h`).
 *
 * Folds each 16-bit Bayer frame into a single accumulator as it arrives so memory stays bounded regardless of frame
 * count (average for smooth water/clouds, lighten/max for light & star trails).
 */
public final class LongExposureStacker {
    public let width: Int
    public let height: Int
    public let lighten: Bool
    private var handle: OpaquePointer?

    public init?(width: Int, height: Int, lighten: Bool = false) {
        guard width >= 2, height >= 2 else { return nil }
        guard let h = rb_long_exposure_create(Int32(width), Int32(height), lighten) else { return nil }
        self.width = width
        self.height = height
        self.lighten = lighten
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
     * Returns a pointer to `width * height` stacked 16-bit samples owned by this stacker (valid until `close()` or
     * deallocation), or `nil` if no frames were added.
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

    /** Number of frames folded so far. */
    public var frames: Int {
        guard let h = handle else { return 0 }
        return Int(rb_long_exposure_frames(h))
    }
}
