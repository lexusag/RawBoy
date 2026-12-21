// RawBoy Packer (see dng_pack.h): a camera raw (LibRaw: mosaic, levels, colour, EXIF, in-camera lens data) or a DNG
// (the DNG SDK's own parser) becomes a dng_negative, which the DNG SDK writes as DNG 1.7.
// This product includes DNG technology under license by Adobe.
// Licences: licenses/THIRD_PARTY_NOTICES.txt.

#include "dng_pack.h"

#include "camera_lens_data.h"
#include "dng_preview_embed.h"
#include "exif_reader.h"
#include "libraw_parallel.h"
#include "rawboy.h"

#include <stdexcept>
#include <system_error>
#ifdef __EMSCRIPTEN__
#include <emscripten/threading.h>
#endif

#include "dng_abort_sniffer.h"
#include "dng_area_task.h"
#include "dng_auto_ptr.h"
#include "dng_camera_profile.h"
#include "dng_color_space.h"
#include "dng_exceptions.h"
#include "dng_exif.h"
#include "dng_file_stream.h"
#include "dng_host.h"
#include "dng_image_writer.h"
#include "dng_info.h"
#include "dng_jxl.h"
#include "dng_lens_correction.h"
#include "dng_memory_stream.h"
#include "dng_negative.h"
#include "dng_orientation.h"
#include "dng_pixel_buffer.h"
#include "dng_preview.h"
#include "dng_render.h"
#include "dng_simple_image.h"
#include "dng_stream.h"
#include "dng_tag_values.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <ctime>
#include <exception>
#ifdef _WIN32
#include <filesystem>
#endif
#include <memory>
#include <mutex>
#include <new>
#include <thread>

namespace rawboy {

namespace {

// ---- Adobe's per-camera rendering hints ----

/**
 * BaselineSharpness and BaselineExposure from Adobe's own DNGs of these cameras (Lightroom's Convert to DNG, read
 * 2026-11-01). Lightroom scales its default sharpening and exposure by them, so without them a Packer DNG opens softer
 * and darker than the camera's raw. Keyed by LibRaw's normalised "make model" (= DNG UniqueCameraModel).
 */
struct AdobeHints {
    const char* camera;
    double sharpness, exposure;
};
constexpr AdobeHints kAdobeHints[] = {
    {"Fujifilm GFX 50R", 1.9, 0.22},
    {"Sony ILCE-7M3", 1.33, 0.35},
    {"Sony NEX-3", 1.2, 0.35},
    {"Olympus E-PL9", 1.5, 0.5},
    {"Sony ILCE-7CM2", 1.33, 0.35},
    {"Canon EOS RP", 1.25, -0.17},
    {"Canon EOS 6D", 1.25, 0.25},
    {"Fujifilm X-T1", 1.33, 0.15},
    {"Fujifilm X-E5", 1.1, 2.02},
    {"Fujifilm X-T5", 1.1, 0.02},
};

const AdobeHints* adobeHintsFor(const std::string& camera) {
    for (const auto& h : kAdobeHints)
        if (camera == h.camera) return &h;
    return nullptr;
}

// ---- Cancellation and progress ----

/**
 * The SDK's abort sniffer: polls PackOptions::cancelled (from every thread that sniffs) and throws the SDK's own
 * "user cancelled" error, and turns the SDK's nested task progress into one number for PackOptions::progress while
 * the negative is written (the part that takes the time). Steps outside the SDK report milestones through report().
 */
class PackSniffer : public dng_abort_sniffer {
public:
    explicit PackSniffer(const PackOptions& o) : options_(o) {}

    bool ThreadSafe() const override { return true; }

    void Sniff() override { checkCancelled(); }

    void checkCancelled() const {
        if (options_.cancelled && options_.cancelled()) throw dng_exception(dng_error_user_canceled);
    }

    /** Progress as a milestone; never goes back. */
    void report(double fraction) {
        if (!options_.progress) return;
        std::lock_guard<std::mutex> g(lock_);
        emit(fraction);
    }

    /** From now on the SDK's task progress maps into [from, to]. */
    void trackTasks(double from, double to) {
        std::lock_guard<std::mutex> g(lock_);
        tracking_ = true;
        from_ = from;
        to_ = to;
        stack_.assign(1, Frame{0.0, 1.0, 0.0});
    }

    void StartTask(const char*, real64 fract) override {
        std::lock_guard<std::mutex> g(lock_);
        if (!tracking_ || stack_.empty()) return;
        const Frame& parent = stack_.back();
        const double f = std::clamp<double>(fract, 0.0, 1.0);
        stack_.push_back(Frame{parent.base + parent.at * parent.span, parent.span * f, 0.0});
        pending_.push_back(f);
    }

    void EndTask() override {
        std::lock_guard<std::mutex> g(lock_);
        if (!tracking_ || stack_.size() < 2) return;
        stack_.pop_back();
        const double f = pending_.empty() ? 0.0 : pending_.back();
        if (!pending_.empty()) pending_.pop_back();
        stack_.back().at = std::min(1.0, stack_.back().at + f);
        update();
    }

    void UpdateProgress(real64 fract) override {
        std::lock_guard<std::mutex> g(lock_);
        if (!tracking_ || stack_.empty()) return;
        stack_.back().at = std::clamp<double>(fract, 0.0, 1.0);
        update();
    }

private:
    struct Frame {
        double base, span, at;
    };

    void update() {
        const Frame& t = stack_.back();
        emit(from_ + (to_ - from_) * std::clamp(t.base + t.at * t.span, 0.0, 1.0));
    }

    // Callers hold lock_. At most one call per percent.
    void emit(double fraction) {
        if (!options_.progress) return;
        fraction = std::clamp(fraction, 0.0, 1.0);
        if (fraction < last_ + 0.01 && fraction < 1.0) return;
        last_ = std::max(last_, fraction);
        options_.progress(last_);
    }

    const PackOptions& options_;
    std::mutex lock_;
    bool tracking_ = false;
    double from_ = 0, to_ = 1, last_ = -1;
    std::vector<Frame> stack_;
    std::vector<double> pending_;
};

// ---- Host: options, threads ----

thread_local bool tInAreaTask = false;

class PackHost : public dng_host {
public:
    explicit PackHost(const PackOptions& o) : options_(o), threads_(effectiveThreads(o.threads)) {}

