#include "../../app-video/src/main/cpp/raw_video_reader.h"
#include "../../app-video/src/main/cpp/raw_video_writer.h"

#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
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
        RawVideoWriter writer(fd, hdr, NUM_FRAMES, 3);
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

static void testLossless10RoundtripAndBench() {
    constexpr uint32_t W = 3840;
    constexpr uint32_t H = 2160;
    const uint32_t rawRowBytes = packedRowBytes(W, PIXEL_PACKED10);

    // Test 1: edge cases (extremes, alternating 0/1023, smooth ramps, pure random fallback)
    std::vector<uint16_t> edgeRow(W);
    std::vector<uint8_t> encRow(rawRowBytes);
    std::vector<uint16_t> decRow(W);
    for (int pattern = 0; pattern < 4; ++pattern) {
        uint32_t rng = 0xCAFEBABEu + pattern * 1337u;
        for (uint32_t x = 0; x < W; ++x) {
            if (pattern == 0) edgeRow[x] = (x & 2) ? 1023u : 0u;  // worst-case alternating +/-1023 spikes
            else if (pattern == 1) edgeRow[x] = static_cast<uint16_t>((x / 4) % 1024);  // smooth Bayer ramp
            else if (pattern == 2) {
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
                edgeRow[x] = static_cast<uint16_t>(rng & 1023u);  // pure incompressible white noise -> RAW fallback
            } else {
                // Realistic 10-bit Bayer scene: distinct R/G levels + gentle gradient + ~4 DN sensor noise + speculars
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
                int base = (x & 1) ? 320 : 180;
                int grad = static_cast<int>((x * 200u) / W);
                int noise = static_cast<int>(rng % 9u) - 4;
                int val = (x % 500 == 0) ? 1023 : std::clamp(base + grad + noise, 64, 1023);
                edgeRow[x] = static_cast<uint16_t>(val);
            }
        }
        uint32_t desc = encodeLossless10Row(edgeRow.data(), encRow.data(), W);
        assert(decodeLossless10Row(encRow.data(), desc, decRow.data(), W));
        for (uint32_t x = 0; x < W; ++x) {
            if (edgeRow[x] != decRow[x]) {
                std::cerr << "Lossless mismatch pattern=" << pattern << " x=" << x
                          << " exp=" << edgeRow[x] << " got=" << decRow[x] << "\n";
                std::exit(1);
            }
        }
        if (pattern == 2) {
            assert((desc & ROW_FLAG_RAW_PACKED10) != 0u);  // pure noise falls back cleanly
        }
    }

    // Test 2: Full 4K 16:9 writer + reader roundtrip & throughput/ratio benchmark on realistic noisy Bayer frame
    std::vector<uint16_t> frame(static_cast<size_t>(W) * H);
    uint32_t rng = 0x12345678u;
    for (uint32_t y = 0; y < H; ++y) {
        uint16_t* row = frame.data() + static_cast<size_t>(y) * W;
        const int rowGrad = static_cast<int>((y * 160u) / H);
        for (uint32_t x = 0; x < W; ++x) {
            rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
            const int chBase = ((y & 1) ? 260 : 160) + ((x & 1) ? 90 : 0);
            const int noise = static_cast<int>(rng % 11u) - 5;  // +/- 5 DN read+shot noise
            row[x] = static_cast<uint16_t>(std::clamp(chBase + rowGrad + static_cast<int>((x * 120u) / W) + noise, 64, 1023));
        }
    }

    const std::string path = "/tmp/test_rbraw_lossless10.rbraw";
    ::unlink(path.c_str());
    int fd = ::open(path.c_str(), O_CREAT | O_TRUNC | O_RDWR, 0644);
    assert(fd >= 0);

    RbrawFileHeader hdr{};
    hdr.sensorWidth = W; hdr.sensorHeight = H;
    hdr.cropX = 0; hdr.cropY = 0; hdr.cropWidth = W; hdr.cropHeight = H;
    hdr.cfaPattern = 0;
    hdr.pixelFormat = PIXEL_LOSSLESS10;
    hdr.whiteLevel = 1023;
    hdr.sensorOrientation = 90;
    hdr.targetFpsNum = 24; hdr.targetFpsDen = 1;

    double encMs = 0.0;
    uint64_t compBytes = 0;
    {
        RawVideoWriter writer(fd, hdr, 6, 4);
        assert(writer.isOpen());
        FrameMetadata m{};
        m.timestampNs = 1000000000LL;
        m.exposureTimeNs = 20833333LL;
        m.iso = 200;
        assert(writer.submitFrame(reinterpret_cast<const uint8_t*>(frame.data()), W, H, W * 2, m));
        WriterStats st = writer.finish(0);
        assert(!st.ioError && st.framesWritten == 1);
        encMs = st.lastPackMs;
        compBytes = st.bytesWritten;
    }

    {
        RawVideoReader reader;
        assert(reader.openPath(path));
        assert(reader.frameCount() == 1);
        std::vector<uint16_t> out(static_cast<size_t>(W) * H);
        DecodedFrameMeta dm{};
        const auto t0 = std::chrono::steady_clock::now();
        assert(reader.readFrameUnpacked(0, out.data(), dm));
        const auto t1 = std::chrono::steady_clock::now();
        const double decMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
        assert(out == frame);

        const double packedMB = (static_cast<double>(W) * H * 1.25) / (1024.0 * 1024.0);
        const double lossMB = static_cast<double>(dm.header.payloadSize) / (1024.0 * 1024.0);
        std::cout << "[BENCH] 4K LOSSLESS10: " << lossMB << " MB vs " << packedMB << " MB ("
                  << (packedMB / lossMB) << "x, ~" << (lossMB * 24.0) << " MB/s @ 24fps), 4-thread enc="
                  << encMs << " ms, 1-thread dec=" << decMs << " ms\n";
        (void)compBytes;
    }
    ::unlink(path.c_str());
    std::cout << "[PASS] testLossless10RoundtripAndBench\n";
}

