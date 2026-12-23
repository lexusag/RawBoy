**Several instances of RawBoy Desktop (Desktop, 2026-12-23)**

- File › New Instance (⇧⌘N), also in the Dock icon's menu, opens another RawBoy Desktop with its own window, photo and batch.
- Instances no longer share the files they make while working (Auto's photo previews, temporary exports), and presets saved in one are picked up by the others.
- Code: `ios/Desktop/DesktopApp.swift`, `ios/Desktop/WindowSetup.swift`, `ios/Engine/app/rawboy/export/ProcessScratch.swift`, `ios/Auto/AutoViewModel.swift`; Tests: `ios/EngineTests/ProcessScratchTests.swift`.
