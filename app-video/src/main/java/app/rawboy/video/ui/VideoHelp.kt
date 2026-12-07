package app.rawboy.video.ui

import app.rawboy.view.HelpItem
import app.rawboy.view.HelpSection

/** Content for RawBoy Video's "?" help sheet (uses `:engine`'s [app.rawboy.view.HelpButton]). */
val VIDEO_HELP_SECTIONS: List<HelpSection> = listOf(
    HelpSection(
        title = "Capture & gestures",
        items = listOf(
            HelpItem("Tap viewfinder", "Focuses and meters exposure on that spot."),
            HelpItem("Long-press viewfinder", "Focuses, meters, and locks AE, AF, and white balance on that spot until unlocked."),
            HelpItem("Volume buttons", "Starts and stops recording while on the Capture screen."),
            HelpItem("AE / WB Lock", "Locks auto exposure and white balance (or white balance only when shutter/ISO are manual)."),
            HelpItem("Format pill", "Opens resolution/crop, 24p/30p frame rate, L10 lossless vs P10 packed, SSD target, OIS, and Gyro recording."),
        ),
    ),
    HelpSection(
        title = "Monitoring & exposure",
        items = listOf(
            HelpItem("MON pill / Look", "Switches between Film Look, Fast on REC (12 fps ungraded while rolling to cut heat), and Fast Raw, plus film stock and monitor exposure."),
            HelpItem("Sliders (EV, Mon EV, WB)", "Double-tap a slider or tap its value readout to reset to 0."),
            HelpItem("Guides button", "Cycles viewfinder overlays: Off, Rule of Thirds (3×3), and 2.39:1 cinema scope."),
        ),
    ),
    HelpSection(
        title = "External SSD & Probe",
        items = listOf(
            HelpItem("USB-C SSD", "Choose a folder on an exFAT drive in Clips or Probe to stream `.rbraw` directly to the SSD."),
            HelpItem("Probe", "Inspects camera RAW capabilities and benchmarks internal `/data` vs FUSE and external SSD sustained write speed."),
        ),
    ),
    HelpSection(
        title = "Playback & export",
        items = listOf(
            HelpItem("Clips", "Lists takes on the connected SSD and phone. Tap any take to inspect, re-grade live, or export."),
            HelpItem("Export MP4 / Raw", "Export graded 1080p/4K MP4 (with optional gyro stabilization), single-frame DNG, raw `.rbraw` + `.wav` to Downloads, or a CinemaDNG sequence."),
        ),
    ),
)
