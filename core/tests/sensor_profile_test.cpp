#include "hdrer/sensor_profile.h"
#include <cmath>

static bool near(float a, float b) { return std::abs(a - b) < 1e-6f; }

int main() {
    hdrer::RawSensorProfile profile;
    for (unsigned c = 0; c < 4; ++c) {
        profile.black_level[c] = 64.0f + float(c);
        profile.white_level[c] = 4095.0f;
    }
    profile.black_pattern_rows = 2;
    profile.black_pattern_columns = 2;
    profile.black_pattern = {0.0f, 1.0f, 2.0f, 3.0f};
    if (!profile.valid()) return 1;
    if (!near(profile.normalize(2080.0f, 0), 2016.0f / 4031.0f)) return 2;
    if (!near(profile.black_at(1, 1, 0), 67.0f)) return 3;
    if (!near(profile.normalize(2080.0f, 0, 1, 1), 2013.0f / 4028.0f)) return 4;
    float variance = 0.0f;
    if (profile.noise_variance(100.0f, 0, variance)) return 5;
    for (unsigned c = 0; c < 4; ++c) {
        profile.shot_noise_gain[c] = 0.02f;
        profile.read_noise_variance[c] = 4.0f;
    }
    profile.noise_calibrated = true;
    if (!profile.valid()) return 6;
    if (!profile.noise_variance(100.0f, 2, variance) || !near(variance, 6.0f)) return 7;
    if (profile.noise_variance(-1.0f, 2, variance)) return 8;
    if (profile.noise_variance(100.0f, 4, variance)) return 9;
    profile.white_level[1] = profile.black_level[1];
    if (profile.valid()) return 10;
    profile.white_level[1] = 4095.0f;
    profile.black_pattern.pop_back();
    if (profile.valid()) return 11;
    return 0;
}
