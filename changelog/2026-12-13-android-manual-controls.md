**Manual ISO, shutter and white balance, info readout and one lock chip (Android Camera, 2026-12-13)**

- A manual controls button right of the stock name opens ISO, SHUTTER, WB (kelvin) and EV over the bottom of the picture, as on the iPhone: a full-width dial under a fixed yellow pointer, a row of usual values, AUTO, the white balance lock and the exposure lock under EV. A tap on the selected name puts it back to auto.
- ISO and shutter by hand (photo mode, lens with RAW, flash off): the viewfinder streams them with auto exposure off and shows the photo's brightness (a time over 1/15 s streams shortened, the ISO and then the develop make up the light); single shots and burst merges are exposed at them. Exposure is off meanwhile, and the vertical swipe on the viewfinder steps the shutter instead (up is longer), as on the iPhone.
- White balance in kelvin (2000-10000 K) or locked as it is, in photo and video: the viewfinder and the photo develop at it; the DNG keeps the camera's own white.
- The shutter · ISO · kelvin readout is always at the top of the picture (Street mode keeps its corner readout; the Settings switch is gone). Held values are yellow with a ✕ that puts them all back to auto; a tap opens the manual controls.
- One lock chip (AF LOCK, AE/AF LOCK or TRACKING) replaces the AF LOCK chip and the AE/WB LOCK button; AE LOCK now holds the exposure only.
- Manual values stay over a lens, selfie or photo/video switch, at the nearest a lens can do (with a note); AE LOCK meters the new lens for about a second, then locks again.
- Code: `capture/ManualExposure.kt`, `ManualWhite.kt`, `InfoReadout.kt`, `DialMath.kt`, `ui/ManualPanel.kt`, `CameraController.setManualExposure`, `CameraViewModel`; Tests: `ManualExposureTest`, `ManualControlsTest`.
