**Bigger tap targets and themed Settings (iOS Camera, 2026-12-12)**

- The top bar buttons, PHOTO / VIDEO, Film, B&W, the Look button, the slider rows and their lock buttons take taps over at least 44 pt. In portrait the top bar and the shutter area look as before and the slider rows are a little taller; in landscape the PHOTO / VIDEO pill is taller.
- VoiceOver announces the last photo thumbnail as a button.
- Settings are grouped as Photo, Video, Viewfinder and Saving. The Capture section is gone and no setting was removed.
- Code: `ios/Camera/ui/CameraScreen.swift`, `ios/Camera/i18n/StringsUk.swift`, `ios/Engine/app/rawboy/view/Help.swift` (`hitSize`), `ios/Engine/app/rawboy/view/AutoSlider.swift` (`height`); Tests: `StringsTests`.
