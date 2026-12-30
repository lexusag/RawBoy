**Color Editor in the photo editor (iOS Camera, 2026-12-30)**

- **Adjust › More › Colors**, and the last cell of a local edit: pick a colour in the photo and change its Hue, Saturation and Lightness; Range and Feather say how far it reaches, and all else turns grey to show it. Up to 8 colours for the photo and for each local edit.
- **Copy edits** and presets take the colours with Color, without the places they were picked at.
- Code: `ios/Camera/edit/ColorDial.swift`, `ColorEditor.swift`, `ColorViews.swift`, engine `develop/ColorEdit.swift`, `shaders/color_edit.glsl`; Tests: `ColorDialTests`, `ColorEditTests`.
