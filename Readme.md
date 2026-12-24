<p align="center"><img src="branding/camera.svg" alt="RawBoy logo" width="160"></p>

# RawBoy

Raw developer for Android, iPhone and iPad, Mac, Windows and the browser, with an **AgX** tone mapper. RawBoy also has Filmic, Sigmoid
and Film, and on the web and the desktop ACES, Neutral, GT and OpenDRT. All apps share one engine.

Downloads are on the [releases page](https://github.com/lexusag/RawBoy/releases): APKs for Android, a DMG for the Mac and installers for
Windows (not signed yet, so Windows warns: **More info**, then **Run anyway**). The iPhone apps are built from source ([how](docs/ios-install.md)), and the web apps need no installation.


- **RawBoy** (`app-pro`): every control (see [RawBoy controls](docs/rawboy.md)).
- **RawBoy Auto** (`app-auto`): develops raws automatically into a film look, one photo or a whole batch
  (see [RawBoy Auto](docs/auto.md)).
- **RawBoy Camera** (`app-camera`): a camera that previews the film look live and saves each raw shot as a
  JPEG developed by the same engine, with a Film mode (the film stocks of Auto's Film mode, the default) and a black
  and white mode (see [RawBoy Camera](docs/camera.md)).
- **RawBoy Video** (`app-video`, prototype): records 24 or 30 fps RAW video with synced audio to the phone or a USB-C
  SSD, monitored live through the film looks, with an on-phone player and graded MP4 / CinemaDNG export
  (see [RawBoy Video](docs/raw-video.md)).
- **RawBoy Web** (`web/`): RawBoy and RawBoy Auto in the browser, plus **RawBoy Browser** for culling a folder of
  raws, as three tabs (see [RawBoy Web](docs/web.md)). Try it at **[app.rawboy.link](https://app.rawboy.link)**.
- **RawBoy Desktop** for the Mac (`ios/Desktop`, Apple Silicon, macOS 15; see [RawBoy Desktop](docs/desktop.md)) and for Windows 11
  (`windows/`, x64 and ARM64; see [RawBoy Desktop for Windows](docs/windows.md)): Pro, Auto, Browse and the Packer in one window, with
  edits saved beside each photo. The Mac also has a [Video mode](docs/video-editor.md) (prototype). Browse is
  [RawBoy Viewer](https://github.com/lexusag/RawBoyImageViewer), which is also an app of its own.
- **iPhone and iPad** (`ios/`): RawBoy, RawBoy Auto and RawBoy Camera as native apps (see [Installing on your iPhone](docs/ios-install.md)).
- **RawBoy Packer** (`web/packer.html`): a web page that repackages raws and DNGs as smaller DNGs (JPEG XL or
  lossless), keeping Sony and Fujifilm lens corrections (see [RawBoy Packer](docs/packer.md)). Try it at **[packer.rawboy.link](https://packer.rawboy.link)**.

How it works:

- Decoding: **LibRaw 0.21** (CR2/CR3/NEF/ARW/RAF/RW2/ORF/DNG…), with the **Adobe DNG SDK 1.7.1** as fallback for DNGs LibRaw can't read — notably DNG 1.7 with JPEG XL compression (setup: [third_party/README.md](third_party/README.md)). This product includes DNG technology under license by Adobe.
- Develop pipeline: one fragment shader (GLES 3.0, WebGL2 or Metal), so the preview updates in real time while sliders move.
  Export runs the same shader on full-resolution tiles.
- Export: JPEG (quality 1–100) or TIFF (8/16-bit, lossless LZW compression), on Android to `Pictures/RawBoy/`.

## Documentation

- [RawBoy controls](docs/rawboy.md): sliders, LUTs, lens corrections and output naming
- [RawBoy Desktop](docs/desktop.md) (macOS); [its Video mode](docs/video-editor.md) (prototype); [signing and notarizing it](docs/macos-release.md)
- [RawBoy Desktop for Windows](docs/windows.md): installing it, keys, where files are; [releasing it](docs/windows-release.md); [the plan of the port](docs/windows-port.md)
- [Feature matrix](docs/features.md): every feature by platform and release, with the web features Desktop still lacks; [Camera's](docs/features-camera.md)
- [RawBoy Auto](docs/auto.md)
- [RawBoy Camera](docs/camera.md), including its Film mode; [phone profiles](docs/camera-platforms.md): how the camera adapts to a phone and how to add one; [phones with little memory](docs/low-ram.md); [high-ISO denoise plan](docs/high-iso-denoise.md)
- [RawBoy Video](docs/raw-video.md): RAW video on Android (prototype); [its first exploration](docs/video.md)
- [RawBoy Web](docs/web.md); [RawBoy Montage](docs/montage.md) (web prototype: photos and clips cut to music)
- [RawBoy Packer](docs/packer.md): raws and DNGs to smaller DNGs
- [Google Drive in RawBoy Web](docs/google-drive.md): setting up opening from and saving to Drive
- [Pipeline](docs/pipeline.md): how a raw is developed
- [Building](docs/building.md), including release builds
- [Publishing to Google Play](docs/google-play.md): the manual Play upload workflow and its one-time setup
- [Installing on your iPhone](docs/ios-install.md): build the iOS apps and sideload them with your Apple ID; [publishing RawBoy Camera to TestFlight](docs/ios-testflight.md)
- [Known limitations / next steps](docs/limitations.md)
- [Third-party components](docs/third-party.md)
- [Changelog](CHANGELOG.md) (newest entries in [changelog/](changelog/))

## Repository structure

| Path | What it holds |
| --- | --- |
| `engine/` | Shared Android library (`:engine`): the native C++ decoder and exporter (`src/main/cpp/`: LibRaw, DNG SDK fallback, lens opcodes, blemish healing, jpegli) and the Kotlin engine (GL preview and export, lens math, presets, sessions, Auto's analysis and looks). Anything two apps need lives here. |
| `app-pro/` | **RawBoy** for Android (`:app-pro`): the full editor UI. |
| `app-auto/` | **RawBoy Auto** for Android (`:app-auto`): batch queue, grid and detail screens. |
| `app-camera/` | **RawBoy Camera** for Android (`:app-camera`). |
| `app-video/` | **RawBoy Video** for Android (`:app-video`, prototype): RAW video recorder and player, with its own native `.rbraw` library (`librawboyvideo.so`). |
| `shaders/` | The develop GLSL (develop, denoise, lens blur, light leaks, flares, light effects, censor, film formation): the single source of truth for Android, iOS, the desktop and the web (see [shaders/README.md](shaders/README.md)). |
| `ios/` | The iOS apps and RawBoy Desktop for the Mac, generated with XcodeGen from `project.yml`: `Pro/`, `Auto/`, `Camera/` and `Desktop/` app targets, `Engine/` (the Swift/Metal port of the engine), `EngineTests/`, `native/` (the C++ engine built as frameworks), `shaders/` (generates the Metal shaders from the root `shaders/`) and `mediapipe/` (model fetch). |
| `web/` | **RawBoy Web** (Vite + React + TypeScript): `src/engine/` is the TypeScript port of the Kotlin engine, `src/ui/` the RawBoy, Auto and Browser tabs, `src/packer/` RawBoy Packer, `src/video/` and `src/montage/` the video pages, `src/desktop/` what only the Windows app has, `src/worker/` the Web Workers, `src/drive/` Google Drive, and `native/` the C++ engine compiled to WebAssembly. Also its Dockerfile and nginx config (see [web/README.md](web/README.md)). |
| `windows/` | **RawBoy Desktop for Windows**: the Tauri app around `web/`'s page (`src-tauri/`), the C++ engine as DLLs (`native/`) and its Rust crates (`crates/`) (see [windows/README.md](windows/README.md)). |
| `luts/` | Bundled `.cube` film-look LUTs, plus `spektrafilm/` (spektrafilm's film stock LUTs, CC BY-SA 4.0). |
| `changelog/` | Per-change changelog fragments (`YYYY-MM-DD-<slug>.md`) added by pull requests to avoid merge conflicts; periodically folded into [CHANGELOG.md](CHANGELOG.md) with `node tools/changelog/rollup.mjs`. |
| `design/` | Design files: RawBoy Camera for iPhone (see [design/ios-camera/README.md](design/ios-camera/README.md)). |
| `docs/` | User and developer documentation (see [Documentation](#documentation)). |
| `tools/` | Developer tools. Host tests of the C++: `burst_merge`, `clip_plateau`, `color_math`, `dng_decode_test`, `dng_jxl`, `dng_pack_test`, `heal_test`, `rbraw`, `ultrahdr`. Checks in a browser: `browser_files`, `display_roundtrip`, `scan_compare`. LUTs and models: `film_luts`, `film_flash_luts`, `affinity_luts`, `saulala_luts`, `swap_luts`, `lensfun` (lens database), `ai_denoise`, `face_parsing`. Measuring: `auto-eval` (Auto's defaults against a tagged dataset), `camera_fit` (viewfinder against photo), `dng_profile`, `long_exposure`, `motion`. The rest: `changelog` (validates and rolls up `changelog/*.md`), `ci`, `edits_fixtures`, `icons` (app icons from `branding/`), `ios_camera_strings` (translations) and `web_ui_stub` (runs the web UI without the WASM build). |
| `branding/` | App logos (SVG) for RawBoy, Auto, Camera, Film and Video. |
| `third_party/` | Where the Adobe DNG SDK goes for builds (see [third_party/README.md](third_party/README.md)). |
| `licenses/` | Third-party notices shipped with the apps. |
| `gradle/`, `*.gradle.kts`, `gradlew` | The Gradle build for the Android modules. |
| `.github/workflows/` | CI: `ci.yml` (pull request checks for the parts a change touches; the single required job is `pr-check`), `release-on-merge.yml` and `create-release.yml` (a release from a pull request labelled `release:patch`, `release:minor` or `release:major`), `release.yml` (what a release carries: the APKs of the four apps, where an app with no changes reuses its last one, the Mac DMG, the Windows installers, and the web deploy), `rerun-lost-jobs.yml` (starts jobs again that got no machine), and by hand `play.yml` (Google Play), `testflight.yml` (RawBoy Camera for iPhone) and `windows-test-installer.yml` (installers of a branch). |

Root files: [CHANGELOG.md](CHANGELOG.md) (archived entries; new entries live in [changelog/](changelog/)), [CONTRIBUTING.md](CONTRIBUTING.md), [LICENSE.md](LICENSE.md),
[PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md) (what RawBoy is for and how it looks), [UI.md](UI.md) (UI backlog) and [CLAUDE.md](CLAUDE.md) (notes on how the code fits together).

## Support

RawBoy is free. If it is useful to you, you can support its development on Ko-fi:

[![Support me on Ko-fi](https://img.shields.io/badge/Support%20me%20on-Ko--fi-f5bb73?logo=ko-fi&logoColor=white)](https://ko-fi.com/U7U011XOE)

## Licence

RawBoy's own code is licensed under the **PolyForm Shield License 1.0.0** ([LICENSE.md](LICENSE.md)): you can read,
build, change and use it, but not to make a product that competes with RawBoy. Third-party components keep their own
licences (see [Third-party components](docs/third-party.md)). Contributions come with the terms in
[CONTRIBUTING.md](CONTRIBUTING.md).

None of the apps (RawBoy, RawBoy Auto, RawBoy Camera, RawBoy Video, RawBoy Web, RawBoy Desktop, iOS)
contain spektrafilm code: they bundle spektrafilm's film and print LUTs (CC BY-SA 4.0, see
[Third-party components](docs/third-party.md)), which Camera's and Auto's Film modes render with RawBoy's
own `shaders/film_form.glsl`.

RawBoy Film, now RawBoy Camera's Film mode, was a separate app. Its earlier releases, built from `lexusag/RawBoyFilm`, included
code ported from spektrafilm and were licensed GPLv3; their complete source stays in that repository, which is no
longer developed.
