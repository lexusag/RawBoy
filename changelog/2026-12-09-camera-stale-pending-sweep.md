**RawBoy Camera: leftover ".pending" DNGs are cleaned up (Android, 2026-12-09)**

- A save killed with the app (or whose last step never ran) left its DNG marked pending in MediaStore: invisible in the gallery, but ~25 MB each in Storage cleanup. On the first start of the process, Camera now deletes its own pending images and videos older than an hour (`MediaStoreOutput.deleteStalePending`).
