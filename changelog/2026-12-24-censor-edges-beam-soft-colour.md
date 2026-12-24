**Censor: softer edges, a beam of light and Soft colour (Web, Desktop, 2026-12-24)**

- **Lens blur** grows from the edge of a cover inwards, as focus falls off in a real photo. It used to mix the sharp and the blurred photo at
  the edge. Over a large cover its size is now 2.8% to 8% of the photo's long side; it used to follow the cover and could be far larger.
- **Edge softness**, a new slider for layers with shapes: how far a shape fades out past its outline. What is inside stays covered. Censor
  layers you have already saved open with 0, their old edge.
- A new **Light leak** starts as a **Streak**: a pointed beam from the photo's nearer side, burnt white in the middle with an orange to red rim. Streaks
  in Censor layers you have already saved are drawn this way too. The Light tool's own streaks are unchanged.
- **Soft colour**, a new look: one smooth patch of the area's own colour, or the brush colour, with a wide soft edge.
- Code: `shaders/censor.frag`, `shaders/film_leak.glsl`, `Censor.ts/.swift`, `CensorPass`, `CensorUniforms.swift`, `CensorScatter`, `CensorPanel`;
  Tests: `censor.test.ts`, `CensorTests`.
