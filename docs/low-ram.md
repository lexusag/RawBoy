# Phones under 6 GB of RAM (Android)

`app.rawboy.device.DeviceMemory` (engine) decides once per start whether the phone is "low RAM": Android's reported
total RAM under 5 GiB (a 4 GB phone reports ~3.3-3.8 GiB, a 6 GB one ~5.3-5.7 GiB) or `isLowRamDevice`. All three apps
call `DeviceMemory.init` at start (Camera in `CameraViewModel`, Pro and Auto in their activities). Where the features
are offered is `DeviceMemory.heavyFeatures`; a user can bring them back (Camera: Settings › Experimental › *Show memory-hungry
features*, from the next start; `DeviceMemory.setShowAll`).

| Feature | App | Memory it needs | Under 6 GB |
|---|---|---|---|
| Portrait button, **Save depth map**, Generate portrait (AI depth: ONNX Depth Anything V2 Small; dual pixel) | Camera | model + runtime, ~300-500 MB (estimate) | hidden, forced off |
| **Merge 8 frames** (Burst button, Settings, Easy's Auto) | Camera | 210-510 MB native (measured, CLAUDE.md) | hidden, forced off |
| **Continuous RAW ring buffer** | Camera | ~200 MB (its own setting text) | hidden, forced off |
| **4K video** | Camera | 4K viewfinder, encoder and mipmapped downscale (estimate) | hidden, forced off |
| **Motion data**, Stabilize after recording, Horizon lock | Camera | 1920x1440 recording + bicubic render (estimate) | hidden, forced off |
| **Portrait retouch** sliders, Skin mask / Tone / Colour views, **Portrait blur** | Pro | MediaPipe models + up to 128 MB heap (measured, PR 576) | hidden; edits and presets that carry retouch stay unapplied (`PhotoSession.effectiveRetouchWeights`) in Pro, Auto and exports |

`CameraSettings.effectiveFor` applies the Camera part, so the stored values survive and come back if the phone is later
shown everything. Not hidden, because they work on small whole-image textures (512-1536 px) or small patches: bloom,
bokeh / lens blur, light leaks and effects, heal and clone, wavelet denoise.

Not done: very large photos (45-60 MP decode to 270-360 MB native) still open; web (`navigator.deviceMemory`) and iOS
have no gate yet.
