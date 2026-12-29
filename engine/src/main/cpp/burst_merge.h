#pragma once

// Burst merge for RawBoy Camera: several Bayer raw frames of one scene -> one cleaner Bayer frame, written as a DNG
// by the caller (DngCreator). Platform-neutral (host-tested, see tools/burst_merge/); JNI in jni_bridge.cpp.
//
// The method follows Hasinoff et al., "Burst photography for high dynamic range and low-light imaging on mobile
// cameras" (SIGGRAPH Asia 2016), reimplemented here and simplified:
// - align: each frame against the first (the reference) on a 2x2-averaged grey copy, coarse to fine over a 4-level
//   pyramid, one integer displacement per tile. Displacements are whole grey pixels = even raw pixels, so the Bayer
//   phase is kept and no resampling is needed.
// - merge: overlapping 32 px raw tiles (stride 16, raised-cosine windows that sum to 1). Per tile and frame, a weight
//   from how much the aligned tile differs from the reference beyond what noise explains, times a per-pixel weight
//   from the local difference, so moving things fall back to the reference instead of ghosting. HDR+ merges in the
//   frequency domain; this is the spatial-domain counterpart.
//
// Streaming: a worker thread aligns and merges each frame into running sums as soon as it can (its exposure and the
// reference's levels known) and frees it, so memory holds the reference, the sums and only the frames still waiting,
// not the whole burst.

#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace rawboy {

class BurstMerger {
public:
    /**
     * [black]: per position of the 2x2 CFA block, row-major (SENSOR_DYNAMIC_BLACK_LEVEL order). [white]: clip level.
     * [noiseScale]/[noiseOffset]: the sensor's noise model in units of the white-black range, variance =
     * scale * signal + offset (SENSOR_NOISE_PROFILE, averaged over the channels); <= 0 if unknown (then estimated).
     * [levelsKnown] false: frames wait for [setLevels] (the reference's own levels) before they are merged.
     * [extendHighlights] true: underexposed frames recover clipped reference highlights into a 16-bit linear range
     * with two-bucket, 2x2-block-coupled blending and consistency gating ([outputLevels] reports the new Black/White and
     * extra BaselineExposure EV).
     */
    BurstMerger(int width, int height, const float black[4], float white, float noiseScale, float noiseOffset,
                bool levelsKnown = true, bool extendHighlights = false);
    ~BurstMerger();
    BurstMerger(const BurstMerger&) = delete;
    BurstMerger& operator=(const BurstMerger&) = delete;

    /** Levels of the finished 16-bit output buffer (native sensor levels unless highlights were extended). */
    struct OutputLevels {
        float black[4] = {0.0f, 0.0f, 0.0f, 0.0f};
        float white = 0.0f;
        /** Extra EV to add to DNG BaselineExposure (0 when output kept native sensor levels). */
        float extraBaselineEv = 0.0f;
        /**
         * How far (EV) the darker frames reach above where the reference clips; 0 without them. More than [extraBaselineEv]
         * when the sensor clips below WhiteLevel ([detectClip]).
         */
        float recoveredEv = 0.0f;
    };

    /**
     * Copies one frame (16-bit samples, [rowStride] bytes per row) and returns its index; the first is the reference.
     * [gain]: its exposure (time x ISO), or <= 0 if not known yet ([setGain]); frames are scaled to the reference's.
     */
    int addFrame(const uint8_t* data, int rowStride, double gain);

    /**
     * Takes ownership of an already-packed width x height 16-bit frame without copying (used by RawRingBuffer::drainTo).
     * Returns its index (0 = reference), or -1 if finishing or wrong size.
     */
    int addOwnedFrame(std::vector<uint16_t>&& raw, double gain);

    /** A frame's exposure (time x ISO), once known; the frame is merged after that. */
    void setGain(int frame, double gain);

    /** The black levels (null: keep the constructor's) and noise model; frames are merged only after this. */
    void setLevels(const float* black, float noiseScale, float noiseOffset);

    /** 2x2 CFA channel map (0=R, 1=G, 2=B, row-major) and camera neutral [nR, nG, nB], for neutral clip fallback. */
    void setColor(const int cfa[4], const float neutral[3]);

    /**
     * Takes the clip level from the reference frame itself ([findSensorClip]) instead of [white]: some sensors stop
     * below the DNG's WhiteLevel, and a clipped green then counted as measured, leaving bright areas pink. [white]
     * stays the exposure and noise scale. Call before the first frame; without it (Android) nothing changes.
     */
    void detectClip();

    /**
     * Ends the burst: merges the frames still waiting (unknown exposures taken as the reference's) and returns
     * width x height 16-bit samples, valid until the merger is destroyed. Null without frames.
     */
    const uint16_t* finish();

