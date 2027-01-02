import Foundation

/**
 * Single source of truth for RawBoy Pro photo settings, crop aspects, export choices and JSON Schemas
 * for `photo_state`, `photo_catalog`, `photo_edit`, `photo_undo`, `photo_export` and `photo_look`.
 *
 * Foundation-only so `rawboy-mcp`, `RawBoyDesktop` and `RawBoyEngineTestsMac` compile the exact same table.
 * Both `photo_catalog`, `photo_edit` argument validation and the MCP JSON Schemas are generated directly
 * from `AssistantPhotoSchema.settings`.
 */
enum AssistantPhotoSchema {
    enum SettingKind: Equatable, Sendable {
        case number(min: Double, max: Double, defaultValue: Double, unit: String?, asShotDefault: Bool)
        case nullableNumber(min: Double, max: Double, unit: String?)
        case enumeration(values: [String], defaultValue: String)
        case bool(defaultValue: Bool)
        case nullableString(kind: String)
        case curves
    }

    struct SettingSpec: Equatable, Sendable {
        let name: String
        let section: String
        let kind: SettingKind
        let description: String

        var supportsRelative: Bool {
            switch kind {
            case .number, .nullableNumber: true
            case .enumeration, .bool, .nullableString, .curves: false
            }
        }

        var defaultJSON: AssistantJSON {
            switch kind {
            case .number(_, _, let d, _, _): .double(d)
            case .nullableNumber: .null
            case .enumeration(_, let d): .string(d)
            case .bool(let d): .bool(d)
            case .nullableString: .null
            case .curves: .null
            }
        }

        var unit: String? {
            switch kind {
            case .number(_, _, _, let u, _), .nullableNumber(_, _, let u): u
            default: nil
            }
        }

        var range: (min: Double, max: Double)? {
            switch kind {
            case .number(let lo, let hi, _, _, _), .nullableNumber(let lo, let hi, _): (lo, hi)
            default: nil
            }
        }

        var enumValues: [String]? {
            if case .enumeration(let values, _) = kind { return values }
            return nil
        }

        /** JSON Schema for an absolute value in `set.values`. */
        var valueSchema: AssistantJSON {
            switch kind {
            case .number(let lo, let hi, _, _, _):
                return .object([
                    "type": .string("number"),
                    "minimum": .double(lo),
                    "maximum": .double(hi),
                    "description": .string(description),
                ])
            case .nullableNumber(let lo, let hi, _):
                return .object([
                    "type": .array([.string("number"), .string("null")]),
                    "minimum": .double(lo),
                    "maximum": .double(hi),
                    "description": .string(description),
                ])
            case .enumeration(let values, _):
                return .object([
                    "type": .string("string"),
                    "enum": .array(values.map { .string($0) }),
                    "description": .string(description),
                ])
            case .bool:
                return .object([
                    "type": .string("boolean"),
                    "description": .string(description),
                ])
            case .nullableString:
                return .object([
                    "type": .array([.string("string"), .string("null")]),
                    "description": .string(description),
                ])
            case .curves:
                let pointSchema: AssistantJSON = .object([
                    "type": .string("array"),
                    "minItems": .int(2),
                    "maxItems": .int(2),
                    "items": .object(["type": .string("number"), "minimum": .double(0), "maximum": .double(1)]),
                ])
                let channelSchema: AssistantJSON = .object([
                    "anyOf": .array([
                        .object(["type": .string("null")]),
                        .object([
                            "type": .string("array"),
                            "minItems": .int(2),
                            "maxItems": .int(curveMaxPoints),
                            "items": pointSchema,
                        ]),
                    ]),
                    "description": .string("2 to \(curveMaxPoints) [x, y] points in 0..1 with x increasing by at least \(curveMinGap), or null for identity."),
                ])
                return .object([
                    "type": .string("object"),
                    "description": .string(description),
                    "properties": .object([
                        "rgb": channelSchema,
                        "red": channelSchema,
                        "green": channelSchema,
                        "blue": channelSchema,
                    ]),
                    "additionalProperties": .bool(false),
                ])
            }
        }

        /** JSON Schema for a relative delta in `set.by` (numeric settings only). */
        var relativeSchema: AssistantJSON? {
            guard let (lo, hi) = range else { return nil }
            let span = hi - lo
            return .object([
                "type": .string("number"),
                "minimum": .double(-span),
                "maximum": .double(span),
                "description": .string("Relative change added to \(name); result must stay within \(formatBound(lo))...\(formatBound(hi))."),
            ])
        }

