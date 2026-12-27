// Stage-1 Bayer CFA extraction and reference-DNG clone writer for multi-frame merged / stacked RAWs (RawBoy Camera).
// Compiled only when the Adobe DNG SDK is present in third_party/dng_sdk.
// This product includes DNG technology under license by Adobe.
// Licences: licenses/THIRD_PARTY_NOTICES.txt.

#include "dng_preview_embed.h"
#include "rawboy.h"

#include "dng_auto_ptr.h"
#include "dng_exceptions.h"
#include "dng_host.h"
#include "dng_ifd.h"
#include "dng_image.h"
#include "dng_image_writer.h"
#include "dng_info.h"
#include "dng_memory_stream.h"
#include "dng_mosaic_info.h"
#include "dng_negative.h"
#include "dng_pixel_buffer.h"
#include "dng_preview.h"
#include "dng_rect.h"
#include "dng_stream.h"
#include "dng_tag_values.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <new>

namespace rawboy {

namespace {

bool validateLinearBayerIfd(const dng_ifd& ifd, std::string& error) {
    if (!ifd.fActiveArea.IsEmpty() && ((ifd.fActiveArea.t & 1) != 0 || (ifd.fActiveArea.l & 1) != 0)) {
        error = "DNG with odd ActiveArea origin is unsupported";
        return false;
    }
    if (ifd.fLinearizationTableCount > 0) {
        error = "DNG with LinearizationTable is unsupported";
        return false;
    }
    if (ifd.fBlackLevelDeltaHCount > 0 || ifd.fBlackLevelDeltaVCount > 0) {
        error = "DNG with BlackLevelDeltaH/V is unsupported";
        return false;
    }
    return true;
}

}  // namespace

bool extractDngStage1(const uint8_t* data, size_t size, DngStage1& out, std::string& error) {
    return extractDngStage1(data, size, out, error, [&out](int width, int height) {
        out.pixels.resize(static_cast<size_t>(width) * height);
        return out.pixels.data();
    });
}

bool extractDngStage1(const uint8_t* data, size_t size, DngStage1& out, std::string& error,
                      const std::function<uint16_t*(int, int)>& place) {
    out = DngStage1{};
    if (!data || size == 0) {
        error = "empty DNG";
        return false;
    }
    try {
        dng_host host;
        dng_stream stream(data, static_cast<uint32>(size));
        dng_info info;
        info.Parse(host, stream);
        info.PostParse(host);
        if (!info.IsValidDNG()) {
            error = "not a DNG";
            return false;
        }

        const dng_ifd& mainIfd = *info.fIFD[info.fMainIndex];
        if (!validateLinearBayerIfd(mainIfd, error)) {
            return false;
        }

        AutoPtr<dng_negative> negative(host.Make_dng_negative());
        negative->Parse(host, stream, info);
        negative->PostParse(host, stream, info);
        negative->ReadStage1Image(host, stream, info);

        const dng_image* stage1 = negative->Stage1Image();
        if (!stage1) {
            error = "DNG has no stage-1 image";
            return false;
        }
        if (stage1->Planes() != 1 || stage1->PixelType() != ttShort) {
            error = "DNG stage-1 is not 16-bit single-plane CFA";
            return false;
        }

        const dng_rect bounds = stage1->Bounds();
        if (bounds.W() < 2 || bounds.H() < 2) {
            error = "DNG stage-1 dimensions too small";
            return false;
        }
        out.width = static_cast<int>(bounds.W());
        out.height = static_cast<int>(bounds.H());
        uint16_t* to = place(out.width, out.height);
        if (!to) {
            error = "out of memory";
            return false;
        }

        dng_pixel_buffer buf(bounds, 0, 1, ttShort, pcInterleaved, to);
        stage1->Get(buf);

        const uint32 bRows = mainIfd.fBlackLevelRepeatRows;
        const uint32 bCols = mainIfd.fBlackLevelRepeatCols;
        for (uint32 r = 0; r < 2; ++r) {
            for (uint32 c = 0; c < 2; ++c) {
                const uint32 sr = bRows > 0 ? (r % bRows) : 0;
                const uint32 sc = bCols > 0 ? (c % bCols) : 0;
                out.black[r * 2 + c] = static_cast<float>(mainIfd.fBlackLevel[sr][sc][0]);
            }
        }

        double white = mainIfd.fWhiteLevel[0];
        if (!(white > 0.0)) {
            const uint32 bits = mainIfd.fBitsPerSample[0] > 0 ? mainIfd.fBitsPerSample[0] : 16;
            white = std::ldexp(1.0, static_cast<int>(bits)) - 1.0;
        }
        out.white = static_cast<float>(white);

        if (const dng_mosaic_info* mi = negative->GetMosaicInfo();
            mi && mi->IsColorFilterArray() && mi->fCFAPatternSize == dng_point(2, 2)) {
            for (int r = 0; r < 2; ++r) {
                for (int c = 0; c < 2; ++c) {
                    const uint8 key = mi->fCFAPattern[r][c];
                    out.cfa[r * 2 + c] = key <= 2 ? static_cast<int>(key) : 1;
                }
            }
        }

        if (negative->HasCameraNeutral()) {
            const dng_vector& n = negative->CameraNeutral();
            if (n.Count() >= 3 && n[0] > 0.0 && n[1] > 0.0 && n[2] > 0.0) {
                out.asShotNeutral[0] = static_cast<float>(n[0]);
                out.asShotNeutral[1] = static_cast<float>(n[1]);
                out.asShotNeutral[2] = static_cast<float>(n[2]);
            }
        }

        if (negative->HasNoiseProfile()) {
            const dng_noise_profile& np = negative->NoiseProfile();
            if (np.IsValid() && np.NumFunctions() > 0) {
                double sumS = 0.0;
                double sumO = 0.0;
                for (uint32 i = 0; i < np.NumFunctions(); ++i) {
                    sumS += np.NoiseFunction(i).Scale();
                    sumO += np.NoiseFunction(i).Offset();
                }
                out.noiseScale = static_cast<float>(sumS / np.NumFunctions());
                out.noiseOffset = static_cast<float>(sumO / np.NumFunctions());
            }
        }
        return true;
    } catch (const dng_exception& e) {
        error = "DNG SDK error " + std::to_string(e.ErrorCode());
    } catch (const std::bad_alloc&) {
        error = "DNG SDK: out of memory";
    } catch (...) {
        error = "DNG SDK: unknown error";
    }
    return false;
}

bool writeMergedCfaDng(const uint8_t* refDng, size_t refDngSize, const uint16_t* pixels, int width, int height,
                       const float* black4, float white, float extraBaselineEv, float effectiveFrames,
                       const uint8_t* previewJpeg, size_t previewSize, std::vector<uint8_t>& out,
                       std::string& error) {
    if (!refDng || refDngSize == 0 || !pixels || width < 2 || height < 2) {
        error = "invalid merged CFA DNG input";
        return false;
    }
    try {
        dng_host host;
        host.SetSaveDNGVersion(dngVersion_SaveDefault);
        host.SetSaveLinearDNG(false);
        host.SetKeepOriginalFile(false);

        dng_stream stream(refDng, static_cast<uint32>(refDngSize));
        dng_info info;
        info.Parse(host, stream);
        info.PostParse(host);
        if (!info.IsValidDNG()) {
            error = "reference is not a valid DNG";
            return false;
        }

        const dng_ifd& mainIfd = *info.fIFD[info.fMainIndex];
        if (!validateLinearBayerIfd(mainIfd, error)) {
            return false;
        }

        AutoPtr<dng_negative> negative(host.Make_dng_negative());
        negative->Parse(host, stream, info);
        negative->PostParse(host, stream, info);
        negative->ReadStage1Image(host, stream, info);
        negative->SynchronizeMetadata();

        const dng_image* origStage1 = negative->Stage1Image();
        if (!origStage1 || origStage1->Planes() != 1 || origStage1->Bounds().W() != static_cast<uint32>(width) ||
            origStage1->Bounds().H() != static_cast<uint32>(height)) {
            error = "merged pixel dimensions do not match reference DNG stage-1";
            return false;
        }

        dng_rect bounds(static_cast<int32>(height), static_cast<int32>(width));
        AutoPtr<dng_image> stage1(host.Make_dng_image(bounds, 1, ttShort));
        dng_pixel_buffer buf(bounds, 0, 1, ttShort, pcInterleaved, const_cast<uint16_t*>(pixels));
        stage1->Put(buf);
        negative->SetStage1Image(stage1);
        // Drop any cached compressed tiles or raw digests from the reference so WriteDNG encodes the merged pixels
        // freshly instead of emitting stale digests or original lossy tiles (see dng_pack.cpp).
        negative->ClearRawLossyCompressedImage();
        negative->ClearRawLossyCompressedImageDigest();
        negative->ClearRawImageDigest();

        if (black4) {
            negative->SetQuadBlacks(black4[0], black4[1], black4[2], black4[3]);
        }
        if (std::isfinite(white) && white > 0.0f) {
            const uint32 wVal = static_cast<uint32>(std::clamp<long>(std::lround(white), 1L, 65535L));
            negative->SetWhiteLevel(wVal);
        }
        if (std::isfinite(extraBaselineEv) && extraBaselineEv != 0.0f) {
            negative->SetBaselineExposure(negative->BaselineExposure() + static_cast<real64>(extraBaselineEv));
        }

        // Scale NoiseProfile for both multi-frame averaging and any highlight-extension white-level expansion.
        if (negative->HasNoiseProfile()) {
            const dng_noise_profile& np = negative->NoiseProfile();
            if (np.IsValid() && np.NumFunctions() > 0) {
                const double headroom = (std::isfinite(extraBaselineEv) && extraBaselineEv > 0.0f)
                                            ? std::exp2(static_cast<double>(extraBaselineEv))
                                            : 1.0;
                const double frames =
                    (std::isfinite(effectiveFrames) && effectiveFrames > 1.0f) ? static_cast<double>(effectiveFrames)
                                                                               : 1.0;
                if (headroom > 1.0 || frames > 1.0) {
                    dng_std_vector<dng_noise_function> funcs;
                    funcs.reserve(np.NumFunctions());
                    for (uint32 i = 0; i < np.NumFunctions(); ++i) {
                        const dng_noise_function& f = np.NoiseFunction(i);
                        funcs.push_back(dng_noise_function(f.Scale() / (headroom * frames),
                                                           f.Offset() / (headroom * headroom * frames)));
                    }
                    negative->SetNoiseProfile(dng_noise_profile(funcs));
                }
            }
        }

        dng_preview_list previews;
        bool previewAdded = false;
        if (previewJpeg && previewSize > 0) {
            previewAdded = appendJpegPreview(host, previewJpeg, previewSize, "RawBoy Camera", previews);
        }

        dng_image_writer writer;
        dng_memory_stream outStream(host.Allocator());
        outStream.SetBigEndian(false);
        writer.WriteDNG(host, outStream, *negative.Get(), previewAdded ? &previews : nullptr, dngVersion_SaveDefault,
                        false);
        outStream.Flush();

        const uint64 length = outStream.Length();
        out.resize(static_cast<size_t>(length));
        outStream.SetReadPosition(0);
        outStream.Get(out.data(), static_cast<uint32>(length));
        copyDngDepthTrailer(refDng, refDngSize, out);
        return true;
    } catch (const dng_exception& e) {
        error = "DNG SDK error " + std::to_string(e.ErrorCode());
    } catch (const std::bad_alloc&) {
        error = "DNG SDK: out of memory";
    } catch (...) {
        error = "DNG SDK: unknown error";
    }
    return false;
}

}  // namespace rawboy
