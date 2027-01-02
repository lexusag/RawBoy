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
            HelpItem("Osmo Mobile gimbal", "Format tray › Gimbal connects a DJI Osmo Mobile 7 over Bluetooth (close DJI Mimo first). Red button: start and stop recording. Trigger once: track the main person (by the face, or the head from behind) or animal, else what is in the middle, and the gimbal turns to keep it where it was in the picture; once more stops. Its stick moves the subject in the picture meanwhile. Zoom slider: exposure, a push for a third of a stop, held for a gradual change; with the shutter set by hand it moves the ISO. Switch button: the next lens, between takes. While it is connected, a double-tap on the picture tracks what is there, on a person the face; double-tap somebody else and the gimbal glides over to them; tap TRACKING ✕ or the picture to stop."),
            HelpItem("Torch button", "At the top, on lenses with a flash: keeps the flash light on while filming, also mid-take (auto exposure follows it; a lock or manual ISO/shutter keeps its values). Goes out by itself when the phone gets hot or the battery is under 10% unplugged, and whenever the camera closes."),
            HelpItem("AE / WB Lock", "Locks auto exposure and white balance (or white balance only when shutter/ISO are manual)."),
            HelpItem("Format pill", "Opens frame crop, recording codec, 24p/30p rate, RAW16/RAW10 sensor bus, SSD target, OIS, Gyro data, and Restore defaults."),
        ),
    ),
    HelpSection(
        title = "Bandwidth & codecs (4K 24p)",
        items = listOf(
            HelpItem("L10 Lossless (default)", "Bit-exact 10-bit RAW (~125 MB/s). Same quality as uncompressed RAW in half the space. Works great on internal storage and USB-3 SSDs."),
            HelpItem("L10+ 2D", "Bit-exact 10-bit RAW using 2D prediction + Golomb-Rice (~105 MB/s). Saves another 10–20% with zero quality loss, uses a bit more CPU. A hot phone records part of each frame like L10, still bit-exact, so no frame is lost; the file is then larger (C8 and W10 do the same)."),
            HelpItem("C8 Compand", "Visually lossless RAW (~65–75 MB/s). Keeps shadows 1:1 exact and gently rounds bright highlights below sensor shot noise. Cuts file size nearly in half while staying full Bayer RAW."),
            HelpItem("W10 Wavelet", "Cinema-style lossy wavelet RAW (~45–60 MB/s). Compresses high-frequency sensor noise (more at high ISO) so you keep true RAW white balance and grading at ~4–5× smaller sizes."),
            HelpItem("P10 Packed", "Uncompressed 10-bit RAW (~249 MB/s). Fastest CPU path, biggest files."),
            HelpItem("Log HEVC (HW)", "Live hardware 10-bit Apple Log MP4 (~12–25 MB/s). Demosaics raw on the GPU (no ISP sharpening) and encodes with the phone's hardware HEVC chip. Saves 10–20× space into Movies/RawBoy Video."),
            HelpItem("Log AV1 (HW)", "Same live Apple Log pipeline using the phone's hardware AV1 encoder (e.g. Pixel 8/9/10). Tiny files, though editing in NLEs is heavier than HEVC."),
            HelpItem("HW Bitrate (Std / High / Intra)", "Shown for Log HEVC/AV1: Std (~100 Mbps) for longest recording, High (~180 Mbps) for extra detail, Intra (~200 Mbps, every frame a keyframe) for smooth timeline scrubbing."),
            HelpItem("3K / 2K / Scope crops", "Recording a smaller sensor crop (e.g. 3K 16:9 or 2K 2×) cuts data rate proportionally while keeping crisp native pixels."),
            HelpItem("RAW10 Bus", "Optional sensor bus format (when supported by the lens). Cuts camera-to-CPU memory traffic by 37.5% to reduce heat; default is RAW16."),
            HelpItem("Restore defaults…", "At the bottom of the Format tray; asks first, then resets crop (4K), rate (24p), codec (L10), RAW16 bus, phone target, Gyro data, monitor (Fast on REC), film stock, export options and exposure. Your format, lens, monitor, film stock and export options are otherwise kept between launches; exposure and the lock are not."),
        ),
    ),
    HelpSection(
        title = "Monitoring & exposure",
        items = listOf(
            HelpItem("MON pill / Look", "Switches between Film Look, Fast on REC (the default: 12 fps ungraded while rolling to cut heat), and Fast Raw, plus film stock and monitor exposure. Picking a stock while on Fast Raw switches the monitor back to Film Look."),
            HelpItem("Tray", "Format, EXP and Look open a tray over the bottom of the picture, so the framing never moves. Close it with ✕ or Back."),
            HelpItem("Mon EV", "Brightens or darkens the viewfinder only (to judge shadows or highlights): never the recording and never an export."),
            HelpItem("Sliders", "Exposure (EV) and Mon EV on Capture, Exposure and Warmth in the player. Double-tap a slider or tap its value readout to reset it to 0."),
            HelpItem("Guides button", "Cycles viewfinder overlays drawn on the recorded frame: Off, Rule of Thirds (3×3), and 2.39:1 cinema scope (not shown when the crop is already Scope)."),
        ),
    ),
    HelpSection(
        title = "External SSD & Probe",
        items = listOf(
            HelpItem("USB-C SSD", "Choose a folder on an exFAT drive in Clips or Probe to stream `.rbraw` directly to the SSD."),
            HelpItem("Probe", "Inspects camera RAW capabilities, hardware HEVC/AV1 encoders, and benchmarks internal `/data` vs FUSE and external SSD sustained write speed."),
            HelpItem("Onboarding Probe", "Runs a ~30-40 s active check of RAW-only vs preview 3A, 24p/30p cadence, EGL/HEVC/AV1 surface encoding, audio/gyro clocks, and storage speed (plus an optional covered-lens dark frame) and bundles a shareable `.zip` for onboarding a new phone or chipset."),
        ),
    ),
    HelpSection(
        title = "Playback & export",
        items = listOf(
            HelpItem("Clips", "Lists RAW takes on the connected SSD and phone, and the MP4s in Movies/RawBoy Video (Log HEVC/AV1 recordings and graded exports). Tap any take or video to inspect, re-grade live, or export."),
            HelpItem("Grade an MP4", "Tap a video under Videos, or Open video… for any clip on the phone. It plays with sound through the same looks, Exposure and Warmth as a RAW take; Input says how it is encoded (Apple Log for RawBoy's Log clips, Rec.709 for ordinary video, HLG for HDR). Export MP4 saves a graded H.264 copy with the original sound."),
            HelpItem("Export MP4 / Raw", "Export graded 1080p/4K MP4 (RAW takes: Denoise is Off until you choose Auto, from each frame's measured noise, or Strong for night takes; the choice is remembered; with optional stabilization: from the gyro when Gyro data was on, else from the picture) with the player's look, Exposure and Warmth, single-frame DNG, raw `.rbraw` + `.wav` to Downloads, or a CinemaDNG sequence."),
            HelpItem("Send to PC", "In Clips, Send to PC shows a short address (with a Copy button) and a QR code. Open it in a browser on a PC on the same Wi-Fi (or on the phone's hotspot) to download one take or all takes as a `.zip`, or individual `.rbraw` and `.wav` files. Takes are sent from where they are, with nothing copied, moved or deleted; the app stays awake while the screen is open and stops sharing when you leave it. SSD takes are sent too, at the drive's speed."),
            HelpItem("Takes on the SSD", "Play and Save Frame as DNG work straight from the drive; Copy to phone first for MP4, RAW and CinemaDNG exports."),
        ),
    ),
)
