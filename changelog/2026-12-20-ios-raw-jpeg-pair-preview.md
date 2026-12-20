**Camera: RAW + JPEG pairs show the look in the gallery and the shutter thumbnail (iOS, 2026-12-20)**

- With Keep raw and Also save JPEG on, the in-app gallery (grid and full view) and the shutter thumbnail read a pair's picture from its own JPEG, which has the look. They asked Photos for the asset's picture before, and for an asset with a RAW alternate that could be Photos' flat render of the DNG.
- The gallery picks a pair's JPEG by its kind, not by where Photos lists it, so a DNG listed first is no longer taken for the photo.
- The photo saved with a RAW is rendered exactly as a JPEG-only photo (same look, size and quality); only the DNG's embedded preview has its own size. RAW-only and JPEG-only saves are unchanged. Not yet checked on an iPhone.