    dng_jxl_encode_settings* MakeJXLEncodeSettings(use_case_enum useCase, const dng_image& image,
                                                   const dng_negative* negative) const override {
        dng_jxl_encode_settings* s = dng_host::MakeJXLEncodeSettings(useCase, image, negative);
        if (useCase == use_case_LossyMosaic || useCase == use_case_ProxyImage || useCase == use_case_MainImage ||
            // A full-size linear DNG (X-Trans Small raw) is encoded as the main image, never lossless there.
            (useCase == use_case_EncodedMainImage && options_.mode != PackMode::LosslessJxl)) {
            s->SetDistance(options_.distance);
        }
        s->SetEffort(static_cast<uint32>(std::clamp(options_.effort, 1, 9)));
        return s;
    }

    uint32 PerformAreaTaskThreads() override { return tInAreaTask ? 1 : threads_; }

    // The SDK's own host runs every area task (demosaic, JPEG XL tiles, lossless JPEG) on one thread. Bands of whole
    // tile rows go to their own threads (with the calling thread taking band 0); a task started from inside one
    // (libjxl's runner) stays on its thread, so the thread count never multiplies (the web build has a fixed pool).
    void PerformAreaTask(dng_area_task& task, const dng_rect& area, dng_area_task_progress* progress) override {
        const dng_point tile = task.FindTileSize(area);
        const uint32 tileRows = (area.H() + tile.v - 1) / std::max<int32>(1, tile.v);
        const uint32 n = std::min({task.MaxThreads(), threads_, tileRows});
        if (n <= 1 || tInAreaTask) {
            dng_host::PerformAreaTask(task, area, progress);
            return;
        }
        task.Start(n, area, tile, &Allocator(), Sniffer());
        std::vector<std::thread> threads;
        threads.reserve(n - 1);
        std::exception_ptr failure;
        std::mutex lock;
        const uint32 rowsPer = (tileRows + n - 1) / n;
        auto runBand = [&](uint32 i, const dng_rect& band) {
            const bool prev = tInAreaTask;
            tInAreaTask = true;
            try {
                task.ProcessOnThread(i, band, tile, Sniffer(), progress);
            } catch (...) {
                std::lock_guard<std::mutex> g(lock);
                if (!failure) failure = std::current_exception();
            }
            tInAreaTask = prev;
        };
        auto bandRect = [&](uint32 i) {
            dng_rect band = area;
            band.t = area.t + int32(i * rowsPer) * tile.v;
            band.b = std::min<int32>(area.b, band.t + int32(rowsPer) * tile.v);
            return band;
        };
        uint32 fallbackStart = n;
        for (uint32 i = 1; i < n; ++i) {
            const dng_rect band = bandRect(i);
            if (band.IsEmpty()) continue;
            try {
                threads.emplace_back([&, i, band]() { runBand(i, band); });
            } catch (const std::system_error&) {
                fallbackStart = i;
                break;
            }
        }
        if (const dng_rect band0 = bandRect(0); !band0.IsEmpty()) runBand(0, band0);
        for (uint32 i = fallbackStart; i < n; ++i) {
            if (const dng_rect band = bandRect(i); !band.IsEmpty()) runBand(i, band);
        }
        for (auto& t : threads) t.join();
        task.Finish(n);
        if (failure) std::rethrow_exception(failure);
    }

private:
    static uint32 effectiveThreads(int requested) {
#ifdef __EMSCRIPTEN__
        if (!emscripten_has_threading_support()) return 1;
#endif
        return static_cast<uint32>(std::max(1, requested));
    }

