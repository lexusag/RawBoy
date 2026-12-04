**Nikon HE/HE* NEFs get a clear message (Android, iOS, Desktop, web, 2026-12-04)**

- Nikon High Efficiency and High Efficiency* NEFs (Z 8, Z 9 and others; intoPIX TicoRAW, a JPEG XS stream) can't be decoded by LibRaw or the DNG SDK. Opening one now says so and suggests shooting Lossless compressed or uncompressed NEF, instead of "not a RAW file". Other NEFs open as before.
- Code: `engine/src/main/cpp/decode.cpp` (`looksLikeNikonTicoRaw`).
