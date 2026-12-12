**Camera: swipes on the viewfinder, controls that stay put (iOS, 2026-12-12)**

- Swipe the picture up or down to change Exposure: a ruler at the right, a tap at each third of a stop, a stronger one at 0; off zero the readout shows a yellow EV (in video, a chip). With ISO and shutter set by hand the swipe changes the shutter.
- A sideways swipe now slides the film's name under the picture, with a short note about the stock (Reduce Motion: a crossfade).
- Switching to video no longer moves or narrows the eye button, histogram, stock tray and the other controls: the 16:9 frame fits inside the same zone.
- Settings > Video shows the recording format (1080p, frame rate, HEVC 10-bit).
- Code: `ios/Camera/ui/CameraScreen.swift`, `ui/SwipeRuler.swift`, `capture/CameraOrientation.swift`, `capture/InfoReadout.swift`, `ui/SettingsSheet.swift`; Tests: `StockSelectionTests`, `InfoReadoutTests`.
