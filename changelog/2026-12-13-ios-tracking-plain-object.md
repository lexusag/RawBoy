**Tracking takes plain objects and names a face again (iOS Camera, 2026-12-13)**

- A large object with a plain middle (a black TV) is followed by a detailed place on its outline instead of "Not enough detail to track"; the brackets stay around the whole object.
- The name label shows again when a face is found after a hand covered it, also when its body box held the lock meanwhile.
- Double-tap tracking in video also follows bodies, cats and dogs (not for a double-tap made during a recording).
- Fixed: a lock that never ended after its subject left; a person behind a small object taking the lock when the camera moved; quick taps piling up object searches; the segmentation model not asked for again after a failed download.
