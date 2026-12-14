**Graded RAW video keeps every frame (Android Camera, 2026-12-14)**

- Graded video from RAW no longer drops frames on the Pixel 9 Pro: the film look's develop took about 24 ms of GPU a frame (1440 x 1920), which with the 8-11 ms raw upload ran past the 41.7 ms a 24 fps frame allows, and 3-6% of frames were lost. It now takes about 12 ms; two 40 s takes at thermal MODERATE kept all 1000 and 993 frames.
- Film halation is worked out once a frame on a grid twice the size of the 512 px copy, and the develop reads it with one tap, instead of a 9 x 9 read for every output pixel (the viewfinder too). The glow is the same sum, interpolated: it differs from the per-pixel one by 0.3% of its peak on average.
- Film grain draws one sample per output pixel where an output pixel covers 2 or more film pixels (video, fit view) instead of summing 5 for the dye cloud: at that scale the sum is itself one unit Gaussian per pixel, so the grain is unchanged.
- Code: `engine/.../gl/HalationPrepass.kt`, `RawVideoFrameRenderer.kt`, `ViewfinderRenderer.kt`, `GlCommon.kt` (`setHaloPre`), `shaders/film_form.glsl` (`uHaloPre`, `formGrain`).
