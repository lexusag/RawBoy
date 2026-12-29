// Re-saves a DNG through the Adobe DNG SDK, optionally compressing a 2x2 Bayer mosaic as lossy JPEG XL (DNG 1.7.1,
// RawBoy Camera Settings: "Lossy JPEG XL") and/or embedding an already-encoded sRGB JPEG preview (in the negative's
// native/sensor orientation so IFD0's Orientation tag displays it upright). Compiled only when the SDK is present in
// third_party/dng_sdk.
// This product includes DNG technology under license by Adobe.
// Licences: licenses/THIRD_PARTY_NOTICES.txt.

#include "clip_plateau.h"
#include "dng_camera_negative.h"
#include "dng_preview_embed.h"
#include "rawboy.h"

#include "dng_auto_ptr.h"
#include "dng_exceptions.h"
#include "dng_host.h"
#include "dng_ifd.h"
#include "dng_image.h"
#include "dng_image_writer.h"
#include "dng_info.h"
#include "dng_jxl.h"
#include "dng_memory_stream.h"
#include "dng_misc_opcodes.h"
#include "dng_mosaic_info.h"
#include "dng_negative.h"
#include "dng_pixel_buffer.h"
#include "dng_preview.h"
#include "dng_sdk_limits.h"
#include "dng_stream.h"
#include "dng_tag_values.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <new>
#include <vector>

namespace rawboy {

namespace {

/** A DNG SDK host that encodes the lossy mosaic with the distance and effort asked for. */
class TranscodeHost : public dng_host {
public:
    TranscodeHost(float distance, uint32 effort) : mDistance(distance), mEffort(effort) {}

