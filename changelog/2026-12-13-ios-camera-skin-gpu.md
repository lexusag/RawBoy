**Faster skin detection (iOS Camera, 2026-12-13)**

- Shots with a face detect skin on the GPU, which is several times faster than before. The mask can differ
  slightly, most on group and dim shots. RawBoy Pro and Auto are unchanged.
- The models load as soon as a face shows in the viewfinder, so the first shot no longer waits for them.
- Looks without skin retouch skip the face landmarks.
