// DNG decoding through the Adobe DNG SDK (handles JPEG XL-compressed DNG 1.7).
// Compiled only when the SDK is present in third_party/dng_sdk (required for release builds).
// This product includes DNG technology under license by Adobe.
// Licences: licenses/THIRD_PARTY_NOTICES.txt.

#include "rawboy.h"
#include "clip_plateau.h"
#include "color_math.h"
#include "dng_camera_negative.h"
#include "gain_evaluator.h"

#include "dng_auto_ptr.h"
#include "dng_camera_profile.h"
#include "dng_color_spec.h"
#include "dng_exceptions.h"
#include "dng_exif.h"
#include "dng_host.h"
#include "dng_ifd.h"
#include "dng_image.h"
#include "dng_info.h"
#include "dng_negative.h"
#include "dng_opcode_list.h"
#include "dng_opcodes.h"
#include "dng_orientation.h"
#include "dng_pixel_buffer.h"
#include "dng_rect.h"
#include "dng_stream.h"
#include "dng_tag_values.h"
#include "dng_xy_coord.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

namespace {
/** "Make Model", or the model alone when it already starts with the make ("Canon EOS R5"); trimmed, empty if no model. */
std::string cameraName(std::string make, std::string model) {
    auto trim = [](std::string& v) {
        v.erase(v.find_last_not_of(" \t") + 1);
        v.erase(0, std::min(v.size(), v.find_first_not_of(" \t")));
    };
    trim(make);
    trim(model);
    if (model.empty()) return "";
    if (make.empty() || (model.size() >= make.size() &&
                         std::equal(make.begin(), make.end(), model.begin(), [](unsigned char a, unsigned char b) {
                             return std::tolower(a) == std::tolower(b);
                         })))
        return model;
    return make + " " + model;
}
}  // namespace

