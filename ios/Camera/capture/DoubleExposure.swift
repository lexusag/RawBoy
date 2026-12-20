import Foundation
import RawBoyEngine

/**
 * How DOUBLE mode lays its two shots over each other. Both are 12 MP Bayer raws folded through the long exposure stack
 * (`LongExposureStacker`, never aligned: the two pictures are meant to differ). Android has the same two
 * (`app-camera/.../capture/DoubleExposure.kt`).
 */
enum DoubleExposureBlend: String, CaseIterable, Equatable, Sendable {
    /**
     * The mean of the two raws: each shot gives half the light, as two exposures at -1 EV on one frame of film. Bright
     * parts of either picture show through the other.
     */
    case mix
    /**
     * The brighter of the two at every photosite: a dark silhouette against a bright sky fills with the second picture,
     * and the sky stays as it was.
     */
    case lighten

    /** `LongExposureStacker`'s mode for this blend. */
    var stackMode: LongExposureStacker.Mode { self == .lighten ? .lighten : .average }

    /** The blend's name on the DOUBLE capsule (English; the UI translates it). */
    var titleKey: String {
        switch self {
        case .mix: "Mix"
        case .lighten: "Lighten"
        }
    }

    /** The other blend: the capsule's tap cycles them. */
    var next: DoubleExposureBlend { self == .mix ? .lighten : .mix }

    /** Frames the result is worth for noise (as a merge's effective frames): the mean of two halves the noise's variance. */
    var effectiveFrames: Float { self == .lighten ? 1 : 2 }

    /** A stored name back to the blend; `.mix` for none or an unknown one. */
    static func of(_ raw: String?) -> DoubleExposureBlend { raw.flatMap(DoubleExposureBlend.init(rawValue:)) ?? .mix }
}

/** DOUBLE mode's first shot, held until the second: its DNG and what the saved photo needs from it. */
struct DoubleExposureFirst: Sendable {
    /** The first shot's Bayer DNG; the merged photo keeps its metadata (white balance, lens, orientation, GPS). */
    let dng: Data
    /** The lens it was taken with (`DoubleExposure.lensId`): the second must come from the same one. */
    let lens: String
    /** The phone's rotation at the first shot: the second is taken with it, so the photo is turned as composed first. */
    let deviceDegrees: Int
    let iso: Float
    let exposureSeconds: Float
    let compensationEv: Float
}

enum DoubleExposure {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /** Which lens a shot came from, for telling whether two shots can be laid over each other. */
    static func lensId(front: Bool, lens: String) -> String { "\(front ? "F" : "B")/\(lens)" }

    /**
     * Lays [second]'s Bayer raw over [first]'s as [blend] says and returns one DNG with [first]'s metadata. Both must be
     * 16-bit single-plane CFA DNGs of the same size (the same lens); a different size throws.
     */
    static func merge(first: Data, second: Data, blend: DoubleExposureBlend) throws -> Data {
        let a = try MergedDngWriter.extractStage1(from: first)
        let b = try MergedDngWriter.extractStage1(from: second)
        guard a.width == b.width, a.height == b.height else {
            throw Failure(message: "the second shot is from another lens")
        }
        guard let stack = LongExposureStacker(width: a.width, height: a.height, mode: blend.stackMode) else {
            throw Failure(message: "failed to create the stack")
        }
        defer { stack.close() }
        _ = stack.addFrame(samples: a.pixels)
        _ = stack.addFrame(samples: b.pixels)
        guard let pixels = stack.finishPointer() else { throw Failure(message: "nothing stacked") }
        return try MergedDngWriter.writeMergedCfa(
            referenceDng: first,
            pixels: pixels,
            width: a.width,
            height: a.height,
            effectiveFrames: blend.effectiveFrames
        )
    }
}
