import Foundation

/**
 * Foundation-only constants and MCP JSON Schemas for multi-photo tools (`photo_list`, `photo_describe`,
 * `photo_rate`, `photo_rate_undo`, `photo_open`, `photo_batch`, `photo_batch_add`, `photo_batch_edit`,
 * `photo_batch_export`).
 *
 * Compiled into `rawboy-mcp`, `RawBoyDesktop` and `RawBoyEngineTestsMac` so schemas and validation
 * share one source of truth.
 */
enum AssistantPhotoBatchSchema {
    static let maxListLimit = 200
    static let maxDescribePhotos = 100
    static let maxRatePhotos = 200
    static let maxBatchPageLimit = 200
    static let maxBatchAddPhotos = 300
    static let maxBatchEditPhotos = 200
    static let maxBatchExportPhotos = 200

    static let flagValues = ["pick", "reject", "none"]
    static let importModes = ["looks", "film", "plain"]

    struct AutoAdjustSpec: Equatable, Sendable {
        let name: String
        let min: Double
        let max: Double
        let description: String
    }

    /**
     * Whitelisted Auto adjustment sliders for `photo_batch_edit`'s `adjust` object (absolute values).
     * Ranges match `Adjustments.*Range` in `RawBoyEngine` (verified in `AssistantPhotoBatchTests`).
     * Retouch, crop, rotation and straighten are intentionally excluded.
     */
    static let autoAdjustSpecs: [AutoAdjustSpec] = [
        AutoAdjustSpec(name: "brightness", min: -100, max: 100, description: "Brightness offset (-100 to 100; ±100 = ±3 EV)."),
        AutoAdjustSpec(name: "contrast", min: -50, max: 50, description: "Contrast offset (-50 to 50)."),
        AutoAdjustSpec(name: "luma_contrast", min: -50, max: 50, description: "Luminance-only contrast offset (-50 to 50)."),
        AutoAdjustSpec(name: "warmth", min: -100, max: 100, description: "Warmth shift (-100 to 100; cooler to warmer)."),
        AutoAdjustSpec(name: "tint", min: -50, max: 50, description: "Green-magenta tint offset (-50 to 50; + is magenta)."),
        AutoAdjustSpec(name: "saturation", min: -100, max: 100, description: "Saturation offset (-100 to 100; -100 is monochrome)."),
        AutoAdjustSpec(name: "grain", min: -50, max: 50, description: "Grain offset (-50 to 50)."),
        AutoAdjustSpec(name: "denoise", min: -100, max: 100, description: "Denoise offset (-100 to 100)."),
        AutoAdjustSpec(name: "ai_denoise", min: 0, max: 100, description: "Experimental AI denoise blend (0 to 100)."),
    ]

    static let autoAdjustByName: [String: AutoAdjustSpec] = Dictionary(
        uniqueKeysWithValues: autoAdjustSpecs.map { ($0.name, $0) }
    )
    static let autoAdjustNames: [String] = autoAdjustSpecs.map(\.name)
    static let strengthMin = 0.0
    static let strengthMax = 100.0

