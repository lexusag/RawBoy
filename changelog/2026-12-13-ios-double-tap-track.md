**Double-tap to track a subject (iOS Camera, 2026-12-13)**

- Double-tap the picture to focus on a subject and track it, without turning on Track subject after tap. A single tap focuses as before, with no delay.
- A tracked subject is framed by yellow corner brackets that glide with it, with a light tap as tracking starts and a warning tap when the subject is lost.
- A spot with too little detail after a double-tap says "Not enough detail to track".
- Dragging a tracked point tracks from where you leave it. VoiceOver has a Track subject action on the focus point.
- Code: `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/CameraScreen.swift`.
