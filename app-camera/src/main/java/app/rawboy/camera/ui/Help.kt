package app.rawboy.camera.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.rawboy.camera.i18n.tr
import app.rawboy.view.HelpIcon
import app.rawboy.view.HelpItem
import app.rawboy.view.HelpSection

/** Every control in detail ("All controls" at the end of Help). Keep it in step with the Readme's RawBoy Camera section. */
internal val CAMERA_HELP: List<HelpSection>
    get() = ENGLISH_HELP.map { section ->
        HelpSection(tr(section.title), section.items.map { HelpItem(tr(it.how), tr(it.text)) })
    }

private val ENGLISH_HELP = listOf(
    HelpSection(
        "Shooting",
        listOf(
            HelpItem("Shutter or volume buttons", "Take a photo. It is saved as a JPEG developed with the look (and the DNG, if RAW is on)."),
            HelpItem("Tap the viewfinder", "Lock focus and exposure at that point. AF LOCK ✕ or a tap elsewhere releases it."),
            HelpItem("Shutter · ISO · kelvin (top of the picture)", "What the next photo gets: the shutter speed, ISO and white balance (and Exposure when it isn't 0). Values held by hand or locked are yellow, with ✕ to put them all back to auto; a tap on the values opens the manual controls."),
            HelpItem("Manual controls (beside the look)", "ISO, shutter speed, white balance in kelvin and Exposure, over the bottom of the picture. Tap a name to pick it and drag its dial (the pointer stays put, the ticks move), or tap a usual value under it; tap the picked name again or AUTO to go back to auto. Setting ISO or the shutter holds both, and the viewfinder shows the photo's brightness. The lock beside WB holds the white balance as it is; the lock beside EV is AE LOCK. Set values stay when you change lens, switch to the selfie camera or to video (RAW video takes ISO and the shutter too, never longer than a frame, with the usual values as shutter angles: 180° is 1/48 s at 24 fps; video from the ISP takes only WB and EV); a lens that can't take them uses the nearest it can. With the flash on, ISO and the shutter go back to the camera's own. A tap on the picture closes them and focuses there; so does a second tap on the info readout (without focusing)."),
            HelpItem("Drag the focus ring", "Moves the focus point, with a magnified loupe; it focuses there when you let go."),
            HelpItem("Double-tap the viewfinder", "Tracks what is there: the focus ring follows it (TRACKING ✕). Out of sight, it is looked for over the whole picture for about ten seconds (the ring dims and turns dashed), then autofocus comes back. Settings › Track subject after tap makes every tap track."),
            HelpItem("Osmo Mobile gimbal", "Settings › Viewfinder › Osmo Mobile gimbal connects a DJI Osmo Mobile 7 over Bluetooth (close DJI Mimo first). Red button: photo or recording. Trigger once: track the largest face, or what is in the middle, and the gimbal turns to keep it where it was in the picture; once more stops. Its stick moves the subject in the picture meanwhile. Zoom slider: push for the next zoom button, hold to change the exposure gradually (or only zoom, or only exposure: choose under the switch). Switch button once: selfie camera, three times: photo or video. A subject you double-tap is followed too."),
            HelpItem("Press and hold", "See the photo without the look."),
            HelpItem("Pinch zoom & lenses", "Pinch the viewfinder or tap the zoom pills (0.5, 1, 2, 5…) to zoom across lenses. Uses the larger main sensor up to telephoto (with automatic 50 MP sensor crop in good light, falling back to 12 MP burst merge in low light) and sticks to the wider-aperture lens in low light; saved DNGs stay full-sensor while the developed JPEG/preview is cropped. Switch on Settings › Zoom buttons for + and − in the bottom right corner. Settings › Zoom mode switches between Zoom (default) and classic discrete Lens switch (UW · W · T). The button next to the shutter switches to the selfie camera."),
            HelpItem("Thumbnail", "Opens your recent photos and videos inside the camera, with pinch-to-zoom, EXIF info, sharing, deletion, a grid view and a button to open in Photos (over the lock screen, only shots from this session)."),
            HelpItem("QR codes", "Point the camera at one: a bar above the lenses shows what it holds. Tap it to open the link, join the Wi-Fi network or copy the text; ✕ hides it. Settings › QR codes turns it off."),
            HelpItem("Power saving", "Left alone, the camera dims, then sleeps to save power (sooner when the phone is warm or in Battery Saver). Touch to go on, or turn on Tripod in Settings. On the charger it stays awake unless you turn off Stay awake on the charger."),
        ),
    ),
    HelpSection(
        "Look",
        listOf(
            HelpItem(
                "Film button",
                "The film strip in the stock tray (held sideways: left of the stock picker). On (the default), the picker lists film stocks grouped by family (Colour negative, Cinema print, Slide), developed as the negative, its print and scan, with film grain and the red halation around bright lights; off, the looks on RawBoy's film LUTs. Each keeps its own pick. B&W uses only the black and white looks (with more contrast and grain while Film is on), and switching it off comes back to Film.",
            ),
            HelpItem("Stock picker", "Tap the stock name under the picture to open a live stock tray along the bottom of the viewfinder: the Film and B&W buttons, family filters, a short note per stock and, under them, Warmth (Filter in B&W). The frame stays visible while you preview."),
            HelpItem("Swipe the viewfinder", "Swipe left or right across the viewfinder to step through the active mode's stocks or looks without opening the tray; the loaded stock name and note appear briefly over the frame."),
            HelpItem("Swipe up or down", "Drag up or down on the picture to change Exposure (in thirds of a stop for photos, smoothly in video, including while recording; up is brighter), as you see the screen however the phone is held. A ruler at the right edge shows the value while your finger is down and a second longer, with a light tap at each step and a stronger one at 0. With ISO and shutter set by hand it changes the shutter instead (up is longer). Off while the stock tray is open and in Easy and Street modes."),
            HelpItem("Exposure, Warmth", "Exposure compensation, as on a camera in P mode: −3 to +3 EV in thirds of a stop. The camera still meters the scene, and the viewfinder shows the change at once; the photo is then shot brighter or darker (a longer exposure or a higher ISO for +, a lower ISO or a faster shutter for −), so a brighter photo has cleaner shadows and a darker one keeps more of the highlights. Set it with a swipe up or down on the picture or EV in the manual controls. Warmth, in the stock tray: warmer or cooler; double-tap its slider to reset it. How much of the look the photo gets (Strength) is in Settings."),
            HelpItem("Phone held sideways", "The controls move to the right, under your thumb: the shutter in the middle of the edge, a tall slider beside it, and E and W (F, the filter, in B&W) to pick what the slider changes, with the lenses in a column beside them. Double-tap a letter or the slider to reset it. RAW, Frames, Portrait, Burst, Flash, ? and Settings are at the left."),
            HelpItem("B&W", "The B&W button beside the shutter (also in the stock tray; held sideways: under the stock picker) switches to black and white: the picker lists the black and white films, and Filter (None, Yellow, Orange, Red, Green) takes Warmth's place. With None (the default), each film's own colour response sets how colours turn grey; a coloured filter lightens its own colour and darkens the others: Red gives dark skies and smooth skin, Green darker skin and lighter leaves. The DNG stays in colour."),
        ),
    ),
    HelpSection(
        "Top bar",
        listOf(
            HelpItem("Photo / Video (under the picture)", "The PHOTO and VIDEO pill above the shutter, or swipe sideways on the shutter area (left for video). Switches to video: the shutter becomes a red record button and the picture is recorded with the look on it, 1080p or 4K (Settings › Resolution) at 24 or 30 fps with stereo sound, into Movies/RawBoy Camera. On lenses that stream RAW, the video is developed from the sensor's raw frames like the photos; others record the camera's own picture. Where supported, 10-bit HLG10 capture and 10-bit HEVC preserve wider dynamic range and cleaner gradients, and Exposure drives the camera's hardware AE smoothly without auto-exposure pumping or digital jumps. Upright, tap EV beside the record button (double-tap to reset) for a smooth Exposure slider, or use the inline slider right above the record button while filming; swiping up or down on the picture also adjusts exposure smoothly while recording. Lens and camera can't change while recording; leaving the app stops it. The manual controls set the white balance and Exposure, and lock the exposure (AE LOCK); a tap on the picture locks focus. Settings › Video quality picks Low, Optimal or High. Settings › Flat video for grading records Apple Log without the look, to grade later. Settings › Video stabilization chooses Optical (lens only, no crop), Standard (optical + electronic, on lenses recording the camera's own picture), Enhanced (records the whole 4:3 frame with the gyroscope and steadies a 16:9 video afterwards; a thin frame shows what it keeps; Saved files picks the steadied video alone or both, and Horizon lock levels sideways tilt) or Off; the round button at the top right of the picture turns it off and back on (not while recording). On long takes the screen dims and preview throttles if the phone warms up, and stops cleanly before overheating or filling storage. The first recordings on a phone may start a moment later while the camera finds a way to record on it; on some phones the viewfinder then restarts once and asks to press record again. The torch button at the top (on lenses with a flash) keeps the flash light on while filming, also mid-recording; it goes out by itself when the phone gets hot or the battery is under 10% unplugged, and on leaving video mode or the app."),
            HelpItem("RAW", "Save raw DNG only by default (lit), with a processed JPEG preview embedded inside the DNG (3000 px at quality 85 by default; 12 MP or Pure RAW in Settings). Enable Settings › Also save JPEG to save a standalone JPEG alongside the DNG. Struck through: JPEG only."),
            HelpItem("Photo shape (beside RAW)", "Full (the sensor's own 4:3), 1:1, 4:5, 3:2, 16:9, 2.39:1 or 65:24 panoramic. The saved JPEG is cropped to it, centred, keeping the way you hold the phone (16:9 held upright is 9:16), and the viewfinder shades what will be cut off, so nothing you framed is lost later. Frames and date stamps sit on the cropped picture. The DNG keeps the whole sensor. Also in Settings."),
            HelpItem("FX (beside the shutter)", "Opens the effects for photos: Light leak adds a random film light leak, every shot or 1 to 4 of every 5, with sprocket holes on the short sides too if you like; Frame picks the date stamp or a film border (tap the selected one to turn frames off). The two dots under FX light up for the leak and the frame. The same settings as in Settings."),
            HelpItem("Portrait", "Blurs the background of saved photos from a depth map (toggles Settings › Experimental › Save depth map in DNG and Generate portrait in camera together; Depth from picks how the depth is found). Lit when on; the focused subject stays sharp. Saving takes a few seconds longer."),
            HelpItem("Burst (stacked frames)", "Merge 4 or 8 frames into each shot without flash for less noise (chosen in Settings › Burst frames). Tap to cycle On, Auto (small A: picks 1, 4 or 8 frames by light; the default) and Off. Coloured when the next shot will merge, gray when it won't. When the next shot merges, the shutter ring turns amber with a badge showing the capture time in seconds (counting down while shooting); a single frame shows a plain shutter."),
            HelpItem("Flash", "Turns Focus-flash on or off: the light comes on to help focusing, then the flash fires. On the selfie camera it lights the screen: a bright frame around the picture, with the screen at full brightness, for the moment of the shot."),
            HelpItem("Street mode", "Double-press the power button (with RawBoy Camera as the default camera), use the Street shortcut or Quick Settings tile, or turn on Settings › Street mode. Opens the W camera by default on a power double-press (change to Last opened or another lens in Settings › Power double-press camera). Starts momentarily with Easy mode's Colour or B&W look, Snap Focus (AF, 1.5m, 2.5m, 5m or ∞ for zero focus lag), minimum shutter speed floor, single-frame ZSL and an oversized shutter. Tap the amber STREET badge to switch to the full camera."),
            HelpItem("Easy mode", "Settings › Easy mode: a simple camera for someone who just wants photos. Only the picture, the lenses, RAW, Frames, the flash, Photo / Video, Colour or B&W (the default colour film, or the default black and white film) and a big shutter; no borders, light leaks, timer or Brightness and Warmth. Settings shows only a few choices then; switch Easy mode off there to get everything back as it was."),
            HelpItem("Long exposure (LONG)", "LONG in the mode switch above the shutter stacks frames into one photo, like an ND filter. The pill beside the stock name shows the preset and length (Water · 5s); tap it for the presets and 5, 10, 30 or 60 s. Water: the mean of the frames (smooth water and clouds). Trails: the brightest of them (light and star trails). Remove people: what most frames agree on, so people and cars passing through drop out. Night: the same with longer frames, for a night scene without planes or headlights. Each preset brings its own length. Except for Trails, frames are lined up for small hand shake unless Tripod is on; a tripod still gives the sharpest result. The shutter stops it early. No flash and no ISO or shutter by hand in LONG mode; not at the full sensor resolution. Remove people and Night need more memory and are not offered on phones under 6 GB."),
            HelpItem("Double exposure", "Double exposure (Mix, Lighten, Screen or Darken) lays PHOTO's next two shots over each other in one photo, as two exposures on one frame of film. Tap its button beside the lenses (after FX sideways) to switch it on or off; hold it to pick a blend or turn it off. The first press takes the first shot and keeps it, blended into the picture as the photo will be, so you can frame the second against the result; the second press takes the second and saves both as one photo (one DNG and its JPEG). Mix gives each shot half the light, Lighten keeps the brighter pixel, Screen brightens softly without blowing out highlights, and Darken keeps the darker pixel. Once the first shot waits, a capsule beside the stock name shows 1/2 and ✕ lets it go. The second shot may come from another lens (or the selfie camera): it is laid over the first as the viewfinder showed it. Turning it off starts over. Nothing is lined up: hold the phone where you want the pictures to meet. Each shot merges frames as Burst merge says. No flash, ISO or shutter by hand, or full sensor resolution while it is on."),
            HelpItem("Self-timer (Experimental)", "Turn on Settings › Experimental › Self-timer to get a timer button beside the mode switch: Off, 2, 5 or 10 s; the shutter counts down first so the phone can settle on a tripod, and pressing it again cancels."),
            HelpItem("Settings", "Save as HEIC (only on phones with a hardware HEIC encoder: about half a JPEG's size), JPEG quality, Look strength, Smaller photos, 50 MP / 48 MP (full sensor resolution on lenses that offer it; single frame, slower to save), Burst merge (Off, Auto or On) and Burst frames (4 or 8 frames merged per shot: less noise; hold still), Geotag (saves where each photo was taken; asks for location access when turned on), HDR gain map (Ultra HDR JPEGs: extra highlight range on HDR screens, off by default), Frames (Off by default, Date stamp in DD MM 'YY / 'YY MM DD / MM DD 'YY, or Pentax 645 film rebate with today's frame #, mode, shutter speed, aperture, EV, metering and focal length; both render in black and white in B&W mode), Grain (on by default), QR codes (on by default), Grid (a 3 x 3 grid over the viewfinder, off by default), Level (a line that turns yellow when the phone is straight, off by default), Histogram (live red, green and blue levels in a corner of the viewfinder), Remember camera & settings, Reset settings to defaults (keeps learned camera calibration), the phone profile (near the end: the chip and model detected and whether the camera has numbers tuned for it or the neutral profile for a phone nobody has tested), Share device report (a text file about this phone's cameras, GPU and video encoders for tuning the camera to it; it goes only where you send it), Collect tuning data (keeps a small copy of the viewfinder and of the photo for the next 10 shots, with the camera's log; Share tuning data sends them with the device report as one file, Delete removes them) and the licences."),
            HelpItem("Cameras without RAW", "Settings › Cameras without RAW (off by default) also lists the cameras that give no RAW, often the ultra-wide or the selfie camera. They save the phone's own JPEG, developed with the look like a JPEG in Auto: lower quality than RAW, with less room in highlights and shadows, and the phone's noise reduction and sharpening baked in. Exposure is set in the camera, so the phone keeps the highlights; the look's grain is halved. No DNG is kept for them, and burst merging, depth and flash are off."),
        ),
    ),
)

