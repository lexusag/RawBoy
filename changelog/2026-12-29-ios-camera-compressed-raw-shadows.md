**Compressed RAW keeps dark shadows (RawBoy Camera, iOS, 2026-12-29)**

- Compressing a Bayer raw (single, burst and long exposure shots) now keeps the noise below black also in a scene without bright lights: before, the deepest shadows of dark, noisy shots came out lifted and tinted (photos compressed until now have this). ProRAW was not affected.
- A compressed Bayer DNG also reopens closer to the original in dark, noisy frames.
- Code: `engine/src/main/cpp/{dng_sdk.cmake,decoder_dng.cpp}`, `ios/native/CMakeLists.txt`; test build: `tools/dng_decode_test/CMakeLists.txt`.
