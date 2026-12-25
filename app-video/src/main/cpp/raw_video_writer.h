#pragma once

#include "rbraw_format.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace rbraw {

struct FrameMetadata {
    int64_t timestampNs = 0;
    int64_t exposureTimeNs = 0;
    int64_t frameDurationNs = 0;
    uint32_t iso = 100;
    uint32_t postRawBoost = 100;
    float focusDistance = 0.0f;
    float blackLevel[4] = {64.f, 64.f, 64.f, 64.f};
    float asShotNeutral[3] = {1.f, 1.f, 1.f};
    float noiseProfile[2] = {0.f, 0.f};
    uint16_t shadingCols = 0;
    uint16_t shadingRows = 0;
    const float* shading = nullptr;  // shadingCols * shadingRows * 4 floats, or nullptr
    uint32_t flags = 0;
};

struct WriterStats {
    uint32_t framesWritten = 0;
    uint32_t droppedFrames = 0;
    uint32_t queuedFrames = 0;
    uint32_t maxQueueDepth = 0;
    uint32_t ringCapacity = 0;
    uint64_t bytesWritten = 0;
    double throughputMBps = 0.0;
    double lastPackMs = 0.0;
    bool ioError = false;
};

/**
 * Asynchronous sequential .rbraw v1 recorder.
 *
 * Preallocates a fixed ring of frame buffers off the JVM heap. `submitFrame` crops and packs or
 * losslessly compresses the incoming RAW_SENSOR buffer across a persistent worker pool into a free
 * ring slot without blocking on disk I/O (dropping cleanly if the ring is full), while a dedicated
 * writer thread streams slots sequentially to disk and appends the RBIX footer index on `finish`.
 */
class RawVideoWriter {
public:
    RawVideoWriter(int fd, const RbrawFileHeader& header, uint32_t ringCapacity, uint32_t packThreads = 4);
    ~RawVideoWriter();

    RawVideoWriter(const RawVideoWriter&) = delete;
    RawVideoWriter& operator=(const RawVideoWriter&) = delete;

    bool isOpen() const { return open_.load(std::memory_order_acquire); }

    // Crops and packs/compresses a 16-bit RAW_SENSOR plane into a free ring slot and enqueues it for disk I/O.
    // Returns false if dropped (ring full, writer closed, or I/O error).
    bool submitFrame(const uint8_t* rawPlane, uint32_t rawWidth, uint32_t rawHeight, uint32_t rowStrideBytes,
                     const FrameMetadata& meta);

    // Same as `submitFrame`, but accepts Android's MIPI RAW10 plane (5 bytes per 4 pixels).
    bool submitFrameRaw10(const uint8_t* raw10Plane, uint32_t rawWidth, uint32_t rawHeight, uint32_t rowStrideBytes,
                          const FrameMetadata& meta);

    // Flushes remaining queued frames, writes the RBIX index, patches the file header (including
    // audioOffsetUs), fsyncs, and closes the file descriptor. Returns final writer stats.
    WriterStats finish(int64_t audioOffsetUs);

    WriterStats stats() const;
    std::string lastError() const;

private:
    struct Slot {
        RbrawFrameHeader header{};
        std::vector<float> shading;
        std::vector<uint8_t> payload;
    };

    bool submitFrameInternal(const uint8_t* rawPlane, uint32_t rawWidth, uint32_t rawHeight, uint32_t rowStrideBytes,
                             bool isMipiRaw10, const FrameMetadata& meta);
    void writerLoop();
    bool writeAll(const void* data, size_t len);
    uint32_t packBands(const uint8_t* rawPlane, uint32_t rowStrideBytes, bool isMipiRaw10, uint32_t iso,
                       std::chrono::nanoseconds limit, std::vector<uint8_t>& dstVec);
    void encodeStripe(const uint8_t* rawPlane, uint32_t rowStrideBytes, bool isMipiRaw10, uint32_t iso,
                      uint8_t* dstPayload, uint32_t y0, uint32_t y1);
    void packWorkerLoop(uint32_t workerIdx);
    void packerLoop();
    void startPerfHint(int64_t frameDurationNs);
    void reportPackTime(int64_t packNs);
    void stopPerfHint();

    int fd_ = -1;
    RbrawFileHeader header_{};
    uint32_t ringCapacity_ = 0;
    uint32_t maxPayloadSize_ = 0;
    uint32_t packThreads_ = 1;

    std::vector<std::unique_ptr<Slot>> pool_;
    std::deque<Slot*> freeSlots_;
    std::deque<Slot*> readySlots_;