    /** Tool definitions appended at the end of `AssistantCatalog.tools`. */
    static func toolSpecs(instanceProperty: AssistantJSON, pictureRule: String, dataNotice: String) -> [AssistantToolSpec] {
        var adjustProps: [String: AssistantJSON] = [:]
        for spec in autoAdjustSpecs {
            adjustProps[spec.name] = .object([
                "type": .string("number"),
                "minimum": .double(spec.min),
                "maximum": .double(spec.max),
                "description": .string(spec.description),
            ])
        }

        return [
            AssistantToolSpec(
                name: "photo_list",
                title: "List Photos in Folder",
                description: "List photos in an approved folder (returns 'needs_approval' and shows a prompt in the window if not yet approved). Groups RAW+JPEG pairs into one photo by RawBoy Viewer's rules, reports capture date (EXIF or file date, stating which), stars (0-5), flag (pick/reject/none), whether edited in Pro or Auto, OK for Claude status, and whether the file is online-only in the cloud (never downloads cloud placeholders). Never returns GPS locations or serial numbers. Compact paged rows (up to \(maxListLimit) per call); reports if the folder hit the scan limit. Never switches window mode. \(pictureRule) \(dataNotice)",
                readOnly: true,
                destructive: false,
                idempotent: true,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "folder": .object([
                            "type": .string("string"),
                            "description": .string("Absolute path to an approved folder."),
                        ]),
                        "subfolders": .object([
                            "type": .string("boolean"),
                            "description": .string("Include subfolders recursively (default false; skips hidden folders, packages, _bin and symlinks outside the folder)."),
                        ]),
                        "min_stars": .object([
                            "type": .string("integer"),
                            "minimum": .int(0),
                            "maximum": .int(5),
                            "description": .string("Optional minimum star rating filter (0 to 5)."),
                        ]),
                        "flag": .object([
                            "type": .string("string"),
                            "enum": .array(flagValues.map { .string($0) }),
                            "description": .string("Optional flag filter: 'pick', 'reject' or 'none' (unflagged)."),
                        ]),
                        "edited": .object([
                            "type": .string("boolean"),
                            "description": .string("Optional filter: true for photos edited in Pro or Auto, false for unedited photos."),
                        ]),
                        "offset": .object([
                            "type": .string("integer"),
                            "minimum": .int(0),
                            "description": .string("Zero-based row offset for pagination (default 0)."),
                        ]),
                        "limit": .object([
                            "type": .string("integer"),
                            "minimum": .int(1),
                            "maximum": .int(maxListLimit),
                            "description": .string("Maximum rows to return (1 to \(maxListLimit), default \(maxListLimit))."),
                        ]),
                    ]),
                    "required": .array([.string("folder")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_describe",
                title: "Describe Photos Locally",
                description: "Start a background job that describes up to \(maxDescribePhotos) photos in structured words using the local vision model on this Mac, one at a time from a small copy (embedded preview or small develop). No picture ever leaves the Mac or appears in the answer. Each path must lie in an approved folder or already be in Auto's batch; online-only cloud files are never downloaded and fail per photo. Leaves out free-text 'note' whenever a photo's edits have Censor or its sidecar cannot be read (unless Describe freely is on in Settings › Claude). Results and failures are reported per photo; cancelling via rawboy_jobs keeps the partial results completed so far. Never switches window mode. \(pictureRule) \(dataNotice)",
                readOnly: true,
                destructive: false,
                idempotent: true,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photos": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(maxDescribePhotos),
                            "items": .object(["type": .string("string")]),
                            "description": .string("1 to \(maxDescribePhotos) absolute photo file paths in approved folders or Auto's batch."),
                        ]),
                    ]),
                    "required": .array([.string("photos")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_rate",
                title: "Rate and Flag Photos",
                description: "Write star ratings (0 to 5) and/or flags ('pick', 'reject', 'none') to XMP sidecars for up to \(maxRatePhotos) photos in approved folders or Auto's batch, using RawBoy Viewer's own XMP functions so every other field in existing sidecars stays intact. Never touches photo files and never deletes, moves, renames or bins any file. By default ('replace_existing': false), any photo that already has a rating or flag Claude did not set itself is left untouched and named; pass 'replace_existing': true ONLY when the user explicitly asked to change their own ratings. Flushes pending Browse, Pro and Auto writes before reading, re-reads right before each atomic write, and fails per photo if the sidecar changed in between or cannot be parsed. Never switches window mode. \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photos": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(maxRatePhotos),
                            "description": .string("1 to \(maxRatePhotos) rating rows; each must specify 'path' and at least one of 'stars' or 'flag' (reject cannot have stars > 0)."),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "path": .object([
                                        "type": .string("string"),
                                        "description": .string("Absolute photo file path in an approved folder or Auto's batch."),
                                    ]),
                                    "stars": .object([
                                        "type": .string("integer"),
                                        "minimum": .int(0),
                                        "maximum": .int(5),
                                        "description": .string("Star rating from 0 to 5."),
                                    ]),
                                    "flag": .object([
                                        "type": .string("string"),
                                        "enum": .array(flagValues.map { .string($0) }),
                                        "description": .string("Culling flag: 'pick', 'reject' or 'none'."),
                                    ]),
                                ]),
                                "required": .array([.string("path")]),
                                "additionalProperties": .bool(false),
                            ]),
                        ]),
                        "replace_existing": .object([
                            "type": .string("boolean"),
                            "description": .string("Pass true ONLY when the user explicitly asked to overwrite their own existing ratings or flags (default false)."),
                        ]),
                    ]),
                    "required": .array([.string("photos")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_rate_undo",
                title: "Undo Last Assistant Photo Ratings",
                description: "Take back Claude's own last photo_rate call: each photo reverts to its previous rating/flag ONLY while its sidecar still holds the exact rating/flag Claude set; any photo the user changed since is left untouched and named. Ratings set before an app restart count as the user's own. Never deletes sidecars or photo files and never switches window mode. \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                    ]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_open",
                title: "Open Photo in Pro",
                description: "Open a photo (absolute path in an approved folder or Auto's batch) in RawBoy Pro the way the user does. This tool switches the window to Pro mode. Refused with 'app_busy' while a photo is loading or exporting or while a slider is dragged, refused when the currently open photo has unsaved edits that could not be saved to its sidecar, and refuses online-only cloud placeholders without downloading them. Answers once the photo is open with its photo token, revision and state as photo_state returns them. \(pictureRule) \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "path": .object([
                            "type": .string("string"),
                            "description": .string("Absolute path to the photo file to open in RawBoy Pro."),
                        ]),
                    ]),
                    "required": .array([.string("path")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_batch",
                title: "Inspect Auto Batch",
                description: "Inspect the photos currently in RawBoy Auto's batch as compact paged rows (up to \(maxBatchPageLimit) per call): path, status, mode, active look id, strength, non-default adjustments, whether it carries Pro edits, and OK for Claude status. Optionally pass 'include_looks': true to also list all available Auto looks and film looks by id and name. Never switches window mode. \(pictureRule) \(dataNotice)",
                readOnly: true,
                destructive: false,
                idempotent: true,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "offset": .object([
                            "type": .string("integer"),
                            "minimum": .int(0),
                            "description": .string("Zero-based row offset for pagination (default 0)."),
                        ]),
                        "limit": .object([
                            "type": .string("integer"),
                            "minimum": .int(1),
                            "maximum": .int(maxBatchPageLimit),
                            "description": .string("Maximum rows to return (1 to \(maxBatchPageLimit), default \(maxBatchPageLimit))."),
                        ]),
                        "include_looks": .object([
                            "type": .string("boolean"),
                            "description": .string("Include all available Auto looks and film looks by id and name (default false)."),
                        ]),
                    ]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_batch_add",
                title: "Add Photos to Auto Batch",
                description: "Add up to \(maxBatchAddPhotos) photos (pass either 'photos' or an approved 'folder', never both) to RawBoy Auto's batch as 'looks', 'film' or 'plain' (As is), without switching the window's mode. Photos already in Auto's batch stay untouched. Never downloads online-only cloud files. \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photos": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(maxBatchAddPhotos),
                            "items": .object(["type": .string("string")]),
                            "description": .string("1 to \(maxBatchAddPhotos) absolute photo file paths in approved folders. Mutually exclusive with 'folder'."),
                        ]),
                        "folder": .object([
                            "type": .string("string"),
                            "description": .string("Absolute path to an approved folder of photos (at most \(maxBatchAddPhotos) photos). Mutually exclusive with 'photos'."),
                        ]),
                        "as": .object([
                            "type": .string("string"),
                            "enum": .array(importModes.map { .string($0) }),
                            "description": .string("How to import the photos: 'looks' (auto develop + suggested LUT look), 'film' (auto develop + suggested film stock) or 'plain' (As is, sidecars only)."),
                        ]),
                    ]),
                    "required": .array([.string("as")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_batch_edit",
                title: "Edit Auto Batch Photos",
                description: "Edit looks, film looks, strength and/or Auto slider adjustments (absolute values; never Retouch) on up to \(maxBatchEditPhotos) photos in RawBoy Auto's batch (pass either 'photos' or 'all': true, never both). Each changed photo gets ONE undo step of its own in Auto and saves via Auto's sidecar persistence. Photos with edits from Pro keep their Pro edits (look changes are skipped and named; adjustments still apply). Photos not analysed yet, exporting or failed are left out and named. Never empties the batch, removes a photo or resets; refuses any per-photo change that would alter Censor, healing, blemish/bump removal, masks, portrait/face/skin retouch, leaks, film leaks, flares, light effects, imprint, depth blur, disabled sections, crop, turns, perspective or scale. Never switches window mode. \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photos": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(maxBatchEditPhotos),
                            "items": .object(["type": .string("string")]),
                            "description": .string("1 to \(maxBatchEditPhotos) absolute paths of photos in Auto's batch. Mutually exclusive with 'all'."),
                        ]),
                        "all": .object([
                            "type": .string("boolean"),
                            "description": .string("Set to true to target all photos in Auto's batch. Mutually exclusive with 'photos'."),
                        ]),
                        "look": .object([
                            "type": .string("string"),
                            "description": .string("Auto look id from photo_batch(include_looks: true); switches to Looks mode. Mutually exclusive with 'film_look'."),
                        ]),
                        "film_look": .object([
                            "type": .string("string"),
                            "description": .string("Auto film look id from photo_batch(include_looks: true); switches to Film mode. Mutually exclusive with 'look'."),
                        ]),
                        "strength": .object([
                            "type": .string("number"),
                            "minimum": .double(strengthMin),
                            "maximum": .double(strengthMax),
                            "description": .string("Look strength (0 to 100)."),
                        ]),
                        "adjust": .object([
                            "type": .string("object"),
                            "description": .string("Absolute values for Auto sliders (never Retouch, crop, rotation or straighten)."),
                            "properties": .object(adjustProps),
                            "additionalProperties": .bool(false),
                        ]),
                        "label": .object([
                            "type": .string("string"),
                            "maxLength": .int(AssistantPhotoSchema.maxLabelLength),
                            "description": .string("Short single-line description shown in the status line and Auto's Undo menu (max \(AssistantPhotoSchema.maxLabelLength) chars)."),
                        ]),
                    ]),
                    "required": .array([.string("label")]),
                    "additionalProperties": .bool(false),
                ])
            ),
            AssistantToolSpec(
                name: "photo_batch_export",
                title: "Export Auto Batch Photos",
                description: "Start a background job that exports snapshots of analysed photos from RawBoy Auto's batch (pass either 'photos' or 'all': true, never both) into an approved folder using the same non-overwriting export path as photo_export. Picks free file names, never replaces existing files, never changes the user's remembered export settings, Auto's export state or lastAutoExport, and refuses with 'app_busy' while the user's Auto or Pro batch export runs. Reports progress, per-photo failures, how many exported photos lacked an OK for Claude mark, and keeps finished exports if cancelled via rawboy_jobs. Never switches window mode. \(pictureRule) \(dataNotice)",
                readOnly: false,
                destructive: false,
                idempotent: false,
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "instance": instanceProperty,
                        "photos": .object([
                            "type": .string("array"),
                            "minItems": .int(1),
                            "maxItems": .int(maxBatchExportPhotos),
                            "items": .object(["type": .string("string")]),
                            "description": .string("1 to \(maxBatchExportPhotos) absolute paths of photos in Auto's batch. Mutually exclusive with 'all'."),
                        ]),
                        "all": .object([
                            "type": .string("boolean"),
                            "description": .string("Set to true to export all analysed photos in Auto's batch. Mutually exclusive with 'photos'."),
                        ]),
                        "folder": .object([
                            "type": .string("string"),
                            "description": .string("Absolute path to an approved destination folder."),
                        ]),
                        "format": .object([
                            "type": .string("string"),
                            "enum": .array(AssistantPhotoSchema.photoExportFormats.map { .string($0) }),
                            "description": .string("Output format: 'jpeg' (default), 'heic' or 'tiff'."),
                        ]),
                        "quality": .object([
                            "type": .string("integer"),
                            "minimum": .int(AssistantPhotoSchema.photoExportQualityMin),
                            "maximum": .int(AssistantPhotoSchema.photoExportQualityMax),
                            "description": .string("Lossy quality for 'jpeg' or 'heic' (1 to 100, default 92). Not valid for 'tiff'."),
                        ]),
                        "bit_depth": .object([
                            "type": .string("integer"),
                            "enum": .array(AssistantPhotoSchema.photoExportTiffBits.map { .int($0) }),
                            "description": .string("Bits per sample for 'tiff' (8 or 16, default 16). Only valid for 'tiff'."),
                        ]),
                        "long_side": .object([
                            "type": .string("integer"),
                            "minimum": .int(AssistantPhotoSchema.photoExportLongSideMin),
                            "maximum": .int(AssistantPhotoSchema.photoExportLongSideMax),
                            "description": .string("Optional maximum long side in pixels (64 to 20000); omit for full resolution."),
                        ]),
                    ]),
                    "required": .array([.string("folder")]),
                    "additionalProperties": .bool(false),
                ])
            ),
        ]
    }
}