        /** Entry emitted by `photo_catalog`. */
        func catalogEntry() -> AssistantJSON {
            var obj: [String: AssistantJSON] = [
                "name": .string(name),
                "section": .string(section),
                "description": .string(description),
            ]
            switch kind {
            case .number(let lo, let hi, let def, let unit, let asShot):
                obj["type"] = .string("number")
                obj["min"] = .double(lo)
                obj["max"] = .double(hi)
                obj["default"] = asShot ? .string("as_shot") : .double(def)
                if let unit { obj["unit"] = .string(unit) }
                obj["relative"] = .bool(true)
            case .nullableNumber(let lo, let hi, let unit):
                obj["type"] = .string("number_or_null")
                obj["min"] = .double(lo)
                obj["max"] = .double(hi)
                obj["default"] = .null
                if let unit { obj["unit"] = .string(unit) }
                obj["relative"] = .bool(true)
            case .enumeration(let values, let def):
                obj["type"] = .string("enum")
                obj["values"] = .array(values.map { .string($0) })
                obj["default"] = .string(def)
            case .bool(let def):
                obj["type"] = .string("boolean")
                obj["default"] = .bool(def)
            case .nullableString(let refKind):
                obj["type"] = .string("string_or_null")
                obj["catalog"] = .string(refKind)
                obj["default"] = .null
            case .curves:
                obj["type"] = .string("curves")
                obj["channels"] = .array(curveChannels.map { .string($0) })
                obj["max_points"] = .int(curveMaxPoints)
                obj["min_gap"] = .double(curveMinGap)
                obj["default"] = .string("identity")
            }
            return .object(obj)
        }

        private func formatBound(_ v: Double) -> String {
            v.rounded() == v ? String(Int(v)) : String(v)
        }
    }

    // Constants pinned to Pro's engine & slider code (verified against RawBoyEngine in AssistantPhotoTests).
    static let minKelvin = 1000.0
    static let maxKelvin = 12000.0
    static let maxTint = 250.0
    static let minStraighten = -45.0
    static let maxStraighten = 45.0
    static let curveMaxPoints = 16
    static let curveMinGap = 0.02
    static let curveChannels = ["rgb", "red", "green", "blue"]
    static let toneMappers = ["agx", "filmic", "sigmoid", "aces", "neutral", "gt", "opendrt"]
    static let bwFilters = ["none", "yellow", "orange", "red", "green"]
    static let channelOrders = ["rgb", "bgr", "grb", "rbg", "gbr", "brg"]
    static let anamorphicColors = ["neutral", "blue", "golden", "magenta"]
    static let cropAspects = ["free", "original", "1:1", "5:4", "4:3", "3:2", "16:9", "2:1", "2.39:1"]
    static let fixedCropAspects = ["original", "1:1", "5:4", "4:3", "3:2", "16:9", "2:1", "2.39:1"]
    static let photoCatalogKinds = ["settings", "tone_mappers", "film_stocks", "luts", "crop_aspects", "presets"]
    static let photoExportFormats = ["jpeg", "heic", "tiff"]
    static let photoExportLongSideMin = 64
    static let photoExportLongSideMax = 20_000
    static let photoExportQualityMin = 1
    static let photoExportQualityMax = 100
    static let photoExportTiffBits = [8, 16]
    static let photoLookMinSide = 64
    static let photoLookMaxSide = 1568
    static let maxPhotoOperations = 50
    static let maxLabelLength = 80
    static let maxExportNameLength = 120

