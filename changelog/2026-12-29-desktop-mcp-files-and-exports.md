**Claude can import clips, manage projects and export videos (RawBoy Desktop for Mac, 2026-12-29)**

- **Settings › Claude** is now in the released app too. *Let Claude edit* stays off until you switch it on.
- Claude can use only folders you allow, and files already in the project. For a new folder the Video window asks on one line (*Allow* / *Don't Allow*, the whole path in the tooltip); **Settings › Claude › Approved folders** lists them with **Remove**. The whole disk, your home folder as such, `~/Library`, macOS's own folders, libraries such as Photos' and hidden folders can't be allowed.
- New tools: `rawboy_find_media` lists videos, photos and sounds in a folder, `video_import` puts them into the project in one undo step, `video_project` starts, opens and saves projects without ever dropping unsaved work, and `video_export` writes files for YouTube, Shorts, Reels, TikTok and Patreon or with settings of its own, with captions, chapters, a cover picture, a preview or a copy without music.
- Claude's exports never replace a file (*Name 2.mp4* instead), go through the same cover checks as yours, and go on when another project is opened. Every export in the Export panel's list now has its own **Cancel**.
- Dropping clips and sound files on the timeline together is now one undo step instead of several.
