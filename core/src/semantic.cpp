#include "hdrer/semantic.h"
#include <algorithm>
#include <cmath>

extern "C" hdrer_status hdrer_semantic_proxy_v1(const float* bgr,
    uint32_t width, uint32_t height, uint8_t* labels) {
    if (!bgr || !labels || !width || !height ||
        uint64_t(width) * height > 200000000ull)
        return HDRER_INVALID_ARGUMENT;
    const size_t count = size_t(width) * height;
    for (size_t i = 0; i < count; ++i) {
        const double b = bgr[i * 3], g = bgr[i * 3 + 1], r = bgr[i * 3 + 2];
        uint8_t label = HDRER_SEMANTIC_OTHER;
        if (std::isfinite(b) && std::isfinite(g) && std::isfinite(r) &&
            b >= 0 && g >= 0 && r >= 0) {
            const double sum = b + g + r;
            if (sum > 0) {
                const double rn = r / sum, gn = g / sum, bn = b / sum;
                if (rn > gn && gn > bn && rn > 0.38 && rn < 0.70 && bn < 0.32) {
                    label = HDRER_SEMANTIC_SKIN;
                } else if (bn >= gn && gn >= rn && bn > 0.36) {
                    label = HDRER_SEMANTIC_SKY;
                } else if (gn > rn && gn > bn && gn > 0.42) {
                    label = HDRER_SEMANTIC_FOLIAGE;
                }
            }
        }
        labels[i] = label;
    }
    return HDRER_OK;
}
