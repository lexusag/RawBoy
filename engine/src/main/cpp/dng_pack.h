#pragma once

// RawBoy Packer: camera raws (through LibRaw) and DNGs re-saved as DNG 1.7 through the Adobe DNG SDK.
// Only built with the SDK (RAWBOY_WITH_DNG_SDK). This product includes DNG technology under license by Adobe.

#include <cstddef>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace rawboy {

enum class PackMode {
    LosslessJpeg,  // raw data, lossless JPEG (DNG 1.4): bit-exact, opens everywhere
    LosslessJxl,   // raw data, lossless JPEG XL (DNG 1.7): bit-exact, Adobe and RawBoy only
    SmallRaw,      // raw data, lossy JPEG XL (DNG 1.7.1); non-Bayer sources become full-size linear
    Micro,         // demosaiced (linear) and downscaled to maxSize, lossy JPEG XL
};

struct PackOptions {
    PackMode mode = PackMode::SmallRaw;
    float distance = 0.2f;  // libjxl distance for the lossy modes
    int effort = 5;         // libjxl effort 1..9
    int maxSize = 4000;     // Micro: long side in pixels
    int previewSize = 1024; // rendered previews' long side (when the camera's JPEG can't be used); 0 = no preview
    bool lensCorrections = true;
    bool keepGps = true;
    int threads = 4;
    /** Polled between and inside the steps (from any thread: keep it thread-safe); true stops packing with the error "cancelled". Optional. */
    std::function<bool()> cancelled;
    /** Overall progress 0..1, a best effort (from any thread), never going back. Optional. */
    std::function<void(double)> progress;
};

/** What a file is, and what packing it does: for the UI's summary (inspect) and the result (pack). */
struct PackInfo {
    std::string make, model, lens, format;  // format: "ARW", "RAF", "DNG"...
    int width = 0, height = 0;
    bool dng = false;      // the source is a DNG (re-encoded through the SDK)
    bool mosaic = true;    // the source holds raw CFA data (false: linear, e.g. iPhone ProRAW)
    bool bayer = true;     // 2x2 CFA (false: X-Trans and others)
    std::string lensData;  // "Sony", "Fujifilm" (corrections in the file), "" (none)
    bool lensDistortion = false, lensVignetting = false, lensCa = false;
    bool adobeHints = false;  // Adobe's BaselineSharpness/Exposure known for this camera
    int bits = 0;             // the raw data's bit depth, from its white level (a Pixel's 16-bit samples hold 10 bits)
    std::string compression;  // "lossless compressed", "lossy JPEG XL"...; "" when unknown
    std::string dngVersion;   // DNG sources: "1.7"
    // pack() only:
    PackMode modeUsed = PackMode::SmallRaw;
    bool linear = false;        // the output is demosaiced
    bool lensWritten = false;   // corrections written as DNG opcodes
    std::string preview;        // "camera", "rendered", "none"
    int outWidth = 0, outHeight = 0;
    double seconds = 0;
};

/** Encodes 8-bit sRGB RGB ([width] x [height]) as a JPEG; returns false when it can't. */
using PreviewEncoder = std::function<bool(const uint8_t* rgb, int width, int height, std::vector<uint8_t>& jpeg)>;

/** Reads what [data] is without decoding the image (fast). */
bool inspectForPacking(const uint8_t* data, size_t size, PackInfo& info, std::string& error);

/** Packs [data] (a camera raw or a DNG) into a DNG in [out]. */
bool packDng(const uint8_t* data, size_t size, const PackOptions& options, const PreviewEncoder& encodePreview,
             std::vector<uint8_t>& out, PackInfo& info, std::string& error);

/**
 * Packs [data] into a DNG written to the file at [path] (UTF-8; created or truncated; the caller removes it on failure),
 * streaming it to disk instead of holding the whole result in memory (the Mac app's path).
 */
bool packDngToFile(const uint8_t* data, size_t size, const PackOptions& options, const PreviewEncoder& encodePreview,
                   const std::string& path, PackInfo& info, std::string& error);

}  // namespace rawboy