    /**
     * THE single whitelist table of settings `photo_edit`'s `set` operation accepts.
     * Schema, runtime validation and `photo_catalog` all read this exact array.
     */
    static let settings: [SettingSpec] = [
        // Light & tone mapper
        SettingSpec(name: "tone_mapper", section: "light", kind: .enumeration(values: toneMappers, defaultValue: "agx"),
                    description: "Display tone mapper (used when film is null)."),
        SettingSpec(name: "exposure", section: "light", kind: .number(min: -5, max: 5, defaultValue: 0, unit: "EV", asShotDefault: false),
                    description: "Exposure gain in stops (EV)."),
        SettingSpec(name: "contrast", section: "light", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Tone curve contrast around middle grey."),
        SettingSpec(name: "luma_contrast", section: "light", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Luminance-only contrast preserving colour ratios."),
        SettingSpec(name: "highlights", section: "light", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Highlights adjustment (negative recovers highlights)."),
        SettingSpec(name: "shadows", section: "light", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Shadows adjustment (positive lifts shadows)."),
        SettingSpec(name: "whites", section: "light", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "White point adjustment (positive brightens whites)."),
        SettingSpec(name: "blacks", section: "light", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Black point adjustment (negative deepens blacks, positive lifts/fades them)."),

        // Film stock
        SettingSpec(name: "film", section: "light", kind: .nullableString(kind: "film_stocks"),
                    description: "Film stock id from photo_catalog, or null for none (replaces tone_mapper and lut while set)."),
        SettingSpec(name: "film_amount", section: "light", kind: .number(min: 0, max: 100, defaultValue: 100, unit: nil, asShotDefault: false),
                    description: "Film stock blend strength (0 to 100)."),
        SettingSpec(name: "film_grain", section: "light", kind: .number(min: 0, max: 200, defaultValue: 75, unit: nil, asShotDefault: false),
                    description: "Film stock grain strength (0 to 200; 100 = stock nominal, 75 default)."),
        SettingSpec(name: "halation", section: "light", kind: .number(min: 0, max: 200, defaultValue: 100, unit: nil, asShotDefault: false),
                    description: "Film stock halation strength (0 to 200; 100 = stock nominal)."),

        // Curves
        SettingSpec(name: "curves", section: "curve", kind: .curves,
                    description: "Display-space sRGB point curves per channel (rgb, red, green, blue)."),

        // White balance & Colour
        SettingSpec(name: "temperature", section: "colour", kind: .number(min: minKelvin, max: maxKelvin, defaultValue: 5500, unit: "K", asShotDefault: true),
                    description: "White balance colour temperature in Kelvin (+ is warmer; default is the photo's as-shot value)."),
        SettingSpec(name: "tint", section: "colour", kind: .number(min: -maxTint, max: maxTint, defaultValue: 0, unit: nil, asShotDefault: true),
                    description: "White balance green-magenta tint (+ is more magenta; default is the photo's as-shot value)."),
        SettingSpec(name: "saturation", section: "colour", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Scene-linear saturation (-100 is monochrome)."),
        SettingSpec(name: "bw_filter", section: "colour", kind: .enumeration(values: bwFilters, defaultValue: "none"),
                    description: "B&W colour channel filter (none, yellow, orange, red, green)."),
        SettingSpec(name: "channel_order", section: "colour", kind: .enumeration(values: channelOrders, defaultValue: "rgb"),
                    description: "Which of the photo's channels red, green and blue show (rgb = as shot; bgr swaps red and blue, for infrared colour)."),

        // RGB primaries
        SettingSpec(name: "red_hue", section: "primaries", kind: .number(min: -45, max: 45, defaultValue: 0, unit: "deg", asShotDefault: false),
                    description: "Red primary hue shift in degrees (-45 to 45)."),
        SettingSpec(name: "red_purity", section: "primaries", kind: .number(min: -200, max: 200, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Red primary purity (-200 to 200)."),
        SettingSpec(name: "green_hue", section: "primaries", kind: .number(min: -45, max: 45, defaultValue: 0, unit: "deg", asShotDefault: false),
                    description: "Green primary hue shift in degrees (-45 to 45)."),
        SettingSpec(name: "green_purity", section: "primaries", kind: .number(min: -200, max: 200, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Green primary purity (-200 to 200)."),
        SettingSpec(name: "blue_hue", section: "primaries", kind: .number(min: -45, max: 45, defaultValue: 0, unit: "deg", asShotDefault: false),
                    description: "Blue primary hue shift in degrees (-45 to 45)."),
        SettingSpec(name: "blue_purity", section: "primaries", kind: .number(min: -200, max: 200, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Blue primary purity (-200 to 200)."),
        SettingSpec(name: "tint_hue", section: "primaries", kind: .number(min: -180, max: 180, defaultValue: 0, unit: "deg", asShotDefault: false),
                    description: "White-point tint hue angle in degrees (-180 to 180)."),
        SettingSpec(name: "tint_purity", section: "primaries", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "White-point tint purity (0 to 100)."),

        // Detail
        SettingSpec(name: "denoise", section: "detail", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Luminance denoise (0 to 100)."),
        SettingSpec(name: "color_denoise", section: "detail", kind: .nullableNumber(min: 0, max: 100, unit: nil),
                    description: "Colour (chroma) denoise (0 to 100, or null to follow denoise)."),
        SettingSpec(name: "sharpening", section: "detail", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Luminance sharpening (0 to 100)."),
        SettingSpec(name: "local_contrast", section: "detail", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Mid-frequency texture contrast (-100 to 100)."),
        SettingSpec(name: "highpass_contrast", section: "detail", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Wide clarity-style local contrast (-100 to 100)."),

        // Effects (grain, bloom, anamorphic)
        SettingSpec(name: "grain", section: "effects", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Film grain amount (0 to 100)."),
        SettingSpec(name: "grain_size", section: "effects", kind: .number(min: 0, max: 100, defaultValue: 25, unit: nil, asShotDefault: false),
                    description: "Film grain size (0 to 100; 25 default, each +25 doubles size)."),
        SettingSpec(name: "grain_roughness", section: "effects", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Film grain clumping/roughness (0 to 100)."),
        SettingSpec(name: "grain_color", section: "effects", kind: .number(min: 0, max: 100, defaultValue: 15, unit: nil, asShotDefault: false),
                    description: "Colour in the grain (0 = mono, 100 = full colour, 15 default)."),
        SettingSpec(name: "bloom", section: "effects", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Diffusion-filter highlight bloom (0 to 100)."),
        SettingSpec(name: "anamorphic", section: "effects", kind: .number(min: 0, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Horizontal anamorphic lens flare strength (0 to 100)."),
        SettingSpec(name: "anamorphic_color", section: "effects", kind: .enumeration(values: anamorphicColors, defaultValue: "neutral"),
                    description: "Anamorphic flare coating colour (neutral, blue, golden, magenta)."),
        SettingSpec(name: "anamorphic_ghosts", section: "effects", kind: .bool(defaultValue: false),
                    description: "Enable faint oval anamorphic lens ghosts."),

        // LUT
        SettingSpec(name: "lut", section: "lut", kind: .nullableString(kind: "luts"),
                    description: "LUT id from photo_catalog (bundled or user LUT), or null for No LUT."),
        SettingSpec(name: "lut_amount", section: "lut", kind: .number(min: 0, max: 100, defaultValue: 100, unit: nil, asShotDefault: false),
                    description: "LUT blend strength (0 to 100)."),

        // Lens vignette
        SettingSpec(name: "vignette_amount", section: "lens", kind: .number(min: -100, max: 100, defaultValue: 0, unit: nil, asShotDefault: false),
                    description: "Lens vignette (-100 darkens corners, +100 brightens corners)."),
        SettingSpec(name: "vignette_midpoint", section: "lens", kind: .number(min: 0, max: 100, defaultValue: 50, unit: nil, asShotDefault: false),
                    description: "Vignette radius/midpoint (0 to 100; higher affects only corners)."),
    ]

    static let settingsByName: [String: SettingSpec] = Dictionary(uniqueKeysWithValues: settings.map { ($0.name, $0) })
    static let settingNames: [String] = settings.map(\.name)
    static let relativeSettingNames: [String] = settings.filter(\.supportsRelative).map(\.name)

    // MARK: - JSON Schema builders for `photo_edit` operations

    private typealias Fields = [String: AssistantJSON]

    private static func field(_ type: String, _ text: String, _ more: Fields = [:]) -> AssistantJSON {
        .object(["type": .string(type), "description": .string(text)].merging(more) { _, new in new })
    }

    private static func object(_ text: String, _ fields: Fields, required: [String] = []) -> AssistantJSON {
        var obj: Fields = [
            "type": .string("object"),
            "description": .string(text),
            "properties": .object(fields),
            "additionalProperties": .bool(false),
        ]
        if !required.isEmpty { obj["required"] = .array(required.map { .string($0) }) }
        return .object(obj)
    }

    private static func operation(_ name: String, _ text: String, _ fields: Fields, required: [String] = []) -> AssistantJSON {
        let withOp = fields.merging([
            "op": .object(["type": .string("string"), "enum": .array([.string(name)])]),
        ]) { _, new in new }
        return object(text, withOp, required: ["op"] + required)
    }

    static let rectSchema: AssistantJSON = .object([
        "type": .string("array"),
        "minItems": .int(4),
        "maxItems": .int(4),
        "items": .object(["type": .string("number"), "minimum": .double(0), "maximum": .double(1)]),
        "description": .string("[left, top, right, bottom] fractions in 0..1 with left < right and top < bottom."),
    ])

    /** All `photo_edit` operation schemas, generated directly from `settings`. */
    static let editOperations: [AssistantJSON] = {
        var valueProps: Fields = [:]
        var relativeProps: Fields = [:]
        for spec in settings {
            valueProps[spec.name] = spec.valueSchema
            if let rel = spec.relativeSchema {
                relativeProps[spec.name] = rel
            }
        }
        return [
            operation("set", "Set whitelisted develop settings to absolute values ('values') and/or shift numeric ones by a relative delta ('by'). Unknown settings or out-of-range results are errors.", [
                "values": object("Absolute values keyed by setting name from photo_catalog.", valueProps),
                "by": object("Relative deltas added to current numeric values; result must stay within the slider's range.", relativeProps),
            ]),
            operation("auto", "Run Pro's Auto develop (exposure, highlights, shadows, contrast, saturation, measured denoise, sharpening, as-shot WB, AgX; keeps LUT, film, crop, masks, Censor and retouch).", [:]),
            operation("white_balance_auto", "Solve temperature and tint so unclipped pixels in 'rect' (fractions of the shown picture; default [0.15, 0.15, 0.85, 0.85]) render neutral grey, as Pro's Auto WB button does.", [
                "rect": rectSchema,
            ]),
            operation("reset", "Reset ONLY the whitelisted develop settings (Light, Film, Curves, Colour, Primaries, Detail, Effects, LUT, Vignette) back to as-shot defaults. Never touches masks, Censor, healing, retouch, leaks, flares, effects, imprint, depth blur, geometry or disabled sections.", [:]),
            operation("crop", "Set crop as fractions of the turned frame ('rect'), reshape to a fixed aspect ('aspect' + optional 'orientation'), or reset crop to full frame ('reset': true). Pass exactly one of 'rect', 'aspect' or 'reset'.", [
                "rect": rectSchema,
                "aspect": field("string", "Fixed crop aspect ratio from photo_catalog.", [
                    "enum": .array(fixedCropAspects.map { .string($0) }),
                ]),
                "orientation": field("string", "Orientation for 'aspect' (defaults to the photo's current frame orientation).", [
                    "enum": .array([.string("landscape"), .string("portrait")]),
                ]),
                "reset": field("boolean", "true resets crop to [0, 0, 1, 1]."),
            ]),
            operation("rotate", "Turn the photo in clockwise 90-degree steps (-3..3, non-zero; 1 = 90° right, -1 = 90° left). Moves crop and perspective through Pro's CropMath.", [
                "quarter_turns": field("integer", "Clockwise quarter turns (-3, -2, -1, 1, 2 or 3).", [
                    "enum": .array([.int(-3), .int(-2), .int(-1), .int(1), .int(2), .int(3)]),
                ]),
            ], required: ["quarter_turns"]),
            operation("flip", "Mirror the photo as shown horizontally or vertically. Mirrors crop, straighten and perspective through Pro's CropMath.", [
                "direction": field("string", "Mirror axis ('horizontal' or 'vertical').", [
                    "enum": .array([.string("horizontal"), .string("vertical")]),
                ]),
            ], required: ["direction"]),
            operation("straighten", "Straighten the horizon in degrees (-45 to 45, + clockwise), absolute ('degrees') or relative ('by').", [
                "degrees": field("number", "Absolute straighten angle in degrees (-45 to 45).", [
                    "minimum": .double(minStraighten),
                    "maximum": .double(maxStraighten),
                ]),
                "by": field("number", "Relative angle delta in degrees; result must stay within -45..45.", [
                    "minimum": .double(-(maxStraighten - minStraighten)),
                    "maximum": .double(maxStraighten - minStraighten),
                ]),
            ]),
            operation("preset", "Apply a user's preset by id from photo_catalog. Only light, whiteBalance, curves, color, detail (excluding depth blur), denoise, lut and lens groups are applied; masks, retouch, healing and leaks are left out and reported.", [
                "id": field("string", "Preset id from photo_catalog."),
            ], required: ["id"]),
        ]
    }()

    /** Field list per `photo_edit` operation name, for validation and schema parity tests. */
    static let editOperationFields: [String: [String]] = {
        var out: [String: [String]] = [:]
        for case .object(let o) in editOperations {
            guard case .object(let p)? = o["properties"],
                  case .object(let op)? = p["op"],
                  case .array(let names)? = op["enum"],
                  case .string(let name)? = names.first else { continue }
            out[name] = p.keys.sorted()
        }
        return out
    }()

    // MARK: - Tool specifications (appended at the end of `AssistantCatalog.tools`)

    static func toolSpecs(instanceProperty: AssistantJSON, pictureRule: String, dataNotice: String) -> [AssistantToolSpec] {
        [
            AssistantToolSpec(
                name: "photo_state",
                title: "Open Photo State",
                description: "Inspect the photo currently open in RawBoy Pro (works even when another mode is shown in the window): returns its photo token, file name (never full path), pixel size, output size, lens, ISO, whether it is RAW, busy flag, revision, whether Claude's newest edit can be undone, OK for Claude status, white balance (always with as-shot defaults), every setting differing from as-shot defaults, and counts only (never contents) of masks, Censor, healing, retouch, leaks, flares, effects, depth blur and imprint. Never returns location, serial numbers or owner names. \(pictureRule) \(dataNotice)",
                readOnly: true,
                destructive: false,
                idempotent: true,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                    ]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_catalog",
                title: "Photo Editing Catalog",
                description: "List every whitelisted develop setting photo_edit accepts (with section, type, unit, range, default and relative support), tone mappers, film stocks, bundled looks and user LUTs (id and name), crop aspects, and the user's saved presets (id, name, applied groups and any groups that would be omitted). Omit 'kind' to fetch all sections, or pass 'kind' for one section. \(dataNotice)",
                readOnly: true,
                destructive: false,
                idempotent: true,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "kind": .object([
                            "type": .string("string"),
                            "enum": .array(photoCatalogKinds.map { .string($0) }),
                            "description": .string("Optional catalog section to read; omit for all sections."),
                        ]),
                    ]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_edit",
                title: "Edit Open Photo",
                description: "Apply an ordered list of whitelisted develop operations ('set', 'auto', 'white_balance_auto', 'reset', 'crop', 'rotate', 'flip', 'straighten', 'preset') to the photo open in RawBoy Pro as ONE labelled undo step ('Undo Claude: <label>'). Requires 'photo' token and 'expected_revision' from photo_state/rawboy_status (returns 'stale' if the photo or revision changed). Never touches Censor, healing, masks, portrait/face retouch, leaks, film leaks, flares, light effects, imprint, depth blur, scale or switched-off sections. Unknown fields or out-of-range values fail without changing anything; LUTs and film stocks are verified to load before applying. Never switches window mode; waits up to 5 s if the user is dragging a slider. \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photo": .object([
                            "type": .string("string"),
                            "description": .string("Photo token from photo_state or rawboy_status."),
                        ]),
                        "expected_revision": .object([
                            "type": .string("integer"),
                            "description": .string("Revision number from the latest photo_state, rawboy_status, photo_edit or photo_undo response."),
                        ]),
                        "label": .object([
                            "type": .string("string"),
                            "maxLength": .int(maxLabelLength),
                            "description": .string("Short single-line description shown in the Edit menu ('Undo Claude: <label>') and status bar (max \(maxLabelLength) chars)."),
                        ]),
                        "operations": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(maxPhotoOperations),
                            "description": .string("Ordered operations applied atomically on one copy of the photo's DevelopParams."),
                            "items": .object(["anyOf": .array(editOperations)]),
                        ]),
                    ]),
                    "required": .array([.string("photo"), .string("expected_revision"), .string("label"), .string("operations")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_undo",
                title: "Undo Assistant Photo Edit",
                description: "Undo the newest edit step on the open photo in RawBoy Pro, ONLY if that newest step was made by Claude (never undoes the user's own edits). Requires 'photo' token and 'expected_revision'. Never brings back a state with changed Censor, healing, masks or other protected fields. \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photo": .object([
                            "type": .string("string"),
                            "description": .string("Photo token from photo_state or rawboy_status."),
                        ]),
                        "expected_revision": .object([
                            "type": .string("integer"),
                            "description": .string("Revision number from the latest photo_state, rawboy_status or photo_edit response."),
                        ]),
                    ]),
                    "required": .array([.string("photo"), .string("expected_revision")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_export",
                title: "Export Open Photo",
                description: "Start a background job that exports a snapshot of the open photo's current edits into an approved folder (returns 'needs_approval' for unapproved folders). Picks a free file name and never replaces existing files (writes to a temporary name in the folder, then moves atomically without overwriting). Waits for healing and portrait retouch as Pro's export does, preserves EXIF as the app's exports do (never putting EXIF/location in the answer), and never changes the user's remembered export settings, lastExport or export button. Reports whether the photo lacks an OK for Claude mark. Track/cancel via rawboy_jobs. \(pictureRule) \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photo": .object([
                            "type": .string("string"),
                            "description": .string("Photo token from photo_state or rawboy_status."),
                        ]),
                        "folder": .object([
                            "type": .string("string"),
                            "description": .string("Absolute path to an approved destination folder."),
                        ]),
                        "format": .object([
                            "type": .string("string"),
                            "enum": .array(photoExportFormats.map { .string($0) }),
                            "description": .string("Output format: 'jpeg' (default), 'heic' or 'tiff'."),
                        ]),
                        "quality": .object([
                            "type": .string("integer"),
                            "minimum": .int(photoExportQualityMin),
                            "maximum": .int(photoExportQualityMax),
                            "description": .string("Lossy quality for 'jpeg' or 'heic' (1 to 100, default 92). Not valid for 'tiff'."),
                        ]),
                        "bit_depth": .object([
                            "type": .string("integer"),
                            "enum": .array(photoExportTiffBits.map { .int($0) }),
                            "description": .string("Bits per sample for 'tiff' (8 or 16, default 16). Only valid for 'tiff'."),
                        ]),
                        "long_side": .object([
                            "type": .string("integer"),
                            "minimum": .int(photoExportLongSideMin),
                            "maximum": .int(photoExportLongSideMax),
                            "description": .string("Optional maximum long side in pixels (64 to 20000); omit for full resolution."),
                        ]),
                        "name": .object([
                            "type": .string("string"),
                            "maxLength": .int(maxExportNameLength),
                            "description": .string("Optional base file name without extension (max \(maxExportNameLength) chars; defaults to '<source>-rawboy')."),
                        ]),
                    ]),
                    "required": .array([.string("photo"), .string("folder")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_look",
                title: "Look at Marked Photo",
                description: "Return one sRGB JPEG (without metadata or file names, long side at most \(photoLookMaxSide) px) of either the photo open in RawBoy Pro ('photo' token) OR a photo in RawBoy Auto's batch ('path' absolute path) — pass exactly one of 'photo' or 'path'. Works ONLY when Settings › Claude › Pictures is set to marked and the photo has a valid OK for Claude mark on this Mac. Waits for healing, AI denoise and portrait retouch to be in the picture as an export does; refuses if they cannot finish in time, if the mark is missing or invalidated, if the file changed, or if the photo changed/closed while rendering. Optional 'region' ([left, top, right, bottom] fractions of the output) zooms into part of the marked photo. \(pictureRule) \(dataNotice)",
                readOnly: true,
                destructive: false,
                idempotent: true,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photo": .object([
                            "type": .string("string"),
                            "description": .string("Photo token of the photo open in RawBoy Pro (from photo_state or rawboy_status). Mutually exclusive with 'path'."),
                        ]),
                        "path": .object([
                            "type": .string("string"),
                            "description": .string("Absolute path of an analysed photo in RawBoy Auto's batch (from photo_batch). Mutually exclusive with 'photo'."),
                        ]),
                        "expected_revision": .object([
                            "type": .string("integer"),
                            "description": .string("Optional revision number (only valid with 'photo'); returns 'stale' if the open Pro photo changed."),
                        ]),
                        "long_side": .object([
                            "type": .string("integer"),
                            "minimum": .int(photoLookMinSide),
                            "maximum": .int(photoLookMaxSide),
                            "description": .string("Maximum long side in pixels (\(photoLookMinSide) to \(photoLookMaxSide), default \(photoLookMaxSide))."),
                        ]),
                        "region": .object([
                            "type": .string("array"),
                            "minItems": .int(4),
                            "maxItems": .int(4),
                            "items": .object(["type": .string("number"), "minimum": .double(0), "maximum": .double(1)]),
                            "description": .string("Optional [left, top, right, bottom] fractions (0..1) of the output image for a closer look (inside the marked region by construction)."),
                        ]),
                    ]),
                    "additionalProperties": .bool(false),
                ])
            ),
        ]
    }
}
