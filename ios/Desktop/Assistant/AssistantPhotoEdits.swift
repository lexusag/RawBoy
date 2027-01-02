import Foundation
import RawBoyEngine

/**
 * Pure photo edit validation, execution, protected-field verification, `photo_state` serialization and
 * `photo_catalog` formatting for RawBoy Desktop's MCP assistant.
 *
 * Kept independent of `EditorViewModel` / UI so it can be reused directly for non-open photos (batch/Browse).
 */
enum AssistantPhotoEdits {
    static let maxCatalogListEntries = 40

    /** Preset groups allowed by `photo_edit`'s `preset` operation. */
    static let allowedPresetGroups: Set<PresetGroup> = [
        .light, .whiteBalance, .curves, .color, .detail, .denoise, .lut, .lens,
    ]

    /** Preset groups explicitly omitted by `photo_edit`'s `preset` operation and named in the answer. */
    static let omittedPresetGroups: Set<PresetGroup> = [
        .masks, .retouch, .healing, .leaks,
    ]

    /** Depth-blur fields inside `PresetGroup.detail` that are on the protected list and always stripped from presets. */
    static let strippedDetailPresetFields: Set<String> = [
        "depthBlur", "depthFocus", "depthFalloff", "depthEdge",
    ]

    /**
     * Explicit list of EVERY `DevelopParams` stored property that ANY `photo_edit` operation may change.
     * Any field NOT in this set (including any new field added to `DevelopParams` in the future) is protected
     * by `verifyProtectedUnchanged` until explicitly classified.
     */
    static let changeableDevelopFields: Set<String> = [
        // Whitelisted `set` settings (Light, Film, Curves, Colour, Primaries, Detail, Effects, LUT, Vignette)
        "toneMapper",
        "exposure", "contrast", "lumaContrast", "highlights", "shadows", "whites", "blacks",
        "temperature", "tint", "saturation",
        "redHue", "redPurity", "greenHue", "greenPurity", "blueHue", "bluePurity", "tintHue", "tintPurity",
        "bwFilter", "channelOrder",
        "curves",
        "denoise", "colorDenoise", "sharpening", "localContrast", "highpassContrast",
        "grain", "grainSize", "grainRoughness", "grainColor",
        "bloom", "anamorphic", "anamorphicColor", "anamorphicGhosts",
        "film", "filmAmount", "filmGrain", "halation",
        "lut", "lutAmount",
        "vignetteAmount", "vignetteMidpoint",
        // Geometry operations (`crop`, `rotate`, `flip`, `straighten`)
        "rotation", "flipHorizontal", "flipVertical", "straighten",
        "cropLeft", "cropTop", "cropRight", "cropBottom",
        // Transformed only when `rotate`/`flip` runs through `CropMath` (guarded separately when no rotate/flip ran)
        "perspectiveVertical", "perspectiveHorizontal",
        // Applied only via a user's saved `.lens` / `.denoise` preset (never directly via `set`)
        "aiDenoise",
        "lensProfile", "lensDistortion", "lensAnamorphic",
        "lensFisheye", "lensFisheyeFov", "lensFisheyeAuto", "lensFisheyeCircle", "lensFisheyeX", "lensFisheyeY",
        "lensCrop", "caRed", "caBlue",
    ]

    /**
     * Explicit list of EVERY `DevelopParams` stored property that NO `photo_edit` operation (and no `photo_undo`)
     * may ever change. A unit test asserts `changeableDevelopFields` and `protectedDevelopFields` are disjoint
     * and partition every stored property of `DevelopParams`.
     */
    static let protectedDevelopFields: Set<String> = [
        "censor",
        "healSpots",
        "blemishRemoval", "bumpRemoval",
        "masks",
        "skinRetouch", "portraitRetouch",
        "retouchBlemishes", "retouchSkinEven", "retouchRedness", "retouchUnderEye", "retouchLines", "retouchShine",
        "faces",
        "leaks", "filmLeaks",
        "flares",
        "fx",
        "imprint",
        "depthBlur", "depthFocus", "depthFalloff", "depthEdge",
        "disabledSections",
        "scale",
        "monoFx", "filmHalo", "extremeHalation", "tone", "finish", "colorEdits", "lookPick",
        "displaySource", "clipLevel", "wideColor", "wideFilm", "labSaturation",
    ]