    PackOptions options_;
    uint32 threads_;
};

// ---- Lens corrections: camera curves -> DNG opcodes ----

double interp(const std::vector<double>& x, const std::vector<double>& y, double r) {
    if (r <= x.front()) return y.front();
    for (size_t i = 1; i < x.size(); ++i)
        if (r <= x[i]) return y[i - 1] + (y[i] - y[i - 1]) * (r - x[i - 1]) / (x[i] - x[i - 1]);
    return y.back();
}

/** Least squares fit of y(r) by sum_k c_k r^(2k), k < terms; [pixelWeighted]: weights grow with r (warp errors do). */
std::vector<double> fitEven(const std::vector<double>& rs, const std::vector<double>& ys, int terms, bool pixelWeighted) {
    std::vector<double> a(terms * terms, 0), b(terms, 0);
    for (size_t s = 0; s < rs.size(); ++s) {
        std::vector<double> p(terms);
        const double r2 = rs[s] * rs[s];
        p[0] = 1;
        for (int k = 1; k < terms; ++k) p[k] = p[k - 1] * r2;
        const double wt = pixelWeighted ? r2 + 1e-4 : 1.0;
        for (int i = 0; i < terms; ++i) {
            b[i] += wt * p[i] * ys[s];
            for (int j = 0; j < terms; ++j) a[i * terms + j] += wt * p[i] * p[j];
        }
    }
    for (int i = 0; i < terms; ++i) {
        int piv = i;
        for (int r = i + 1; r < terms; ++r)
            if (std::fabs(a[r * terms + i]) > std::fabs(a[piv * terms + i])) piv = r;
        for (int j = 0; j < terms; ++j) std::swap(a[i * terms + j], a[piv * terms + j]);
        std::swap(b[i], b[piv]);
        for (int r = 0; r < terms; ++r) {
            if (r == i) continue;
            const double f = a[r * terms + i] / a[i * terms + i];
            for (int j = 0; j < terms; ++j) a[r * terms + j] -= f * a[i * terms + j];
            b[r] -= f * b[i];
        }
    }
    for (int i = 0; i < terms; ++i) b[i] /= a[i * terms + i];
    return b;
}

/**
 * WarpRectilinear (OpcodeList3, distortion and lateral CA per plane) and FixVignetteRadial (OpcodeList2), laid out as
 * Adobe's DNG of the same RAF: the warp is scaled to the widest view that still fills the frame (k0 1.044 for the
 * GF20-35 at 20 mm in both), vignetting before demosaicing. Both are marked optional, as Adobe marks them.
 */
void addLensOpcodes(dng_negative& negative, const CameraLensData& c, uint32 width, uint32 height) {
    const double hw = width / 2.0, hh = height / 2.0, hd = std::hypot(hw, hh);
    if (c.hasDistortion() || c.hasChromaticAberration()) {
        double scale = 0;
        for (int i = 0; i <= 100; ++i) {
            const double t = i / 100.0;
            const double pts[2][2] = {{hw, hh * t}, {hw * t, hh}};
            for (const auto& p : pts) {
                const double r = std::hypot(p[0], p[1]) / hd;
                const double d = interp(c.knots, c.dist, r);
                scale = std::max({scale, d, d * interp(c.knots, c.caR, r), d * interp(c.knots, c.caB, r)});
            }
        }
        dng_warp_params_radial radial;
        dng_vector tan[kMaxColorPlanes];
        const std::vector<double>* planeCa[3] = {&c.caR, nullptr, &c.caB};
        for (uint32 p = 0; p < 3; ++p) {
            // Fitted at the knots themselves: interpolating between them would add kinks the lens doesn't have.
            std::vector<double> ys;
            for (size_t i = 0; i < c.knots.size(); ++i)
                ys.push_back(c.dist[i] * (planeCa[p] ? (*planeCa[p])[i] : 1.0) / scale);
            const std::vector<double> k = fitEven(c.knots, ys, 4, true);
            dng_vector v(4);
            for (int i = 0; i < 4; ++i) v[i] = k[i];
            radial.SetWarpRectilinear_1_3(p, v);
            tan[p] = dng_vector(2);
        }
        dng_warp_params_rectilinear warp(3, radial, tan, dng_point_real64(0.5, 0.5));
        AutoPtr<dng_opcode> op(new dng_opcode_WarpRectilinear(warp, dng_opcode::kFlag_Optional));
        negative.OpcodeList3().Append(op);
    }
    if (c.hasVignetting()) {
        std::vector<double> rs, gains;
        for (int i = 0; i <= 200; ++i) {
            rs.push_back(i / 200.0);
            gains.push_back(1.0 / std::max(0.05, interp(c.knots, c.vig, rs.back())));
        }
        const std::vector<double> g = fitEven(rs, gains, 6, false);
        dng_std_vector<real64> k;
        for (int i = 1; i < 6; ++i) k.push_back(g[i] / g[0]);
        dng_vignette_radial_params params(k, dng_point_real64(0.5, 0.5));
        AutoPtr<dng_opcode> op(new dng_opcode_FixVignetteRadial(params, dng_opcode::kFlag_Optional));
        negative.OpcodeList2().Append(op);
    }
}

// ---- Previews ----

void appendJpegPreview(dng_host& host, const uint8_t* jpeg, size_t size, dng_preview_list& previews, bool ownData) {
    rawboy::appendJpegPreview(host, jpeg, size, "RawBoy Packer", previews);
    (void)ownData;
}

/** The SDK's reference render of the negative at [maxSide], as a JPEG preview. */
bool appendRenderedPreview(dng_host& host, dng_negative& negative, int maxSide, const PreviewEncoder& encode,
                           dng_preview_list& previews) {
    if (maxSide <= 0 || !encode || !negative.Stage3Image()) return false;
    dng_render render(host, negative);
    render.SetFinalSpace(dng_space_sRGB::Get());
    render.SetFinalPixelType(ttByte);
    render.SetMaximumSize(static_cast<uint32>(maxSide));
    AutoPtr<dng_image> img(render.Render());
    const uint32 w = img->Width(), h = img->Height();
    std::vector<uint8_t> rgb(size_t(w) * h * 3);
    dng_pixel_buffer buf(img->Bounds(), 0, 3, ttByte, pcInterleaved, rgb.data());
    img->Get(buf);
    std::vector<uint8_t> jpeg;
    if (!encode(rgb.data(), static_cast<int>(w), static_cast<int>(h), jpeg) || jpeg.empty()) return false;
    appendJpegPreview(host, jpeg.data(), jpeg.size(), previews, true);
    return previews.Count() > 0;
}

/**
 * A DNG source's own sRGB JPEG preview (the smallest one of at least [minSide] px on the long side), kept as the output's
 * preview so no demosaiced copy has to be built just to render one. False (nothing appended) when the file has none that
 * can be taken as it is.
 */
bool reuseDngPreview(dng_host& host, const dng_info& dinfo, const uint8_t* data, size_t size, int minSide,
                     dng_preview_list& previews) {
    try {
        const dng_ifd* best = nullptr;
        uint32 bestSide = 0;
        for (uint32 i = 0; i < dinfo.IFDCount(); ++i) {
            const dng_ifd& ifd = *dinfo.fIFD[i];
            if (ifd.fNewSubFileType != sfPreviewImage || ifd.fCompression != ccJPEG) continue;
            if (ifd.fPhotometricInterpretation != piYCbCr && ifd.fPhotometricInterpretation != piRGB) continue;
            if (ifd.fPreviewInfo.fColorSpace != previewColorSpace_sRGB) continue;
            if (ifd.TilesPerImage() != 1) continue;
            const uint64 offset = ifd.fTileOffset[0];
            const uint64 length = ifd.fTileByteCount[0];
            if (length < 4 || offset > size || length > size - offset || data[offset] != 0xFF || data[offset + 1] != 0xD8) continue;
            const uint32 side = std::max(ifd.fImageWidth, ifd.fImageLength);
            if (side < static_cast<uint32>(minSide) || (best && side >= bestSide)) continue;
            best = &ifd;
            bestSide = side;
        }
        if (!best) return false;
        appendJpegPreview(host, data + best->fTileOffset[0], best->fTileByteCount[0], previews, false);
        return previews.Count() > 0;
    } catch (...) {
        return false;
    }
}

// ---- EXIF ----

void setRational(dng_urational& r, double v, uint32 den) {
    if (std::isfinite(v) && v > 0) r.Set_real64(v, den);
}

void fillExif(dng_exif& exif, const PhotoMetadata& m, bool keepGps) {
    exif.fMake.Set(m.make.c_str());
    exif.fModel.Set(m.model.c_str());
    if (!m.lensModel.empty()) exif.fLensName.Set(m.lensModel.c_str());
    if (!m.lensMake.empty()) exif.fLensMake.Set(m.lensMake.c_str());
    if (!m.artist.empty()) exif.fArtist.Set(m.artist.c_str());
    if (!m.copyright.empty()) exif.fCopyright.Set(m.copyright.c_str());
    if (std::isfinite(m.exposureTime) && m.exposureTime > 0) {
        // 1/n s as such (1/250), longer times in tenths.
        if (m.exposureTime < 1) exif.fExposureTime.Set_real64(m.exposureTime, static_cast<uint32>(std::round(1 / m.exposureTime)) * 10);
        else exif.fExposureTime.Set_real64(m.exposureTime, 10);
        exif.fExposureTime.ReduceByFactor(10);
    }
    setRational(exif.fFNumber, m.fNumber, 100);
    setRational(exif.fFocalLength, m.focalLength, 100);
    if (std::isfinite(m.focalLength35mm) && m.focalLength35mm > 0)
        exif.fFocalLengthIn35mmFilm = static_cast<uint32>(std::lround(m.focalLength35mm));
    if (m.iso > 0) exif.fISOSpeedRatings[0] = static_cast<uint32>(std::lround(m.iso));
    if (m.dateTimeOriginal.size() >= 19) {
        int y, mo, d, h, mi, s;
        if (std::sscanf(m.dateTimeOriginal.c_str(), "%d:%d:%d %d:%d:%d", &y, &mo, &d, &h, &mi, &s) == 6) {
            dng_date_time_info info;
            info.SetDateTime(dng_date_time(y, mo, d, h, mi, s));
            exif.fDateTimeOriginal = info;
            exif.fDateTimeDigitized = info;
        }
    }
    if (keepGps && m.hasGps) {
        exif.fGPSVersionID = 0x02030000;
        exif.fGPSLatitudeRef.Set(m.gpsLatitudeRef == 'S' ? "S" : "N");
        exif.fGPSLongitudeRef.Set(m.gpsLongitudeRef == 'W' ? "W" : "E");
        for (int i = 0; i < 3; ++i) {
            exif.fGPSLatitude[i].Set_real64(m.gpsLatitude[i], 10000);
            exif.fGPSLongitude[i].Set_real64(m.gpsLongitude[i], 10000);
        }
        if (std::isfinite(m.gpsAltitude)) {
            exif.fGPSAltitudeRef = m.gpsBelowSeaLevel ? 1 : 0;
            exif.fGPSAltitude.Set_real64(std::fabs(m.gpsAltitude), 100);
        }
        if (std::isfinite(m.gpsTimeStamp[0]) && std::isfinite(m.gpsTimeStamp[1]) && std::isfinite(m.gpsTimeStamp[2])) {
            for (int i = 0; i < 3; ++i) exif.fGPSTimeStamp[i].Set_real64(std::max(0.0, m.gpsTimeStamp[i]), 100);
        }
        if (!m.gpsDateStamp.empty()) exif.fGPSDateStamp.Set(m.gpsDateStamp.c_str());
    }
}

/**
 * What LibRaw knows beyond PhotoMetadata: the lens specification (LensInfo), the body's and the lens's serial numbers.
 * Only values the file has are written.
 */
void fillExifFromLibRaw(dng_exif& exif, const libraw_data_t& d) {
    const libraw_lensinfo_t& l = d.lens;
    if (l.MinFocal > 0 && l.MaxFocal > 0) {
        exif.fLensInfo[0].Set_real64(l.MinFocal, 10);
        exif.fLensInfo[1].Set_real64(l.MaxFocal, 10);
        // 0/0 = unknown, as in EXIF.
        if (l.MaxAp4MinFocal > 0) exif.fLensInfo[2].Set_real64(l.MaxAp4MinFocal, 10);
        if (l.MaxAp4MaxFocal > 0) exif.fLensInfo[3].Set_real64(l.MaxAp4MaxFocal, 10);
    }
    const char* body = d.shootinginfo.BodySerial[0] ? d.shootinginfo.BodySerial : d.shootinginfo.InternalBodySerial;
    if (body[0]) exif.fCameraSerialNumber.Set(body);
    const char* lens = l.LensSerial[0] ? l.LensSerial : l.InternalLensSerial;
    if (lens[0]) exif.fLensSerialNumber.Set(lens);
}

void stripGps(dng_exif& exif) {
    exif.fGPSVersionID = 0;
    exif.fGPSLatitudeRef.Clear();
    exif.fGPSLongitudeRef.Clear();
    exif.fGPSAltitudeRef = 0xFFFFFFFF;
    for (int i = 0; i < 3; ++i) {
        exif.fGPSLatitude[i].Clear();
        exif.fGPSLongitude[i].Clear();
        exif.fGPSTimeStamp[i].Clear();
        exif.fGPSDestLatitude[i].Clear();
        exif.fGPSDestLongitude[i].Clear();
    }
    exif.fGPSAltitude.Clear();
    exif.fGPSDateStamp.Clear();
    exif.fGPSMapDatum.Clear();
    exif.fGPSSatellites.Clear();
    exif.fGPSProcessingMethod.Clear();
    exif.fGPSAreaInformation.Clear();
}

// ---- LibRaw -> dng_negative ----

const char* formatOf(const uint8_t* data, size_t size, const libraw_data_t* d) {
    if (size >= 15 && std::memcmp(data, "FUJIFILMCCD-RAW", 15) == 0) return "RAF";
    if (!d) return "";
    const std::string make = d->idata.normalized_make;
    if (make == "Sony") return "ARW";
    if (make == "Canon") return size > 8 && std::memcmp(data + 4, "ftypcrx", 7) == 0 ? "CR3" : "CR2";
    if (make == "Nikon") return "NEF";
    if (make == "Olympus" || make == "OM Digital") return "ORF";
    if (make == "Panasonic" || make == "Leica") return "RW2";
    if (make == "Pentax" || make == "Ricoh") return "PEF";
    return "RAW";
}

// ---- Fujifilm geometry ----

/** The camera's own crop from a RAF header (raw-area coordinates), as Adobe's converter uses it. */
struct FujiCrop {
    uint32 top = 0, left = 0, width = 0, height = 0;
};

/**
 * RawImageCropTopLeft 0x0110 and RawImageCroppedSize 0x0111 from the RAF header's directory (pointer at byte 92: a
 * count, then tag / length / big-endian values). LibRaw reads them too but moves an X-Trans crop to a multiple of 6
 * (X-T5: top 21 → 24, 5152 → 5149 rows; X-T1: 16 → 18); Adobe's DNGs keep the camera's crop exactly.
 */
bool readFujiCrop(const uint8_t* data, size_t size, FujiCrop& crop) {
    if (size < 96 || std::memcmp(data, "FUJIFILMCCD-RAW", 15) != 0) return false;
    auto be16 = [&](size_t at) { return uint32(data[at]) << 8 | data[at + 1]; };
    auto be32 = [&](size_t at) { return be16(at) << 16 | be16(at + 2); };
    size_t at = be32(92);
    if (at + 4 > size) return false;
    uint32 entries = be32(at);
    at += 4;
    bool topLeft = false, cropped = false;
    for (; entries > 0 && entries < 256 && at + 4 <= size; --entries) {
        const uint32 tag = be16(at), len = be16(at + 2);
        at += 4;
        if (at + len > size) break;
        if (tag == 0x0110 && len >= 4) {
            crop.top = be16(at);
            crop.left = be16(at + 2);
            topLeft = true;
        } else if (tag == 0x0111 && len >= 4) {
            crop.height = be16(at);
            crop.width = be16(at + 2);
            cropped = true;
        }
        at += len;
    }
    return topLeft && cropped && crop.width && crop.height;
}

/**
 * LibRaw 0.21 doesn't know the 40 MP X-Trans 5 HR sensor (X-T5, X-E5; raw 7872 x 5196) and centres its visible area
 * at column 60: 60 columns of picture lost on the left, 60 of zeros (below black) on the right. LibRaw 0.22's own
 * geometry for it (identify.cpp, case 7872), checked against Adobe's DNGs of an X-T5 and an X-E5 raw. Drop this when
 * LibRaw is updated.
 */
void fixLibRawGeometry(libraw_data_t& d) {
    libraw_image_sizes_t& s = d.sizes;
    if (d.idata.filters != 9 || s.raw_width != 7872 || s.raw_height != 5196 || s.left_margin != 60) return;
    s.top_margin = 6;
    s.left_margin = 0;
    s.width = s.iwidth = 7752;
    s.height = s.iheight = 5178;
    for (int r = 0; r < 6; ++r)
        for (int c = 0; c < 6; ++c)
            d.idata.xtrans[r][c] = d.idata.xtrans_abs[(r + s.top_margin) % 6][(c + s.left_margin) % 6];
}

void infoFromLibRaw(const libraw_data_t& d, PackInfo& info) {
    info.make = d.idata.normalized_make;
    info.model = d.idata.normalized_model;
    info.lens = d.lens.Lens;
    info.width = d.sizes.width;
    info.height = d.sizes.height;
    info.mosaic = d.idata.filters != 0 && d.idata.colors == 3;
    info.bayer = info.mosaic && d.idata.filters > 1000;
    info.adobeHints = adobeHintsFor(info.make + " " + info.model) != nullptr;
}

/** Bits needed for [white] (a white level): 16383 → 14, 1023 → 10, 15872 → 14. */
int bitsForWhite(double white) {
    int bits = 0;
    while (bits < 32 && white >= std::ldexp(1.0, bits)) ++bits;
    return bits;
}

/**
 * How a camera raw's data is stored, from the maker notes LibRaw reads on open, or else from the decoder it picked.
 * Without a clear answer it says only "compressed": a wrong "lossless" would mislead more than a vague label.
 */
std::string compressionOf(LibRaw& raw) {
    const libraw_data_t& d = raw.imgdata;
    const std::string make = d.idata.normalized_make;
    if (make == "Sony") {
        switch (d.makernotes.sony.SonyRawFileType) {
            case 0: case 1: return "uncompressed";
            case 2: return "lossy compressed";
            case 3: case 4: return "lossless compressed";
            default: break;
        }
    }
    if (make == "Nikon") {
        switch (d.makernotes.nikon.NEFCompression) {
            case 1: case 4: return "lossy compressed";
            case 2: case 5: case 6: case 7: case 9: case 10: return "uncompressed";
            case 3: return "lossless compressed";
            case 13: case 14: return "High Efficiency";
            default: break;
        }
    }
    libraw_decoder_info_t dec{};
    if (raw.get_decoder_info(&dec) != LIBRAW_SUCCESS || !dec.decoder_name) return "";
    const std::string name = dec.decoder_name;
    const auto is = [&](const char* prefix) { return name.rfind(prefix, 0) == 0; };
    if (is("fuji_compressed_load_raw")) {
        // Read from the RAF's compressed-data header on open (X-H2 and later can also store lossy raws).
        return raw.get_internal_data_pointer()->unpacker_data.fuji_lossless ? "lossless compressed" : "lossy compressed";
    }
    if (is("sony_arw2_load_raw") || is("sony_arw_load_raw")) return "lossy compressed";
    if (is("lossless_jpeg_load_raw") || is("sony_ljpeg_load_raw") || is("olympus_load_raw")) return "lossless compressed";
    if (is("unpacked_load_raw") || is("packed_load_raw") || is("fuji_14bit_load_raw") || is("eight_bit_load_raw") ||
        is("nokia_load_raw")) {
        return "uncompressed";
    }
    return "compressed";
}

dng_negative* negativeFromLibRaw(dng_host& host, RawBoyLibRaw& raw, const uint8_t* data, size_t size,
                                 const PackOptions& opt, PackInfo& info, dng_preview_list& previews) {
    const libraw_data_t& d = raw.imgdata;
    if (!d.rawdata.raw_image) ThrowProgramError("not a single-plane raw (sRAW, Foveon or linear): not supported yet");
    if (d.idata.colors != 3) ThrowProgramError("not an RGB colour filter (CYGM): not supported");
    const uint32 w = d.sizes.width, h = d.sizes.height;
    AutoPtr<dng_negative> neg(host.Make_dng_negative());

    const std::string unique = info.make + " " + info.model;
    neg->SetModelName(unique.c_str());
    neg->SetLocalName(unique.c_str());
    neg->SetRGB();
    if (const AdobeHints* hints = adobeHintsFor(unique)) {
        neg->SetBaselineSharpness(hints->sharpness);
        neg->SetBaselineExposure(hints->exposure);
    }

    // CFA, at the visible area's origin. LibRaw's colours: 0 R, 1 G, 2 B, 3 G2.
    auto colorAt = [&](int r, int c) {
        const int k = raw.COLOR(r, c);
        return k == 3 ? 1 : k;
    };
    if (d.idata.filters == 9) {
        // X-Trans: 6x6, as LibRaw's xtrans table (visible-area coordinates).
        // The SDK knows the layout as one fixed pattern shifted by a phase: find the phase equal to LibRaw's table.
        // Overriding the pattern instead left the SDK's demosaic (Small raw / Micro on X-Trans) out of memory.
        bool found = false;
        for (uint32 phase = 0; phase < 36 && !found; ++phase) {
            neg->SetFujiMosaic6x6(phase);
            const dng_mosaic_info* mi = neg->GetMosaicInfo();
            found = true;
            for (int r = 0; r < 6 && found; ++r)
                for (int c = 0; c < 6; ++c)
                    if (mi->fCFAPattern[r][c] != static_cast<uint8>(d.idata.xtrans[r][c])) {
                        found = false;
                        break;
                    }
        }
        if (!found) throw std::runtime_error("unsupported X-Trans layout");
    } else {
        const int c00 = colorAt(0, 0), c01 = colorAt(0, 1);
        const uint32 phase = c00 == 1 ? (c01 == 0 ? 0 : 3) : (c00 == 0 ? 1 : 2);  // GRBG, GBRG, RGGB, BGGR
        neg->SetBayerMosaic(phase);
    }
    neg->SetColorChannels(3);

    // The visible area only (LibRaw's masked margins dropped).
    dng_rect bounds(h, w);
    AutoPtr<dng_image> image(host.Make_dng_image(bounds, 1, ttShort));
    {
        std::vector<uint16> rows(size_t(w) * 64);
        const size_t pitch = d.sizes.raw_pitch / 2;
        for (uint32 r0 = 0; r0 < h; r0 += 64) {
            const uint32 n = std::min<uint32>(64, h - r0);
            for (uint32 r = 0; r < n; ++r)
                std::memcpy(&rows[size_t(r) * w],
                            d.rawdata.raw_image + (r0 + r + d.sizes.top_margin) * pitch + d.sizes.left_margin, w * 2);
            dng_pixel_buffer buf(dng_rect(r0, 0, r0 + n, w), 0, 1, ttShort, pcInterleaved, rows.data());
            image->Put(buf);
        }
    }
    neg->SetStage1Image(image);

    // Levels: black per CFA position (black + cblack[colour] + the cblack[6..] pattern), white.
    const unsigned* cb = d.color.cblack;
    auto blackAt = [&](int r, int c) {
        double b = d.color.black + cb[raw.COLOR(r, c)];
        if (cb[4] && cb[5]) b += cb[6 + (r % cb[4]) * cb[5] + (c % cb[5])];
        return b;
    };
    if (d.idata.filters == 9) {
        real64 blacks[36];
        for (int i = 0; i < 36; ++i) blacks[i] = blackAt(i / 6, i % 6);
        neg->Set6x6Blacks(blacks);
    } else {
        neg->SetQuadBlacks(blackAt(0, 0), blackAt(0, 1), blackAt(1, 0), blackAt(1, 1));
    }
    neg->SetWhiteLevel(d.color.maximum);

    // Colour: LibRaw's Adobe-derived D65 ColorMatrix (Lightroom swaps in its own camera profiles by
    // UniqueCameraModel), as-shot white balance.
    const float(*xyz)[3] = d.color.cam_xyz;
    dng_matrix_3by3 m(xyz[0][0], xyz[0][1], xyz[0][2], xyz[1][0], xyz[1][1], xyz[1][2], xyz[2][0], xyz[2][1], xyz[2][2]);
    if (m.MaxEntry() == 0) {
        // Cameras newer than LibRaw's table: Adobe's D65 matrices, read from its own DNGs. The X-T5 and X-E5 share
        // the 40 MP X-Trans 5 HR sensor, and Adobe gives them the same matrix.
        static const struct { const char* model; double v[9]; } kMatrices[] = {
            {"X-E5", {1.1809, -0.5358, -0.1141, -0.4248, 1.2164, 0.2343, -0.0514, 0.1097, 0.5848}},
            {"X-T5", {1.1809, -0.5358, -0.1141, -0.4248, 1.2164, 0.2343, -0.0514, 0.1097, 0.5848}},
        };
        for (const auto& k : kMatrices)
            if (std::string(d.idata.normalized_model) == k.model || std::string(d.idata.model) == k.model)
                m = dng_matrix_3by3(k.v[0], k.v[1], k.v[2], k.v[3], k.v[4], k.v[5], k.v[6], k.v[7], k.v[8]);
        if (m.MaxEntry() == 0)
            throw std::runtime_error(std::string("this camera (") + d.idata.make + " " + d.idata.model +
                                     ") is newer than the raw library's colour table");
    }
    AutoPtr<dng_camera_profile> profile(new dng_camera_profile);
    profile->SetName("RawBoy Packer");
    profile->SetColorMatrix1(m);
    profile->SetCalibrationIlluminant1(lsD65);
    neg->AddProfile(profile);
    const float* mul = d.color.cam_mul;
    if (mul[0] > 0 && mul[1] > 0 && mul[2] > 0) neg->SetCameraNeutral(dng_vector_3(mul[1] / mul[0], 1.0, mul[1] / mul[2]));

    switch (d.sizes.flip) {
        case 3: neg->SetBaseOrientation(dng_orientation::Rotate180()); break;
        case 5: neg->SetBaseOrientation(dng_orientation::Rotate90CCW()); break;
        case 6: neg->SetBaseOrientation(dng_orientation::Rotate90CW()); break;
        default: break;
    }
    // The camera's own crop inside the visible area (Fuji: 8256x6192 of 8280x6208; Sony 6000x4000 of 6024x4024).
    // Fujifilm's straight from the RAF header (LibRaw's is moved to a multiple of 6 on X-Trans).
    libraw_raw_inset_crop_t ic = d.sizes.raw_inset_crops[0];
    FujiCrop fuji;
    if (readFujiCrop(data, size, fuji) && fuji.left >= d.sizes.left_margin && fuji.top >= d.sizes.top_margin &&
        fuji.left - d.sizes.left_margin + fuji.width <= w && fuji.top - d.sizes.top_margin + fuji.height <= h) {
        ic.cleft = static_cast<ushort>(fuji.left);
        ic.ctop = static_cast<ushort>(fuji.top);
        ic.cwidth = static_cast<ushort>(fuji.width);
        ic.cheight = static_cast<ushort>(fuji.height);
    }
    const uint32 cl = ic.cleft >= d.sizes.left_margin ? ic.cleft - d.sizes.left_margin : 0;
    const uint32 ct = ic.ctop >= d.sizes.top_margin ? ic.ctop - d.sizes.top_margin : 0;
    if (ic.cwidth && ic.cheight && ic.cwidth != 0xffff && cl + ic.cwidth <= w && ct + ic.cheight <= h) {
        neg->SetDefaultCropOrigin(cl, ct);
        neg->SetDefaultCropSize(ic.cwidth, ic.cheight);
    } else {
        neg->SetDefaultCropOrigin(0u, 0u);
        neg->SetDefaultCropSize(w, h);
    }

    PhotoMetadata meta;
    readLibRawMetadata(d, meta);
    // LibRaw doesn't keep the GPS time and date stamps; TIFF-based raws have them in their GPS IFD (a no-op otherwise).
    if (meta.hasGps) readGpsStamps(data, size, meta);
    fillExif(*neg->GetExif(), meta, opt.keepGps);
    fillExifFromLibRaw(*neg->GetExif(), d);

    if (opt.lensCorrections) {
        CameraLensData lens;
        if (readCameraLensData(data, size, lens) && lens.any()) {
            addLensOpcodes(*neg, lens, w, h);
            info.lensWritten = true;
        }
    }

    // The camera's JPEG as the preview, when it is one.
    if (opt.previewSize > 0 && raw.unpack_thumb() == LIBRAW_SUCCESS && d.thumbnail.tformat == LIBRAW_THUMBNAIL_JPEG) {
        appendJpegPreview(host, reinterpret_cast<const uint8_t*>(d.thumbnail.thumb), d.thumbnail.tlength, previews,
                          false);
        if (previews.Count()) info.preview = "camera";
    }
    return neg.Release();
}

bool looksLikeDng(dng_host& host, const uint8_t* data, size_t size, dng_info& info) {
    try {
        dng_stream stream(data, static_cast<uint32>(size));
        info.Parse(host, stream);
        info.PostParse(host);
        return info.IsValidDNG();
    } catch (...) {
        return false;
    }
}

void infoFromDng(const dng_info& dinfo, PackInfo& info) {
    info.dng = true;
    info.format = "DNG";
    info.model = dinfo.fShared->fUniqueCameraModel.Get();
    if (dinfo.fMainIndex >= 0) {
        const dng_ifd& ifd = *dinfo.fIFD[dinfo.fMainIndex];
        info.width = static_cast<int>(ifd.fImageWidth);
        info.height = static_cast<int>(ifd.fImageLength);
        info.mosaic = ifd.fPhotometricInterpretation == piCFA;
        info.bayer = info.mosaic && ifd.fCFARepeatPatternRows == 2 && ifd.fCFARepeatPatternCols == 2;
        // The DNG's own lens corrections (Adobe's, the camera's or a phone's opcodes) are carried over as they are.
        if (ifd.fOpcodeList2Count || ifd.fOpcodeList3Count) info.lensData = "DNG";
        const double white = ifd.fWhiteLevel[0] > 0 ? ifd.fWhiteLevel[0] : std::ldexp(1.0, ifd.fBitsPerSample[0]) - 1;
        info.bits = ifd.fBitsPerSample[0] == 32 ? 32 : std::min<int>(bitsForWhite(white), ifd.fBitsPerSample[0]);
        switch (ifd.fCompression) {
            case ccUncompressed: info.compression = "uncompressed"; break;
            case ccJPEG: info.compression = "lossless JPEG"; break;
            case ccLossyJPEG: info.compression = "lossy JPEG"; break;
            case ccDeflate: info.compression = "Deflate"; break;
            case ccJXL:
                // JXLDistance 0 = lossless; a phone or older writer may leave it out (-1).
                info.compression = ifd.fJXLDistance == 0.0f ? "lossless JPEG XL"
                                   : ifd.fJXLDistance > 0.0f ? "lossy JPEG XL"
                                                             : "JPEG XL";
                break;
            default: break;
        }
    }
    const uint32 v = dinfo.fShared->fDNGVersion;
    if (v) info.dngVersion = std::to_string(v >> 24) + "." + std::to_string((v >> 16) & 0xFF);
}

}  // namespace

bool inspectForPacking(const uint8_t* data, size_t size, PackInfo& info, std::string& error) {
    info = PackInfo();
    try {
        dng_host host;
        dng_info dinfo;
        if (looksLikeDng(host, data, size, dinfo)) {
            infoFromDng(dinfo, info);
            // Make, model and lens from LibRaw, which reads the EXIF without the image.
            // On the heap: a LibRaw object is far larger than a web worker's 2 MB stack.
            auto raw = std::make_unique<LibRaw>();
            if (raw->open_buffer(data, size) == LIBRAW_SUCCESS) {
                info.make = raw->imgdata.idata.normalized_make;
                info.model = raw->imgdata.idata.normalized_model;
                info.lens = raw->imgdata.lens.Lens;
            }
            return true;
        }
    } catch (...) {
    }
    auto raw = std::make_unique<LibRaw>();
    const int rc = raw->open_buffer(data, size);
    if (rc != LIBRAW_SUCCESS) {
        error = std::string("not a raw file LibRaw knows (") + libraw_strerror(rc) + ")";
        return false;
    }
    fixLibRawGeometry(raw->imgdata);
    infoFromLibRaw(raw->imgdata, info);
    info.format = formatOf(data, size, &raw->imgdata);
    info.bits = bitsForWhite(raw->imgdata.color.maximum);
    info.compression = compressionOf(*raw);
    CameraLensData lens;
    if (readCameraLensData(data, size, lens) && lens.any()) {
        info.lensData = lens.maker;
        info.lensDistortion = lens.hasDistortion();
        info.lensVignetting = lens.hasVignetting();
        info.lensCa = lens.hasChromaticAberration();
    }
    return true;
}

namespace {

// The result goes to [path] when it is given, else to [out].
bool packCore(const uint8_t* data, size_t size, const PackOptions& options, const PreviewEncoder& encodePreview,
              const std::string* path, std::vector<uint8_t>* out, PackInfo& info, std::string& error) {
    const auto t0 = std::chrono::steady_clock::now();
    PackSniffer sniffer(options);
    try {
        sniffer.checkCancelled();
        if (!inspectForPacking(data, size, info, error)) return false;
        sniffer.report(0.02);
        PackHost host(options);
        if (options.cancelled || options.progress) host.SetSniffer(&sniffer);
        host.SetSaveDNGVersion(dngVersion_SaveDefault);
        host.SetSaveLinearDNG(false);
        host.SetKeepOriginalFile(false);

        AutoPtr<dng_negative> negative;
        dng_preview_list previews;
        info.preview = "none";
        dng_info dinfo;
        if (looksLikeDng(host, data, size, dinfo)) {
            dng_stream stream(data, static_cast<uint32>(size));
            negative.Reset(host.Make_dng_negative());
            negative->Parse(host, stream, dinfo);
            negative->PostParse(host, stream, dinfo);
            negative->ReadStage1Image(host, stream, dinfo);
            // The SDK keeps a JPEG XL source's compressed tiles and writes them back as they are, so a Small raw or
            // Lossless JPEG XL DNG packed as Lossless stayed JPEG XL (DNG 1.7). Dropping them makes the writer encode
            // the decoded pixels as lossless JPEG (DNG 1.4), which older software opens.
            if (options.mode == PackMode::LosslessJpeg) {
                negative->ClearRawLossyCompressedImage();
                negative->ClearRawLossyCompressedImageDigest();
                negative->ClearRawImageDigest();
                // A lossy JPEG XL mosaic (Small raw) is stored in a non-linear encoding that only its OpcodeList2
                // (a MapPolynomial) undoes. Apple Photos and older software don't apply that list to a DNG 1.4 file,
                // so the Lossless output rendered washed out and magenta. Apply the list to the pixels instead: the
                // SDK then stores linear raw data and leaves the list out.
                const dng_ifd& mainIfd = *dinfo.fIFD[dinfo.fMainIndex];
                if (mainIfd.fCompression == ccJXL && mainIfd.fJXLDistance > 0.0f) {
                    negative->OpcodeList2().SetAlwaysApply();
                }
            }
            if (!options.keepGps) stripGps(*negative->GetExif());
            info.lensWritten = !info.lensData.empty();
            // The DNG's own JPEG preview, when it has one big enough: no Stage 3 to build just for a rendered one.
            if (options.previewSize > 0 && reuseDngPreview(host, dinfo, data, size, options.previewSize, previews)) {
                info.preview = "camera";
            }
        } else {
            auto raw = std::make_unique<RawBoyLibRaw>();
            int rc = raw->openBuffer(data, size);
            if (rc == LIBRAW_SUCCESS) {
                fixLibRawGeometry(raw->imgdata);
                rc = raw->unpack();
            }
            if (rc != LIBRAW_SUCCESS) {
                error = std::string("LibRaw: ") + libraw_strerror(rc);
                return false;
            }
            negative.Reset(negativeFromLibRaw(host, *raw, data, size, options, info, previews));
        }
        sniffer.checkCancelled();
        sniffer.report(0.15);

        // What the source allows: lossy raw needs a 2x2 mosaic; anything else is saved demosaiced at full size.
        PackMode mode = options.mode;
        const bool bayer = negative->GetMosaicInfo() && negative->GetMosaicInfo()->IsColorFilterArray() &&
                           negative->GetMosaicInfo()->fCFAPatternSize == dng_point(2, 2);
        host.SetLossyMosaicJXL(mode == PackMode::SmallRaw && bayer);
        host.SetLosslessJXL(mode == PackMode::LosslessJxl);

        negative->SynchronizeMetadata();
        negative->BuildStage2Image(host);
        sniffer.checkCancelled();
        sniffer.report(0.3);
        // The demosaiced image (300 MB for 50 MP) only for a rendered preview and the linear (proxy) outputs.
        const bool renderPreview = options.previewSize > 0 && previews.Count() == 0 && encodePreview;
        const bool linearOut = mode == PackMode::Micro || (mode == PackMode::SmallRaw && !negative->NeedLossyCompressMosaicJXL(host));
        if (renderPreview || linearOut) negative->BuildStage3Image(host);
        if (renderPreview && appendRenderedPreview(host, *negative, options.previewSize, encodePreview, previews)) {
            info.preview = "rendered";
        }

        sniffer.checkCancelled();
        sniffer.report(0.5);
        sniffer.trackTasks(0.5, 0.98);

        dng_image_writer writer;
        if (mode == PackMode::Micro) {
            negative->ConvertToProxy(host, writer, static_cast<uint32>(std::max(256, options.maxSize)));
            info.linear = true;
        } else if (mode == PackMode::SmallRaw) {
            if (negative->NeedLossyCompressMosaicJXL(host)) {
                negative->LossyCompressMosaicJXL(host, writer);
            } else {
                // X-Trans, linear (ProRAW) or already lossy: a full-size lossy JPEG XL linear DNG.
                negative->ConvertToProxy(host, writer, kMaxImageSide);
                info.linear = true;
            }
        } else if (mode == PackMode::LosslessJxl) {
            negative->LosslessCompressJXL(host, writer);
        }
        info.modeUsed = mode;

        sniffer.checkCancelled();
        if (path) {
#ifdef _WIN32
            // The narrow constructor would read the UTF-8 path in the system code page.
            dng_file_stream stream(std::filesystem::u8path(*path).c_str(), true);
#else
            dng_file_stream stream(path->c_str(), true);
#endif
            stream.SetLittleEndian();
            writer.WriteDNG(host, stream, *negative.Get(), previews.Count() ? &previews : nullptr,
                            dngVersion_SaveDefault, false);
            stream.Flush();
        } else {
            dng_memory_stream stream(host.Allocator());
            stream.SetLittleEndian();
            writer.WriteDNG(host, stream, *negative.Get(), previews.Count() ? &previews : nullptr,
                            dngVersion_SaveDefault, false);
            stream.Flush();
            out->resize(static_cast<size_t>(stream.Length()));
            stream.SetReadPosition(0);
            stream.Get(out->data(), static_cast<uint32>(out->size()));
        }
        const dng_rect crop = negative->DefaultCropArea();
        info.outWidth = crop.W();
        info.outHeight = crop.H();
        info.seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
        sniffer.report(1.0);
        return true;
    } catch (const dng_exception& e) {
        switch (e.ErrorCode()) {
            case dng_error_user_canceled: error = "cancelled"; break;
            case dng_error_memory: error = "out of memory"; break;
            case dng_error_open_file: error = "can't create the output file"; break;
            case dng_error_write_file: error = "can't write the output file (is the disk full?)"; break;
            default: error = "DNG SDK error " + std::to_string(e.ErrorCode());
        }
    } catch (const std::bad_alloc&) {
        error = "out of memory";
    } catch (const std::exception& e) {
        error = e.what();
    } catch (...) {
        error = "unknown error";
    }
    return false;
}

}  // namespace

bool packDng(const uint8_t* data, size_t size, const PackOptions& options, const PreviewEncoder& encodePreview,
             std::vector<uint8_t>& out, PackInfo& info, std::string& error) {
    return packCore(data, size, options, encodePreview, nullptr, &out, info, error);
}

bool packDngToFile(const uint8_t* data, size_t size, const PackOptions& options, const PreviewEncoder& encodePreview,
                   const std::string& path, PackInfo& info, std::string& error) {
    return packCore(data, size, options, encodePreview, &path, nullptr, info, error);
}

}  // namespace rawboy
