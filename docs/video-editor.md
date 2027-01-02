# Video mode (RawBoy Desktop, prototype)

RawBoy Desktop's fourth mode (⌘4, or **Video** in the toolbar) cuts, grades and exports clips, photos and RAW video
takes for social media, YouTube and Patreon: one edit, every format. It also makes auto montages to music. It takes over from the web Montage page and the editing side of the web Video
page; the web Video page stays for grading flat clips quickly on a phone.

## Using it

An empty project shows how to begin: drop files, **Add Clips…**, **Open Project…**, **New Montage…**, the shape, and the projects
used last. Then the window has the bar with the versions, what the picture shows and Export; the picture; the bar for adding, playing
and cutting; the timeline; and at the right the side panel. **Interface size** (Browse's Settings) sizes the bars, the panel, the
timeline and the sheets; the picture stays sharp.
**New Project**, in the title bar beside the project's name (⌘N), starts another; it asks before dropping unsaved changes.

- **Add media:** the toolbar's **Add Clips**, Video › Add Clips, Photos and RAW Takes…, or drop files on the window.
  - Clips: anything AVFoundation opens (MOV, MP4, M4V, phone and camera clips).
  - Other formats (MKV, WebM, AVI, MPG, VOB, TS/M2TS/MTS, MXF, OGV, FLV, WMV, 3GP…): converted once into a ProRes 422
    proxy in a `RawBoy Proxies` folder next to the file (deinterlaced, PCM sound), then edited like any clip. This needs
    **ffmpeg installed separately** (`brew install ffmpeg`; RawBoy looks in /opt/homebrew/bin, /usr/local/bin and
    /opt/local/bin). RawBoy doesn't ship or link ffmpeg; it runs it as its own program. A proxy newer than its source is
    reused.
  - Photos (JPEG, HEIC, PNG, TIFF…): shown for 4 s with a Ken Burns move; **Shown for** (Speed) sets the length, **Another One** (Frame)
    rolls a new move, the switch turns it off (the photo then follows Frame's zoom and position).
  - RawBoy Video takes (`take.rbraw`, or its `VID_…` folder): developed once on the Mac into an Apple Log ProRes 422 HQ
    file next to the take (`VID_…-flat.mov`, with `take.wav` at its offset), which then grades like any flat clip.
    The file is used again the next time, unless the take is newer or an older RawBoy developed it.
  - Sound files become sound tracks.
  The first clips set the sequence's size and frame rate. In the side panel under **Whole video › Frame rate**, **Detect from Clips (N fps)** sets the project's frame rate (leaving its size alone) to the offered rate covering the most time on the clip row (weighing conformed slow-motion clips by their source length so Detect stays stable across rate changes, and ignoring photos, left-out clips, freeze frames, unknown rates and sound; ties go higher).
- **Timeline:** one row of clips that closes its own gaps, with thumbnails and waveforms; titles, pictures and lights in rows
  above it, captions between, a row for each sound below. The rows are named at the left. Click to select, double-click a title or a
  caption to type in it.
  - **Several at once:** ⌘-click or ⇧-click takes more in, ⌘A every clip. Moving, deleting, leaving out and pasting then go to all
    of them, and so do the side panel's settings (to the clips of the same kind: clips, photos or held frames).
  - The mark at every cut chooses the **transition** there. Where two clips overlap, the end of the selected one is the one you drag.
  - Drag an **edge to trim**, the **middle to move**; hold ⌥ and drag to **slip** (another part of the same clip, same place
    and length), or an end to change the clip's **speed**. Edges stick to cuts, markers, beats and the playhead; **N** turns that off, ⌃ held while dragging too.
    The playhead goes along with the edge you drag, and the preview shows the frame there as the video will show it, with its
    time in the file. Pull a clip's start and only that end moves; the row closes up when you let go. Esc gives it up.
  - Drop files between clips to insert them, above the clips to lay them over, with ⌥ onto a clip to replace it (its look,
    framing and length stay).
  - Drag on the ruler to scrub. Pinch, ⌘ and the wheel, `=` and `-` zoom; `0` shows the whole video.
  - Right-click for the rest: replace, duplicate, leave out, freeze frame, lift above the clips, **Use This Clip's Frame Rate (N fps)**, markers' names…
- **Preview:** drag the picture of the selected clip to frame it, pinch to zoom it. Titles, pictures above, captions and
  covers are dragged and resized where they are; a title is typed in the picture. **B** puts a before / after divider across
  it, **F** fills the screen, and **View** in the bar above shows the histogram and clipping, and each site's **safe area**. Nothing
  else lies on the picture: what RawBoy is working on is behind the progress button in the bar, notes stand in a line under it.

**?** (beside Export and on the empty screen, or ⌘/) explains the window and lists every shortcut. These are the keys from the start: Settings › **Shortcuts** gives any of them, and commands without one such as Freeze
frame, a key of your own ([desktop.md](desktop.md), Keys and mouse).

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
| T | Add a title |
| H | Leave out what is selected, or show it again |
| N | Snapping on / off |
| B | Before / after divider |
| F | Full screen |
| = / - / 0 | Timeline in / out / the whole video |
| G | Save the frame under the playhead as a picture (TIFF, PNG or JPEG) |
| ⌫ | Delete what is selected |
| Esc | Stop a drag, picking or the full screen, then deselect |
| ⌘D | Duplicate |
| ⌘A | Select all clips |
| ⌘C / ⌘V | Copy a clip / paste its look (the clip keeps its own source format); ⌥⌘V asks what to paste: look, framing, speed, sound |
| ⌘Z / ⇧⌘Z | Undo / redo (a drag is one step) |
| ⌘S / ⇧⌘S | Save the project / save as |
| ⌘E | Export |
| ⌘/ | Help |

### A clip

The switch at the top of the side panel goes between what is selected and the **whole video**. A clip's settings are in six parts:
**Look, Light, Frame, Covers, Speed** and **Sound**; a dot marks a part with changes, and each can be reset by itself. The **…** beside the
clip's name has what concerns its file: **Recorded As**, **Patch Dropped Frames**, **Use the Whole File**, **Use This Clip's Frame Rate (N fps)**, **Replace…**, **Leave Out**.

- **Look:** every look (RawBoy's and your LUTs) or film stock on the clip's own picture, with its light and colour; click one, and
  set its strength. **Onto All Clips** gives it to every clip.
- **Light:** exposure, contrast, highlights, shadows, warmth, tint, saturation, grain. **Match to…** brings the
  exposure and white balance to another clip's.
- **Denoise:** off until you pick **Auto** or **Manual**, per clip. RawBoy measures each frame's noise, so a clean clip is left
  nearly as it is. Auto picks the amounts. Manual has **Brightness** (grain), **Colour** (blotches) and **Over time**: still
  parts are blended with the frames before them, which you see while playing and in the export. **In All Clips** gives every
  clip the same. Photos are denoised in Pro. A saved frame has it too. A 4K frame takes about 9 ms more (measured on an
  M-series Mac).
- **Skin retouch:** one slider, **Smooth skin**, off until you move it. RawBoy finds the faces in the clip (Apple's Vision, on
  this Mac) and evens out their skin; pores, eyes, brows, lips and hair stay as recorded. **In All Clips** gives every clip the
  same amount.
  - It follows up to four faces at once through the clip, and works with log and HLG clips, turned clips and slow motion.
  - Only faces, not necks or hands. Faces turned well to the side may not be found. Photos are retouched in Pro.
  - An export waits until the faces are found. The divider shows the clip without it on the left.
- **Recorded as:** Rec.709, Apple Log, HLG, Sony S-Log3 (S-Gamut3 and S-Gamut3.Cine), Fujifilm F-Log and F-Log2, Nikon
  N-Log. Automatic reads what the file says; camera logs often don't say. When a clip taken for normal video looks
  flat, Look asks what it was recorded as.
- **Frame:** fill the frame, or show the whole picture over a blurred copy or a plain colour; quarter turns, mirror. **Follow
  the subject** keeps a person (or whatever you choose) in the frame; drag the picture where it goes wrong and the path is
  corrected around that moment. **Steady the picture** takes out hand shake, sideways, up and down and round. With the
  phone's motion file (`.motion`) beside the video, under the same name, the shake is read from it; without one it is found
  from the picture itself. It works inside a 10% closer frame; where the shake is larger than that, it steadies less there.
- **Covers:** a face, a body part, a sign or anything else hidden under one of the looks of Pro's Censor, which follows it:
  - **Lens blur** (strength, iris), **light leak** (five types, palettes, rotation, brightness, softness, texture) or **lens
    flare** (six types, direction, colour), each with its size and edge softness, **Random** (any type) and **Another One** (the same type, drawn anew). Under every
    look the picture is averaged first over a good part of the cover's size, so a light never lets the original through.
  - **Cover Something…** covers what you click or draw a box around; **Find** looks through the whole clip for faces, private
    parts or both. A clip can have any number of covers, and up to 16 of them on the picture at once. With more at once
    nothing is exported: RawBoy names the clip and the time.
  - **Correct it on the picture:** drag a cover, or its corner to resize it. That holds for the moment you see and goes back to
    what was found in 1.5 seconds before and after; correct it again further on where it stays wrong. **Size throughout** in the
    panel is for all of the clip. Right-click a cover for **Undo My Changes Here**, **Remove Only Here** (until it next goes away
    by itself) and **Remove This Cover**.
  - RawBoy lists the stretches where its tracker wasn't sure, to be looked at one by one. A version can leave the covers out.
  - **OK for Claude:** in the Cover panel of a clip (or a picture/clip above the video), **Check…** plays the unsure stretches first and then the whole clip by itself (with its covers, framing and grade, at 1× speed, without titles, overlays, transitions or neighbours) before enabling **OK for Claude** for the version on screen. **Take Back** removes the mark (undo doesn't bring it back), and **Mark Every Clip…** marks all eligible visible clips and overlays in that version after one confirmation. Marks are saved in `.rbvideo` with this Mac's id and a snapshot of the file, range, framing, covers and Auto Cover settings (splits, duplicates, shorter trims, grade, speed, title and sound changes keep the mark; longer trims, moved/changed covers, framing/size changes, new versions or replaced files clear it). While **Settings › Claude › Pictures** is set to *Clips marked OK for Claude*, a small green sign appears on marked timeline clips in that version.
- **Auto Cover** (the tool bar, or the panel of the whole video): switch it on for private parts, faces or both, choose a look,
  and every clip, those you add later too, is looked through in the background and covered. An export waits until all of it is
  done, and isn't written when a clip can't be looked through. Two covers on the same spot become one, but only where the one
  that stays hides what is under the other. Remove a cover that hides the wrong thing (right-click it):
  it isn't put back unless the clip is trimmed longer. Its look can be changed for all covers at once; a cover with a look of
  its own keeps it.

  **Detection** (0–100 %, default 70 %; in the whole-video panel, with a shortcut in the bar's Cover menu) sets how much
  Auto Cover detects and covers, applied when you release the slider and remembered when Auto Cover is switched off or
  cancelled (never restoring 0 %). **70 %** is the standard setting; changing to **0 %** clears untouched automatic
  covers and covers nothing automatically (covers made by hand or with **Find**, as well as automatic covers whose
  position, size or look was changed by hand, stay); lower values require stronger detections and shorter holds so less
  is covered; higher values up to 100 % keep every 70 % detection and track intact while adding lower-threshold
  detections, contrast- and shadow-lifted passes for dark or flat footage, longer holds with full lead-in, and stricter
  fabric checks under *Bare skin only*, so raising Detection above 70 % never covers less than 70 %. Changing Detection
  looks through clips again as needed, and exports and saved frames wait for it.

  **Bare skin only** leaves chests and hips uncovered while they are dressed. A model that tells skin from clothes looks at them
  twice a second, close up and from further away, as they are and with the light levelled; if one of these looks sees skin, it
  counts. It also checks places where a tracker only believes somebody still is. The cover comes on a moment before the clothes
  go, and stays wherever it isn't clear. So swimwear and low necklines are covered too. Sheer or tight fabric counts as dressed.

  Everything happens on this Mac. Chests and hips are found from how a body stands (Apple's Vision), dressed or not, and both
  men's and women's. **It can miss something:** a close-up that shows no more of the body, somebody small, dark or half
  hidden. Watch a covered video through before you publish it.
- **Speed:** 10-2000 %, by slider, by step, by typing how long the clip should last, or by ⌥-dragging one of its ends on the
  timeline; ramps along the clip; **Every Recorded Frame** for high frame rate clips (conformed clips follow later changes to the project's frame rate at one recorded frame per output frame, without touching hand-set speeds or sound raised afterwards); **Use This Clip's Frame Rate (N fps)** to match the project's frame rate to the clip without changing its size (also in the clip's right-click and **…** menus, and for video freeze frames). **Keep the sound's pitch** off lets
  slowed sound go deep and hurried sound high.
- **Frames in between** (shown where the speed lacks frames or leaves some out):
  - **Recorded ones only** repeats or skips frames. Nothing is made up; slow motion steps.
  - **Blended** mixes the recorded ones: a soft double picture in slow motion, motion blur in fast motion (good for
    time-lapses). Works on every Mac.
  - **Drawn in** makes new frames with Apple's frame interpolation (macOS 15.4 or later on Apple silicon). Clips recorded at
    30 fps usually hold up to about half speed; the slower, the more hands, water and things that cross each other smear.
    Recording at 60 or 120 fps is always better. On an M4 a second of finished video takes about a second in 1080p and two
    in 4K, and the first clip a few seconds more.

  The frames are made for exactly the moments the video shows, on this Mac, into a ProRes copy in `RawBoy Proxies` next to
  the clip. After a change of speed, a longer trim, or a project frame rate change they are made again by themselves when
  still needed (including for clips lifted to the row above, and ignored when the new rate plays the recorded frames
  directly); exports wait for them, and saved frames never read a stale copy.
  Clips are done one at a time, patched dropped frames included; the job says how many more wait behind it.
  Before each one the free space on that disk is checked: without room for the copy and 2 GB to spare it isn't started,
  the video says so, and the clip keeps its setting.
  **Settings (⌘,) › Video › Scratch folder** puts these copies, and the proxies, in a folder of your choice instead, for
  example on a fast external disk. While that folder can't be written they go beside the clips.
- **Dropped frames:** the panel says how many frames the camera left out of a clip, and at how many places. **Patch dropped
  frames** also looks for places where the last frame was only repeated, and puts new frames in all of them. The arrows go
  from place to place, **In All Clips** does the same for the rest.
  - The new frames are drawn from those on both sides (macOS 15.4 or later on Apple silicon), otherwise mixed. Everything else
    still plays from the recording; only short stretches round the holes are copied, into `RawBoy Proxies`.
  - A gap longer than 0.3 s stays as it is, and nothing is made up across a cut. In a scene where nothing moves, a repeated
    frame can't be told from a recorded one, and doesn't show either.
  - It works with slow motion, ramps and the steady picture. An export waits until the frames are made.
- **Sound:** volume, fades, and **Clean up the voice** (Apple's voice isolation, with an amount).
- **Transition in** (Speed, or the mark on the timeline): cut, crossfade, dip to black or white, push, wipe, zoom, light leak, lens flare. A transition is at
  most half of either clip.

### Titles, pictures, lights and captions

- **Titles** in six styles and any installed font, with a quiet way in. **Pictures above:** a logo, photo or second clip,
  with size, opacity, and a normal or Screen blend. **Light leaks** and **lens flares** swell and fade over their length.
- **Captions** are written down from the speech on this Mac, in Ukrainian or English (or let it decide), word by word; correct the text in the
  list, colour the word being said, burn them in (white with a thin outline, yellow with a black outline as in films, on a
  dark panel, or large and bold) or save SRT / VTT. The first time, a speech model of about 0.6 GB is
  downloaded (into Application Support); generating captions sends no sound and no text off the Mac (if you switch on
  *Let Claude edit* in Settings › Claude, Claude can read the transcripts through the MCP helper).

### Sound

Any number of sound tracks. Music goes down only **while someone speaks** in the clips or the voice-over. **Even loudness**
brings the whole video to -14 LUFS with peaks below -1 dB, what the sites play at. **Record a Voice-over** records the
microphone while the video plays. **Markers on the Beats** marks a song's beats. **Align Cuts to Beat** (in the Main version, from the sound's panel and right-click menu, the whole-video panel's *Music
and voice* section, or Video › Align Cuts to Beat) moves each cut between clips onto the beat nearest its original time
across all pieces of the selected music track (or the longest music track, ignoring voice-overs) in one undo step: longer
shots prefer 4/4 bar lines, transitions align by their midpoint, clips only trim or extend within their available
material (photos and freeze frames lengthen or shorten freely, clips with covers never extend past their tracked or
searched span, and shots never shrink past a sensible minimum) without changing speed or clip order, all music tracks
stay pinned while titles, overlays, markers and voice-overs follow, and any cut that cannot reach a beat stays as it was
(the action reports how many were left).

**Generate Music…** (the Add menu, the panel's *Music and voice* section, the Video menu) makes an instrumental track
from a description, on this Mac. Two models: **Stable Audio 3 Small** (Stability AI; the lighter one, offered first) and
**ACE-Step 1.5** (2B turbo), or **Both**, which makes a take with each to compare; the choice is remembered. Pick a
starting point or write your own (in English), a length (the video's own, 5 to 120 s; a longer video gets 120 s with
*Repeat to the end* on) and, if you like, a tempo. **Listen**: a take is shown as a timeline of its loudness with the
playhead and the time, and a click or a drag anywhere on it plays from there. Ask for **Another**, then **Add to Video**:
a normal music track, one step to undo, saved as `Music N.wav` (24-bit) beside the project, where voice-overs go. It is
levelled to -1 dBFS at most (never clipped) and faded out at the end. A model is downloaded the first time it is asked
for (from Hugging Face, checked by size and SHA-256, into Application Support; **Remove Model** takes it off again);
nothing you type leaves the Mac. Claude's `video_music` generates with Stable Audio only.

| | Stable Audio 3 Small | ACE-Step 1.5 2B turbo |
|---|---|---|
| Download | 1.7 GB | 5.6 GB |
| A minute on an M4 | a few seconds, about 2.5 GB of memory | about 25 s, about 4.3 GB |
| Terms | [Stability AI Community License](https://stability.ai/community-license-agreement), [Gemma Terms of Use](https://ai.google.dev/gemma/terms) | MIT ([ACE-Step](https://huggingface.co/ACE-Step/Ace-Step1.5)), Apache 2.0 ([Qwen](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B)) |

ACE-Step is run by [acestep.cpp](https://github.com/ServeurpersoCom/acestep.cpp)'s `ace-lm` and `ace-synth`, built from
a pinned commit by `ios/native/acestep.sh` (part of `ios/native/build.sh macos`) into the app's `Contents/Helpers`. The
description goes to it unchanged (`use_cot_caption` off): its planner otherwise writes a new one, about other music.

*Powered by [Stability AI](https://stability.ai).*

### Versions

The tabs over the preview (one menu in a narrow window) are the shapes the video goes out in: **Main**, and 16:9, 9:16, 4:5, 1:1 or your own. Each has its own
framing and places for titles, and may leave clips out; everything else is one edit. In an upright shape, captions and new titles
start clear of what Reels, Shorts and TikTok draw over the picture. In every shape a new title that would lie over the
captions goes above them.

### Projects

`.rbvideo` files (JSON, version 3; older ones open), next to the media by default, with paths relative to the project
file. Once saved, a project **saves its changes by itself**. If a save fails, RawBoy offers **Save As…** or **Save Anyway**, which makes a missing folder again. A video that was never saved, or was open when RawBoy ended,
is offered the next time. Files that were moved or renamed are looked for by name and length next to the project and next
to the other clips; **Locate…** searches another folder.

**From RawBoy Viewer:** its **Send to RawBoy Video** (right-click menu and Photo menu, for the selected videos, RAW takes
and folders; double-clicking a `.rbraw` take does the same) opens `rawboy-desktop://video?path=…`: Desktop switches to
Video and adds them (folders: the videos and takes inside) as clips at the end of the timeline, converting through ffmpeg
when AVFoundation can't show them and developing takes as above. In Browse mode the same command is in-process
(`DesktopHandOff`).

## New Montage

Video › New Montage… (or the empty screen's button): pick photos and clips (in the order given) and a song. The beats are
found in the song (tempo, beats, the downbeat), and every cut lands on a beat, longer shots on bar lines. Pace (fast,
medium, slow), transitions (cuts on the beat, crossfades, mixed), sequence size and frame rate, the clips' own sound on
or off, and **Shuffle** for another set of moves and transitions. The result is an ordinary timeline: every cut, move and
transition can be changed afterwards. A port of the web Montage page's planner (`web/src/montage/`); its titles and
smart edit aren't ported.

## Export

**For sites:** tick YouTube, YouTube Shorts, Instagram Reels, TikTok and Patreon and export them together. Each gets the
version whose shape fits, at the size, frame rate and bitrate the site asks for, under its own file name; what is over a
site's limits (length, file size) is said before you export. Where a site would draw its buttons over captions or titles, **Move
Them** puts them just out of the way in that version. Extras: a cover picture, YouTube chapters from the named
markers, a version without music, captions as SRT and VTT, and a short preview for a Patreon post. The sites' numbers are plain
data with a date (`VideoDestination`).

**One file:** H.264, HEVC or ProRes 422 HQ (`.mov`), with AAC sound. HEVC can have **10 bits a colour** (ProRes always
does): skies and dark walls keep their steps instead of banding. Rate control (not for ProRes):

- **Quality:** the encoder's quality setting where it takes one, else a bitrate from the frame size and rate.
- **Bitrate:** an average video bitrate in Mbit/s.
- **File size:** a target in MB; video bitrate = (size × 8 × 0.98 − sound bitrate × duration) / duration.

**Multi-pass** (bitrate and file size): VideoToolbox's own passes where the encoder offers them. When it doesn't and a
file size was asked for, RawBoy encodes again at a bitrate corrected by how far the first file missed (once, when it
missed by more than 4 %). The queue line says how many passes ran.

macOS's video reader sometimes stops answering, about once in some thousands of short exports. After 10 seconds without a frame a new reader
carries on from the last one that came; when three in a row stand still, the export fails and the queue goes on. About once in a hundred
thousand frames it hands over the picture of the next frame instead; the export sees that by the picture's own time and reads the frame again.

**Jobs** run one at a time: exports, looking through clips (covers, faces, steadying, dropped frames, speech, beats),
frames in between, voice clean-up, captions, music and its download, converting imported RAW takes and other formats, and
Claude's video jobs. The button with the progress ring lists the one that runs and the ones **queued** behind it, each
with its Cancel. They run in the order asked for; an export first has made what it lacks (each a job of its own), then
takes its turn to be written. Short background reads (frame times, the beat marks, sound whose pitch follows the speed)
don't queue.

**Presets** are built in and your own (Save Preset). Exports go into a **queue** and run one after another while you keep
editing; each takes a snapshot of the project when queued. The In / Out marks limit what is exported. Frame rates are the
exact ones: 23.976, 24, 25, 29.97, 30, 50, 59.94, 60.

## How it works

`ios/Desktop/Video/`. Pure files (Foundation only, tested in `EngineTests/VideoEditorTests.swift` and
`VideoRulesTests.swift`, meant to serve Windows too):

- `VideoProject.swift`: clips, sound tracks, the export range, timeline edits (`starts` with overlaps, `locate`, `split`,
  trims), relative paths, the `.rbvideo` coding. `VideoTime.swift`: exact frame rates, speed ramps, markers, snapping,
  dragging, finding files again (`VideoRelink`). `VideoFrameRateDetect.swift`: detecting the project's frame rate from the
  clips on the clip row or from one clip. `VideoBeatAlign.swift`: aligning timeline cuts to a music track's beats and bar
  lines within each clip's material. `VideoTape.swift`: sound whose pitch goes with the speed, resampled here
  because AVFoundation's own (`.varispeed`) never ends when an `AVAssetReader` reads it. `VideoFraming.swift`: crops, fills, tracks (follow, covers).
  `VideoSteady.swift`: how a picture moved from frame to frame (`VideoShakeFinder`, by its patches, those on a moving subject
  left out) and the path that is taken out (`VideoStabiliser`); all shifts are fractions of the picture, never pixels.
  `VideoMotionData.swift`: the same steps from a `.motion` file's gyro and lens stabilisation (`VideoSteadyTests.swift`). `VideoCovers.swift`: covers and their looks, Auto Cover's rules (what has been looked through, what an export
  still waits for). `VideoClaudeCheck.swift`: pure Foundation model for "OK for Claude" checks (`VideoProject.checked`),
  file stamps (size + nanosecond mtime), per-Mac id, eligibility and solo check previews. `VideoBody.swift`: private parts and faces from a body's joints, the `VideoCoverDetection` percentage-to-threshold mapping, and what is seen frame by frame linked
  into tracks (`VideoBodyTests.swift`). `VideoWords.swift`: titles, pictures above, lights, transcripts, captions, SRT / VTT.
  `VideoVersions.swift`: versions (`applied(_:)` = the project as a version shows it), sites, extras.
- `VideoLogCurve.swift` (the camera makers' published formulas), `VideoLoudness.swift` (BS.1770 loudness, limiter, where
  music goes down), `VideoExportSettings.swift`, `Montage.swift` (beat tracking and the planner, with the web's cases).
- Generate Music: `VideoMusic.swift` (the request, prompt and length rules, levelling, the WAV file), `VideoMusicNpz.swift`
  (reads the model's files, memory mapped), `VideoMusicTokenizer.swift` (SentencePiece BPE, the same ids),
  `VideoMusicDownload.swift` (the model's files, their hashes, the resumable download), `VideoMusicStudio.swift` and
  `VideoMusicSheet.swift` (`VideoMusicTests.swift`). The model itself is `Desktop/Music` (the only code that needs MLX,
  compiled into the app only): a port of Stability's MLX reference. To check it after changing it or MLX, dump the
  reference's stages and run the app with `RAWBOY_MUSIC_PROBE` / `RAWBOY_MUSIC_PARITY` (`MusicProbe.swift`). MLX is
  pinned to 0.31.4, the last release CI's Xcode builds (later ones need Swift tools 6.3).

The Mac's part (AVFoundation, Metal, Vision; tested with clips made on the spot in `VideoPipelineTests.swift`, and through the model,
the timeline's mouse methods and the screens in `VideoEditorUITests.swift`; `RAWBOY_VIDEO_SNAPSHOTS=<folder>` keeps pictures of the screens):

- `VideoTimeline.swift`: an `AVMutableComposition` with two video and two clip-sound tracks (clips alternate, so
  transitions overlap), tracks for pictures above and for sounds, speed by `scaleTimeRange`. Photos and held frames play a
  black filler clip (`VideoFiller`) so every moment has source frames; the compositor draws the picture instead. One
  `VideoGradeInstruction` per stretch between boundaries; `VideoGradeCompositor` (16-bit float) works out transitions,
  moves, tracks and fades per frame.
- `VideoGradeRenderer.swift`: the web Video page's grade (`web/src/video/render.ts`) in Metal, compiled at run time (keep
  the two in step; with the Mac-only controls at rest both draw the same), plus the camera logs, white balance, tones,
  blurred fills, covers and lights. Covers: a small copy of the picture with mipmaps, from which each cover's ground is averaged
  or blurred, then the leaks and flares over them, drawn by Pro's own shaders (`shaders/cover_light.glsl`, engine
  `metal/CoverLight.swift`); `VideoCoverLooks.swift` turns a cover into Censor's terms. `VideoText.swift` draws titles and captions into pictures it lays over.
- `VideoExporter.swift`: `AVAssetReader` (one for the sound, one for each pass and range of the pictures, replaced when it stops
  answering or gives the picture of a later frame: `PassFrames`, `VideoGradeCompositor.isEarly`)
  → `AVAssetWriter`, 10-bit, multi-pass, loudness measured first, then applied with a limiter.
- `VideoAnalysis.swift`: Vision's people and object tracking, shake, speech (SoundAnalysis), waveforms, voice isolation
  (Apple's AUSoundIsolation), thumbnails, the microphone. `VideoBodyFinder.swift`: faces and body poses all through a clip, 15
  times a second, with a tracker where one isn't seen. `VideoRetime.swift`: the copies with frames in between
  (blended, or drawn by VideoToolbox's frame interpolation); `VideoClip.shownMoments` says which moments they hold.
  `VideoDrops.swift` (pure) finds missing frames by the frames' times and by how much each differs from the one before, and
  says which pieces of a clip the timeline takes from the file `VideoRetime.patch` made.
  Denoise (`VideoClip.denoise`): `VideoNoise.swift` (pure) measures each decoded frame's noise on the CPU,
  `VideoClipDenoiser.swift` filters it before the grade, the ground copy and the covers, with the last output kept per file
  and per player or export.
  `VideoFaces.swift` (pure) follows the faces `VideoFaceFinder` finds, 15 times a second, in the stored frame's own
  coordinates; `vgRetouch` in the renderer's shader smooths them before covers and grade.
  A file's sound is read only through `VideoSoundReader`: AVFoundation makes its caller wait, and with as many waiting tasks as Swift
  has threads the app stood still, so the waiting is done on a queue of its own, two files at a time.
  The interpolation takes half-float RGB alone (an M4 on macOS 27 lists no other format).
  `Desktop/Speech/VideoCaptioner.swift`: Whisper through WhisperKit, the only code that needs it.
- `VideoConverter.swift`: ffmpeg discovery and proxy conversion (`Process`).
- Engine `pack/RawTakeConverter.swift` (macOS) + `ios/native/rawboy_rbraw.cpp` (`rb_rbraw_*`, macOS slice only, wraps
  `app-video/src/main/cpp/raw_video_reader.cpp`): reads a take, develops each frame on the CPU (Malvar-He-Cutler
  demosaic, lens shading, white balance, clipped highlights to neutral, camera → Rec.2020, the app's base exposure) into
  Apple Log, ProRes 422 HQ. The shading map holds R, G, B, 1 over the whole sensor, a take is a crop of it (`ShadingArea`).
  Raise `developVersion` when the picture changes: files made before are developed again.
- `VideoEditorModel.swift` (state, undo, `revision`, the player) with `VideoEditing` (timeline edits), `VideoStudio` (analyses,
  captions, voice), `VideoAutoCovering` (Auto Cover's work in the background and before an export), `VideoSaving`, `VideoExporting`; what is selected and the panel's parts are in `VideoSelection`; the screens are
  `VideoEditorView` (the bars, the panel's place), `VideoStart` (an empty project), `VideoPreview`,
  `VideoTimelineView` (one AppKit canvas, magnified by its scroll view for Interface size), `VideoInspector` + `VideoInspectorParts` + `VideoCoverPanel` + `VideoClaudeCheckSheet`, `VideoExportSheet`,
  `VideoMontageSheet`.
- **MCP assistant:** `ios/DesktopMCP/main.swift` (`rawboy-mcp`, embedded at
  `Contents/Helpers/rawboy-mcp`, built with MCP Swift SDK 1.0.0) speaks MCP over stdio and forwards calls over a private
  per-process Unix socket (`~/Library/Application Support/RawBoy Desktop/Assistant/<pid>.sock`, mode `0600` in a `0700`
  folder, peer UID verified via `getpeereid`) to `ios/Desktop/Assistant/` (`AssistantWire`, `AssistantCatalog`,
  `AssistantPaths` (pure Foundation path policy, symlink/component checks, exclusive/free-name writes, `AssistantFolderApprovals`,
  `AssistantMediaFinding`), `AssistantServer`, `AssistantHandler`, `AssistantEdits`, `AssistantEditSchema` (what the client
  is told about each operation; Foundation only), `AssistantActivity` (the line and Stop), `AssistantJobs`, `FrameDescribing`,
  `AssistantLookSheet` (in-memory sRGB JPEG contact sheet composer with timecodes and zero metadata), `AssistantSettingsView`),
  `ios/Desktop/Describe/` (`DescribeEngine`, `TransformersTokenizerAdapter`, `DescribeProbe`; app
  only, `mlx-swift-lm` 3.31.3 + `swift-transformers` 1.3.5, taking turns with `MusicMaker` through `MLXShared`: music goes
  first), and `Desktop/AssistantBridge.swift`. Off by default until switched on in Settings › *Claude* (available in Release
  builds too); exposes `rawboy_status`, `video_timeline`, `video_catalog`, `video_transcript`, `video_moments`, `rawboy_jobs`
  (`list`, `wait`, `cancel`; at most 4 background jobs at once), `video_describe` (local Qwen3.5 4B 4-bit VLM downloaded on
  request into `Application Support/RawBoy Desktop/Describe`, strict JSON schema, one call without `clip` covers the whole
  timeline, free-text `note` omitted whenever Auto Cover is on or a clip has covers unless *Describe freely* is switched on;
  requires >= 16 GB RAM, unloads after 60 s idle and on memory pressure; an export stops the frame being described, frees the
  model and lets describing go on when the last export is over; `RAWBOY_DESCRIBE_PROBE` for local benchmarking),
  `video_analyse` (`transcribe` saving transcripts as one labelled undo step without setting `captions.burnIn`;
  `find_covers` looking through a clip, photo, freeze frame or footage overlay and strictly adding `own` covers only for
  finds not already covered at least as well, leaving every existing cover and `searched` untouched, keeping `coversShown`
  the owner's choice with a warning where covers are off, refusing crowded covers > 16 at once, returning only counts per
  part and `first_seen` source seconds — never coordinates or pictures; and `follow` tracking a person, face or salient
  object in a video clip and enabling subject following in one version or the main edit without touching selection,
  playhead or `versionID`),
  `video_edit` (pure `AssistantEdits` applying `keep_ranges`, `split`, `trim`, `move`, `remove`, `hide`, `speed`, `transition`,
  `grade`, `title`, `sound`, `framing`, `version`, `captions`, `marker`, `auto_cover` — switching Auto Cover on with *Bare
  skin only* off and Detection at least 70 %, or widening its parts to a superset, never narrowing, lowering, changing its
  look or touching remembered preferences — with `"as"`/`"$name"` bindings as one labelled undo
  step shown in the Edit menu as *Undo Claude: …*, worked out on a copy off the main actor and put in only if
  `expected_revision` still holds, waiting up to 5 s while dragging, never touching selection/playhead/active version, and
  refusing any edit that weakens covers, Auto Cover, Detection, *Bare skin only*, `coversShown` in any version, or `checked`,
  or trims a covered clip out past what its cover follows), `video_undo` (undoes only Claude's own newest undo step, and
  refuses if going back would remove or change any cover — including covers Auto Cover added meanwhile via `learn` — or
  weaken Auto Cover or `coversShown` in any version; the user's own ⌘Z is unchanged),
  `video_show` (selects a clip and seeks the playhead), `rawboy_find_media` (walks approved folders off the main actor via
  `AssistantMediaFinding`, skipping hidden files and symlinks leading outside, 200 rows/page with cursor and count cap),
  `video_import` (background job sharing `importClips` with `addFiles`, one labelled undo step for clips and sounds in order,
  setting an empty automatic project's size, without touching `busy`/selection/playhead/`message`), `video_project` (`new`,
  `open`, `save_as` without panels or alerts, flushing autosave and refusing to discard unsaved work, exclusive writes on
  `save_as`, switching to Video mode), `video_export` (one job per call for `sites` or `settings` + `extras`, sharing
  `siteExport` and extras rules with `exportForSites`, writing to temp files and moving atomically into free names
  `Name 2.mp4` without ever overwriting, checking `withCovers` and `crowdedNote`, warning when covers are off or Detection is
  0, listing visible clips that aren't marked OK for Claude in that version in both the job result and the Export queue row,
  single-job cancel that never cancels the user's exports while letting the user cancel client exports in the Export panel),
  `video_look` (read-only; returns one sRGB JPEG contact sheet of 1 to 12 frames with timecodes, no metadata and no file
  names, over MCP image content from `video_look` alone, only when Settings › *Claude* › *Pictures* is *Clips marked OK for
  Claude* and every clip and overlay visible at every requested time via `VideoTimeline.visibleItems` — including both sides
  of a transition and cut-rounding neighbours — has a valid owner mark for that version and Mac, covers are shown, Auto Cover
  is not at 0% or still searching/failed, covers are not crowded, files are present and unchanged before/after rendering, and
  marks/settings/Stop are re-checked right before replying; works while exports run and cancels on Stop or client disconnect),
  `video_montage` (background job sharing `buildMontage` with `makeMontage` for identical projects per seed, refusing to
  discard unsaved work before starting and again before replacing, refusing folders among `files` with a pointer to
  `rawboy_find_media`, failing on unreadable songs instead of falling back to 120 BPM, skipping unreadable/offline media
  with a report, leaving Auto Cover off and warning when the replaced project had it on; choices listed in `video_catalog`
  under `"montage"`), and `video_music` (`add` sharing `loadAudioTrack`/`insertAudioTrack` with `addAudio` in one labelled
  undo step starting at 0 s without `at`; `generate` as a cancellable job using `musicMaker` + `MLXShared` only when the
  music model is already installed — never downloading, never touching the Generate Music sheet's state or take, refusing
  with `app_busy` while the sheet runs, saving atomically to a free `Music N.wav` that counts as in the project; and `align`
  sharing `computeBeatAlign`/`detectBeatGrid` on the main edit regardless of the version on screen, running as a job when
  beats aren't known yet and verifying every cover rule before committing).
  Unknown folders return `needs_approval` and show a non-modal one-line prompt in the
  Video window (at most 1 per folder, 3 waiting, persisted in Settings › *Claude* › *Approved folders* with **Remove**; `/`,
  home, `/Users`, `/Volumes`, `~/Library`, `/System`, `/Library`, `/Applications`, libraries (such as Photos') and hidden
  folders can never be approved). While a call or job runs, and for 10 s after a call, the Video window shows `"Claude: …"`
  with a **Stop** button that cancels client jobs and active `video_look` calls, clears waiting folder requests and refuses
  further calls until the user clicks **Allow Again** (in the Video window or Settings › *Claude*).

## Not yet

Denoise from the sensor's noise profile before RAW takes become ProRes (Denoise measures the noise from the picture instead),
editing by the text of what is said, shortening pauses, the montage's smart edit, DNG frame grabs, HDR export, the full
Pro develop per clip, iPad, Windows. Not planned: AV1.
