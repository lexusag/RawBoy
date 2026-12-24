import Foundation

/** The encoders offered (VideoToolbox through AVAssetWriter). */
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

/** The export sheet's choices; kept between exports. Missing keys decode as the defaults. */
struct VideoExportSettings: Codable, Equatable, Sendable {
    var codec: VideoCodecChoice = .hevc
    var rateMode: VideoRateMode = .quality
    /** 0..1 (VideoToolbox's quality). */
    var quality: Double = 0.75
    var bitrateMbps: Double = 20
    var targetMB: Double = 100
    var audioKbps: Double = 192
    /** Bitrate and file size modes: let the encoder look at the video more than once (better quality for the bits). */
    var multiPass = false
    /** 10 bits a channel where the codec has them: a sky or a wall keeps its steps apart. H.264 has 8 only. */
    var tenBit = true

    var writesTenBit: Bool { codec != .h264 && (tenBit || codec == .proRes422HQ) }
    var audioBitsPerSecond: Double { audioKbps * 1000 }

    init() {}

    init(codec: VideoCodecChoice, rateMode: VideoRateMode, quality: Double = 0.75, bitrateMbps: Double = 20,
         targetMB: Double = 100, audioKbps: Double = 192, multiPass: Bool = false, tenBit: Bool = true) {
        self.codec = codec
        self.rateMode = rateMode
        self.quality = quality
        self.bitrateMbps = bitrateMbps
        self.targetMB = targetMB
        self.audioKbps = audioKbps
        self.multiPass = multiPass
        self.tenBit = tenBit
    }

    private enum CodingKeys: String, CodingKey { case codec, rateMode, quality, bitrateMbps, targetMB, audioKbps, multiPass, tenBit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codec = (try? c.decodeIfPresent(VideoCodecChoice.self, forKey: .codec)) ?? .hevc
        rateMode = (try? c.decodeIfPresent(VideoRateMode.self, forKey: .rateMode)) ?? .quality
        quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? 0.75
        bitrateMbps = try c.decodeIfPresent(Double.self, forKey: .bitrateMbps) ?? 20
        targetMB = try c.decodeIfPresent(Double.self, forKey: .targetMB) ?? 100
        audioKbps = try c.decodeIfPresent(Double.self, forKey: .audioKbps) ?? 192
        multiPass = try c.decodeIfPresent(Bool.self, forKey: .multiPass) ?? false
        tenBit = c.value(.tenBit, true)
    }
}

/** A named set of export settings: the built-in ones, and the person's own (kept in the preferences). */
struct VideoExportPreset: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var settings: VideoExportSettings
    var id: String { name }

    static let builtIn: [VideoExportPreset] = [
        VideoExportPreset(name: "High quality (HEVC)", settings: VideoExportSettings(codec: .hevc, rateMode: .quality, quality: 0.8)),
        VideoExportPreset(name: "Web upload, 1080p (H.264 12 Mbit/s, 2 passes)",
                          settings: VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 12, audioKbps: 256,
                                                        multiPass: true)),
        VideoExportPreset(name: "Web upload, 720p (H.264 6 Mbit/s, 2 passes)",
                          settings: VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 6, audioKbps: 192,
                                                        multiPass: true)),
        VideoExportPreset(name: "Web upload, 4K (H.264 45 Mbit/s, 2 passes)",
                          settings: VideoExportSettings(codec: .h264, rateMode: .bitrate, bitrateMbps: 45, audioKbps: 320,
                                                        multiPass: true)),
        VideoExportPreset(name: "Messaging, under 25 MB (H.264, 2 passes)",
                          settings: VideoExportSettings(codec: .h264, rateMode: .fileSize, targetMB: 24, audioKbps: 128,
                                                        multiPass: true)),
        VideoExportPreset(name: "Master for editing (ProRes 422 HQ)", settings: VideoExportSettings(codec: .proRes422HQ, rateMode: .quality)),
    ]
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
    static func minimumSensibleBitrate(width: Int, height: Int, fps: Double, codec: VideoCodecChoice) -> Double {
        Double(width * height) * fps * codec.minimumBitsPerPixel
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
    static func bitrateForQuality(_ quality: Double, width: Int, height: Int, fps: Double) -> Double {
        let q = min(max(quality, 0), 1)
        return Double(width * height) * fps * (0.05 + 0.2 * q)
    }

    /**
     * The editor's own second pass for a size target, when the encoder did only one: the video bitrate scaled by how far
     * the first file missed, (target video bits) / (actual video bits). [previous] is the first pass's video bits/s.
     */
    static func correctedBitrate(previous: Double, actualBytes: Double, targetBytes: Double, duration: Double,
                                 audioBitsPerSecond: Double) -> Double {
        guard duration > 0, previous > 0 else { return previous }
        let actualVideo = actualBytes * 8 * (1 - containerOverhead) - audioBitsPerSecond * duration
        let targetVideo = targetBytes * 8 * (1 - containerOverhead) - audioBitsPerSecond * duration
        guard actualVideo > 0, targetVideo > 0 else { return previous }
        return previous * targetVideo / actualVideo
    }
}
