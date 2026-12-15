**RawBoy Video: Send to PC improvements (Android, 2026-12-15)**

- Shorter transfer address: 4-character case-insensitive token without a trailing slash (`192.168.1.20:8765/k3x9`), much faster to type on a PC.
- Copy button (and tap-to-copy) on the Send to PC screen to copy the address as text.
- Streamed uncompressed `.zip` downloads on the PC web page: download one take as a `.zip` or all takes as `rawboy-takes.zip` with zero extra storage on the phone.
- App and screen stay awake while Send to PC is open (`keepScreenOn` plus a `dataSync` foreground service so switching apps to paste the link does not sleep the transfer).
- Wrong addresses are rationed (10 a second) and no longer keep sharing alive, since a 4-character token can be guessed.
- Code: `transfer/TransferServer.kt`, `StreamingZipWriter.kt`, `TransferService.kt`; Tests: `TransferServerTest`.
