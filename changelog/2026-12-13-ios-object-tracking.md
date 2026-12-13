**Tracking finds the object itself (iOS Camera, 2026-12-13)**

- After a double-tap (or a tap with Track subject after tap on), a face, person, cat or dog under the tap is followed by the camera's own detectors; a face wins over a body.
- Other objects are found with iOS's foreground mask, so the tracking brackets take the object's size. Where nothing is found, the tapped spot is followed as before.
- The brackets grow and shrink with the object, easing, never smaller than a fingertip or larger than the picture.
- Code: `ios/Camera/capture/SubjectPick.swift`, `SubjectTracker.swift`, `CameraController.swift`; Tests: `SubjectPickTests`, `PatternTrackerTests`.
