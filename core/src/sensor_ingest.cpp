#include "hdrer/ingest.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <limits>
#include <vector>

namespace {
bool profile_ok(const hdrer_sensor_profile_v2* p) {
    if (!p || p->struct_size != sizeof(hdrer_sensor_profile_v2) ||
        p->channel_count == 0 || p->channel_count > 4)
        return false;
    for (uint32_t c = 0; c < p->channel_count; ++c) {
        if (!std::isfinite(p->black_level[c]) ||
            !std::isfinite(p->white_level[c]) ||
            p->white_level[c] <= p->black_level[c] ||
            !std::isfinite(p->shot_noise_gain[c]) ||
            !std::isfinite(p->read_noise_variance[c]) ||
            p->shot_noise_gain[c] < 0 || p->read_noise_variance[c] < 0)
            return false;
    }
    const uint64_t pattern =
        uint64_t(p->black_pattern_rows) * p->black_pattern_columns;
    if ((p->black_pattern_rows == 0) != (p->black_pattern_columns == 0))
        return false;
    if (pattern > 4096 || (pattern > 0 && !p->black_pattern)) return false;
    for (uint64_t i = 0; i < pattern; ++i)
        if (!std::isfinite(p->black_pattern[i]) || p->black_pattern[i] < 0)
            return false;
    const uint64_t shading =
        uint64_t(p->lens_shading_rows) * p->lens_shading_columns * 4;
    if ((p->lens_shading_rows == 0) != (p->lens_shading_columns == 0))
        return false;
    if (shading > 4194304 || (shading > 0 && !p->lens_shading_gain))
        return false;
    for (uint64_t i = 0; i < shading; ++i)
        if (!std::isfinite(p->lens_shading_gain[i]) ||
            p->lens_shading_gain[i] <= 0)
            return false;
    if (p->noise_calibrated) {
        bool any = false;
        for (uint32_t c = 0; c < p->channel_count; ++c)
            any |= p->shot_noise_gain[c] > 0 || p->read_noise_variance[c] > 0;
        if (!any) return false;
    }
    return true;
}

float black_at(const hdrer_sensor_profile_v2& p, uint32_t y, uint32_t x,
               uint32_t channel) {
    float black = p.black_level[channel];
    if (p.black_pattern_rows && p.black_pattern_columns) {
        const size_t i =
            size_t(y % p.black_pattern_rows) * p.black_pattern_columns +
            (x % p.black_pattern_columns);
        black += p.black_pattern[i];
    }
    return black;
}

float lens_gain(const hdrer_sensor_profile_v2& p, uint32_t y, uint32_t x,
                uint32_t width, uint32_t height, uint32_t channel) {
    if (!p.lens_shading_rows || !p.lens_shading_columns) return 1.0f;
    const double gy = p.lens_shading_rows > 1
        ? std::clamp(double(y) / double(height - 1), 0.0, 1.0) *
              double(p.lens_shading_rows - 1)
        : 0.0;
    const double gx = p.lens_shading_columns > 1
        ? std::clamp(double(x) / double(width - 1), 0.0, 1.0) *
              double(p.lens_shading_columns - 1)
        : 0.0;
    const uint32_t y0 = uint32_t(gy), x0 = uint32_t(gx);
    const uint32_t y1 = std::min(y0 + 1, p.lens_shading_rows - 1);
    const uint32_t x1 = std::min(x0 + 1, p.lens_shading_columns - 1);
    const double ty = gy - y0, tx = gx - x0;
    const size_t plane = size_t(p.lens_shading_rows) * p.lens_shading_columns;
    const float* g = p.lens_shading_gain + size_t(channel) * plane;
    auto at = [&](uint32_t yy, uint32_t xx) {
        return double(g[size_t(yy) * p.lens_shading_columns + xx]);
    };
    const double top = at(y0, x0) * (1 - tx) + at(y0, x1) * tx;
    const double bottom = at(y1, x0) * (1 - tx) + at(y1, x1) * tx;
    return float(top * (1 - ty) + bottom * ty);
}
} // namespace

