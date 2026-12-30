#include "hdrer/sharpness.h"
#include <algorithm>
#include <cmath>
#include <vector>

namespace {
inline float luma(const float* p) {
    return .0722f * p[0] + .7152f * p[1] + .2126f * p[2];
}
}

extern "C" hdrer_status hdrer_sharpness_score_v1(
    const float* bgr, uint32_t width, uint32_t height, size_t stride_floats,
    const uint8_t* mask, size_t mask_stride, uint32_t x0, uint32_t y0,
    uint32_t x1, uint32_t y1, float* score) {
    if (!bgr || !score || !width || !height || width > 32766 ||
        height > 32766 || uint64_t(width) * height > 200000000 ||
        stride_floats < size_t(width) * 3 || x0 >= x1 || y0 >= y1 ||
        x1 > width || y1 > height) return HDRER_INVALID_ARGUMENT;
    try {
        const uint32_t rw = x1 - x0, rh = y1 - y0;
        if (rw < 5 || rh < 5) { *score = 0.f; return HDRER_OK; }
        // Precompute luma and validity for the ROI (bounded memory).
        std::vector<float> lum(size_t(rw) * rh, 0.f);
        std::vector<uint8_t> ok(size_t(rw) * rh, 0);
        for (uint32_t y = 0; y < rh; ++y) {
            for (uint32_t x = 0; x < rw; ++x) {
                const size_t i = size_t(y) * rw + x;
                const bool m = !mask ||
                    mask[size_t(y0 + y) * mask_stride + x0 + x] != 0;
                const float* p = bgr +
                    size_t(y0 + y) * stride_floats + size_t(x0 + x) * 3;
                const float l = luma(p);
                if (m && std::isfinite(l) && l >= 0.f) {
                    lum[i] = l;
                    ok[i] = 1;
                }
            }
        }
        constexpr float eps = 1e-5f;
        constexpr float floor_level = 0.05f;
        constexpr float cap = 2.0f;
        double energy = 0.0, weight_sum = 0.0;
        // Box-average local brightness (radius 2) for normalization.
        for (uint32_t y = 2; y + 2 < rh; ++y) {
            for (uint32_t x = 2; x + 2 < rw; ++x) {
                const size_t i = size_t(y) * rw + x;
                if (!ok[i]) continue;
                double mean = 0.0;
                int count = 0;
                for (int dy = -2; dy <= 2; ++dy)
                    for (int dx = -2; dx <= 2; ++dx) {
                        const size_t j = size_t(int(y) + dy) * rw +
                                         size_t(int(x) + dx);
                        if (ok[j]) { mean += lum[j]; ++count; }
                    }
                if (count < 9) continue;
                mean /= count;
                const float mf = float(mean);
                // Unsaturated weight: exclude clipped/saturated and very dark.
                float unsat = 1.f;
                if (mf >= 0.98f) unsat = 0.f;
                else if (mf > 0.9f) unsat = (0.98f - mf) / 0.08f;
                const float bright = (mf * mf) / (mf * mf + floor_level * floor_level);
                // Compare same-parity neighbours at +-2 in x/y.
                const float center = lum[i];
                float e = 0.f;
                // Same-parity neighbours at offsets (2,0),(0,2),(-2,0),(0,-2).
                const size_t nidx[4] = {
                    size_t(y) * rw + (x + 2),
                    (size_t(y) + 2) * rw + x,
                    size_t(y) * rw + (x - 2),
                    (size_t(y) - 2) * rw + x};
                float sum = 0.f;
                int used = 0;
                for (int k = 0; k < 4; ++k) {
                    if (!ok[nidx[k]]) continue;
                    float g = (center - lum[nidx[k]]) / (mf + eps);
                    g = std::clamp(g, -cap, cap);
                    sum += g * g;
                    ++used;
                }
                if (!used) continue;
                e = (sum / float(used)) * unsat * bright;
                energy += e;
                weight_sum += 1.0;
            }
        }
        const float result = weight_sum > 0.0
            ? float(energy / weight_sum) : 0.f;
        if (!std::isfinite(result)) return HDRER_NUMERIC_ERROR;
        *score = result;
        return HDRER_OK;
    } catch (const std::bad_alloc&) { return HDRER_OUT_OF_MEMORY; }
    catch (...) { return HDRER_NUMERIC_ERROR; }
}