    dng_jxl_encode_settings* MakeJXLEncodeSettings(use_case_enum useCase, const dng_image& image,
                                                   const dng_negative* negative) const override {
        dng_jxl_encode_settings* settings = dng_host::MakeJXLEncodeSettings(useCase, image, negative);
        // Mosaic only: the demosaiced (ProRAW) re-save keeps the SDK's own full-size proxy settings (distance 0.5).
        if (useCase == use_case_LossyMosaic) {
            settings->SetDistance(mDistance);
            settings->SetEffort(mEffort);
        }
        return settings;
    }

private:
    float mDistance;
    uint32 mEffort;
};

/**
 * Appends the source's largest ready-made colour JPEG preview, byte for byte and with its colour space (an untagged one counts as
 * sRGB): it is stored in sensor orientation, as the rewritten file's Orientation tag expects. False (write without one) when there is none.
 */
bool keepSourcePreview(dng_host& host, const dng_info& info, const uint8_t* data, size_t size,
                       dng_preview_list& previews) {
    const dng_ifd* best = nullptr;
    for (uint32 i = 0; i < info.IFDCount(); ++i) {
        const dng_ifd& ifd = *info.fIFD[i];
        if (ifd.fNewSubFileType != sfPreviewImage || ifd.fCompression != ccJPEG) continue;
        if (ifd.fPhotometricInterpretation != piYCbCr && ifd.fPhotometricInterpretation != piRGB) continue;
        if (ifd.TilesPerImage() != 1) continue;
        const uint64 offset = ifd.fTileOffset[0];
        const uint64 length = ifd.fTileByteCount[0];
        if (length < 4 || offset > size || length > size - offset) continue;
        if (!best || uint64(ifd.fImageWidth) * ifd.fImageLength > uint64(best->fImageWidth) * best->fImageLength) {
            best = &ifd;
        }
    }
    return best && appendJpegPreview(host, data + best->fTileOffset[0], static_cast<size_t>(best->fTileByteCount[0]),
                                     "RawBoy Camera", previews, best->fPreviewInfo.fColorSpace);
}

/** What kPrivateBrightest says of the original, as fractions of the range above black; 0 = not known. */
struct ClipLevels {
    double brightest = 0;
    double plateau[3] = {0, 0, 0};
};

/** From the linear raw image (stage 2), before it is compressed. */
ClipLevels clipLevels(const dng_negative& negative) {
    ClipLevels out;
    const dng_image* image = negative.Stage2Image();
    if (!image || image->PixelType() != ttShort) return out;
    // A 2x2 mosaic: each colour's histogram, for where it clips. (A demosaiced raw's piles are not a clip.)
    const dng_mosaic_info* mosaic = negative.GetMosaicInfo();
    const bool cfa = mosaic && image->Planes() == 1 && mosaic->fCFAPatternSize == dng_point(2, 2);
    std::vector<uint32_t> hist[3];
    size_t count[3] = {0, 0, 0};
    if (cfa)
        for (auto& h : hist) h.assign(65536, 0);
    const dng_rect all = image->Bounds();
    uint16 top = 0;
    std::vector<uint16> rows;
    for (int32 y = all.t; y < all.b; y += 64) {
        const dng_rect band(y, all.l, std::min(all.b, y + 64), all.r);
        rows.resize(size_t(band.H()) * band.W() * image->Planes());
        dng_pixel_buffer buffer(band, 0, image->Planes(), ttShort, pcInterleaved, rows.data());
        image->Get(buffer);
        top = std::max(top, *std::max_element(rows.begin(), rows.end()));
        if (!cfa) continue;
        for (uint32 row = 0; row < band.H(); ++row) {
            const uint16* in = rows.data() + size_t(row) * band.W();
            for (uint32 x = 0; x < band.W(); ++x) {
                const uint8 key = mosaic->fCFAPattern[(y - all.t + row) & 1][x & 1];
                const int c = key <= 2 ? key : 1;
                ++hist[c][in[x]];
                ++count[c];
            }
        }
    }
    const double black = negative.Stage3BlackLevel();
    const auto fraction = [black](int v) { return std::max(0.0, (v - black) / (65535.0 - black)); };
    out.brightest = fraction(top);
    if (cfa)
        for (int c = 0; c < 3; ++c)
            if (const int v = findClipPlateau(hist[c], count[c]); v >= 0) out.plateau[c] = fraction(v);
    return out;
}

/** Writes kPrivateBrightest, also for a black frame (zeros): it marks the file. Not over private data of its maker's. */
void noteClipLevels(dng_host& host, dng_negative& negative, const ClipLevels& levels) {
    if (negative.PrivateLength() > 0) return;
    char text[64];
    const int length = std::snprintf(text, sizeof text, "%.6f %.6f %.6f %.6f", levels.brightest, levels.plateau[0],
                                     levels.plateau[1], levels.plateau[2]);
    if (length <= 0 || length >= static_cast<int>(sizeof text)) return;
    AutoPtr<dng_memory_block> block(host.Allocate(static_cast<uint32>(sizeof kPrivateBrightest + length + 1)));
    std::memcpy(block->Buffer_char(), kPrivateBrightest, sizeof kPrivateBrightest);
    std::memcpy(block->Buffer_char() + sizeof kPrivateBrightest, text, static_cast<size_t>(length) + 1);
    negative.SetPrivateData(block);
}

/**
 * Keeps Apple's MakerNote, which the SDK drops because the file doesn't call it safe to move. It is: its offsets count from its own
 * start.
 */
void keepAppleMakerNote(dng_host& host, const dng_info& info, const uint8_t* data, size_t size, dng_negative& negative) {
    static const char kApple[] = "Apple iOS";  // with its 0
    const uint64 offset = info.fShared->fMakerNoteOffset, count = info.fShared->fMakerNoteCount;
    if (negative.MakerNoteLength() > 0 || count <= sizeof kApple || offset > size || count > size - offset) return;
    if (std::memcmp(data + offset, kApple, sizeof kApple) != 0) return;
    AutoPtr<dng_memory_block> block(host.Allocate(static_cast<uint32>(count)));
    std::memcpy(block->Buffer(), data + offset, static_cast<size_t>(count));
    negative.SetMakerNote(block);
    negative.SetMakerNoteSafety(true);
}

/**
 * Moves the curve a compressed mosaic is stored with from OpcodeList2, where the SDK puts it, to a LinearizationTable: the same
 * samples and the same values, noise below black included. Apple's raw decoder (Photos, Core Image) applies an OpcodeList2
 * polynomial before it subtracts BlackLevel, so with a black above zero the picture came out dark and green; and it wraps a
 * polynomial's negative results to white, so the black can't be folded into the polynomial. A LinearizationTable comes before the
 * black for every reader. False when the curve isn't the one the SDK makes.
 */
bool curveToLinearizationTable(dng_host& host, dng_negative& negative, uint16 linearBlack) {
    const dng_linearization_info* info = negative.GetLinearizationInfo();
    if (!info || negative.OpcodeList2().Count() != 1) return false;
    const dng_opcode& entry = negative.OpcodeList2().Entry(0);
    if (entry.OpcodeID() != dngOpcode_MapPolynomial) return false;
    const auto& curve = static_cast<const dng_opcode_MapPolynomial&>(entry);
    const double storedBlack = info->fBlackLevel[0][0][0] / 65535.0;
    const double black = linearBlack / 65535.0;

    AutoPtr<dng_memory_block> table(host.Allocate(65536 * sizeof(uint16)));
    for (int v = 0; v < 65536; ++v) {
        // The SDK's own reading of the opcode (RefBaselineMapPoly32): from black, and mirrored below it.
        const double x = (v / 65535.0 - storedBlack) / (1.0 - storedBlack);
        double y = 0.0;
        for (int k = static_cast<int>(curve.Degree()); k > 0; --k) y = (y + curve.Coefficients()[k]) * std::fabs(x);
        y = curve.Coefficients()[0] + std::copysign(y, x);
        table->Buffer_uint16()[v] =
            static_cast<uint16>(std::lround(std::clamp(black + (1.0 - black) * y, 0.0, 1.0) * 65535.0));
    }
    negative.OpcodeList2().Clear();
    negative.SetLinearization(table);
    negative.SetBlackLevel(linearBlack);
    return true;
}

}  // namespace

TranscodeResult rewriteDng(const uint8_t* data, size_t size, bool lossyJxl, float distance, int effort,
                           const uint8_t* previewJpeg, size_t previewSize, std::vector<uint8_t>& out,
                           std::string& error, float baselineExposureDelta, bool lossless, bool lossyLinear) {
    const bool wantPreview = previewJpeg != nullptr && previewSize > 0;
    const bool wantBaseline = std::isfinite(baselineExposureDelta) && baselineExposureDelta != 0.0f;
    if (!lossyJxl && !wantPreview && !wantBaseline && !lossless) return TranscodeResult::NotApplicable;
    try {
        TranscodeHost host(distance, static_cast<uint32>(effort));
        host.SetSaveDNGVersion(dngVersion_SaveDefault);
        host.SetSaveLinearDNG(false);
        host.SetKeepOriginalFile(false);
        host.SetLossyMosaicJXL(lossyJxl);

        dng_stream stream(data, static_cast<uint32>(size));
        dng_info info;
        info.Parse(host, stream);
        info.PostParse(host);
        if (!info.IsValidDNG()) {
            error = "not a DNG";
            return TranscodeResult::Failed;
        }

        // RawBoy Camera's compression keeps the noise below black.
        AutoPtr<dng_negative> negative(lossyLinear ? CameraNegative::make(host) : host.Make_dng_negative());
        negative->Parse(host, stream, info);
        negative->PostParse(host, stream, info);
        negative->ReadStage1Image(host, stream, info);
        negative->SynchronizeMetadata();

        dng_image_writer writer;
        bool compressed = false;
        if (lossyJxl) {
            negative->BuildStage2Image(host);
            const ClipLevels levels = lossyLinear ? clipLevels(*negative) : ClipLevels();
            // A DNG that isn't a 2x2 CFA mosaic (or is already lossy JPEG XL) skips lossy compression; if no preview
            // or baseline shift was requested either, leave the original file untouched.
            if (negative->NeedLossyCompressMosaicJXL(host)) {
                negative->BuildStage3Image(host);
                negative->LossyCompressMosaicJXL(host, writer);
                if (!negative->RawLossyCompressedImage()) {
                    error = "DNG SDK: lossy compression did not apply";
                    return TranscodeResult::Failed;
                }
                if (lossyLinear && !curveToLinearizationTable(host, *negative, negative->Stage3BlackLevel())) {
                    error = "DNG SDK: unexpected curve in the compressed mosaic";
                    return TranscodeResult::Failed;
                }
                compressed = true;
            } else if (lossyLinear && !negative->GetMosaicInfo() && negative->ColorChannels() == 3 &&
                       !negative->RawLossyCompressedImage()) {
                // Demosaiced raw (Apple ProRAW): a full-size lossy JPEG XL linear DNG, as the Packer's Small raw does.
                negative->BuildStage3Image(host);
                negative->ConvertToProxy(host, writer, kMaxImageSide);
                compressed = true;
            }
            if (compressed && lossyLinear) {
                noteClipLevels(host, *negative, levels);
                keepAppleMakerNote(host, info, data, size, *negative);
            }
        }

        dng_preview_list previews;
        bool previewAdded = false;
        if (wantPreview) {
            previewAdded = appendJpegPreview(host, previewJpeg, previewSize, "RawBoy Camera", previews);
        } else if (lossyLinear && compressed && !wantBaseline) {
            // Writing a new file drops the source's previews, and Photos shows the fitted view from one.
            previewAdded = keepSourcePreview(host, info, data, size, previews);
        }

        bool baselinePatched = false;
        if (wantBaseline) {
            negative->SetBaselineExposure(negative->BaselineExposure() + static_cast<real64>(baselineExposureDelta));
            baselinePatched = true;
        }

        if (!compressed && !previewAdded && !baselinePatched && !lossless) return TranscodeResult::NotApplicable;

        dng_memory_stream outStream(host.Allocator());
        outStream.SetBigEndian(false);
        writer.WriteDNG(host, outStream, *negative.Get(), previewAdded ? &previews : nullptr, dngVersion_SaveDefault,
                        false);
        outStream.Flush();

        const uint64 length = outStream.Length();
        out.resize(static_cast<size_t>(length));
        outStream.SetReadPosition(0);
        outStream.Get(out.data(), static_cast<uint32>(length));
        copyDngDepthTrailer(data, size, out);
        return TranscodeResult::Done;
    } catch (const dng_exception& e) {
        error = "DNG SDK error " + std::to_string(e.ErrorCode());
    } catch (const std::bad_alloc&) {
        error = "DNG SDK: out of memory";
    } catch (...) {
        error = "DNG SDK: unknown error";
    }
    return TranscodeResult::Failed;
}

TranscodeResult transcodeToLossyJxlDng(const uint8_t* data, size_t size, float distance, int effort,
                                       std::vector<uint8_t>& out, std::string& error) {
    return rewriteDng(data, size, true, distance, effort, nullptr, 0, out, error);
}

}  // namespace rawboy
