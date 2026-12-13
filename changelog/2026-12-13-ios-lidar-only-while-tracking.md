**LiDAR only while tracking, fewer detectors (iOS Camera, 2026-12-13)**

- At 1x the camera is the plain wide camera again; it swaps to the LiDAR camera only while a subject is followed, and back 4 s after. Never during a recording, a photo, settings held by hand, or when the phone is hot.
- Photos taken on the LiDAR camera no longer calibrate the viewfinder's brightness; development builds relearn the 1x calibration once.
- Body, cat and dog detectors run only while something is tracked (less heat); faces and QR codes as before.
