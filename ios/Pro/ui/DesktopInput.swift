import RawBoyEngine
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

#if !os(macOS)
/** The Mac's tooltips name their keys (`Desktop/Hotkeys/Hotkeys.swift`); there are none here. */
func hotkey(_ id: String) -> String { "" }
#endif

/**
 * What the menu bar, the keyboard and the pointer ask of the editor (RawBoy Desktop). The editor's own state (open tool,
 * Compare, the export sheet) lives in `EditorScreen`, so these go through [EditorCommands]; iOS never sends any.
 */
enum EditorAction: Equatable {
    case export
    /** Opens the tool, or closes it when it is the open one. */
    case toggleMode(EditorMode)
    case toggleCompare
    /** The before/after slider over the photo (Y). */
    case toggleSplit
    /** Hides the bar and the panel, or brings them back (Tab, F). */
    case togglePhotoOnly
    /** 100% at the pointer, or back to the whole photo. */
    case zoom100AtPointer
    case zoomFit
    case cycleFrame
    case maskTool(MaskTool)
    /** Brush size, +1 larger / -1 smaller. */
    case brushSize(Int)
    /** Brush feather, +1 softer / -1 harder (Shift+[ / Shift+]). */
    case brushFeather(Int)
    /** Healing mode: Heal / Clone / Spot (1 / 2 / 3 while Heal & Clone is open). */
    case healMode(HealMode)
    /** Cycle healing pin visibility (H while Heal & Clone is open). */
    case toggleHealPins
    /** Toggle Visualize Spots check view (V while Heal & Clone is open). */
    case toggleSpotCheck
    #if os(macOS)
    /** The Censor's tool (O, R, P, E, I while Censor is open). */
    case censorTool(CensorTool)
    /** Marks the covered area on the photo (M while Censor is open). */
    case toggleCover
    #endif
    /** Removes the selected healing stroke, Censor shape or lens flare (Delete). */
    case deleteSelection
    /** Closes the open tool (Esc, Return). */
    case done
    /** The Look selector's page, -1 previous / +1 next (← → while it is open). */
    case looksPage(Int)
    /** Opens the Look selector at a point of the preview (points; nil = its centre). Debug probes. */
    case openLooks(CGPoint?)
    /** Copy the previous photo's settings onto this one (⇧C). */
    case copyPrevious
    /** The "?" sheet. */
    case help
}

/** Host hooks for [EditorScreen]: actions to run, the pointer's position over the photo, and the export destination. */
@MainActor
final class EditorCommands: ObservableObject {
    @Published private(set) var serial = 0
    private(set) var action: EditorAction?
    /** Where the pointer is over the photo, in the preview's points (nil: outside it). Not published. */
    var pointer: CGPoint?
    /** Space held: a drag pans the zoomed photo instead of painting. */
    var spaceHeld = false
    /** The Look selector is armed or open: ← → turn its pages instead of stepping through the folder. */
    var looksOpen = false
    /** Any tool is open: the brush sizes, Delete and Space are its own. */
    var toolOpen = false
    /** The Masks tool is open: E selects its Erase tool instead of sending the photo back to Auto. */
    var masksOpen = false
    /** Heal & Clone tool is open: 1/2/3 pick mode, H cycles pins, V toggles Visualize Spots. */
    var healOpen = false
    /** Censor is open: O, R, P, E and I pick its tools, M shows the cover. */
    var censorOpen = false
    /** Crop & rotate is open: E leaves the photo where it is (as in Auto) instead of sending it to Auto. */
    var cropOpen = false

    /** RawBoy Desktop: a section for the export sheet choosing the folder, the file written there, and the folder chosen. */
    var exportDestination: AnyView?
    @Published var exportFolder: URL?
    /** RawBoy Desktop: the subfolder typed in the export sheet, as typed (ExportSubfolder.clean makes the name; "" = none). */
    @Published var exportSubfolder = ""
    var exportHandler: ((ExportSettings) -> Void)?
    /** RawBoy Desktop: adds the open photo to Auto's batch and shows Auto (nil elsewhere: no button). */
    var sendToAuto: (() -> Void)?
    /** RawBoy Desktop: the file names the export sheet exports when photos are picked in the filmstrip (empty: the open photo). */
    var exportBatch: (() -> [String])?
    /** The line under the export options: where the file goes. */
    var exportNote: ((URL?) -> String)?
    /** RawBoy Desktop: the folder's other photos, shown under the photo (nil elsewhere). */
    var filmstrip: AnyView?
    #if os(macOS)
    /** RawBoy Desktop: show the "OK for Claude" button in Pro's bar (only when Settings › Claude › Pictures is *marked*). */
    @Published var showClaudeCheck = false
    /** RawBoy Desktop: whether the open photo (as currently on screen) has a valid OK for Claude mark on this Mac. */
    @Published var claudeChecked = false
    /** RawBoy Desktop: true while Compare, Split, Crop, Looks or a mask/check/cover overlay hides what the finished photo looks like. */
    @Published var claudeViewObscured = false
    /** RawBoy Desktop: reason the OK for Claude button cannot be pressed right now (nil when pressable). */
    @Published var claudeCheckBlockedReason: String?
    /** RawBoy Desktop: marks the photo OK for Claude or takes the mark back. */
    var onToggleClaudeCheck: (() -> Void)?
    #endif

    func send(_ a: EditorAction) {
        action = a
        serial += 1
    }
}
