**Safer packing in the Pack tab (RawBoy Desktop for Windows, 2026-12-28)**

- Raws with the same name packed at once into one folder can no longer overwrite each other's DNG when RawBoy works without its native engine.
- With **Move raws to the Recycle Bin** on, a raw only goes there once its own DNG is found whole on the disk. If it isn't, the raw stays and the list says so.
- **Stop** also gives up a file that is just finishing: no DNG, no empty folder. If the DNG already has its name it stays, and so does the raw. Quitting right after a Stop no longer takes five seconds.
- Files added at the very end of a run wait for the next one instead of being packed unseen.
- **Clear finished** during a run no longer sets the progress, the saved megabytes and the final message back.
- **Preview** shows the packed DNG, also when its raw is in the Recycle Bin. **Pack Again** is only offered while the raw is there.
- A raw that went back to the cloud before it was packed isn't tried again until you choose **Retry**, which reads it anew once it is downloaded.
- The "export finished" notification of Pro and Auto no longer gets lost, or comes at the wrong time, while Pack is running.