    /**
     * Pure safety guard: verifies that every field outside `changeableDevelopFields` (and perspective unless
     * `allowPerspectiveTransform` is true) is identical between `before` and `after`.
     * Uses both strongly typed equality checks and `Mirror` reflection so any newly added `DevelopParams`
     * property is protected automatically until explicitly classified.
     */
    static func verifyProtectedUnchanged(
        before: DevelopParams,
        after: DevelopParams,
        allowPerspectiveTransform: Bool
    ) throws {
        var violated: [String] = []
        if before.censor != after.censor { violated.append("censor") }
        if before.healSpots != after.healSpots { violated.append("healSpots") }
        if before.blemishRemoval != after.blemishRemoval { violated.append("blemishRemoval") }
        if before.bumpRemoval != after.bumpRemoval { violated.append("bumpRemoval") }
        if before.masks != after.masks { violated.append("masks") }
        if before.skinRetouch != after.skinRetouch { violated.append("skinRetouch") }
        if before.portraitRetouch != after.portraitRetouch { violated.append("portraitRetouch") }
        if before.retouchBlemishes != after.retouchBlemishes { violated.append("retouchBlemishes") }
        if before.retouchSkinEven != after.retouchSkinEven { violated.append("retouchSkinEven") }
        if before.retouchRedness != after.retouchRedness { violated.append("retouchRedness") }
        if before.retouchUnderEye != after.retouchUnderEye { violated.append("retouchUnderEye") }
        if before.retouchLines != after.retouchLines { violated.append("retouchLines") }
        if before.retouchShine != after.retouchShine { violated.append("retouchShine") }
        if before.faces != after.faces { violated.append("faces") }
        if before.leaks != after.leaks { violated.append("leaks") }
        if before.filmLeaks != after.filmLeaks { violated.append("filmLeaks") }
        if before.flares != after.flares { violated.append("flares") }
        if before.fx != after.fx { violated.append("fx") }
        if before.imprint != after.imprint { violated.append("imprint") }
        if before.depthBlur != after.depthBlur { violated.append("depthBlur") }
        if before.depthFocus != after.depthFocus { violated.append("depthFocus") }
        if before.depthFalloff != after.depthFalloff { violated.append("depthFalloff") }
        if before.depthEdge != after.depthEdge { violated.append("depthEdge") }
        if before.disabledSections != after.disabledSections { violated.append("disabledSections") }
        if before.scale != after.scale { violated.append("scale") }
        if before.monoFx != after.monoFx { violated.append("monoFx") }
        if before.filmHalo != after.filmHalo { violated.append("filmHalo") }
        if before.extremeHalation != after.extremeHalation { violated.append("extremeHalation") }
        if before.tone != after.tone { violated.append("tone") }
        if before.finish != after.finish { violated.append("finish") }
        if before.colorEdits != after.colorEdits { violated.append("colorEdits") }
        if before.lookPick != after.lookPick { violated.append("lookPick") }
        if before.displaySource != after.displaySource { violated.append("displaySource") }
        if before.clipLevel != after.clipLevel { violated.append("clipLevel") }
        if before.wideColor != after.wideColor { violated.append("wideColor") }
        if before.wideFilm != after.wideFilm { violated.append("wideFilm") }
        if before.labSaturation != after.labSaturation { violated.append("labSaturation") }

        if !allowPerspectiveTransform {
            if before.perspectiveVertical != after.perspectiveVertical { violated.append("perspectiveVertical") }
            if before.perspectiveHorizontal != after.perspectiveHorizontal { violated.append("perspectiveHorizontal") }
        }

        // Reflection sweep: catches ANY newly added DevelopParams field in neither list. The known protected ones were compared
        // above; describing them again would write out every brush stroke of the photo as text.
        let beforeMap = Dictionary(uniqueKeysWithValues: Mirror(reflecting: before).children.compactMap { child -> (String, Any)? in
            guard let label = child.label else { return nil }
            return (label, child.value)
        })
        let afterMap = Dictionary(uniqueKeysWithValues: Mirror(reflecting: after).children.compactMap { child -> (String, Any)? in
            guard let label = child.label else { return nil }
            return (label, child.value)
        })
        for (name, bVal) in beforeMap where !changeableDevelopFields.contains(name) && !protectedDevelopFields.contains(name) {
            guard let aVal = afterMap[name] else {
                violated.append(name)
                continue
            }
            if String(reflecting: bVal) != String(reflecting: aVal) {
                violated.append(name)
            }
        }

        if !violated.isEmpty {
            let names = violated.sorted().joined(separator: ", ")
            throw AssistantError(
                code: .not_allowed,
                message: "Refused: protected photo fields cannot be changed by Claude (\(names))."
            )
        }
    }

    // MARK: - CropAspect mapping

    static func cropAspectKey(_ aspect: CropAspect) -> String {
        switch aspect {
        case .free: "free"
        case .original: "original"
        case .square: "1:1"
        case .r5x4: "5:4"
        case .r4x3: "4:3"
        case .r3x2: "3:2"
        case .r16x9: "16:9"
        case .r2x1: "2:1"
        case .r239x1: "2.39:1"
        }
    }

    static func cropAspect(forKey key: String) -> CropAspect? {
        CropAspect.allCases.first { cropAspectKey($0) == key }
    }

    // MARK: - Parsed operations

    enum ParsedOp: Sendable {
        case set(values: [String: AssistantJSON], by: [String: Double])
        case auto
        case whiteBalanceAuto(rect: CropRect)
        case reset
        case cropRect(CropRect)
        case cropAspect(aspect: CropAspect, portrait: Bool?)
        case cropReset
        case rotate(quarterTurns: Int)
        case flip(vertical: Bool)
        case straighten(degrees: Double?, by: Double?)
        case preset(id: String)
    }

    struct ExecutionContext: Sendable {
        var defaults: DevelopParams
        var imageWidth: Int
        var imageHeight: Int
        var presets: [Preset]
        var autoDevelop: DevelopParams?
        var solveAutoWB: (@Sendable (DevelopParams, CropRect) -> WhitePicker.Pick?)?
    }

    struct ExecutionResult: Sendable {
        var params: DevelopParams
        var autoDenoiseOverride: Bool?
        var allowPerspectiveTransform: Bool
        var warnings: [String]
        var omittedPresetGroups: [String]
        var lutsToVerify: [String]
        var filmsToVerify: [String]
    }

    static let defaultAutoWBRect = CropRect(0.15, 0.15, 0.85, 0.85)

    // MARK: - Strict parsing of `operations`

