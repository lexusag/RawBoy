# RawBoy Camera design system (iOS)

`RawBoy PhotoCam.figcraft` is the design file, made with FigCraft (an interface design app: pages, frames,
components, variables). Open it in FigCraft. PNG exports are `00-design-system.png` and `screens/`, icons in `assets/`.
The source of truth is the code in `ios/Camera`; the file follows it.

Pages:

| Page | Content |
|---|---|
| 00 Design System | colours, type, components |
| 01 Viewfinder | photo, film list, video recording, manual controls |
| 03 Screens | frames, licences, about, gallery, viewer, info |
| 04 Flow | flow between screens |
| 07 Notifications | message levels, placement, the message catalogue |
| 08 UX principles | layout and interaction rules |
| 09 Manual row | manual controls: the dial, its values, auto and locks |
| 15 Info panel | readout, histogram and lock chip: rules, sizes, iPhone SE, worst case |
| 16 Settings | short root list with subpages; row names and hints come from the code; "How to use" |
| 17 Swipes | vertical swipe (EV; shutter in full manual), film swipe with the animated name |
| 18 Fixed zones | the controls keep their places whatever the frame is (photo 4:3, video 16:9) |
| 19 Idle | idle power saving: the Tripod mark, dimmed and sleeping viewfinder |
| 20 Landscape & video | landscape: picture at full height, two narrow columns; portrait video: 9:16 under the controls |
| 21 B&W toggle | B&W beside the shutter; sideways a chip beside the film name |
| 22 Timelapse | partly in code: quick timelapse, editor, export, gallery, free space. Not in code: Interval, RAW, SSD, JPEG XL frames |
| 23 Tracking | subject tracking: tap to track, states and settings |
| 24 Photo editing | proposal, not in code: Edit in the gallery viewer, Look / Light / Color / Crop, RAW only |
| 25 Film effects | FX button beside the shutter: light leak and frame panel, dots, Effects section in Settings; landscape chips |
| 26 Video stabilization | stabilization button: on / off / recording, both orientations |
| 27 Manual panel | manual panel over the picture, video and photo |
| 28 Merge button | Burst merge button beside the flash (On, Auto, Off, capturing, saving, unsaved), seconds on the shutter, "Hold still" |
| 29 LONG controls | LONG mode: preset and duration in the film name row, both orientations |
| 30 LONG sharp subject | LONG: tracking chip and the result sheet |
| 31 Night photo | partly in code: capsule, series, messages. Not in code: landscape button, Settings section, Help topic, moon mark on the thumbnail |
| 32 Deeper RAW (DR) | partly in code: DR column and pill, Off / Auto / +1 / +2. Not in code: notices, badge, Night + DR, Settings and Help |
| 33 Double exposure | chip in the lens row, hold menu with four blend modes |
| 34 Stacking ring | how many frames are merged: ring and badge on the shutter |
| 35 QR code | QR bar above the lens row: link and email variants, rules |
| 36 Overlays | grid, focus loupe, photo shape shading |

PNG exports in `screens/` are named after the page numbers.

Setting up FigCraft and its MCP server for Claude Code (macOS, Windows): [FIGCRAFT_SETUP.md](FIGCRAFT_SETUP.md) (in Ukrainian).

## Rule: keep the design system current

A change to how RawBoy Camera on iOS looks (a new screen, a new component, a new look for an existing one) is drawn here first, then coded. Bug fixes, crashes, heat, texts and anything else that leaves the look alone need no design step.

Ask before editing the `.figcraft`: it is an archive, so git can't merge two versions.

Any new or changed UI first becomes (or updates) a component on page 00 Design System; screens then use instances of it, with fills bound to the RB Tokens variables and text bound to the RB text styles. No one-off copies. Update this file's page table and the `.figcraft` in the same change as the code.

Not committed: local backup copies of the file and `ref/` (reference screenshots from a phone).

## Still open

- Pages marked "partly in code" or "proposal" above show UI that is not built; captions on those frames say so.
