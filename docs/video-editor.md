# Video mode (RawBoy Desktop, prototype)

RawBoy Desktop's fourth mode (⌘4, or **Video** in the toolbar) cuts, grades and exports clips, photos and RAW video
takes, and makes auto montages to music. It takes over from the web Montage page and the editing side of the web Video
page; the web Video page stays for grading flat clips quickly on a phone.

## Using it

- **Add media:** the toolbar's **Add Clips**, Video › Add Clips, Photos and RAW Takes…, or drop files on the window.
  - Clips: anything AVFoundation opens (MOV, MP4, M4V, phone and camera clips).
  - Other formats (MKV, WebM, AVI, MPG, VOB, TS/M2TS/MTS, MXF, OGV, FLV, WMV, 3GP…): converted once into a ProRes 422
    proxy in a `RawBoy Proxies` folder next to the file (deinterlaced, PCM sound), then edited like any clip. This needs
    **ffmpeg installed separately** (`brew install ffmpeg`; RawBoy looks in /opt/homebrew/bin, /usr/local/bin and
    /opt/local/bin). RawBoy doesn't ship or link ffmpeg; it runs it as its own program. A proxy newer than its source is
    reused.
  - Photos (JPEG, HEIC, PNG, TIFF…): shown for 4 s with a Ken Burns move; **Shown for** sets the length, **Another Move**
    rolls a new one, the switch turns the move off (the photo then follows Frame's zoom and position).
  - RawBoy Video takes (`take.rbraw`, or its `VID_…` folder): developed once on the Mac into an Apple Log ProRes 422 HQ
    file next to the take (`VID_…-flat.mov`, with `take.wav` at its offset), which then grades like any flat clip.
  - Sound files become sound tracks.
  The first clips set the sequence's size and frame rate.
- **Timeline:** two picture lanes (clips alternate, so transitions show as overlaps), one row per sound track, a ruler
  with markers and the export range. Click a clip to select it; drag on the ruler to scrub; the slider zooms.

| Key | Does |
|---|---|
| Space | Play / pause |
| J / K / L | Play backwards / stop / play forwards (pressed again: 2×, 4×, 8×) |
| ← / → | One frame back / forward |
| ↑ / ↓ (or ⇧← / ⇧→) | Previous / next marker, cut or clip end |
| M | Add or remove a marker at the playhead |
| I / O / X | Export from here / up to here / the whole timeline |
| S | Split the clip under the playhead |
| Q / W | Trim the clip's start / end to the playhead |
| G | Save the frame under the playhead as a picture (TIFF, PNG or JPEG) |
| ⌫ | Delete the selected clip |
| Esc | Deselect the clip (also: click an empty part of the timeline, or Done in the clip panel) |
| ⌘C / ⌘V | Copy / paste a clip's grade (the clip keeps its own source format) |
| ⌘Z / ⇧⌘Z | Undo / redo (slider drags are one step) |
| ⌘S / ⇧⌘S | Save the project / save as |
| ⌘E | Export |

- **Grade (per clip):** **Source** says how the clip is encoded (Rec.709, Apple Log, HLG; Auto guesses from the file).
  **Type** is Original, Look (RawBoy's looks and your LUTs) or Film (film stocks). Strength, Exposure (EV), Contrast and
  Grain as on the web Video page. **Reset Grade** keeps the source; **Grade All Clips Alike** copies the selected clip's
  grade to every clip.
- **Transition in (per clip):** Cut, Crossfade, Dip to black or Push, with a length. A transition is at most half of
  either clip, so no more than two clips ever show at once.
- **Frame:** Zoom (100-400 %) and position inside the sequence's frame (the picture always fills it), quarter turns and a
  mirror.
- **Speed:** 25-400 % (sound follows, pitch kept). **Conform to Slow Motion** plays a high frame rate clip (120, 240 fps…)
  frame by frame at the sequence's rate, sound muted.
- **Sound:** each clip's volume (0-150 %) and fade in / out. **Sound tracks:** any number, each with a start, volume,
  fade in / out, loop, and **Under clip sound** (ducking: the track drops to that level while a clip's own sound plays).
- **Sequence:** size (Automatic = the first clip, 720p, 1080p, 4K, 9:16, 9:16 4K, square, 4:5), frame rate (24, 25, 30, 50, 60), fade from black at the
  start and to black at the end, and the export range.
- **From RawBoy Viewer:** its **Send to RawBoy Video** (right-click menu and Photo menu, for the selected videos) opens `rawboy-desktop://video?path=…`: Desktop switches to Video and adds the videos (folders: the videos inside) as clips at the end of the timeline, converted through ffmpeg when AVFoundation can't show them. In Browse mode the same command is in-process (`DesktopHandOff`; it appears once the pinned Viewer tag has the hand-off).
- **Projects** are `.rbvideo` files (JSON, version 2; version 1 files open, their music as a sound track). Saved next to
  the media by default with paths relative to the project file.

## New Montage

Video › New Montage… (or the empty screen's button): pick photos and clips (in the order given) and a song. The beats are
found in the song (tempo, beats, the downbeat), and every cut lands on a beat, longer shots on bar lines. Pace (fast,
medium, slow), transitions (cuts on the beat, crossfades, mixed), sequence size and frame rate, the clips' own sound on
or off, and **Shuffle** for another set of moves and transitions. The result is an ordinary timeline: every cut, move and
transition can be changed afterwards. A port of the web Montage page's planner (`web/src/montage/`); its titles and
smart edit aren't ported.

## Export

H.264, HEVC or ProRes 422 HQ (`.mov`), with AAC sound. Rate control (not for ProRes):

- **Quality:** the encoder's quality setting where it takes one, else a bitrate from the frame size and rate.
- **Bitrate:** an average video bitrate in Mbit/s.
- **File size:** a target in MB; video bitrate = (size × 8 × 0.98 − sound bitrate × duration) / duration.

**Multi-pass** (bitrate and file size): VideoToolbox's own passes where the encoder offers them. When it doesn't and a
file size was asked for, RawBoy encodes again at a bitrate corrected by how far the first file missed (once, when it
missed by more than 4 %). The queue line says how many passes ran.

**Presets:** five built in (high quality HEVC, web upload 1080p and 4K, messaging under 25 MB, a ProRes 422 HQ
master) and your own (Save as Preset…). Exports go into a **queue** and run one after another while you keep editing;
each takes a snapshot of the project when queued. The In / Out marks limit what is exported.

## How it works

`ios/Desktop/Video/`:

- `VideoProject.swift` (pure, tested in `EngineTests/VideoEditorTests.swift`): clips (video or photo, grade, crop, Ken
  Burns move, speed, turns, transition, fades), sound tracks, markers, the export range, timeline edits (`starts` with
  overlaps, `locate`, `split`, trims), relative paths, the `.rbvideo` coding; `VideoSoundEnvelope` (fades + ducking as
  volume keys).
- `VideoExportSettings.swift` (pure, tested): codecs, rate modes, presets, the file-size and second-pass arithmetic.
- `Montage.swift` (pure, tested with the web's cases): beat tracking, the planner, Ken Burns moves, into a project.
- `VideoTimeline.swift`: an `AVMutableComposition` with two video and two clip-sound tracks (clips alternate, so
  transitions overlap), one track per sound track, speed by `scaleTimeRange`. Photos play a black filler clip
  (`VideoFiller`, 2 s of 64 px H.264 in Caches, scaled to the photo's length) so every moment has source frames; the
  compositor draws the photo instead. One `VideoGradeInstruction` per stretch between clip boundaries, with one or two
  layers; `VideoGradeCompositor` works out the transition's mix, the Ken Burns rect and the fades to black per frame.
- `VideoGradeRenderer.swift`: the web Video page's grade (`web/src/video/render.ts`) in Metal, compiled at run time
  (keep the two in step), drawing layers over black with opacity, gain and a push offset. Photos are BGRA textures
  (ImageIO thumbnails, a small LRU).
- `VideoExporter.swift`: `AVAssetReader` → `AVAssetWriter`, multi-pass through `respondToEachPassDescription` and
  `reset(forReadingTimeRanges:)`.
- `VideoConverter.swift`: ffmpeg discovery and proxy conversion (`Process`).
- Engine `pack/RawTakeConverter.swift` (macOS) + `ios/native/rawboy_rbraw.cpp` (`rb_rbraw_*`, macOS slice only, wraps
  `app-video/src/main/cpp/raw_video_reader.cpp`): reads a take, develops each frame on the CPU (Malvar-He-Cutler
  demosaic, lens shading, white balance, clipped highlights to neutral, camera → Rec.2020, the app's base exposure) into
  Apple Log, ProRes 422 HQ.
- `VideoEditorModel.swift`, `VideoEditorView.swift`, `VideoInspector.swift`, `VideoExportSheet.swift`,
  `VideoMontageSheet.swift`: state with undo, the player, timeline, inspector, export and montage sheets.

## Not yet

Gyro stabilisation and temporal denoise of RAW takes (the web Video page and the app have them), scopes, titles, the
montage's smart edit, drag editing on the timeline (slip, roll, ripple), waveforms, DNG frame grabs, HDR export, AV1
(not planned), the full Pro develop per clip, iPad.
