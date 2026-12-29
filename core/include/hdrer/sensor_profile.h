#ifndef HDRER_SENSOR_PROFILE_H
#define HDRER_SENSOR_PROFILE_H

#include <array>
#include <cmath>
#include <algorithm>
#include <cstdint>
#include <cstddef>
#include <vector>

namespace hdrer {

/* Versioned sensor-domain calibration carried by native RAW development.
 * Black/white levels are in the decoder's integer sample domain. Noise
 * coefficients are deliberately optional: zero means unknown, not noiseless.
 */
struct RawSensorProfile {
    uint32_t version = 1;
    uint32_t channel_count = 4;
    std::array<float, 4> black_level{};
    std::array<float, 4> white_level{};
    std::array<float, 4> shot_noise_gain{};
    std::array<float, 4> read_noise_variance{};
    uint32_t black_pattern_rows = 0;
    uint32_t black_pattern_columns = 0;
    std::vector<float> black_pattern;
    bool noise_calibrated = false;

    bool valid() const noexcept {
        if (version != 1 || channel_count == 0 || channel_count > 4) return false;
        for (uint32_t c = 0; c < channel_count; ++c) {
            if (!std::isfinite(black_level[c]) ||
                !std::isfinite(white_level[c]) ||
                black_level[c] < 0 || white_level[c] <= black_level[c] ||
                !std::isfinite(shot_noise_gain[c]) ||
                !std::isfinite(read_noise_variance[c]) ||
                shot_noise_gain[c] < 0 || read_noise_variance[c] < 0)
                return false;
        }
        if ((black_pattern_rows == 0) != (black_pattern_columns == 0))
            return false;
        const uint64_t pattern_size =
            uint64_t(black_pattern_rows) * black_pattern_columns;
        if ((pattern_size == 0) != black_pattern.empty() ||
            pattern_size > 4096 || pattern_size != black_pattern.size())
            return false;
        for (float value : black_pattern)
            if (!std::isfinite(value) || value < 0) return false;
        if (!black_pattern.empty()) {
            const float max_pattern =
                *std::max_element(black_pattern.begin(), black_pattern.end());
            for (uint32_t channel = 0; channel < channel_count; ++channel)
                if (black_level[channel] + max_pattern >= white_level[channel])
                    return false;
        }
        if (noise_calibrated) {
            bool any = false;
            for (uint32_t c = 0; c < channel_count; ++c)
                any |= shot_noise_gain[c] > 0 || read_noise_variance[c] > 0;
            if (!any) return false;
        }
        return true;
    }

    float black_at(uint32_t row, uint32_t column,
                   uint32_t channel) const noexcept {
        if (!valid() || channel >= channel_count) return 0.0f;
        float black = black_level[channel];
        if (!black_pattern.empty()) {
            const std::size_t index =
                std::size_t(row % black_pattern_rows) * black_pattern_columns +
                (column % black_pattern_columns);
            black += black_pattern[index];
        }
        return black;
    }

    float normalize(float sample, uint32_t channel) const noexcept {
        return normalize(sample, channel, 0, 0);
    }

    float normalize(float sample, uint32_t channel, uint32_t row,
                    uint32_t column) const noexcept {
        if (!valid() || channel >= channel_count || !std::isfinite(sample))
            return 0.0f;
        const float black = black_at(row, column, channel);
        return (sample - black) / (white_level[channel] - black);
    }

    bool noise_variance(float signal, uint32_t channel,
                        float& variance) const noexcept {
        if (!valid() || !noise_calibrated || channel >= channel_count ||
            !std::isfinite(signal) || signal < 0)
            return false;
        variance = shot_noise_gain[channel] * signal +
                   read_noise_variance[channel];
        return std::isfinite(variance) && variance > 0;
    }
};

} // namespace hdrer
#endif
