**Camera: double-tap tracking, a search for a lost subject, a stabilization button (Android, 2026-12-13)**

- Double-tap the picture to track a subject, without turning on Track subject after tap. A single tap focuses at once as before; a spot too plain to follow says "Not enough detail to track". Dragging a tracked ring tracks from where you leave it.
- A tracked subject out of sight is now looked for over the whole picture for about ten seconds instead of ending the lock after half a second: a few times a second at first, then about once a second, not while the phone is hot. The ring turns dim and dashed meanwhile. It is followed again only on a clear match with nothing alike elsewhere, against the tapped view and up to three later views of it.
- The tracker learns nothing from a match with a rival peak (a repeating pattern, a straight edge), measures the subject's place between pixels, and doesn't count time in Settings or the gallery as the subject being gone.
- A tap on the picture closes the manual controls and focuses there; a second tap on the info readout closes them too.
- Video mode: a round button at the top right of the picture turns stabilization off and back to the mode it was in, with a short note; inert while recording.
- Ported from the iPhone's (#679). Not tried on a phone.
- Code: `engine/.../track/PatternTracker.kt`, `app-camera/.../CameraViewModel.kt`, `ui/CameraScreen.kt`, `ui/Help.kt`, `i18n/StringsUk.kt`; Tests: `PatternTrackerTest`.
