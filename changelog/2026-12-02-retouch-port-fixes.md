**Retouch port fixes (Android, iOS, 2026-12-02)**

- Android export keeps Portrait blur: the exported photo is blurred like the preview.
- Android healing no longer loses preview patches when strokes or spots change quickly: a heal run that has started finishes and updates the preview before the next one.
- Android export right after Clear all exports the unhealed photo.
- Skin retouch, Blemish removal and Portrait (legacy) stay visible while dragged to 0 (Android, iOS), until another photo opens.
- Android and iOS Portrait retouch build their face regions from MediaPipe's full 478-point face mesh, as the web does, so the same photo gets the same retouch (checked by parity tests against the web's numbers on both platforms).
