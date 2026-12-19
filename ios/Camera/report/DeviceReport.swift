import AVFoundation
import CoreImage
import Foundation
import Metal
import UIKit
import VideoToolbox

/**
 * The device report in the tuning zip (TuningData): what tuning RawBoy Camera to an iPhone needs to know about it, as
 * text, in a fixed order with plain numbers (`format: 1`). Port of the idea of Android's `report/DeviceReport.kt`
 * (Camera2's keys have no iOS counterpart, so the fields differ): the model identifier, iOS, memory and GPU; every
 * camera with its formats (size, frame rates, ISO and shutter ranges, field of view, photo sizes); and what the app
 * has learned on the phone (preview scales, noise scales, the viewfinder's quality level). No serial numbers, accounts
 * or locations.
 */
enum DeviceReport {
    /** The hardware model, e.g. "iPhone12,1" (iPhone 11); the Simulator reports the model it simulates. */
    static let modelIdentifier: String = {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()

    /** What the view model knows at the moment of sharing. */
    struct Learned {
        var previewScales: [String: Float]
        var noiseScales: [String: NoiseSelfTuning.Entry]
        var viewfinderQuality: String
        var viewfinderGpuMs: Double
        /** CameraController.outputReport: the photo output's raw formats for the current lens. */
        var output: [String]
    }

    @MainActor
    static func render(_ learned: Learned) -> String {
        var out: [String] = ["format: 1"]
        func line(_ key: String, _ value: Any) { out.append("\(key): \(value)") }
        let bundle = Bundle.main.infoDictionary ?? [:]
        line("model", modelIdentifier)
        line("app", "\(bundle["CFBundleShortVersionString"] ?? "?") (\(bundle["CFBundleVersion"] ?? "?"))")
        line("ios", UIDevice.current.systemVersion)
        let p = ProcessInfo.processInfo
        line("memory", String(format: "%.1f GB", Double(p.physicalMemory) / 1_073_741_824))
        line("cores", "\(p.processorCount) (\(p.activeProcessorCount) active)")
        line("thermal", thermal(p.thermalState))
        line("lowPower", p.isLowPowerModeEnabled)
        if let screen = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.screen }).first {
            line("screen", "\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) @\(screen.nativeScale)x, \(screen.maximumFramesPerSecond) Hz")
        }
        if let gpu = MTLCreateSystemDefaultDevice() {
            let families: [(String, MTLGPUFamily)] = [("apple4", .apple4), ("apple5", .apple5), ("apple6", .apple6),
                                                      ("apple7", .apple7), ("apple8", .apple8), ("apple9", .apple9)]
            line("gpu", gpu.name)
            line("gpuFamilies", families.filter { gpu.supportsFamily($0.1) }.map(\.0).joined(separator: " "))
            line("gpuWorkingSet", String(format: "%.0f MB", Double(gpu.recommendedMaxWorkingSetSize) / 1_048_576))
        }
        let ciRaw = probeCiRawDecoderVersions()
        line("ciRawMaxDecoderVersion", ciRaw.maxVersion)
        line("ciRawDecoderVersions", ciRaw.allVersions)
        #if targetEnvironment(simulator)
        // The SDK hides VTMotionBlurConfiguration on the Simulator.
        line("vtMotionBlurSupported", "unavailable (Simulator)")
        #else
        if #available(iOS 26.0, *) {
            line("vtMotionBlurSupported", VTMotionBlurConfiguration.isSupported)
        } else {
            line("vtMotionBlurSupported", "unavailable (<iOS 26)")
        }
        #endif
        line("viewfinderQuality", learned.viewfinderQuality)
        line("viewfinderGpu", String(format: "%.1f ms/frame", learned.viewfinderGpuMs))
        line("previewScales", learned.previewScales.sorted { $0.key < $1.key }.map { "\($0.key)=\(round3($0.value))" }.joined(separator: " "))
        line("noiseScales", learned.noiseScales.sorted { $0.key < $1.key }.map { "\($0.key)=\(round3($0.value.scale))/\($0.value.shots)" }
            .joined(separator: " "))
        line("noiseSelfTuned", NoiseSelfTuning.applies(model: modelIdentifier, proRaw: false) ? "bayer" : "no (tuned phone)")
        out.append(contentsOf: learned.output)
        out.append("")
        out.append(contentsOf: cameras())
        return out.joined(separator: "\n") + "\n"
    }

    /** Queries Core Image's supported `CIRAWFilter` decoder versions against a minimal in-memory Bayer DNG. */
    private static func probeCiRawDecoderVersions() -> (maxVersion: String, allVersions: String) {
        let probeDng = minimalBayerDngForProbe()
        guard let filter = CIRAWFilter(imageData: probeDng, identifierHint: "com.adobe.raw-image") else {
            return ("unknown", "unavailable")
        }
        let sorted = filter.supportedDecoderVersions.map(\.rawValue).sorted { a, b in
            let na = Int(a.prefix { $0.isNumber }) ?? 0
            let nb = Int(b.prefix { $0.isNumber }) ?? 0
            return na != nb ? na < nb : a < b
        }
        guard !sorted.isEmpty else { return ("none", "none") }
        return (sorted.last ?? "none", sorted.joined(separator: ", "))
    }

    /** Minimal 16x16 uncompressed 16-bit RGGB Bayer DNG for runtime `CIRAWFilter` capability probing. */
    private static func minimalBayerDngForProbe() -> Data {
        let w: UInt32 = 16
        let h: UInt32 = 16
        let pixelBytes = Int(w * h) * 2

        struct Entry {
            let tag: UInt16
            let type: UInt16
            let count: UInt32
            let payload: Data
        }

        func le16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
        func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        func leS32(_ v: Int32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        func ascii(_ s: String) -> Data { Data((s + "\0").utf8) }
        func rationals(_ pairs: [(UInt32, UInt32)]) -> Data {
            var d = Data()
            for (n, den) in pairs { d.append(le32(n)); d.append(le32(den)) }
            return d
        }
        func srationals(_ pairs: [(Int32, Int32)]) -> Data {
            var d = Data()
            for (n, den) in pairs { d.append(leS32(n)); d.append(leS32(den)) }
            return d
        }

        let make = ascii("RawBoy")
        let model = ascii("Probe")
        let uniqueModel = ascii("RawBoy Probe")
        let identity = srationals([(1, 1), (0, 1), (0, 1), (0, 1), (1, 1), (0, 1), (0, 1), (0, 1), (1, 1)])
        let neutral = rationals([(1, 1), (1, 1), (1, 1)])

        // Placeholders for StripOffsets (tag 273) resolved once header + IFD + extra data size is known.
        var entries: [Entry] = [
            Entry(tag: 254, type: 4, count: 1, payload: le32(0)),                         // NewSubfileType
            Entry(tag: 256, type: 4, count: 1, payload: le32(w)),                         // ImageWidth
            Entry(tag: 257, type: 4, count: 1, payload: le32(h)),                         // ImageLength
            Entry(tag: 258, type: 3, count: 1, payload: le16(16)),                        // BitsPerSample
            Entry(tag: 259, type: 3, count: 1, payload: le16(1)),                         // Compression = none
            Entry(tag: 262, type: 3, count: 1, payload: le16(32803)),                     // Photometric = CFA
            Entry(tag: 271, type: 2, count: UInt32(make.count), payload: make),           // Make
            Entry(tag: 272, type: 2, count: UInt32(model.count), payload: model),         // Model
            Entry(tag: 273, type: 4, count: 1, payload: le32(0)),                         // StripOffsets (patched)
            Entry(tag: 274, type: 3, count: 1, payload: le16(1)),                         // Orientation
            Entry(tag: 277, type: 3, count: 1, payload: le16(1)),                         // SamplesPerPixel
            Entry(tag: 278, type: 4, count: 1, payload: le32(h)),                         // RowsPerStrip
            Entry(tag: 279, type: 4, count: 1, payload: le32(UInt32(pixelBytes))),        // StripByteCounts
            Entry(tag: 284, type: 3, count: 1, payload: le16(1)),                         // PlanarConfiguration
            Entry(tag: 33421, type: 3, count: 2, payload: le16(2) + le16(2)),             // CFARepeatPatternDim
            Entry(tag: 33422, type: 1, count: 4, payload: Data([0, 1, 1, 2])),            // CFAPattern (RGGB)
            Entry(tag: 50706, type: 1, count: 4, payload: Data([1, 4, 0, 0])),            // DNGVersion 1.4.0.0
            Entry(tag: 50707, type: 1, count: 4, payload: Data([1, 4, 0, 0])),            // DNGBackwardVersion
            Entry(tag: 50708, type: 2, count: UInt32(uniqueModel.count), payload: uniqueModel),
            Entry(tag: 50714, type: 4, count: 1, payload: le32(0)),                       // BlackLevel
            Entry(tag: 50717, type: 4, count: 1, payload: le32(65535)),                   // WhiteLevel
            Entry(tag: 50721, type: 10, count: 9, payload: identity),                     // ColorMatrix1
            Entry(tag: 50728, type: 5, count: 3, payload: neutral),                       // AsShotNeutral
            Entry(tag: 50778, type: 3, count: 1, payload: le16(21)),                      // CalibrationIlluminant1 D65
        ]

        let ifdStart = 8
        let ifdSize = 2 + entries.count * 12 + 4
        var extra = Data()
        var extraOffsets: [Int: UInt32] = [:]
        for (i, e) in entries.enumerated() where e.payload.count > 4 {
            while extra.count % 4 != 0 { extra.append(0) }
            extraOffsets[i] = UInt32(ifdStart + ifdSize + extra.count)
            extra.append(e.payload)
        }
        while extra.count % 4 != 0 { extra.append(0) }
        let stripOffset = UInt32(ifdStart + ifdSize + extra.count)
        if let idx = entries.firstIndex(where: { $0.tag == 273 }) {
            entries[idx] = Entry(tag: 273, type: 4, count: 1, payload: le32(stripOffset))
        }

        var out = Data()
        out.append(contentsOf: [0x49, 0x49])  // "II" little-endian
        out.append(le16(42))
        out.append(le32(UInt32(ifdStart)))
        out.append(le16(UInt16(entries.count)))
        for (i, e) in entries.enumerated() {
            out.append(le16(e.tag))
            out.append(le16(e.type))
            out.append(le32(e.count))
            if e.payload.count <= 4 {
                out.append(e.payload)
                if e.payload.count < 4 { out.append(Data(count: 4 - e.payload.count)) }
            } else {
                out.append(le32(extraOffsets[i]!))
            }
        }
        out.append(le32(0))  // next IFD offset
        out.append(extra)
        out.append(Data(count: pixelBytes))
        return out
    }

    /** Every camera the phone lists, physical and virtual, with its formats. */
    static func cameras() -> [String] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInDualCamera,
            .builtInDualWideCamera, .builtInTripleCamera, .builtInTrueDepthCamera,
        ]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        var out: [String] = []
        for d in devices {
            let side = d.position == .front ? "front" : d.position == .back ? "back" : "other"
            out.append("camera \(side) \(d.deviceType.rawValue.replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "")) \"\(d.localizedName)\"")
            out.append("  aperture f/\(d.lensAperture), minFocus \(d.minimumFocusDistance) mm, flash \(d.hasFlash), virtual \(d.isVirtualDevice)")
            if d.isVirtualDevice {
                out.append("  lenses " + d.constituentDevices.map { $0.deviceType.rawValue.replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "") }
                    .joined(separator: " ") + ", switch at zoom \(d.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue))")
            }
            var seen = Set<String>()
            for f in d.formats {
                let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                let sub = fourcc(CMFormatDescriptionGetMediaSubType(f.formatDescription))
                let fps = f.videoSupportedFrameRateRanges.map { "\(Int($0.minFrameRate))-\(Int($0.maxFrameRate))" }.joined(separator: ",")
                let photos = f.supportedMaxPhotoDimensions.map { "\($0.width)x\($0.height)" }.joined(separator: ",")
                let text = "  format \(dims.width)x\(dims.height) \(sub) fps \(fps) iso \(Int(f.minISO))-\(Int(f.maxISO)) "
                    + "shutter \(seconds(f.minExposureDuration))-\(seconds(f.maxExposureDuration)) fov \(round3(f.videoFieldOfView)) "
                    + "binned \(f.isVideoBinned) hdr \(f.isVideoHDRSupported) photo \(photos)"
                if seen.insert(text).inserted { out.append(text) }
            }
        }
        return out
    }

    private static func seconds(_ t: CMTime) -> String {
        let s = CMTimeGetSeconds(t)
        guard s.isFinite, s > 0 else { return "?" }
        return s >= 1 ? String(format: "%.1fs", s) : "1/\(Int((1 / s).rounded()))"
    }

    static func fourcc(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let text = String(decoding: bytes, as: UTF8.self)
        return bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) ? text : String(code)
    }

    private static func round3(_ v: Float) -> String { String(format: "%.3f", v) }

    static func thermal(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
