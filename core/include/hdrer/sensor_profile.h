#ifndef HDRER_SENSOR_PROFILE_H
#define HDRER_SENSOR_PROFILE_H

#include <array>
#include <cmath>
#include <cstdint>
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
        const uint64_t pattern_size =
            uint64_t(black_pattern_rows) * black_pattern_columns;
        if ((pattern_size == 0) != black_pattern.empty() ||
            pattern_size > 4096 || pattern_size != black_pattern.size())
            return false;
        for (float value : black_pattern)
            if (!std::isfinite(value) || value < 0) return false;
        if (noise_calibrated) {
            bool any = false;
            for (uint32_t c = 0; c < channel_count; ++c)
                any |= shot_noise_gain[c] > 0 || read_noise_variance[c] > 0;
            if (!any) return false;
        }
        return true;
    }

    float normalize(float sample, uint32_t channel) const noexcept {
        if (!valid() || channel >= channel_count || !std::isfinite(sample))
            return 0.0f;
        return (sample - black_level[channel]) /
               (white_level[channel] - black_level[channel]);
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
