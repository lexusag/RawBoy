import Foundation

/**
 * Where a command's keys work. `app`: in every mode. `pro`: with a photo in Pro. `tools`: while any of Pro's tools is open. `video`: in Video mode.
 * The rest belong to one tool, or to the Look selector while it is over the photo.
 */
enum HotkeyScope: String, CaseIterable, Sendable {
    case app, pro, tools, masks, heal, censor, looks, video

    var title: String {
        switch self {
        case .app: return "Everywhere"
        case .pro: return "Pro"
        case .tools: return "Pro: in any tool"
        case .masks: return "Pro: in Masks"
        case .heal: return "Pro: in the Healing brush"
        case .censor: return "Pro: in Censor"
        case .looks: return "Pro: in Looks"
        case .video: return "Video"
        }
    }

    /** Whether both can be meant by one press. A tool's key may cover one of Pro's (E erases in Masks): the tool comes first. */
    func overlaps(_ other: HotkeyScope) -> Bool {
        if self == other || self == .app || other == .app { return true }
        let tools: Set<HotkeyScope> = [.masks, .heal, .censor, .looks]
        return (self == .tools && tools.contains(other)) || (other == .tools && tools.contains(self))
    }
}

/** Something a key can do. Its [id] is what saved key maps hold (and what scripts will call): never change or reuse one. */
struct HotkeyCommand: Hashable, Identifiable, Sendable {
    let id: String
    let label: String
    let scope: HotkeyScope
    /** The keys it has from the start. Without any, `KeyboardShortcuts.run` does it. */
    let keys: [Chord]
    /** Works while it is held down. */
    let hold: Bool

    init(_ id: String, _ label: String, _ scope: HotkeyScope, _ keys: [String], hold: Bool = false) {
        self.id = id
        self.label = label
        self.scope = scope
        self.keys = keys.compactMap(Chord.init(text:))
        self.hold = hold
    }

