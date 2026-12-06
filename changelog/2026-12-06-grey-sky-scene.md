**Grey sky scene lift (Android, iOS; RawBoy Camera, 2026-12-06)**

- Scene recognition now knows a grey overcast sky: when unsaturated, mid-bright pixels cover most of the upper half of the frame and the light is overcast-level (not bright indoors), exposure goes up about +1 EV. The lift fades in with the sky's share, and is eased back when highlights are already near clip, as for the sunny blue sky. Live viewfinder and saved shots alike.
- Code: `CameraScene.GREY_SKY` / `.greySky`, `SceneStats.greySky` (`SceneAnalyzer`), `SceneRecognition`. Tests: `SceneRecognitionTest`, `SceneRecognitionTests`.
