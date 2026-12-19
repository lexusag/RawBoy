**Long exposure: Remove people, Night and hand-shake alignment (Android Camera, 2026-12-19)**

- Settings › Long exposure stacks as now offers four choices, ported from the iPhone's presets: **Water** (the mean, as Average was), **Trails** (the brightest, as Lighten was), **Remove people** (what most frames agree on, so people and cars passing through drop out; frames of at most 1/4 s) and **Night** (the same with frames up to 0.5 s, for night scenes without plane or headlight streaks). The button shows L, P or N after the seconds.
- Except for Trails, frames are lined up on the first for small hand shake unless the Tripod switch is on.
- Remove people and Night need about 170 MB more and are not offered on phones under 6 GB. A stored Average or Lighten choice carries over as Water or Trails.
- Code: `engine/src/main/cpp/jni_bridge.cpp` (`LongExposureNative.createStack` over the existing `long_exposure.h` modes), `app-camera/.../capture/LongExposureStack.kt`, `CameraController.longExposureDng`, `CameraSettings`, `ui/CameraScreen.kt`, `ui/Help.kt`, `i18n/StringsUk.kt`; tests `LongExposureStackTest`, host test `tools/burst_merge/long_exposure_test.cpp`. Not yet tried on a phone.
