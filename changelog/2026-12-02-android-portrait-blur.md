**RawBoy Android: Portrait blur from a depth map in Pro (2026-12-02)**

- **Portrait blur** in Pro's Detail tab, as on iOS, Desktop and the web, for RawBoy Camera DNGs that carry a depth map (Save depth map): the slider opens Focus depth (starting at what the camera focused on), Depth falloff and Edge softness. Photos without a map show a note; Android does not estimate one yet and has no pick-focus-depth tool.
- Portrait blur, Depth falloff and Edge softness are in the Detail preset group and in edits JSON (`depthBlur`, `depthFalloff`, `depthEdge`), so presets and "Send to Auto" edits carry them between apps; Focus depth stays per photo, as elsewhere. Export develops it too.
- Code: `DevelopParams.kt`, `Presets.kt`, `PhotoSession.kt`, `Controls.kt`, `EditorScreen.kt`; Tests: `PresetsTest`, `EditsTest`. Not built or run here (Android builds only in CI); needs a look on the phone with a Camera DNG saved with a depth map.
