#include "../../app-video/src/main/cpp/raw_video_reader.h"
#include "../../app-video/src/main/cpp/raw_video_writer.h"

#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <unistd.h>
#include <vector>

using namespace rbraw;

static void testPackUnpackRoundtrip() {
    constexpr uint32_t W = 3840;
    std::vector<uint16_t> src(W);
    for (uint32_t i = 0; i < W; ++i) {
        src[i] = static_cast<uint16_t>((i * 257u + 13u) % 1024u);
    }
    std::vector<uint8_t> packed(packedRowBytes(W, PIXEL_PACKED10));
    std::vector<uint16_t> unpacked(W, 0xFFFF);

    pack10Row(src.data(), packed.data(), W);
    unpack10Row(packed.data(), unpacked.data(), W);

    for (uint32_t i = 0; i < W; ++i) {
        if (src[i] != unpacked[i]) {
            std::cerr << "Mismatch at " << i << ": expected " << src[i] << " got " << unpacked[i] << "\n";
            std::exit(1);
        }
    }

    // Values > 1023 must clamp cleanly to 1023.
    uint16_t clampSrc[4] = {0, 1023, 2048, 65535};
    uint8_t clampPack[5] = {};
    uint16_t clampOut[4] = {};
    pack10Row(clampSrc, clampPack, 4);
    unpack10Row(clampPack, clampOut, 4);
    assert(clampOut[0] == 0);
    assert(clampOut[1] == 1023);
    assert(clampOut[2] == 1023);
    assert(clampOut[3] == 1023);
    std::cout << "[PASS] testPackUnpackRoundtrip\n";
}

