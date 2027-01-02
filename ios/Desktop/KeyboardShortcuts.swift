import AppKit
import RawBoyEngine

/**
 * The editor's plain-key shortcuts, matched on the key's physical position (`keyCode`, ANSI names), never on the letter
 * it types: on a Ukrainian or any other non-Latin layout Z is still the key in Z's place (web: `shortcutKey.ts`). The
 * ⌘ shortcuts are matched the same way, so they work on those layouts too. Menu items show the keys; this monitor sees a
 * key before the menu does and takes it.
 *
 * The handlers below know only the keys from the start. The user's own (Settings › Shortcuts) are turned into those in [dispatch], so a shortcut
 * added here also needs its line in `HotkeyCommand.all`, or it can't be changed.
 *
 * Nothing here fires while text is being typed (a text field has focus) or a sheet is open.
 */
@MainActor
final class KeyboardShortcuts {
    private let model: DesktopModel
    private var monitor: Any?

    /** ANSI key codes (Carbon's kVK_*). */
    enum Key: UInt16 {
        case a = 0, y = 16, z = 6, d = 2, c = 8, b = 11, e = 14, v = 9, o = 31, f = 3, h = 4, tab = 48
        case leftBracket = 33, rightBracket = 30, backslash = 42
        case left = 123, right = 124, down = 125, up = 126, one = 18, two = 19
        case j = 38, k = 40, l = 37, i = 34, m = 46, x = 7, g = 5, t = 17, n = 45
        case three = 20, four = 21, five = 23, r = 15, p = 35, s = 1, q = 12, w = 13, zero = 29, minus = 27, equal = 24, delete = 51, forwardDelete = 117, space = 49, `return` = 36, keypadEnter = 76, escape = 53, slash = 44
    }

    init(model: DesktopModel) { self.model = model }