    static func parseOperations(_ rawOps: [AssistantJSON]) throws -> [ParsedOp] {
        guard !rawOps.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'operations' must contain at least one operation.")
        }
        guard rawOps.count <= AssistantPhotoSchema.maxPhotoOperations else {
            throw AssistantError(
                code: .invalid,
                message: "Too many operations (\(rawOps.count)); at most \(AssistantPhotoSchema.maxPhotoOperations) per call."
            )
        }
        var parsed: [ParsedOp] = []
        parsed.reserveCapacity(rawOps.count)
        for (idx, item) in rawOps.enumerated() {
            parsed.append(try parseOperation(item, index: idx))
        }
        return parsed
    }

    private static func opError(_ index: Int, _ message: String, allowed: [String]? = nil) -> AssistantError {
        AssistantError(code: .invalid, message: "operations[\(index)]: \(message)", allowed: allowed)
    }

    private static func parseOperation(_ item: AssistantJSON, index: Int) throws -> ParsedOp {
        guard let obj = item.objectValue else {
            throw opError(index, "Operation must be a JSON object.")
        }
        let knownOps = AssistantPhotoSchema.editOperationFields.keys.sorted()
        guard let opName = obj["op"]?.stringValue else {
            throw opError(index, "Missing string field 'op'.", allowed: knownOps)
        }
        guard let allowedFields = AssistantPhotoSchema.editOperationFields[opName] else {
            throw opError(index, "Unknown operation '\(opName)'.", allowed: knownOps)
        }
        let allowedSet = Set(allowedFields)
        for key in obj.keys.sorted() where !allowedSet.contains(key) {
            throw opError(index, "Unknown field '\(key)' for '\(opName)'.", allowed: allowedFields)
        }

        switch opName {
        case "set":
            var values: [String: AssistantJSON] = [:]
            var by: [String: Double] = [:]
            if let rawValues = obj["values"], rawValues != .null {
                guard let map = rawValues.objectValue else {
                    throw opError(index, "'values' must be an object of setting names to values.")
                }
                for key in map.keys.sorted() {
                    guard let spec = AssistantPhotoSchema.settingsByName[key] else {
                        throw opError(
                            index,
                            "Setting '\(key)' is not on the whitelist and cannot be changed.",
                            allowed: AssistantPhotoSchema.settingNames
                        )
                    }
                    try validateAbsoluteValue(map[key]!, for: spec, index: index)
                    values[key] = map[key]!
                }
            }
            if let rawBy = obj["by"], rawBy != .null {
                guard let map = rawBy.objectValue else {
                    throw opError(index, "'by' must be an object of numeric setting names to relative deltas.")
                }
                for key in map.keys.sorted() {
                    guard let spec = AssistantPhotoSchema.settingsByName[key] else {
                        throw opError(
                            index,
                            "Setting '\(key)' is not on the whitelist and cannot be changed.",
                            allowed: AssistantPhotoSchema.relativeSettingNames
                        )
                    }
                    guard spec.supportsRelative else {
                        throw opError(
                            index,
                            "Setting '\(key)' does not support relative 'by' changes; use 'values'.",
                            allowed: AssistantPhotoSchema.relativeSettingNames
                        )
                    }
                    guard let delta = map[key]?.doubleValue, delta.isFinite else {
                        throw opError(index, "'by.\(key)' must be a finite number.")
                    }
                    if values[key] != nil {
                        throw opError(index, "Setting '\(key)' cannot appear in both 'values' and 'by' in the same 'set' operation.")
                    }
                    by[key] = delta
                }
            }
            if values.isEmpty && by.isEmpty {
                throw opError(index, "'set' requires a non-empty 'values' and/or 'by' object.")
            }
            return .set(values: values, by: by)

        case "auto":
            return .auto

        case "white_balance_auto":
            if let rawRect = obj["rect"], rawRect != .null {
                let rect = try parseRect(rawRect, field: "rect", index: index)
                return .whiteBalanceAuto(rect: rect)
            }
            return .whiteBalanceAuto(rect: defaultAutoWBRect)

        case "reset":
            return .reset

        case "crop":
            let hasRect = obj["rect"] != nil && obj["rect"] != .null
            let hasAspect = obj["aspect"] != nil && obj["aspect"] != .null
            let hasReset = obj["reset"] != nil && obj["reset"] != .null
            let hasOrientation = obj["orientation"] != nil && obj["orientation"] != .null
            let choiceCount = (hasRect ? 1 : 0) + (hasAspect ? 1 : 0) + (hasReset ? 1 : 0)
            guard choiceCount == 1 else {
                throw opError(index, "'crop' requires exactly one of 'rect', 'aspect' or 'reset'.")
            }
            if hasOrientation && !hasAspect {
                throw opError(index, "'orientation' is only valid with 'aspect'.")
            }
            if hasReset {
                guard obj["reset"]?.boolValue == true else {
                    throw opError(index, "'reset' must be true.")
                }
                return .cropReset
            }
            if hasRect {
                let rect = try parseRect(obj["rect"]!, field: "rect", index: index)
                return .cropRect(rect)
            }
            guard let aspectKey = obj["aspect"]?.stringValue,
                  AssistantPhotoSchema.fixedCropAspects.contains(aspectKey),
                  let aspect = cropAspect(forKey: aspectKey)
            else {
                throw opError(index, "Invalid 'aspect'.", allowed: AssistantPhotoSchema.fixedCropAspects)
            }
            var portrait: Bool?
            if hasOrientation {
                guard let ori = obj["orientation"]?.stringValue, ori == "portrait" || ori == "landscape" else {
                    throw opError(index, "'orientation' must be 'landscape' or 'portrait'.", allowed: ["landscape", "portrait"])
                }
                portrait = (ori == "portrait")
            }
            return .cropAspect(aspect: aspect, portrait: portrait)

        case "rotate":
            guard let q = obj["quarter_turns"]?.intValue, [-3, -2, -1, 1, 2, 3].contains(q) else {
                throw opError(index, "'quarter_turns' must be a non-zero integer in -3..3.", allowed: ["-3", "-2", "-1", "1", "2", "3"])
            }
            return .rotate(quarterTurns: q)

        case "flip":
            guard let dir = obj["direction"]?.stringValue, dir == "horizontal" || dir == "vertical" else {
                throw opError(index, "'direction' must be 'horizontal' or 'vertical'.", allowed: ["horizontal", "vertical"])
            }
            return .flip(vertical: dir == "vertical")

        case "straighten":
            let hasDeg = obj["degrees"] != nil && obj["degrees"] != .null
            let hasBy = obj["by"] != nil && obj["by"] != .null
            guard hasDeg != hasBy else {
                throw opError(index, "'straighten' requires exactly one of 'degrees' or 'by'.")
            }
            if hasDeg {
                guard let d = obj["degrees"]?.doubleValue, d.isFinite else {
                    throw opError(index, "'degrees' must be a finite number.")
                }
                guard d >= AssistantPhotoSchema.minStraighten && d <= AssistantPhotoSchema.maxStraighten else {
                    throw opError(index, "'degrees' (\(d)) is outside allowed range \(AssistantPhotoSchema.minStraighten)...\(AssistantPhotoSchema.maxStraighten).")
                }
                return .straighten(degrees: d, by: nil)
            } else {
                guard let delta = obj["by"]?.doubleValue, delta.isFinite else {
                    throw opError(index, "'by' must be a finite number.")
                }
                return .straighten(degrees: nil, by: delta)
            }

        case "preset":
            guard let id = obj["id"]?.stringValue, !id.isEmpty else {
                throw opError(index, "'preset' requires a non-empty string 'id'.")
            }
            return .preset(id: id)

        default:
            throw opError(index, "Unsupported operation '\(opName)'.", allowed: knownOps)
        }
    }

    static func parseRect(_ raw: AssistantJSON, field: String, index: Int?) throws -> CropRect {
        func fail(_ msg: String) -> AssistantError {
            if let index { return opError(index, msg) }
            return AssistantError(code: .invalid, message: msg)
        }
        guard let arr = raw.arrayValue, arr.count == 4 else {
            throw fail("'\(field)' must be an array of 4 numbers [left, top, right, bottom].")
        }
        var vals: [Double] = []
        vals.reserveCapacity(4)
        for v in arr {
            guard let d = v.doubleValue, d.isFinite else {
                throw fail("'\(field)' entries must be finite numbers.")
            }
            guard d >= 0 && d <= 1 else {
                throw fail("'\(field)' coordinates must be within 0..1 (got \(d)).")
            }
            vals.append(d)
        }
        guard vals[0] < vals[2], vals[1] < vals[3] else {
            throw fail("'\(field)' must satisfy left < right and top < bottom.")
        }
        return CropRect(Float(vals[0]), Float(vals[1]), Float(vals[2]), Float(vals[3]))
    }

    private static func validateAbsoluteValue(
        _ raw: AssistantJSON,
        for spec: AssistantPhotoSchema.SettingSpec,
        index: Int
    ) throws {
        switch spec.kind {
        case .number(let lo, let hi, _, _, _):
            guard let v = raw.doubleValue, v.isFinite else {
                throw opError(index, "'\(spec.name)' must be a finite number.")
            }
            guard v >= lo && v <= hi else {
                throw opError(index, "'\(spec.name)' (\(v)) is outside allowed range \(lo)...\(hi).")
            }
        case .nullableNumber(let lo, let hi, _):
            if raw == .null { return }
            guard let v = raw.doubleValue, v.isFinite else {
                throw opError(index, "'\(spec.name)' must be a finite number or null.")
            }
            guard v >= lo && v <= hi else {
                throw opError(index, "'\(spec.name)' (\(v)) is outside allowed range \(lo)...\(hi).")
            }
        case .enumeration(let values, _):
            guard let s = raw.stringValue else {
                throw opError(index, "'\(spec.name)' must be a string.", allowed: values)
            }
            guard values.contains(s) else {
                throw opError(index, "Invalid value '\(s)' for '\(spec.name)'.", allowed: values)
            }
        case .bool:
            guard raw.boolValue != nil else {
                throw opError(index, "'\(spec.name)' must be a boolean.")
            }
        case .nullableString:
            if raw == .null { return }
            guard let s = raw.stringValue, !s.isEmpty else {
                throw opError(index, "'\(spec.name)' must be a non-empty string id or null.")
            }
        case .curves:
            _ = try parseCurvesPatch(raw, index: index)
        }
    }

    private static func parseCurvesPatch(_ raw: AssistantJSON, index: Int) throws -> [CurveChannel: [CurvePoint]] {
        guard let obj = raw.objectValue, !obj.isEmpty else {
            throw opError(index, "'curves' must be a non-empty object with channel keys (rgb, red, green, blue).")
        }
        let allowed = CurveChannel.allCases.map(\.key)
        for key in obj.keys.sorted() where CurveChannel(rawValue: key) == nil {
            throw opError(index, "Unknown curve channel '\(key)'.", allowed: allowed)
        }
        var patch: [CurveChannel: [CurvePoint]] = [:]
        for channel in CurveChannel.allCases {
            guard let rawCh = obj[channel.key] else { continue }
            if rawCh == .null {
                patch[channel] = ToneCurves.identity
                continue
            }
            guard let arr = rawCh.arrayValue else {
                throw opError(index, "'curves.\(channel.key)' must be an array of [x, y] points or null.")
            }
            guard arr.count >= 2 && arr.count <= ToneCurves.maxPoints else {
                throw opError(index, "'curves.\(channel.key)' must have 2 to \(ToneCurves.maxPoints) points.")
            }
            var pts: [CurvePoint] = []
            pts.reserveCapacity(arr.count)
            for (pi, pRaw) in arr.enumerated() {
                guard let pair = pRaw.arrayValue, pair.count == 2,
                      let x = pair[0].doubleValue, let y = pair[1].doubleValue,
                      x.isFinite, y.isFinite
                else {
                    throw opError(index, "'curves.\(channel.key)[\(pi)]' must be [x, y] finite numbers.")
                }
                guard x >= 0 && x <= 1 && y >= 0 && y <= 1 else {
                    throw opError(index, "'curves.\(channel.key)[\(pi)]' coordinates must be within 0..1.")
                }
                let fx = Float(x)
                if let prev = pts.last, fx - prev.x < ToneCurves.minGap - 1e-6 {
                    throw opError(index, "'curves.\(channel.key)[\(pi)]' x must increase by at least \(ToneCurves.minGap).")
                }
                pts.append(CurvePoint(fx, Float(y)))
            }
            patch[channel] = pts
        }
        return patch
    }

    // MARK: - Applying operations on a working copy

    static func apply(
        _ ops: [ParsedOp],
        to initial: DevelopParams,
        context: ExecutionContext
    ) throws -> ExecutionResult {
        var working = initial
        var autoDenoiseOverride: Bool?
        var allowPerspectiveTransform = false
        var warnings: [String] = []
        var omittedPresetGroups: [String] = []
        var lutsToVerify: [String] = []
        var filmsToVerify: [String] = []

        for (index, op) in ops.enumerated() {
            switch op {
            case .set(let values, let by):
                let touchedDenoise = values["denoise"] != nil || values["color_denoise"] != nil || values["sharpening"] != nil
                    || by["denoise"] != nil || by["color_denoise"] != nil || by["sharpening"] != nil
                if touchedDenoise { autoDenoiseOverride = false }

                let setsDenoiseOnly = (values["denoise"] != nil || by["denoise"] != nil)
                    && values["color_denoise"] == nil && by["color_denoise"] == nil
                if setsDenoiseOnly && working.colorDenoise == nil {
                    // Match Pro's Luma denoise slider: moving luma pins colour denoise at its previous effective value.
                    working.colorDenoise = working.effectiveColorDenoise
                }

                for key in values.keys.sorted() {
                    let raw = values[key]!
                    try applyAbsoluteSetting(key, raw, to: &working, index: index, lutsToVerify: &lutsToVerify, filmsToVerify: &filmsToVerify)
                }
                for key in by.keys.sorted() {
                    let delta = by[key]!
                    try applyRelativeSetting(key, delta, to: &working, index: index)
                }

            case .auto:
                guard let auto = context.autoDevelop else {
                    throw AssistantError(code: .unavailable, message: "Auto develop analysis is unavailable for this photo.")
                }
                working = AutoTone.applyTo(working, auto)
                autoDenoiseOverride = !context.defaults.displaySource

            case .whiteBalanceAuto(let rect):
                guard let solver = context.solveAutoWB, let pick = solver(working, rect) else {
                    throw AssistantError(code: .failed, message: "operations[\(index)]: Auto white balance could not sample that region.")
                }
                switch pick {
                case let .white(kelvin, tint):
                    working.temperature = kelvin
                    working.tint = tint
                case .clipped:
                    throw AssistantError(code: .failed, message: "operations[\(index)]: That region is blown out; pick a region that isn't clipped.")
                case .notNeutral:
                    throw AssistantError(code: .failed, message: "operations[\(index)]: No white balance makes that region neutral grey.")
                }

            case .reset:
                resetWhitelistedFields(&working, to: context.defaults)
                autoDenoiseOverride = false

            case .cropRect(let rect):
                let (fw, fh) = turnedFrameSize(width: context.imageWidth, height: context.imageHeight, rotation: working.rotation)
                let minW = min(Double(CropMath.minPixels), Double(fw))
                let minH = min(Double(CropMath.minPixels), Double(fh))
                let pxW = Double(rect.width) * Double(fw)
                let pxH = Double(rect.height) * Double(fh)
                guard pxW >= minW - 0.5, pxH >= minH - 0.5 else {
                    throw opError(index, "Crop is too small (\(Int(pxW.rounded()))×\(Int(pxH.rounded())) px; minimum \(Int(minW))×\(Int(minH)) px).")
                }
                working = working.withCrop(rect)

            case .cropAspect(let aspect, let portraitOverride):
                let (fw, fh) = turnedFrameSize(width: context.imageWidth, height: context.imageHeight, rotation: working.rotation)
                let portrait = portraitOverride ?? (fh > fw)
                let ratio = aspect.ratio(frameWidth: fw, frameHeight: fh, portrait: portrait)
                let nextCrop = CropMath.withAspect(working.crop, ratio: ratio, frameWidth: fw, frameHeight: fh, sides: .off)
                working = working.withCrop(nextCrop)

            case .cropReset:
                working = working.withCrop(CropMath.full)

            case .rotate(let quarterTurns):
                allowPerspectiveTransform = true
                working = CropMath.rotatePerspective(working, quarterTurns: quarterTurns)
                working.rotation = ((working.rotation + quarterTurns) % 4 + 4) % 4
                working = working.withCrop(CropMath.rotate(working.crop, quarterTurns: quarterTurns))

            case .flip(let vertical):
                allowPerspectiveTransform = true
                working = CropMath.flip(working, vertical: vertical)

            case .straighten(let degrees, let by):
                let next: Double
                if let degrees {
                    next = degrees
                } else {
                    next = Double(working.straighten) + (by ?? 0)
                }
                guard next >= AssistantPhotoSchema.minStraighten && next <= AssistantPhotoSchema.maxStraighten else {
                    throw opError(index, "Straighten angle (\(next)°) is outside allowed range \(AssistantPhotoSchema.minStraighten)...\(AssistantPhotoSchema.maxStraighten).")
                }
                working.straighten = Float(next)

            case .preset(let id):
                guard let preset = context.presets.first(where: { $0.id == id }) else {
                    throw AssistantError(code: .not_found, message: "operations[\(index)]: No preset with id '\(id)'.")
                }
                let omitted = PresetGroup.allCases.filter { preset.groups.contains($0) && !allowedPresetGroups.contains($0) }
                for g in omitted {
                    if !omittedPresetGroups.contains(g.key) { omittedPresetGroups.append(g.key) }
                }
                if !omitted.isEmpty {
                    warnings.append("Preset '\(preset.name)': omitted disallowed groups: \(omitted.map(\.key).joined(separator: ", ")).")
                }

                let appliedGroups = preset.groups.intersection(allowedPresetGroups)
                var filteredValues: [String: PresetValue] = [:]
                var strippedFields: [String] = []
                for g in PresetGroup.allCases where appliedGroups.contains(g) {
                    for f in g.fields {
                        guard let v = preset.values[f] else { continue }
                        if strippedDetailPresetFields.contains(f) {
                            strippedFields.append(f)
                            continue
                        }
                        filteredValues[f] = v
                    }
                }
                if !strippedFields.isEmpty {
                    warnings.append("Preset '\(preset.name)': omitted protected depth blur fields: \(strippedFields.sorted().joined(separator: ", ")).")
                }
                let filteredPreset = Preset(id: preset.id, name: preset.name, groups: appliedGroups, values: filteredValues, lens: preset.lens)
                working = Presets.apply(filteredPreset, working)
                if appliedGroups.contains(.denoise) { autoDenoiseOverride = false }
                if let lut = working.lut, filteredValues["lut"] != nil, !lutsToVerify.contains(lut) {
                    lutsToVerify.append(lut)
                }
                if let film = working.film, filteredValues["film"] != nil, !filmsToVerify.contains(film) {
                    filmsToVerify.append(film)
                }
            }
        }

        // Mandatory protected-fields safety check over the entire DevelopParams before returning.
        try verifyProtectedUnchanged(before: initial, after: working, allowPerspectiveTransform: allowPerspectiveTransform)

        return ExecutionResult(
            params: working,
            autoDenoiseOverride: autoDenoiseOverride,
            allowPerspectiveTransform: allowPerspectiveTransform,
            warnings: warnings,
            omittedPresetGroups: omittedPresetGroups,
            lutsToVerify: lutsToVerify,
            filmsToVerify: filmsToVerify
        )
    }

    private static func turnedFrameSize(width: Int, height: Int, rotation: Int) -> (Int, Int) {
        let q = ((rotation % 4) + 4) % 4
        return q % 2 == 1 ? (height, width) : (width, height)
    }

    private static let floatKeyPaths: [String: WritableKeyPath<DevelopParams, Float>] = [
        "exposure": \.exposure,
        "contrast": \.contrast,
        "luma_contrast": \.lumaContrast,
        "highlights": \.highlights,
        "shadows": \.shadows,
        "whites": \.whites,
        "blacks": \.blacks,
        "film_amount": \.filmAmount,
        "film_grain": \.filmGrain,
        "halation": \.halation,
        "temperature": \.temperature,
        "tint": \.tint,
        "saturation": \.saturation,
        "red_hue": \.redHue,
        "red_purity": \.redPurity,
        "green_hue": \.greenHue,
        "green_purity": \.greenPurity,
        "blue_hue": \.blueHue,
        "blue_purity": \.bluePurity,
        "tint_hue": \.tintHue,
        "tint_purity": \.tintPurity,
        "denoise": \.denoise,
        "sharpening": \.sharpening,
        "local_contrast": \.localContrast,
        "highpass_contrast": \.highpassContrast,
        "grain": \.grain,
        "grain_size": \.grainSize,
        "grain_roughness": \.grainRoughness,
        "grain_color": \.grainColor,
        "bloom": \.bloom,
        "anamorphic": \.anamorphic,
        "lut_amount": \.lutAmount,
        "vignette_amount": \.vignetteAmount,
        "vignette_midpoint": \.vignetteMidpoint,
    ]

    private static func applyAbsoluteSetting(
        _ name: String,
        _ raw: AssistantJSON,
        to p: inout DevelopParams,
        index: Int,
        lutsToVerify: inout [String],
        filmsToVerify: inout [String]
    ) throws {
        if let kp = floatKeyPaths[name] {
            guard let v = raw.doubleValue else { throw opError(index, "'\(name)' must be a number.") }
            p[keyPath: kp] = Float(v)
            return
        }
        switch name {
        case "tone_mapper":
            guard let s = raw.stringValue, let tm = ToneMapper.fromKey(s) else {
                throw opError(index, "Invalid 'tone_mapper'.", allowed: AssistantPhotoSchema.toneMappers)
            }
            p.toneMapper = tm
        case "bw_filter":
            guard let s = raw.stringValue, let f = BwFilter.fromKey(s) else {
                throw opError(index, "Invalid 'bw_filter'.", allowed: AssistantPhotoSchema.bwFilters)
            }
            p.bwFilter = f
        case "channel_order":
            guard let s = raw.stringValue, let o = ChannelOrder.fromKey(s) else {
                throw opError(index, "Invalid 'channel_order'.", allowed: AssistantPhotoSchema.channelOrders)
            }
            p.channelOrder = o
        case "color_denoise":
            if raw == .null {
                p.colorDenoise = nil
            } else if let v = raw.doubleValue {
                p.colorDenoise = Float(v)
            } else {
                throw opError(index, "'color_denoise' must be a number or null.")
            }
        case "anamorphic_color":
            guard let s = raw.stringValue, let c = AnamorphicColor.fromKey(s) else {
                throw opError(index, "Invalid 'anamorphic_color'.", allowed: AssistantPhotoSchema.anamorphicColors)
            }
            p.anamorphicColor = c
        case "anamorphic_ghosts":
            guard let b = raw.boolValue else { throw opError(index, "'anamorphic_ghosts' must be a boolean.") }
            p.anamorphicGhosts = b
        case "film":
            if raw == .null {
                p.film = nil
            } else if let s = raw.stringValue {
                p.film = s
                if !filmsToVerify.contains(s) { filmsToVerify.append(s) }
            }
        case "lut":
            if raw == .null {
                p.lut = nil
            } else if let s = raw.stringValue {
                p.lut = s
                if !lutsToVerify.contains(s) { lutsToVerify.append(s) }
            }
        case "curves":
            let patch = try parseCurvesPatch(raw, index: index)
            for (ch, pts) in patch { p.curves[ch] = pts }
        default:
            throw opError(index, "Setting '\(name)' is not on the whitelist.", allowed: AssistantPhotoSchema.settingNames)
        }
    }

    private static func applyRelativeSetting(
        _ name: String,
        _ delta: Double,
        to p: inout DevelopParams,
        index: Int
    ) throws {
        guard let spec = AssistantPhotoSchema.settingsByName[name],
              let (lo, hi) = spec.range
        else {
            throw opError(index, "Setting '\(name)' does not support relative 'by'.", allowed: AssistantPhotoSchema.relativeSettingNames)
        }
        if name == "color_denoise" {
            let next = Double(p.effectiveColorDenoise) + delta
            guard next >= lo && next <= hi else {
                throw opError(index, "'by.color_denoise' would produce \(AssistantJSON.round3(next)), outside \(lo)...\(hi).")
            }
            p.colorDenoise = Float(next)
            return
        }
        guard let kp = floatKeyPaths[name] else {
            throw opError(index, "Setting '\(name)' does not support relative 'by'.")
        }
        let next = Double(p[keyPath: kp]) + delta
        guard next >= lo && next <= hi else {
            throw opError(index, "'by.\(name)' would produce \(AssistantJSON.round3(next)), outside \(lo)...\(hi).")
        }
        p[keyPath: kp] = Float(next)
    }

    /** Resets ONLY the `set`-whitelisted settings back to `defaults` (never geometry, masks, Censor, healing, etc.). */
    static func resetWhitelistedFields(_ p: inout DevelopParams, to defaults: DevelopParams) {
        p.toneMapper = defaults.toneMapper
        for kp in floatKeyPaths.values {
            p[keyPath: kp] = defaults[keyPath: kp]
        }
        p.bwFilter = defaults.bwFilter
        p.channelOrder = defaults.channelOrder
        p.colorDenoise = defaults.colorDenoise
        p.anamorphicColor = defaults.anamorphicColor
        p.anamorphicGhosts = defaults.anamorphicGhosts
        p.curves = defaults.curves
        p.lut = nil
        p.film = nil
    }

    // MARK: - `photo_state` serialization

    static func photoStateJSON(
        token: UUID,
        fileName: String,
        width: Int,
        height: Int,
        outputWidth: Int,
        outputHeight: Int,
        lensName: String,
        iso: Float,
        busy: Bool,
        revision: Int,
        canUndoClaude: Bool,
        undoLabel: String?,
        okForClaude: Bool,
        params: DevelopParams,
        defaults: DevelopParams
    ) -> AssistantJSON {
        var obj: [String: AssistantJSON] = [
            "photo": .string(token.uuidString),
            "name": .string(fileName),
            "size": .array([.int(width), .int(height)]),
            "output_size": .array([.int(outputWidth), .int(outputHeight)]),
            "is_raw": .bool(!defaults.displaySource),
            "busy": .bool(busy),
            "revision": .int(revision),
            "can_undo_claude": .bool(canUndoClaude),
            "ok_for_claude": .bool(okForClaude),
            "white_balance": .object([
                "temperature": .double(AssistantJSON.round3(Double(params.temperature))),
                "tint": .double(AssistantJSON.round3(Double(params.tint))),
                "as_shot_temperature": .double(AssistantJSON.round3(Double(defaults.temperature))),
                "as_shot_tint": .double(AssistantJSON.round3(Double(defaults.tint))),
            ]),
        ]
        let cleanLens = lensName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanLens.isEmpty { obj["lens"] = .string(cleanLens) }
        if iso > 0 { obj["iso"] = .int(Int(iso.rounded())) }
        if canUndoClaude, let undoLabel { obj["undo_label"] = .string(undoLabel) }

        // Only settings differing from as-shot defaults (keeps answers compact).
        var changed: [String: AssistantJSON] = [:]
        if params.toneMapper != defaults.toneMapper { changed["tone_mapper"] = .string(params.toneMapper.key) }
        for (name, kp) in floatKeyPaths where name != "temperature" && name != "tint" {
            let v = params[keyPath: kp]
            let d = defaults[keyPath: kp]
            if v != d { changed[name] = .double(AssistantJSON.round3(Double(v))) }
        }
        if params.temperature != defaults.temperature {
            changed["temperature"] = .double(AssistantJSON.round3(Double(params.temperature)))
        }
        if params.tint != defaults.tint {
            changed["tint"] = .double(AssistantJSON.round3(Double(params.tint)))
        }
        if params.bwFilter != defaults.bwFilter { changed["bw_filter"] = .string(params.bwFilter.key) }
        if params.channelOrder != defaults.channelOrder { changed["channel_order"] = .string(params.channelOrder.key) }
        if params.colorDenoise != defaults.colorDenoise {
            changed["color_denoise"] = params.colorDenoise.map { .double(AssistantJSON.round3(Double($0))) } ?? .null
        }
        if params.anamorphicColor != defaults.anamorphicColor {
            changed["anamorphic_color"] = .string(params.anamorphicColor.key)
        }
        if params.anamorphicGhosts != defaults.anamorphicGhosts {
            changed["anamorphic_ghosts"] = .bool(params.anamorphicGhosts)
        }
        if params.film != defaults.film { changed["film"] = params.film.map { .string($0) } ?? .null }
        if params.lut != defaults.lut { changed["lut"] = params.lut.map { .string($0) } ?? .null }
        if params.curves != defaults.curves { changed["curves"] = curvesJSON(params.curves) }
        // Geometry differing from defaults
        let rot = PhotoClaudeCheck.normalizedTurns(params.rotation)
        if rot != PhotoClaudeCheck.normalizedTurns(defaults.rotation) { changed["rotation"] = .int(rot) }
        if params.flipHorizontal != defaults.flipHorizontal { changed["flip_horizontal"] = .bool(params.flipHorizontal) }
        if params.flipVertical != defaults.flipVertical { changed["flip_vertical"] = .bool(params.flipVertical) }
        if params.straighten != defaults.straighten { changed["straighten"] = .double(AssistantJSON.round3(Double(params.straighten))) }
        if params.crop != defaults.crop {
            let c = params.crop
            changed["crop"] = .array([
                .double(AssistantJSON.round3(Double(c.left))),
                .double(AssistantJSON.round3(Double(c.top))),
                .double(AssistantJSON.round3(Double(c.right))),
                .double(AssistantJSON.round3(Double(c.bottom))),
            ])
        }
        if !changed.isEmpty { obj["settings"] = .object(changed) }

        if !params.disabledSections.isEmpty {
            obj["disabled_sections"] = .array(params.disabledSections.sorted().map { .string($0) })
        }

        // Protected items: counts ONLY, never contents.
        let counts = protectedCounts(params)
        if !counts.isEmpty { obj["counts"] = .object(counts) }
        return .object(obj)
    }

    static func curvesJSON(_ curves: ToneCurves) -> AssistantJSON {
        var obj: [String: AssistantJSON] = [:]
        for ch in CurveChannel.allCases {
            let pts = curves[ch]
            if !ToneCurves.isIdentity(pts) {
                obj[ch.key] = .array(pts.map { pt in
                    .array([.double(AssistantJSON.round3(Double(pt.x))), .double(AssistantJSON.round3(Double(pt.y)))])
                })
            }
        }
        return .object(obj)
    }

    static func protectedCounts(_ p: DevelopParams) -> [String: AssistantJSON] {
        var out: [String: AssistantJSON] = [:]
        if !p.masks.isEmpty { out["masks"] = .int(p.masks.count) }
        if !p.censor.isEmpty { out["censor"] = .int(p.censor.count) }
        let healCount = p.healSpots.count + (p.blemishRemoval > 0 ? 1 : 0) + (p.bumpRemoval > 0 ? 1 : 0)
        if healCount > 0 { out["healing"] = .int(healCount) }
        let retouchCount = [
            p.skinRetouch, p.portraitRetouch, p.retouchBlemishes, p.retouchSkinEven,
            p.retouchRedness, p.retouchUnderEye, p.retouchLines, p.retouchShine,
        ].filter { $0 > 0 }.count + (p.faces.isActive ? max(1, p.faces.own.count) : 0)
        if retouchCount > 0 { out["retouch"] = .int(retouchCount) }
        if !p.leaks.isEmpty { out["leaks"] = .int(p.leaks.count) }
        if !p.filmLeaks.isEmpty { out["film_leaks"] = .int(p.filmLeaks.count) }
        if !p.flares.isEmpty { out["flares"] = .int(p.flares.count) }
        if !p.fx.isEmpty { out["effects"] = .int(p.fx.count) }
        if p.imprint != nil { out["imprint"] = .int(1) }
        if p.depthBlur > 0 { out["depth_blur"] = .int(1) }
        return out
    }

    // MARK: - `photo_catalog` builder

    static func catalogJSON(kind: String?, luts: LutLibrary, presets: [Preset]) -> AssistantJSON {
        var obj: [String: AssistantJSON] = [:]
        let wantAll = (kind == nil)

        if wantAll || kind == "settings" {
            obj["settings"] = .array(AssistantPhotoSchema.settings.map { $0.catalogEntry() })
        }
        if wantAll || kind == "tone_mappers" {
            obj["tone_mappers"] = .array(ToneMapper.allCases.map { tm in
                .object(["id": .string(tm.key), "name": .string(tm.label)])
            })
        }
        if wantAll || kind == "film_stocks" {
            obj["film_stocks"] = .array(FilmLooks.all.compactMap { look -> AssistantJSON? in
                guard let id = look.film else { return nil }
                return .object(["id": .string(id), "name": .string(look.name)])
            })
        }
        if wantAll || kind == "luts" {
            let bundled = luts.bundled.prefix(maxCatalogListEntries).map { entry -> AssistantJSON in
                .object([
                    "id": .string(entry.id),
                    "name": .string(entry.name),
                    "group": .string(Looks.lutGroup(entry.id).label),
                ])
            }
            obj["bundled_looks"] = .array(Array(bundled))
            if luts.bundled.count > maxCatalogListEntries {
                obj["bundled_looks_total"] = .int(luts.bundled.count)
            }
            let user = luts.user.prefix(maxCatalogListEntries).map { entry -> AssistantJSON in
                .object(["id": .string(entry.id), "name": .string(entry.name)])
            }
            obj["user_luts"] = .array(Array(user))
            if luts.user.count > maxCatalogListEntries {
                obj["user_luts_total"] = .int(luts.user.count)
            }
        }
        if wantAll || kind == "crop_aspects" {
            obj["crop_aspects"] = .array(CropAspect.allCases.map { aspect in
                .object([
                    "id": .string(cropAspectKey(aspect)),
                    "label": .string(aspect.label(portrait: false)),
                ])
            })
        }
        if wantAll || kind == "presets" {
            let rows = presets.prefix(maxCatalogListEntries).map { preset -> AssistantJSON in
                let applied = PresetGroup.allCases
                    .filter { preset.groups.contains($0) && allowedPresetGroups.contains($0) }
                    .map(\.key)
                let omitted = PresetGroup.allCases
                    .filter { preset.groups.contains($0) && !allowedPresetGroups.contains($0) }
                    .map(\.key)
                var row: [String: AssistantJSON] = [
                    "id": .string(preset.id),
                    "name": .string(preset.name),
                    "groups": .array(applied.map { .string($0) }),
                ]
                if !omitted.isEmpty {
                    row["omitted_groups"] = .array(omitted.map { .string($0) })
                }
                if let lens = preset.lens, !lens.isEmpty {
                    row["lens"] = .string(lens)
                }
                return .object(row)
            }
            obj["presets"] = .array(Array(rows))
            if presets.count > maxCatalogListEntries {
                obj["presets_total"] = .int(presets.count)
            }
        }

        return .object(obj)
    }
}