    // Reusable scratch for parallel compressed row/strip encoding (camera thread + pack workers only).
    std::vector<uint8_t> losslessRowScratch_;
    std::vector<uint32_t> losslessRowDesc_;
    uint32_t scratchUnitBytes_ = 0;

    mutable std::mutex queueMu_;
    std::condition_variable readyCv_;
    bool stopping_ = false;
    std::atomic<bool> open_{false};

    // Persistent pack stripe workers (zero per-frame thread spawn).
    struct PackJob {
        const uint8_t* rawPlane = nullptr;
        uint32_t rowStrideBytes = 0;
        bool isMipiRaw10 = false;
        uint32_t iso = 100;
        uint8_t* dstPayload = nullptr;
        uint64_t generation = 0;
        bool dynamic = false;  // workers claim strips from nextStrip_ (variable-size formats) instead of a fixed slice
        bool hasDeadline = false;
        std::chrono::steady_clock::time_point deadline{};  // rows after it are coded the quick way
    };
    std::atomic<uint32_t> nextStrip_{0};
    void encodeDynamic(const PackJob& job);
    // Rows y0..y1 of a lossless format as plain packed 10-bit rows: bit-exact, bigger, almost free.
    void storeRows(const uint8_t* rawPlane, uint32_t rowStrideBytes, bool isMipiRaw10, uint32_t y0, uint32_t y1);
    bool packIsLate() const;
    // How long a frame may be compressed before the rest of its rows are coded the quick way; negative = no limit.
    std::chrono::nanoseconds packLimit(int64_t frameDurationNs);
    // The formats slower than Lossless10, whose late rows are coded as Lossless10's.
    bool hasQuickRows() const {
        return header_.pixelFormat == PIXEL_LOSSLESS10_2D || header_.pixelFormat == PIXEL_COMPAND8 ||
               header_.pixelFormat == PIXEL_WAVELET10;
    }
    // Moves their limit so that packing keeps a quarter of the frame time free.
    void steerPackLimit(int64_t frameDurationNs, int64_t packNs);
    std::mutex packMu_;
    std::condition_variable packStartCv_;
    std::condition_variable packDoneCv_;
    PackJob packJob_{};
    uint32_t packRemaining_ = 0;
    bool packShutdown_ = false;
    std::vector<std::thread> packWorkers_;
    std::vector<int32_t> packTids_;  // kernel ids of the pack workers (guarded by packMu_), for the performance hint

    // Camera-thread hand-off: `submitFrameInternal` only copies the cropped rows into a staging buffer and queues
    // a job; the packer thread packs/compresses it, so a slow pack never stalls the camera's ImageReader.
    struct Stage {
        std::vector<uint8_t> buf;
    };
    struct PackItem {
        Slot* slot = nullptr;
        Stage* stage = nullptr;
        uint32_t rowStrideBytes = 0;
        bool isMipiRaw10 = false;
        FrameMetadata meta{};
    };
    std::vector<std::unique_ptr<Stage>> stagePool_;
    std::deque<Stage*> freeStages_;
    std::deque<PackItem> packQueue_;
    std::condition_variable packerCv_;
    std::condition_variable stageCv_;
    bool packerStop_ = false;  // guarded by queueMu_
    std::thread packerThread_;
    void* perfHint_ = nullptr;  // packer thread only: an ADPF session over the packer and its workers (Android 13+)
    std::atomic<double> packMsSum_{0.0};
    std::atomic<double> packMsMax_{0.0};
    std::atomic<uint64_t> quickRows_{0};  // rows coded the quick way because their frame ran out of time
    int64_t quickLimitNs_ = -1;           // time for the slow coding (packer thread only), -1 = not set yet
    std::atomic<uint32_t> packMsCount_{0};

    std::thread writerThread_;

    // Writer-thread-only state
    std::vector<RbrawIndexEntry> index_;
    std::vector<float> lastShading_;
    uint16_t lastShadingCols_ = 0;
    uint16_t lastShadingRows_ = 0;
    uint64_t currentOffset_ = 0;

    // Atomic stats
    std::atomic<uint32_t> frameSeq_{0};
    std::atomic<uint32_t> framesWritten_{0};
    std::atomic<uint32_t> droppedFrames_{0};
    std::atomic<uint32_t> queuedFrames_{0};
    std::atomic<uint32_t> maxQueueDepth_{0};
    std::atomic<uint64_t> bytesWritten_{0};
    std::atomic<double> throughputMBps_{0.0};
    std::atomic<double> lastPackMs_{0.0};
    std::atomic<bool> ioError_{false};
    mutable std::mutex errMu_;
    std::string lastError_;
};

}  // namespace rbraw