/** One Help topic (design page 14): a row of the list (title and one line under it) and the sentences on its page. */
private class HelpTopic(val title: String, val summary: String, val sentences: List<String>)

/**
 * The six topics, as iOS's `Help.swift` has them, worded for this camera (hold the picture to see it without the film;
 * the sliders button sits beside the film name). Three to six short sentences each, true held upright or sideways.
 * English here; [tr] at use, so a language change shows at once.
 */
private val HELP_TOPICS = listOf(
    HelpTopic(
        "Photos", "Shooting, zoom, your pictures",
        listOf(
            "Press the shutter or a volume button to take a photo.",
            "Pinch, or tap a number such as 1 or 2, to zoom.",
            "The camera button by the shutter switches to selfie.",
            "The small picture at the bottom opens your photos and videos.",
            "Left alone, the camera dims, then sleeps to save power. Touch to go on, or turn on Tripod in Settings.",
        ),
    ),
    HelpTopic(
        "Focus and brightness", "Tap, drag and swipe the picture",
        listOf(
            "Tap the picture to lock focus there; brightness follows that spot.",
            "Drag the focus ring to move it; a loupe shows the detail.",
            "Double-tap something to follow it with the focus.",
            "Swipe the picture up to make it brighter, down to make it darker.",
            "With ISO and shutter set by hand, that swipe changes the shutter speed.",
            "Tap AF LOCK ✕ or AE/AF LOCK ✕ at the top to unlock. Tap ✕ by the yellow values to go back to auto.",
        ),
    ),
    HelpTopic(
        "Manual controls", "EV, ISO, shutter, white balance",
        listOf(
            "Tap the values at the top, or the sliders button beside the film name, to set them yourself.",
            "Drag the dial, or tap one of the values below it.",
            "EV makes the photo brighter (+) or darker (−).",
            "You set the white values, the camera picks the gray ones marked A. The yellow one is on the dial.",
            "AUTO, or a second tap on the chosen name, gives a value back to the camera.",
            "Your values stay when you change the lens, camera or photo and video.",
        ),
    ),
    HelpTopic(
        "Film looks", "Pick a film, warmth, black and white",
        listOf(
            "Tap the film name, or swipe the picture sideways, to change it.",
            "Warmth, in the film list, makes colours warmer or cooler.",
            "The B&W button beside the shutter switches black and white on and off; the film list has it too.",
            "Press and hold the picture to see it without the film.",
        ),
    ),
    HelpTopic(
        "Video", "Record with a film look",
        listOf(
            "Tap VIDEO above the shutter.",
            "The red button starts and stops recording.",
            "The video is recorded with the film you picked.",
            "Choose quality and frame rate in Settings.",
            "The round button at the top right turns stabilization off and on.",
            "The torch button at the top keeps the flash light on while you film.",
        ),
    ),
    HelpTopic(
        "RAW and flash", "Photo format and light",
        listOf(
            "The flash button at the top turns the flash on and off.",
            "With RAW crossed out, the camera saves a finished photo.",
            "With RAW on, it saves a DNG file for your own editing.",
            "To get a finished photo too, turn on Also save JPEG in Settings.",
        ),
    ),
)