    /**
     * Everything in Pro and Video that can have a key. The web's and Windows' list is `web/src/hotkeys/commands.ts`: an id means the same in both
     * (`hotkeys.test.ts` there reads this file). Without an entry here a shortcut can't be changed, so new ones go here too.
     */
    static let all: [HotkeyCommand] = [
        HotkeyCommand("app.open", "Open", .app, ["Mod+o"]),
        HotkeyCommand("app.addFolder", "Add a folder to Auto", .app, ["Mod+Shift+o"]),
        HotkeyCommand("app.export", "Export", .app, ["Mod+e"]),
        HotkeyCommand("app.undo", "Undo", .app, ["Mod+z"]),
        HotkeyCommand("app.redo", "Redo", .app, ["Mod+Shift+z"]),
        HotkeyCommand("app.modePro", "Go to Pro", .app, ["Mod+1"]),
        HotkeyCommand("app.modeAuto", "Go to Auto", .app, ["Mod+2"]),
        HotkeyCommand("app.modeBrowse", "Go to Browse", .app, ["Mod+3"]),
        HotkeyCommand("app.modeVideo", "Go to Video", .app, ["Mod+4"]),
        HotkeyCommand("app.modePack", "Go to Pack", .app, ["Mod+5", "Mod+Shift+p"]),
        HotkeyCommand("app.newInstance", "New instance", .app, ["Mod+Shift+n"]),
        HotkeyCommand("app.help", "Help and shortcuts", .app, ["Mod+/"]),

        HotkeyCommand("pro.crop", "Crop & rotate", .pro, ["c"]),
        HotkeyCommand("pro.masks", "Masks", .pro, []),
        HotkeyCommand("pro.heal", "Healing brush", .pro, ["b"]),
        HotkeyCommand("pro.censor", "Censor", .pro, ["x"]),
        HotkeyCommand("pro.leaks", "Light leaks", .pro, []),
        HotkeyCommand("pro.effects", "Light effects", .pro, []),
        HotkeyCommand("pro.flares", "Lens flares", .pro, []),
        HotkeyCommand("pro.presets", "Presets", .pro, []),
        HotkeyCommand("pro.looks", "Looks", .pro, []),
        HotkeyCommand("pro.zoom", "100% at the pointer, or the whole photo", .pro, ["z"]),
        HotkeyCommand("pro.compare", "Compare with as shot", .pro, ["\\"]),
        HotkeyCommand("pro.split", "Before/after slider", .pro, ["y"]),
        HotkeyCommand("pro.photoOnly", "Photo only", .pro, ["f", "Tab"]),
        HotkeyCommand("pro.frame", "Frame colour", .pro, ["d"]),
        HotkeyCommand("pro.clipping", "Mark clipped highlights and shadows", .pro, []),
        HotkeyCommand("pro.exposureUp", "Exposure up 0.1 EV", .pro, ["="]),
        HotkeyCommand("pro.exposureDown", "Exposure down 0.1 EV", .pro, ["-"]),
        HotkeyCommand("pro.exposureUpMore", "Exposure up 1/3 EV", .pro, ["Shift+="]),
        HotkeyCommand("pro.exposureDownMore", "Exposure down 1/3 EV", .pro, ["Shift+-"]),
        HotkeyCommand("pro.exposureUpFine", "Exposure up 1/30 EV", .pro, ["Alt+="]),
        HotkeyCommand("pro.exposureDownFine", "Exposure down 1/30 EV", .pro, ["Alt+-"]),
        HotkeyCommand("pro.exposureReset", "Exposure back to the photo’s own", .pro, ["0"]),
        HotkeyCommand("pro.autoDev", "Auto Dev", .pro, []),
        HotkeyCommand("pro.reset", "Reset all", .pro, []),
        HotkeyCommand("pro.copyEdits", "Copy edits (twice: choose which)", .pro, ["Mod+c"]),
        HotkeyCommand("pro.pasteEdits", "Paste edits", .pro, ["Mod+v"]),
        HotkeyCommand("pro.copyPrevious", "Copy previous photo’s edits", .pro, ["Shift+c"]),
        HotkeyCommand("pro.toAuto", "To Auto with these edits", .pro, ["e", "Mod+Shift+a"]),
        HotkeyCommand("pro.rotateLeft", "Rotate left", .pro, ["Mod+["]),
        HotkeyCommand("pro.rotateRight", "Rotate right", .pro, ["Mod+]"]),
        HotkeyCommand("pro.flipHorizontal", "Flip horizontal", .pro, []),
        HotkeyCommand("pro.flipVertical", "Flip vertical", .pro, []),
        HotkeyCommand("pro.previousPhoto", "Previous photo", .pro, ["ArrowLeft"]),
        HotkeyCommand("pro.nextPhoto", "Next photo", .pro, ["ArrowRight"]),
        HotkeyCommand("pro.selectAll", "Select all photos in the filmstrip", .pro, ["Mod+a"]),

        HotkeyCommand("tools.smaller", "Smaller brush", .tools, ["["]),
        HotkeyCommand("tools.larger", "Larger brush", .tools, ["]"]),
        HotkeyCommand("tools.delete", "Delete the selected stroke or shape", .tools, ["Delete", "Backspace"]),
        HotkeyCommand("tools.pan", "Hold to pan", .tools, ["Space"], hold: true),

        HotkeyCommand("masks.brush", "Brush", .masks, ["b"]),
        HotkeyCommand("masks.erase", "Erase", .masks, ["e"]),
        HotkeyCommand("masks.move", "Move", .masks, ["v"]),

        HotkeyCommand("heal.heal", "Heal", .heal, ["1"]),
        HotkeyCommand("heal.clone", "Clone", .heal, ["2"]),
        HotkeyCommand("heal.spot", "Spot", .heal, ["3"]),
        HotkeyCommand("heal.softer", "Softer feather", .heal, ["Shift+]"]),
        HotkeyCommand("heal.harder", "Harder feather", .heal, ["Shift+["]),
        HotkeyCommand("heal.pins", "Show or hide pins", .heal, ["h"]),
        HotkeyCommand("heal.spots", "Visualize Spots", .heal, ["v"]),

        HotkeyCommand("censor.ellipse", "Ellipse", .censor, ["o"]),
        HotkeyCommand("censor.rectangle", "Rectangle", .censor, ["r"]),
        HotkeyCommand("censor.stripe", "Stripe", .censor, ["s"]),
        HotkeyCommand("censor.paint", "Paint", .censor, ["p"]),
        HotkeyCommand("censor.erase", "Erase", .censor, ["e"]),
        HotkeyCommand("censor.pick", "Pick a colour", .censor, ["i"]),
        HotkeyCommand("censor.cover", "Show cover", .censor, ["m"]),

        HotkeyCommand("looks.previous", "Previous page", .looks, ["ArrowLeft"]),
        HotkeyCommand("looks.next", "Next page", .looks, ["ArrowRight"]),

        HotkeyCommand("video.play", "Play or pause", .video, ["Space"]),
        HotkeyCommand("video.playBackwards", "Play backwards", .video, ["j"]),
        HotkeyCommand("video.stop", "Stop", .video, ["k"]),
        HotkeyCommand("video.playForwards", "Play forwards", .video, ["l"]),
        HotkeyCommand("video.previousFrame", "One frame back", .video, ["ArrowLeft"]),
        HotkeyCommand("video.nextFrame", "One frame forward", .video, ["ArrowRight"]),
        HotkeyCommand("video.previousMark", "Previous marker or cut", .video, ["ArrowUp", "Shift+ArrowLeft"]),
        HotkeyCommand("video.nextMark", "Next marker or cut", .video, ["ArrowDown", "Shift+ArrowRight"]),
        HotkeyCommand("video.fullScreen", "Full screen", .video, ["f"]),
        HotkeyCommand("video.beforeAfter", "Before and after", .video, ["b"]),
        HotkeyCommand("video.grabFrame", "Save the frame as a picture", .video, ["g"]),
        HotkeyCommand("video.split", "Split at the playhead", .video, ["s"]),
        HotkeyCommand("video.trimStart", "Trim the start to the playhead", .video, ["q"]),
        HotkeyCommand("video.trimEnd", "Trim the end to the playhead", .video, ["w"]),
        HotkeyCommand("video.title", "Add a title", .video, ["t"]),
        HotkeyCommand("video.marker", "Add or remove a marker", .video, ["m"]),
        HotkeyCommand("video.exportFrom", "Export from here", .video, ["i"]),
        HotkeyCommand("video.exportTo", "Export up to here", .video, ["o"]),
        HotkeyCommand("video.exportAll", "Export the whole timeline", .video, ["x"]),
        HotkeyCommand("video.hide", "Leave out, or show again", .video, ["h"]),
        HotkeyCommand("video.delete", "Delete what is selected", .video, ["Delete", "Backspace"]),
        HotkeyCommand("video.duplicate", "Duplicate", .video, ["Mod+d"]),
        HotkeyCommand("video.selectAll", "Select all clips", .video, ["Mod+a"]),
        HotkeyCommand("video.copyLook", "Copy look and settings", .video, ["Mod+c"]),
        HotkeyCommand("video.pasteLook", "Paste look", .video, ["Mod+v"]),
        HotkeyCommand("video.pasteSettings", "Paste settings: choose which", .video, ["Mod+Alt+v"]),
        HotkeyCommand("video.freezeFrame", "Freeze frame", .video, []),
        HotkeyCommand("video.rotateRight", "Turn the clip right", .video, []),
        HotkeyCommand("video.rotateLeft", "Turn the clip left", .video, []),
        HotkeyCommand("video.mirror", "Mirror the clip", .video, []),
        HotkeyCommand("video.alignToBeat", "Align cuts to the beat", .video, []),
        HotkeyCommand("video.snapping", "Snapping on or off", .video, ["n"]),
        HotkeyCommand("video.zoomIn", "Zoom the timeline in", .video, ["="]),
        HotkeyCommand("video.zoomOut", "Zoom the timeline out", .video, ["-"]),
        HotkeyCommand("video.zoomAll", "Show the whole video", .video, ["0"]),
        HotkeyCommand("video.insert", "Insert at the playhead", .video, []),
        HotkeyCommand("video.replace", "Replace the clip", .video, []),
        HotkeyCommand("video.addSound", "Add sound", .video, []),
        HotkeyCommand("video.voiceOver", "Record a voice-over, or stop", .video, []),
        HotkeyCommand("video.newProject", "New project", .video, ["Mod+n"]),
        HotkeyCommand("video.save", "Save the project", .video, ["Mod+s"]),
        HotkeyCommand("video.saveAs", "Save the project as", .video, ["Mod+Shift+s"]),
    ]
}
