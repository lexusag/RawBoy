**Camera on iPhone never loses a shot (iOS, 2026-12-11)**

- The captured raw is written to disk at the shutter, the DNG is saved before the JPEG, and a failed develop keeps the plain raw instead of dropping the shot.
- A failed save to Photos keeps the files and shows an "N unsaved · Retry" chip; it also retries on its own when the app comes back, and leftovers from a crash are recovered on the next start.
- No develop runs in the background; interrupted ones are queued again. Calls, Siri and other apps using the camera are handled (the camera reopens by itself).
- The queue of shots is bounded by count and free space; thumbnails and gallery pictures are made off the main thread, the gallery keeps at most 24 full pictures.
- The viewfinder draws only when something changed, and the 512 px analysis copy can no longer mix two frames (steadier auto exposure). Camera state shared between threads is now locked, and a manual-exposure shot no longer hangs on a lens switch.
- A video cut off by a crash or a dead battery is no longer lost: it is recorded as a fragmented MP4 and the next start saves the part that plays.
