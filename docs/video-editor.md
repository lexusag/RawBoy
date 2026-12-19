# Video mode (RawBoy Desktop, prototype)

RawBoy Desktop's fourth mode (⌘4, or **Video** in the toolbar) cuts, grades and exports clips. It replaces the web
Montage page (which moves here, as an auto montage option, later) and the editing side of the web Video page; the web
Video page stays for grading flat clips quickly on a phone.

## Using it

- **Add clips:** the toolbar's **Add Clips**, File › Add Clips… (⌘O), or drop files on the window. Anything AVFoundation
  opens works (MOV, MP4, M4V, phone and camera clips). The first clips set the sequence's size and frame rate. A sound-only
  file dropped in becomes the music.
- **Timeline:** click a clip to select it and move the playhead there; drag on the ruler to scrub; the slider on the right
  zooms the timeline.

| Key | Does |
|---|---|
| Space | Play / pause |
| S | Split the clip under the playhead |
| Q / W | Trim the clip's start / end to the playhead |
| ⌫ | Delete the selected clip |
| ⌘Z / ⇧⌘Z | Undo / redo (slider drags are one step) |
| ⌘S / ⇧⌘S | Save the project / save as |
| ⌘E | Export |

- **Grade (per clip):** **Source** says how the clip is encoded (Rec.709, Apple Log, HLG; Auto guesses from the file:
  RawBoy Camera's and Video's flat clips are Apple Log, HLG files say so). **Type** is Original, Look (RawBoy's looks and
  your LUTs) or Film (film stocks). Strength, Exposure (EV), Contrast and Grain as on the web Video page. **Reset Grade**
  keeps the source; **Grade All Clips Alike** copies the selected clip's grade to every clip.
- **Frame:** Zoom (100-400 %) and the clip's position inside the sequence's frame. The picture always fills the frame:
  a 16:9 clip in a 9:16 sequence shows its middle, moved with Across.
- **Sound:** each clip's own sound volume (0-150 %). **Music:** one track, looped under the whole sequence, with a volume
  and a fade-out at the end.
- **Sequence:** size (1080p, 4K, 9:16, 9:16 4K, square, 4:5) and frame rate (24, 25, 30, 50, 60).
- **Projects** are `.rbvideo` files (JSON). They are saved next to the media by default and keep paths relative to the
  project file, so a folder can be moved or copied to another Mac with its project.

## Export

H.264, HEVC or ProRes 422 HQ (`.mov`), with AAC sound. Rate control (not for ProRes):

- **Quality:** the encoder's quality setting where it takes one, else a bitrate worked out from the frame size and rate.
- **Bitrate:** an average video bitrate in Mbit/s.
- **File size:** a target in MB; the video bitrate is (size × 8 × 0.98 − sound bitrate × duration) / duration, the 2 %
  for the container. The sheet warns when that is too low for the frame size.

The prototype encodes in one pass. Multi-pass (VideoToolbox's multi-pass storage) is planned.

## How it works

`ios/Desktop/Video/`:

- `VideoProject.swift` (pure, tested in `EngineTests/VideoEditorTests.swift`): clips, grades, crops, music, timeline edits,
  relative paths, the `.rbvideo` coding.
- `VideoExportSettings.swift` (pure, tested): codecs, rate modes, the file-size arithmetic.
- `VideoTimeline.swift`: an `AVMutableComposition` (one video track, the clips' sound, the looped music), an
  `AVMutableAudioMix` (volumes, fade-out) and an `AVMutableVideoComposition` whose custom compositor
  (`VideoGradeCompositor`) grades each frame.
- `VideoGradeRenderer.swift`: the web Video page's grade (`web/src/video/render.ts`) in Metal, compiled at run time:
  turns, reframing, the source's inverse transfer, exposure, contrast, a look LUT or a film stock's film + print LUTs,
  grain. Output is BT.709 SDR.
- `VideoExporter.swift`: `AVAssetReader` (video composition + audio mix outputs) → `AVAssetWriter` (VideoToolbox, AAC).
- `VideoEditorModel.swift`, `VideoEditorView.swift`, `VideoInspector.swift`: state with undo, the player, timeline and
  inspector.

## Not yet

RawBoy Video's `.rbraw` takes, formats AVFoundation can't read (mkv, mpg, through an LGPL FFmpeg build), multi-pass,
the auto montage, transitions, titles, HDR export, the full Pro develop per clip, iPad.