static void testBenchmarkOnFd() {
    // The external-drive path: an already open descriptor (as the Storage Access Framework hands out).
    const std::string path = "/tmp/test_rbraw_bench_fd.tmp";
    const int fd = ::open(path.c_str(), O_CREAT | O_TRUNC | O_RDWR, 0644);
    assert(fd >= 0);
    std::string err;
    const double mbps = RawVideoReader::benchmarkSequentialWriteFd(fd, 8, err);
    assert(mbps > 0.0);
    assert(err.empty());
    struct stat st {};
    assert(::stat(path.c_str(), &st) == 0 && st.st_size == 8 * 1024 * 1024);
    ::unlink(path.c_str());
    // The descriptor was taken over and closed.
    assert(::fcntl(fd, F_GETFD) == -1);
    std::string err2;
    assert(RawVideoReader::benchmarkSequentialWriteFd(-1, 8, err2) < 0.0 && !err2.empty());
    std::cout << "[PASS] testBenchmarkOnFd (" << mbps << " MB/s)\n";
}

static void testNewCodecsAndMipiRaw10() {
    constexpr uint32_t W = 3840;
    constexpr uint32_t H = 2160;

    // 1. Companding LUT sanity: exact 1:1 on 0..79, monotone, bounded error <= 8 DN, 1023 -> 1023.
    for (uint32_t v = 0; v < 80; ++v) {
        assert(expand8To10(compand10To8(static_cast<uint16_t>(v))) == v);
    }
    assert(expand8To10(compand10To8(1023)) == 1016);
    for (uint32_t v = 0; v <= 1023; ++v) {
        const uint16_t rec = expand8To10(compand10To8(static_cast<uint16_t>(v)));
        const int err = std::abs(static_cast<int>(rec) - static_cast<int>(v));
        const int maxErr = (v < 80) ? 0 : (v < 176) ? 1 : (v < 432) ? 2 : (v < 864) ? 4 : 8;
        assert(err <= maxErr);
    }

    // 2. MIPI RAW10 unpack test (with cropX = 0 and cropX = 2).
    {
        constexpr uint32_t RW = 64;
        std::vector<uint16_t> orig(RW);
        for (uint32_t i = 0; i < RW; ++i) orig[i] = static_cast<uint16_t>((i * 37u + 11u) & 1023u);
        std::vector<uint8_t> mipi((RW / 4u) * 5u);
        for (uint32_t g = 0; g < RW / 4u; ++g) {
            const uint16_t p0 = orig[g * 4 + 0];
            const uint16_t p1 = orig[g * 4 + 1];
            const uint16_t p2 = orig[g * 4 + 2];
            const uint16_t p3 = orig[g * 4 + 3];
            mipi[g * 5 + 0] = static_cast<uint8_t>(p0 >> 2);
            mipi[g * 5 + 1] = static_cast<uint8_t>(p1 >> 2);
            mipi[g * 5 + 2] = static_cast<uint8_t>(p2 >> 2);
            mipi[g * 5 + 3] = static_cast<uint8_t>(p3 >> 2);
            mipi[g * 5 + 4] = static_cast<uint8_t>((p0 & 3u) | ((p1 & 3u) << 2) | ((p2 & 3u) << 4) | ((p3 & 3u) << 6));
        }
        std::vector<uint16_t> out0(RW);
        unpackMipiRaw10Row(mipi.data(), out0.data(), 0, RW);
        assert(out0 == orig);
        std::vector<uint16_t> out2(RW - 4);
        unpackMipiRaw10Row(mipi.data(), out2.data(), 2, RW - 4);
        for (uint32_t i = 0; i < RW - 4; ++i) assert(out2[i] == orig[i + 2]);
    }

    // 3. Realistic 4K noisy Bayer frame roundtrip & benchmark across LOSSLESS10_2D, COMPAND8, WAVELET10.
    std::vector<uint16_t> frame(static_cast<size_t>(W) * H);
    uint32_t rng = 0x12345678u;
    for (uint32_t y = 0; y < H; ++y) {
        uint16_t* row = frame.data() + static_cast<size_t>(y) * W;
        const int rowGrad = static_cast<int>((y * 160u) / H);
        for (uint32_t x = 0; x < W; ++x) {
            rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
            const int chBase = ((y & 1) ? 260 : 160) + ((x & 1) ? 90 : 0);
            const int noise = static_cast<int>(rng % 11u) - 5;
            row[x] = static_cast<uint16_t>(std::clamp(chBase + rowGrad + static_cast<int>((x * 120u) / W) + noise, 64, 1023));
        }
    }

    auto benchCodec = [&](uint32_t fmt, const char* name, bool bitExact, int maxAllowedErr,
                          int64_t frameDurationNs = 0) {
        const std::string path = std::string("/tmp/test_rbraw_") + name + ".rbraw";
        ::unlink(path.c_str());
        int fd = ::open(path.c_str(), O_CREAT | O_TRUNC | O_RDWR, 0644);
        assert(fd >= 0);

        RbrawFileHeader hdr{};
        hdr.sensorWidth = W; hdr.sensorHeight = H;
        hdr.cropX = 0; hdr.cropY = 0; hdr.cropWidth = W; hdr.cropHeight = H;
        hdr.cfaPattern = 0;
        hdr.pixelFormat = fmt;
        hdr.whiteLevel = 1023;
        hdr.sensorOrientation = 90;
        hdr.targetFpsNum = 24; hdr.targetFpsDen = 1;

        double encMs = 0.0;
        {
            RawVideoWriter writer(fd, hdr, 4, 4);
            assert(writer.isOpen());
            FrameMetadata m{};
            m.timestampNs = 1000000000LL;
            m.exposureTimeNs = 20833333LL;
            m.iso = 200;
            m.frameDurationNs = frameDurationNs;
            assert(writer.submitFrame(reinterpret_cast<const uint8_t*>(frame.data()), W, H, W * 2, m));
            WriterStats st = writer.finish(0);
            assert(!st.ioError && st.framesWritten == 1);
            encMs = st.lastPackMs;
        }

        {
            RawVideoReader reader;
            assert(reader.openPath(path));
            assert(reader.frameCount() == 1);
            std::vector<uint16_t> out(static_cast<size_t>(W) * H);
            DecodedFrameMeta dm{};
            const auto t0 = std::chrono::steady_clock::now();
            assert(reader.readFrameUnpacked(0, out.data(), dm));
            const auto t1 = std::chrono::steady_clock::now();
            const double decMs = std::chrono::duration<double, std::milli>(t1 - t0).count();

            int worstErr = 0;
            double sumSq = 0.0;
            for (size_t i = 0; i < frame.size(); ++i) {
                const int d = std::abs(static_cast<int>(out[i]) - static_cast<int>(frame[i]));
                if (d > worstErr) worstErr = d;
                sumSq += static_cast<double>(d) * d;
            }
            const double rmse = std::sqrt(sumSq / static_cast<double>(frame.size()));
            if (bitExact) {
                assert(worstErr == 0);
            } else {
                assert(worstErr <= maxAllowedErr);
            }
            const double packedMB = (static_cast<double>(W) * H * 1.25) / (1024.0 * 1024.0);
            const double compMB = static_cast<double>(dm.header.payloadSize) / (1024.0 * 1024.0);
            std::cout << "[BENCH] 4K " << name << ": " << compMB << " MB (" << (packedMB / compMB) << "x, ~"
                      << (compMB * 24.0) << " MB/s @ 24fps), 4t enc=" << encMs << " ms, 1t dec=" << decMs
                      << " ms, rmse=" << rmse << " maxErr=" << worstErr << "\n";
        }
        ::unlink(path.c_str());
    };

    benchCodec(PIXEL_LOSSLESS10_2D, "LOSSLESS10_2D", true, 0);
    // Out of time: the rows left are coded the quick way (all of them, then some of them), still bit-exact.
    benchCodec(PIXEL_LOSSLESS10, "LOSSLESS10_LATE", true, 0, 10);
    benchCodec(PIXEL_LOSSLESS10_2D, "LOSSLESS10_2D_LATE", true, 0, 10);
    benchCodec(PIXEL_LOSSLESS10_2D, "LOSSLESS10_2D_HALF", true, 0, 3'000'000);
    benchCodec(PIXEL_COMPAND8, "COMPAND8_LATE", true, 0, 1);
    benchCodec(PIXEL_COMPAND8, "COMPAND8_HALF", false, 8, 3'000'000);
    benchCodec(PIXEL_WAVELET10, "WAVELET10_LATE", true, 0, 1);
    benchCodec(PIXEL_WAVELET10, "WAVELET10_HALF", false, 24, 6'000'000);
    benchCodec(PIXEL_COMPAND8, "COMPAND8", false, 8);
    benchCodec(PIXEL_WAVELET10, "WAVELET10", false, 24);
    std::cout << "[PASS] testNewCodecsAndMipiRaw10\n";
}

int main() {
    testPackUnpackRoundtrip();
    testWriteReadAndCrashRecovery();
    testPack4kSpeed();
    testLossless10RoundtripAndBench();
    testBenchmarkOnFd();
    testNewCodecsAndMipiRaw10();
    std::cout << "All rbraw native tests passed.\n";
    return 0;
}
