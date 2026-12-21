// Host decode & SHA-256 hash harness for WN.1 (bit-identical verification across Windows and Linux).
// Usage: rawboy_harness <dir-or-file>...   (or set RAWBOY_SAMPLES=<dir>)

#include "rawboy_jpeg.h"
#include "rawboy_native.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <psapi.h>
#else
#include <sys/resource.h>
#endif

namespace fs = std::filesystem;

namespace {

// Compact, self-contained SHA-256 (FIPS 180-4) so the harness has zero external dependencies.
class Sha256 {
public:
    void update(const uint8_t* data, size_t len) {
        totalBits_ += static_cast<uint64_t>(len) * 8;
        size_t i = 0;
        if (bufLen_ > 0) {
            while (i < len && bufLen_ < 64) buf_[bufLen_++] = data[i++];
            if (bufLen_ == 64) {
                compress(buf_.data());
                bufLen_ = 0;
            }
        }
        while (i + 64 <= len) {
            compress(data + i);
            i += 64;
        }
        while (i < len) buf_[bufLen_++] = data[i++];
    }

    std::string hex() {
        buf_[bufLen_++] = 0x80;
        if (bufLen_ > 56) {
            while (bufLen_ < 64) buf_[bufLen_++] = 0;
            compress(buf_.data());
            bufLen_ = 0;
        }
        while (bufLen_ < 56) buf_[bufLen_++] = 0;
        for (int i = 7; i >= 0; --i) buf_[bufLen_++] = static_cast<uint8_t>((totalBits_ >> (i * 8)) & 0xff);
        compress(buf_.data());

        char out[65];
        for (int i = 0; i < 8; ++i) std::snprintf(out + i * 8, 9, "%08x", h_[i]);
        out[64] = '\0';
        return out;
    }

private:
    static inline uint32_t rotr(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

    void compress(const uint8_t* block) {
        static constexpr uint32_t k[64] = {
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        };
        uint32_t w[64];
        for (int i = 0; i < 16; ++i) {
            w[i] = (static_cast<uint32_t>(block[i * 4]) << 24) | (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
                   (static_cast<uint32_t>(block[i * 4 + 2]) << 8) | static_cast<uint32_t>(block[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            const uint32_t s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            const uint32_t s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h_[0], b = h_[1], c = h_[2], d = h_[3], e = h_[4], f = h_[5], g = h_[6], h = h_[7];
        for (int i = 0; i < 64; ++i) {
            const uint32_t S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            const uint32_t ch = (e & f) ^ ((~e) & g);
            const uint32_t temp1 = h + S1 + ch + k[i] + w[i];
            const uint32_t S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            const uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            const uint32_t temp2 = S0 + maj;
            h = g;
            g = f;
            f = e;
            e = d + temp1;
            d = c;
            c = b;
            b = a;
            a = temp1 + temp2;
        }
        h_[0] += a;
        h_[1] += b;
        h_[2] += c;
        h_[3] += d;
        h_[4] += e;
        h_[5] += f;
        h_[6] += g;
        h_[7] += h;
    }

    uint32_t h_[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    std::array<uint8_t, 64> buf_{};
    size_t bufLen_ = 0;
    uint64_t totalBits_ = 0;
};

std::vector<uint8_t> readFile(const fs::path& path) {
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    if (!in) return {};
    const auto sz = in.tellg();
    if (sz <= 0) return {};
    std::vector<uint8_t> bytes(static_cast<size_t>(sz));
    in.seekg(0);
    in.read(reinterpret_cast<char*>(bytes.data()), sz);
    return bytes;
}

double peakMemoryMiB() {
#ifdef _WIN32
    PROCESS_MEMORY_COUNTERS pmc{};
    if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc))) {
        return static_cast<double>(pmc.PeakWorkingSetSize) / (1024.0 * 1024.0);
    }
    return 0.0;
#else
    struct rusage ru {};
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
#ifdef __APPLE__
        return static_cast<double>(ru.ru_maxrss) / (1024.0 * 1024.0);
#else
        return static_cast<double>(ru.ru_maxrss) / 1024.0;
#endif
    }
    return 0.0;
#endif
}

}  // namespace

int main(int argc, char** argv) {
    std::vector<fs::path> files;
    auto collect = [&](const fs::path& p) {
        if (fs::is_directory(p)) {
            for (const auto& entry : fs::directory_iterator(p)) {
                if (entry.is_regular_file()) files.push_back(entry.path());
            }
        } else if (fs::is_regular_file(p)) {
            files.push_back(p);
        }
    };

    if (argc > 1) {
        for (int i = 1; i < argc; ++i) collect(fs::path(argv[i]));
    } else if (const char* env = std::getenv("RAWBOY_SAMPLES")) {
        collect(fs::path(env));
    } else {
        std::fprintf(stderr, "Usage: rawboy_harness <dir-or-file>... (or set RAWBOY_SAMPLES)\n");
        return 2;
    }

    std::sort(files.begin(), files.end(), [](const fs::path& a, const fs::path& b) {
        return a.filename().string() < b.filename().string();
    });

    if (files.empty()) {
        std::fprintf(stderr, "No files found.\n");
        return 2;
    }

    std::printf("# dng_sdk=%d\n", rb_has_dng_sdk() ? 1 : 0);

    // Smoke-check rawboy_jpeg.dll export (downscaler create/destroy) alongside rawboy_native.dll.
    if (RBDownscaler* ds = rb_downscaler_create(64, 48, 32, 24, 0.0f)) {
        rb_downscaler_destroy(ds);
    } else {
        std::fprintf(stderr, "rb_downscaler_create failed\n");
        return 1;
    }

    int failures = 0;
    for (const auto& path : files) {
        const auto bytes = readFile(path);
        if (bytes.empty()) {
            std::fprintf(stderr, "SKIP/ERR empty or unreadable: %s\n", path.string().c_str());
            ++failures;
            continue;
        }

        char err[512] = {};
        const auto t0 = std::chrono::steady_clock::now();
        RBImage* img = rb_open(bytes.data(), bytes.size(), 0.0f, err, sizeof(err));
        const auto t1 = std::chrono::steady_clock::now();
        const double ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

        if (!img) {
            std::fprintf(stderr, "FAIL %s: %s\n", path.filename().string().c_str(), err);
            ++failures;
            continue;
        }

        const int w = rb_width(img);
        const int h = rb_height(img);
        const char* decoder = rb_decoder(img);
        std::vector<uint16_t> pixels(static_cast<size_t>(w) * static_cast<size_t>(h) * 3);
        if (!rb_copy_tile(img, 0, 0, w, h, pixels.data())) {
            std::fprintf(stderr, "FAIL %s: rb_copy_tile failed\n", path.filename().string().c_str());
            rb_close(img);
            ++failures;
            continue;
        }

        Sha256 hasher;
        hasher.update(reinterpret_cast<const uint8_t*>(pixels.data()), pixels.size() * sizeof(uint16_t));
        const std::string digest = hasher.hex();

        // Exercise noise estimation and downsample as well.
        float noise[2] = {};
        rb_noise_level(img, noise);
        const int dw = std::min(w, 64);
        const int dh = std::max(1, (h * dw) / std::max(1, w));
        std::vector<uint16_t> small(static_cast<size_t>(dw) * static_cast<size_t>(dh) * 3);
        rb_downsample(img, dw, dh, small.data(), false);

        std::printf("%s\t%dx%d\t%s\t%s\t%.1fms\tpeak=%.1fMiB\n", path.filename().string().c_str(), w, h,
                    decoder ? decoder : "?", digest.c_str(), ms, peakMemoryMiB());
        rb_close(img);
    }

    return failures == 0 ? 0 : 1;
}
