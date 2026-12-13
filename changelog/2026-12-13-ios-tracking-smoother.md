**Smoother tracking frame (iOS Camera, 2026-12-13)**

- The tracking frame moves evenly: the tracker takes every other camera frame, measures the subject between pixels, and the frame eases and glides between places instead of stepping.
- A detected face or body that moves is followed without waiting for the detector's next box.
- The tracking frame reaches the tapped object sooner: its name follows the frame instead of holding it back, and the recognition models are loaded with the camera once tracking is in use.
- Autofocus starts following as soon as the tap's focus scan ends.
- Small things are found better: the square around the tap is taken from the full camera frame, a mask of nearly the whole picture no longer wins over it, the patch may be smaller, and with digital zoom the tracker looks at the zoomed part.
