**Video mode: cut, grade and export clips (Desktop prototype, 2026-12-19)**

- RawBoy Desktop has a fourth mode, **Video** (⌘4): add clips (MOV, MP4, M4V and anything else AVFoundation opens; drop them on the window), then split (S), trim to the playhead (Q / W), reorder and delete them on a timeline, with undo.
- Each clip has its own grade: the source (Rec.709, Apple Log, HLG, guessed from the file), Original, a look or a film stock, Strength, Exposure, Contrast and Grain, the same grade as the web Video page; **Grade All Clips Alike** copies one clip's grade to the rest.
- The sequence has a size (1080p, 4K, 9:16, square, 4:5) and frame rate; each clip can be zoomed and moved inside the frame, and has its own sound volume.
- A music track (any audio file AVFoundation reads) loops under the clips, with its own volume and a fade-out at the end.
- Projects are saved as `.rbvideo` files next to the media (paths relative to the project); quitting with unsaved changes or an export running asks first.
- Export to H.264, HEVC or ProRes 422 HQ, by quality, a bitrate or a target file size (one pass), with AAC sound.
