**FX quick panel for light leak and frame (iOS Camera, 2026-12-13)**

- A grey FX button now sits beside the shutter, on the other side from the film and B&W buttons. Two dots under it show what is on: left the light leak, right the frame. It opens a panel in the stock tray's place with the light leak (on/off, how often, sprockets on short sides) and the frame (Date stamp, Pentax 645, Contax 645; tap the chosen one again to turn it off). The shutter keeps working while it is open.
- With a frame on, its name follows the stock name under the picture and a thin white outline shows where the rebate covers the edges. Changing the light leak shows a two-second note over the viewfinder.
- Sideways, film, B&W and FX are chips under the lenses instead of buttons in the side column; the panel opens above them. Video has no FX.
- New setting Photo > Effects button on main screen (on by default); off hides the button, the effects still apply from Settings.
- Code: `ios/Camera/ui/FxPanel.swift`, `CameraScreen.swift`, `SettingsSheet.swift`, `Help.swift`, `CameraSettings.swift` (`showEffectsButton`), `CameraViewModel.swift`; Ukrainian lines in `StringsUk.swift`.
