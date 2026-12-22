**Viewfinder stood still on the very first start (RawBoy Camera, Android, 2026-12-22)**

- After a fresh install the raw viewfinder could show nothing or stand still until the app was closed and opened again: the lenses were read before the camera permission was given, when Android leaves their colour data out. They are read after it now.
- Code: `CameraViewModel` (`lensPrefetch`).
