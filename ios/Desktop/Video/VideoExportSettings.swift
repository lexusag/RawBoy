import Foundation

/** The encoders the prototype offers (VideoToolbox through AVAssetWriter). */
enum VideoCodecChoice: String, Codable, CaseIterable, Sendable {
    case h264, hevc, proRes422HQ

    var label: String {
        switch self {
        case .h264: "H.264 (MP4)"
        case .hevc: "HEVC (MP4)"
        case .proRes422HQ: "ProRes 422 HQ (MOV)"
        }
    }

    var fileExtension: String { self == .proRes422HQ ? "mov" : "mp4" }
    /** ProRes has no bitrate setting: its size follows the picture. */
    var hasRateControl: Bool { self != .proRes422HQ }
    /** Bits per pixel per frame below which the picture visibly falls apart (rough, for the warning only). */
    var minimumBitsPerPixel: Double { self == .hevc ? 0.04 : 0.06 }
}

/** How the encoder spends bits: a quality, an average bitrate, or the bitrate that makes the file a given size. */
enum VideoRateMode: String, Codable, CaseIterable, Sendable {
    case quality, bitrate, fileSize

    var label: String {
        switch self {
        case .quality: "Quality"
        case .bitrate: "Bitrate"
        case .fileSize: "File size"
        }
    }
}

/** The export sheet's choices; kept between exports. */
struct VideoExportSettings: Codable, Equatable, Sendable {
    var codec: VideoCodecChoice = .hevc
    var rateMode: VideoRateMode = .quality
    /** 0..1 (VideoToolbox's quality). */
    var quality: Double = 0.75
    var bitrateMbps: Double = 20
    var targetMB: Double = 100
    var audioKbps: Double = 192

    var audioBitsPerSecond: Double { audioKbps * 1000 }
}

/** The arithmetic behind the export sheet's numbers (pure, tested). */
enum VideoExportMath {
    /** Share of a file taken by the container (MP4 boxes, sample tables), kept out of a size target's video budget. */
    static let containerOverhead = 0.02

    /**
     * Video bits per second that make a [duration]-second file [targetBytes] long with [audioBitsPerSecond] of sound:
     * (size × 8 × (1 − overhead) − audio × duration) / duration; 0 when the sound alone fills it.
     */
    static func videoBitrate(targetBytes: Double, duration: Double, audioBitsPerSecond: Double) -> Double {
        guard duration > 0 else { return 0 }
        let budget = targetBytes * 8 * (1 - containerOverhead) - audioBitsPerSecond * duration
        return max(0, budget / duration)
    }

    /** The file size the bitrates give, overhead included. */
    static func estimatedBytes(videoBitsPerSecond: Double, audioBitsPerSecond: Double, duration: Double) -> Double {
        (videoBitsPerSecond + audioBitsPerSecond) * duration / 8 / (1 - containerOverhead)
    }

    /** A bitrate under which the picture breaks up visibly, for the sheet's warning. */
    static func minimumSensibleBitrate(width: Int, height: Int, fps: Int, codec: VideoCodecChoice) -> Double {
        Double(width * height * fps) * codec.minimumBitsPerPixel
    }

    /**
     * The average video bitrate the encoder is asked for, or nil when it runs on quality (Quality mode, ProRes).
     * [duration] in seconds.
     */
    static func videoBitrate(_ s: VideoExportSettings, duration: Double) -> Double? {
        guard s.codec.hasRateControl else { return nil }
        switch s.rateMode {
        case .quality: return nil
        case .bitrate: return max(0.1, s.bitrateMbps) * 1_000_000
        case .fileSize:
            return videoBitrate(targetBytes: s.targetMB * 1_000_000, duration: duration, audioBitsPerSecond: s.audioBitsPerSecond)
        }
    }

    /**
     * A stand-in bitrate for Quality mode where the encoder takes no quality setting: from about 0.05 (quality 0) to
     * 0.25 (quality 1) bits per pixel per frame.
     */
    static func bitrateForQuality(_ quality: Double, width: Int, height: Int, fps: Int) -> Double {
        let q = min(max(quality, 0), 1)
        return Double(width * height * fps) * (0.05 + 0.2 * q)
    }
}
