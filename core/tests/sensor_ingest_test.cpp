#include "hdrer/ingest.h"
#include "hdrer/sensor_profile.h"
#include <cmath>
#include <cstdio>
#include <vector>

static bool near(float a, float b, float tol = 2e-3f) {
    return std::abs(a - b) <= tol;
}

int main() {
    constexpr uint32_t w = 8, h = 8;
    const uint8_t cfa[4] = {0, 1, 1, 2}; // RGGB
    const float black[4] = {100.f, 110.f, 120.f, 0.f};
    const float white[4] = {4095.f, 4000.f, 3900.f, 1.f};
    const float black_pattern[4] = {0.f, 2.f, 1.f, 3.f};
    const float shading[4] = {1.0f, 0.5f, 0.8f, 1.0f}; // 4-channel planes
    std::vector<uint16_t> raw(w * h);
    const float target[3] = {0.25f, 0.5f, 0.75f};
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            const uint32_t c = cfa[(y & 1) * 2 + (x & 1)];
            const float bl =
                black[c] + black_pattern[(y % 2) * 2 + (x % 2)];
            raw[y * w + x] =
                static_cast<uint16_t>(std::lround(bl + target[c] * (white[c] - bl)));
        }
    }
    // Inject defects after building the baseline pattern.
    raw[0 * w + 0] = static_cast<uint16_t>(white[0]);       // saturated ch0
    raw[0 * w + 1] = static_cast<uint16_t>(black[1] - 1);   // below black ch1
    std::vector<uint8_t> defects(w * h, 0);
    defects[2 * w + 2] = 1; // hot pixel, ch0
    defects[1 * w + 0] = 2; // PDAF site, ch1

    hdrer_sensor_profile_v2 profile{};
    profile.struct_size = sizeof(profile);
    profile.channel_count = 3;
    for (int c = 0; c < 4; ++c) {
        profile.black_level[c] = black[c];
        profile.white_level[c] = white[c];
    }
    profile.black_pattern_rows = 2;
    profile.black_pattern_columns = 2;
    profile.black_pattern = black_pattern;
    profile.lens_shading_rows = 1;
    profile.lens_shading_columns = 1;
    profile.lens_shading_gain = shading;
    profile.shot_noise_gain[0] = 0.02f;
    profile.read_noise_variance[0] = 4.f;
    profile.noise_calibrated = 1;

    std::vector<float> radiance(w * h, -1.f);
    std::vector<uint8_t> valid(w * h, 0);
    hdrer_sensor_ingest_stats stats{};
    if (hdrer_sensor_ingest_bayer_v2(raw.data(), w, h, w, cfa, &profile,
                                     defects.data(), w, radiance.data(),
                                     valid.data(), &stats) != HDRER_OK)
        return 1;
    if (stats.clipped_pixels != 1 || stats.below_black_pixels != 1 ||
        stats.interpolated_bad_pixels != 1 || stats.masked_pdaf_pixels != 1 ||
        stats.unresolved_bad_pixels != 0)
        return 2;
    // Only the 4 defect sites are invalid.
    uint32_t valid_count = 0;
    for (uint8_t v : valid) valid_count += v != 0;
    if (valid_count != w * h - 3) return 3;
    if (valid[0] || valid[1] || valid[1 * w + 0])
        return 4;
    // Unclipped hot pixel interpolated from same-color neighbors (target R).
    if (!valid[2 * w + 2] || !near(radiance[2 * w + 2], target[0])) return 5;
    // Lens shading divides normalized radiance in scene-linear space.
    if (!valid[2 * w + 1] || !near(radiance[2 * w + 1], target[1] / 0.5f)) return 6;
    if (!valid[3 * w + 3] || !near(radiance[3 * w + 3], target[2] / 0.8f))
        return 7;
    // Saturated/below-black samples retain unclipped ratios for diagnostics.
    if (!(radiance[0] >= 1.f)) return 8;
    if (!(radiance[1] < 0.f)) return 9;

    float variance = 0.f;
    if (hdrer_sensor_noise_variance_v2(&profile, 0, 100.f, &variance) != HDRER_OK ||
        !near(variance, 6.f))
        return 10;
    if (hdrer_sensor_noise_variance_v2(&profile, 3, 100.f, &variance) == HDRER_OK)
        return 11;
    profile.noise_calibrated = 0;
    if (hdrer_sensor_noise_variance_v2(&profile, 0, 100.f, &variance) == HDRER_OK)
        return 12;

    // Invalid dimensions/stride/profile pointers must be rejected explicitly.
    if (hdrer_sensor_ingest_bayer_v2(raw.data(), w, h, w - 1, cfa, &profile,
                                     nullptr, 0, radiance.data(), valid.data(),
                                     nullptr) != HDRER_INVALID_ARGUMENT)
        return 13;
    profile.struct_size = 0;
    if (hdrer_sensor_ingest_bayer_v2(raw.data(), w, h, w, cfa, &profile,
                                     nullptr, 0, radiance.data(), valid.data(),
                                     nullptr) != HDRER_INVALID_ARGUMENT)
        return 14;

    // Profile text serialization round-trip (v2 with lens shading + v1 read).
    hdrer::RawSensorProfile sp;
    sp.channel_count = 4;
    for (int c = 0; c < 4; ++c) {
        sp.black_level[c] = 64.f + c;
        sp.white_level[c] = 4095.f;
        sp.shot_noise_gain[c] = 0.01f;
        sp.read_noise_variance[c] = 2.f;
    }
    sp.noise_calibrated = true;
    sp.lens_shading_rows = 2;
    sp.lens_shading_columns = 2;
    sp.lens_shading_gain = {1.f, .8f, .9f, 1.f, 1.f, 1.f, 1.f, 1.f,
                            1.f, 1.f, 1.f, 1.f, 1.f, 1.f, 1.f, 1.f};
    if (!sp.valid() || !near(sp.lens_gain(0, 0, 2, 2, 0), 1.f)) return 15;
    const auto text = hdrer::serialize_sensor_profile(sp);
    hdrer::RawSensorProfile parsed;
    if (!hdrer::parse_sensor_profile(text, parsed) || !parsed.valid() ||
        parsed.lens_shading_rows != 2 || parsed.lens_shading_columns != 2 ||
        std::abs(parsed.lens_shading_gain[1] - .8f) > 1e-6f ||
        !near(parsed.lens_gain(0, 1, 2, 2, 0), .8f))
        return 16;
    return 0;
}
