import AVFoundation
import Foundation
import Metal
import UIKit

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

    private static func thermal(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