namespace rawboy {

namespace {

double value(const dng_urational& r) { return r.d ? static_cast<double>(r.n) / r.d : NAN; }
double value(const dng_srational& r) { return r.d ? static_cast<double>(r.n) / r.d : NAN; }

/** EXIF essentials from the SDK's parsed EXIF (see PhotoMetadata). */
void readMetadata(const dng_exif& e, PhotoMetadata& m) {
    m.make = e.fMake.Get();
    m.model = e.fModel.Get();
    m.lensMake = e.fLensMake.Get();
    m.lensModel = e.fLensName.Get();
    m.artist = e.fArtist.Get();
    m.copyright = e.fCopyright.Get();
    m.iso = static_cast<float>(e.fISOSpeedRatings[0]);
    m.exposureTime = value(e.fExposureTime);
    m.fNumber = value(e.fFNumber);
    m.exposureBias = value(e.fExposureBiasValue);
    m.focalLength = value(e.fFocalLength);
    if (e.fFocalLengthIn35mmFilm > 0) m.focalLength35mm = e.fFocalLengthIn35mmFilm;
    const dng_date_time_info& dt = e.fDateTimeOriginal;
    if (dt.IsValid()) {
        const dng_date_time& t = dt.DateTime();
        char buf[32];
        std::snprintf(buf, sizeof buf, "%04u:%02u:%02u %02u:%02u:%02u", t.fYear, t.fMonth, t.fDay, t.fHour, t.fMinute,
                      t.fSecond);
        m.dateTimeOriginal = buf;
        m.subSecTimeOriginal = dt.Subseconds().Get();
        m.offsetTimeOriginal = dt.OffsetTime().Get();
    }
    const char latRef = e.fGPSLatitudeRef.Get()[0];
    const char lonRef = e.fGPSLongitudeRef.Get()[0];
    if (e.fGPSVersionID != 0 && (latRef == 'N' || latRef == 'S') && (lonRef == 'E' || lonRef == 'W')) {
        m.hasGps = true;
        for (int i = 0; i < 3; ++i) {
            m.gpsLatitude[i] = value(e.fGPSLatitude[i]);
            m.gpsLongitude[i] = value(e.fGPSLongitude[i]);
            if (std::isnan(m.gpsLatitude[i])) m.gpsLatitude[i] = 0;
            if (std::isnan(m.gpsLongitude[i])) m.gpsLongitude[i] = 0;
        }
        m.gpsLatitudeRef = latRef;
        m.gpsLongitudeRef = lonRef;
        m.gpsAltitude = value(e.fGPSAltitude);
        m.gpsBelowSeaLevel = e.fGPSAltitudeRef == 1;
        for (int i = 0; i < 3; ++i) m.gpsTimeStamp[i] = value(e.fGPSTimeStamp[i]);
        m.gpsDateStamp = e.fGPSDateStamp.Get();
    }
}

/** What the conversion LibRaw's way needs from a negative (BlackFix::sdkAsLibRaw). */
struct LibRawWay {
    Mat3 camFromXyz{};  // AnalogBalance x CameraCalibration x the D65 (else a daylight) ColorMatrix, as dngCamFromXyz
    double neutral[3] = {1, 1, 1};
};

/** False when the original wasn't read by LibRaw either, or a tag is missing: the usual conversion then. Before stage 3. */
bool libRawWay(dng_negative& negative, const dng_rect& frame, LibRawWay& out) {
    const dng_mosaic_info* mosaic = negative.GetMosaicInfo();
    if (negative.ColorChannels() != 3 || !negative.HasCameraNeutral()) return false;
    // iPhone selfie Bayer DNGs (see decodeWithLibRaw): the SDK reads their originals too, and their edits hold its white.
    const dng_exif* exif = negative.GetExif();
    if (mosaic && frame.H() > frame.W() && exif && std::string(exif->fMake.Get()) == "Apple") return false;

    dng_camera_profile profile;
    if (!negative.GetProfileByID(dng_camera_profile_id(), profile)) return false;
    const uint32 light[2] = {profile.CalibrationIlluminant1(), profile.CalibrationIlluminant2()};
    const bool has[2] = {profile.HasColorMatrix1(), profile.HasColorMatrix2()};
    int pick = -1;
    for (int pass = 0; pass < 2 && pick < 0; ++pass)
        for (int i = 0; i < 2 && pick < 0; ++i) {
            const bool daylight = light[i] == lsDaylight || light[i] == lsD55 || light[i] == lsD75 || light[i] == lsD50 ||
                                  light[i] == lsFlash;
            if (has[i] && (pass == 0 ? light[i] == lsD65 : daylight)) pick = i;
        }
    if (pick < 0) return false;
    const dng_matrix color = pick == 0 ? profile.ColorMatrix1() : profile.ColorMatrix2();
    const dng_matrix calibration = pick == 0 ? negative.CameraCalibration1() : negative.CameraCalibration2();
    const bool calibrated = calibration.Rows() == 3 && calibration.Cols() == 3;
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            double v = 0;
            for (int k = 0; k < 3; ++k) v += (calibrated ? calibration[r][k] : (r == k ? 1.0 : 0.0)) * color[k][c];
            out.camFromXyz.m[r][c] = negative.AnalogBalance(r) * v;
        }
        out.neutral[r] = negative.CameraNeutral()[r];
        if (!(out.neutral[r] > 0)) return false;
    }
    Mat3 inverse{};
    return invert(out.camFromXyz, inverse);
}

/** What the original's file said of its clipping (kPrivateBrightest): zeros without a note. */
struct ClipNote {
    /** The file has the note: RawBoy Camera compressed it. */
    bool present = false;
    float brightest = 0;
    float plateau[3] = {0, 0, 0};
    /** The note has the plateaus (files of the first builds that compressed hold the brightest sample alone). */
    bool hasPlateaus = false;
};

ClipNote clipNote(const dng_info& info, const uint8_t* data, size_t size) {
    ClipNote note;
    const uint64 offset = info.fShared->fDNGPrivateDataOffset, count = info.fShared->fDNGPrivateDataCount;
    constexpr size_t name = sizeof kPrivateBrightest;
    if (count <= name || offset > size || count > size - offset) return note;
    if (std::memcmp(data + offset, kPrivateBrightest, name) != 0) return note;
    note.present = true;
    const std::string text(reinterpret_cast<const char*>(data + offset + name), static_cast<size_t>(count - name));
    float* values[4] = {&note.brightest, &note.plateau[0], &note.plateau[1], &note.plateau[2]};
    const char* at = text.c_str();
    int read = 0;
    for (float* value : values) {
        char* end = nullptr;
        const double v = std::strtod(at, &end);
        if (end == at) break;
        if (v > 0 && v <= 1) *value = static_cast<float>(v);
        at = end;
        ++read;
    }
    note.hasPlateaus = read == 4;
    return note;
}