    func start() {
        guard monitor == nil else { return }
        MenuTracking.start()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.dispatch(event) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private var typing: Bool {
        guard let window = NSApp.keyWindow else { return true }
        if window.attachedSheet != nil { return true }
        return window.firstResponder is NSText  // a text field's field editor
    }


    /**
     * Exposure keys, the same in Pro and Auto: `=` brighter, `-` darker, by 1/10 EV; ⇧ 1/3 EV, ⌥ 1/30 EV. Returns the step
     * in EV, or nil when [key] is not one of them (or the modifiers are not none, ⇧ or ⌥ alone).
     */
    private func exposureStep(_ key: Key, _ flags: NSEvent.ModifierFlags) -> Float? {
        guard key == .equal || key == .minus else { return nil }
        let size: Float
        switch flags {
        case []: size = 0.1
        case [.shift]: size = 1.0 / 3
        case [.option]: size = 1.0 / 30
        default: return nil
        }
        return key == .equal ? size : -size
    }

    /**
     * Auto: the arrows move through the grid (and between photos in the photo view, as Space and ⌫ do there), Return opens,
     * Esc goes back, ⌫ / ⌦ in the grid removes the selection after confirming, ⌦ in the photo view removes the photo from
     * the batch, C opens Crop & rotate, B the healing brush, E opens the photo in Pro with its edits, ⇧C copies the previous photo's look; ⌘E,
     * ⌘O, ⌘Z and the mode keys are the menu's. Nothing here fires while text is being typed or a sheet is open.
     */
    private func handleAuto(_ event: NSEvent, _ key: Key) -> NSEvent? {
        // The healing brush: Space held pans the zoomed photo, so its release matters too.
        if key == .space, model.auto.healing, !typing {
            AutoHealTool.shared.spaceHeld = event.type == .keyDown
            return nil
        }
        guard event.type == .keyDown, !typing else { return event }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let auto = model.auto
        if flags == [.command] {
            switch key {
            case .z: if let id = auto.selected { auto.undo(id) }
            case .o: model.addPhotosPanel()
            case .e: if auto.photos.contains(where: { $0.analysis != nil }) { auto.requestExport() }
            case .a: if auto.selected == nil { auto.selectAll() }
            // Copy and paste edits (the web's Ctrl+C / Ctrl+V); a text field keeps its own (`typing` above).
            // They rest while the healing brush is out.
            case .c where !auto.healing: model.copyKey()
            case .v where !auto.healing: model.pasteEdits()
            case .return, .keypadEnter: model.editInPro()
            case .one: model.mode = .pro
            case .three: model.mode = .browse
            case .four: model.mode = .video
            case .five: model.mode = .packer
            case .slash: model.commands.send(.help)
            default: return event
            }
            return nil
        }
        if flags == [.command, .shift] {
            switch key {
            case .z: if let id = auto.selected { auto.redo(id) }
            case .o: model.addFolderPanel()
            default: return event
            }
            return nil
        }
        if auto.healing, let id = auto.selected { return handleAutoHealing(event, key, flags, id) }
        // ⇧C in the photo view: Copy previous (the look, brightness and settings of the photo before it), as on the web.
        if flags == [.shift], key == .c, auto.export == nil, let id = auto.selected {
            auto.copyPrevious(id)
            return nil
        }
        // Exposure (Brightness): the open photo, else the grid's selection. 100 Brightness = 3 EV.
        if auto.export == nil, !auto.cropping, key == .zero || exposureStep(key, flags) != nil {
            if key == .zero, !flags.isEmpty { return event }
            let ids = auto.selected.map { [$0] } ?? Array(auto.selection)
            guard !ids.isEmpty else { return event }
            auto.nudgeBrightness(ids, byEV: key == .zero ? nil : exposureStep(key, flags))
            return nil
        }
        guard flags.isEmpty, auto.export == nil else { return event }
        // Esc with photos selected in the grid clears the selection first.
        if key == .escape, auto.selected == nil, !auto.selection.isEmpty {
            auto.clearSelection()
            return nil
        }
        if let id = auto.selected {
            // Crop & rotate open: Return, Esc or C put it down (the crop stays as drawn); the batch keys wait until then.
            // A held C doesn't flick the tool open and shut, and a held E doesn't bounce between Auto and Pro.
            if (key == .c || key == .b || key == .e), event.isARepeat { return nil }
            if auto.cropping {
                switch key {
                case .return, .keypadEnter, .escape, .c: auto.cropping = false
                default: return event
                }
                return nil
            }
            switch key {
            // Space / ⌫ as on the web (and in darktable), also while a slider has focus.
            case .left, .delete: auto.page(-1)
            case .right, .space: auto.page(1)
            // ⌦ (fn-Delete, the web's Delete): out of the batch, on to the next photo.
            case .forwardDelete: auto.removeOpened(id)
            case .c: auto.requestCrop()
            case .b: auto.toggleHealing()
            case .e: model.editInPro()
            case .escape: auto.goBack()
            default: return event
            }
            return nil
        }
        switch key {
        case .left: auto.moveFocus(dx: -1, dy: 0)
        case .right: auto.moveFocus(dx: 1, dy: 0)
        case .up: auto.moveFocus(dx: 0, dy: -1)
        case .down: auto.moveFocus(dx: 0, dy: 1)
        case .return, .keypadEnter: auto.openFocused()
        case .delete, .forwardDelete:
            guard !event.isARepeat, !auto.selection.isEmpty else { return event }
            auto.requestRemoveSelection()
        default: return event
        }
        return nil
    }

    /**
     * Auto's healing brush (as in Pro, and the web's Auto): [ ] size, ⇧[ ⇧] feather, 1 / 2 Heal / Clone, H pins, V visualize spots,
     * \ before healing, Z 100% at the pointer, ⌫ / ⌦ remove the selected stroke; Esc lets go of a stroke, then puts the brush
     * down, as Return and B do. The batch's keys wait until then.
     */
    private func handleAutoHealing(_ event: NSEvent, _ key: Key, _ flags: NSEvent.ModifierFlags, _ id: String) -> NSEvent? {
        let auto = model.auto
        let tool = AutoHealTool.shared
        let bracket = key == .leftBracket || key == .rightBracket
        guard auto.export == nil, flags.isEmpty || (flags == [.shift] && bracket) else { return event }
        if event.isARepeat, !bracket { return nil }
        switch key {
        case .leftBracket, .rightBracket:
            if flags == [.shift] {
                tool.changeFeather(auto, id, softer: key == .rightBracket)
            } else {
                tool.changeSize(auto, id, larger: key == .rightBracket)
            }
        case .one: tool.setMode(auto, id, .heal)
        case .two: tool.setMode(auto, id, .clone)
        case .h: tool.cyclePins()
        case .v: tool.toggleSpots()
        case .backslash: tool.before.toggle()
        case .z: tool.toggleZoom(auto.session, atPointer: true)
        case .delete, .forwardDelete: tool.removeSelected(auto, id)
        case .escape: tool.escape(auto, id)
        case .b, .return, .keypadEnter: auto.healing = false
        case .c, .e, .zero, .equal, .minus: break
        default: return event
        }
        return nil
    }

    /**
     * Browse: the keys are ViewerUI's (its own monitor, in this window, while Browse is showing); only the mode keys
     * are ours, matched by position like the others.
     */
    private func handleBrowse(_ event: NSEvent, _ key: Key) -> NSEvent? {
        guard event.type == .keyDown, !typing,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command] else { return event }
        switch key {
        case .one: model.mode = .pro
        case .two: model.mode = .auto
        case .four: model.mode = .video
        case .five: model.mode = .packer
        default: return event
        }
        return nil
    }

