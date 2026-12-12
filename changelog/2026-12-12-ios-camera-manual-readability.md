**Camera manual values: easier to read, one exposure format (iOS, 2026-12-12)**

- The automatic (gray) values, their names and AUTO in the manual panel are lighter and have a shadow, so they read over a bright scene.
- Exposure is written in thirds everywhere (−1⅓), also on the swipe ruler and in the top readout, which showed −1.3.
- Code: `ios/Camera/capture/InfoReadout.swift`, `ios/Camera/ui/ManualPanel.swift`, `ios/Camera/ui/CameraScreen.swift`; Tests: `InfoReadoutTests.testEvTextIsInThirds`.