/** Whether RawBoy's own lens code does everything in the negative's OpcodeList3. */
bool ownLensOpcodes(const dng_opcode_list& list) {
    for (uint32 i = 0; i < list.Count(); ++i) {
        const uint32 id = list.Entry(i).OpcodeID();
        if (id != dngOpcode_WarpRectilinear && id != dngOpcode_FixVignetteRadial && id != dngOpcode_GainMap) return false;
    }
    return true;
}

/** Stage 2's samples no further below its black than [footroom] of the range. */
void cutBelowBlack(dng_negative& negative, float footroom) {
    dng_image* stage2 = const_cast<dng_image*>(negative.Stage2Image());
    if (stage2->PixelType() != ttShort || stage2->Planes() != 1) return;
    const double black = negative.Stage3BlackLevel();
    const uint16_t least = static_cast<uint16_t>(std::max(0.0, std::round(black - footroom * (65535.0 - black))));
    const dng_rect bounds = stage2->Bounds();
    std::vector<uint16_t> row(bounds.W());
    for (int32 y = bounds.t; y < bounds.b; ++y) {
        dng_pixel_buffer buffer(dng_rect(y, bounds.l, y + 1, bounds.r), 0, 1, ttShort, pcInterleaved, row.data());
        stage2->Get(buffer);
        for (uint16_t& v : row) v = std::max(v, least);
        stage2->Put(buffer);
    }
}

/** How far lossy JPEG XL spreads the pile of clipped samples, of 65535 (distance 0.2, an iPhone's Bayer raw). */
constexpr float kLossySpread = 240.0f;

/** LibRaw's rgb_cam (sRGB -> camera with each row summing to 1, so white stays white, inverted) on to Rec.2020. */
bool matricesOf(const LibRawWay& way, Mat3& toRec2020, Mat3& xyzFromCam) {
    Mat3 camFromRgb = multiply(way.camFromXyz, kSrgbToXyz);
    for (auto& row : camFromRgb.m) {
        const double sum = row[0] + row[1] + row[2];
        if (!(sum > 0)) return false;
        for (double& v : row) v /= sum;
    }
    Mat3 rgbFromCam{};
    if (!invert(camFromRgb, rgbFromCam) || !invert(way.camFromXyz, xyzFromCam)) return false;
    toRec2020 = multiply(kSrgbToRec2020, rgbFromCam);
    return true;
}

/**
 * [cam] (camera RGB, 0..1 of the file's range, sensor orientation) -> out.rgb, step for step as decodeWithLibRaw does it.
 * out.lens holds the OpcodeList3 the SDK was kept from applying, if any. [note]: clipNote. [lossy]: the samples were
 * stored as lossy JPEG XL. [pedestal]: how far below black, of the file's range, the noise is kept (0: clipped at black).
 */
