**Tracking fixes and lighter tracking (iOS Camera, 2026-12-13)**

- The system's focus tracking (iOS 27) stops while the followed subject is hidden or being searched for, so it can't settle on a hand in front of it, and starts again when the subject is found; a pause in the viewfinder (Settings, the gallery) no longer makes it give up.
- A double-tap whose first tap already started tracking no longer starts it again and throws away the object being looked for; its second tap on the TRACKING pill no longer stops the tracking.
- The focus ring's grab area (drag, double-tap, VoiceOver) sits on the tracking brackets, not on the focused spot beside them.
- The followed thing's name stays inside the picture for tall subjects and long names.
- The tracking frame keeps its size when digital zoom reaches the tracker's largest patch.
- A lost subject is searched for in the whole frame a few times a second at first, then about once a second; never while a detector still sees it, and not at all while the phone is hot (serious or worse), when fewer frames are tracked too.
- The tracker's grey copy of each frame costs less (sample places worked out once, no allocation per frame).
- The camera's focus box is set again only when a followed subject moved 3% or more, or its focus mode changes.
- Video: face detection runs only while tracking is on (Track subject after tap, or a double-tap's tracking); photo mode asks for the system's tracked object only from the lock's first system focus tracking to the lock's end.
- Video with stabilization: detected faces, bodies and pets are moved into the stabilized (cropped) viewfinder picture.
