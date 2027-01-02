# RawBoy Camera

The places of the controls below are Android's; the iPhone's screen is described under [Screen layout (iOS)](#screen-layout-ios).

A camera for the back lenses (made for the Pixel 9 Pro and measured on the OnePlus 11; any phone whose camera offers RAW works, see Phones below). The
viewfinder shows the photo developed live: RawBoy Auto's automatic develop plus the **look** or **film stock** chosen from the
stock picker under the viewfinder (held upright, just the stock's name), which opens a non-blocking **stock tray** along the bottom edge of the frame with family filters — **Colour negative**, **Cinema print**, **Slide** in Film mode; **Colour** / **Experimental** in LUT mode — and a short character note per stock so the frame stays visible while previewing. **Swipe left or right across the viewfinder** to step through the active mode's stocks or looks without opening the tray; a brief HUD pill shows the family, name and note (on the iPhone see Swipes below), and the immediate neighbour stocks are preloaded in the background so switching stays responsive (swiping is disabled while recording video and in Easy/Street modes). **Swipe up or down on the viewfinder** to change Exposure in thirds (up is brighter; the direction is judged as you see the screen, however the phone is held, after the first 16 dp): a ruler down the right edge shows it while the finger is down and a second longer, a yellow mark with the value fixed at its middle and the ticks moving with the finger, with a light haptic tick at each step and a stronger one at 0. A second finger puts the value back (it becomes a pinch). With ISO and shutter set by hand it steps the shutter instead (up is longer). In video on Android it is continuous and works while recording too (see Video). Off while the stock tray is open and in Easy/Street modes; the same as on the iPhone (see Swipes below), minus the shutter mode. **Warmth** is in the stock tray held upright (in the column beside the picture held sideways); **Exposure** is a swipe up or down on the picture or **EV** in the manual controls (on Android held sideways also a slider beside the picture); **Strength** is in Settings › Look strength, so the viewfinder keeps the room. **Exposure** works like exposure compensation on a camera in P mode: −3 to +3 EV in thirds of a stop. The camera's auto exposure always meters the scene at 0, and the viewfinder shows the slider's change at once (it is added in the develop, so there is no lag and no overshoot while the camera's AE settles). A photo at a setting other than 0 is exposed by hand from that metered exposure along a program line: brighter means a longer exposure up to 1/30 s, then a higher ISO up to the sensor's highest, then a longer exposure up to the phone's still limit (1/15 s on the Pixel 9 Pro); darker means the lowest ISO first, then a faster shutter. Under flickering light (the metered time a whole number of mains half-periods) a lengthened time stays a whole number of them and the ISO makes up the rest. What the sensor can't give (the dark at the highest ISO and longest time, or bright sun at the lowest ISO and fastest shutter) is made up in the develop, so the picture always matches the slider; a brighter photo has cleaner shadows and may clip highlights in the raw, which AgX rolls off. Bursts are exposed the same way, every frame alike; frames from the zero-shutter-lag ring buffer, flash shots, long exposures, Street mode and video keep the metered exposure and get the Exposure in the develop only. The info readout at the top of the picture always shows what the photo will be shot at (see Info readout below; Street mode keeps its own corner readout). Brightness settings from before become the nearest Exposure third. The iPhone works the same way (stills set the camera's custom exposure for the shot; flash photos keep the iPhone's flash exposure). **Tap** to lock focus and exposure at that point: a ring
shows it (pulsing while focusing, white when locked, red when focus wasn't found) and stays locked, also for the
shot, until you tap **AF LOCK ✕** (iOS: **AE/AF LOCK ✕** while the exposure is locked too, which releases both); a tap somewhere else moves the lock there. Exposure is metered on a box about the ring's size; focus
uses the small square inside it (5% of the frame's short side), so a thin subject in front of a busy background
gets the focus. If the square finds nothing to focus on (a plain wall), the Android app tries again with the ring's
area before turning red; on the iPhone the square needs iOS 26 (before that the iPhone picks its own area around the
point, shown as a dot), and faces in the frame no longer pull focus away from the point. **Drag the ring** to move the
point precisely (on the iPhone hold the ring for a moment first: a swipe that starts on it and moves at once
changes the exposure or the film as anywhere else): a 3× loupe shows what's under it, clear of your finger, and it focuses there when you let go. On the
iPhone **double-tap** a subject to track it, and double-tap again to let it go (the second tap lands on the ring; a single tap
is not delayed and never tracks, and a slower second tap just focuses again; dragging a tracked point tracks from where you leave it;
VoiceOver has **Track subject** on the focus point). **Settings → Double-tap tracking** (on by default; replaces *Track subject after tap*, whose old
value is not carried over) switches the gesture off, and then a double-tap does nothing special. The iPhone then finds the object itself, with nothing to
draw: a face, person, cat or dog the camera's detectors have under the tap (a face wins, then the smallest box) is
followed by that detector, and the brackets take its box; a face, head or body that leaves is looked for again near where it was (the same face by its number, while the
camera keeps it), as the same kind or as another box of the same subject: a covered face is held on its person's body
box and taken back when it shows again, and a body that comes back only as a face is followed by the face. A followed
detection also carries a patch: while no detector sees the subject, the patch keeps finding it (learning nothing then,
so it never takes on a hand in front), for up to about ten seconds since a detector last saw it; then the lock ends.
A patch followed without a detector that is being looked for is handed to a
detector that has something of about its size where it was last seen, and only where the picture still looks like
the subject (someone walking in front of it holds that place too). Unless the tap was on a face or an animal's head,
the iPhone also looks once for the object at the tap itself: on iOS 27 with Vision's segmentation seeded at the tap (iOS
downloads its model the first time; until then, and on older iOS, the foreground mask of a square around the tap, so a
small thing stands out, then of the whole picture). A tall, thin thing tapped near one end, which that square cuts, is
looked for again in a larger square around the part it saw; failing all that, the part the square saw, or Vision's
objectness box under the tap, still sizes the brackets. The brackets and the followed patch move onto that object and take
its size, and a body the detectors have under the tap that is more than four times as large as it (a cup held in front
of a person) is dropped. An object with a plain middle (a black TV) is followed by a corner or another detailed place
on its outline, the brackets still around the whole of it. Where nothing is found, the tapped spot is followed as it
is, with 72 pt brackets. A small
label under the brackets names what is followed for two seconds, and again when it is found after being gone, or when
a covered face is taken back from its body box (it fades;
not under Reduce Motion): Face, Person, Cat or Dog from the detectors, else a common household thing (clock, cup,
figurine, plant and so on) when iOS is sure of it, else nothing. The body and animal detectors run only while something
is tracked (they start with the tap; photo mode keeps only the face detector otherwise, for exposure); in video the face,
body and animal detectors also run while tracking (nothing changes during a recording). Which detectors there are
depends on the phone, the iOS version (cat and dog heads need iOS 26) and the camera format. Either way the ring then follows what you tapped as it (or the phone) moves, the badge
reads **TRACKING ✕**, and focus keeps adjusting on it (continuous autofocus on the moving square, metering moving
with it); a subject covered for a moment is held. Once it has been out of sight for about half a second, both phones first look
for it over the whole picture for about ten seconds, long enough for a hand held in front of a person (a few times a second at first, then about once a second, and not while the phone is hot; the brackets dim, turn dashed and pulse gently, without the pulse under Reduce
Motion on the iPhone; on Android the ring turns dim and dashed; focus is held and exposure meters the centre) and follow it again if it is clearly there; only then does the lock end by itself and the camera go back to autofocus ("Subject lost"). It would rather give up than take the wrong thing: of two things alike in the picture it picks
neither. On the iPhone the tap's own focus scan
finishes before the following starts (about half a second, sooner if the subject is already moving), a miss shorter
than a quarter of a second doesn't move the metering, faces don't pull the exposure off the locked spot, and a pinch
while recording video keeps the lock. A followed subject on the iPhone is framed by yellow corner brackets, with a
light tick as tracking starts and a warning one when it is lost. A spot with too little detail to follow, with no
object found there (a plain wall), stays a plain lock; after a double-tap both phones say "Not enough detail to track". On Android (2026-12-13, as on the iPhone) a **double-tap** tracks whatever the setting says (the single tap isn't delayed), and dragging a tracked ring tracks from where it is left. Neither phone has a lock button on the picture (Android's **AE/WB LOCK** button went with the manual controls, 2026-12-13): the exposure locks with the lock button under **EV** in the manual controls (on Android also with EV off 0; on the iPhone EV itself never locks), or on the iPhone a press and hold (**AE LOCK**, below), and the white balance with **LOCK** under **WB** there (the kelvin in the info readout turns yellow; a tap on the readout releases it; it stays over a lens or mode switch). Press and hold to see the photo without the look (on iOS: hold the eye button, top left). The
**volume buttons** take a photo too; the viewfinder blinks and the phone ticks on each shot.
**Power button double press** (Android): RawBoy Camera can be the phone's default camera, so pressing the power
button twice opens it, also on a locked phone. Turn on *Settings → System → Gestures → Quickly open camera*. Android
keeps two separate choices, both in RawBoy Camera's Settings: tap **Choose** next to *Unlocked camera* and next to
*Lock screen camera*, and pick RawBoy Camera and **Always** each time (a row without Choose is already set). Until the
lock screen one is set, a double press on a locked phone asks for the passcode first and then shows a black screen.
Turning on or installing another camera app (Pixel Camera, say) clears both choices: set them again, or keep Pixel
Camera disabled. If another camera was set to always open, clear it first (*Settings → Apps → that camera → Open by
default*). On a locked phone it opens over the lock screen without the photos taken before: the thumbnail opens the internal
gallery showing only the shots from this locked session, without your presets, earlier timelapses and their exports, or
what is kept Only in RawBoy (asking to unlock only for external handoffs such as Share,
Edit in RawBoy or Open in Photos), and the camera closes when the screen turns off (also if
it was unlocked since, so the next double press on a locked phone always starts a fresh camera; any shot just taken
still finishes saving in the background). Unlocked
while it is open, it carries on as the ordinary camera.
**Held sideways** (Android; iOS: [Screen layout](#screen-layout-ios)) the controls move to the right edge, under your right thumb: the shutter in the middle of the
edge (the selfie switch above it, the last photo below), one tall slider beside it, and round **E** and **W**
buttons (Exposure, Warmth) to pick what the slider changes, with the lens buttons in a column beside them
(the longest lens at the top); each shows its value, Exposure is picked
first, and a double tap on a letter or the slider resets it. In B&W mode **W** becomes **F** (the filter), which lists
the filters beside the shutter. The Look menu is above them, with the Film and B&W buttons under it; Flash, Burst, RAW and
Settings move to a column at the left. The viewfinder stays upright and photos come out the right way round, as in
portrait. With auto-rotate off the screen stays portrait.
**UW · W · T** at the bottom of the viewfinder switches between the ultrawide, wide and telephoto lenses, as in
Google Camera (each lens that can deliver RAW is offered; W is the lens a logical back camera starts on, else the only
camera, else the one nearest 26 mm). The button right of the shutter switches to the
**selfie camera**, shown only when the front camera delivers RAW; selfies are saved as the true image (text and signs read
correctly); **Settings › Mirror selfies** (Android; iOS: *Mirror front camera*, photos and video; off by default) saves them mirrored, as the viewfinder shows them.

- **QR codes:** point the camera at a QR code and a bar above the lens buttons shows what it holds and what a tap
  does, as the phone's own camera does: **Open** a link (the site's name is shown, so you see where it goes before
  tapping), **Join** a Wi-Fi network (Android 11+: the system's "save this network?" sheet; on iPhones, and for WEP
  networks or older Android, the password is copied instead), **Email**, **Call** (the dialler opens with the number,
  nothing is dialled), **Message** or **Map**, or **Copy** the text. **✕** hides the bar until the code leaves the
  view. Nothing happens on its own: only a tap acts. On a locked phone, anything that leaves the camera asks to
  unlock first. Shooting isn't affected: Android reads a 1280 px greyscale copy of the viewfinder about three times
  a second with ZXing on a background thread (skipped while a burst merges); the iPhone uses AVFoundation's own QR
  detector next to its face detection. On by default; **Settings → QR codes** turns it off. On the iPhone a link's
  registered domain is always shown whole and bold (`login.bank.com.` dimmed before **evil.io**), subdomains are cut from
  the start, and look-alike foreign letters show as `xn--…`.
- **Smudged lens warning** (iOS 26 and later): when the phone thinks the active lens is smudged, an orange notice at
  the top of the viewfinder says *The lens looks smudged: wipe it*; it goes by itself once the lens reads clean. It
  uses AVFoundation's own lens smudge detection (one run every 10 s, read every 15 s), and needs two smudged readings
  in a row before it shows. It stays up for at most a minute, and the same lens gets no new one for five minutes
  after it went away, unless it read clean twice in a row in between; a lens switch takes it away. The detection is
  switched off (it costs power) while the phone is at *serious* heat or hotter and in video mode, and the notice goes
  with it. On by default; **Settings → Viewfinder → Smudged lens warning** turns it off (the row is hidden before
  iOS 26, and on cameras whose format has no detection nothing shows). Android has no equivalent.
- **Osmo Mobile gimbal** (Android; off by default, Settings › Viewfinder › Osmo Mobile gimbal; written for the DJI Osmo
  Mobile 7): the camera talks to the gimbal over Bluetooth LE without DJI Mimo, which has to be
  closed, since only one app can hold the gimbal. The nearest one is found and then remembered (**Forget** looks for
  another).
  - Red button: photo, or start and stop of a recording. Trigger once: track, or stop. The zoom slider changes the
    exposure, not the zoom (since 2026-12-23): a push by a third of a stop, a hold gradually (0.35 EV a second, rising to 1.2,
    and running out softly; photos come to rest on thirds, video anywhere), with the ruler at the right edge. Where Exposure
    can't be changed (ISO and shutter by hand, Easy, Street) it does nothing. Switch button once: selfie camera; three times: photo or video. The trigger's double
    press (recentre) and hold (lock), the switch button's double press and M stay the gimbal's own.
  - Tracking is the camera's own subject tracking (below): the trigger starts it on the largest face, else on the main person or
    animal in the picture (the largest and most central one), else on what is in the middle, and a double-tap on the picture works as well. The gimbal keeps the subject where it was in the
    picture when tracking began (not nearer the edge than 60% of the way out); its stick moves that place. Another subject
    (a double-tap on somebody else, or the head when the face was lost) isn't swung to: the gimbal glides there, slow at both ends and at
    28° a second at most, and the new subject comes to the old one's place in the picture. So does one that was out of sight.
    A correction halfway (the head is found a little beside the tap) bends that glide without a halt.
    On a plain edge (of a screen, a door) the picture doesn't tell where along it the spot is: the gimbal turns only the other way. If it swings
    to and fro all the same, it slows to 8° a second for a while.
    The phone's gyroscope tells when the gimbal is at the end of its reach: it stops pushing within a second and tries again after 4 s,
    slowly (12° a second), and half as often each time that is in vain (at most every 32 s).
  - The first time, the gimbal wiggles about 4° to and fro for a second: that shows which way pan and tilt go, whatever
    the subject does, and is remembered. Then it turns at up to 60° a second. The gimbal stops within 0.4 s of losing the subject,
    and by itself 0.2 s after the last command. It is let go 5 s after leaving the camera.
    With nothing to do the Osmo Mobile 7 switches itself off after about 3 minutes, so the camera tells it to stand still once a minute.
  - Only turning speeds are ever sent, no settings, calibration or firmware commands. Other Osmo Mobile models may follow
    a subject, but their buttons are ignored (their reports differ).
  - RawBoy Video has it too (`docs/raw-video.md`).
  - Connecting: a known gimbal is listened for (4 s), then waited for (20 s), by turns. Its address is a random one, which Android
    knows only from having heard the gimbal since Bluetooth started: `getRemoteDevice(address)` alone takes it for a public
    one and is never answered (2026-12-26, Pixel 9 Pro: neither app connected after Bluetooth had restarted).
  - Code: the engine's `gimbal/` (`Duml` framing, `OsmoHandle` buttons, `GimbalFollow` control, `ExposureGlide`, `GimbalLink` Bluetooth,
    `Gimbal`). DJI doesn't publish the protocol; the frame layout, commands and the OM 7's button codes come from the
    community's work (github.com/lochan28/om7-tracker and the projects it credits); the code is our own. Logcat `RawBoyGimbal`, and
    `RawBoyTrack` for tracking's starts and losses. Each press the app acts on is logged (`pressed: …`), and how long a connection
    lasted when it ends.
- **Subject tracking** (iPhone: Double-tap tracking, on by default): a 320 px greyscale copy of each viewfinder frame
  (Android: drawn on the GPU and read back asynchronously; iPhone: made from the video frame on the CPU, about 15 a
  second, every other frame at 30 fps) is searched for the tapped patch by normalised cross-correlation
  (`PatternTracker`, shared engine code: half resolution near where it should be, then refined, to between pixels; the template slowly learns the patch's new look, but nothing from a match with a second peak nearly
  as strong, such as a repeating pattern or a straight edge). The camera's
  focus region moves with it at most ten times a second. After a loss the whole copy is searched against the tapped
  view and up to three later views of the subject that look unlike each other; a match of 0.88 or better with no
  rival within 0.08 elsewhere that still holds in the next frame takes it up again (on the iPhone five times a second
  for about ten seconds; on Android a few times a second, then about once a second, not while the phone is hot). iPhone video autofocus eases between distances (smooth
  autofocus). On Android a copy of another size or shape (a recording's own picture is shown while it runs) moves the patch to its
  new place instead of losing it. Time without viewfinder frames
  (Settings, the gallery, sleep) doesn't count as the subject being gone. The camera's focus and exposure points are set
  again only for a move of 2% of the picture or more. The square around the tap (40% of the short side, smaller with
  digital zoom) is cut from the full camera frame and searched first; a mask of the whole picture covering 70% of it
  or more gives way to the square's. The patch may be as small as 0.6 of its usual size, and with digital zoom the grey
  copy shows the zoomed part (with a quarter's margin) instead of the whole frame. Continuous autofocus takes over from the tap's one-shot scan
  when that ends (0.6 s at the latest). The frame takes the found object's shape at once and its name when classification
  is done; once a double-tap has tracked (and the setting is on), the iPhone loads the recognition models with the camera.
  The iPhone eases the tracking frame's place and size (a One-Euro
  filter: still when the subject is, close behind when it moves) and glides between answers; while a detector's box is
  an old report, the patch carries it along.
  Bodies, cats and dogs (in video faces too) are found by Vision on the video frames, about four times a second and only
  while something is tracked: the camera's own detector list never changes with tracking, since changing it made
  brightness and white balance jump.
  On Android (2026-12-26) people and animals are found in the same grey copies by two MediaPipe models (EfficientDet-Lite0 and Pose
  Landmarker lite, 10 MB, in Camera and Video only), in photo and video alike: once at a tap, then up to four times a second
  while a person or an animal is tracked, less often on a hot phone. A tap anywhere on a person tracks the face; the head's place comes from
  the pose, so it is followed with the face turned away or covered too, and the ring goes back to it whenever the pattern loses it or slides
  off. While the pattern still sees the subject, one look alone doesn't move the ring: a second one has to find the head at the same new place,
  the ring never leaves a face the camera itself sees, and a head only guessed from the figure doesn't count. A tap on an animal (cat, dog, bird, horse and the like) tracks it as a whole: the models don't tell its head. The ring slides over instead
  of jumping. While the pattern still sees the subject, nobody else is taken for it; while it doesn't, only somebody near its place and of a like
  size, or after 1.5 s the only person in the picture. Dragging the ring tracks exactly that spot. The
  part of the picture around a tap or a small subject is looked at enlarged, and a thing three times before it is taken for one. People smaller than about
  a third of the picture's height may not be found; they are tracked as a spot, as before. Logcat `RawBoySubjects`.
  Tracking doesn't use LiDAR: the back wide lens stays the plain camera, since swapping to the LiDAR camera restarted
  the viewfinder and shifted its colour and brightness.
- **Selfie flash (Android):** the selfie camera has no flash unit, so the bolt button there turns on a **screen flash**: on the
  shutter the screen goes to full brightness with a wide warm-white frame around the picture, and the shot is taken
  about half a second later, exposed by the camera's AE under that light (single frame, no burst merging). On phones
  whose camera starts the exposure late (the OnePlus 11: about 0.36 s after the shutter request), the frame stays lit
  until the exposure is over.
- **Flash:** the bolt button in the top bar (shown when the lens has a flash) turns
  **Focus-flash** (bolt with "AF") on or off. It works like Google Camera's: the light comes on, the camera focuses with it (unless focus is locked), then the flash fires.
  Exposure works like a flash guide number: the photo is exposed for the distance the lens is focused at (the flash's
  light falls off with its square), never brighter than without flash, and each lens learns its flash strength from
  its flash shots (the camera's own flash metering left the raw several stops overexposed on the Pixel). On phones
  where that manual way gets none of the flash's light (OnePlus), the camera's own flash metering exposes the shot
  instead: a pre-flash, then the photo, 1 EV darker in the raw than the camera picks (the OnePlus 11's ultrawide
  clipped white paper otherwise), which the develop brightens back. Flash shots don't recalibrate the viewfinder's
  exposure. The choice is remembered.
- **Shooting:** each shot is one raw frame from the selected lens (Camera2 `RAW_SENSOR`, 12 MP on the Pixel's main lens), saved as DNG to
  `Pictures/RawBoy Camera/RAW/IMG_<date>_<time>.dng`. It is then developed in the background exactly as RawBoy Auto
  develops a raw (tone and noise from the raw itself, then the look with the controls as they were at the shutter)
  and saved as `Pictures/RawBoy Camera/IMG_<date>_<time>-camera.jpg`. The exposure is the phone's own auto exposure,
  lifted when it darkened the frame to protect something bright (a white bird, a window), plus Camera's **scene
  recognition map** (`SceneRecognition`, shared by Android and iOS on both the live viewfinder and saved photos): a
  sunny day with blue sky (bright blue-sky pixels at sunny daylight exposure levels) is brightened moderately (up to
  +0.45 EV) and a grey overcast sky (low-saturation, mid-bright pixels over most of the upper half of the frame, in
  overcast-level light, not bright indoors) is lifted about +1 EV, both smoothly blended by confidence and eased back
  when highlights are already near clip; flash shots, exposed
  manually on the Pixel, are metered by RawBoy (the iPhone's flash is exposed by its own AE, so it is kept too). You can keep shooting meanwhile;
  "Saving N…" shows the queue. Exposure is metered on the middle half of the
  frame (width and height); a focus lock meters at its point instead.
- **While a photo saves** (iOS): a save over a second dims the thumbnail button, shows a loader on it and holds its tap until the
  photo is saved; the shutter stays free. The Burst merge button's sheets move only while frames stack.
- **Internal gallery** (Android and iOS): tapping the thumbnail opens your recent photos and videos directly inside the
  camera without leaving the app or restarting the camera session. Opens straight on the latest shot with pinch-to-zoom,
  double-tap zoom, horizontal paging, **swipe down** to jump to the All Photos grid, **swipe up** for EXIF details
  (camera, lens, exposure, dimensions, file size, location), inline video playback, sharing (including **Share RAW** when
  paired), paired deletion, and a 3-column grid with media filters (**All** / **Photos** / **RAW** / **Video**),
  **long-press** to start multi-select batch share/delete, and **pull down from the top** (or the header bar) to return
  to the camera. Paired RAW + JPEG/HEIC captures
  appear as a single entry with a `RAW+JPG` / `RAW+HEIC` badge (iOS: `JPEG + RAW`, the file on screen first, so `RAW + JPEG` once the RAW is edited). On launch, the shutter thumbnail loads the latest saved
  shot automatically and also updates after video recording. On **iOS**, PhotoKit reads the `RawBoy Camera` and
  `RawBoy Camera RAW` albums (with an in-session preview fallback if only add-only Photos access was granted); a
  one-asset RAW+JPEG pair (below) is one entry, shown (grid, pager, shutter thumbnail) from its own JPEG, never Photos'
  render of the DNG, and Share RAW hands out its DNG. On
  **Android**, MediaStore Scoped Storage reads the app's own shots with no `READ_MEDIA_IMAGES` permission, supports
  session-only review over the lock screen, and includes one-tap **Edit** (the photo editor, below) and
  **Photos** (external viewer) actions.
- **Only in RawBoy** (iOS, 2026-12-25): **Settings › Saving › Save to** chooses where new photos and videos go: **Photos** (as always), or **Only in RawBoy**, the
  gallery inside the app. It holds for JPEG, RAW, the two together, bursts, long exposures and videos; a timelapse is in the app until you save it. The choice is taken at the shutter:
  a shot still being developed goes where it was meant to, also after a crash. A small box on the gallery button shows that it is on.
  - In the gallery these shots stand among the others with the same box beside the format, and **Only in RawBoy** in the filters shows them alone. Edit, share, Keep and Reject work as for any photo.
  - **To Photos** under the photo, or for several with **Select**, saves copies into **Photos › RawBoy Camera**: an edited photo as it looks here, and the RAW with it. The shot and its edits stay in RawBoy, shown once and
    without the box; if the copy is deleted in Photos, the box is back. A shot that is only partly in Photos, because the saving was cut short, keeps the box.
  - Deleting asks first, and it is for good: there is no Recently Deleted for them. A copy in Photos stays.
  - **Settings › Saving › In RawBoy now** counts them with the space they take, and saves all of them to Photos. The files are in Files › On My iPhone › RawBoy Camera and in the
    phone's backup. Deleting RawBoy deletes them.
  - It hides nothing: whoever opens the app or Files sees them.
  - Without access to Photos a shot meant for Photos waits in RawBoy; **Keep here** on the message leaves it there and switches to Only in RawBoy.
- **Only in RawBoy on Android** (2026-12-27): the switch **Settings › Saving › Only in RawBoy** keeps new photos and RAWs in the app's own gallery; **videos always go to the phone's gallery**. The same box
  and filter show them. **To Photos** *moves* a shot to the phone's gallery, with its edits, and **Move all to Photos** in Settings moves all of them (not over the lock screen). A photo is deleted in RawBoy only after its copy is checked to be whole. They are not in the phone's backup, and uninstalling
  RawBoy Camera deletes them.
- **Keep and Reject** (iOS, 2026-12-24; Android, 2026-12-27): two buttons in the gallery's viewer. Either one marks the photo and goes on to the next; the same button again takes
  the mark off. In the grid a kept photo has a tick, a rejected one a cross and is dimmed, and **Kept** shows only the kept ones. A mark is a note in the app.
  While photos are marked, the bar under the grid leads on: **Select Kept (3)** selects them all, to export, paste edits or delete, and **Delete Rejected (4)**
  deletes those after one question (iOS's own for photos in Photos, the app's for those only in RawBoy). The counts follow the filter in use. Nothing is deleted by a mark alone.
- **All Photos** (iOS, 2026-12-26; Android, 2026-12-27): the button at the top of the viewer opens the grid; a swipe down still does. Held sideways the viewer has its buttons in a
  column at the right of the photo, and the grid has five photos in a row with its bars at the top and bottom.
- **Photo editor on Android** (2026-12-27): the iPhone's editor, described after it, with the same tabs, rows and rulers; **Edit** in the gallery opens a photo, RAW, JPEG or HEIC, with the
  other photos on a strip. What differs on Android:
  - A photo can have **4** local edits, not 16. Of an iPhone's file with more, the first four are drawn.
  - Colours are **sRGB**: there is no Display P3, neither on screen nor in the export.
  - The gallery's files are never changed, and edits lie in the app's own storage. The camera records how each photo is shot from this version on. An older RAW opens with the look its EXIF names, or the
    camera's present one, and its develop is worked out again, so it can differ a little from its JPEG.
  - **Export** saves new photos to the phone's gallery, RAW files with their edits also to a folder you pick (**Save to Files**), or hands them to **Share**. Several photos wait in a queue with progress and Stop. The queue ends when
    the app is closed; what is saved by then stays. The file's size is shown for one photo, not for several. HEIC is offered only on phones
    with a HEIC encoder (not on the Pixel 9 Pro). The gallery shows TIFFs with a reader of its own, because Android opens none.
  - ⋯ has **Open the original in RawBoy** when RawBoy is installed. **Wi-Fi** in the grid sends the original files.
  - Faces are found by MediaPipe, on the phone; the first look at a photo takes a moment.
  - **Retouch** uses the engine's `PortraitRetouch`, the code of Pro and Auto, for Blemishes, Skin even, Redness, Under-eyes, Lines and Shine, run on each face by itself with that face's values. Heal and Clone are
    the engine's healing too. Finding and masking the faces (`FaceWork`, `FaceParts`) and the eyes and teeth (`EyeRetouch`) are the editor's own code, in the engine. The iPhone's camera has newer code
    (`FaceSkin`) for Skin even, Redness, Lines and Shine, which isn't on Android yet: those four can look different at the same value.
- **Photo editor** (iOS, 2026-12-24): **Edit** in the gallery opens a photo, RAW or JPEG. Under the photo there are always the same three things: a row of
  names, one ruler and four tabs, **Look**, **Adjust**, **Retouch** and **Crop**; a yellow dot marks a tab with edits. It always opens on **Adjust**, whatever tab was used last.
  - **The row**: a plain name is a value: pick it and turn the ruler. The picked one is yellow, one that was changed is white with its number, one that wasn't is
    grey. Double tap a name, or tap **↺** right of the ruler, to put it back. A dark button does something with one tap; one with **›** opens something of its own, and the
    row then starts with **‹**, the way back. The values scroll sideways, the buttons at both ends stay.
  - **What is edited** stands at the top of the screen: **Whole photo**, **Effects**, or the name of a local edit on a yellow pill, whose **✕** goes back to the whole photo. The
    **layers button** left of the ruler is there in every tab, yellow while a local edit is open; else a number on it says how many there are.
  - **Hold the photo** to see it as shot (a card says so the first time), double tap for 100%. **Show histogram** in ⋯ brings the histogram; two fingers on the photo do it too.
  - **Adjust** starts with **Auto**, the wand (RAW: the camera's own light and white balance, nothing else), then Exposure, Contrast, Highlights, Shadows, **Warmth** and **Saturation**. Numbers count from
    the photo as it was shot, so 0 everywhere is what the camera saved. **›** at the right (More) puts the rest into the same row: Whites, Blacks, Local contrast, Tint, White balance (**Pick**),
    Sharpening, Noise and Color noise, with **Curve ›** (curve and levels) at the right. It starts with the first value that was changed, else Whites; the yellow dot on **›** says there is one. **‹** goes back.
  - **Colors** (iPhone) is behind **›** too, its first cell (held sideways the first of **Color**; in a local edit the last of its row), and changes one colour of the photo and no other. The first time the
    dropper is on: tap a colour in the photo, or hold and move the finger, with a loupe. White, grey and black have no colour to take. **Hue** turns it (±60°), **Saturation** and **Lightness**
    make it stronger or weaker, lighter or darker; **Range** says how many colours beside it go along, **Feather** how softly they end. While Range or Feather is turned, for a moment after a pick, or with
    the **eye** on, all that the colour doesn't reach is grey. Each colour has a chip on the photo, before and after in its two halves; the one in hand also has its name, a ring where it was taken
    (drag the ring to take it elsewhere) and **⋯**: Turn off, Reset, Delete. The dropper adds another, up to 8 for the photo and 8 for each local edit. **Copy edits** and presets take them with **Color**,
    without the places they were taken at. A black and white photo has none. A version of the app without them leaves them out.
  - **Curve and Levels** are drawn over the lower part of the photo with the histogram of the channel picked: **RGB**, **R**, **G** or **B**, in Levels also **L**, the lightness. A dot marks a channel
    with edits, **Reset** clears the one on screen. The histogram is of the picture as that channel gets it, after the film or LUT, so it stays still while you turn the value.
  - **Levels**: the triangles under the histogram are **Black**, **Mid** and **White**, those over it **Out black** and **Out white**. Drag one, or touch it and turn
    the ruler. **Auto** puts black and white where the channel begins and ends; on RGB no channel is cut, so the colours don't shift.
  - **Curve**: tap the line for a new point, drag a point, double tap it (or the bin) to remove it; the two end points stay. The ruler turns what
    comes out of the point; beside the photo, held sideways, **Input** and **Output** are both in the list.
    The **dropper** puts a point at the tone you tap in the photo.
  - The switch **RGB | Lab** on the photo brings the curves of **Lab**: **L** changes the lightness and keeps the hue, **a** goes from green to magenta, **b** from blue to
    yellow. Both sets work at once, RGB first; a dot shows where edits are. Use a and b to pull similar colours apart or to take away a cast without touching the light.
    Grey is locked in the middle of a and b, so stones and shirts stay neutral: tap the lock to move it, double tap it or **Reset** to lock it again. The graph is
    enlarged 2.5× around grey, where the everyday colours are; tap **2.5×** for the whole range. Colours pushed further than a picture can hold are eased back with their
    hue and lightness kept. A version of the app without these curves leaves them out. The curve of the effects' **Tone** has them too.
  - **Local edits** change a part of the photo, up to 16 of them. While there are none, the layers button asks **What to change?** at once; later it opens the list,
    the newest on top and **Whole photo** under them all (a tap picks one and closes the list), where **+** asks it. **Sky** and **Ground** are gradients with the full effect at the top and at the bottom,
    **A spot** is a soft circle, then **Paint it** (a brush), **Everything again** (the whole photo once more) or
    **A face** (a circle around the largest face found). The eye switches one off, holding and dragging moves it in the list; ⋯ has Edit mask, Invert mask, Rename, Duplicate, Copy, Reset adjustments and Delete.
    - The switch on the photo has two sides; zoomed in it makes way for the photo, double tap brings it back. **Adjust** has Exposure, Contrast, Highlights, Shadows, Clarity, Warmth, Tint, Saturation and **Curve ›**; **Mask** has Strength with Bend (gradient)
      or Feather (spot), **Invert** and **Brush**. The other tabs are for the whole photo: a tap on one leaves the local edit and opens it.
    - The **handles** on the photo work in both: arrows for an edge or an end, the cross to move it, the round arrow to turn it. How soft a gradient is, is the distance between its two ends. Beside the
      handles a finger has the photo as ever, but a swipe doesn't go to the next one while a local edit is picked. Around something small, a face in a group, they stand outside it. In **Mask**, two fingers size and turn the mask instead of zooming.
    - The mask is **tinted** for a second when a local edit is picked and while a handle is held or the brush paints: red, or blue where the photo under it is red or orange. The other local edits
      have a small **pin** on the photo; a tap on it picks that one.
    - **Brush** paints and **Erase** takes away, on any kind of mask. **Size** is as seen on the screen, so it gets finer when zoomed in. **Auto edge** paints only over colours
      like the one under the middle of the brush. **Strength** weakens the whole local edit.
    - A local edit comes after the photo's own light; its levels and curve after the film and the photo's own.
    - **Copy edits** takes them with their masks and **Paste edits** puts them in place of those there are, at the same place of the frame. The card after a paste then offers **Move**:
      one finger moves them all together, two size and turn them, **Reset place** brings them back. **Copy** in the ⋯ of one adds that one to another photo's. After a paste in the editor, brush masks are
      marked **Check** until you open them or go on to another photo.
  - The order is film or LUT, levels, curve, the local edits' levels and curves, then light leaks and other effects; within each, RGB first, then the single channels, then Light, then a and b.
  - **Warmth** of a RAW is in kelvin, starting at the photo's own; of a JPEG, whose white is already part of the picture, it goes from −100 to 100. **Tint** goes from green to
    magenta. A black and white photo has no Saturation.
  - Photos taken from now on change their Saturation in a way that keeps hues: turned up, red stays red rather than going orange. The same number is as
    strong as before, and earlier RAWs and photos already edited keep the old one.
  - **RAW or JPEG**: a photo with a RAW is edited as its RAW, one without as its JPEG or HEIC; the label beside the counter on the photo says which. A pair's JPEG
    stays in Photos as it is. A pair whose JPEG was edited in an earlier version keeps those edits and opens as its JPEG until
    **Revert to original**; if both files were edited, the last edited one shows, the editor says that the other has edits too, and Revert brings those out.
  - **A series**: swipe the photo (while the whole of it is shown and no local edit is picked) to go on to the next, or tap the counter on the photo and pick one in the strip that comes down over its edge. Each keeps its own
    undo until the editor is closed. The next photo is opened ahead while the phone is cool and has memory to spare.
  - **Look**: the photo with every film, look and black and white stock of the camera on small cards. Tap one to use it; the ruler sets its strength
    (0-100, double tap = 100, or the strength it was shot with). What you turned by hand stays turned as far, and a white balance set by hand stays. **As shot** gives back
    the photo to the last digit. On a JPEG or HEIC, which has its look in the picture already, a film comes on top of that.
  - **Effects ›**, right of the strength in Look, has every effect with its number, or **Off**; the eye at the row's end switches the picked one off and on again with its value, and one the photo
    never had starts where it shows. **Grain** (0-100; with a film stock on, the stock's own grain from 0 to 200, where 100 is the stock as it is), **Bloom** and **Halation** (0-100),
    **Frame** (a film frame or the date, made the way the camera's settings say), **Light leak** (0-100; **Another** gives a new random one) and **Tone**.
    - Bloom is the soft, neutral haze of a lens; Halation is the tight red-orange glow of a film's base around lamps and signs. It works with any film or none, on RAW and JPEG, and leaves grey
      things, skies and blue lights almost alone; in black and white it is grey. A film stock's own slight halation stays under it. Another film keeps how far you turned the grain.
    - **Tone** is the last step, over the look, levels and the other effects: Exposure (±2 EV, black and white stay in place), Contrast, Warmth, Saturation and a **Curve** of its own.
    - What the photo was taken with is there and on. An effect that is **In photo** already, in a JPEG's pixels, can't be added a second time.
    - Effects are copied, pasted and saved in presets as one part. A pasted frame or date says what is known of the photo it is put on.
  - **Sharpening, Noise and Color noise** are 0-100 as they are, from what the camera measured. **Local contrast** goes from −100 to 100.
  - **White balance dropper** (More, then **White balance**; Warmth and Tint stand in the row meanwhile, the pipette beside them puts it away): tap something grey or white, and it sets the temperature and tint. Or hold and move the finger: a loupe shows the place under it, the photo
    changes at once, and letting go keeps it as one undo step. Blown out or black places aren't taken, and the dropper stays on. Two fingers zoom meanwhile.
  - **Retouch** has three parts on a switch on the photo (out of the way while you heal zoomed in; double tap brings it back), and looks for faces only when it is opened; the picture stays as it is until a value is turned.
    - **Skin**: Amount, Blemishes, Skin even, Redness, Under-eyes, Lines and Shine. **Eyes & teeth**: Eye whites, Iris light, Iris color, Sharpness and
      Teeth. **Auto** in each sets a light, natural retouch. At 100 a value is plain to see, 50 looks natural; pores, dark moles and the light on the face stay. A beard is left alone: only
      the skin around it is retouched. The faces are made ready as soon as the tab opens (**Getting the face ready…**), so the first value shows at once.
    - Every face has values of its own. The row over the photo has **All** and each face; a dot marks a face that differs, **Mixed** a value that isn't the same
      for everybody. Tap a face in the photo to pick it and tap it again to look closer. A face that was missed: **+**, then tap it.
      The **eye** over the photo's lower right corner tints the skin the retouch works on and outlines the face; the eyes and lips, which are left out, are dashed.
    - **Heal**: tap a spot or paint over it. **Heal** blends in a clean place nearby, **Clone** copies it as it is; drag the source's ring to take it from elsewhere. The Size you choose is kept for the next photos until the app is closed.
      Size, Feather and Opacity are on the ruler, the bin takes the selected spot away. It works on any photo; where no face is found, the tab opens it by itself.
    - Holding the photo shows it without the retouch too, and **Revert to original** removes it all. **Copy edits** takes the selected face's values for everybody in the
      other photo; healed spots only when **Healing spots** is ticked in Choose parts.
    - Eye sharpness is worked out on the editor's 2048 px copy, so on a face that is small in the photo it does little.
  - **Crop**: drag the frame's corners, edges or inside; **Aspect** (Free, Original, 1:1, 5:4, 4:3, 3:2, 16:9, standing or lying), **Rotate** (a quarter turn), **Flip**,
    **Straighten** (±45°, steps of 0.1°), **Vertical** and **Horizontal** for tilted lines. The tab shows the whole picture, the others the cut one. Swiping to the next photo and zoom are off in it.
  - **Held sideways** the photo takes the whole height, with undo, export and ⋯ at the left; what is edited, the values in a list, the ruler, the layers button, the pills and **↺** at the right, beside the tabs. **‹** stands at the top of the column. There is no More: the list of Adjust goes on under **More light**, **Color** and **Detail**.
  - **Copy edits** (⋯, in the editor and the viewer) takes the look, effects, light, levels and curves, colour, detail, the retouch and the local edits (not the crop or healed spots). In the editor, **Choose parts** on the card after a paste lets you paste only some of it, or the crop too; the next photos get the same. In the viewer, **Copy some edits…** lets you choose and remembers it. **Paste edits** shows up
    on the next photo, in ⋯, and in the grid after **Select**, for several photos at once, with one **Undo paste** for all of them. A paste replaces the
    copied values and nothing else. Values are as far from each photo's own shot as on the first one; a changed RAW white balance goes over as it is. A JPEG
    keeps its own white balance, a black and white photo stays without colour. The grid and the strip mark edited photos.
  - **Matched**: the camera meters every frame anew, so a paste also evens the photos out with the one the edits came from, in exposure and (RAW) white
    balance, if those were copied. The card on the photo says by how much, and its switch **Match exposure** goes back to the plain paste. In the grid, **Matched: On** beside
    **Undo paste** lists what each photo got and has a switch for each of the two. The choice is remembered. A photo of another scene (day and night) is
    left as pasted.
  - **Presets…** (⋯) come over the tab that is open. **Save new** keeps the edits of a photo, its film too, under a name; you tick what goes in (never the crop). Tap a preset to put it
    on, hold it to rename or delete it (the iPhone asks before it deletes). White balance is kept as a shift from the photo's own, so that a preset suits any light. **Presets** in the grid's
    **Select** puts one on several photos, with one **Undo preset**.
  - **Lost light and shadows**: tap the histogram (**Show histogram** in ⋯). Blown areas turn red, crushed ones blue, until you tap it again. With a film that means the white of its
    paper and its deepest black, which are not quite the white and black of the screen.
  - **Originals in iCloud** are downloaded when the photo is opened, with the progress shown; other photos can be opened meanwhile. Without a connection the
    editor says so and goes on by itself once there is one. A photo opened before may open without its original; 100%, Share and Save copy then still need it.
    A photo deleted in Photos while it is open keeps its edits, for when it is recovered.
  - The ruler works while a photo is still being opened; the values land on it when it is there. Only a RAW without a record of its shot has to open first.
  - **Export** is one sheet everywhere: at the top of the editor, under the photo in the gallery, and for several with **Select**. It opens with the settings used
    last, and nothing is saved before you say so there. JPEG, HEIC (both with a quality in %), PNG or TIFF (16-bit), all with the photo's EXIF; the whole size or
    3000, 2048 or 1280 pixels on the long side; Display P3 or sRGB. **Include location** is there when a photo has a place and off until you turn it on: the copy
    then says nothing of where it was taken. **File size** is worked out from part of the photo with the real encoder, usually within a few percent (HEIC of a very
    large photo about 10%); for several photos it is their sum.
  - **Save to Photos** saves finished copies, **Share** gives them to another app. The same photo with the same edits and settings isn't saved twice. A JPEG or HEIC
    without edits is copied as it is when that is what the settings ask for (same format, whole size, quality 90 or more); only the place is wiped from it.
    Videos among the chosen go along with **Share**, as they are; without **Include location** the place is wiped from the copy too, with nothing encoded again. A video whose
    place can't be taken out (one that records it all along, as some action cameras do) isn't shared then, and a message says so.
  - **RAW + edits**, the last format, gives the RAW files with an XMP file of the edits beside each, which RawBoy on a computer opens: **Save to Files** or **Share**.
    Photos without a RAW are left out, and the sheet says how many.
  - The sheet then shows **Exporting 2 of 4** with **Stop**, which acts at once and keeps the photos already exported. Pulled down it becomes a small card, and you go on
    in the gallery. Saving to Photos works while the gallery is open, and goes on from the same photo after the app was left or ended.
  - Held sideways the sheet is a card in the middle of the screen, with the settings at the left and the size and buttons at the right.
    **Open Photos** is in the viewer's ⋯.
  - **Saved as you go**, at every finger-up, in the app's own storage; the original in Photos is never changed. If the system ends the app, the editor
    comes back to the same photo and value within ten minutes; later the camera comes first. Edits of a deleted photo are kept for 30 days.
  - **Revert to original** (⋯, in the editor and the gallery) goes back to the look the photo was shot with, whatever the camera is set to now, and can
    be undone. The camera records that look when it saves a RAW; an older RAW opens with the default look, once and for all.
    A copy of the record is in the DNG itself (one private tag; the raw data stays as it was, and no place is in it), for when the app's own is
    gone: the app installed again, a new phone.
  - The editor opens over the gallery: the photo moves into its place while the controls change around it, and back on closing (with Reduce Motion it only fades).
  - The gallery shows the edited picture, marks it **Edited** and shares it at full size with its EXIF; **Share RAW** (⋯) gives the untouched DNG.
    A RAW shot with a date stamp or film frame has it in the editor and in its copies, as in the camera's JPEG (RAWs from before 2026-12-25 don't);
    Crop shows the photo without it.
  - **What a JPEG has already**: new JPEG and HEIC files list the effects in their pixels (look, grain, bloom, halation, leak, frame, date) in the EXIF
    comment (`RawBoy effects: …`), and the editor reads it. A pair's JPEG without the list goes by its RAW's record; of any other photo nothing is known.
  - The photo stands still whichever tool is open: only the panel under it changes.
  - The camera stops at once while the editor is open.
- **Wide colour** (iOS, 2026-12-24): new photos are developed, shown and saved in **Display P3** (viewfinder, JPEG, editor), so strong reds, oranges
  and greens that sRGB cut off reach the file; colours inside sRGB and B&W stay as they were. LUT looks get back the colour they lost to sRGB. Every
  photo carries a mark (`wideColor` in the capture record and the edits): photos and edits from before keep the look they had. The preview inside a
  DNG, video and timelapse stay sRGB. The viewfinder still gets sRGB frames from the camera, so the strongest colours show fully only in the photo.
  The film stocks' print tables for P3 (`ios/luts/spektrafilm_p3`) are used for new photos (`CaptureRecipe.wideFilmDefault`):
  strong colours are richer and ordinary ones shift a little; each photo remembers which tables it was made with.
- **Share over Wi-Fi** (Android, 2026-12-20): in the gallery grid, **Select**, tick photos, RAWs or videos and tap **Wi-Fi**. A screen shows a QR code and a short address (`http://192.168.x.x:8765/abcd`); scan it with another phone or open it on a PC on the same Wi-Fi (or the phone's hotspot) to get a page that lists the chosen items with a download link per file, a `.zip` per item and one for all (the same read-only server as RawBoy Video's Send to PC: `engine/.../share/`, `share/WifiShareSession.kt`). A photo with its RAW is one item. Files are read from where they are: nothing is copied, moved or deleted. The screen stays awake and a foreground service keeps it fast; sharing stops when you leave the screen or after 10 minutes without use. Plain HTTP on the local network: the 4-character code in the address is the access control, so use a network you trust. Adds the Internet permission (a local server needs it; the camera still makes no outgoing connections). iOS has AirDrop, so no port.
- **Merge 8 frames** (the burst button in the top bar, or Settings; **Auto** by default): each shot without flash takes 8 raw frames in a quick burst and
  merges them into one DNG before developing, as the phone's HDR+ does for its own JPEGs: each frame is aligned to the
  first (tile by tile, so hand shake is followed) and averaged in where it matches; where something moved, the first
  frame is kept, so moving things don't ghost. Noise drops by about 3× where nothing moves, so the develop picks
  less denoise and keeps more detail. Along the edges, which hand shake takes out of view in some frames, and where something
  moved, fewer frames go in; those parts get extra noise reduction so they don't stand out as a noisier border. Hold still while the burst runs. The frames are merged while the burst is
  still coming in, so the DNG follows soon after the last frame; the JPEG comes out about as fast as from one frame
  (less denoise work). It needs ~200 MB of memory at its peak, so Android may close other apps to make room. The
  shutter greys out ("Merging frames…") until the merged DNG is written, so bursts never overlap. A thin amber line along the top of the viewfinder fills as the burst's frames arrive and merge (Android). **Settings › Photo › Continuous RAW ring buffer** (off by default, Android, phones that stream raw, 6 GB or more of RAM) keeps recent raw frames so the shutter merges the frames from just before the press (zero shutter lag, ~200 MB more RAM); the same line shows while it merges.
  **iPhone, shaky hands** (Bayer bursts, auto exposure): the gyroscope's rate just before the shutter shortens the frames and adds more of them at the same total light (up to 2x frames, at most 12), the steadiest of the first frames (by sharpness and by the gyroscope's smear estimate) becomes the reference, and a later frame smeared far more than the reference is left out (always keeping 3). Nothing to set; the log line `bayerBurst motion` shows what it did.
  The button cycles **On → Auto → Off**. **Auto** (small "A") merges only in low light; the icon is coloured when the
  next shot will merge and gray when it won't (On is always coloured, Off always gray).
  On **iOS**, **Settings › Photo › Burst merge** (**Off** / **Auto** / **On**, **Auto** by default with **ProRAW** as the default base; flash off) works with either **ProRAW** or **Bayer RAW** as the base format: **Auto** automatically switches to a Bayer RAW burst merge in low light (the same three `LowLight` tiers as Android, below: 4 frames in dim light, **Burst frames** in the dark, following live exposure including manual ISO/shutter) and shoots the selected base RAW format in good light; **On** always merges Bayer RAW frames. Merging captures 12 MP Bayer RAW (so 48 MP ProRAW zoom crop is bypassed while merging) through the same C++ `burst_merge` engine and writes a 16-bit CFA DNG (`MergedDngWriter`), with a radial shutter progress ring. The **Burst merge button** beside the flash (in landscape between flash and RAW) steps the same setting **On → Auto → Off**: a white layers icon with a small **A** on Auto, struck through when Off (neither while **Night** is on, which merges whatever the button says). A note over the picture names the choice for two seconds, with the number of frames or why the next photo merges none (enough light, flash on, a lens without Bayer RAW). While frames stack, the icon's bottom sheet springs up onto the middle one, the top sheet down onto both, the pile holds and springs open again, in an even rhythm, with the count (**8/10**) beside the icon until the merge ends (**LONG** shows the same, with the time passed under the count; with Reduce Motion the icon stays still). A red number counts photos that Photos refused: press and hold for **Retry**. Its place also shows **Retry** for unsaved photos where the button is hidden, and in video the recording timer; a photo being saved shows on the gallery button, not here. It is hidden in video, **LONG** and **Double exposure**. The shutter's amber badge shows how long the merged frames take together (their shutter times, at least 1/30 s a frame, highlight-bracket or DR frames included), then counts down while they are taken; a single photo has no badge. **Hold still: merging N frames** shows above the lenses for 2.5 s only when the phone is really shaking for over a second (not a normal hand-held sway or a steady pan), with no other notice up and the manual panel closed: at most once a minute and three times per launch, and not again after a tap on it. Tapping the shutter again mid-burst (or reaching critical heat) stops after the current bracket chunk (typically 3–4 frames) and saves all frames captured so far.
  - *Low-light criteria (Auto), for tuning* (`LowLight` in `CameraSettings.kt`): the measure is the preview's
    `ISO × exposure time (s) × post-raw boost`, the light the camera's auto exposure needs (higher = darker). Rough scale:
    sunny day ≈ 0.1, bright indoors ≈ 3, dim indoors ≈ 10–20, dark indoors / night 24–60+. **Auto** selects
    across three tiers (`LowLight.Level`) with Schmitt-trigger hysteresis at both edges: good light (`NONE`, 1 frame)
    switches to moderate low light (`MODERATE`, 4 frames) at **≥ 6** (`ENTER_PRODUCT`, e.g. ISO 400 at 1/60 s) and back
    below **4** (`EXIT_PRODUCT`); moderate low light switches to deep low light (`DEEP`, up to `Burst frames` / 8 frames)
    at **≥ 24** (`ENTER_DEEP_PRODUCT`, e.g. ISO 800 at 1/30 s) and back below **16** (`EXIT_DEEP_PRODUCT`). The shutter
    badge (`CaptureDuration`) shows the real capture time in seconds (`frames × shutter speed`) only when the shot merges 4 or 8
    frames (amber, with the amber ring), counting down while shooting; a single frame keeps a plain shutter. Values are first guesses: compare with the
    `shutter …` logcat line (preview ISO, exposure, boost, `light=…`) in real scenes and adjust.
- **JPEG:** encoded with Google's **jpegli** from 16-bit pixels, full-resolution colour (4:4:4), quality 95 by
  default (Settings: 70–100). jpegli's adaptive quantisation gives fewer artefacts per byte than libjpeg.
- **HDR gain map** (Android, **Settings → HDR gain map**, off by default): saves the JPEG as an **Ultra HDR JPEG**. The picture itself is unchanged; a small second image (the gain map) tells HDR screens to show highlights brighter, up to 1.5 stops, easing smoothly from 60% to 100% of the look's white with a gentle spatial blur (scaled by the active film stock or LUT's white level so dimmed film whites still lift without blowing out midtones). Apps that don't know gain maps show the normal photo. The gain map is worked out from the finished picture, so it makes the highlights brighter on an HDR screen but doesn't bring back detail the picture already lost; a photo with nothing bright stays an ordinary JPEG. (`kKnee`, `kWhite`, `kHeadroomEv` in `ultrahdr.h`).
- In **B&W** mode (also with Film on) the random light leak goes grey with the picture.
- **Random light leak** (Android and iOS, **Settings → Random light leak**, on the iPhone under **Photo → Effects**; off by default): adds one random procedural film leak to saved JPEGs: an edge burn, blob, sprocket holes, rebate glow, flare or start of roll, with random colours and placement. **Frequency** (1/5, 2/5, 3/5, 4/5 or 5/5, default 5/5) picks how many shots in each 5-photo sequence get a leak at randomly shuffled positions, so lower frequencies stay unpredictable. **Short-side sprockets** (off by default) also allows sprocket holes on the short edges. The DNG is untouched and the viewfinder doesn't show it; on the iPhone a **Pure RAW** shot remembers its leak (and its frame, date and photo shape) for the editor. iOS draws the same leaks (`FilmLeaks.randomForCamera`) and the same shuffled 5-photo sequence (`LightLeakSequence`).
- **FX button** (iPhone, photo mode, **Settings → Photo → Effects → Effects button on main screen**, on by default): a grey **FX** button on the other side of the shutter from the film and B&W buttons, with three dots under it (extreme halation, light leak and frame), each shown only while that effect is on. It opens a panel in the stock tray's place (opening one closes the other; the shutter keeps working; **Done** or a second tap closes it): **Light leak** on/off, **How often** (Every shot, 4 of 5, 3 of 5, 2 of 5, 1 of 5), **Sprockets on short sides too**, **Extreme halation** on/off, and **Frame** chips (Date stamp, Pentax 645, Contax 645; tapping the chosen frame turns it off). While a frame is on, its name follows the stock name under the picture. Changing the light leak or extreme halation shows a note for two seconds ("Light leak: 3 of 5 shots", "Extreme halation: on"). Sideways the film and B&W buttons and the FX button become chips under the lenses (film name, B&W, "FX · Extreme halation · Light leak · Pentax 645") and the panel opens above them, covering the lenses. Video and timelapse have no FX. With the setting off the effects still apply from Settings.
- **Extreme halation** (Android and iOS, **FX → Extreme halation** and **Settings → Photo → Extreme halation** (iPhone: **Photo → Effects → Extreme halation**); off by default): adds a wide, intense CineStill-style red-orange halation glow around bright light sources (white silver-halide glow in B&W mode), over any film stock or LUT look. Shown live on the viewfinder (dropped on a hot phone while kept on the saved photo) and rendered identically on saved JPEGs/HEICs, embedded DNG previews and in the photo editor (DNG sensor data stays untouched; in the editor, **Halation** reads 100 and Reset/eye restore it). Photo-only (off in video, timelapse, Easy and Street modes).
- **FX button (Android, 2026-12-19)**: the same panel, upright as a grey **FX** button right of the shutter (mirroring B&W on the left; white dots for extreme halation, the leak, the frame and portrait blur, each only while on), sideways beside the Film and B&W buttons. It opens over the bottom of the picture like the stock tray (one panel at a time; the zoom pills hide meanwhile): **Portrait blur** switch (experimental; not on phones under 6 GB), **Extreme halation** switch, **Light leak** switch, **How often** (Every shot, 4 of 5 … 1 of 5; dimmed while the leak is off), **Sprockets on short sides too**, and **Frame** chips (Date stamp, Pentax 645, Contax 645; tapping the chosen one turns frames off); since 2026-12-25 also **Photo shape** and, while it is switched on under Experimental, the **Self-timer**. While a frame is on, its name follows the stock name under the picture. No two-second note and no setting to hide the button yet. The full-mode top bar no longer has a Frames button (Easy mode keeps it). Video has no FX.
- **RAW:** the **RAW** button in the top bar saves RAW DNG only by default (white, with an embedded processed JPEG
  preview), or JPEG only (struck through); the same setting as in Settings (where **Also save JPEG** and **Embedded
  preview** / **Pure RAW** live).
- **Saving settings on the iPhone** (design page 46): **Settings › Saving** holds only where and what is kept: **Save to**;
  **What to keep** (**Photo** / **RAW** / **Photo + RAW**) and **RAW** (a page with the format, compression and embedded
  preview, open with RAW off too); HEIC instead of JPEG, quality, smaller photos; geotag. **Burst merge** (mode, frames,
  highlight bracket), **Range (DR)** (DR curve, local tone) and **Night hint** are under **Settings › Photo › Shooting**.
- **Compress RAW (JPEG XL), iPhone** (**Settings › Saving › RAW › Compress (JPEG XL)**; off by default): a photo's DNG is
  re-saved as DNG 1.7 with lossy JPEG XL, at full size, both Bayer RAW and 12 MP ProRAW. The loss is slight and some apps
  can't open such files. The top bar then reads **RAW JXL** (only when the next shot will really be compressed); touch and
  hold the button for **RAW** / **RAW · JXL**, a tap still only turns RAW on and off. Single shots, merged
  shots (Burst merge, Night, highlight recovery), long and double exposures and RAW alone with the embedded preview off are
  all compressed, and so is a RAW or ProRAW timelapse kept on the iPhone, after the series (below). **48 MP ProRAW, SSD
  timelapses and the front camera's RAW timelapses aren't yet.** The smaller file is written whole, read back and decoded once
  before the original goes; a compression that fails leaves the DNG uncompressed. The compressed file keeps the noise below black and notes where
  the original clips, so the editor opens it as it would the original (checked on a computer with files made from one
  iPhone Bayer raw; a flat bright wall can differ, where the uncompressed file's own clip detection takes it for clipped).
  Only files with that note are opened so. **RawBoy, Auto and RawBoy Desktop** don't use the note: a compressed Bayer raw has the
  original's level there (within 0.05 EV in the middle of the one test shot), a slightly different as-shot white, and its blown
  highlights, which look pinkish there uncompressed too (the sensor clips below the file's white level), can be pinker. Compressed ProRAW
  opens there as the original did (within 0.05 EV).
- **Language** (**Settings → General → Interface language**): *Phone* (default) follows the phone's language, *English* and *Українська* (Ukrainian) override it, and the screen changes at once. The viewfinder, Settings, the help sheet, accessibility labels and messages are translated; look and film stock names, QR code contents and the device report stay as they are. Code: the text in the source stays English and goes through `tr("…")` (`i18n/Strings.kt`); `i18n/StringsUk.kt` maps each English string to Ukrainian, `%s` marking values; a string with no entry shows in English, so a new feature needs its Ukrainian line added there.
  iOS: `ios/Camera/i18n/Strings.swift` + `StringsUk.swift` (the same keys; Android's table plus the iPhone's own lines), `tools/ios_camera_strings/check.mjs` checks the table against the `tr(…)` calls and Help text, `StringsTests` the rest; the permission prompts follow the phone's language (`Camera/uk.lproj/InfoPlist.strings`). A new iOS string needs its Ukrainian line there.
- **Settings:** JPEG quality; **Look strength** (0-100, how much of the look the photo gets; it used to be a slider under the look menu); **Keep raw (DNG)** (off by default: only the JPEG is saved; when on, saves **RAW only** into `Pictures/<Folder>/RAW` on Android / `Photos › RawBoy Camera RAW` on iOS, with **Also save JPEG** off by default to save a standalone JPEG alongside each DNG (on iOS the two are **one Photos asset**, in both albums: the JPEG is the picture Photos shows and the DNG its RAW alternate, as the system camera keeps RAW+JPEG, so the film look survives Edit → Cancel and Revert, and Edit › Use RAW as Original reaches the DNG; a pair Photos refuses is saved as two assets as before), and **Embedded preview** writing a developed JPEG preview into the DNG via the Adobe DNG SDK — **3000 px** at quality 85 by default, optional **12 MP** (4000 px cap) at quality 85, or **Pure RAW** with no embedded preview, bypassing decode and GPU develop when JPEG is off); **Lossy JPEG XL DNG** (Android, shown while the DNG
  is kept; off by default: re-saves the DNG as a DNG 1.7.1 with lossy JPEG XL in the same pass as the embedded preview, preserving any `RBDP` depth trailer;
  with **Compress while charging** (under it, on by default) the re-save waits until the phone is on a charger
  (`DngCompressQueue` + `DngCompressJob`, a JobScheduler job needing charging and battery not low, kept over a restart):
  the DNG is saved uncompressed with its preview at once and compressed later. The re-save, a second full demosaic plus
  a JPEG XL encode, used to keep the phone awake in the pocket after every stop. When it runs at once it uses the little
  cores only while the camera is on screen, the big ones otherwise, so it finishes sooner);
  lossy JPEG XL compression, visually lossless and about a quarter of the size; it stays uncompressed if that fails); **Smaller photos**
  (on by default: 3000 px on the long side, area-downscaled from the full-resolution develop, with the grain sized to
  the smaller photo and a light sharpening after the downscale; off saves full resolution, unsharpened); **50 MP / 48 MP**
  (shown when a lens offers a maximum-resolution raw stream of the same field of view, such as 50 MP `RAW10` on the Pixel 9 Pro's main `W` lens: writes a 16-bit Bayer DNG via `MaxResDngWriter` — remosaicing 4×4 Quad-Bayer streams into standard 2×2 Bayer — and develops the JPEG from it, while keeping normal resolution on virtual crop lenses; frame merging is off on full-resolution lenses); **Merge 8 frames** (see above); **Shutter sound** (off by default: a click on each
  shot; where the law requires it, such as Japan and Korea, Android or iOS reports so and it is always on and greyed out,
  as it is on iPhones before iOS 18);
  **Geotag** (off by default; see below); **Frames** (off by default, also picked from the **FX** panel by the shutter, or in Easy mode toggled from the top-bar Frames button, which restores the last enabled frame or **Pentax 645** by default: a submenu offering either **Date stamp** — imprints today's date in the bottom-right corner of the JPEG in `DD MM 'YY` by default, or `'YY MM DD` / `MM DD 'YY`, drawn like a quartz film data back with chamfered 7-segment LED light — or **Pentax 645** (with **Color** and **Auto colour**, off by default, then **Complementary** or **Matching**: the imprint takes the opposite of, or the same hue as, each photo's main colour, any hue, read from the developed picture, with **Color** as the fallback for pictures with no clear colour; B&W stays neutral) — frames the photo with a dark film-base rebate that covers its edges (the picture keeps its size, 4:3 stays 4:3; nothing is added around it, and the photo isn't scaled) with convexly rounded black stripe ends and 5×7 dot-matrix LED shoot info always along the shorter side of the photo: today's 1-based frame number (`#1`), mode `FILM` / `LOOK` / `BW`, shutter speed, aperture, exposure compensation EV, metering icon — larger multi-pattern frame when auto-metered, smaller spot icon when tap-metered — lens focal length (`24mm`), ISO (`ISO400`), and separate **Date** (`DD MM 'YY`, `'YY MM DD`, `MM DD 'YY`, or `jan 26`) and **Time** (`24h` or `12h (am/pm)`), with an option to **Flip info upside down** 180° (the Contax 645 frame counter stays upright) and drag-and-drop reordering of items under **Shoot info**; in B&W mode both Date stamp and Pentax 645 render in neutral black and white); **Grain** (on by default; off removes the look's grain, Film's included, from the viewfinder and photos); **QR codes** (on by default; see above); **Track subject after tap** (off by
  default; see above);
  **Remember camera & settings** (off by default on Android; **on by default on the iPhone** since 2026-12-13, switched on once for everyone by that update: each start uses the
  back W lens, Yellow Portrait 400, no B&W, no light leak, no frame and default sliders when off; on keeps lens, side, look, sliders, B&W with its stock and filter, the light leak on/off and the frame. The light leak's frequency, short-side sprockets and the effects button are kept either way; on Android the B&W
  button, its stock and filter are kept either way); **Reset settings to defaults** (returns photo, capture, video, viewfinder, experimental, look and camera choices to their defaults after confirmation, keeping learned camera calibration; on iPhone manual ISO, shutter, white balance and the locks go back to auto and Tripod off). Below it, before the credits, the **phone profile** (see below). Opening Settings pauses live viewfinder rendering and per-frame analysis/readbacks until Settings is closed (an active video recording keeps encoding without interruption).
- **Geotag:** with it on, each JPEG and DNG gets the GPS tags of where it was taken: latitude, longitude, altitude
  above sea level and the fix's UTC date and time. Location access is asked for only when you turn it on (approximate
  location is enough on Android too, just less exact); without it the switch stays off. The position comes from the
  phone's location service while the camera is open (Android: the fused provider, else GPS and network, no Google
  Play services; iOS: Core Location) and is stopped as soon as the camera leaves the screen. A shot gets the latest
  fix up to 10 minutes old, so a photo taken before the first fix (or with location off in the system) has no GPS.
  Android's DngCreator writes no altitude, so the camera appends a complete GPS IFD to the DNG and points IFD0 at it
  (`DngGps`); Android 14+ converts the fix's height above the ellipsoid to height above sea level. The GPS tags
  carry on through RawBoy and Auto exports of the DNG (JPEG and TIFF, all platforms).
- **How the viewfinder matches the final:** the camera's preview stream is asked for the plain sRGB tone curve, so
  the viewfinder can turn it back into linear light and run the same develop shader on it. The auto develop is
  worked out from a 512 px copy of the live frame about three times a second (faces from the camera's face detection
  steer exposure as skin does in Auto). After every shot the viewfinder's exposure is calibrated against the raw,
  so it converges on the final over a few shots (separately per lens). Skin retouch and the ISO-based
  denoise/sharpening appear only in the final.
- **Noise:** a phone sensor is noisier than the camera raws Auto's noise settings were tuned on, so Camera picks
  denoise and sharpening as for 4× the shot's ISO (2 stops): base ISO stays clean, ISO 400 gets Denoise 20,
  ISO 1600 gets 45, ISO 6400 and up 65. Looks outside Film mode (LUT looks, Natural) have no film grain to hide shadow noise, so they get at least Denoise 12 and Color denoise 70, which reaches the coarse colour stage (Experimental looks such as Redscale: 22 and 70).
- **Phone profile** (Android): some of the camera's numbers and workarounds belong to one chip or phone maker
  (the preview's colour path and the raw's extra black were measured on a Pixel 9 Pro's Tensor chip; Samsung phones add
  a punchier look to saved photos). At start the camera reads the phone's chip maker (`Build.SOC_MANUFACTURER`, on
  Android 10-11 `Build.HARDWARE`), manufacturer and model and builds its profile from layers: neutral, then the chip
  maker's, the phone maker's and the model's, where they exist. The end of Settings shows the result, e.g. *Phone
  profile: Google Tensor* or *Phone profile: neutral (this phone hasn't been tested)*, with the chip and model it
  detected; logcat has the same and every value under the tag `RawBoyPlatform`. Today there are layers for Google
  Tensor, Qualcomm Snapdragon, Samsung and OnePlus; other phones get the neutral profile, which takes the preview as
  plain sRGB and adds no extra black. Snapdragon phones (older Pixels included) develop photos at normal GPU priority:
  on a phone hot from long shooting, the low priority the Pixel uses let the viewfinder starve the develop (a photo
  without Film took minutes instead of ~3 s on the OnePlus 11); Samsung phones keep the low priority. OnePlus phones ask for the preview's sRGB curve at evenly spaced
  points (the OnePlus 11 reads the points that way, whatever their spacing: with the points packed near black, as other
  phones get them, its viewfinder came out about twice as contrasty and saturated as the photo), and list their
  stand-alone cameras rather than the logical camera that also covers them (RAW through the logical camera froze the
  preview). On OnePlus phones the viewfinder also takes the preview as being as bright as the photo's raw, with the
  camera's white balance in it, so its learned brightness stays near 1 in any light and needs no raw metering before
  the first photo; it shows the shadow lift backlit photos get (their preview has no local lift of its own), and it
  reads the curve's darkest step as the straight line the camera draws there. OnePlus photos are decoded with the
  DNG's exact black level (the decoder used to drop its fraction, up to 0.8 of a raw level at high ISO) and keep the
  noise below black instead of clipping it, so the deepest shadows of night shots stay neutral instead of turning
  magenta. The OnePlus 11's model layer brings the ultrawide's paler preview up to its photos' saturation, corrects its
  main and ultrawide cameras' black at high ISO (measured on the sensors) and denoises its selfie camera as the noisier
  sensor it is (*Phone profile: Qualcomm + OnePlus + OnePlus 11*). Debug builds can take the phone for another chip (*Take the phone
  for*, from the next start); calibration learned under such a profile is kept apart from the phone's own.
  How profiles are built, what each value does and how to add a phone: [Camera phone profiles](camera-platforms.md).
- **Phones:** tuned on the **Pixel 9 Pro** (Google Tensor; other Tensor Pixels get the same values) and measured on
  the **OnePlus 11** (all its features checked, with the limits below). **Samsung** phones keep exactly what they did
  before phones were told apart (the Pixel's preview colour path and extra black plus the +25 look), unchecked since;
  the **Galaxy Z Fold7** has a layer of its own from a first tuning zip (even-point preview curve, no +25 look, own calibration; unconfirmed on the phone). So does the **Nothing Phone (1)** (even-point preview curve, own calibration; unconfirmed on the phone). So does the **Pixel 2** (even-point preview curve, own calibration, normal develop priority; unconfirmed on the phone). On short 16:9 screens such as the Pixel 2's, the top buttons and the stock name lie over the viewfinder (on a dark band), which then takes nearly the full width.
  Every other phone, the other Pixels before the Pixel 6 included, gets the neutral profile (Snapdragon phones also the normal
  develop priority): photos, video and the viewfinder work wherever the camera offers RAW, but the viewfinder may differ
  from the photo until each lens has learned its calibration over a few shots, and nobody has checked those phones.
- **Known limits on the OnePlus 11:** no telephoto (it is a system-only camera) and no full-resolution RAW (binned only,
  so the 50 MP switch doesn't show); flash on a near, light subject comes out brighter than the scene without flash
  (+2.4 to +2.8 EV at about 1 m, no clipped highlights); Brightness in the dark is accurate to about ±0.4 EV; the
  viewfinder is 10-15% less saturated than the photo at ISO 6400; single ultrawide frames at ISO 6400 have slightly
  red deep shadows (merged shots don't); videos don't get the backlight shadow lift photos and the viewfinder get.
- **Share device report** (Android; Settings, under the phone profile): gathers what a profile for a new phone is made
  from into a plain text file and opens the system share sheet; nothing is sent unless you send it. It lists the phone
  as detected and the profile's layers and values; every camera and physical lens (support level, capabilities, RAW
  and preview sizes, tone map modes and curve points, ISO, exposure, frame rate and boost ranges, exposure
  compensation step, flash, OIS, stabilization, lens shading map, focus calibration, session keys); which lenses the
  camera lists as UW / W / T and why it passes over the others; the GPU (`GL_RENDERER`, the extensions the camera uses,
  the EGL window configs and how many are recordable); the H.264 and HEVC encoders with their input colour formats; the
  video probe's result (the way video is recorded on this phone, see Video); and the calibration learned per lens. One `key: value` per line in a fixed order, numbers written the same in every
  language, so two phones' reports compare line by line. It holds no serial numbers, accounts, locations, file names or
  photos.
- **Collect tuning data** (Android; Settings, under Share device report): for the next 10 shots, keeps a 512 px copy of
  what the viewfinder showed at the shutter and of the photo's raw (linear, no metadata), with the numbers behind each
  (lens, exposure, the preview's colour and white balance) and the camera's own log lines. Take photos as usual: indoors
  and outdoors, every lens and the selfie camera. **Share tuning data** zips them with the device report and opens the
  share sheet (email, Drive, a GitHub issue); **Delete** removes them, **Stop collecting** stops early. Nothing leaves
  the phone until you share it, and the camera has no network access. The file holds no full-size photos, locations or
  sound; the log may show the photos' file names. This is how a phone is tuned without having it in hand
  ([phone profiles](camera-platforms.md#adding-a-phone)).
- **Collect tuning data** (iOS; Settings › About › Tuning, for TestFlight testers on iPhones nobody here has): the same for the
  next 10 shots, plus a 256 px full-resolution crop from the middle of each raw and a `<n>-shot.txt` (ISO, shutter speed,
  measured noise, the denoise it got, decode / analysis / develop timings, the viewfinder's GPU time). Testers are asked
  for a few ordinary scenes on each lens, **two dark frames** (a finger over the lens) and **two grey frames** (a plain,
  evenly lit wall). **Share tuning data** zips them with a device report (model identifier such as `iPhone12,1`, iOS,
  memory, GPU, every camera's formats with their ISO and shutter ranges, the raw formats the lens offers, and the preview
  and noise scales learned on the phone) and the camera's own log lines. `tools/camera_fit/fit.py` reads the zip as it
  reads Android's.
- **Only what the look uses** (Android): the viewfinder and developed video run a version of the develop shader without the effects
  that are off (`gl/LiveShader.kt`; numbers in `docs/raw-video.md` 6n). A look that needs a version not made yet
  appears when it is ready, once per version and app update; until then the last look stays on the screen. Photos use the
  whole shader; the picture is the same. What changes slowly over the picture, or not at all, isn't worked out for every pixel either:
  bloom and film halation are gathered once a frame on the 512 px copy (`gl/BloomPrepass.kt`, `gl/HalationPrepass.kt`), and the photo
  viewfinder's grain, which doesn't move, is drawn once and kept (`gl/GrainField.kt`; numbers in `docs/raw-video.md` 6o).
  The iPhone does the same with Metal function constants (`metal/LiveShader.swift`, switches in `ios/shaders/gen.sh`); while a
  version is being made the whole shader draws, so a look appears at once. Its film halation is gathered once per frame too
  (`metal/HalationPrepass.swift`). Not measured on an iPhone yet. To compare, launch with `RAWBOY_WHOLE_SHADER=1` or
  `RAWBOY_HALATION_PER_PIXEL=1` and read the GPU time in the log (category `RawBoyViewfinder`).
- **Older phones** (Android and iOS): the viewfinder measures each frame's GPU time (`GL_EXT_disjoint_timer_query` on
  Android, Metal GPU timestamps on iOS); when it can't keep 30 fps it draws the develop at 75%, then 50% of the screen's
  resolution, and steps back up when there is room (`ViewfinderQuality`; logged as `viewfinder quality …` and in the fps
  line). The iPhone leaves out the viewfinder's colour denoise before that; on Android the viewfinder has none to leave out: the phone's own
  preview is denoised already, and the viewfinder from RAW takes the live colour denoise of RAW video (`docs/high-iso-denoise.md`). On Android the
  viewfinder also skips the bloom passes whenever the active look has no bloom, and the highlight-boost pass
  when it has no film halation either. Photos
  are developed as before. On iOS **Bayer RAW** (the only raw an iPhone 11 has), phones other than the iPhone 17 Pro Max
  learn their own denoise strength per lens from each shot's measured noise (`NoiseSelfTuning`: the ISO at which the ISO
  table gives that noise, over the shot's ISO); ProRAW keeps the hand-set 4x (selfie 8x). Phones fitted from a tester's
  zip start from the fitted strength (`NoiseSelfTuning.fitted`, from `tools/camera_fit/fit.py --noise`) and keep learning:
  so far the **iPhone 11 Pro** (`iPhone12,3`, and the 11 Pro Max with the same cameras): wide 16x, telephoto 24x.
  The governor ignores the viewfinder's frames while a shot develops (they wait for the photo on the same GPU), and when
  stepping back up counts only the part that grows with the resolution (the screen's develop, timed on its own).
- **Lenses without RAW** (iOS): a lens that offers no raw format at all (the iPhone 11 and 11 Pro's ultra-wide and selfie cameras) is
  left out of the lens buttons once the camera has found that out, and the camera falls back to the wide lens instead of
  failing with "this camera has no RAW". A selfie camera without RAW also hides the flip button; the first try at it
  restarts the viewfinder on the back wide lens.
- **Show cameras without RAW** (Settings, Android and iOS, off by default): lists the cameras that give no raw as well (an
  iPhone 11 Pro's ultra-wide and selfie camera; a phone's lens whose Camera2 camera lacks the RAW capability). Turning it
  on asks first, with what their photos lose; switching to such a lens shows a short "lower quality than RAW" note. They
  shoot the phone's own full-size JPEG (Android: a `JPEG` reader at the lens's largest size, quality 100, the camera's
  own tone mapping rather than the viewfinder's sRGB curve; iOS: `AVCapturePhotoSettings` with the HEVC codec where the
  output offers it, else JPEG, with the lens switched to Display P3 so saturated reds aren't clipped to sRGB; the
  viewfinder linearises P3 frames with P3 primaries, `ViewfinderRenderer.Frame.displayP3`), which is
  developed like a JPEG in Auto: the decoder takes it back to scene light (`displaySource`), and the shot gets the look,
  grain, leaks and frames but none of the raw-only extras (no ISO-table, measured or LUT-floor denoise, no backlight
  shadow lift, no phone ISP look, no scene recognition). A RAW lens of the same focal length always wins, and W stays a
  RAW lens. There is no raw to keep, so these shots always save a JPEG (Keep raw and Pure RAW don't apply). Android also
  turns off burst merging, the ZSL ring, the raw viewfinder, maximum resolution, depth, long exposure and the flash on them
  (the selfie camera keeps the screen flash); iOS keeps the iPhone's own flash. They don't calibrate the viewfinder
  (it may read a little brighter or darker than their photos). **Exposure** is set in the camera, so the phone exposes
  and tones the photo with it and keeps its highlights (adding it to the finished JPEG pushed them into the shoulder):
  iOS as AE's target bias while such a lens is on (`CameraController.setJpegExposure`; the frames carry it as
  `compensationEv`, so the live develop takes it out), Android as a manual exposure for the still (`jpegProgram`, the
  frame's time x ISO x boost x 2^EV); the develop takes what the camera gave back out of the Exposure. Their **grain** is
  half the look's (`DISPLAY_SOURCE_GRAIN` / `displaySourceGrain`): the ISP's denoise leaves texture of its own. Their
  white sky no longer glows: bloom, halation and flare count a JPEG's or HEIC's light only up to a raw's clip
  (`kDisplayScatterWhite` / `DISPLAY_SCATTER_WHITE`, 2.5 in decoded units, also for Auto and Pro on any JPEG/HEIC).
- **Save as HEIC** (Settings › Saving; off by default): the developed photo is saved as HEIC instead of JPEG, about half
  the size, 8-bit, with the same EXIF; JPEG quality becomes HEIC quality. iOS: ImageIO (`ExportFormat.heic`). Android:
  androidx HeifWriter, and the setting only shows on phones with a hardware HEIC encoder or a hardware HEVC encoder with
  constant-quality mode (`HeicSupport`, logged as `HEIC encoder:`); no HDR gain map in HEIC. The DNG's embedded preview
  stays JPEG.

## RAW + JPEG in galleries and Lightroom (Android, 2026-12-20)

The look lives in the JPEG (and in the preview inside the DNG); the DNG itself carries no look, so a gallery or
editor that develops the raw shows its own flat render.

- **Stack RAW + JPEG** (Settings › RAW, with Keep raw and Also save JPEG on; off by default): both files go into
  `Pictures/RawBoy Camera` as `IMG_….RAW-01.COVER.jpg` (or `.heic`) and `IMG_….RAW-02.ORIGINAL.dng`, the names Pixel
  Camera gives its RAW + JPEG pairs. A counter, when a name is taken, goes before the tag (`IMG_…-001.RAW-02…`) and
  the JPEG takes the DNG's stem, so the two always match. The in-app gallery pairs these and the old names. Off, the
  DNG goes to `RAW/` as before. Not yet checked on a phone: whether Google Photos stacks a third-party app's pair by
  these names and shows the JPEG in front.
- **A camera profile in the DNG for Lightroom** (experiment, not in the app): `tools/dng_profile/profile_fit.py` fits
  a DNG profile (ProfileToneCurve + an HSV ProfileLookTableData, sRGB-encoded value axis, DefaultBlackRender None) to
  a LUT look over AgX, at the shot's exposure; `profile_embed.py` writes it into a copy of a DNG. Modelled on the DNG
  SDK's reference render: colours land within ΔE2000 0.1 median, 0.3-1 at the 90th percentile and 0.3-3.5 at the
  99th with a 90 × 30 × 32 table (about 1 MB per DNG; 36 × 8 × 16 is 3-16% of colours over ΔE 2). Greys can't take
  the look's tint (a saturation scale can't colour a grey): ΔE 0 for mono looks, 2.7 for Yellow Portrait 400, 6 for
  Green Vivid Slide 50, 19 for Movie Green. Film mode (the default) isn't modelled, nor grain, bloom or halation;
  Lightroom's own process version, its ForwardMatrix colours and what Reset does are unchecked (test DNGs in the
  project files' `android-dng-profile/`).

## Photo shape (Android and iOS, 2026-12-20)

**Full** (the sensor's own shape, 4:3 on most phones), **1:1**, **4:5**, **3:2**, **16:9**, **2.39:1** or **65:24**
(panoramic). The developed JPEG/HEIC is cropped to it, centred, after any digital zoom; the shape keeps the way the phone
is held (the long side stays the long side: 16:9 held upright is 9:16, 4:5 held sideways is 5:4). The viewfinder shades
what falls outside (as video's 16:9 shade), so what you frame is what you get and the photo needs no crop later for a
square or tall post. Frames and the date stamp sit on the cropped picture; a random light leak is drawn for the cropped
shape. The DNG keeps the whole sensor. Android: chips in the **FX** panel, and
**Settings › Photo › Photo shape**; Easy mode, which has no FX, has a button beside RAW that opens the list. iOS:
**Settings › Photo shape**. Both: the manual panel's **FRAME** column, a page of shapes with the grid and level switches; the shade and
the grid follow the shape. Video has its own choice (below). On a selfie camera whose raw is wider than its preview
(Pixel 9 Pro, 1.40:1 raw, 4:3 preview) a wide shape keeps a little more width than the shade shows.

### Video shape (Android, 2027-01-02)

**16:9** (the default), **4:3**, **1:1**, **4:5**, **3:2**, **2.39:1** or **65:24**, in the manual panel's **FRAME** column or
**Settings › Video › Video shape**. Unlike a photo, the file itself is recorded in that shape, cut from the middle and
kept the way the phone is held. It stays inside 1920 × 1080 (4K: 3840 × 2160): 1440 × 1080, 1080 × 1080, 1344 × 1080,
1616 × 1080, 1920 × 800 and 1920 × 704. RAW video cuts the shape from the sensor, so 4:3 and 1:1 keep the full height;
video from the ISP cuts it from the 16:9 stream, so those lose some width. The shape can't change while recording.
**Enhanced** stabilization records 16:9, and Easy and Street modes do too. Not on iOS yet, and not yet tried on a phone.

## Settings and Help (Android, 2026-12-13)

Settings opens on a short list, as on the iPhone (design page 16): **Photo** (Look strength, Grain, Extreme halation, Random light leak,
Frames, Burst merge and Burst frames (4 or 8), Continuous RAW ring buffer), **Video**, **Viewfinder** (Viewfinder from RAW, Grid, Level, Histogram,
Zoom mode, Track subject, QR codes, Tripod), **Saving** (HEIC, quality, Smaller photos, full sensor size, HDR gain map,
Mirror selfies, RAW and its preview, Geotag), **General** (Language, Shutter sound, Stay awake on the charger, Remember
camera & settings, Cameras without RAW, Easy mode, Street mode, Opening the camera, Reset, the phone profile and device
report) and **Experimental**, then **Help** and **About** (version, credits, licences, Ko-fi). Each opens its own page
with ← back. Easy and Street modes keep their short single list.

Help (Settings › Help) is a list of six topics (design page 14): Photos, Focus and
brightness, Manual controls, Film looks, Video, RAW and flash, each a few short sentences on its own page. **All
controls** after them keeps the full description of every button and setting.

## Screen layout (iOS)

*iOS (2026-12-12).* Android (2026-12-13) has the same clean screen held upright (the stock name under the picture;
the Film and B&W buttons and Warmth or Filter in the stock tray) and the same fixed viewfinder zone. Since 2026-12-25
its buttons stand where the iPhone's do: flash and burst merge at the bar's left, the info readout in the middle, RAW and
Settings at the right; the film button, **B&W**, the shutter, **FX** (**EV** in video) and the manual controls in one row;
the last photo, **PHOTO / LONG / VIDEO** and the selfie switch under it. Portrait blur, Photo shape and
the self-timer are in **FX**. The colours mean the same on both phones: white is the chosen
one, a grey capsule the mode the camera is in, amber merging and progress, yellow a held value or the open manual
controls. Held sideways Android keeps the layout described above.

- **Top bar:** Flash at the left, RAW and Settings at the right, and the status, saving and recording messages between
  them. Help is a row of Settings, below the Photo, Video, Viewfinder, Saving and General rows (a list of six topics, each on its own page); Frames are switched in Settings only.
- **Under the picture:** the stock name (tap it for the stock tray); a film button (also the tray), **B&W** (black and white on and
  off; sideways it sits beside the film button; hidden while the tray is open or a video records), the shutter and the
  **manual controls** button; then the last photo, **PHOTO / VIDEO** (the chosen one on a capsule) and the selfie switch.
- **Stock tray:** the Film and B&W buttons, the family filters and Done, the stocks, and under them **Warmth** (with a
  reset arrow) or, in B&W, the **Filter**. It closes while a video records.
- **Manual controls:** **ISO**, **SHUTTER**, **WB**, **EV**, **FRAME** (photo shape, grid and level), and on the iPhone (photo mode) **DR** (Highlight protection: **Off**, **Auto**, **+1**, **+2** EV — Auto picks the level from the scene and stays Off unless bright areas are about to clip; underexposes the raw to protect bright highlights, lifts the developed photo back to normal brightness, and patches the saved DNG's `BaselineExposure`; Pure RAW and crash-recovered shots keep the untouched captured raw without rewriting `BaselineExposure`; auto-bypassed with flash, JPEG-only lenses, or manual ISO/shutter; **Settings › Photo › Range (DR) › DR curve**, on by default, adds a soft highlight shoulder and keeps deep shadows from being lifted, scaled by the applied level; in a merged burst the base frames keep normal exposure and two extra frames are taken under it for the highlights, when the phone has memory and is not hot; **Settings › Photo › Range (DR) › Local tone** also opens dark regions of wide scenes on DR shots) over the bottom of the picture, above them the lens
  buttons; the button closes them again, and so do a tap on the picture (which focuses there) or a second tap on the info readout (on the iPhone the same value; also a swipe down on the panel; on the iPhone the same swipe closes the film list, the FX panel and the Night and LONG rows). Tap a value (there or in the info readout) to work on it: its name and number turn yellow.
  Of the others, white is set by hand or locked and gray with a small **A** is automatic. Under the values lies the **dial**. On Android
  a row of usual values with the lock and **AUTO** at its right is under it; on the iPhone the values and the dial share one shade
  fading out sideways, with the lock at the dial's left end and **AUTO** at its right, and in video the film's name makes way for it.
- **Dial:** a full-width row of ticks under a yellow pointer that stays at the middle with the value in a yellow bubble on it. Drag it: the ticks follow the finger, with a click for every step, and fade away towards both ends.
  A double tap gives the value back to the camera. Usual values (Android), a tap jumps to one: ISO 100-3200, shutter
  1/1000-1/30, white balance 3200-6500 K, EV −2 to +2 (only those the lens reaches; the one that holds is on a plate).
  **EV** is the Exposure described above (−3 to +3 in thirds). The **lock** button beside **AUTO** holds the exposure
  where it is (**AE LOCK**, yellow while on; tap again to release it); it is off while ISO and shutter are set by hand.
  The **ISO** and **SHUTTER** dials (thirds of a stop) expose by hand: see below. **WB** shows the white balance in
  kelvin: its dial sets it (2000 to 10000 K in steps of 100), **LOCK** holds it where it is, and **LOCK** again,
  **AUTO** or a double tap releases it. A set or locked
  white balance shows as a yellow kelvin in the info readout and stays over a lens or photo/video switch; it ends when
  the app is left.
  The kelvin is RawBoy's, as in Pro; the tint stays as the automatic white balance had it. With a white set by hand the
  viewfinder keeps the colour cast it gives (the locked gains over the automatic white balance's) instead of pulling it
  towards grey, so it shows the photo's cast more closely. The camera locks the gains
  for it, so the viewfinder, the video and the raw carry the chosen white and the develop needs no correction.
- **ISO and shutter by hand** (photo mode; video below): the first drag takes over both values as the panel shows them, the other one
  stays where it was, both show as set by hand (white or, selected, yellow in the panel; yellow in the info readout) and **EV** is off (it goes back to 0). Nothing
  meters from then on: the develop keeps the exposure it had at that moment, so a picture made darker or brighter by hand
  stays so, in the viewfinder and in the photo (no backlight shadow lift and no scene recognition either, as with AE
  LOCK), and the shot doesn't calibrate the viewfinder. The viewfinder changes only as the camera applies the new ISO
  or time, a few frames after the dial moves, and never goes past the photo's brightness. On the iPhone the live
  analysis reads the ISO and time of the very frame it analyses (as the camera reported them when that frame arrived),
  not the camera's newest values, by hand and under AE alike. **AUTO** shows as a filled
  light pill while the selected value is automatic and as plain gray text otherwise. **AUTO**, a double tap on the
  dial, a second tap on the selected value's name (on WB and EV too: auto white balance, EV 0) or the info readout's
  **✕** releases both, and so do turning the flash on, leaving the app (or a long visit to the gallery) and a camera
  restart. It also ends **AE LOCK**, and a press and hold only locks the focus meanwhile.
- **What stays over a switch** (iOS): another lens, the selfie camera and back, and photo/video keep ISO and shutter,
  the white balance (set or locked), EV and AE LOCK. A value the new camera can't take is held at the nearest one with
  a short note, and what you set comes back on a camera that takes it (the same for a white balance beyond a camera's
  gains). The same ISO and time can look brighter or darker on a lens with another aperture. AE LOCK meters the new
  camera and locks again after 1 to 4 seconds. The focus point resets. ISO and shutter are set aside on a lens that
  can't take them or where the flash is set to fire. On the iPhone photo and video each keep their own (below); Android
  sets them aside in video.
- **ISO and shutter by hand in video** (iOS): video keeps its own values, apart from photo's; the first visit starts
  from photo's. The shutter is shown as an **angle** (360° = one frame), is never longer than one frame, and keeps its
  angle over a 24/30 fps change. The dial's angles include the ones that don't flicker under the region's mains
  frequency (50 or 60 Hz; 172.8° at 24 fps under 50 Hz). Setting the shutter first leaves ISO **automatic** under it
  (iOS has no shutter priority, so the app steps the ISO itself after the metering); setting ISO holds both, **AUTO** on
  ISO gives it back to automatic, **AUTO** on the shutter releases both. EV stays usable in video: it is applied in the
  develop: a vertical swipe on the picture changes only EV in video, never the shutter. The info readout shows
  video's shutter as an angle and always shows EV. Like photo's, they are not kept after leaving the app.
  In ProRAW, a shot by hand (and an Exposure ≠ 0 shot) asks the iPhone for speed over quality, so the DNG is shot at
  the ISO and time set: at the default the iPhone merged frames of its own choosing in low light (ISO 2500 1/125 s set,
  ISO 800 1/44 s in the DNG). Such a raw is about 1.3-1.4 EV darker than the default ProRAW capture at the same ISO
  and time (iPhone 15 Pro Max), which the viewfinder's calibration is learned on, so the photo is matched to the
  viewfinder per shot: its scene key against the viewfinder's at the shutter.
  In video ISO and SHUTTER are hidden; with the flash on, or on a lens without RAW, they are readouts. Long shutter
  speeds slow the viewfinder down.
- **Held sideways:** the picture takes the whole height, between two narrow columns. The column on the Dynamic
  Island's side has the flash and RAW at the top, the film button and Settings at the bottom; the other one, always
  opposite the island, has the selfie switch and **PHOTO / VIDEO** (one over the other) at the top, the shutter in the
  middle, the manual controls button and the last photo at the bottom. The columns change sides as the phone is turned
  the other way. Where the screen is too short for both beside the picture (16:9 video on an iPhone SE) they lie over
  it. Everything else is on the picture: the readout at the top centre (the timer, **Saving…** and **Retry** left of
  it), the eye and histogram in the top corners, the lenses with the stock name under them at the bottom. The manual
  panel opens over the bottom of the picture on a dark shade, and the stock name hides while it is open. While a video
  records only the stop button and the manual controls button stay in the columns.
- **Video held upright:** the 9:16 picture takes the whole width and runs on under the buttons, with a soft shade behind
  them. The buttons stay where they are in photo mode.

## Black and white

The **B&W** button (left of the Look menu, next to the film strip) switches RawBoy Camera to black and white, and back. In B&W the **Look** menu
lists the black and white films RawBoy Auto has: Yellow Mono Soft, Yellow Mono 400 (the default), Yellow Mono Push,
Yellow Mono Hard, Yellow Cine Mono and Yellow Cine Mono Soft (AgX plus each film's LUT, with RawBoy's grain). The
viewfinder shows black and white live. Each mode keeps its own pick, so switching back finds the colour look again.

- **Filter** takes Warmth's place: **None** (the default), **Yellow**, **Orange**, **Red** and **Green**, like a
  coloured filter on the lens. With **None**, the film gets the picture in colour, so its own colour response
  (Tri-X, Double-X) sets how colours turn grey; the result is greyed at the end, with the LUT looks' colour denoise
  against noise turning into grain. A coloured filter lightens things of its own colour and darkens the others before
  the picture turns grey: Yellow and Orange darken a blue sky a little and a lot, Red makes it nearly black and smooths
  skin, Green darkens skin and lips and lightens leaves. Middle grey keeps its brightness with every filter, as a
  photographer opens up by the filter factor. Blown highlights stay white. Technically: channel gains on linear Rec.2020
  after white balance (`DevelopParams.bwFilter`, `BwFilter.kt`), then the scene is made grey (Saturation -100) before
  the film's LUT. The two soft stocks (Yellow Mono Soft, Yellow Cine Mono Soft) have finer grain.
- **Strength** blends the film's tones with plain grey AgX: the picture stays black and white at any Strength.
- The grain is three times the black and white look's own (as in RawBoy Auto), for a grainier, more filmic picture.
- The JPEG is black and white; the **DNG stays in colour**, so the shot can still be developed in colour later.
- Press and hold still shows the photo in colour, without the look.
- In RawBoy Camera the colour **Look** menu no longer lists the black and white looks; a black and white look remembered
  from before opens in B&W mode. With Film off, it lists the colour looks under **Color** and **Experimental** (Movie
  Green, Movie Green V2, Redscale, Redscale V2, Lagoon, Violet Dust, Unseen).
- **Clean** (first under **Color**, after Natural) is a studio 3D-render finish: no grain, smoother surfaces, crisp
  edges. It gets no extra contrast or saturation on top, as other looks do. The smoothing of surfaces (local contrast)
  is in photos only, not in the live viewfinder or video.

## Film mode

RawBoy Camera has a **Film** toggle, a film strip left of the Look menu: on (the default), the **Look** menu
lists the film stocks below; off, the looks on RawBoy's film LUTs. Each keeps its own pick, and Strength, Exposure
and Warmth are shared. The **B&W** button sits next to it, and each switches by itself: in B&W the menu lists only the black and white looks
below, Film on or not, and switching B&W off comes back to Film if it is on. With both on, B&W is punchier: Contrast
+20 on top of the look's and 1.5 times B&W's grain (4.5 times the look's own). Photos save to `Pictures/RawBoy Camera` (`…-camera.jpg`, DNGs in `RAW/`) in both modes. The film and
LUT looks share ids (`portra400` is both), so Film mode's pick is kept separately (`CameraSettings.film`/`filmLookId`,
prefs `film`/`filmLook`).

The film stocks are the same 12 as RawBoy Auto's Film mode, rendered the same way: Yellow Portrait 400/800, Yellow
Vivid 100, Yellow Warm 200, Green Pastel 400, Green Everyday 400, Yellow Cine 250D and 500T (printed on cinema print
film), and the slide films Green Vivid Slide 100, Green Slide 100, Yellow Slide 100 and Yellow Classic 64 (scanned, not
printed). Colour negatives are printed on colour paper. **Natural** is the AgX develop alone.

- The film replaces AgX: after white balance, exposure and Shadows/Highlights, the scene light exposes the negative,
  which is printed and the print scanned. The negative and the print are spektrafilm's 2-LUT bake of each stock
  (film LUT: light → film density; print LUT: density → sRGB; [spektrafilm](https://github.com/andreavolpato/spektrafilm)
  by Andrea Volpato, CC BY-SA 4.0, in `luts/spektrafilm/`).
- **Grain**, **halation** (light reflected back from the film base, the red glow around highlights) and in-emulsion
  **scatter** are RawBoy's own (`shaders/film_form.glsl`): grain in film density from each stock's RMS
  granularity, halation and scatter sized in micrometres on a 36 mm frame, so viewfinder and photo match and a
  downscaled photo shows the grain as a smaller scan would.
- **Strength** blends the film render with the AgX one (grain and halation fade with it). Middle grey stays where
  AgX puts it, so exposure and the Exposure slider behave as before. Whites reach the paper's white (about 0.85), not 1.0.

## Quick timelapse (iOS)

**TIMELAPSE** is the fourth mode beside the shutter (PHOTO, LONG, VIDEO, TIMELAPSE). The strip scrolls and keeps the active mode in the middle; a swipe sideways on the shutter area steps PHOTO, VIDEO, TIMELAPSE.

- **Recording.** The same pipeline as video, without sound (the microphone is neither asked for nor opened), the video frame rate and quality of Settings. It stops by itself at **5 minutes**, when free space falls under **1 GB**, on critical heat or a low battery, and keeps what it has. The screen stays awake while it records. In VIDEO and TIMELAPSE a small widget under the histogram says how much space is free and how long a take can still be ("up to 5 min, no sound"; while recording "N min left"); it reads the disk every 5 s, only while it is on screen.
- **Where it goes.** Never to Photos. A take is **one package** in the app's own storage (`Application Support/Timelapses/<id>.rbtl`, left out of backups): `manifest.json`, `source.mov`, `cover.jpg`. The gallery's **Timelapse** page (on iOS also the top of **All**) shows one tile per package with the finished length, under a line saying that timelapses are not in the iPhone backup; a later RAW frame timelapse is the same package with a `kind` of `rawFrames`, so it will be the same tile.
- **Editor** (opens when a take ends, and from a tile; on iOS a take that ends stays on the camera instead, with a message that it is in the gallery): the picture as it will be exported, a trim bar (44 pt handles), speed 2×, 4×, 8×, 15×, 30× (8× by default), **Loop** (the clip three times in a video; a GIF carries its own endless loop flag), **Crop** (whole frame, 9:16, 1:1, 4:5), and **Export**: save the MP4 to Photos (HEVC where available), a **GIF** (width 320 / 480 / 640, 10 / 12 / 15 fps, a size estimate, at most 30 s), Share, or the original to Files. The original is never changed; the edits are saved with the package. A note on opening says the original stays in RawBoy until exported and goes with the app if it is deleted.
- **Stability.** Export holds the screen awake and a background task, shows progress with Cancel and removes its temporary files; the player runs only while the editor is on screen and no sheet covers it.
- **Effects (part 2, made after the take, on the finished clip):** **Boomerang** (forward, then the pictures backwards, the loop comes after it; the editor previews the ping-pong), **Film** (a film look of Film mode developed over every picture, the strength slider; the editor shows one developed sample picture, not the clip), **Stabilize** (Light / Strong: Vision measures the shift between pictures, the camera path is smoothed, each picture is moved back and zoomed 6% / 12% to hide the border; it is not gyro based, so it works on any clip, and shows only after the export), **Motion blur** (blends the source pictures between two shown ones, only from 4×; shows after the export). They render picture by picture into an MP4 (`TimelapseFrames`), a film look at 1920 px at most; the export row says "about N min to render" when it is slow. GIF is made from that video. Boomerang keeps one generation of video compression.
- **Not built yet:** recording the phone's motion for stabilization. Parked on purpose; design on FigCraft page 22.

## RAW timelapse (iOS)

**TIMELAPSE** has a switch over the shutter: **Quick** (above) or **Interval**: a frame every few seconds for hours, from a tripod, as RAW or as the iPhone's finished photo. Each remembers its own settings.

- **Before the start.** Three pills under the lenses: how often (1, 2, 5, 10, 30, 60 s), how long in all (30 min, 1, 2, 5 h, ∞ = until stopped) and the format; a tap puts the choices of the first two in their place. Under them what comes of it, live: frames and the length of the video at 30 fps, then the size of the whole series and the free space of the iPhone or the SSD. A series that doesn't fit **can't be started**: the shutter is grey, and the line says in orange how much is missing and how long there is room for. ∞ may be started as long as there is room for a frame, and ends by itself when the space does. A last line says that **locking the iPhone or leaving RawBoy ends the series**; for a series of an hour or more without a charger it is orange and says so. A lens that lacks the chosen format turns the format pill orange with a sign, greys the shutter and names the format in that line.
- **Format** (how each frame is kept): **HEIC** or **JPEG** (the iPhone's finished 12 MP photo, taken as one frame, without the phone's merging), **RAW** (the sensor's Bayer data, compressed without loss, and after the series as JPEG XL when that is on) or **ProRAW** (from 2 s; the others from 1 s), each with the size of the whole series and about how long its 4K export takes; both estimates learn from the last series and the last export. A HEIC or JPEG series starts 3 to 4 seconds after the press, once the phone's processing has settled; a second press meanwhile calls it off. A camera without RAW shoots these two only: the list greys out RAW and ProRAW and says why. HEIC and JPEG can be edited like the others, with less room: deep shadows and smooth night skies show it. **Save to an SSD…** in the same menu picks a folder on a drive.
- **Compressed series.** With **Compress (JPEG XL)** on as the series starts, a **RAW** or **ProRAW** series kept on the
  iPhone is stored as lossy JPEG XL once it is over: a RAW frame at about half its size in daylight and about two thirds on a
  noisy night, a ProRAW one at about a quarter. The format reads **RAW · JXL** or **ProRAW · JXL**, and the line under the pills says
  both sizes; the series still needs room for the whole uncompressed one. At the end a message says so and the gallery
  button spins while a frame is being worked on; shooting goes on as usual. It waits while anything is being shot, recorded,
  developed or exported, while a photo or a timelapse is open in its editor, on a hot phone, off the charger under 30% battery
  or in Low Power Mode, and with RawBoy closed, and goes on from where it was. Switching **Compress (JPEG XL)** off stops it: no
  more originals are replaced, and the rest is compressed when it is on again. A series there is too little memory for
  is left for the next time RawBoy is opened. While it works with the
  phone on a charger the screen doesn't lock by itself (the viewfinder still dims and stops as usual); off the charger
  Auto-Lock is the system's. A frame's original goes only
  when its compressed copy was written, read back and found to hold the same picture, and the two change places in one
  step; a frame that doesn't pass stays as it was. A frame that couldn't be compressed or read is tried again another time, three
  times in all; one during which RawBoy crashed isn't tried again. Without room to write a copy it stops and says the RAW files are as they
  were. Series on an SSD and the front camera's RAW series stay as shot (its ProRAW is compressed). The video of a compressed series looks as of the originals
  (measured on a computer: at most about one level of 255, on a very noisy night frame brightened by 3 EV); the editor's
  still pictures go another way and on such a frame one colour of the darkest tones can be up to a tenth off.
- **Exposure, white balance and focus** are held at what they were when the series began. **Smooth exposure** (off before every series, only before the start, not with ISO or shutter by hand, and the switch then says why): as the light goes, the camera adds light a little at a time, time first and then ISO, never by a jump; switching it on shows a note about what it does, closed with ✕. **AE LOCK** and a focus lock made before the series are there again when it ends (the exposure is metered again and locked; a followed subject is not picked up again).
- **While shooting** only what matters is on screen: the time since the start, frames taken, time left, the clip so far, and a ring to the next frame with the stop button. On iOS it ends the series at once and the frames are kept, as a video in Apple's Camera; delete it in the gallery. With the screen black the first press only wakes it. After 10 s the screen goes black (the series goes on); a touch lights it. Both screens say not to lock the phone: the side button ends the series.
- **It ends by itself** at the planned length, at 1 GB of free space, at a 5% battery, on critical heat, when the SSD is unplugged, or when the app is closed or a call takes the camera. Every frame is on disk before the next one, so all of them are kept, also after a crash.
- **Even brightness.** At the same ISO and shutter the iPhone makes one HEIC or JPEG or another up to 15% lighter, which would blink in the video. Each frame's brightness is noted as it is shot, and the editor and the exports bring it to the median of its neighbours (half a second of video on each side, `SeriesLevel`). It is always on for HEIC and JPEG; light that really changes stays, such as a sunset or a lamp switched on. RAW frames are even by themselves. This isn't **Smooth exposure**, which changes the camera's exposure as it gets dark.
- **In the gallery** (Timelapse page) a series is one tile: a badge with its format, clip length, frames and size; a series that was cut short says how far it got. Hold it for Open, Export, **Keep only the video** (after an export; deletes the originals) and Delete, which also removes the videos made of the series (copies saved elsewhere stay). Series are never in Photos nor in the iPhone backup.
- **Editor.** One edit for every frame: **Look**, **Adjust** (the photo editor's dials), **Clip** (24, 25 or 30 fps; every frame, every 2nd or every 4th) and **Crop**, with trim on the strip and Undo. It works on light copies; hold the picture to see it as shot.
- **Export:** **Fast video** (1080p), **Final video** (4K), **GIF** (480 px wide, 12 fps, 30 s at most), each video with about how long it takes, or **Originals to Files** (the folder of frames). While it renders, the sheet shows the frames done and the time left; **Hide** puts the sheet away (the export goes on), and **Stop the export** asks first. A frame that can't be read is stood in for by a neighbouring one, so the video keeps its length, and a message says how many there were; more than 5 in a row, or more than 1 in 20 (5 in a short series), stop the export. From iOS 18 the video is marked as sRGB, as the frames are, so players show it as the editor does. A finished video or GIF opens the iPhone's own menu: Save Video, Save to Files, AirDrop, other apps; with the sheet closed meanwhile, a message says it is ready and its button opens the same menu. The file also stays with the series: exported again with the same edits it is there at once, without a render. The export goes on with the editor closed, and waits while RawBoy is in the background or the phone is too hot (the screen may lock then).
- **How it is fast** (`metal/FrameDeveloper`): a Bayer frame is only unpacked on the CPU. The GPU demosaics it, scales it to the video's size, denoises and develops it once, straight into the encoder's buffer (`MosaicDevelop`, `VideoDenoise`). A HEIC or JPEG is decoded by the system and taken back to light on the GPU (`PictureFrame`). ProRAW still has to be decoded on the CPU, which is most of its time.
- **Not built yet:** reduced RAW frames, a ZIP of the originals, keyframes.

### On Android (2026-12-27)

**TIMELAPSE** beside PHOTO, LONG and VIDEO shoots a series as described above; there is no **Quick** timelapse and so no switch. What differs:

- **Format:** **RAW** (the sensor's data, packed without loss into a DNG; from 2 s) or **JPEG** (the phone's finished photo; from 1 s). No HEIC, ProRAW or SSD. A camera without RAW shoots JPEG only.
- **The series ends** at the planned length, at 1 GB free, at a 5% battery, on critical heat, and when the phone is locked with the power button or RawBoy is left. Every frame is on disk by then.
- **JPEG series** are evened out frame by frame as the iPhone's are. RAW frames are not touched.
- **Exports** (1080p, 4K, GIF, the originals to a folder) go on with RawBoy in the background, with a notification that shows how far they are. Each frame is decoded and developed as a
  photo is, so an export takes longer than the iPhone's: the sheet says about how long, and learns from each one.
- A finished video or GIF is saved with **Save to Photos** or handed to **Share**, and stays with the series.
- **In the gallery** the series are under the **Timelapses** filter, never in the phone's gallery nor in its backup.
- **Code:** `app-camera/.../timelapse/` (`IntervalPlan`, `IntervalRecorder`, `TimelapsePackage`, `SeriesSource`, `SeriesExports`, `SeriesEditor*`, `TimelapseGrid`, `IntervalControls`), engine `export/GifWriter.kt`,
  `OffscreenDeveloper.attach` / `present` (a developed frame straight into the video encoder).

## Video (Android and iOS)

*iOS (2026-12-01):* the same switch, record button, AE/WB LOCK, **Settings › Frame rate** (24 or 30 fps) and **Settings › Video quality** (Low 12, Optimal 22, High 35 Mbit/s, 10-bit HEVC Main10 BT.709 where offered, falling back to 8-bit HEVC or H.264) with the file saved to **Photos › RawBoy Camera** as `VID_<date>_<time>-camera.mp4`; the volume buttons and Camera Control record too. **Settings › Video stabilization** (on by default) is the camera's own (standard mode, video mode only). The same switch is a round button on the viewfinder in video mode (top right under the gear; sideways at the bottom left, or bottom right with the Dynamic Island on the right): white with a phone glyph when on, dark and slashed when off, with a short **Stabilization: on / off** pill after a tap. It stays on screen but dimmed and off while recording, is hidden on a lens whose video format can't stabilize, and in portrait the histogram sits one row lower beside it. Turning it on where the running format can't stabilize restarts the camera in one that can, which ends tracking; otherwise a followed subject stays followed. Video mode selects the best capture tier the active lens supports via `.inputPriority` (`VideoFormatSelection`): **10-bit Apple Log** (`x420`, iPhone 15 Pro / 16 Pro / 17 Pro, decoded straight to scene-linear Rec.2020 with real highlight headroom and minimal ISP sharpening), **10-bit HLG BT.2020** (`x420`, iPhone 12+ and non-Pro), or **SDR** (Display P3 preferred, decoded via `DisplayInverse` so it isn't double-tone-mapped); Debug builds expose a Settings › Video capture tier switch to A/B test all three tiers on one phone. Grading behaves like a real camera: no per-frame `AutoTone` or `SceneRecognition` pumping, but a fixed mild tone softening on Apple Log / HLG (shadows +30, highlights −25, `VideoDevelopPolicy`) so video is not more contrasty than photos, the Exposure dial is applied in the develop, as in photo mode (AE meters at 0, so it works in the dark too), and video grain is calibrated independently of ProRAW's photo boost. Each camera frame is developed once on a dedicated background GPU queue (decoupled from `MTKView` to avoid frame skips) into a 16-bit 1080p target, encoded directly to 10-bit `x420` rotated upright into portrait `1080 × 1920` or landscape `1920 × 1080`, and blitted to screen. No Flat video, no motion data, no stabilized copies. Sound is the microphone's (stereo where offered; asked the first time video mode is switched on). The notes below are Android's.

Video is always available: the **PHOTO / VIDEO** pill under the viewfinder, above the shutter (or a swipe left or right on the shutter area; in landscape the pill stands in the shutter column), switches to video mode (the RAW, Frames, Burst and Flash buttons hide). The shutter becomes a red record button, the volume buttons start and stop too, and the timer shows beside the status. Video mode opens a dedicated Camera2 video session (`TEMPLATE_RECORD`, `STREAM_USE_CASE_VIDEO_RECORD`, `CONTROL_AF_MODE_CONTINUOUS_VIDEO`, no RAW/depth/face-detect streams) streaming native 16:9 1080p (or 4K when **4K video** is on, or 4:3 when **Save motion data** is on). The recording is the viewfinder as it looks, with the chosen look or film stock baked in: 1080p at **24 or 30 fps** (**Settings › Frame rate** where the lens offers locked 24 fps), HEVC (H.264 on a phone without an HEVC encoder; bitrate by **Settings › Video quality**: Low 12, Optimal 22 (the default) or High 35 Mbit/s, fixed while recording and clamped to what the encoder accepts) and stereo AAC from the microphone (asked for the first time video mode is switched on; refusing gives silent videos), saved to `Movies/RawBoy Camera/VID_<date>_<time>-camera.mp4`.

- **10-bit HLG10 capture & 10-bit HEVC Main10** (**Settings › 10-bit video**, on by default where supported): on Android 13+ lenses reporting `DynamicRangeProfiles.HLG10` with a hardware HEVC Main10 encoder, the video session streams 10-bit BT.2020 HLG (`OutputConfiguration.setDynamicRangeProfile(HLG10)`), linearised in `ViewfinderRenderer.LinearizeProgram` via the ITU-R BT.2100 inverse HLG OETF (`HLG_RAW_SCALE ≈ 2.323`) with the platform's ISP colour correction (`PreviewColor.rec2020ToRec2020`, undoing the Pixel ISP's vivid CCM) into scene-linear Rec.2020, shaded into a `GL_RGB10_A2` target, and encoded to 10-bit HEVC Main10 via an RGBA1010102 EGL encoder surface (falling back cleanly to 8-bit SDR/HEVC if the camera or GPU driver refuses).
- **Real-camera video develop & hardware AE (`VideoDevelopPolicy`)**: video mode grades with a fixed base instead of per-frame `AutoTone` / `SceneRecognition` pumping: HLG10 applies a fixed `HLG_EXPOSURE_OFFSET_EV` (−1.0 EV) grey-placement offset so Exposure 0 matches photo mode's key (with fixed `contrast 15`, `saturation 30` on LUT/Natural looks, and 0 on Film stocks whose HLG10 ISP stream already carries its own curve); 8-bit SDR (`SRGB_CURVE`) applies the same fixed `contrast 15`, `saturation 30` base as photo mode on both Film and LUT/Natural looks. The **Exposure** slider drives hardware `CONTROL_AE_EXPOSURE_COMPENSATION` directly (only applying any residual beyond hardware AE range, or while AE/WB is locked, digitally in the shader), and video grain uses `GRAIN_SIZE_SCALE = 1.0`.
- **Video exposure control (Android, 2026-12-21)**: in video mode Exposure is continuous (−3..+3 EV, shown in tenths) rather than thirds, so the camera's AE compensation moves in its own finest steps (1/6 EV on the Pixel); the develop cancels the whole requested EV inside the lens's compensation range, so brightness changes only through the camera's AE (no digital jump while AE catches up), and only what lies past the range, or the change made while AE is locked, is added digitally. **RAW video (2026-12-26)** asks the camera only for a darker Exposure; a brighter one is a gain of RawBoy's own, in the develop, or in the recorder for Flat (highlights go into the look's or Apple Log's shoulder). The Pixel's AE answers a brighter compensation in low light with little or nothing, so before that Exposure did nothing there. In a take the gain follows at up to 5 EV a second, never within one frame. Logcat `RawBoyCamera`: `video Exposure …` says who carries what. Graded RAW video holds the take's compensation-free auto lift, so changing Exposure mid-take doesn't apply it twice. Held upright, an **EV** button beside the record button opens an Exposure slider with **AE** lock along the bottom of the picture (double-tap resets); while recording, an Exposure slider replaces the stock name above the record button. The vertical swipe on the picture works while recording too (no hold-to-compare then). Sideways, the tall slider and the manual panel's EV dial move smoothly. Leaving video mode snaps Exposure to the nearest third.
- **Sustained long-take stability & thermal/storage ladder (`ThermalLadder`)**: during active recording, 512 px RGBA32F PBO readbacks, live analysis, and histogram rendering are paused; duplicate `SurfaceTexture` ticks skip full re-shading; `VideoSink` submits to the encoder surface before the screen swap; `VideoRecorder` reuses bounded `ByteBuffer` pools (`SamplePool`) and requests `KEY_OPERATING_RATE = fps`; `RecordingVitals` writes logs off the main thread and includes 5-second drop/stage telemetry (`VideoDropStats`). Every 5 s `ThermalLadder` checks thermal status/headroom, battery, and free storage: shedding preview refresh (`screenStride` 2/3) and dimming OLED brightness on `MODERATE`/`SEVERE`, showing an amber **Phone is hot** pill on `SEVERE`, and stopping/finalizing cleanly before `CRITICAL`, unplugged battery ≤ 5%, or free space < 500 MB (plus a pre-start check of 300 MB for 1080p / 1.5 GB for 4K).
- **Torch (Android, 2026-12-14)**: in video mode, on lenses whose camera has a flash, the top bar has a torch button in place of the flash: the flash LED held on while filming (Camera2 `FLASH_MODE_TORCH`), for video from the ISP and from RAW alike, and it can be switched mid-recording (only the repeating request changes, no new session, so the take carries on). Auto exposure follows the light; AE LOCK or ISO/shutter set by hand (RAW video) keep their values, so the lit scene shows as it is. It is never remembered: it goes out on leaving video mode, the app, or for a lens without one, and by itself when the phone gets hot (thermal status SEVERE) or the battery is at 10% or less unplugged (`TorchRules`, checked every 5 s), with a short note. The selfie camera has no torch. Untested on a phone when added.
- **Video stabilization (`Settings › Video stabilization`)**: **Standard** (default on Android 13+ lenses supporting `CONTROL_VIDEO_STABILIZATION_MODE_PREVIEW_STABILIZATION`, combining hardware EIS + OIS with zero double compression and working at 4K and on telephoto lenses; only for video from the ISP: RAW video records it as Optical and doesn't list it), **Optical** (OIS only, no crop), **Enhanced** (phones with 6 GB or more, see *Enhanced stabilization* below), or **Off** (tripod / gimbal). Photos are never stabilized. A round button at the top right of the picture in video mode (under the histogram) turns it off and back to the mode it was in, with a short **Stabilization: on / off** note; white when on, dark and slashed when off, dimmed and inert while recording.

- **Stopping a video** (Android, 2026-12-14): after Stop the app closes the file, writes the motion data and adds the video to Gallery, which takes seconds on a long take. The shutter greys out with a spinning ring and the status line names the step; the next recording can start when it ends.
- **Video from RAW** (Android, 2026-12-13): on a phone whose profile has it tried (the Pixel 9 Pro and other Tensor Pixels, the OnePlus 11; elsewhere only with **Settings › Experimental › Video from RAW**, off by default), on a lens that streams RAW_SENSOR at 24 or 30 fps, with a hardware video encoder and 4 GB of memory, video mode records from the raw instead of the ISP's video stream. Each raw frame is developed on the GPU in a thread of its own (the engine's `LiveRawVideoRecorder`, shared with RawBoy Video) with the look the viewfinder shows, into 8-bit HEVC (else H.264; Flat takes use 10-bit HEVC where the encoder offers it, since graded 10-bit files showed no thumbnail in Google Photos): 1080p from the whole sensor width, 4K at **Resolution** 4K with **Flat video** on, the whole 4:3 sensor with **Enhanced** stabilization. With the look, video from RAW records 1080p and **Resolution** stays there: developing 4K from the raw took about 80 ms of GPU a frame on the Pixel 9 Pro, where 30 fps allows 33, so it kept only about 4 frames in 10. Graded RAW video is as bright as a photo of the scene: it takes the photo's exposure (the phone's auto exposure, lifted where it left the scene dark), fixed when the take starts so the recording never pumps. Flat video records Apple Log from the raw. The sound comes from the phone's camcorder microphone, as in standard video and the phone's own camera app (since 2026-12-27; before, RAW video took the unprocessed microphone, about 24 dB quieter on the Pixel 9 Pro). The viewfinder shows the recorded crop from the same raw frames. While recording with a look it shows the file's own picture, developed once for both, so the file keeps more detail (since 2026-12-26). Digital zoom is in the file as you see it, also when it changes during the take (since 2026-12-26). Flat video and the focus loupe still need a picture of their own: that is drawn at three quarters of the screen's resolution, a little softer, and with fewer frames at half the resolution (half of them, then 12 a second, never fewer) when the recorder falls behind or the phone gets hot, so the file keeps every frame. With the film look a frame takes about 12 ms of GPU on the Pixel 9 Pro at 1440 x 1920 (film halation is worked out once a frame on the small copy, not per pixel), so 24 fps keeps every frame even when the phone is warm. Since 2026-12-25 the recorder keeps a fifth of the frame time free: when a hot phone needs longer, it develops the picture a little smaller (0.8, 0.65, 0.5 or 0.4 of the video's size; a take started on a hot phone begins smaller) and scales it up, so the video turns slightly softer instead of losing frames, and goes back to full detail when there is time again (1080p from the selfie camera returns to the last step before full detail until the next take). Video through the ISP does the same, and a look at 4K starts there at half size. How the phone streams the raw is its profile's: the Pixel streams the raw alone; the OnePlus 11 adds a small preview stream so its camera keeps running auto exposure and white balance; other phones start with the raw alone and add the preview stream if no white balance comes for 24 frames. Every other lens and phone records through the ISP as below. If RAW video fails on a lens (the camera refuses the session, no frame comes within 2.5 s, no white balance even with the preview stream, or the encoder won't start), the lens records through the ISP from then on, until the next app or system update, with one note: *Using standard video on this lens*. Debug builds can force either path with `engine=raw` or `engine=isp` in `video-debug.txt`. In RAW video the manual controls take ISO and the shutter as in photo mode, the shutter never longer than one frame (1/24 s at 24 fps, less a little for the readout); the usual values under the shutter dial are shutter angles (45°, 90°, 180°, 360°: 180° is 1/48 s at 24 fps, 1/60 s at 30, at the nearest third of a stop). **Share device report** has a *RAW video* section: the stabilization setting and the lenses that fell back to the ISP, with why.
- **High-ISO video denoise** (Android, 2026-12-14; `docs/high-iso-denoise.md`): video mode reads the noise of every frame from the camera's own noise model (`SENSOR_NOISE_PROFILE`), works out how much colour denoise a photo of that frame would get, and switches denoise on only past a threshold (median over 1 s, changing at most 15 a second), so video at low ISO costs nothing extra. **Settings › Denoise at high ISO** sets how hard: **Off**; **Light** (on at 40, about ISO 800 at 0 EV on the Pixel 9 Pro's main camera, the colour denoise a photo would get, read over ~8 px); **Optimal**, the default (on at 32, twice that, over ~12 px); **High** (on at 24, three times, over ~16 px). Each switches off under 70% of its threshold. Graded video from RAW lifts its exposure in the develop, which counts as noise, so there it starts lower (Light comes on near ISO 500 indoors). Video from the ISP then asks the camera for its **HIGH_QUALITY** noise reduction (where the lens offers it; otherwise the camera's own default stays). Graded video from RAW, which has no ISP denoise at all, gets a **colour-only** denoise: each pixel's colour moves towards the colour of the area around it, read from the 512 px copy of the frame the viewfinder already builds, only where that copy's brightness and colour are close to the pixel's, so edges and small coloured details stay; brightness noise is left as grain. A take keeps the strength it started with. Flat video gets neither (no develop, and the camera's default noise reduction). Logcat tag `RawBoyNoise` prints the reading and the stage once a second. **Settings › Experimental › Softer 4K RAW video at high ISO** (off by default): a Flat 4K take from RAW that starts with the gate on is demosaiced from the binned sensor and scaled up, for softer noise, about 1080p detail and a cheaper first GPU pass (the full-resolution demosaic took about 12 ms a frame on the Pixel 9 Pro).

In both photo and video modes (outside Easy and Street modes on Android), **AE LOCK** (the lock button under EV in the manual controls) holds the current exposure and the white balance **LOCK** under WB holds the white — in the camera hardware (`CONTROL_AE_LOCK` on Android, whose white is held in the develop; `.locked` exposure and white balance modes on iOS) and in the live/photo auto develop so recomposing does not re-meter it — and tapping the picture locks focus (**AF LOCK**); they are independent. A lens or side switch lets the new lens meter, then locks again; pausing the camera releases the lock.

*iOS:* **AE LOCK** locks only the exposure; white balance stays automatic. A press and hold on the picture works as Apple Camera's AE/AF LOCK: it focuses and meters at that point (no subject tracking) and locks the exposure once it has settled there (1 to 4 seconds); a yellow square closes in on the finger, blinks three times and fades (the white focus ring waits for it). **AE/AF LOCK** shows at once, and a tap elsewhere takes that lock off; a lock from the button under EV stays. The lock button under EV in the manual controls locks the exposure as it is. **Exposure** (EV) never locks: auto exposure keeps following the scene and EV shifts it, as on Android. The yellow shutter speed and ISO in the info readout show it (with focus locked too, the chip reads **AE/AF LOCK ✕**); the readout's **✕** or that chip, the lock button or AUTO under EV releases it. A lock held before a lens or mode switch (not one dropped by leaving the app) meters the new scene for 1 to 4 seconds and locks again. In photo and video the Exposure brightens or darkens the developed picture; the camera's own auto exposure meters at 0. Because press and hold now locks, the photo without the look is on the eye button (top left).

**Settings › Flat video for grading** records without the look: an Apple Log picture in Rec.2020 colours (no grain, bloom or grading; 18, 34 or 50 Mbit/s at 1080p; 45, 75 or 110 Mbit/s at 4K). On 10-bit HLG10 it records at 0 EV (`…-flat.mp4`); on 8-bit SDR it raises exposure by +1.0 EV (`…-flat+1.0ev.mp4`; undo with −1 EV when grading). It plays washed out; grade it later on the web video page (Apple Log input).

- When the camera streams native 16:9, the viewfinder matches the recording with no darkened bands; darkened bands still appear if streaming 4:3 without motion data. A phone held sideways records a landscape file.
- Film grain moves with the frames in video mode.
- Skin retouch, the ISO-based denoise and sharpening, bursts, flash and raw are photo-only (video has its own high-ISO denoise, above). The lens and the camera (selfie) can't be changed while recording, and leaving the app stops the recording.
- How it works: `ViewfinderRenderer.videoSink` draws the develop pass once at exact encoder size into a `GL_RGBA8` or `GL_RGB10_A2` target (averaged down from 4K to the screen, `TurnProgram`), submits to the `MediaCodec` input surface through an EGL window surface (`gl/VideoOutput.kt`), and blits to screen; `capture/VideoRecorder.kt` runs the encoders and the MP4 muxer. The original exploration and staged plan: `docs/video.md`.
- **Finding the way to record on a new phone.** Phones differ in what their GPU driver and video encoder accept, so the first recording tries, in order: the standard path (an EGL surface in the viewfinder's context: the Pixel 9 Pro's, the only one it ever uses); the encoder's surface in a GL context of its own (the OnePlus 11's Snapdragon encoder refused the standard path's buffers); the viewfinder itself on a recordable config; the phone's software H.264 encoder (slower, lower frame rate). A way counts as working when the encoder hands out its first frame, usually 0.2-0.3 s after the start; a failed try is taken down and the next one starts at once, so the recording just begins a fraction of a second later. The working way is remembered until the next system or app update. The way a phone records with gives way only after failing in two recordings in a row (the first time, another way is used for that recording only), and another way than the standard one is remembered only after the standard one failed outright (a refused surface or an encoder error), never after a slow start. If the next way needs the viewfinder made again, the viewfinder restarts once with *Video is set up for this phone: the viewfinder restarts once. Press record again*. When nothing works, the message says so at once (instead of a timer running and *Nothing was recorded* at the end); an encoder (or its surface) that fails during a recording stops it at once, keeps what was recorded and says so. The device report's *Video probe* section shows the way in use and the last probe's tries; logcat has them under `RawBoyVideo` and `RawBoyCamera`.

## Depth map in the DNG (Android, experimental)

**Settings › Experimental › Save depth map in DNG** saves a small 8-bit depth map with each photo, appended to the DNG (`RBDP` trailer after the file's last byte; DNG readers ignore it, the lossy JPEG XL re-save keeps it, other tools that rewrite the DNG drop it), turned upright like the photo. **Depth from** picks where it comes from; only the sources the active lens has are listed:

- **Depth sensor**: the camera's own depth output (`DEPTH16`), where a lens has one (none of the Pixel 9 Pro's do). A stream beside the raw; each still keeps the depth frame with its sensor timestamp.
- **Dual pixel**: the sensor's phase-detect autofocus data, which the Pixel 9 Pro streams beside the raw on its back lenses (`RAW_DEPTH10`, 4080×768 on the main lens; the selfie camera refuses it next to the raw and doesn't list it). Every column is half a pixel, even = the left of the lens's pupil, odd = the right; out of focus the two halves see the scene shifted sideways, one way behind the focus plane and the other in front. RawBoy matches them (`DualPixelDepth`), so the map is a *defocus* map: mid-grey is the focus plane. Measured, not guessed, but coarse: blurred, textureless areas and horizontal edges carry little signal and are filled in from around them. About 1 s a shot on the Pixel 9 Pro. For a burst, the first frame's.
  - **Distances in millimetres** (after **Calibrate dual-pixel distances**, under *Depth from* while Dual pixel is chosen): a one-off screen measures the main lens's dual-pixel shift per dioptre of defocus against ARCore's depth (Google Play Services for AR; it shares the camera with RawBoy's dual-pixel stream; move the phone slowly over near and far things for ~30 s; saved per phone, kept through *Reset settings*). After that each Dual pixel shot on that lens also runs the AI estimate: the map is the AI's shape, focused on what the camera focused on (the sharpest dual-pixel cells), and its distances are anchored at the lens's focus distance there, with the dual pixel setting only the scale (shifts no distance could make, such as the matching artifacts of blurred backgrounds, are ignored). When the frame supports it, the DNG's map carries a distance per pixel in millimetres (trailer version 2) and RawBoy Pro on the web tells the distance where you pick the focus; when it doesn't, the map is saved without distances rather than with wrong ones. Per pixel the dual pixel alone is too weak for distances (its shift is ~0.1 half-pixel per dioptre on the Pixel 9 Pro's main lens); the combination came out at ~8% median error against ARCore on held-out frames (p90 ~30%). ARCore offers depth only on the main back camera, so only W is calibrated; ~5 s a shot.
- **AI estimate** (any lens): Depth Anything V2 Small estimates depth from the photo (on the phone, about 2-3 s a shot; the model loads once, 19 MB). Inside a person (MediaPipe's segmentation) nothing reads farther than a little behind them, so glasses don't let the background through; with a person in the frame the focus is on them.

If the chosen stream brings no frame (the phone refused it, a long exposure), the AI estimate stands in. A tap to focus sets the focus depth; otherwise it is the middle (sensor), the focus plane (dual pixel) or the person (AI). **Generate portrait in camera** (under it; **Portrait blur** in the FX panel switches both on and off together) blurs the saved JPEG's background from the map with the same lens blur as Pro's masks. RawBoy Pro on the web shows the map under **Detail › Portrait blur**. iOS not ported.

## Sharp tracked subject in burst merge (iOS)

No setting of its own: with Bayer **Burst merge**, it acts whenever a subject is being tracked at the shutter (tap to focus with **Track subject**, or **Track subject after tap**). With tracking off, the merge runs as before and nothing extra is computed.

- **Reference frame.** The native merge takes the first frame it is given as the reference and cannot be told otherwise, so the first 2-3 frames' Bayer planes are held (as many as free memory allows: `BurstSubject.windowSize`, about 24 MB each at 12 MP; the plain path runs when there is no room) and scored by the sharpness of the tracked subject's box (variance of the Laplacian of the 2x2-binned grey, normalised by the mean). The sharpest goes to the merger first, the others follow in capture order; frame 0 stays unless another is more than 5% sharper, and a frame exposed differently (the −2 EV highlight tail) is never the reference. Frame 0's DNG remains the template (metadata, colour matrix, GPS). Cost: the merge starts 1-2 frames later and the burst holds up to ~72 MB more for a moment.
- **Subject protection.** After the merge, Vision's person instance mask (once, on the reference frame, from a small white-balanced copy turned upright by the photo's orientation) cuts out the tracked person, grown and softened a little. Inside it, each 2x2 block takes the reference's own pixels in proportion to a motion gate (the block differs from the merge by more than the noise two frames would show), so a still subject keeps the merge's lower noise, and a mover, which the merge can only ghost or smear, becomes one clean frame. No person under the tracked point: the tracked box's inscribed soft ellipse, if the tracker gave a size; otherwise nothing. Skipped when **Highlight bracket** extended the levels. The merged plane is in the reference's pixel grid, so the blend needs no shift.
- Trade-offs: the moving part of the subject carries one frame's noise (the develop assumes the merge's `effectiveFrames`, so it is denoised a little less there); Vision adds ~0.1-0.3 s after the last frame.
- Code: `ios/Engine/app/rawboy/raw/BurstSubject.swift` (pure: window, sharpness, mask, blend), `ios/Camera/capture/BurstSubjectMask.swift` (Vision), `CameraController.BurstMergeSession`; Tests: `ios/EngineTests/BurstSubjectTests.swift`. Not checked on a phone.

## Night photo (iOS)

In PHOTO a **Night** capsule sits beside the film's name when the scene is dark (the same low-light trigger as Burst merge Auto) or once chosen; a tap swaps the row for **Off · Auto · 2s · 4s · 8s**. It never turns itself on and is not stored: every launch starts Off. **Settings › Photo › Night hint** switches the offer off.

Night shoots a Bayer RAW burst (a ProRAW base is left for these shots; a note says so) with the metered light kept per frame (`NightPlan`): the exposure grows and the ISO falls, so each frame is cleaner. **Auto** follows the hold (`StabilityAdvisor`): handheld 1/15 s × 6, braced 1/8 s × 8, tripod 1 s × 8 (braced and tripod are the stability advisor's ceilings). **2s / 4s / 8s** spend that capture time as 8 frames. The ISO never goes below the lens's floor and a frame is never shorter than the viewfinder's. ISO and shutter by hand, flash and JPEG-only lenses skip Night. Portrait only for now: turning the phone to landscape turns Night off.


Hand-held in the dark (the camera already at its highest ISO, frames of 1/15 s or slower) frames smear, so Night says "Dark: prop the phone" once a launch. With a shake the gyroscope may cut a frame to half (one stop darker, up to 16 frames) and the develop lifts the merge back; a Night shot never merges fewer frames than the plain burst merge.

## Highlight bracket in burst merge (Android & iOS, experimental)

**Settings › Experimental › Highlight bracket in burst merge** on Android (off by default; hidden on phones with under 6 GB RAM) — and **Settings › Photo › Burst merge › Highlight bracket** on iOS when Bayer **Burst merge** is on — adds two underexposed (`−2 EV`) frames to burst merges (the last two frames of a normal burst, or on Android two fast post-shutter frames right after draining the continuous RAW ring buffer, reserving two slots from the ring) to recover clipped highlights into linear 16-bit DNG space for postprocessing rather than applying an HDR look.

- Alignment uses a one-sided saturation residual so clipped highlights in the reference never fight recovered cloud texture in the `−2 EV` frames, and 100%-clipped coarse tiles inherit the frame's median camera-shake shift.
- Inverse-variance weighting keeps the `−2 EV` frames from adding amplified noise to shadows or midtones, while per-pixel saturation ramps smoothly hand clipped channels over to the unclipped `−2 EV` samples (and keep double-clipped cores such as the sun at extended white).
- When at least one darker frame contributes, the merged raw is packed into a 16-bit linear Bayer DNG (`MaxResDngWriter` on Android, `MergedDngWriter` on iOS; `BlackLevel = 256`, `WhiteLevel = 65535`) with the headroom added to `BaselineExposure` (up to ~`+2 EV`) and scaled `NoiseProfile`. Default renders look identical to a normal exposure (no local tone mapping); pulling Exposure or Highlights down in RawBoy Pro, Lightroom or Darktable recovers the linear highlight detail. If no darker frame lands (e.g. sensor already at minimum ISO and shutter, or HAL ignored the bracket), the merge falls back to native levels.

## 4K video (Android)

**Settings › Video › Resolution** (1080p by default; until 2026-12-13 *Experimental › 4K video*) records 3840 × 2160 at 24 or 30 fps instead of 1080p. It is offered only
on phones with 6 GB or more where a hardware HEVC (else H.264) encoder takes 4K30 from a surface and a lens streams 3840 × 2160 at 30 fps,
or records RAW video from a sensor at least 3840 wide (RAW video crops 4K from the raw). Video from the ISP
mode runs the camera on one 4K stream with no RAW beside it (with 10-bit HLG10 when **10-bit video** is on, and averaged
trilinear downscaling on screen so the preview stays clean without aliasing shimmer). A lens without a 4K stream records 1080p
and says so; with **Enhanced** stabilization, videos stay 1080p (Resolution shows it). Bitrates: Low 30, Optimal 50, High 80 Mbit/s
(Flat 45 / 75 / 110). Every 10 s of a recording the drawn and encoded frame rates, bitrate, drops, heat, battery and the GPU's
time per stage are kept, protected by `ThermalLadder`, and **Share device report** includes them with the phone's 4K capabilities. iOS not ported.

## Enhanced stabilization (Android)

**Settings › Video stabilization › Enhanced** (until 2026-12-13 the experimental *Save motion data with videos* and *Stabilize after recording*, which load as Enhanced with Saved files at *Original + stabilized*) records motion data and steadies the video after recording; OIS stays on while recording:

- The video records the **whole 4:3 viewfinder** (1920 × 1440, or 1440 × 1920 upright) instead of the 16:9 slice, so the stabilizer has generous vertical headroom while keeping 88% horizontal sharpness.
- Beside it, a `.motion` file of the same name goes to `Android/data/app.rawboy.camera/files/motion/` (reach it with `adb pull` or over USB): the gyroscope (uncalibrated with drift estimates, at its highest rate, 400 Hz on the Pixel 9 Pro) and accelerometer, every camera frame's timestamp, exposure, rolling shutter skew, focus, active lens and crop, the lens stabilizer's shift samples where the lens reports them (Pixel 9 Pro: the telephoto only), and which frame went into the file at which time — written on a dedicated background I/O thread so the GL render loop never blocks on storage flushes. Its header holds the lens's calibration (intrinsics, Brown-Conrady distortion, pose) and recording metadata (`fps`, `bitrate`, `flat`, `horizonLock`). Format: `capture/MotionFormat.kt`; `python3 tools/motion/dump.py <file>` summarises one.
- A thin white frame over the viewfinder shows the 16:9 video Enhanced keeps (88% of the long side, centred; the steadying moves it, so it is a guide).
- The gyroscope runs while video mode with motion data is on (not only while recording), so the file starts half a second before the video's first frame.
- When a recording stops, a steadied **16:9** copy (`1920 × 1080` or `1080 × 1920`) is rendered from the motion data in the background (`VideoStabilizer` stream-reads `.motion` without loading the whole file into heap) and saved beside the video as `VID_…-stab.mp4` (preserving original bitrate, frame rate, and Flat colour tagging, with the original sound). The stabilizer uses the 4:3 → 16:9 vertical margin (`CROP_16_9 = 0.88`, preserving 88% horizontal resolution with 34% vertical stabilization headroom), subtracts uncalibrated gyro drift, applies full camera intrinsics (`fx, fy, cx, cy`) and Brown-Conrady `LENS_DISTORTION`, adapts smoothing during deliberate pans, resamples with a 9-tap Catmull-Rom bicubic shader (`MeshProgram`), and handles rolling shutter and OIS shifts. **Saved files** (under Enhanced): **Stabilized only** deletes the video and its `.motion` file once the steadied copy is saved, never before (if stabilizing fails or the app is closed first, the original stays and Gallery's **Stabilize** can try again); **Original + stabilized** (default) keeps both: the steadied copy is 8-bit, so a 10-bit Flat original keeps more room for grading. Optional **Horizon lock** (under Enhanced) uses the accelerometer gravity vector to level sideways camera tilt within the crop guard. Selfie videos aren't stabilized. Lenses whose optical stabilization can't report its movement (Pixel 9 Pro W, T2 and T3 with Optical stabilization on) are stabilized through a model of the lens (`OpticalModel`: a spring taking up 93% of small pitch/yaw turns within ±0.65° of travel, back to centre over 0.35 s; OnePlus 11 figures, not yet fitted to the Pixel), so the tremor it already removed isn't corrected twice. Message *Stabilized video saved* (or *Stabilized copy saved* with both kept) when done; logcat `RawBoyStab`.

## Viewfinder from RAW (Android)

Under **Settings › Viewfinder**, **Viewfinder from RAW** (off by default; shown only on phones whose profile allows
it, the Pixels with a Tensor chip for now) builds the viewfinder from the camera's raw sensor data instead of the
phone's processed preview. The camera then sends every preview frame twice: as before to the ISP's preview, and as a
RAW_SENSOR frame. The viewfinder decodes the raw frame on the GPU as the photo's decoder does (black and white
levels, lens shading map, white balance, the DNG's colour matrix), at half the sensor's resolution (one pixel per 2×2
block, about the screen's), and develops it with the same look. The aim: the viewfinder shows the photo's own data
and colours, with no per-lens calibration against the ISP's preview.

- Turning it on or off restarts the camera. Maximum-resolution lenses keep the ISP's preview (their raw can't share
  a request with the preview). Long exposures freeze it on the last raw frame while they run.
- Where the phone's profile allows (the Tensor Pixels), the camera then streams only the raw frames: the ISP's own
  preview stops, which saves its work and the viewfinder's extra redraws (30 frames a second, the raw's own rate).
- Logcat `RawBoyViewfinder` prints the fps every 5 s, and in this mode the raw upload time and frames copied/dropped.
- Not yet: full demosaic, the decoder's exact highlight blend (a simple blend to neutral stands in), hot pixels, the
  DNG warp's lens correction in the viewfinder (the develop applies it as before), iOS (AVFoundation streams no raw).

## Easy mode (Android prototype)

**Settings › General › Easy mode** (off by default) turns RawBoy Camera into a plain point-and-shoot,
for handing the phone to someone who just wants photos.

- **Shown:** the viewfinder (tap to focus, pinch to zoom, AF LOCK ✕ to let go), the lens buttons, RAW and Frames, the flash button
  (photo mode, phones with a flash or the selfie screen flash), Photo / Video, **Colour / B&W**, a bigger shutter (96 dp),
  the last photo and the selfie switch, and the Settings gear. Landscape: the lenses and Colour / B&W in a narrow column
  beside the shutter.
- **Colour** is Film mode on the default film stock (Yellow Portrait 400); **B&W** is Film + B&W on the default
  black and white stock (Yellow Mono 400) with the Yellow filter, both at the default Strength. The full camera's own look picks stay as
  they were.
- **Hidden:** the look menu, Film and B&W buttons, Exposure and Warmth, the manual controls and info readout, the Burst button,
  the timer and long exposure, the zoom buttons, grid, level and histogram, the focus ring's drag and loupe, and press
  and hold to see the photo without the look.
- **Forced while it is on** (the stored settings keep their values, so switching it off brings everything back as it was):
  no border, no random light leak, Exposure and Warmth 0, frame merging on Auto, no
  timer or long exposure, no subject tracking, no flat video or motion data. RAW (and its lossy JPEG XL choice), the frame and its options, size, JPEG quality, HDR gain map and grain
  stay as set outside Easy mode.
- **Settings** then shows only Language, Easy mode, Shutter sound, Geotag and QR codes (and the licences).
- Lighter as well: no histogram or level work, no tracking copies.

## Street mode and fast start (Android)

With RawBoy Camera set as the default camera, double-pressing the power button can open straight into **Street mode** (off by default; turn it on under **Settings › Power double-press opens Street**) — a pocket-ready single-frame camera built to launch momentarily and shoot without focus or burst-merge lag. It can also be opened from a pinned **Street** app shortcut, the **RawBoy Street** Quick Settings tile, or **Settings › Street mode**. A power-button double press always opens the camera ready to take a photo: video or LONG mode, Settings or the gallery left open from before are closed (Street mode opens instead where it is chosen). On a power-button double press (whether Street mode is enabled or off), the back **W** camera opens by default; **Settings › Power double-press camera** lets you pick **Selected camera** (any back lens such as `UW`, `W`, `T`, or `Selfie`) or **Last opened** (reopens whichever camera and lens were used last).

- **Instant start (all modes):**
  - **Cached lens fast-open** (`FastLensCache`): persists the target lens descriptor keyed by `Build.FINGERPRINT` so startup opens the camera in 1–2 IPCs instead of waiting ~1.7 s for full multi-camera discovery; remaining lenses, selfie camera, max-res MP and depth capabilities populate asynchronously after the camera is `READY`.
  - **Early camera open & LUT preload:** `CameraActivity.onCreate` calls `CameraController.preopen` and preloads the active film stock / LUT into RAM in parallel with Compose layout and EGL setup.
  - **Binary GL shader cache & instant frame-0 preview:** `GlProgramCache` persists linked GLES 3.0 binaries (`glProgramBinary`) across launches and lazily compiles optional shaders (`RawLinearize`, `Luma`, `Turn`, `Flat`, `Develop`). A tiny `FastPreviewProgram` draws the live camera frame on frame 0 (colour or monochrome) while the full look warms up, removing the black spinner.
  - **Queued early shutter:** pressing the shutter or a volume key while the camera is still opening queues one shot and fires automatically as soon as the first frame arrives.
  - **Off-lock DNG write & ART Baseline Profile:** single-frame 16-bit RAW captures copy the sensor plane and release `captureLock` before writing the ~24 MB DNG to disk; `baseline-prof.txt` pre-compiles the launch path.
  - **Startup telemetry:** logcat tag `RawBoyStartup` logs monotonic `+ms` milestones from `onCreate` through `firstVisibleFrame`, `firstLookFrame` and shutter capture.
- **Street mode controls:**
  - Uses Easy mode's **Colour / B&W** look (default colour film stock, or Film + B&W on the default mono stock), a 96 dp shutter, live shutter/ISO readout, and disables Photo/Video swipes, flash, burst merging, QR scanning, histogram, depth/portrait, HDR gain map and max-res without changing the stored full-camera settings. Tapping the **STREET** badge in the top bar switches straight to the full camera.
  - **Snap focus (zone focus):** `AF`, `1.5m`, `2.5m`, `5m`, `∞` (using `LENS_INFO_HYPERFOCAL_DISTANCE` where reported; `Near / Mid / Far / ∞` on uncalibrated lenses) sets `CONTROL_AF_MODE_OFF` + `LENS_FOCUS_DISTANCE` for 0 ms focus lag. Tapping the viewfinder still focuses temporarily (`AF LOCK ✕` returns to Snap focus).
  - **Min shutter speed:** `Auto` (30 fps preview floor instead of dropping to 1/15 s), `1/125`, `1/250`, or `1/500`, raising ISO to freeze motion and relaxing exposure cleanly if ISO hits sensor ceiling.
  - **Instant capture (ZSL):** lightweight 3-frame continuous RAW ring buffer (~65 MB RAM) on phones that support RAW streaming (`PreviewProfile.rawViewfinder`), with `CONTROL_ENABLE_ZSL = true` on other phones, plus shoot-priority `ShotSaver` pacing so rapid bursts don't contend with LibRaw decode (flushed immediately on pause/lock).
  - **Tap viewfinder to shoot** (optional): tap anywhere on the frame to take a photo immediately.

## Double exposure (Android and iOS, 2026-12-20)

On both **iOS** and **Android** (2026-12-20): a **chip beside the lens row** (portrait, right side; landscape: in the chip row after FX). Off it is a quiet icon; on it is amber with the blend (**Mix**, **Lighten**, **Screen**, or **Darken**), then "1/2" once the first shot is held. A tap switches it on (last blend, remembered when "Remember settings" is on; otherwise Mix) or off; a hold opens a menu with all four blends, a one-line note under each, and Turn off. The FX panel no longer has the row, and FX no longer shows a third dot. Held first shot: a "Mix · 1/2" capsule with ✕ beside the stock name (portrait) or under look/mode controls (landscape). Never turned on automatically at launch; not in Easy or Street mode on Android.

- The first shutter press takes a raw and keeps it in memory; nothing is saved yet. From then on the viewfinder shows the result: its linear copy of that moment (512 px) is blended into every live frame before the develop, using the same linear-light blend as the merge (`HeldBlend`: Mix, Lighten, Screen: `1 − (1 − a)(1 − b)`, or Darken: `min(a, b)`), so the look, film, grain and auto exposure see the merged picture as the photo's develop will. Switching blends changes it at once. It follows the phone: turned sideways between the shots, the held frame turns and is cropped as the merge crops it (the live parts the photo won't keep show on their own), and a selfie saved true over a back-camera shot is mirrored back. One extra draw of a small texture per frame on the GPU, nothing at all while no first shot is held; ✕ or leaving the mode drops the preview and its texture. While it shows, the viewfinder's copies teach nothing (preview calibration, raw metering).
- The second press takes another raw, lays both over each other in linear light through the shared `HeldBlend` (Android: `HeldBlend.blendRaw`; iOS: `HeldBlend.blendRaw` + `MergedDngWriter`) and saves one DNG, with the first shot's date, lens data and orientation, developed with the chosen look like any shot.
- While the first shot is held, a capsule by the stock's name (sideways: under Film and B&W on Android, under PHOTO in the mode column on the iPhone) shows the blend and **1/2** (**Mix · 1/2**). ✕ drops the first shot.
  - **Mix**: the mean of the two, each at half strength, as two exposures on one frame of film at −1 EV each. Less noise than one shot (`effectiveFrames = 2`).
  - **Lighten**: the brighter of the two at each point, for a figure against a bright sky or lights over a scene.
  - **Screen**: `1 − (1 − a)(1 − b)` in linear light (inputs capped at white, below-black noise kept so shadows aren't lifted; `effectiveFrames = 2`). Soft brightening without blown highlights, good for lights and silhouettes.
  - **Darken**: the darker of the two at each point (`min(a, b)`), good for bright backgrounds such as sky.
- The second shot may come from another lens or the selfie camera: its raw is laid over the first's as the viewfinder
  showed it (turned upright, centre-cropped to the first's frame and scaled, colour sites, black/white levels and white
  balance moved to the first camera's; Android also swaps the lens shading). The two lenses' colour matrices aren't
  reconciled (only white balance) and a larger raw is resampled without an anti-alias filter. Turning it off drops the
  first shot. The frames aren't lined up: a double exposure is meant to differ.
- No flash or full sensor resolution while it is on. On Android each exposure uses burst merge (RAW stack, from the ZSL ring buffer when it runs and Exposure is 0, without highlight bracketing) according to the Burst setting, while ISO and shutter by hand wait; on iOS burst merge does not apply and ISO/shutter by hand and locked exposure stay in force. iOS shoots both frames as 12 MP Bayer raws (ProRAW is already demosaiced), as LONG's Sky preset does, and turns ProRAW back on afterwards.
- Not tried on a phone yet: the preview against the saved photo (brightness, digital zoom, sideways, Screen/Darken live blend), the merged shot's exposure and white balance, and iOS's one-frame Bayer capture.

## Self-timer and long exposure

On **Android** the self-timer is behind **Settings › Experimental › Self-timer** (off by default) and then set in the **FX** panel (photo modes only). Long exposure is the **LONG** mode, beside **PHOTO** and **VIDEO** (2026-12-19, out of Experimental, laid out like the iPhone's).

- **Timer**: Off, 2, 5 or 10 s. The shutter (or a volume key) then counts down over the viewfinder before taking the shot, so the phone can settle; pressing the shutter again cancels. It also applies to burst-merged and long-exposure shots, and is off in video mode.
- **Long exposure (Android)**: **LONG** in the mode switch (never remembered: the camera starts in PHOTO; not in Easy or Street mode; swiping right on the shutter area goes back to PHOTO). Upright, a capsule beside the stock's name shows the preset and length (**Water · 5s**); a tap opens a panel over the bottom of the picture, like the stock tray, with the presets and **5, 10, 30, 60 s**, and a one-line note on the preset. Sideways the capsule sits under the Film and B&W buttons and opens the same panel. A newly picked preset brings its own length (Water 5 s, Trails 30 s, Remove people and Night 10 s). In LONG mode the flash button hides and the flash waits, and so do ISO and shutter by hand (the values come back in PHOTO). The camera keeps the preview's exposure and white balance locked and shoots frames back to back for that long, folding each into one raw as it arrives (`long_exposure.h`; fixed per-pixel RAM independent of frame count, about 48 MB at 12 MP). The presets (ported from the iPhone's on 2026-12-19): **Water** gives the mean of the frames (smooth water and clouds, less noise, like an ND filter); **Trails** keeps the brightest value of every frame (light and star trails); **Remove people** keeps, for every pixel, the value most frames agree on, so people and cars that cross the frame in a minority of the frames drop out (frames of at most 1/4 s so a passer-by stays distinct); **Night** is the same outlier-rejecting mean with frames up to 0.5 s, for a night scene where planes or headlights would otherwise leave streaks. Remove people and Night need about 170 MB more at 12 MP (14 bytes a pixel), so phones under 6 GB are offered Water and Trails only (a stored choice stacks as Water there). The shutter stops it early and keeps the frames taken so far. Each frame is exposed by hand, not by AE (which stops at 1/30 s): up to 0.5 s a frame, with the ISO lowered to match, and a dark scene lifted by up to 4 EV towards a normal brightness; Exposure raises or lowers the picture in the develop. The result is an ordinary raw, so it is developed with the chosen look and saved as DNG and JPEG like any shot. Except for Trails, each frame is lined up on the first (a whole-pixel, Bayer-safe global shift found on a grey pyramid, `alignMicroShake` in `long_exposure.h`) unless the viewfinder's **Tripod** switch is on, so small hand shake when braced doesn't blur static edges; it doesn't correct rotation, so a tripod still gives the sharpest picture. Not yet tried on a phone. Not at full sensor resolution (the capsule dims and the shot is a single frame).
- **Long exposure (iOS)** adds **LONG** beside **PHOTO** and **VIDEO** (always off on launch so everyday ProRAW shooting is untouched). The choices stay off the picture. Upright, a second capsule beside the film's name shows the preset and duration (**≈ Water · 5s**); a tap puts the presets in that row, then the durations (**3–30 s**, **‹** goes back), and a duration closes it. Sideways the **LONG** capsule reads **LONG · 5s ›** and opens a card with both rows beside it, over the picture's edge until a duration is picked. A tap elsewhere or another control closes either. When the phone stays in the hand (CoreMotion) a short note above the lenses suggests resting it on something: at most once a minute and three times a launch, never again once tapped. **Water** and **Night trails** run live at 30 fps on the GPU (`LongExposureAccumulator`, Apple Log → 10-bit HLG → SDR fallback, ~1080p video resolution) showing the evolving exposure live through your chosen film look, then open a post-capture **Smooth / Trails / Hybrid** look picker (**Discard** there, or a swipe down, asks first) before writing a 16-bit Linear RGB Rec.2020 DNG (`LinearDngWriter`) + JPEG and immediately freeing GPU textures. **Sharp subject** (Water and Night trails, only when a subject is being tracked as the shutter is pressed; nothing extra on the capture screen): exposure and white balance are locked for the shot, a few frames are kept (up to 5 spread over the duration plus a recent one; fewer or none when memory is short), and afterwards Vision cuts the tracked person out of each. The sharpest moment with a face is taken, and only the face and what held still at that instant (the frame is compared with the next one), so moving hands or a spinning hem blend into the long exposure with a soft edge; where no following frame tells what held still, the whole person. The result sheet then has one **Sharp subject** switch (on) to compare, and the person is mixed over the look in the preview, the DNG and the JPEG; without a person there is nothing new on the sheet. The frozen person comes from one frame, so it is noisier than the averaged background. With a subject tracked in **Sky**, **Remove people** or **Night steady**, a short note says Sharp subject works in Water and Trails. **Sky**, **Remove people**, and **Night steady** chain 12 MP Bayer RAW brackets at base ISO (up to 1 s/frame in dark scenes, respecting manual ISO/shutter and locked AE) with an optional **−2 EV** static highlight-protection toggle (two `−2 EV` tail frames recovering bright lamps/sky into 16-bit extended CFA DNG space), streaming into `LongExposureStacker` (`Average` for Sky, 2-cluster majority `SigmaClip` for Remove people / Night steady, with Bayer-safe 4-level grey pyramid micro-shake alignment). Peak RAM stays independent of frame count (~54 MB at 1080p for the 30 fps GPU accumulator; ~48 MB `Average`, ~168 MB `SigmaClip`, plus ~72 MB during `−2 EV` highlight tail at 12 MP for Bayer; low-memory devices automatically fall back from `SigmaClip`/highlights to `Average`). The screen stays awake (`IdlePolicy.tripod`), and tapping the shutter again (or reaching critical heat) stops cleanly and keeps all frames captured so far.

## Battery (Android, 2026-12-06)

What the camera stops doing when it isn't needed. Started by a sightseeing day on the Pixel 9 Pro (RawBoy Camera 25% of
the battery: 25 min on screen, 43 min in the background, with raw viewfinder, ZSL burst and lossy DNG on).

- **Lossy DNG while charging:** see Settings › Lossy JPEG XL DNG › Compress while charging above.
- **Settings and the gallery stop the camera's stream** (`CameraController.holdPreview`): the viewfinder isn't drawn
  under them, and now the sensor, the ISP and the raw copies stop too. The session stays open, so the viewfinder comes
  back at once; the ZSL ring is emptied (its frames would be stale). Never in the middle of a capture or a recording.
- **One RAW copy for the raw viewfinder and the ZSL ring:** a frame pushed into the ring is uploaded by the raw
  viewfinder from the ring's own memory (`RawRingBuffer::pin`, `RawPreviewFrames.offerShared`, `RawRingShare`), not
  copied a second time (25 MB a frame).
- **ZSL burst ring at 15 fps** (`CameraController.RING_STRIDE`, every 2nd streamed frame; Street's 3-frame ring keeps
  every frame): half its copies, and its 8 frames span ~0.5 s. The frames in between go to the raw viewfinder.
- **Idle** (`IdlePolicy`, `IdleClock`): no touch, key or movement (the tilt changing by 3°) for 10 s empties the ZSL
  ring and stops filling it; 60 s dims the screen to a quarter; 90 s stops the camera's stream (the viewfinder keeps its
  last frame) and lets the screen turn off at the system's timeout. Half those times (5, 30, 45 s) when the phone is
  getting hot (thermal status SEVERE or above; LIGHT until 2026-12-13) or in Battery Saver; a stage once reached holds when the phone cools. A
  touch, a key, picking the phone up or plugging the charger in or out brings it all back. Never while recording,
  capturing, counting down the self-timer or in a long exposure; the clock starts over after them. A shot right after
  the ring was idle falls back to a normal burst, as an empty ring always did.
  - **Tripod** (Settings › Viewfinder, off by default, not saved): no stages at all, until you leave the camera.
  - **Stay awake on the charger** (Settings › General, on by default): plugged in (charging or held at a battery
    limit) nothing winds down. If the phone gets hot (SEVERE) while it sits idle there, the stages run from that
    moment, with no message (as on iOS).
- How to measure: `adb shell dumpsys batterystats --reset`, a session, then `adb shell dumpsys batterystats --charged
  app.rawboy.camera` (wake lock `RawBoyCamera:save`, foreground service and camera time). Logcat `RawBoyCamera`:
  `DNG rewrite ... onScreen=... in N ms`, `lossy DNG waits for the charger`, `DNG compress job: N compressed`, `preview
  held (covered)`, `idle: ...`; `RawBoyViewfinder`: `raw viewfinder: ... copied N, shared N, dropped N`.

## Heat in photo mode (Android, 2026-12-13)

Photo mode now reacts to heat the way the iPhone does (a recording keeps its own `ThermalLadder`, under Video). The
camera watches the phone's thermal status and, on Android 11+, its 10-second headroom forecast while it is on screen;
the hotter of the two sets the level, which goes up at once and comes down only after 10 s lower.

- *Serious* (thermal status SEVERE, or a forecast past 0.95): nothing shows and the picture stays as it is (since
  2026-12-13, as on iOS: a warm phone is ordinary use). LIGHT and MODERATE change nothing either.
- *Critical* (status CRITICAL): the screen draws at most 24 frames a second, the photo viewfinder leaves out grain,
  halation and bloom, and shots wait as DNGs instead of being developed while the camera is on screen (the
  status line reads **N waiting for the phone to cool**); a shot already decoded still finishes. Leaving the camera or
  cooling down develops them. The DNGs stay hidden from the gallery until their develop, as during any develop.
- *Shutdown* (EMERGENCY or SHUTDOWN): as critical, with **Phone is too hot: the camera may stop**.
- Photos keep full quality: only the viewfinder is lighter. **The phone has cooled down** shows when it is back.
- How it works: `capture/ThermalPolicy.kt` (pure, a port of iOS's `ThermalPolicy` without its recording rules; JVM
  tests in `ThermalPolicyTest`), `capture/ThermalMonitor.kt` (status listener + headroom polled every 1 s while warm,
  5 s otherwise), `ViewfinderRenderer.maxScreenFps` with `gl/FramePacer.kt` (30 → 24 drops every fifth frame),
  `ShotSaver.setThermalHold`. Debug builds: `thermal-debug.txt` in the app's external files dir with `serious`,
  `critical` or `shutdown` forces a level (read when the camera comes to the front). Not checked on a phone yet.

## Idle power saving (iOS, 2026-12-12)

A camera nobody is using winds down (`capture/IdlePolicy.swift`). The time counts from the last touch, key press, move of
the phone (tilt changing by 3°), charger plug or unplug, or new QR code.

| Without use | Warm phone or Low Power Mode | What happens |
|---|---|---|
| 30 s | 15 s | The viewfinder and the camera (not with ISO and shutter by hand) slow to 15 fps |
| 60 s | 30 s | 10 fps, the screen dimmed, no face or QR detection, the histogram stands still |
| 90 s | 45 s | The viewfinder, geotagging and most of the motion sensor stop (the camera session stays, for the buttons); the last frame stays, darker, with **Tap to continue** |

- **Waking:** touch the screen, press a volume button or the Camera Control, move the phone, or plug the charger in or
  out. A touch or press on the dimmed or sleeping camera only wakes it. ISO, shutter, white balance, the locks, the lens,
  the zoom and the mode are as you left them.
- **Never** while recording or finishing a video, saving a photo, opening the camera or switching lenses, tracking a
  subject, with a finger on the screen, with the manual panel open, in Settings or the gallery, collecting tuning data,
  or mirroring the screen.
  With VoiceOver or Switch Control the viewfinder only slows: no dimming, no sleep.
- **Tripod** (Settings › Viewfinder, off by default): no dimming or sleep, until you leave the camera. A white
  **Tripod** pill under the eye button shows it is on.
- **On the charger** (power bank too) nothing winds down while **Stay awake on the charger** (Settings › General, on
  by default) is on. If the phone gets hot (*serious*) while it sits idle there, the stages run from that moment,
  with no message.
- **Auto-Lock:** the phone doesn't lock while recording or saving, on the charger with that switch, or with **Keep screen
  on**. Otherwise, and in the gallery after 90 s, the phone's own Auto-Lock applies, even if it is shorter.

## Never lose a shot (Android, 2026-12-13)

- **A failed develop keeps the raw.** With RAW off the raw lives only in a temporary file until the JPEG is made; if
  the develop fails (out of memory, a GPU or encoder error) the plain DNG is saved in `Pictures/RawBoy Camera/RAW` instead
  of being deleted ("Could not develop IMG_…: … Its raw is saved in RAW."). A lens without RAW saves the phone's JPEG
  undeveloped. With RAW on nothing changes: the DNG is already in the gallery.
- **Gallery save failed** (storage full, MediaStore error): the file waits in the app's own storage (`files/unsaved`) and
  the status line shows **N unsaved · Retry**. Tap it, or come back to the camera: it tries again by itself.
- **After a kill or crash:** raws that were still waiting for their develop are saved as plain DNGs on the next start
  ("Recovered N unsaved shots from last time").
- Code: `UnsavedShots.kt`, `ShotSaver.failed`.

## Never lose a shot (iOS, 2026-12-11)

How RawBoy Camera on iPhone keeps a photo it has already taken.

- **Shots live on disk from the shutter.** The raw is written to `Application Support/Unsaved/queued` as soon as it is captured; the finished DNG and JPEG wait in `Unsaved/ready` until Photos has them. After a crash or a kill the leftovers are picked up on the next start ("Recovered N unsaved shots from last time").
- **Order:** raw on disk, develop, DNG to Photos, then JPEG. If the develop fails, the plain raw is saved instead (the DNG is the file that matters). The queue is bounded (8 shots, at least 500 MB free); past that the shutter says why instead of taking a shot it cannot keep.
- **Photos save failed** (access denied, library full): the files stay and the status line shows **N unsaved · Retry**. Tap it, or come back to the app: it tries again by itself. Videos too ("Could not save the video… tap Retry").
- **Background:** no develop runs in the background (the GPU is not available there); a develop cut off by leaving the app is queued again (up to 3 tries) and one background task covers the save of a queue run.
- **Interruptions:** a call, Siri, another app using the camera or a media-services reset stops a recording, shows "Opening camera…" while interrupted and restarts the session when it ends; other runtime errors show the failed state.
- **Smoother viewfinder, less work:** the screen pass runs only when a camera frame, setting, loupe, zoom or size changed (and at least four times a second), the 512 px base readback reads a copy made in the same GPU pass (no more mixed frames and AE flicker), the gallery keeps only the last 24 session pictures in memory, and the subject tracker's grey copy is made off the camera queue.
- **Video survives a crash:** the recording is a fragmented MP4 (an index every 2 s) in `Unsaved/recording`; if the app is killed or the battery dies mid-recording, the next start saves what plays ("Recovered a video from last time") and drops what doesn't. Not yet checked on a phone with 10-bit HEVC.
- **Heat (iOS):** at *serious* (the phone's thermal state, or camera system pressure from temperature) a
  thermometer shows by the shutter and the video viewfinder slows to 24 fps; the picture stays as it is and there is
  no message. (The photo camera and viewfinder always run at 24 fps, drawn at 75% of the screen's pixels and without
  the viewfinder's colour denoise, to stay cool; photos are not affected.) At *critical* the photo viewfinder also drops grain, halation and bloom, a red
  warning shows and shots wait to be developed; at *shutdown* a recording is finished and saved (also one that runs 20 s
  while critical), and a new one won't start. Video keeps its chosen frame rate; photos and recordings keep full
  quality. Levels come up at once and go down after 10 s. Camera pressure from the battery is not treated as heat at
  *serious*, nor from peak power alone at *critical* (battery stress there keeps the full protection). Every change of the level or its source is logged.
  When the camera can't run at all on an overheated phone (iOS stops it, or it fails to start at *critical*), a red
  card says so instead of an error, and the camera starts again by itself once the phone cools.
- Not yet checked on a phone: the background and interruption behaviour, a denied Photos permission, 48 MP ProRAW memory and disk use, the viewfinder cadence in low light and in video.
- **Second round (2026-12-12):**
  - Shots taken within the same second get distinct names (`IMG_…_2`).
  - A recording whose writer failed (disk full, encoder error) keeps what was written instead of being deleted.
  - Frames the GPU failed to render are not written to the video or used for metering.
  - A lens or mode switch waits up to 2 s for a shot still being captured.
  - After a session error the camera restarts by itself (twice at most).
- **Battery (iOS, 2026-12-12):**
  - The gallery open for more than 20 s stops the camera, motion and location. Closing it starts them again, which takes a moment. AE/WB LOCK (iOS: the WB lock), AE LOCK and the focus point are released.
  - The viewfinder no longer redraws a still picture while no frames arrive, and pauses during an interruption.
  - Video mode draws at 30 fps.
  - Geotagging uses ~10 m accuracy.
  - The gallery scans Photos only while it is open.
  - The gallery decodes pages at screen size, so zoomed in they are a little softer.

## Messages (iOS)

All messages show at the bottom of the viewfinder, above the lens buttons (above the film tray or the QR bar when one
is open), never over the shutter or the sliders. The top is left to the lock chip and the histogram. There are three levels:

Each message is a dark card; its level shows as a thin bar on the left, and its state as an icon.

- **Info** (no bar): "Copied", "Video saved", "Recovered a video". It goes by itself after 2.5 s; a tap hides it
  sooner. A newer info replaces it.
- **Warning** (orange bar): the camera paused by another app or a call, little free space or a low
  battery for recording, no microphone or location access. It stays while the state lasts or until tapped away.
- **Critical** (red bar, with a vibration): the phone very hot, a recording stopped, a photo or video not saved, a camera
  error. It stays until its ✕; a photo or video Photos refused has **Retry** on it.

A message about a state with its own indicator repeats that indicator's icon: the thermometer on the shutter's badge. Two cards show at most, critical above warning above info; the rest wait
their turn. A newer message about the same state replaces the older. The lock chip stays yellow.

**Manual controls on Android** (2026-12-13, a port of the iPhone's panel; `ui/ManualPanel.kt`). The button with
three sliders right of the stock name opens them over the bottom of the picture (the lens buttons, zoom and QR chip step
aside; a tap on the picture or the button closes them; the stock tray and the panel take turns). The values, dial, usual
values, lock buttons and AUTO behave as on the iPhone above. The Exposure and Warmth sliders stay under the picture.
- **ISO and SHUTTER** (photo mode, a lens with RAW, flash off, not Easy or Street): setting either holds both
  (`capture/ManualExposure.kt`). The viewfinder streams them with AE off (`CameraController.setManualExposure`); a time
  longer than 1/15 s streams at 1/15 s with the ISO raised to make up the light, and what the sensor's highest ISO can't
  is added digitally, so the picture keeps moving and shows the photo's brightness. The develop holds the exposure it had
  when the hand took over (as AE LOCK does), so a darker or brighter setting stays so in the viewfinder and the photo. The
  photo (single frame or burst merge, every frame alike) is exposed at the set values; the ring buffer, long exposures
  and viewfinder calibration are skipped meanwhile. Exposure goes to 0 and is off while they are held. With the flash
  on, in video and on a lens without RAW they wait, and the dials show the camera's own values.
- **WB** (photo and video): kelvin 2000-10000 K in 100 K steps with the tint the camera's white had; **LOCK** holds the
  white as it is. Android keeps the camera's auto white balance running and develops the frames and the photo at the set
  white instead of the as-shot one (`capture/ManualWhite.kt`, `ShotDevelop.withWhite`); the DNG keeps the camera's own
  as-shot white.
- **AE LOCK** is the lock under EV; it locks the exposure only now (`CONTROL_AWB_LOCK` stays off).
- **Over a switch:** ISO and shutter, white balance and Exposure stay over a lens, selfie or photo/video switch; a lens
  that can't take the set ISO or time uses the nearest with a note, and the wanted values come back on a lens that can.
  AE LOCK lets the new lens meter for about a second (4 analysed frames), then locks again.

**Info readout and lock chip** (iOS; Android below). The centre of the top bar always reads the next photo's shutter speed, ISO and
white balance (`1/125 · ISO 100 · 5200K`); no setting hides it. A tap on a value opens the manual controls at it
(shutter, ISO or white balance; in landscape they stand in one capsule at the top of the picture). Values you hold (AE LOCK, ISO and shutter by hand, a locked or set white balance) are
yellow with a **✕**, which returns ISO, shutter, EV and white balance to auto (focus stays). The readout is always on
screen: in photo and video, with the manual controls open, during swipes, while recording and saving. In portrait the
recording timer, **Saving…** and **Retry** stand next to the flash button; sideways, left of the readout. The viewfinder has one
top row: the eye button, one chip and the histogram. The chip reads **AE/AF LOCK**, **AF LOCK** or **TRACKING**.
*Android:* upright the readout stands in the middle of the top bar (2026-12-25), with Exposure on a second line when it is
off 0; sideways it is a pill at the top middle of the picture (outside Easy and Street modes; Street keeps its corner
readout). The one chip stands at the picture's top left, the histogram at the top right. **AE/AF LOCK ✕** releases focus and AE LOCK together. The Settings switch
*Shutter speed and ISO* is gone. A RAW
button that reads **ProRAW**, or VoiceOver on it, says when the format
being recorded isn't the chosen one.

**Swipes** (iOS; Android has the same up/down swipe and ruler, the shutter mode included). A drag on the picture takes its direction after the first 16 points, as you see the screen, however
the phone is held. **Up or down** is Exposure: brighter or darker in thirds of a stop (−3 to +3). A ruler down the right
edge (from under the histogram) shows it while the finger is down and a second longer: a yellow mark with the value
stays at its middle and the ticks move with the finger (so higher values wait below), fading away towards the top and
the bottom, with a light tap under the finger at each step and a stronger one at 0. Off zero the readout starts with a
yellow **+⅔ EV**. Over an open dial the ruler ends above the panel. With
ISO and shutter set by hand the same drag changes the **shutter** instead (up is longer) and ISO stays. **Sideways**
steps the film: in portrait the name under the picture slides the way the finger went (a pick in the tray: the way it
lies in the list) and its family and note show under it for a moment (with Reduce Motion the names fade); sideways the
name under the lenses changes, or the tray's note line while it is open. Swipes are off
while the stock tray is open, while the eye is held, with two fingers on the picture and while recording; a drag that
starts on the focus ring moves the focus.

**The viewfinder's zone** (iOS; Android since 2026-12-13, `PortraitGeometry`). Held upright, photo and video use the same 3:4 zone: the eye, chips, histogram,
ruler, stock tray, lenses and notices stay where they are when the frame's shape changes, and the 9:16 video picture
grows past the zone, under the buttons. Sideways they lie on the picture, between the two columns. The grid, level,
focus ring and loupe follow the picture.

**Settings** (iOS). The first page is a short list, each row with its own page, and **Done**:

| Page | Settings |
|---|---|
| **Photo** | Film: Look strength, Grain. Effects: Effects button on main screen, Random light leak (with Frequency and Short-side sprockets while on), Photo shape, Frames. Shooting: Instant capture, Burst merge (its page: mode, Burst frames, Highlight bracket), Range (DR) (its page: DR curve, Local tone), Night hint |
| **Video** | Resolution (1080p / 4K, where offered), Video quality, Frame rate, Video stabilization (with Saved files and Horizon lock under Enhanced); the active format, such as `1080p · 30 fps · HEVC 10-bit` (Debug builds: capture tier, camera format, fake heat) |
| **Viewfinder** | Grid, Level, Histogram, Smudged lens warning (iOS 26); Zoom mode, Track subject after tap, QR codes; Tripod |
| **Saving** | Save to; What to keep (Photo / RAW / Photo + RAW), RAW (its page: Format, Compress (JPEG XL), Embedded preview); HEIC instead of JPEG, Quality, Smaller photos; Geotag |
| **General** | Interface language, Shutter sound, Keep screen on, Stay awake on the charger, Remember camera & settings, Show cameras without RAW, Reset settings |
| **Help** | The help topics |
| **About** | Credits, Open-source licences, Tuning (collect and share tuning data) |

**Keep screen on** (Settings › Viewfinder on Android, General on iOS; on by default): the phone doesn't lock by itself while the camera is on
screen. Leaving the app gives the phone its own auto-lock back. While recording it never locks, whatever the setting.
RawBoy (Pro) and RawBoy Auto show their messages the same way, under the top bar.

## Blown highlights (iOS)

Shots decoded by the Camera (`rb_open_black` with `exactBlack` and a negative pedestal) find each channel's real clip from the pixels (`engine/src/main/cpp/clip_plateau.h`): merged and DR shots clip every channel at one lower raw level, which white balance turns magenta, and the highlight blend then pulls blown pixels to neutral from that level. Host test: `tools/clip_plateau/run.sh`.
