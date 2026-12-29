#pragma once
// DNG gain maps applied per camera channel while a decoder converts its pixels (LibRaw's and, for RawBoy Camera, the DNG SDK's).
#include "lens.h"

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <utility>
#include <vector>

namespace rawboy {

/** A gain map and which of its gain planes applies to a channel. */
struct MapPlane {
    const GainMap* map;
    uint32_t mapPlane;
};

/** Evaluates a set of GainMaps along image rows with per-column lookups precomputed. */
class GainEvaluator {
public:
    GainEvaluator(std::vector<MapPlane> maps, int width) : maps_(std::move(maps)) {
        for (const MapPlane& mp : maps_) {
            const GainMap* m = mp.map;
            Columns c;
            c.h0.resize(width);
            c.t.resize(width);
            for (int x = 0; x < width; ++x) {
                const double fh = std::clamp((double(x) / width - m->originH) / m->spacingH, 0.0,
                                             double(m->pointsH - 1));
                const uint32_t h0 = std::min(static_cast<uint32_t>(fh), m->pointsH > 1 ? m->pointsH - 2 : 0);
                c.h0[x] = h0;
                c.t[x] = static_cast<float>(fh - h0);
            }
            cols_.push_back(std::move(c));
        }
    }

    bool empty() const { return maps_.empty(); }

    /** Fills row[] (one value per map grid column) for image row fraction v. */
    void prepareRow(double rowFract, std::vector<std::vector<float>>& rows) const {
        rows.resize(maps_.size());
        for (size_t i = 0; i < maps_.size(); ++i) {
            const GainMap& m = *maps_[i].map;
            rows[i].resize(m.pointsH);
            for (uint32_t h = 0; h < m.pointsH; ++h) rows[i][h] = m.at(rowFract, m.originH + h * m.spacingH, maps_[i].mapPlane);
        }
    }

    float gain(const std::vector<std::vector<float>>& rows, int x) const {
        float sum = 0;
        for (size_t i = 0; i < maps_.size(); ++i) {
            const auto& r = rows[i];
            const uint32_t h0 = cols_[i].h0[x];
            const uint32_t h1 = std::min<uint32_t>(h0 + 1, static_cast<uint32_t>(r.size() - 1));
            sum += r[h0] + (r[h1] - r[h0]) * cols_[i].t[x];
        }
        return sum / maps_.size();
    }

private:
    struct Columns {
        std::vector<uint32_t> h0;
        std::vector<float> t;
    };
    std::vector<MapPlane> maps_;
    std::vector<Columns> cols_;
};

/** Average of same-sized maps as a GPU shading grid. */
inline ShadingGrid averageGrid(const std::vector<MapPlane>& maps) {
    ShadingGrid g;
    if (maps.empty()) return g;
    const GainMap& first = *maps[0].map;
    g.pointsV = first.pointsV;
    g.pointsH = first.pointsH;
    g.spacingV = first.spacingV;
    g.spacingH = first.spacingH;
    g.originV = first.originV;
    g.originH = first.originH;
    g.gains.assign(size_t(g.pointsV) * g.pointsH, 0.0f);
    int used = 0;
    for (const MapPlane& mp : maps) {
        const GainMap* m = mp.map;
        if (m->pointsV != g.pointsV || m->pointsH != g.pointsH) continue;
        const uint32_t plane = std::min(mp.mapPlane, m->mapPlanes - 1);
        for (size_t k = 0; k < g.gains.size(); ++k) g.gains[k] += m->gains[k * m->mapPlanes + plane];
        ++used;
    }
    for (float& v : g.gains) v /= used;
    return g;
}

}  // namespace rawboy