bool convertAsLibRaw(const std::vector<float>& cam, int w, int h, bool cfa, const LibRawWay& way, bool clipPlateau,
                     const ClipNote& note, bool lossy, float exposure, float pedestal, DecodedImage& out) {
    Mat3 toRec2020{}, xyzFromCam{};
    if (!matricesOf(way, toRec2020, xyzFromCam)) return false;
    float m[9];
    for (int r = 0; r < 3; ++r)
        for (int c = 0; c < 3; ++c) m[r * 3 + c] = static_cast<float>(toRec2020.m[r][c]) * exposure / 65535.0f;

    // LibRaw takes the brightest sample for the white level when that is over 3/4 of the file's (adjust_maximum): an
    // iPhone's Bayer sensor clips at 3567 of WhiteLevel 4095, and measured against 4095 nothing counts as blown.
    const float brightest = note.brightest > 0.0f ? note.brightest : *std::max_element(cam.begin(), cam.end());
    const float white = brightest > 0.75f && brightest < 1.0f ? brightest : 1.0f;
    const double least = std::min({way.neutral[0], way.neutral[1], way.neutral[2]});
    float gain[3], clip[3];
    for (int c = 0; c < 3; ++c) {
        clip[c] = static_cast<float>(least / way.neutral[c]) * 65535.0f;
        gain[c] = clip[c] / white;
    }
    if (clipPlateau && cfa && lossy && note.hasPlateaus) {
        // Looked for in the original, before compression (detectClipPlateaus' own limits).
        for (int c = 0; c < 3; ++c) {
            const float at = note.plateau[c] * gain[c];
            if (at >= 0.1f * clip[c] && at < 0.995f * clip[c]) clip[c] = at;
        }
    } else if (clipPlateau && cfa) {
        std::vector<uint16_t> levels(cam.size());
        parallelRows(h, [&](int begin, int end) {
            for (size_t i = size_t(begin) * w * 3; i < size_t(end) * w * 3; ++i)
                levels[i] = static_cast<uint16_t>(std::clamp(cam[i] * gain[i % 3], 0.0f, 65535.0f));
        });
        const float none[3] = {0, 0, 0};
        const auto spreadOf = [](float g) { return std::max(2, static_cast<int>(kLossySpread * g / 65535.0f)); };
        const int spread[3] = {spreadOf(gain[0]), spreadOf(gain[1]), spreadOf(gain[2])};
        detectClipPlateaus(levels.data(), size_t(w) * h, 3, 1.0f, none, clip, lossy ? spread : nullptr);
    }
    out.clipLevel = (clip[0] + clip[1] + clip[2]) / 3.0f * exposure / 65535.0f;
    // decodeWithLibRaw's keepBelow and nearBlack: negatives survive only near black, not in a saturated colour after the matrix.
    const float footroom = pedestal / white * 65535.0f;
    const float keepBelow = -footroom * exposure / 65535.0f;
    const float nearBlack = 2.0f * footroom;

    std::vector<MapPlane> maps[3];
    for (const GainMap& g : out.lens.gainMaps)
        for (uint32_t p = g.plane; p < g.plane + g.planes && p < 3; ++p) maps[p].push_back({&g, p - g.plane});
    const GainEvaluator gains[3] = {GainEvaluator(maps[0], w), GainEvaluator(maps[1], w), GainEvaluator(maps[2], w)};
    parallelRows(h, [&](int begin, int end) {
        std::vector<std::vector<float>> rows[3];
        for (int y = begin; y < end; ++y) {
            for (int c = 0; c < 3; ++c)
                if (!gains[c].empty()) gains[c].prepareRow(double(y) / h, rows[c]);
            const float* in = cam.data() + size_t(y) * w * 3;
            uint16_t* o = out.rgb.data() + size_t(y) * w * 3;
            for (int x = 0; x < w; ++x, in += 3, o += 3) {
                float c[3] = {in[0] * gain[0], in[1] * gain[1], in[2] * gain[2]};
                blendClipped(c, clip);
                for (int k = 0; k < 3; ++k)
                    if (!gains[k].empty()) c[k] *= gains[k].gain(rows[k], x);
                const bool dark = keepBelow < 0.0f && std::max({c[0], c[1], c[2]}) < nearBlack;
                for (int r = 0; r < 3; ++r) {
                    const float v = m[r * 3] * c[0] + m[r * 3 + 1] * c[1] + m[r * 3 + 2] * c[2];
                    o[r] = dark ? floatToHalfSigned(v, keepBelow) : floatToHalf(v);
                }
            }
        }
    });
    out.shading = averageGrid(maps[1]);
    whiteOfNeutral(xyzFromCam, {way.neutral[0], way.neutral[1], way.neutral[2]}, out.whiteX, out.whiteY);
    return true;
}

/** RawBoy Camera's compressed Bayer raw, parsed and not decoded. */
struct PackedMosaic {
    dng_host host;
    dng_stream stream;
    dng_info info;
    AutoPtr<dng_negative> negative;
    dng_rect frame;          // the active area
    uint32_t black = 0;      // the BlackLevel tag: what the LinearizationTable gives for black, of 65535
    LibRawWay way;

    PackedMosaic(const uint8_t* data, size_t size) : stream(data, static_cast<uint32>(size)) {}

    /** False for any other file, older builds' compressed ones (no table) included: they take the full decode. */
    bool parse(const uint8_t* data, size_t size) {
        info.Parse(host, stream);
        info.PostParse(host);
        if (!info.IsValidDNG()) return false;
        const dng_ifd& main = *info.fIFD[info.fMainIndex];
        if (main.fCompression != ccJXL || !(main.fJXLDistance > 0.0f) || !clipNote(info, data, size).present ||
            main.fPhotometricInterpretation != piCFA || main.fLinearizationTableCount == 0 ||
            main.fWhiteLevel[0] != 65535.0)
            return false;
        negative.Reset(CameraNegative::make(host));
        negative->Parse(host, stream, info);
        negative->PostParse(host, stream, info);
        const dng_mosaic_info* mosaic = negative->GetMosaicInfo();
        if (!mosaic || !mosaic->IsColorFilterArray() || mosaic->fCFAPatternSize != dng_point(2, 2)) return false;
        frame = main.fActiveArea.IsEmpty() ? dng_rect(main.fImageLength, main.fImageWidth) : main.fActiveArea;
        const double level = main.fBlackLevel[0][0][0];
        if (!(level > 0 && level < 65535) || level != std::floor(level)) return false;
        black = static_cast<uint32_t>(level);
        return libRawWay(*negative, frame, way);
    }
};

}  // namespace

