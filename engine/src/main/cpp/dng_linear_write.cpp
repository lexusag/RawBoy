// 16-bit Linear RGB DNG writer (PhotometricInterpretation = LinearRaw, linear Rec.2020 D65) for RawBoy Camera's
// 30 fps Metal long-exposure pipeline (Wave 6 / T5.1).
// Compiled only when the Adobe DNG SDK is present in third_party/dng_sdk.
// This product includes DNG technology under license by Adobe.
// Licences: licenses/THIRD_PARTY_NOTICES.txt.

#include "color_math.h"
#include "dng_preview_embed.h"
#include "rawboy.h"

#include "dng_auto_ptr.h"
#include "dng_camera_profile.h"
#include "dng_date_time.h"
#include "dng_exceptions.h"
#include "dng_exif.h"
#include "dng_host.h"
#include "dng_image.h"
#include "dng_image_writer.h"
#include "dng_matrix.h"
#include "dng_memory_stream.h"
#include "dng_negative.h"
#include "dng_orientation.h"
#include "dng_pixel_buffer.h"
#include "dng_preview.h"
#include "dng_rect.h"
#include "dng_tag_values.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <new>

namespace rawboy {

namespace {

void setPositiveRational(dng_urational& r, double v, uint32 den) {
    if (std::isfinite(v) && v > 0.0) r.Set_real64(v, den);
}

void fillLinearExif(dng_exif& exif, const PhotoMetadata& m) {
    if (!m.make.empty()) exif.fMake.Set(m.make.c_str());
    if (!m.model.empty()) exif.fModel.Set(m.model.c_str());
    if (!m.lensModel.empty()) exif.fLensName.Set(m.lensModel.c_str());
    if (!m.lensMake.empty()) exif.fLensMake.Set(m.lensMake.c_str());
    if (!m.artist.empty()) exif.fArtist.Set(m.artist.c_str());
    if (!m.copyright.empty()) exif.fCopyright.Set(m.copyright.c_str());

    if (std::isfinite(m.exposureTime) && m.exposureTime > 0.0) {
        if (m.exposureTime < 1.0) {
            const uint32 den = static_cast<uint32>(std::max(1.0, std::round(1.0 / m.exposureTime))) * 10u;
            exif.fExposureTime.Set_real64(m.exposureTime, den);
        } else {
            exif.fExposureTime.Set_real64(m.exposureTime, 10);
        }
        exif.fExposureTime.ReduceByFactor(10);
    }
    setPositiveRational(exif.fFNumber, m.fNumber, 100);
    if (std::isfinite(m.exposureBias)) {
        exif.fExposureBiasValue.Set_real64(m.exposureBias, 100);
    }
    setPositiveRational(exif.fFocalLength, m.focalLength, 100);
    if (std::isfinite(m.focalLength35mm) && m.focalLength35mm > 0.0) {
        exif.fFocalLengthIn35mmFilm = static_cast<uint32>(std::lround(m.focalLength35mm));
    }
    if (std::isfinite(m.iso) && m.iso > 0.0f) {
        exif.fISOSpeedRatings[0] = static_cast<uint32>(std::lround(m.iso));
    }
    if (m.dateTimeOriginal.size() >= 19) {
        int y = 0, mo = 0, d = 0, h = 0, mi = 0, s = 0;
        if (std::sscanf(m.dateTimeOriginal.c_str(), "%d:%d:%d %d:%d:%d", &y, &mo, &d, &h, &mi, &s) == 6) {
            dng_date_time_info info;
            info.SetDateTime(dng_date_time(static_cast<uint32>(y), static_cast<uint32>(mo), static_cast<uint32>(d),
                                           static_cast<uint32>(h), static_cast<uint32>(mi), static_cast<uint32>(s)));
            exif.fDateTimeOriginal = info;
            exif.fDateTimeDigitized = info;
        }
    }
    if (m.hasGps) {
        exif.fGPSVersionID = 0x02030000;
        exif.fGPSLatitudeRef.Set(m.gpsLatitudeRef == 'S' ? "S" : "N");
        exif.fGPSLongitudeRef.Set(m.gpsLongitudeRef == 'W' ? "W" : "E");
        for (int i = 0; i < 3; ++i) {
            exif.fGPSLatitude[i].Set_real64(std::fabs(m.gpsLatitude[i]), 10000);
            exif.fGPSLongitude[i].Set_real64(std::fabs(m.gpsLongitude[i]), 10000);
        }
        if (std::isfinite(m.gpsAltitude)) {
            exif.fGPSAltitudeRef = m.gpsBelowSeaLevel ? 1 : 0;
            exif.fGPSAltitude.Set_real64(std::fabs(m.gpsAltitude), 100);
        }
        if (std::isfinite(m.gpsTimeStamp[0]) && std::isfinite(m.gpsTimeStamp[1]) && std::isfinite(m.gpsTimeStamp[2])) {
            for (int i = 0; i < 3; ++i) {
                exif.fGPSTimeStamp[i].Set_real64(std::max(0.0, m.gpsTimeStamp[i]), 100);
            }
        }
        if (!m.gpsDateStamp.empty()) {
            exif.fGPSDateStamp.Set(m.gpsDateStamp.c_str());
        }
    }
}

}  // namespace

bool writeLinearRgbDng(const uint16_t* pixels, int width, int height, float baselineExposure, int orientation,
                       const PhotoMetadata* metadata, const uint8_t* previewJpeg, size_t previewSize,
                       std::vector<uint8_t>& out, std::string& error) {
    if (!pixels || width < 2 || height < 2) {
        error = "invalid linear RGB DNG input";
        return false;
    }
    try {
        dng_host host;
        host.SetSaveDNGVersion(dngVersion_SaveDefault);
        host.SetSaveLinearDNG(false);
        host.SetKeepOriginalFile(false);

        AutoPtr<dng_negative> neg(host.Make_dng_negative());

        std::string uniqueModel = "RawBoy Linear";
        if (metadata) {
            if (!metadata->make.empty() && !metadata->model.empty()) {
                uniqueModel = metadata->make + " " + metadata->model;
            } else if (!metadata->model.empty()) {
                uniqueModel = metadata->model;
            }
        }
        neg->SetModelName(uniqueModel.c_str());

        // 3-channel LinearRaw (no mosaic info => PhotometricInterpretation = piLinearRaw = 34892).
        neg->SetColorChannels(3);
        neg->SetColorKeys(colorKeyRed, colorKeyGreen, colorKeyBlue);

        const dng_rect bounds(static_cast<int32>(height), static_cast<int32>(width));
        AutoPtr<dng_image> image(host.Make_dng_image(bounds, 3, ttShort));
        dng_pixel_buffer buf(bounds, 0, 3, ttShort, pcInterleaved, const_cast<uint16_t*>(pixels));
        image->Put(buf);
        neg->SetStage1Image(image);

        neg->SetBlackLevel(0.0);
        neg->SetWhiteLevel(65535);
        neg->SetDefaultCropOrigin(0u, 0u);
        neg->SetDefaultCropSize(static_cast<uint32>(width), static_cast<uint32>(height));
        neg->SetActiveArea(bounds);

        const int clampedOrient = (orientation >= 1 && orientation <= 8) ? orientation : 1;
        dng_orientation dngOrient;
        dngOrient.SetTIFF(static_cast<uint32>(clampedOrient));
        neg->SetBaseOrientation(dngOrient);

        // Exact XYZ (D65) -> linear Rec.2020 matrix for both illuminants so both LibRaw (picks D65) and Adobe DNG SDK
        // / Lightroom / Apple Photos interpolate to the exact same colorimetric linear Rec.2020 space.
        const auto& cm = kXyzToRec2020.m;
        const dng_matrix_3by3 xyzToRec2020(cm[0][0], cm[0][1], cm[0][2], cm[1][0], cm[1][1], cm[1][2], cm[2][0],
                                           cm[2][1], cm[2][2]);
        AutoPtr<dng_camera_profile> profile(new dng_camera_profile);
        profile->SetName("RawBoy Linear Rec.2020");
        profile->SetCalibrationIlluminant1(lsStandardLightA);
        profile->SetColorMatrix1(xyzToRec2020);
        profile->SetCalibrationIlluminant2(lsD65);
        profile->SetColorMatrix2(xyzToRec2020);
        neg->AddProfile(profile);
        neg->SetCameraNeutral(dng_vector_3(1.0, 1.0, 1.0));

        if (std::isfinite(baselineExposure)) {
            neg->SetBaselineExposure(static_cast<real64>(baselineExposure));
        }
        if (metadata) {
            fillLinearExif(*neg->GetExif(), *metadata);
        }
        neg->SynchronizeMetadata();

        dng_preview_list previews;
        bool previewAdded = false;
        if (previewJpeg && previewSize > 0) {
            previewAdded = appendJpegPreview(host, previewJpeg, previewSize, "RawBoy Camera", previews);
        }

        dng_image_writer writer;
        dng_memory_stream outStream(host.Allocator());
        outStream.SetBigEndian(false);
        writer.WriteDNG(host, outStream, *neg.Get(), previewAdded ? &previews : nullptr, dngVersion_SaveDefault, false);
        outStream.Flush();

        const uint64 length = outStream.Length();
        out.resize(static_cast<size_t>(length));
        outStream.SetReadPosition(0);
        outStream.Get(out.data(), static_cast<uint32>(length));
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
