# RawBoy Web

RawBoy in the browser: the **RawBoy** tab (every control), the **Auto** tab (automatic develop + film looks,
batches) and the **Browser** tab (culling a folder of raws), on the same engine as the Android apps. What it does for its
users is in [RawBoy Web](../docs/web.md).

RawBoy Desktop for Windows shows this code too (`desktop.html`, `src/desktop/`; see [windows/README.md](../windows/README.md)).

- Decoding: the engine's C++ (LibRaw 0.21.3, the Adobe DNG SDK for JPEG XL DNGs, DNG opcodes, blemish healing, band
  downscaler, jpegli) compiled to WebAssembly (`native/`), running in a Web Worker.
- Develop: the same GLSL as Android (`../shaders`, unchanged) in WebGL2, for the preview and tiled export.
- The Kotlin engine is ported file for file to TypeScript in `src/engine/` (same names; Kotlin stays the reference).
- Skin retouch / blemish removal / face metering: the same MediaPipe models, through `@mediapipe/tasks-vision`.
- AI denoise and Portrait blur's depth estimate: ONNX Runtime Web (AI denoise needs WebGPU).
- Export: JPEG with jpegli (16-bit in, 4:4:4) or TIFF 8/16-bit, as a download. Auto's **Export all** writes into a
  folder you pick (Chrome/Edge) or downloads one ZIP.