bool readCompressedMosaic(const uint8_t* data, size_t size, DecodedImage& out, Mosaic& mosaic, std::string& error,
                          const BlackFix& blackFix) {
    try {
        PackedMosaic packed(data, size);
        Mat3 toRec2020{}, xyzFromCam{};
        if (!blackFix.any() || !packed.parse(data, size) || !matricesOf(packed.way, toRec2020, xyzFromCam)) {
            error = "not a compressed Bayer raw of the camera's";
            return false;
        }
        dng_negative& negative = *packed.negative;
        const dng_mosaic_info& cfa = *negative.GetMosaicInfo();
        mosaic.width = static_cast<int>(packed.frame.W());
        mosaic.height = static_cast<int>(packed.frame.H());
        mosaic.left = mosaic.top = 0;  // the samples are the active area alone
        for (int i = 0; i < 4; ++i) {
            const uint8 key = cfa.fCFAPattern[i / 2][i % 2];
            mosaic.colour[i] = key <= 2 ? key : 1;
        }
        const double baseline = negative.BaselineExposure();
        const bool hasBaseline = baseline > -10.0 && baseline < 10.0;
        if (hasBaseline) out.baselineExposure = static_cast<float>(baseline);
        const float scale = hasBaseline ? static_cast<float>(std::exp2(baseline)) : 1.0f;
        for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 3; ++c) mosaic.toRec2020[r * 3 + c] = static_cast<float>(toRec2020.m[r][c]) * scale;
        const double range = 65535.0 - packed.black;
        const double least = std::min({packed.way.neutral[0], packed.way.neutral[1], packed.way.neutral[2]});
        for (int c = 0; c < 3; ++c) {
            const double mul = least / packed.way.neutral[c];
            mosaic.black[c] = static_cast<float>(packed.black);
            mosaic.gain[c] = static_cast<float>(mul / range);
            mosaic.clip[c] = static_cast<float>(mul);
        }
        // Noted before the compression, which smears the pile. A sensor clips at one level: greens often have no sharp one.
        const ClipNote note = clipNote(packed.info, data, size);
        const float level = std::max({note.plateau[0], note.plateau[1], note.plateau[2]});
        if (level >= 0.7f && level < 0.995f) mosaic.blown = level;
        // exactBlack's automatic pedestal (0.25% of the range).
        const float pedestal = blackFix.pedestal == 0.0f ? 0.0f : 0.0025f;
        mosaic.keepBelow = -pedestal * scale;
        mosaic.nearBlack = 2.0f * pedestal;
        out.clipLevel = (mosaic.clip[0] + mosaic.clip[1] + mosaic.clip[2]) / 3.0f * scale;

        LensOpcodes lens;
        parseDngOpcodes(data, size, lens);
        // OpcodeList2 was applied to the samples before they were compressed.
        lens.gainMaps.erase(std::remove_if(lens.gainMaps.begin(), lens.gainMaps.end(),
                                           [](const GainMap& g) { return g.list != 3; }),
                            lens.gainMaps.end());
        mosaicShading(lens, mosaic, out);

        out.orientation = static_cast<int>(negative.Orientation().GetTIFF());
        const bool swap = out.orientation >= 5 && out.orientation <= 8;
        out.width = swap ? mosaic.height : mosaic.width;
        out.height = swap ? mosaic.width : mosaic.height;
        out.sensorWidth = mosaic.width;
        out.sensorHeight = mosaic.height;
        out.lens = std::move(lens);
        whiteOfNeutral(xyzFromCam, {packed.way.neutral[0], packed.way.neutral[1], packed.way.neutral[2]}, out.whiteX,
                       out.whiteY);
        out.decoder = "mosaic";
        if (const dng_exif* exif = negative.GetExif()) {
            out.camera = std::string(exif->fMake.Get()) + " " + negative.ModelName().Get();
            out.lensName = exif->fLensName.Get();
            out.iso = static_cast<float>(exif->fISOSpeedRatings[0]);
            readMetadata(*exif, out.metadata);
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

bool extractCompressedMosaic(const uint8_t* data, size_t size, DngStage1& out, std::string& error,
                             const std::function<uint16_t*(int, int)>& place) {
    out = DngStage1{};
    try {
        PackedMosaic packed(data, size);
        if (!packed.parse(data, size)) {
            error = "not a compressed Bayer raw of the camera's";
            return false;
        }
        dng_negative& negative = *packed.negative;
        negative.ReadStage1Image(packed.host, packed.stream, packed.info);
        negative.BuildStage2Image(packed.host);
        const dng_image* stage2 = negative.Stage2Image();
        const dng_rect bounds = stage2 ? stage2->Bounds() : dng_rect();
        if (!stage2 || stage2->Planes() != 1 || stage2->PixelType() != ttShort || bounds.W() != packed.frame.W() ||
            bounds.H() != packed.frame.H()) {
            error = "unexpected linear image in the compressed raw";
            return false;
        }
        out.width = static_cast<int>(bounds.W());
        out.height = static_cast<int>(bounds.H());
        uint16_t* to = place(out.width, out.height);
        if (!to) {
            error = "out of memory";
            return false;
        }
        dng_pixel_buffer buffer(bounds, 0, 1, ttShort, pcInterleaved, to);
        stage2->Get(buffer);
        // Stage 2's own black, moved to the tag's if the SDK chose another.
        const int from = negative.Stage3BlackLevel(), level = static_cast<int>(packed.black);
        if (from != level) {
            const double k = double(65535 - level) / (65535 - from);
            parallelRows(out.height, [&](int begin, int end) {
                for (size_t i = size_t(begin) * out.width; i < size_t(end) * out.width; ++i)
                    to[i] = static_cast<uint16_t>(std::clamp(std::lround((to[i] - from) * k) + level, 0L, 65535L));
            });
        }
        std::fill(std::begin(out.black), std::end(out.black), static_cast<float>(packed.black));
        out.white = 65535.0f;
        const dng_mosaic_info& cfa = *negative.GetMosaicInfo();
        for (int i = 0; i < 4; ++i) {
            const uint8 key = cfa.fCFAPattern[i / 2][i % 2];
            out.cfa[i] = key <= 2 ? key : 1;
        }
        for (int c = 0; c < 3; ++c) out.asShotNeutral[c] = static_cast<float>(packed.way.neutral[c]);
        if (negative.HasNoiseProfile()) {
            const dng_noise_profile& profile = negative.NoiseProfile();
            if (profile.IsValid() && profile.NumFunctions() > 0) {
                double scale = 0, offset = 0;
                for (uint32 i = 0; i < profile.NumFunctions(); ++i) {
                    scale += profile.NoiseFunction(i).Scale();
                    offset += profile.NoiseFunction(i).Offset();
                }
                out.noiseScale = static_cast<float>(scale / profile.NumFunctions());
                out.noiseOffset = static_cast<float>(offset / profile.NumFunctions());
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

bool decodeWithDngSdk(const uint8_t* data, size_t size, DecodedImage& out, std::string& error, const BlackFix& black) {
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
        const bool lossy = mainIfd.fCompression == ccJXL && mainIfd.fJXLDistance > 0.0f;
        // Only the raws RawBoy Camera compressed itself, by their note: any other DNG opens the SDK's usual way.
        const ClipNote note = black.sdkAsLibRaw ? clipNote(info, data, size) : ClipNote();
        // They keep the noise below black (dng_camera_negative.h).
        AutoPtr<dng_negative> negative(note.present && lossy ? CameraNegative::make(host) : host.Make_dng_negative());
        negative->Parse(host, stream, info);
        negative->PostParse(host, stream, info);
        negative->ReadStage1Image(host, stream, info);
        negative->BuildStage2Image(host);
        LibRawWay way;
        const bool asLibRaw = note.present && libRawWay(*negative, negative->Stage2Image()->Bounds(), way);
        const bool cfa = negative->GetMosaicInfo() != nullptr;
        // LibRaw's path blends highlights before any lens gain and leaves the warp and the vignette to the GPU. Applied by the
        // SDK, they come first, and light they lift past the white level is cut. (Its frame is the file's active area.)
        if (asLibRaw && negative->DefaultCropArea() == negative->Stage2Image()->Bounds() &&
            ownLensOpcodes(negative->OpcodeList3())) {
            LensOpcodes lens;
            parseDngOpcodes(data, size, lens);
            // OpcodeList2 is the SDK's: a lossy mosaic's holds the curve its samples were stored with.
            lens.gainMaps.erase(std::remove_if(lens.gainMaps.begin(), lens.gainMaps.end(),
                                               [](const GainMap& g) { return g.list != 3; }),
                                lens.gainMaps.end());
            out.lens = std::move(lens);
            negative->OpcodeList3().Clear();
        }
        // LibRaw takes black off the mosaic and cuts there (at the pedestal) before it demosaics, so RawBoy Camera's own
        // compressed raws are cut there too: noise cut only afterwards averages lower, red and blue most, and a dark
        // frame opened in another colour than its original.
        if (asLibRaw && cfa && negative->Stage3BlackLevel() > 0)
            cutBelowBlack(*negative, black.pedestal < 0.0f ? 0.0025f : 0.0f);
        negative->BuildStage3Image(host);  // demosaiced, linear camera RGB

        const dng_image* stage3 = negative->Stage3Image();
        const uint32 planes = stage3->Planes();
        if (planes != 1 && planes != 3) {
            error = "DNG SDK: unsupported plane count " + std::to_string(planes);
            return false;
        }

        dng_rect area = negative->DefaultCropArea() & stage3->Bounds();
        if (area.IsEmpty()) area = stage3->Bounds();
        const uint32 w = area.W();
        const uint32 h = area.H();
        const size_t samples = static_cast<size_t>(w) * h * planes;

        // Camera-native values normalised to 0..1.
        std::vector<float> cam(samples);
        if (stage3->PixelType() == ttFloat) {
            dng_pixel_buffer buffer(area, 0, planes, ttFloat, pcInterleaved, cam.data());
            stage3->Get(buffer);
        } else {
            std::vector<uint16_t> tmp(samples);
            dng_pixel_buffer buffer(area, 0, planes, ttShort, pcInterleaved, tmp.data());
            stage3->Get(buffer);
            const float black = negative->Stage3BlackLevel() / 65535.0f;
            const float scale = 1.0f / (1.0f - black);
            for (size_t i = 0; i < samples; ++i) cam[i] = (tmp[i] / 65535.0f - black) * scale;
        }

        out.baselineExposure = static_cast<float>(negative->BaselineExposure());
        const float exposure = static_cast<float>(std::pow(2.0, negative->BaselineExposure()));

        out.width = static_cast<int>(w);
        out.height = static_cast<int>(h);
        out.rgb.resize(static_cast<size_t>(w) * h * 3);

        if (planes == 1) {
            out.clipLevel = exposure;
            for (size_t i = 0, n = static_cast<size_t>(w) * h; i < n; ++i) {
                const uint16_t v = floatToHalf(std::min(cam[i], 1.0f) * exposure);
                out.rgb[i * 3] = out.rgb[i * 3 + 1] = out.rgb[i * 3 + 2] = v;
            }
        } else if (asLibRaw && convertAsLibRaw(cam, out.width, out.height, cfa, way, black.clipPlateau,
                                                   note, lossy, exposure,
                                                   // exactBlack's automatic pedestal; a mosaic with a preserved black only.
                                                   cfa && black.pedestal < 0.0f && negative->Stage3BlackLevel() > 0 ? 0.0025f : 0.0f,
                                                   out)) {
            // Done.
        } else {
            // The ColorMatrix alone, as the LibRaw path converts. A profile's ForwardMatrix is made together with its
            // HueSatMap and LookTable, which put back the saturation it leaves out (Adobe Standard's for a Sony A7 III
            // is about half as saturated as its ColorMatrix); RawBoy applies neither table, so with the ForwardMatrix
            // a Packer Small raw (JPEG XL, decoded here) came out much paler in Auto than the same photo's lossless
            // DNG (LibRaw).
            dng_camera_profile profile;
            const bool haveProfile = negative->GetProfileByID(dng_camera_profile_id(), profile);
            if (haveProfile) {
                profile.SetForwardMatrix1(dng_matrix());
                profile.SetForwardMatrix2(dng_matrix());
                profile.SetForwardMatrix3(dng_matrix());
            }
            AutoPtr<dng_color_spec> spec(new dng_color_spec(*negative, haveProfile ? &profile : nullptr));

            dng_xy_coord white = D65_xy_coord();
            if (negative->HasCameraNeutral()) {
                white = spec->NeutralToXY(negative->CameraNeutral());
            } else if (negative->HasCameraWhiteXY()) {
                white = negative->CameraWhiteXY();
            }
            spec->SetWhiteXY(white);

            // camera -> XYZ(D50 PCS) -> XYZ(D65) -> linear Rec.2020
            const dng_matrix& camToPcs = spec->CameraToPCS();
            Mat3 camToXyzD50{};
            for (int r = 0; r < 3; ++r)
                for (int c = 0; c < 3; ++c) camToXyzD50.m[r][c] = camToPcs[r][c];
            const Mat3 d50ToD65 = bradfordAdaptation(xyToXYZ(0.3457, 0.3585), xyToXYZ(0.3127, 0.3290));
            const Mat3 camToRec2020 = multiply(kXyzToRec2020, multiply(d50ToD65, camToXyzD50));

            const dng_vector& camWhite = spec->CameraWhite();
            const float camW[3] = {static_cast<float>(camWhite[0]), static_cast<float>(camWhite[1]),
                                   static_cast<float>(camWhite[2])};
            // The scene level of the output, as the LibRaw path has it: LibRaw normalises its white balance
            // multipliers to the largest (1 / the smallest camera white), so a photo's sensor clip reaches 1 in its
            // most amplified channel. Leaving green at 1 instead made a Packer Small raw (decoded here) a stop or
            // more brighter in Auto than the same photo's lossless DNG (LibRaw): blue x2 on a Pixel 9 Pro.
            const float level = std::min({camW[0], camW[1], camW[2]}) > 0.0f ? std::min({camW[0], camW[1], camW[2]}) : 1.0f;

            float m[9];
            for (int r = 0; r < 3; ++r)
                for (int c = 0; c < 3; ++c)
                    m[r * 3 + c] = static_cast<float>(camToRec2020.m[r][c]) * exposure * level;

            // Blown highlights are blended to neutral in white balanced camera RGB, where the camera white is 1 and
            // channel c clips at 1 / white[c]. Clipping each channel at the camera white instead cut every channel
            // with a high multiplier at a fraction of its range: in an infrared photo (blue x3.7) bright light lost
            // its blue and blown highlights went flat yellow.
            const float clip[3] = {1.0f / camW[0], 1.0f / camW[1], 1.0f / camW[2]};
            out.clipLevel = (clip[0] + clip[1] + clip[2]) / 3.0f * exposure * level;

            for (size_t i = 0, n = static_cast<size_t>(w) * h; i < n; ++i) {
                float c[3] = {cam[i * 3] * clip[0], cam[i * 3 + 1] * clip[1], cam[i * 3 + 2] * clip[2]};
                blendClipped(c, clip);
                const float r = c[0] * camW[0];
                const float g = c[1] * camW[1];
                const float b = c[2] * camW[2];
                out.rgb[i * 3] = floatToHalf(m[0] * r + m[1] * g + m[2] * b);
                out.rgb[i * 3 + 1] = floatToHalf(m[3] * r + m[4] * g + m[5] * b);
                out.rgb[i * 3 + 2] = floatToHalf(m[6] * r + m[7] * g + m[8] * b);
            }
            out.whiteX = white.x;
            out.whiteY = white.y;
        }

        out.decoder = "Adobe DNG SDK";
        out.camera = negative->ModelName().Get();
        if (const dng_exif* exif = negative->GetExif()) {
            // EXIF Make + Model, as LibRaw names cameras ("Google Pixel 9 Pro"): the ModelName is the DNG's
            // UniqueCameraModel, which Android's DngCreator writes as "Pixel 9 Pro-Google-google".
            if (std::string name = cameraName(exif->fMake.Get(), exif->fModel.Get()); !name.empty()) out.camera = name;
            out.lensName = exif->fLensName.Get();
            out.iso = static_cast<float>(exif->fISOSpeedRatings[0]);
            readMetadata(*exif, out.metadata);
        }
        // The SDK applies OpcodeList2/3 itself, so no lens data is passed on to the GPU (but see asLibRaw).
        out.sensorWidth = out.width;
        out.sensorHeight = out.height;
        out.orientation = static_cast<int>(negative->Orientation().GetTIFF());
        applyOrientation(out, out.orientation);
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
