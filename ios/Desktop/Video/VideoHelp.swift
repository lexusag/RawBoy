import RawBoyEngine
import SwiftUI

/**
 * Video mode's "?" sheet (the button by Export and on the empty screen; ⌘/): what the window's parts do, then every
 * shortcut. Keep in step with `KeyboardShortcuts.handleVideo`, the menus and `docs/video-editor.md`.
 */
let videoHelp: [HelpSection] = [
    HelpSection("Basics", [
        HelpItem("Add media", "Add, or drop files on the window: clips, photos, RAW takes and sound. The first clips set the video's size and frame rate."),
        HelpItem("Cut", "Put the playhead where you want it, then Split, Start here or End here. The timeline closes its own gaps."),
        HelpItem("Align to beat", "In the Main version, move cuts onto the nearest beats of a music track (longer shots prefer bar lines, without extending covered clips past their tracked span), from the sound's panel or right-click menu, the whole-video panel, or the Video menu."),
        HelpItem("Side panel", "The settings of what is selected, or of the whole video: look, light, frame, covers, speed, sound, and frame rate detection from the clips."),
        HelpItem("Auto Cover", "Covers private parts or faces in every clip by itself (whole video panel, or Cover in the bar). Detection runs from 0% (nothing covered) through 70% (default) to 100% (catches more)."),
        HelpItem("OK for Claude", "In a clip's Cover panel, Check… plays the clip by itself (unsure stretches first) so you can mark it OK for Claude in that version. Pictures are sent only when Settings › Claude › Pictures allows marked clips."),
        HelpItem("Versions", "The tabs over the picture: the same edit in another shape (16:9, 9:16, 4:5, 1:1), each with its own framing."),
        HelpItem("Export", "Files for YouTube, Reels and the others, several at once, or one with your own settings."),
        HelpItem("Projects", "Saved as .rbvideo. Once saved, a project saves its changes by itself."),
    ]),
    HelpSection("Timeline", [
        HelpItem("Click, ⌘-click, ⇧-click", "Select one, or take more in."),
        HelpItem("Drag an edge / the middle", "Trim / move."),
        HelpItem("⌥-drag the middle / an end", "Slip: another part of the same clip, same place and length / change the clip's speed."),
        HelpItem("⌃ while dragging", "No snapping."),
        HelpItem("Mark at a cut", "Choose the transition."),
        HelpItem("Double-click a title or caption", "Type in it."),
        HelpItem("Drop files", "Between clips to insert, above them to lay over, with ⌥ onto a clip to replace it."),
        HelpItem("Drag the ruler", "Scrub."),
        HelpItem("Pinch or ⌘ and the wheel", "Zoom the timeline."),
        HelpItem("Right-click", "Replace, duplicate, leave out, freeze frame, lift above the clips, use a clip's frame rate, mark beats or align cuts to the beat, name a marker and more."),
    ]),
    HelpSection("Picture", [
        HelpItem("Drag / pinch", "Frame the selected clip / zoom it."),
        HelpItem("Titles, pictures, captions, covers", "Drag and resize them where they are."),
    ]),
    HelpSection("Shortcuts: playing", [
        HelpItem("Space", "Play or pause."),
        HelpItem("J / K / L", "Play backwards / stop / play forwards. Press again for 2×, 4×, 8×."),
        HelpItem("← / →", "One frame back / forward."),
        HelpItem("↑ / ↓ or ⇧← / ⇧→", "Previous / next marker, cut or clip end."),
        HelpItem("F", "Full screen."),
        HelpItem("B", "Before and after divider."),
        HelpItem("G", "Save this frame as a picture."),
    ]),
    HelpSection("Shortcuts: cutting", [
        HelpItem("S", "Split the clip under the playhead."),
        HelpItem("Q / W", "Trim the clip's start / end to the playhead."),
        HelpItem("T", "Add a title."),
        HelpItem("M", "Add or remove a marker."),
        HelpItem("I / O / X", "Export from here / up to here / the whole timeline."),
        HelpItem("H", "Leave out what is selected, or show it again."),
        HelpItem("⌫ or ⌦", "Delete what is selected."),
        HelpItem("N", "Snapping on or off."),
        HelpItem("= / - / 0", "Zoom the timeline in / out / show the whole video."),
        HelpItem("Esc", "Stop a drag, picking or full screen, then deselect."),
    ]),
    HelpSection("Shortcuts: editing and files", [
        HelpItem("⌘Z / ⇧⌘Z", "Undo / redo."),
        HelpItem("⌘D", "Duplicate."),
        HelpItem("⌘A", "Select all clips."),
        HelpItem("⌘C / ⌘V", "Copy a clip / paste its look."),
        HelpItem("⌥⌘V", "Choose what to paste: look, framing, speed, sound."),
        HelpItem("⌘N", "New project."),
        HelpItem("⌘O", "Add clips."),
        HelpItem("⌘S / ⇧⌘S", "Save the project / save as."),
        HelpItem("⌘E", "Export."),
        HelpItem("⌘Return", "Done typing a title."),
        HelpItem("⇧⌘N", "Open another RawBoy Desktop."),
        HelpItem("⌘1, ⌘2, ⌘3, ⌘5", "Go to Pro, Auto, Browse or Pack (⌘4 comes back)."),
        HelpItem("⌘/", "This help."),
    ]),
]

/** The "?" button; `showingHelp` also opens its sheet from the Help menu (⌘/). */
struct VideoHelpButton: View {
    @ObservedObject var model: VideoEditorModel
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared

    var body: some View {
        HelpButton("RawBoy Video", sections: Hotkeys.shared.help([.app, .video]) + videoHelp, isPresented: $model.showingHelp)
            .font(.title3)
            .buttonStyle(BarButtonStyle())
            .help("What everything does, and the shortcuts\(hotkey("app.help"))")
    }
}

extension VideoEditorModel {
    /** The sheet belongs to the main window: full screen would hide it. */
    func showHelp() {
        if fullScreen.isShown { toggleFullScreen() }
        showingHelp = true
    }
}
