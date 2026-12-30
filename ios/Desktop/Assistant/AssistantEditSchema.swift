import Foundation

/**
 * What `video_edit`'s operations take, for the client: it knows nothing about them but this. Foundation only, for the helper;
 * a test holds the fields and values against `AssistantEdits` and the editor's own types.
 */
enum AssistantEditSchema {
    private typealias Fields = [String: AssistantJSON]

    private static func field(_ type: String, _ text: String, _ more: Fields = [:]) -> AssistantJSON {
        .object(["type": .string(type), "description": .string(text)].merging(more) { _, new in new })
    }
    private static func number(_ text: String, _ min: Double? = nil, _ max: Double? = nil) -> AssistantJSON {
        var more: Fields = [:]
        if let min { more["minimum"] = .double(min) }
        if let max { more["maximum"] = .double(max) }
        return field("number", text, more)
    }
    private static func one(of values: [String], _ text: String) -> AssistantJSON {
        field("string", text, ["enum": .array(values.map { .string($0) })])
    }
    private static func object(_ text: String, _ fields: Fields, required: [String] = []) -> AssistantJSON {
        field("object", text, ["properties": .object(fields), "required": .array(required.map { .string($0) }), "additionalProperties": .bool(false)])
    }
    private static func operation(_ name: String, _ text: String, _ fields: Fields, required: [String]) -> AssistantJSON {
        object(text, fields.merging(["op": .object(["type": .string("string"), "enum": .array([.string(name)])])]) { _, new in new }, required: ["op"] + required)
    }

    private static let clip = field("string", "Clip id, or \"$name\" of an earlier operation.")
    private static let version = field("string", "Version id or \"$name\"; left out = the main edit.")
    private static let name = field("string", "Names what this makes, for later operations of the same call: \"reel\" is then \"$reel\". Letters, digits, _ and -.")