/** The top bar's "?" button: Help by topic in a sheet. [onOpenChange] reports it opening and closing (volume keys pause). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CameraHelpButton(onOpenChange: (Boolean) -> Unit) {
    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(shown) { onOpenChange(shown) }
    IconButton(onClick = { shown = true }) {
        Icon(HelpIcon, contentDescription = tr("Help"))
    }
    if (shown) {
        ModalBottomSheet(onDismissRequest = { shown = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            val scroll = rememberScrollState()
            Column(
                Modifier
                    .verticalScroll(scroll)
                    .navigationBarsPadding()
                    .padding(horizontal = 24.dp)
                    .padding(bottom = 32.dp),
            ) {
                CameraHelpTopics(scroll)
            }
        }
    }
}

/**
 * Help as a list of topics, each opening its own page, and "All controls" (every button and setting in detail) after
 * them. Used by the "?" sheet and by Settings' Help page, whose [onBack] (← Help on the list) goes back to Settings.
 * [scroll] is the enclosing column's: each page starts at its top. The system back steps back from a topic.
 */
@Composable
internal fun CameraHelpTopics(scroll: ScrollState, onBack: (() -> Unit)? = null) {
    // -1: the topic list; 0 until the topics' count: a topic; the count: All controls.
    var open by remember { mutableStateOf(-1) }
    // The installed version, shown right under the title so it is seen as soon as Help opens.
    val context = LocalContext.current
    val version = remember { runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() }
    LaunchedEffect(open) { scroll.scrollTo(0) }
    BackHandler(enabled = open >= 0) { open = -1 }
    if (open >= 0) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 4.dp)) {
            IconButton(onClick = { open = -1 }, modifier = Modifier.padding(end = 4.dp)) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = tr("Back"))
            }
            Text(
                tr(if (open < HELP_TOPICS.size) HELP_TOPICS[open].title else "All controls"),
                style = MaterialTheme.typography.titleMedium,
            )
        }
        if (open < HELP_TOPICS.size) {
            HELP_TOPICS[open].sentences.forEachIndexed { i, sentence ->
                if (i > 0) HorizontalDivider()
                Text(tr(sentence), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(vertical = 10.dp))
            }
        } else {
            for (section in CAMERA_HELP) {
                Text(
                    section.title.uppercase(),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(top = 16.dp, bottom = 4.dp),
                )
                for (item in section.items) {
                    Column(Modifier.padding(vertical = 6.dp)) {
                        Text(item.how, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                        Text(item.text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    HorizontalDivider()
                }
            }
        }
        return
    }
    if (onBack == null) {
        Text(tr("Help"), style = MaterialTheme.typography.titleMedium)
    } else {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 4.dp)) {
            IconButton(onClick = onBack, modifier = Modifier.padding(end = 4.dp)) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = tr("Back"))
            }
            Text(tr("Help"), style = MaterialTheme.typography.titleMedium)
        }
    }
    if (version != null) {
        Text(
            tr("Version %s", version),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(bottom = 8.dp),
        )
    }
    HELP_TOPICS.forEachIndexed { i, topic -> HelpTopicRow(tr(topic.title), tr(topic.summary)) { open = i } }
    HorizontalDivider(Modifier.padding(vertical = 8.dp))
    HelpTopicRow(tr("All controls"), tr("Every button and setting in detail")) { open = HELP_TOPICS.size }
    Spacer(Modifier.height(8.dp))
}

@Composable
private fun HelpTopicRow(title: String, summary: String, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
            Text(summary, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
