#ifndef HDRER_SENSOR_PROFILE_H
#define HDRER_SENSOR_PROFILE_H

#include <array>
#include <cmath>
#include <algorithm>
#include <cstdint>
#include <cstddef>
#include <vector>
#include <sstream>
#include <string>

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
    // Optional per-channel flat-field lens-shading gain grid (channel-major,
    // rows*columns*4). The grid spans the active frame with cell centers at
    // map coordinates; gains describe flat-field attenuation and are divided out
    // of scene-linear sensor-normalized values (never multiply twice).
    uint32_t lens_shading_rows = 0;
    uint32_t lens_shading_columns = 0;
    std::vector<float> lens_shading_gain;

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
        if ((lens_shading_rows == 0) != (lens_shading_columns == 0))
            return false;
        const uint64_t shading_size =
            uint64_t(lens_shading_rows) * lens_shading_columns * 4;
        if ((shading_size == 0) != lens_shading_gain.empty() ||
            shading_size > 4194304 || shading_size != lens_shading_gain.size())
            return false;
        for (float gain : lens_shading_gain)
            if (!std::isfinite(gain) || gain <= 0) return false;
        return true;
    }

    bool has_lens_shading() const noexcept {
        return !lens_shading_gain.empty() && lens_shading_rows &&
               lens_shading_columns;
    }

    // Bilinear sample of the flat-field gain grid at pixel (row, column) in
    // an image of image_height x image_width pixels. Cell centers span the
    // frame corners so the grid covers the full active area.
    float lens_gain(float row, float column, uint32_t image_height,
                    uint32_t image_width, uint32_t channel) const noexcept {
        if (!has_lens_shading() || channel >= 4 || !std::isfinite(row) ||
            !std::isfinite(column) || !image_height || !image_width)
            return 1.0f;
        const double gy = lens_shading_rows > 1
            ? std::clamp(double(row) / double(image_height - 1), 0.0, 1.0) *
                  double(lens_shading_rows - 1)
            : 0.0;
        const double gx = lens_shading_columns > 1
            ? std::clamp(double(column) / double(image_width - 1), 0.0, 1.0) *
                  double(lens_shading_columns - 1)
            : 0.0;
        const uint32_t y0 = uint32_t(gy);
        const uint32_t x0 = uint32_t(gx);
        const uint32_t y1 = std::min(y0 + 1, lens_shading_rows - 1);
        const uint32_t x1 = std::min(x0 + 1, lens_shading_columns - 1);
        const double ty = gy - y0, tx = gx - x0;
        const size_t plane =
            size_t(lens_shading_rows) * lens_shading_columns;
        auto at = [&](uint32_t y, uint32_t x) {
            return double(lens_shading_gain[size_t(channel) * plane +
                                            size_t(y) * lens_shading_columns +
                                            x]);
        };
        const double top = at(y0, x0) * (1 - tx) + at(y0, x1) * tx;
        const double bottom = at(y1, x0) * (1 - tx) + at(y1, x1) * tx;
        const double value = top * (1 - ty) + bottom * ty;
        return std::isfinite(value) && value > 0 ? float(value) : 1.0f;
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

// Versioned text serialization used by project metadata files. HDRER_SENSOR2
// carries black/white/noise plus lens-shading calibration; HDRER_SENSOR1 is
// accepted for opening existing projects and migrates on the next projection.
inline std::string serialize_sensor_profile(const RawSensorProfile& profile) {
    if (!profile.valid()) return {};
    std::ostringstream out;
    out.precision(9);
    out << "HDRER_SENSOR2 " << profile.channel_count << " "
        << profile.black_pattern_rows << " " << profile.black_pattern_columns;
    for (uint32_t c = 0; c < profile.channel_count; ++c)
        out << " " << profile.black_level[c];
    for (uint32_t c = 0; c < profile.channel_count; ++c)
        out << " " << profile.white_level[c];
    out << " " << (profile.noise_calibrated ? 1 : 0);
    for (uint32_t c = 0; c < profile.channel_count; ++c)
        out << " " << profile.shot_noise_gain[c];
    for (uint32_t c = 0; c < profile.channel_count; ++c)
        out << " " << profile.read_noise_variance[c];
    for (float value : profile.black_pattern) out << " " << value;
    out << " " << profile.lens_shading_rows << " "
        << profile.lens_shading_columns;
    for (float value : profile.lens_shading_gain) out << " " << value;
    return out.str();
}

inline bool parse_sensor_profile(const std::string& text,
                                 RawSensorProfile& out) {
    std::istringstream in(text);
    std::string magic;
    uint32_t version = 0;
    if (!(in >> magic)) return false;
    if (magic == "HDRER_SENSOR2") version = 2;
    else if (magic == "HDRER_SENSOR1") version = 1;
    else return false;
    RawSensorProfile profile;
    uint32_t calibrated = 0;
    if (!(in >> profile.channel_count >> profile.black_pattern_rows >>
          profile.black_pattern_columns) ||
        profile.channel_count == 0 || profile.channel_count > 4)
        return false;
    auto read_channel = [&](std::array<float, 4>& values) {
        for (uint32_t c = 0; c < profile.channel_count; ++c)
            if (!(in >> values[c])) return false;
        return true;
    };
    if (!read_channel(profile.black_level) || !read_channel(profile.white_level))
        return false;
    if (!(in >> calibrated)) return false;
    profile.noise_calibrated = calibrated != 0;
    if (!read_channel(profile.shot_noise_gain) ||
        !read_channel(profile.read_noise_variance))
        return false;
    const uint64_t pattern =
        uint64_t(profile.black_pattern_rows) * profile.black_pattern_columns;
    if (pattern > 4096) return false;
    profile.black_pattern.resize(size_t(pattern));
    for (float& value : profile.black_pattern)
        if (!(in >> value)) return false;
    if (version >= 2) {
        if (!(in >> profile.lens_shading_rows >> profile.lens_shading_columns))
            return false;
        const uint64_t count =
            uint64_t(profile.lens_shading_rows) * profile.lens_shading_columns * 4;
        if (count > 4194304) return false;
        profile.lens_shading_gain.resize(size_t(count));
        for (float& value : profile.lens_shading_gain)
            if (!(in >> value)) return false;
    }
    in >> std::ws;
    if (!in.eof() || !profile.valid()) return false;
    out = std::move(profile);
    return true;
}

} // namespace hdrer
#endif
