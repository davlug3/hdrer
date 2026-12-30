#include "hdrer/ultra_hdr.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>

namespace {
double luma709(const float* bgr) {
    // BGR order; Rec.709 weights on RGB.
    return 0.2126 * double(bgr[2]) + 0.7152 * double(bgr[1]) + 0.0722 * double(bgr[0]);
}
bool finite_positive(double v) { return std::isfinite(v) && v > 0.0; }
} // namespace

extern "C" hdrer_status hdrer_ultra_hdr_gainmap_v1(
    const float* master_bgr, size_t master_stride_values,
    const float* sdr_bgr, size_t sdr_stride_values,
    const uint8_t* mask, size_t mask_stride,
    uint32_t width, uint32_t height,
    double headroom_stops, uint32_t downsample,
    uint8_t* gain_out, uint32_t* gain_width, uint32_t* gain_height,
    hdrer_gainmap_report* report) {
    if (!master_bgr || !sdr_bgr || !mask || !gain_out || !width || !height ||
        !std::isfinite(headroom_stops) || headroom_stops <= 0.0 || headroom_stops > 8.0 ||
        downsample < 1 || downsample > 16 ||
        master_stride_values < size_t(width) * 3 ||
        sdr_stride_values < size_t(width) * 3 || mask_stride < width)
        return HDRER_INVALID_ARGUMENT;
    const uint32_t gw = (width + downsample - 1) / downsample;
    const uint32_t gh = (height + downsample - 1) / downsample;
    if (gain_width) *gain_width = gw;
    if (gain_height) *gain_height = gh;
    hdrer_gainmap_report rep{};
    rep.max_ratio = 1.0;
    rep.min_ratio = 1.0;
    // Accumulate clamped log2 ratios per output cell, then encode once so
    // downsampling averages in the log domain (no double rounding).
    std::vector<double> sums(size_t(gw) * gh, 0.0);
    std::vector<uint32_t> counts(size_t(gw) * gh, 0);
    bool any = false;
    for (uint32_t y = 0; y < height; ++y) {
        const float* mrow = master_bgr + size_t(y) * master_stride_values;
        const float* srow = sdr_bgr + size_t(y) * sdr_stride_values;
        const uint8_t* krow = mask + size_t(y) * mask_stride;
        const uint32_t gy = y / downsample;
        for (uint32_t x = 0; x < width; ++x) {
            const size_t cell = size_t(gy) * gw + (x / downsample);
            double log_ratio = 0.0;
            if (krow[x]) {
                const double lm = luma709(mrow + size_t(x) * 3);
                const double ls = luma709(srow + size_t(x) * 3);
                if (finite_positive(lm) && finite_positive(ls)) {
                    const double ratio = lm / ls;
                    if (!std::isfinite(ratio)) return HDRER_NUMERIC_ERROR;
                    if (!any) { rep.max_ratio = rep.min_ratio = ratio; any = true; }
                    rep.max_ratio = std::max(rep.max_ratio, ratio);
                    rep.min_ratio = std::min(rep.min_ratio, ratio);
                    ++rep.covered_pixels;
                    log_ratio = std::log2(ratio);
                    if (log_ratio > headroom_stops) { log_ratio = headroom_stops; ++rep.clamped_high_pixels; }
                    else if (log_ratio < 0.0) { log_ratio = 0.0; ++rep.clamped_low_pixels; }
                    sums[cell] += log_ratio;
                    ++counts[cell];
                }
            }
        }
    }
    for (size_t i = 0; i < sums.size(); ++i) {
        const double avg = counts[i] ? sums[i] / double(counts[i]) : 0.0;
        const double v = std::clamp(avg / headroom_stops, 0.0, 1.0) * 255.0;
        gain_out[i] = uint8_t(std::lround(v));
    }
    if (report) *report = rep;
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_ultra_hdr_xmp_v1(char* buffer, size_t capacity,
    size_t* written, double headroom_stops, uint32_t downsample) {
    if (!buffer || !capacity || !std::isfinite(headroom_stops) ||
        headroom_stops <= 0.0 || headroom_stops > 8.0 || downsample < 1 || downsample > 16)
        return HDRER_INVALID_ARGUMENT;
    char tmp[1024];
    const int n = std::snprintf(tmp, sizeof(tmp),
        "<hdrer:gainMapMetadata>"
        "<hdrer:gainMapMin>0</hdrer:gainMapMin>"
        "<hdrer:gainMapMax>%.17g</hdrer:gainMapMax>"
        "<hdrer:gamma>1</hdrer:gamma>"
        "<hdrer:offsetSdr>0</hdrer:offsetSdr>"
        "<hdrer:offsetHhdr>0</hdrer:offsetHhdr>"
        "<hdrer:hdrCapacityMin>0</hdrer:hdrCapacityMin>"
        "<hdrer:hdrCapacityMax>%.17g</hdrer:hdrCapacityMax>"
        "<hdrer:downsample>%u</hdrer:downsample>"
        "</hdrer:gainMapMetadata>",
        headroom_stops, headroom_stops, unsigned(downsample));
    if (n < 0 || size_t(n) >= sizeof(tmp)) return HDRER_NUMERIC_ERROR;
    if (written) *written = size_t(n);
    if (size_t(n) + 1 > capacity) return HDRER_INVALID_ARGUMENT;
    std::memcpy(buffer, tmp, size_t(n) + 1);
    return HDRER_OK;
}