extern "C" hdrer_status hdrer_sensor_ingest_bayer_v2(
    const uint16_t* raw, uint32_t width, uint32_t height, size_t stride_samples,
    const uint8_t cfa[4], const hdrer_sensor_profile_v2* profile,
    const uint8_t* defect_mask, size_t defect_stride, float* radiance,
    uint8_t* valid, hdrer_sensor_ingest_stats* stats) {
    if (!raw || !cfa || !radiance || !valid || !width || !height ||
        width > 32766 || height > 32766 ||
        uint64_t(width) * height > 200000000 ||
        stride_samples < width || !profile_ok(profile))
        return HDRER_INVALID_ARGUMENT;
    if (defect_mask && defect_stride < width) return HDRER_INVALID_ARGUMENT;
    try {
        hdrer_sensor_ingest_stats out{};
        const size_t pixels = size_t(width) * height;
        std::vector<uint8_t> base_valid(pixels, 0);
        // Phase 1: per-sample black/white normalization and validity.
        for (uint32_t y = 0; y < height; ++y) {
            const uint16_t* row = raw + size_t(y) * stride_samples;
            for (uint32_t x = 0; x < width; ++x) {
                const size_t i = size_t(y) * width + x;
                const uint32_t channel = cfa[(y & 1) * 2 + (x & 1)];
                if (channel >= profile->channel_count) {
                    radiance[i] = 0;
                    valid[i] = 0;
                    continue;
                }
                const float black = black_at(*profile, y, x, channel);
                const float white = profile->white_level[channel];
                const float s = float(row[x]);
                const double norm = (double(s) - double(black)) /
                                    (double(white) - double(black));
                radiance[i] = float(norm);
                if (s >= white) {
                    valid[i] = 0;
                    ++out.clipped_pixels;
                } else if (s < black) {
                    valid[i] = 0;
                    ++out.below_black_pixels;
                } else {
                    valid[i] = 255;
                    base_valid[i] = 1;
                }
            }
        }
        // Phase 2: defect handling on the Bayer lattice. Same-color neighbors
        // lie at even offsets; use a 5x5 ring of distance <= 4 in x/y.
        if (defect_mask) {
            static constexpr int offsets[][2] = {
                {-2, 0}, {2, 0}, {0, -2}, {0, 2}, {-2, -2}, {-2, 2},
                {2, -2}, {2, 2}, {-4, 0}, {4, 0}, {0, -4}, {0, 4}};
            for (uint32_t y = 0; y < height; ++y) {
                const uint8_t* mrow = defect_mask + size_t(y) * defect_stride;
                for (uint32_t x = 0; x < width; ++x) {
                    const uint8_t defect = mrow[x];
                    if (!defect) continue;
                    const size_t i = size_t(y) * width + x;
                    valid[i] = 0;
                    base_valid[i] = 0;
                    if (defect >= 2) {
                        ++out.masked_pdaf_pixels;
                        radiance[i] = 0;
                        continue;
                    }
                    float samples[12];
                    size_t count = 0;
                    for (const auto& o : offsets) {
                        const int nx = int(x) + o[0], ny = int(y) + o[1];
                        if (nx < 0 || ny < 0 || nx >= int(width) ||
                            ny >= int(height))
                            continue;
                        const size_t j =
                            size_t(ny) * width + size_t(nx);
                        if (!base_valid[j]) continue;
                        samples[count++] = radiance[j];
                    }
                    if (count >= 2) {
                        std::sort(samples, samples + count);
                        const float median = count & 1
                            ? samples[count / 2]
                            : 0.5f * (samples[count / 2 - 1] +
                                      samples[count / 2]);
                        radiance[i] = median;
                        valid[i] = 255;
                        base_valid[i] = 1;
                        ++out.interpolated_bad_pixels;
                    } else {
                        radiance[i] = 0;
                        ++out.unresolved_bad_pixels;
                    }
                }
            }
        }
        // Phase 3: lens-shading correction in scene-linear normalized space.
        if (profile->lens_shading_rows && profile->lens_shading_columns) {
            for (uint32_t y = 0; y < height; ++y) {
                for (uint32_t x = 0; x < width; ++x) {
                    const size_t i = size_t(y) * width + x;
                    if (!valid[i]) continue;
                    const uint32_t channel = cfa[(y & 1) * 2 + (x & 1)];
                    const float gain = lens_gain(*profile, y, x, width, height,
                                                 channel);
                    if (!std::isfinite(gain) || gain <= 0) {
                        valid[i] = 0;
                        radiance[i] = 0;
                        continue;
                    }
                    radiance[i] /= gain;
                }
            }
        }
        if (stats) *stats = out;
        return HDRER_OK;
    } catch (const std::bad_alloc&) {
        return HDRER_OUT_OF_MEMORY;
    } catch (...) {
        return HDRER_NUMERIC_ERROR;
    }
}

extern "C" hdrer_status hdrer_sensor_noise_variance_v2(
    const hdrer_sensor_profile_v2* profile, uint32_t channel,
    float normalized_signal, float* variance) {
    if (!profile_ok(profile) || !variance || channel >= profile->channel_count ||
        !std::isfinite(normalized_signal) || normalized_signal < 0 ||
        !profile->noise_calibrated)
        return HDRER_INVALID_ARGUMENT;
    const double v = double(profile->shot_noise_gain[channel]) *
                         double(normalized_signal) +
                     double(profile->read_noise_variance[channel]);
    if (!std::isfinite(v) || v <= 0) return HDRER_NUMERIC_ERROR;
    *variance = float(v);
    return HDRER_OK;
}
