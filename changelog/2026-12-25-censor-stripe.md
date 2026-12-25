**Censor: stripes that bend (Web, Desktop, 2026-12-25)**

- **Stripe**, a new shape next to Ellipse and Rectangle (`S`): drag it out from end to end, pull its dots to make it longer or wider, its
  square (or the **Bend** slider) to bend it, up to a half circle. It works with every look.
- A stripe starts with a wide soft edge, and a thin line shows how far that reaches. Moved over the photo's side and widened, it fades into
  the photo like a gradient.
- With **Light leak** a Streak runs along the stripe: white in its middle, then yellow, orange and red towards its edges.
- Older versions of RawBoy open a stripe as an ellipse of the same length and width.
- Code: `shaders/censor.frag`, `shaders/film_leak.glsl`, `Censor.ts/.swift`, `CensorDrawing.swift`, `CensorPass`, `CensorUniforms.swift`,
  `CensorScatter`, `CensorOverlay`, `CensorPanel`; Tests: `censor.test.ts`, `CensorTests`, `CensorDrawingTests`.
