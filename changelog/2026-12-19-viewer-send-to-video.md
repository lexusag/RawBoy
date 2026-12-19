**Send videos from RawBoy Viewer to Desktop Video (Desktop, Viewer, 2026-12-19)**

- RawBoy Viewer's right-click menu and Photo menu have **Send to RawBoy Video** for the selected videos: RawBoy Desktop switches to Video mode and adds them as clips at the end of the timeline (a folder adds the videos inside it).
- Code: `DesktopModel.handle(link:)` (`rawboy-desktop://video?path=…`), `addToVideo`, `videoFiles(in:)`, `DesktopHandOff`.
- Browse mode's RawBoy Viewer package pin moves from 0.6.11 to 0.6.12 (`ios/project.yml`, `ios/viewer-source.sh`), the release with Send to RawBoy Video.