- **RawBoy Packer** (`packer.html`, `src/packer/`; http://localhost:5173/packer.html in dev): raws and DNGs to DNGs,
  deployed as its own site (`../docs/packer.md`). Needs `rawboy-full.wasm`, i.e. the DNG SDK.

- **RawBoy Montage** (`montage.html`, `src/montage/`, prototype): photos and clips cut to music (`../docs/montage.md`).

- **RawBoy Video** (`video.html`, `src/video/`; http://localhost:5173/video.html in dev): pick a clip, choose a look or
  film stock, preview it live and export the graded clip. Input can be a flat RawBoy Camera clip (Apple Log, Rec.2020
  codes tagged BT.709), normal Rec.709 video or HLG. WebGL2 for the preview. **Fast export** runs in a Web Worker
  (`exportWorker.ts`): mediabunny decodes with WebCodecs, the same shader grades each frame on an OffscreenCanvas, and
  it re-encodes to mp4 named `<clip name>-rawboyvideo-<hd|4k|…>.mp4` (copying the audio) as fast as the decoder and encoder go, with no preview and a progress bar;
  without WebCodecs the page offers only the real-time export (plays the clip into `MediaRecorder`). The Camera's flat clips are recorded with an exposure raise
  (to keep shadow detail) that the page undoes before the look: it reads it from the file name
  (`-flat+1.0ev.mp4`; older `-flat.mp4` clips = 0) and has a slider to override it. Looks are the
  bundled `.cube`s; film stocks are the 2-LUT spektrafilm bundles, without halation (grain is simple luma noise).
  Export options (`exportOptions.ts`): **Quality** Compact / Optimal (default) / High quality (mediabunny quality levels low / high / very-high,
  so the bitrate follows the picture size and codec; the real-time export uses 0.06 / 0.12 / 0.22 bits per pixel at 30 fps, ×0.6 for HEVC) and **Format** H.264 / HEVC.
  Only codecs `canEncodeVideo` accepts at the clip's size are enabled; if the chosen one fails at export time the worker falls back to the other and says so. **Full size** (button under the preview) shows the
  current graded frame at the clip's own resolution, Fit to screen or 1:1 (scroll to pan; keys F, 1, Esc).
  **Open RAW take…** opens takes of the RawBoy Video Android app (`../docs/raw-video.md` §6c): a `VID_…` folder or the
  folder holding them (the SSD's), via `showDirectoryPicker`; without it `take.rbraw` + `take.wav` picked or dropped together.
  `rbraw.ts` reads the `.rbraw` with `Blob.slice` (header, footer index or a frame scan, PACKED10 / LOSSLESS10 / RAW16;
  keep in step with `app-video/src/main/cpp/rbraw_format.h`), `VideoRenderer.drawRaw` develops a frame into an RGBA16F
  target as the phone's player does (engine `RawViewfinder.kt`'s shaders; needs `EXT_color_buffer_float`) and grades it
  as input 3 (linear Rec.2020). Size: half (2×2 bin) or full (MHC demosaic). `rawExportWorker.ts` exports frame by frame
  (CanvasSource + the WAV, offset by `audioOffsetUs`, as AAC or Opus) into a `showSaveFilePicker` file through
  `StreamTarget`, else a download. Tests: `src/video/__tests__/rbraw.test.ts` (fixtures written by the app's C++ writer).

## Run locally

Needs Node 22+, Emscripten and CMake (`brew install emscripten cmake`).

```
cd web
npm install
npm run wasm     # first time: builds public/wasm/ (downloads LibRaw and jpegli)
npm run dev      # http://localhost:5173
npm run build:public   # deployable dist/ (rebuilds the WASM; needs the DNG SDK, see below)
```

With the Adobe DNG SDK in `third_party/dng_sdk` (see `../third_party/README.md`), `npm run wasm` also builds
`rawboy-full.wasm` (LibRaw + DNG SDK), which the app loads first; it opens DNG 1.7 / JPEG XL DNGs. Without the SDK
only `rawboy.wasm` (LibRaw) is built and used. The header shows which decoder is loaded.

### RawBoy Viewer's package

`@rawboy/viewer` comes from a release of [RawBoy Viewer](https://github.com/lexusag/RawBoyImageViewer), pinned in `viewer-source.sh`.
`sh viewer-source.sh local` takes it from a checkout beside this repository instead, `sh viewer-source.sh git` goes back; commit only `git`.

## Public build

```
npm run build:public   # dist/ with rawboy-full.wasm; fails without third_party/dng_sdk
```

**Licences** in the top bar shows `../licenses/THIRD_PARTY_NOTICES.txt` (copied to `public/third_party_notices.txt`
by `vite.config.ts`), including the notice the DNG patent license requires. Keep it up to date when dependencies change.

`dist/` is static and can go on any host. The decoder uses threads, which need a cross-origin isolated page:
`coi-serviceworker` adds the headers on hosts that can't send them (GitHub Pages); where you can, send
`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp` yourself.
Check the bundled LUTs' licences before publishing (see [Third-party components](../docs/third-party.md)).

### Cloudflare Pages

`public/_headers` (copied into `dist/`) sends the isolation headers on Cloudflare Pages and Netlify; nginx ignores it.

```
npm run build:public
npx wrangler pages deploy dist --project-name rawboy   # first run asks to log in
```

Publishing a GitHub release does the same in CI (`web` job in `.github/workflows/release.yml`), using the
`CLOUDFLARE_API_TOKEN` (Account → Cloudflare Pages → Edit) and `CLOUDFLARE_ACCOUNT_ID` repository secrets.

Production is `https://app.rawboy.link`, a custom domain on the Pages project `rawboy.pages.dev`; each deploy also gets its own
`<hash>.rawboy.pages.dev` URL. Some networks' DNS filters block `*.pages.dev`.

Custom domain, caching, and getting the site into Google and Bing: [Cloudflare and search engines](../docs/cloudflare.md).

### Google Drive

Opening from and exporting to Google Drive needs a Google Cloud OAuth client ID, an API key and the project number,
built in through `VITE_GOOGLE_CLIENT_ID`, `VITE_GOOGLE_API_KEY` and `VITE_GOOGLE_APP_ID` (GitHub repository variables
in CI, `web/.env.local` locally). Without them the app has no Drive buttons. The Drive window, `drive.html`, must be
served **without** the isolation headers (`_headers`, `nginx.conf` and `vite.config.ts` already do that). Setup steps:
[Google Drive](../docs/google-drive.md).

### Search engines

`index.html` carries the title, description, canonical URL, Open Graph / Twitter card (`public/og-image.png`, 1200×630,
the four app icons) and JSON-LD (`WebApplication`), and a static description of the app inside `#root` that crawlers
without JavaScript read and React replaces on start. The `seo` plugin in `vite.config.ts` fills in the site's address
(`SITE_URL`, default `https://app.rawboy.link`) and writes `robots.txt` and `sitemap.xml` into `dist/`. When the app
gains features, keep that static text and the JSON-LD `featureList` roughly in step.

## Docker

The public build served by nginx with the isolation headers (`Dockerfile`, `nginx.conf`). Build from the repo root,
since the web build uses `../shaders`, `../luts` and `../engine`:

```
docker build -f web/Dockerfile -t rawboy-web .
docker run --rm -p 8080:80 rawboy-web   # http://localhost:8080
```

The wasm stage downloads the Adobe DNG SDK from Adobe (the URL in `../third_party/README.md`) and builds both
variants; the first build also downloads LibRaw and jpegli.

## Tests

- `npm test`: unit tests of the TypeScript engine (identity at defaults, white balance, lens geometry, LUTs, looks,
  naming, EXIF written and read back).
- `node scripts/decode-check.mjs [--full] file...`: decodes raws with the WASM build in Node and prints size,
  orientation, as-shot white, lens data and the 512 px copy's mean.

## Differences from Android

- Files come from the picker, drag and drop or Google Drive; exports are downloads, a picked folder or a Google Drive
  folder, not `Pictures/`.
- Auto's photo view has **Edit in RawBoy**: the photo opens in the RawBoy tab with Auto's settings (both apps share
  one page; on Android they're separate apps).
- Double-click = double tap; drag pans the 100% view; press and hold compares; ←/→ move through Auto's batch.
- EXIF in JPEGs is written from what the decoder read (`PhotoMetadata` in `rawboy.h`, `ExifWriter.ts`): the fields
  Android copies, plus Orientation 1 / Software / sRGB. LibRaw doesn't keep exposure compensation, the time zone or
  the original make/model strings, so LibRaw files lack the first two and get LibRaw's normalised names; DNG SDK files
  have everything. TIFFs carry the same tags.
- The WASM heap is limited to 4 GB: very large raws (≥100 MP) may not open.
- Tested in Chrome on macOS; other browsers need WebGL2 with `RGBA16UI` render targets.