    /** Packer mode: its own keys live in `PackerView`; only the mode switch is ours. */
    private func handlePacker(_ event: NSEvent, _ key: Key) -> NSEvent? {
        guard event.type == .keyDown, !typing,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command] else { return event }
        switch key {
        case .one: model.mode = .pro
        case .two: model.mode = .auto
        case .three: model.mode = .browse
        case .four: model.mode = .video
        case .o: PackerModel.shared.addFilesPanel()
        case .slash: model.commands.send(.help)
        default: return event
        }
        return nil
    }

    /**
     * Video: Space plays and pauses, S splits the clip under the playhead, Q / W trim its start / end to the playhead,
     * ⌫ / ⌦ delete what is selected; ⌘Z / ⌘⇧Z, ⌘S, ⌘E and ⌘O are the menu's. Nothing fires while typing (a title in the
     * picture too) or a sheet is open.
     */
    private func handleVideo(_ event: NSEvent, _ key: Key) -> NSEvent? {
        guard event.type == .keyDown, !typing else { return event }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let video = model.video
        if flags == [.command, .option], key == .v {
            guard video.selectedClip != nil, video.copiedClip != nil else { return event }
            video.showingPaste = true
            return nil
        }
        if flags == [.command] {
            switch key {
            case .one: model.mode = .pro
            case .two: model.mode = .auto
            case .three: model.mode = .browse
            case .five: model.mode = .packer
            // Copy a clip and paste its look and colours; ⌥⌘V asks what to paste.
            case .c:
                guard video.selectedClip != nil else { return event }
                video.copyGrade()
            case .v:
                guard video.selectedClip != nil, video.copiedClip != nil else { return event }
                video.pasteGrade()
            case .d:
                guard video.selected != nil else { return event }
                video.duplicateSelected()
            case .a: video.selectAllClips()
            default: return event
            }
            return nil
        }
        // The arrows repeat while held: a frame at a time, or (⇧) marker to marker. So does the timeline's zoom.
        let arrow = key == .left || key == .right
        let repeats = arrow || key == .equal || key == .minus
        guard flags.isEmpty || (flags == [.shift] && arrow), !event.isARepeat || repeats else { return event }
        switch key {
        case .space: video.togglePlay()
        case .s: video.splitAtPlayhead()
        case .q: video.trimStartAtPlayhead()
        case .w: video.trimEndAtPlayhead()
        case .j: video.shuttle(-1)
        case .k: video.shuttle(0)
        case .l: video.shuttle(1)
        case .i: video.markIn()
        case .o: video.markOut()
        case .x: video.clearRange()
        case .m: video.toggleMarker()
        case .g: video.grabFrame()
        case .t: video.addTitle(.plain)
        case .h: video.toggleHidden()
        case .n: video.snapping.toggle()
        case .b: video.toggleDivider()
        case .f: video.toggleFullScreen()
        case .equal: video.timelineZoom(1.5)
        case .minus: video.timelineZoom(1 / 1.5)
        case .zero: video.timelineZoom(nil)
        case .left: if flags == [.shift] { video.jump(forward: false) } else { video.step(-1) }
        case .right: if flags == [.shift] { video.jump(forward: true) } else { video.step(1) }
        case .up: video.jump(forward: false)
        case .down: video.jump(forward: true)
        case .delete, .forwardDelete:
            guard video.selected != nil else { return event }
            video.deleteSelected()
        // Esc ends what is going on first (a drag, picking a subject, the full screen), then deselects.
        case .escape:
            if video.isDragging {
                video.cancelDrag()
            } else if video.picking != nil {
                video.picking = nil
            } else if video.fullScreen.isShown {
                video.toggleFullScreen()
            } else if video.selected != nil {
                video.selected = nil
            } else {
                return event
            }
        default: return event
        }
        return nil
    }

    /** What a plain key does while Censor is open, nil when it isn't one of Censor's. */
    private func censorAction(_ key: Key) -> EditorAction? {
        switch key {
        case .o: .censorTool(.ellipse)
        case .r: .censorTool(.rect)
        case .s: .censorTool(.stripe)
        case .p: .censorTool(.paint)
        case .e: .censorTool(.erase)
        case .i: .censorTool(.pick)
        case .m: .toggleCover
        default: nil
        }
    }

    // MARK: - The user's own keys

    /** Every key comes here first. With nothing changed in Settings › Shortcuts it goes straight to [handle]. */
    private func dispatch(_ event: NSEvent) -> NSEvent? {
        let hotkeys = Hotkeys.shared
        if hotkeys.take(event) { return nil }
        // Nothing works behind Settings, and its buttons and switches keep their keys.
        if let settings = hotkeys.settingsWindow, event.window === settings { return event }
        let map = hotkeys.map
        guard !map.changed.isEmpty, !MenuTracking.isOpen, !typing, let chord = Chord(event) else { return handle(event) }
        if event.type == .keyUp {
            // Lets go of what works while held, whatever else is held by now.
            for command in map.changed where command.hold && map.keys(command.id).contains(where: { $0.key == chord.key }) {
                if let up = command.keys.first?.event(like: event) { _ = handle(up) }
                return nil
            }
            return handle(event)
        }
        switch map.decide(chord, in: scopes) {
        case .pass:
            return handle(event)
        case .block:
            // Its command has another key now. Focus and focused controls keep the keys they use.
            let forControls = ["Tab", "Space", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"].contains(chord.text)
            return chord.key == "Tab" || (forControls && NSApp.keyWindow?.firstResponder is NSControl) ? event : nil
        case let .press(before, command):
            // What only the menu does is not in the handlers.
            if let press = before.event(like: event), handle(press) != nil, !event.isARepeat { perform(command.id) }
            return nil
        case let .run(command):
            if !event.isARepeat { perform(command.id) }
            return nil
        }
    }

    /** What the keys are for now, the innermost first. */
    private var scopes: [HotkeyScope] {
        let commands = model.commands
        switch model.mode {
        case .video: return [.video, .app]
        case .pro:
            let tool: HotkeyScope? = commands.looksOpen ? .looks : commands.masksOpen ? .masks : commands.healOpen ? .heal : commands.censorOpen ? .censor : nil
            return (tool.map { [$0] } ?? []) + (commands.toolOpen ? [.tools] : []) + [.pro, .app]
        default: return [.app]
        }
    }

    /** The commands that have no key from the start, and those whose key is only the menu's; under the same conditions as their menu items. */
    private func perform(_ id: String) {
        switch id {
        case "app.open": model.openForMode()
        case "app.addFolder": model.addFolderPanel()
        case "app.export": model.exportForMode()
        case "app.undo": model.undoOrTextUndo()
        case "app.redo": model.redoOrTextRedo()
        case "app.modePro": model.mode = .pro
        case "app.modeAuto": model.mode = .auto
        case "app.modeBrowse": model.mode = .browse
        case "app.modeVideo": model.mode = .video
        case "app.modePack": model.mode = .packer
        case "app.newInstance": AppDelegate.launchNewInstance()
        case "app.help": model.helpForMode()
        default:
            if id.hasPrefix("pro.") { performInPro(id) } else if id.hasPrefix("video.") { performInVideo(id) }
        }
    }

    private func performInPro(_ id: String) {
        let commands = model.commands
        let vm = model.vm
        guard model.mode == .pro, !vm.state.busy else { return }
        if id == "pro.presets" { return commands.send(.toggleMode(.presets)) }
        guard vm.state.hasImage else { return }
        switch id {
        case "pro.masks": commands.send(.toggleMode(.masks))
        case "pro.leaks": commands.send(.toggleMode(.leaks))
        case "pro.effects": commands.send(.toggleMode(.fx))
        case "pro.flares": commands.send(.toggleMode(.flares))
        case "pro.looks": commands.send(commands.looksOpen ? .done : .openLooks(nil))
        case "pro.clipping": vm.toggleClipWarning()
        case "pro.autoDev": vm.applyAuto()
        case "pro.reset": vm.reset()
        case "pro.toAuto": model.sendToAuto()
        case "pro.rotateLeft": vm.rotate(-1)
        case "pro.rotateRight": vm.rotate(1)
        case "pro.flipHorizontal": vm.flip(false)
        case "pro.flipVertical": vm.flip(true)
        default: break
        }
    }

    private func performInVideo(_ id: String) {
        let video = model.video
        guard model.mode == .video else { return }
        let hasClips = !video.project.clips.isEmpty
        let hasClip = video.selectedClip != nil
        switch id {
        case "video.newProject": video.newProject()
        case "video.save": if hasClips { video.save() }
        case "video.saveAs": if hasClips { video.saveAs() }
        case "video.insert": if hasClips { video.insertPanel() }
        case "video.replace": if hasClip { video.replacePanel() }
        case "video.addSound": video.addSoundPanel()
        case "video.voiceOver": if hasClips { video.toggleVoiceOver() }
        case "video.freezeFrame": if hasClips { video.freezeFrame() }
        case "video.alignToBeat": if hasClips, video.canAlignBeats(for: video.songForBeatAlign) { video.alignCutsToBeat() }
        case "video.rotateRight": if hasClip { video.rotateSelected(1) }
        case "video.rotateLeft": if hasClip { video.rotateSelected(-1) }
        case "video.mirror": if hasClip { video.flipSelected() }
        default: break
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let key = Key(rawValue: event.keyCode) else { return event }
        // A menu is open: Esc is its own (it closes it); the tool or screen behind stays as it is.
        if key == .escape, MenuTracking.isOpen { return event }
        let commands = model.commands
        if model.mode == .auto { return handleAuto(event, key) }
        if model.mode == .browse { return handleBrowse(event, key) }
        if model.mode == .video { return handleVideo(event, key) }
        if model.mode == .packer { return handlePacker(event, key) }
        if key == .space {
            if typing { return event }
            let held = event.type == .keyDown
            commands.spaceHeld = held
            return commands.pointer != nil ? nil : event
        }
        guard event.type == .keyDown, !event.isARepeat || key == .leftBracket || key == .rightBracket || key == .minus || key == .equal, !typing else { return event }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let vm = model.vm
        if flags == [.command] {
            switch key {
            case .z: vm.undo()
            case .o: model.openPanel()
            case .e: commands.send(.export)
            // Every photo in the filmstrip, for a batch export.
            case .a: model.filmstrip.selectAll()
            // Copy and paste edits: ⌘C twice asks which groups.
            case .c: model.copyKey()
            case .v: model.pasteEdits()
            case .slash: commands.send(.help)
            case .three: model.mode = .browse
            case .four: model.mode = .video
            case .five: model.mode = .packer
            default: return event
            }
            return nil
        }
        if flags == [.command, .shift], key == .z {
            vm.redo()
            return nil
        }
        // Exposure: = brighter, - darker, 0 back to the photo's own (not while a tool has its own keys).
        if vm.state.hasImage, key == .zero || exposureStep(key, flags) != nil {
            if key == .zero {
                guard flags.isEmpty, !commands.masksOpen, !commands.healOpen, !commands.cropOpen else { return event }
                vm.nudgeExposure(byEV: nil)
            } else {
                vm.nudgeExposure(byEV: exposureStep(key, flags))
            }
            return nil
        }
        guard flags.isEmpty || flags == [.shift] else { return event }
        guard vm.state.hasImage else { return event }
        // Tab hides the panels, as in RawBoy Viewer, unless Full Keyboard Access uses it to move between controls (F always works).
        if key == .tab {
            guard flags.isEmpty, !NSApp.isFullKeyboardAccessEnabled else { return event }
            commands.send(.togglePhotoOnly)
            return nil
        }
        // ← → step through the folder (the filmstrip), unless a focused control (Full Keyboard Access) takes the arrows.
        if key == .left || key == .right, flags.isEmpty {
            if NSApp.keyWindow?.firstResponder is NSControl { return event }
            // With the Look selector out they turn its pages.
            if commands.looksOpen {
                commands.send(.looksPage(key == .left ? -1 : 1))
                return nil
            }
            model.openNeighbour(key == .left ? -1 : 1)
            return nil
        }
        // ⇧C: Copy previous (C alone is Crop & rotate).
        if flags == [.shift], key == .c {
            commands.send(.copyPrevious)
            return nil
        }
        // Censor's own keys come first (E erases there); X opens and closes it from every tool but Masks, as on the web.
        if commands.censorOpen, flags.isEmpty, let action = censorAction(key) {
            commands.send(action)
            return nil
        }
        switch key {
        case .x:
            guard flags.isEmpty, !commands.masksOpen else { return event }
            commands.send(.toggleMode(.censor))
        case .f: commands.send(.togglePhotoOnly)
        case .z: commands.send(.zoom100AtPointer)
        case .d: commands.send(.cycleFrame)
        case .c: commands.send(.toggleMode(.geometry))
        case .backslash: commands.send(.toggleCompare)
        case .y: commands.send(.toggleSplit)
        case .b: commands.send(.maskTool(.brush))
        // Inside Masks: Erase; outside Masks: Send to Auto with the new edits (matching E on an opened Auto photo), but not while Crop & rotate is open.
        case .e:
            if commands.masksOpen { commands.send(.maskTool(.erase)) }
            else if flags.isEmpty { if !commands.cropOpen { model.sendToAuto() } }
            else { return event }
        case .v:
            if commands.healOpen && flags.isEmpty { commands.send(.toggleSpotCheck) }
            else { commands.send(.maskTool(.move)) }
        case .h:
            guard commands.healOpen && flags.isEmpty else { return event }
            commands.send(.toggleHealPins)
        case .one:
            guard commands.healOpen && flags.isEmpty else { return event }
            commands.send(.healMode(.heal))
        case .two:
            guard commands.healOpen && flags.isEmpty else { return event }
            commands.send(.healMode(.clone))
        case .three:
            guard commands.healOpen && flags.isEmpty else { return event }
            commands.send(.healMode(.spot))
        case .leftBracket:
            if flags == [.shift] { commands.send(.brushFeather(-1)) } else { commands.send(.brushSize(-1)) }
        case .rightBracket:
            if flags == [.shift] { commands.send(.brushFeather(1)) } else { commands.send(.brushSize(1)) }
        case .delete, .forwardDelete: commands.send(.deleteSelection)
        case .escape, .return, .keypadEnter: commands.send(.done)
        default: return event
        }
        return nil
    }
}
