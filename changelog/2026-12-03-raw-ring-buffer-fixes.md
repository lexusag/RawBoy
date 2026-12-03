**Camera: RAW ring buffer reliability and lifecycle fixes (Android, 2026-12-03)**

- Fix a possible crash when the continuous RAW ring buffer starts mid-session (e.g. Auto burst entering low light) by sizing the RAW `ImageReader` for streaming on raw-streaming-capable phones.
- Fix cancellation cleanup in zero-shutter-lag burst merges so the native merger and ring buffer pause state cannot leak, and guard progress easing with structured concurrency.
- Reject stale ring buffer frames relative to the latest preview timestamp, keep `streamStamps` when stopping RAW streaming so in-flight frames don't contaminate the next still, and pause ring refilling briefly after Android low-memory trims.
- Fall back to a normal burst when hardware or dual-pixel depth capture is active so depth maps are preserved, add defensive null checks in the ring buffer JNI bridge, and disable the ring buffer switch in Settings when Merge frames is Off.
