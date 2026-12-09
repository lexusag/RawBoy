**RawBoy Camera (Android): fix native SIGSEGV crash on rapid lens switching (2026-12-09)**

- Fixed a `SIGSEGV (SEGV_MAPERR)` in `RawBoy-camera` (`onImageAvailable` → `DirectByteBuffer.put` → `__memcpy_aarch64_simd`) when switching lenses rapidly with raw viewfinder enabled: `CameraController.stop` was calling `rawReader.close()` on the main thread while `onImageAvailable` on `RawBoy-camera` was copying a raw frame plane, unmapping the `GraphicBuffer` mid-`memcpy`.
- `rawReader`, `maxResReader` and `depthReader` are now always closed on `handler` (`RawBoy-camera`) after draining `parked` images, and stale `onImageAvailable` callbacks for outgoing readers drop their images immediately.
