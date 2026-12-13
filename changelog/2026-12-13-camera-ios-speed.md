**Camera: quicker launch and saving, smaller app (iOS, 2026-12-13)**

- ProRAW shots matched to the viewfinder (Exposure, ISO and shutter by hand, AE LOCK) are no longer analysed twice.
- The current look loads while the camera starts, and the skin models as soon as a face is in view.
- Skin detection runs on the GPU.
- The full decoded frame is freed before the DNG is written.
- Smaller app: local symbols are stripped from the engine framework.
