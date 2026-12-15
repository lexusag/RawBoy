import Foundation
import RawBoyNative

/**
 * Extracts 16-bit Bayer CFA stage-1 pixels from a reference DNG and writes a merged/stacked 16-bit CFA DNG by cloning
 * the reference frame's DNG through the Adobe DNG SDK (`dng_cfa_write.cpp`).
 *
 * Preserves ColorMatrix, Calibration, OpcodeLists/GainMaps, EXIF, GPS, Orientation, and any RawBoy Camera `"RBDP"`
 * depth trailer while replacing the stage-1 pixels and updating BlackLevel, WhiteLevel, BaselineExposure, and
 * NoiseProfile.
 */
public enum MergedDngWriter {
    public struct Error: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /** Unpacked stage-1 16-bit Bayer image and calibration levels extracted from a DNG. */
    public struct Stage1: Sendable {
        public let width: Int
        public let height: Int
        /** Per-2x2 CFA site black levels (row-major). */
        public let black: [Float]
        public let white: Float
        /** 2x2 CFA channel map (`0=R, 1=G, 2=B`, row-major). */
        public let cfa: [Int32]
        /** Camera as-shot neutral `[nR, nG, nB]`. */
        public let asShotNeutral: [Float]
        /** Mean NoiseProfile scale (`0` when absent). */
        public let noiseScale: Float
        /** Mean NoiseProfile offset (`0` when absent). */
        public let noiseOffset: Float
        /** Tightly packed `width * height` 16-bit Bayer samples. */
        public let pixels: [UInt16]
    }

    /**
     * Extracts 16-bit single-plane Bayer stage-1 pixels and levels from [dng].
     * Throws `Error` if built without the Adobe DNG SDK or if [dng] is not a 16-bit single-plane CFA DNG.
     */
    public static func extractStage1(from dng: Data) throws -> Stage1 {
        guard !dng.isEmpty else { throw Error(message: "empty DNG") }
        var raw = RBDngStage1()
        var errBuf = [CChar](repeating: 0, count: 256)
        let rc: Int32 = dng.withUnsafeBytes { buf in
            rb_dng_extract_stage1(
                buf.bindMemory(to: UInt8.self).baseAddress, dng.count,
                &raw, &errBuf, errBuf.count
            )
        }
        defer {
            if let px = raw.pixels { rb_dng_stage1_free(px) }
        }
        if rc == 2 {
            throw Error(message: "built without Adobe DNG SDK")
        }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw Error(message: msg.isEmpty ? "failed to extract stage-1 Bayer pixels" : msg)
        }
        guard let px = raw.pixels, raw.width >= 2, raw.height >= 2 else {
            throw Error(message: "invalid stage-1 Bayer image")
        }
        let count = Int(raw.width) * Int(raw.height)
        let samples = Array(UnsafeBufferPointer(start: px, count: count))
        return Stage1(
            width: Int(raw.width),
            height: Int(raw.height),
            black: [raw.black.0, raw.black.1, raw.black.2, raw.black.3],
            white: raw.white,
            cfa: [raw.cfa.0, raw.cfa.1, raw.cfa.2, raw.cfa.3],
            asShotNeutral: [raw.asShotNeutral.0, raw.asShotNeutral.1, raw.asShotNeutral.2],
            noiseScale: raw.noiseScale,
            noiseOffset: raw.noiseOffset,
            pixels: samples
        )
    }

    /**
     * Clones [referenceDng], replaces its stage-1 pixels with [pixels] (`width * height` 16-bit Bayer samples),
     * optionally updates `BlackLevel` ([black] if 4 elements), `WhiteLevel` ([white] if > 0), shifts
     * `BaselineExposure` by [extraBaselineEv], scales `NoiseProfile` by headroom and [effectiveFrames], and embeds
     * an optional native-orientation JPEG preview.
     */
    public static func writeMergedCfa(
        referenceDng: Data,
        pixels: UnsafePointer<UInt16>,
        width: Int,
        height: Int,
        black: [Float]? = nil,
        white: Float = 0,
        extraBaselineEv: Float = 0,
        effectiveFrames: Float = 1,
        previewJpeg: Data? = nil
    ) throws -> Data {
        guard !referenceDng.isEmpty, width >= 2, height >= 2 else {
            throw Error(message: "invalid merged CFA input")
        }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outSize: Int = 0
        var errBuf = [CChar](repeating: 0, count: 256)

        func invoke(blackPtr: UnsafePointer<Float>?, jpgPtr: UnsafePointer<UInt8>?, jpgSize: Int) -> Int32 {
            referenceDng.withUnsafeBytes { refRaw in
                rb_dng_write_merged_cfa(
                    refRaw.bindMemory(to: UInt8.self).baseAddress, referenceDng.count,
                    pixels, Int32(width), Int32(height),
                    blackPtr, white, extraBaselineEv, effectiveFrames,
                    jpgPtr, jpgSize,
                    &outPtr, &outSize, &errBuf, errBuf.count
                )
            }
        }

        let validBlack = (black?.count == 4) ? black : nil
        let validPreview = (previewJpeg?.isEmpty == false) ? previewJpeg : nil
        let rc: Int32
        switch (validBlack, validPreview) {
        case let (.some(b), .some(jpg)):
            rc = b.withUnsafeBufferPointer { bp in
                jpg.withUnsafeBytes { jp in
                    invoke(blackPtr: bp.baseAddress, jpgPtr: jp.bindMemory(to: UInt8.self).baseAddress, jpgSize: jpg.count)
                }
            }
        case let (.some(b), .none):
            rc = b.withUnsafeBufferPointer { bp in
                invoke(blackPtr: bp.baseAddress, jpgPtr: nil, jpgSize: 0)
            }
        case let (.none, .some(jpg)):
            rc = jpg.withUnsafeBytes { jp in
                invoke(blackPtr: nil, jpgPtr: jp.bindMemory(to: UInt8.self).baseAddress, jpgSize: jpg.count)
            }
        case (.none, .none):
            rc = invoke(blackPtr: nil, jpgPtr: nil, jpgSize: 0)
        }

        if rc == 2 {
            throw Error(message: "built without Adobe DNG SDK")
        }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw Error(message: msg.isEmpty ? "failed to write merged CFA DNG" : msg)
        }
        guard let ptr = outPtr, outSize > 0 else {
            throw Error(message: "merged CFA DNG output was empty")
        }
        defer { rb_dng_free(ptr) }
        return Data(bytes: ptr, count: outSize)
    }

    /** Convenience overload accepting an owned `[UInt16]` pixel array. */
    public static func writeMergedCfa(
        referenceDng: Data,
        pixels: [UInt16],
        width: Int,
        height: Int,
        black: [Float]? = nil,
        white: Float = 0,
        extraBaselineEv: Float = 0,
        effectiveFrames: Float = 1,
        previewJpeg: Data? = nil
    ) throws -> Data {
        guard pixels.count >= width * height else {
            throw Error(message: "pixel buffer smaller than width * height")
        }
        return try pixels.withUnsafeBufferPointer { buf in
            try writeMergedCfa(
                referenceDng: referenceDng,
                pixels: buf.baseAddress!,
                width: width,
                height: height,
                black: black,
                white: white,
                extraBaselineEv: extraBaselineEv,
                effectiveFrames: effectiveFrames,
                previewJpeg: previewJpeg
            )
        }
    }
}
