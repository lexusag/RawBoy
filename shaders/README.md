# Shaders

The develop pipeline's GLSL (ES 3.00), the single source of truth for every platform.

- `develop.vert`: vertex shader (fullscreen quad).
- `develop.glsl`: uniforms and every stage as functions (lens, denoise, retouch, sharpening, bloom, tone mappers AgX / filmic / sigmoid, LUT, point curves).
- `scan.frag`: the Film scan 1.5× export upscale pre-pass (complete shader, `uPass` steps; see `engine/.../gl/ScanUpscaler.kt`).
- `denoise.vert`, `denoise_split.frag`, `denoise_level.frag`, `denoise_shrink.frag`, `denoise_merge.frag`: the wavelet
  denoise pre-pass (complete shaders, run before the develop shader; see `engine/.../gl/WaveletDenoise.kt`). iOS uses
  hand ports in `ios/Engine/app/rawboy/metal/Helpers.metal`: keep them in step.
- `video_denoise.frag`: RAW video exports' temporal + spatial denoise (complete shader; RawBoy Video's
  `RawVideoFrameRenderer` and the web video page's `render.ts`; the noise model is `rawvideo/VideoDenoise.kt` / `web/src/video/denoise.ts`).
- `bokeh_prep.glsl` (appended after `develop.glsl` and the film formation in place of `main_body.glsl`) and
  `bokeh_gather.frag` (complete shader): the masks' lens blur passes (see `engine/.../gl/BokehTexture.kt`).
- `film_leak.glsl`: Pro's procedural film leak and film damage generator (edge burns, blobs, streaks, sprocket holes, fog, rebate glow, flare, start/end of roll, film tear, dust & scratches, chemical stains, horizontal/vertical scratches) after the hand-made light leaks; web only so far (included by `web/src/engine/gl/Shaders.ts`; see `web/src/engine/develop/FilmLeaks.ts`).
- `light_fx.glsl`: Pro's light effects (lightning, sparks, trails, swirls) after the light leaks; web only so far
  (included by `web/src/engine/gl/Shaders.ts`; see `web/src/engine/develop/LightEffects.ts`).
- `main_body.glsl`: the start of `main()`, in stage order. The platform code appends the output lines
  (LUT, curves, then a float or 16-bit integer target) and the closing brace; see `engine/.../gl/Shaders.kt`.

Android: the engine's `generateShaderSources` Gradle task turns each file into a Kotlin `const val`
at build time (`develop.glsl` → `DEVELOP`, `develop.vert` → `DEVELOP_VERT`, `denoise_split.frag` → `DENOISE_SPLIT_FRAG`). Keep `"""` out of the files,
and keep each one under 65 000 bytes (a JVM string-constant limit; split the file if needed).
