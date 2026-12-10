# RawBoy Montage (web prototype)

Photos and clips in, a montage cut to the music out. `web/montage.html` + `web/src/montage/`. Unreleased prototype:
not linked from the app yet.

## What it does

1. **Add** photos (JPEG, PNG, HEIC where the browser decodes it, raws) and clips (MP4, MOV), as files or a folder.
   Raws show the camera's embedded JPEG (`engine/browse/EmbeddedPreview.ts`, as RawBoy Browser), so a folder of raws
   opens in seconds; a raw + JPEG pair counts once. Ordered by capture date (`CaptureDate.ts`, `PhotoOrder.ts`) or as added.
2. **Music** (any file the browser decodes): beats found in the browser (`beats.ts`: onset envelope in two bands,
   tempo by a comb over the autocorrelation with a prior near 120 BPM, beats by dynamic programming, 4/4 downbeat).
   About 0.2 s for a 40 s song. Without music, a steady 100 BPM.
3. **Plan** (`plan.ts`, pure): each photo gets the power of two of beats nearest the pace (fast 1.2 s, medium 2.2 s,
   slow 3.6 s), clips twice that (at most 8 s, from their middle); every cut on a beat, shots of 4+ beats on bar lines.
   Transitions: cuts, crossfades, or mixed (cuts, a fade/push/dip every fourth shot), centred on the cut. Fade in from
   and out to black; the music fades with it and loops if shorter.
4. **Ken Burns** (`motion.ts`): zoom in or out (×1.15) around a third; photos much taller or wider than the frame pan
   along their long side. Rects never leave the photo. Seeded: **Remix** gives other moves.
5. **Look**: Original, a RawBoy look or a film stock over the whole montage, with RawBoy Video's shader
   (`video/render.ts`).
6. **Export** (`exportWorker.ts`): a worker composes each frame (`compose.ts`, the same code as the preview), grades it,
   encodes H.264 or HEVC through Mediabunny + WebCodecs, music as AAC (Opus where the browser has no AAC encoder).
   Photos load just before their shot and are dropped after it; clips decode only the frames shown.
   16:9, 9:16, 1:1, 4:5; 720p, 1080p, 4K; 25 or 30 fps; optional title over the first shot.

## Tested

- Unit tests (`src/montage/__tests__`): tempo and beats on synthetic songs (80-150 BPM, with and without hi-hats; loud
  hi-hats may read as double time, then every beat is still found), downbeat, cuts on beats and bar lines, crossfade
  overlap, clip ranges, seeds, Ken Burns rects inside the photo at the output's aspect, photo load size, frame spans.
- Headless Chromium (software GPU and encoder), real files: JPEGs, ARW, RAF, NEF, two phone MP4s, a 118 BPM test song.
  BPM read as 118; cuts in the MP4 found by ffmpeg's scene filter at exactly the planned beat times; clips move, photos
  move. A 25 s 720p montage exported in ~65 s on the cloud VM's software encoder (a Mac's hardware encoder will be
  much faster; not measured). Play, seek, film stock, look, 9:16 and crossfades checked by screenshot.
- Not tested: Safari and Firefox, real songs (only a synthetic one), hour-long batches, 4K export, a clip's own sound
  (left out: music only), playback smoothness of the preview on a real machine.

## Mac or web

| | Web (this prototype) | Mac app |
|---|---|---|
| Reach | Any desktop browser with WebCodecs (Chrome, Edge, Safari 17+); a phone too | Mac only |
| Code reuse | RawBoy Video's shader, Mediabunny export, Browser's raw previews: already web | RawBoy Desktop (Swift + Metal) has the develop engine, the Viewer's folders, AVFoundation |
| Raws | Embedded JPEG (fast) or the WASM develop (slow) | Real develop on the GPU, as RawBoy Desktop |
| Export speed | Hardware encoders through WebCodecs in Chrome/Safari | AVAssetWriter, hardware, fastest |
| Large batches | Memory per tab; File System Access only in Chrome/Edge | No limits, Photos library access |
| Effort | Done as a prototype; polish ~1-2 weeks | Port of the planner (pure TS → Swift) + AVFoundation compositor, ~3-4 weeks |

**Recommendation:** keep it on the web. The planner, beats and motion are pure TypeScript and already tested, the
export path is the one RawBoy Video ships, and a browser reaches the Mac too. Later, a **Montage** mode in RawBoy Desktop
can embed this page (WKWebView) or port `plan.ts`/`beats.ts` to Swift if real raw develops at 4K are wanted.

## Next steps (not done)

- Drag to reorder, pin a shot's length, choose a clip's part.
- Clip sound mixed under the music (ducked).
- Smarter picking: drop near-duplicates and blurred shots, prefer starred photos (Browser's ratings in XMP sidecars).
- Faces for Ken Burns targets (MediaPipe is already in the web app).
- A link from the app's menu, the help sheet, and a Cloudflare route once it is out of prototype.