    /** Output black/white levels and extra BaselineExposure EV, valid after [finish]. */
    OutputLevels outputLevels() const;

    int frames() const;

    /** Per merged frame after the reference (in order): mean tile weight 0..1, for the log. */
    std::vector<float> frameWeights() const;

    /** Most frames waiting at once (copied but not yet merged), for the log. */
    int maxQueued() const;

    // Tuning, exposed for the host test (set before adding frames).
    /** Tile weight: 1 / (1 + excess / (tileK x noise variance)); lower rejects misaligned tiles harder. */
    float tileK = 4.0f;
    /** Pixel weight: rejects where the 3x3 mean grey difference exceeds ~pixelSigmas x its noise. */
    float pixelSigmas = 3.0f;
    /** Denoise the parts that got fewer frames than the rest (edges, moving things) in finish(): see denoiseUnderMerged. */
    bool underMergedDenoise = true;
    /** Maximum linear highlight headroom ratio when [extendHighlights] is on (4.5 ≈ +2.17 EV). */
    float maxHighlightHeadroom = 4.5f;
    /** Fill clipped blocks whose -2 EV samples were rejected from the trusted ones around them. Off only in tests. */
    bool highlightFill = true;

    static constexpr int MERGE_TILE = 32;              // raw px
    static constexpr int MERGE_STRIDE = MERGE_TILE / 2;
    static constexpr int GREY_TILE = MERGE_TILE / 2;   // the merge tile in grey px
    static constexpr int GREY_STRIDE = GREY_TILE / 2;

    struct Plane {
        int w = 0, h = 0;
        std::vector<float> px;
        std::vector<uint8_t> clipped;  // extendHighlights mode: 1 if clipped (L0: any sample in 2x2; coarser: majority)
        float at(int x, int y) const {
            x = x < 0 ? 0 : (x >= w ? w - 1 : x);
            y = y < 0 ? 0 : (y >= h ? h - 1 : y);
            return px[static_cast<size_t>(y) * w + x];
        }
        uint8_t isClipped(int x, int y) const {
            if (clipped.empty()) return 0;
            x = x < 0 ? 0 : (x >= w ? w - 1 : x);
            y = y < 0 ? 0 : (y >= h ? h - 1 : y);
            return clipped[static_cast<size_t>(y) * w + x];
        }
    };
    struct Shift { int dx = 0, dy = 0; };

private:
    struct Frame {
        std::vector<uint16_t> raw;  // freed once merged (kept for the reference)
        double gain = 0.0;          // <= 0: not known yet
        bool merged = false;
    };

    void run();
    void startReference(Frame& f);
    void mergeFrame(Frame& f, size_t index);
    Plane grey(const std::vector<uint16_t>& raw, double gain) const;
    std::vector<Shift> align(const std::vector<Plane>& alt, bool useClipResidual) const;
    float greyVar(float level) const;
    float altGreyVar(float refLevel, float relGain) const;
    void desaturateClippedBlock(const float base[4], float out[4], float satLoFrac, float satHiFrac, float range,
                                bool capToRange = false) const;
    void denoiseUnderMerged(std::vector<uint16_t>& raw, float outScale, float outPedestal);

    const int width_, height_;
    float black_[4];
    const float white_;
    /** Level samples clip at: [white_] unless [detectClip] found the sensor stopping lower. Worker only once set. */
    float clip_;
    bool detectClip_ = false;
    float noiseScale_, noiseOffset_;
    int tilesX_, tilesY_;
    const bool extendHighlights_;

    // Guarded by mutex_: the queue state the camera thread and the worker share.
    mutable std::mutex mutex_;
    std::condition_variable changed_;
    std::vector<std::unique_ptr<Frame>> frames_;
    bool levelsKnown_;
    bool finishing_ = false;
    size_t next_ = 0;  // next frame to merge, in order
    int queued_ = 0, maxQueued_ = 0;
    std::vector<float> frameWeights_;
    int cfa_[4] = {0, 1, 1, 2};
    float neutral_[3] = {1.0f, 1.0f, 1.0f};

    // Worker only, until finish() joins it.
    Frame* ref_ = nullptr;  // frames_[0], taken when the worker starts on it
    std::vector<Plane> refPyramid_;
    float flatVar_ = 0.0f;  // estimated grey noise variance when the model is unknown
    std::vector<float> num_;      // per raw pixel: base (~0 EV) sum of window x weight x (sample - black)
    std::vector<float> denom_;    // per grey pixel (2x2 block): base sum of window x weight
    std::vector<float> hlNum_;    // per raw pixel: highlight-bracket (-2 EV) sum of window x weight x scaled sample
    std::vector<float> hlDenom_;  // per grey pixel (2x2 block): highlight-bracket sum of window x weight
    double refGain_ = 1.0;
    float hlRelGain_ = 1.0f;
    float maxHeadroomSeen_ = 1.0f;
    OutputLevels outputLevels_{};
    bool finished_ = false;  // finish() ran; the reference's raw now holds the result
    std::thread worker_;
};