static void testWriteReadAndCrashRecovery() {
    const std::string path = "/tmp/test_rbraw_roundtrip.rbraw";
    ::unlink(path.c_str());

    constexpr uint32_t sensorW = 160;
    constexpr uint32_t sensorH = 120;
    constexpr uint32_t cropX = 16;
    constexpr uint32_t cropY = 12;
    constexpr uint32_t cropW = 128;
    constexpr uint32_t cropH = 96;
    constexpr uint32_t stride = sensorW * 2 + 16;  // test padded row stride

    RbrawFileHeader hdr{};
    hdr.sensorWidth = sensorW;
    hdr.sensorHeight = sensorH;
    hdr.cropX = cropX;
    hdr.cropY = cropY;
    hdr.cropWidth = cropW;
    hdr.cropHeight = cropH;
    hdr.cfaPattern = 0;
    hdr.pixelFormat = PIXEL_PACKED10;
    hdr.whiteLevel = 1023;
    hdr.sensorOrientation = 90;
    hdr.targetFpsNum = 24;
    hdr.targetFpsDen = 1;
    hdr.timestampSource = 1;
    hdr.audioSampleRate = 48000;
    hdr.audioChannels = 2;
    hdr.audioBitsPerSample = 16;
    std::strncpy(hdr.cameraModel, "Pixel 9 Pro", sizeof(hdr.cameraModel) - 1);
    std::strncpy(hdr.lensLabel, "W", sizeof(hdr.lensLabel) - 1);

    int fd = ::open(path.c_str(), O_CREAT | O_TRUNC | O_RDWR, 0644);
    assert(fd >= 0);

    constexpr int NUM_FRAMES = 30;
    std::vector<uint8_t> rawBuf(static_cast<size_t>(stride) * sensorH, 0);
    std::vector<float> shading1(4 * 3 * 4, 1.25f);
    std::vector<float> shading2(4 * 3 * 4, 1.75f);

    {
        RawVideoWriter writer(fd, hdr, 8, 3);
        assert(writer.isOpen());

        for (int f = 0; f < NUM_FRAMES; ++f) {
            for (uint32_t y = 0; y < sensorH; ++y) {
                auto* row = reinterpret_cast<uint16_t*>(rawBuf.data() + static_cast<size_t>(y) * stride);
                for (uint32_t x = 0; x < sensorW; ++x) {
                    row[x] = static_cast<uint16_t>((x * 3 + y * 5 + f * 17) % 1024);
                }
            }
            FrameMetadata meta{};
            meta.timestampNs = 1000000000LL + static_cast<int64_t>(f) * 41666667LL;
            meta.exposureTimeNs = 20833333LL;
            meta.frameDurationNs = 41666667LL;
            meta.iso = 100 + f * 10;
            meta.postRawBoost = 100;
            meta.focusDistance = 0.5f;
            meta.blackLevel[0] = 64.0f;
            meta.blackLevel[1] = 64.1f;
            meta.blackLevel[2] = 64.2f;
            meta.blackLevel[3] = 64.3f;
            meta.asShotNeutral[0] = 0.5f;
            meta.asShotNeutral[1] = 1.0f;
            meta.asShotNeutral[2] = 0.6f;
            meta.shadingCols = 4;
            meta.shadingRows = 3;
            meta.shading = (f < 10) ? shading1.data() : shading2.data();
            meta.flags = FLAG_MANUAL_EXPOSURE;

            assert(writer.submitFrame(rawBuf.data(), sensorW, sensorH, stride, meta));
        }
        WriterStats st = writer.finish(-12345LL);
        assert(!st.ioError);
        assert(st.framesWritten == NUM_FRAMES);
        assert(st.droppedFrames == 0);
    }

    // Verify indexed read, random seek, shading lookup, and bit-exact pixels.
    {
        RawVideoReader reader;
        assert(reader.openPath(path));
        assert(reader.frameCount() == NUM_FRAMES);
        assert(reader.header().audioOffsetUs == -12345LL);
        assert(std::string(reader.header().cameraModel) == "Pixel 9 Pro");

        std::vector<uint16_t> out(cropW * cropH);
        int checkFrames[] = {0, 15, 5, 29, 10};
        for (int f : checkFrames) {
            DecodedFrameMeta dm{};
            assert(reader.readFrameUnpacked(static_cast<uint32_t>(f), out.data(), dm));
            assert(dm.header.frameIndex == static_cast<uint32_t>(f));
            assert(dm.header.iso == static_cast<uint32_t>(100 + f * 10));
            assert(dm.activeShadingCols == 4 && dm.activeShadingRows == 3);
            const float expectedShading = (f < 10) ? 1.25f : 1.75f;
            assert(std::fabs(dm.activeShading[0] - expectedShading) < 1e-5f);

            for (uint32_t y = 0; y < cropH; ++y) {
                for (uint32_t x = 0; x < cropW; ++x) {
                    const uint16_t expected = static_cast<uint16_t>(((x + cropX) * 3 + (y + cropY) * 5 + f * 17) % 1024);
                    assert(out[y * cropW + x] == expected);
                }
            }
        }
    }

    // Simulate crash: zero out indexOffset in file header and verify sequential chunk recovery!
    {
        int wfd = ::open(path.c_str(), O_RDWR);
        assert(wfd >= 0);
        RbrawFileHeader patched{};
        assert(::pread(wfd, &patched, sizeof(patched), 0) == sizeof(patched));
        patched.indexOffset = 0;
        patched.frameCount = 0;
        assert(::pwrite(wfd, &patched, sizeof(patched), 0) == sizeof(patched));
        ::close(wfd);

        RawVideoReader recovered;
        assert(recovered.openPath(path));
        assert(recovered.frameCount() == NUM_FRAMES);
        std::vector<uint16_t> out(cropW * cropH);
        DecodedFrameMeta dm{};
        assert(recovered.readFrameUnpacked(NUM_FRAMES - 1, out.data(), dm));
        assert(dm.header.iso == static_cast<uint32_t>(100 + (NUM_FRAMES - 1) * 10));
    }

    ::unlink(path.c_str());
    std::cout << "[PASS] testWriteReadAndCrashRecovery\n";
}

static void testPack4kSpeed() {
    constexpr uint32_t W = 3840;
    constexpr uint32_t H = 2160;
    std::vector<uint16_t> frame(static_cast<size_t>(W) * H, 512);
    std::vector<uint8_t> packed(payloadBytes(W, H, PIXEL_PACKED10));
    const uint32_t rowBytes = packedRowBytes(W, PIXEL_PACKED10);

    const auto t0 = std::chrono::steady_clock::now();
    for (uint32_t y = 0; y < H; ++y) {
        pack10Row(frame.data() + static_cast<size_t>(y) * W, packed.data() + static_cast<size_t>(y) * rowBytes, W);
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
    std::cout << "[BENCH] Single-thread 4K 10-bit pack: " << ms << " ms (" << (packed.size() / (1024.0 * 1024.0))
              << " MB)\n";
}

int main() {
    testPackUnpackRoundtrip();
    testWriteReadAndCrashRecovery();
    testPack4kSpeed();
    std::cout << "All rbraw native tests passed.\n";
    return 0;
}
