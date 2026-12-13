**Android Camera: fixed viewfinder zone and a clean screen (Android, 2026-12-13)**

- Held upright, the viewfinder is a fixed 3:4 zone under the top bar: the lock chip, histogram, lenses, messages and the stock tray stay where they are when the picture's shape changes. Switching to 16:9 video used to throw the screen into its short-screen layout and move them; the 9:16 video picture now runs on under the buttons, which stay put (as on the iPhone).
- Clean screen: only the stock's name under the picture (tap it for the stock tray), with the manual controls' button at its right. The Film and B&W buttons and Warmth (Filter in B&W) moved into the stock tray; the Exposure slider went (Exposure is the swipe up or down and EV in the manual controls).
- Code: `app-camera/.../ui/CameraGeometry.kt` (`PortraitGeometry`), `CameraLayout` (`ui/CameraLandscape.kt`), `ui/CameraScreen.kt`; Tests: `PortraitGeometryTest`.