/**
 * Fixed-capacity native ring buffer of RAW_SENSOR frames for zero-shutter-lag burst stacking.
 * Once warm, [push] overwrites the oldest slot's buffer in place (no per-frame heap allocations).
 * On shutter press, [drainTo] moves the selected frames into a [BurstMerger] with zero copy and
 * empties the ring so peak memory stays flat during the merge.
 */
class RawRingBuffer {
public:
    RawRingBuffer(int capacity, int width, int height);

    /** Copies one 16-bit plane ([rowStride] bytes per row) into the oldest slot, tagged with [timestampNs]. */
    bool push(const uint8_t* data, int rowStride, int64_t timestampNs);

    /** Timestamps currently held in the ring, oldest to newest. */
    std::vector<int64_t> timestamps() const;

    /**
     * Moves frames matching [orderedTimestamps] (in that exact order; first = reference) into [merger] via
     * [BurstMerger::addOwnedFrame] and empties the ring. Returns the timestamps actually moved, in order.
     */
    std::vector<int64_t> drainTo(BurstMerger& merger, const std::vector<int64_t>& orderedTimestamps);

    /**
     * Copies one buffered frame matching [timestampNs] (or the newest valid frame when [timestampNs] == 0) into [dst]
     * without disturbing the ring. Returns the copied frame's timestamp, or 0 if not found or [dstBytes] is too small.
     */
    int64_t copyFrame(int64_t timestampNs, uint8_t* dst, size_t dstBytes) const;

    /** Releases all held frame buffers immediately (e.g. on pause, lens switch, or memory pressure). */
    void clear();

    /**
     * Pins the frame tagged [timestampNs] (the newest when 0 or not held) so the raw viewfinder can upload it in place
     * instead of keeping its own copy of every frame: until [unpin], [push] skips its slot and [drainTo], [clear] and
     * the destructor wait. Returns its samples (width × height, packed rows) and its timestamp in [pinnedTs], or
     * nullptr when nothing is held or a frame is already pinned. One pin at a time; keep it for one upload only.
     */
    const uint16_t* pin(int64_t timestampNs, int64_t* pinnedTs);

    /** Ends [pin]. */
    void unpin();

    /** Waits for a pinned frame to be let go. */
    ~RawRingBuffer();

    int width() const { return width_; }
    int height() const { return height_; }
    int capacity() const { return capacity_; }

private:
    struct Slot {
        std::vector<uint16_t> raw;
        int64_t timestampNs = 0;
        uint64_t seq = 0;
        bool valid = false;
    };

    const int capacity_, width_, height_;
    mutable std::mutex mutex_;
    std::condition_variable unpinned_;
    std::vector<Slot> slots_;
    int writePos_ = 0;
    /** The slot [pin] handed out, or -1. */
    int pinned_ = -1;
    uint64_t nextSeq_ = 1;
};

/**
 * Builds a 4-level 2x2-averaged grey pyramid (L0 = half-res grey, L1 = /2, L2 = /4, L3 = /4) from a 16-bit Bayer plane.
 * [relGain]: exposure scale relative to reference (1.0 for normal frames, ~4.0 for -2 EV highlight frames).
 * [trackClipped]: true populates per-level saturation masks for one-sided clip-aware alignment.
 * [clip]: level samples clip at when it is below [white]; 0 = [white].
 */
std::vector<BurstMerger::Plane> buildGreyPyramid(const uint8_t* plane, int rowStride, int width, int height,
                                                 const float black[4], float white, float relGain = 1.0f,
                                                 bool trackClipped = false, float clip = 0.0f);

/**
 * The level a Bayer frame really clips at: a sharp pile of samples high in the range, clearly below [white], with
 * practically nothing above it. [white] when there is none (nothing clipped, or the sensor reaches [white]).
 */
float findSensorClip(const uint8_t* plane, int rowStride, int width, int height, const float black[4], float white);

/**
 * Coarse-to-fine global Bayer-safe translation alignment over a 4-level grey pyramid using truncated L1 cost so moving
 * regions (water, clouds, pedestrians) saturate and do not pull the static background out of registration.
 * Returns integer grey shift (dx, dy); raw shift is (2*dx, 2*dy), preserving CFA phase.
 */
BurstMerger::Shift alignGlobalPyramid(const std::vector<BurstMerger::Plane>& refPyr,
                                      const std::vector<BurstMerger::Plane>& altPyr,
                                      bool useClipResidual = false, float cap = 0.04f);

}  // namespace rawboy
