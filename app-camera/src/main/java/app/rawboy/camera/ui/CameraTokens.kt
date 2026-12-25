package app.rawboy.camera.ui

import androidx.compose.ui.graphics.Color

/*
 * The camera screen's colours, the same values as on the iPhone (ios/Camera: `cameraAccent`, `cameraSurface`,
 * `NoticeColors` and the panels). What each one says:
 *  - white fill, black text: the chosen one of several, or a switch that is on;
 *  - grey capsule, white text: the mode the camera is in (PHOTO, LONG, STREET);
 *  - amber: frames being merged, progress, a double exposure, and the accents of Settings;
 *  - yellow: a value held by hand or locked, and the manual controls' button while they are open.
 */

/** Amber: merging, progress, Settings' accents (iOS `cameraAccent`). Also the theme's primary colour. */
internal val CameraAccent = Color(0xFFFFB74D)

/** Behind text and buttons that lie on the picture (iOS `cameraSurface`). */
internal val CameraSurface = Color(0x99000000)

/** Behind coloured text on the picture (the status, the QR code): darker, so amber stays readable on a white sky. */
internal val NoticeSurface = Color(0xCC000000)

/** The chosen or switched-on chip and button, and what is written on it. */
internal val SelectedFill = Color.White
internal val OnSelected = Color.Black

/** A button's plate off the picture (white 16%), and the capsule of the active mode (white 20%). */
internal val PlateFill = Color(0xFF292929)
internal val ActiveCapsule = Color(0xFF333333)

/** The chosen lens or zoom step. */
internal val LensSelected = Color(0xFFD1D1D1)

/** The panels over the bottom of the picture: their surface, the line on top, and an unchosen chip. */
internal val PanelSurface = Color(0xEB121214)
internal val PanelLine = Color(0xFF333333)
internal val PanelChipFill = Color(0xFF1C1C1C)
internal val PanelText = Color(0xFFEDEDED)
internal val PanelNote = Color(0xFF9E9E9E)

/** Held or locked values, and the open manual controls (iOS `NoticeColors.lock`). */
internal val HeldYellow = Color(0xFFFFD64F)

/** Warnings and experimental settings (iOS `NoticeColors.warning`), and the recording's red (`critical`). */
internal val NoticeWarning = Color(0xFFFF9500)
internal val NoticeCritical = Color(0xFFE53935)
