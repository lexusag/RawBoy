**RawBoy Camera: Night photo (iOS, 2026-12-19)**

- A **Night** capsule beside the film's name in PHOTO is offered when the scene is dark. It never turns itself on and starts Off on every launch.
- Choices: Off, Auto, 2s, 4s, 8s. Night shoots a Bayer RAW burst with longer frames at a lower ISO, keeping the metered light; Auto follows the hold (handheld, braced, tripod).
- Settings › Saving › RAW › **Night hint** hides the capsule offer.
- Fixes found in an audit: stopping a burst when the camera goes away, no focus lock or gallery pause during a merge, a calmer progress timer, and a 44 pt Save button in the long exposure result.
- Multi-frame captures: LONG mode alone no longer keeps the screen on and the viewfinder at full speed (only a running capture does); a burst and its merge get a few seconds of background time if the phone locks; a burst chunk that never reports is given up after a timeout instead of holding the shutter; Night's long frames go in chunks of at most 3 s so Stop answers sooner; a second shutter tap within 1 s of the first, or before the first frame, no longer stops the capture.
