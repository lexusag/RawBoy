**Smoother tracking frame (iOS Camera, 2026-12-13)**

- The tracking frame moves evenly: the tracker takes every other camera frame, measures the subject between pixels, and the frame eases and glides between places instead of stepping.
- A detected face or body that moves is followed without waiting for the detector's next box.
