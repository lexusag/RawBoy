# Shaders

The develop pipeline's GLSL (ES 3.00), the single source of truth for every platform.

- `develop.vert`: vertex shader (fullscreen quad).
- `develop.glsl`: uniforms and every stage as functions (lens, denoise, retouch, sharpening, bloom, tone mappers AgX / filmic / sigmoid / ACES / Neutral / GT / OpenDRT, LUT, point curves).
- `film_form.glsl`: the film formation of the Film tone mapper and the Film modes (grain, halation, print), after `develop.glsl`.
- `film_halo.glsl`: halation as an effect of its own (RawBoy Camera's photo editor), after `film_form.glsl`; Metal builds only, with its light spread ahead by `metal/FilmHalo.swift`.
- `lens_blur.glsl`: lens blur radii (the masks' blur and the portrait depth map), after `film_form.glsl`; used by `main_body.glsl` and `bokeh_prep.glsl`.
- `light_leak.glsl`: Pro's hand-made light leaks, laid over the finished picture after the LUT and curves.
- `scan.frag`: the Film scan 1.5× export upscale pre-pass (complete shader, `uPass` steps; see `engine/.../gl/ScanUpscaler.kt`).
- `denoise.vert`, `denoise_split.frag`, `denoise_level.frag`, `denoise_shrink.frag`, `denoise_merge.frag`: the wavelet
  denoise pre-pass (complete shaders, run before the develop shader; see `engine/.../gl/WaveletDenoise.kt`). iOS uses
  hand ports in `ios/Engine/app/rawboy/metal/Helpers.metal`: keep them in step.
- `video_denoise.frag`: RAW video exports' temporal + spatial denoise (complete shader; RawBoy Video's
  `RawVideoFrameRenderer` and the web video page's `render.ts`; the noise model is `rawvideo/VideoDenoise.kt` / `web/src/video/denoise.ts`).
- `bokeh_prep.glsl` (appended after `develop.glsl` and the film formation in place of `main_body.glsl`) and
  `bokeh_gather.frag` (complete shader): the masks' lens blur passes (see `engine/.../gl/BokehTexture.kt`).
- `film_leak.glsl`: Pro's procedural film leak and film damage generator (edge burns, blobs, streaks, sprocket holes, fog, rebate glow, flare, start/end of roll, film tear, dust & scratches, chemical stains, horizontal/vertical scratches) after the hand-made light leaks, on every platform (see `web/src/engine/develop/FilmLeaks.ts`).
- `lens_flare.glsl`: Pro's lens flares, between the film leaks and the light effects; not on Android yet (see `web/src/engine/develop/LensFlares.ts`).
- `censor.frag`: the censor layers' pre-pass (complete shader, run before the develop shader; see `web/src/engine/gl/CensorPass.ts`); not on Android yet.
- `light_fx.glsl`: Pro's light effects (lightning, sparks, trails, swirls) after the light leaks and flares, on every platform
  (see `web/src/engine/develop/LightEffects.ts`).
- `tone.glsl`: levels and curves of RawBoy Camera's photo editor on iOS (Metal only, assembled by `ios/shaders/gen.sh`; see
  `ios/Engine/app/rawboy/develop/Tone.swift`).
- `color_edit.glsl`: RawBoy Camera's Color Editor on iOS, after the film or LUT and before curves and levels (Metal only, after
  `tone.glsl`; `ios/Engine/app/rawboy/develop/ColorEdit.swift`).
- `finish.glsl`: the editor's last step, over film and effects (Metal only, after `tone.glsl`; `ios/Engine/app/rawboy/develop/Finish.swift`).
- `clip_look.glsl`: the clipping warning against the look's own white and black (Metal only; `ios/Engine/app/rawboy/develop/ClipLevels.swift`).
- `main_body.glsl`: the start of `main()`, in stage order. The platform code appends the output lines
  (LUT, curves, then a float or 16-bit integer target) and the closing brace; see `engine/.../gl/Shaders.kt`.

Web: `web/src/engine/gl/Shaders.ts` assembles the same files. iOS and the Mac: `ios/shaders/gen.sh` turns them into Metal at build time.
RawBoy Desktop for Windows runs the web's.

Android: the engine's `generateShaderSources` Gradle task turns each file into a Kotlin `const val`
at build time (`develop.glsl` → `DEVELOP`, `develop.vert` → `DEVELOP_VERT`, `denoise_split.frag` → `DENOISE_SPLIT_FRAG`). Keep `"""` out of the files,
and keep each one under 65 000 bytes (a JVM string-constant limit; split the file if needed).