    static let operations: [AssistantJSON] = [
        operation("keep_ranges", "Keeps only these parts of a video clip and closes the gaps. The way to cut pauses: pass what stays, not what goes.", [
            "clip": clip,
            "ranges": .object([
                "type": .string("array"), "minItems": .int(1),
                "description": .string("[from, to] pairs in source seconds, inside the clip's source_in to source_out."),
                "items": .object(["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .int(2), "maxItems": .int(2)]),
            ]),
            "as": name,
        ], required: ["clip", "ranges"]),
        operation("split", "Cuts a clip in two. 'as' names the second part.", [
            "clip": clip, "at": number("Source seconds, inside the clip."), "as": name,
        ], required: ["clip", "at"]),
        operation("trim", "Moves a clip's start or end within its file.", [
            "clip": clip, "from": number("New start in source seconds.", 0), "to": number("New end in source seconds.", 0),
        ], required: ["clip"]),
        operation("move", "Moves a clip before another one, or to the end.", [
            "clip": clip, "before": field("string", "Clip id or \"$name\"."), "to_end": field("boolean", "true, instead of 'before'."),
        ], required: ["clip"]),
        operation("remove", "Takes clips, titles, overlays or sounds off the timeline. Files stay.", [
            "ids": .object(["type": .string("array"), "minItems": .int(1), "items": .object(["type": .string("string")])]),
        ], required: ["ids"]),
        operation("hide", "Hides or shows a clip, title or overlay, in one version or in the main edit.", [
            "clip": field("string", "Id of a clip, title or overlay, or \"$name\"."), "hidden": field("boolean", "true hides it."), "version": version,
        ], required: ["clip", "hidden"]),
        operation("speed", "Changes how fast a clip plays, or how long it lasts (photos and freeze frames: 'length' only).", [
            "clip": clip,
            "speed": number("1 = as recorded.", 0.1, 20),
            "length": number("Seconds on the timeline, instead of 'speed'."),
            "ramp": object("A speed that changes along the clip.", [
                "shape": one(of: ["none", "slowMiddle", "slowEnd", "slowStart", "fastMiddle"], "none = the same speed throughout."),
                "factor": number("Speed of the slow or fast part against the rest.", 0.1, 5),
            ], required: ["shape"]),
        ], required: ["clip"]),
        operation("transition", "How a clip comes in over the one before it. The two overlap, so the video gets shorter by 'seconds'.", [
            "clip": clip,
            "kind": one(of: ["cut", "fade", "dip", "white", "push", "wipe", "zoom", "leak", "flare"], "cut = none."),
            "seconds": number("At most half of either clip is used.", 0.1, 3),
        ], required: ["clip", "kind"]),
        operation("grade", "Changes the colours of clips. Only the fields given change.", [
            "clips": .object(["type": .string("array"), "minItems": .int(1), "items": .object(["type": .string("string")]), "description": .string("Clip ids; or use 'all'.")]),
            "all": field("boolean", "true = every clip."),
            "source": one(of: ["auto", "rec709", "appleLog", "hlg", "sLog3Cine", "sLog3", "fLog", "fLog2", "nLog"], "How the file was recorded. Not with 'all'."),
            "kind": one(of: ["original", "plain", "look", "film"], "look and film need 'choice'."),
            "choice": field("string", "Look or film stock id from video_catalog."),
            "strength": number("Of the look or film.", 0, 1),
            "exposure_ev": number("Stops.", -3, 3),
            "contrast": number("1 = unchanged.", 0.6, 1.6),
            "highlights": number("0 = unchanged.", -1, 1),
            "shadows": number("0 = unchanged.", -1, 1),
            "temperature": number("+ is warmer.", -1, 1),
            "tint": number("+ is more magenta.", -1, 1),
            "saturation": number("1 = unchanged, 0 = grey.", 0, 2),
            "grain": number("0 = none.", 0, 1),
        ], required: []),
        operation("title", "Adds words, or changes a title when 'id' is given. A new one needs text, style, start and seconds, and is placed clear of app buttons and captions unless 'place' is given.", [
            "id": field("string", "Title to change."),
            "text": field("string", "Up to 500 characters; line breaks are kept."),
            "style": one(of: ["plain", "headline", "lowerThird", "caption", "typewriter", "box"], "How it looks."),
            "start": number("Timeline seconds.", 0),
            "seconds": number("How long it shows.", 0.5, 20),
            "place": object("Centre and width as fractions of the picture, from its top left.", [
                "x": number("Centre.", 0, 1), "y": number("Centre.", 0, 1), "width": number("Of the text box.", 0.05, 1),
            ]),
            "move": one(of: ["none", "fade", "rise", "letters"], "How it comes in."),
            "scale": number("1 = the style's own size.", 0.3, 4),
            "colour": field("string", "Like #FFFFFF."),
            "version": field("string", "Sets 'place' in this version only."),
            "as": name,
        ], required: []),
        operation("sound", "Volume and fades of a sound ('id') or of a clip's own sound ('clip').", [
            "id": field("string", "Sound id."), "clip": clip,
            "volume": number("1 = as recorded.", 0, 1.5),
            "fade_in": number("Seconds; a clip's at most 5.", 0, 10),
            "fade_out": number("Seconds; a clip's at most 5.", 0, 10),
        ], required: []),
        operation("framing", "Which part of a clip's picture is shown, and what fills the rest.", [
            "clip": clip, "version": version,
            "crop": object("The part shown.", [
                "zoom": number("1 = as large as fits.", 1, 4), "center_x": number("0 = left, 1 = right.", 0, 1), "center_y": number("0 = top, 1 = bottom.", 0, 1),
            ]),
            "fill": one(of: ["crop", "blur", "colour"], "crop fills the frame; blur and colour show the whole picture over a background."),
        ], required: ["clip"]),
        operation("version", "Adds a version of the video in another shape, such as 1080 x 1920.", [
            "name": field("string", "Up to 80 characters."),
            "width": field("integer", "Even pixels.", ["minimum": .int(16), "maximum": .int(7680)]),
            "height": field("integer", "Even pixels.", ["minimum": .int(16), "maximum": .int(7680)]),
            "as": name,
        ], required: ["name", "width", "height"]),
        operation("captions", "Switches captions in the picture on or off and sets their look. They need transcripts (video_analyse).", [
            "on": field("boolean", "Written into the picture."),
            "style": one(of: ["outline", "film", "panel", "bold"], "How they look."),
            "y": number("Height in the picture, 0 = top.", 0.03, 0.97),
            "highlight": field("boolean", "Marks the word being said."),
            "scale": number("1 = normal size.", 0.5, 2),
            "version": field("string", "Sets 'y' in this version only."),
        ], required: ["on"]),
        operation("marker", "Adds, names or removes a marker.", [
            "at": number("Timeline seconds.", 0), "name": field("string", "Up to 120 characters."), "remove": field("boolean", "true removes the marker there."),
        ], required: ["at"]),
        operation("auto_cover", "Switches Auto Cover on, or widens its parts to a superset. Never narrows, lowers or switches off Auto Cover, and never changes Detection or Bare skin only. Signs and other things are covered by the user by hand.", [
            "parts": one(of: ["intimate", "faces", "both"], "What Auto Cover searches for. When Auto Cover is already on, must be a superset of today's parts."),
            "look": one(of: ["blur", "leak", "flare"], "Cover look. Only allowed when Auto Cover is off now; cannot be changed once Auto Cover is on."),
        ], required: ["parts"]),
    ]

    /** The fields each operation takes, by its name. */
    static let fields: [String: [String]] = {
        var out: [String: [String]] = [:]
        for case .object(let o) in operations {
            guard case .object(let p)? = o["properties"], case .object(let op)? = p["op"], case .array(let names)? = op["enum"],
                  case .string(let name)? = names.first else { continue }
            out[name] = p.keys.sorted()
        }
        return out
    }()
}
