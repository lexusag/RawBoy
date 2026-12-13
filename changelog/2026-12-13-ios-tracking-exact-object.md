**Tracking takes the tapped object and keeps up (iOS Camera, 2026-12-13)**

- The object at the tap is found more exactly: on iOS 27 with segmentation seeded at the tap (iOS downloads its model once), else with the foreground mask of a square around the tap, then of the whole picture. A person behind a small thing no longer takes its place.
- A label under the brackets names what is followed (Face, Person, Cat, Dog, or a common household thing) for two seconds, and again when it is found after being gone.
- Much faster in debug builds: the frame copy the tracker works on was built unoptimised there (about 220 ms a frame on a Mac, now 4 ms).
- Fixed: a subject dropped after Settings, the gallery or sleep; dragging the ring could end the lock; a subject that shrank was never found again; VoiceOver's activation of the focus point stopped tracking; a double-tap under the AF LOCK pill released instead of tracking.
- Less heat in video: body and animal detectors run only with Track subject after tap on; focus and exposure are set again only when the subject moves enough.
- Code: `ios/Camera/capture/ObjectFinder.swift`, `SubjectTracker.swift`, `SubjectPick.swift`, `ios/Engine/app/rawboy/track/TrackPixels.swift`; tests: `SubjectPickTests`, `PatternTrackerTests`.
