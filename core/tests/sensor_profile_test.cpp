#include "hdrer/sensor_profile.h"
#include <cassert>
#include <cmath>

int main() {
    hdrer::RawSensorProfile profile;
    for (unsigned c = 0; c < 4; ++c) {
        profile.black_level[c] = 64.0f + float(c);
        profile.white_level[c] = 4095.0f;
    }
    profile.black_pattern_rows = 2;
    profile.black_pattern_columns = 2;
    profile.black_pattern = {0.0f, 1.0f, 2.0f, 3.0f};
    assert(profile.valid());
    assert(std::abs(profile.normalize(2080.0f, 0) - (2016.0f / 4031.0f)) < 1e-6f);
    assert(std::abs(profile.black_at(1, 1, 0) - 68.0f) < 1e-6f);
    assert(std::abs(profile.normalize(2080.0f, 0, 1, 1) -
                    (2012.0f / 4027.0f)) < 1e-6f);
    float variance = 0.0f;
    assert(!profile.noise_variance(100.0f, 0, variance));
    for (unsigned c = 0; c < 4; ++c) {
        profile.shot_noise_gain[c] = 0.02f;
        profile.read_noise_variance[c] = 4.0f;
    }
    profile.noise_calibrated = true;
    assert(profile.valid());
    assert(profile.noise_variance(100.0f, 2, variance));
    assert(std::abs(variance - 6.0f) < 1e-6f);
    assert(!profile.noise_variance(-1.0f, 2, variance));
    assert(!profile.noise_variance(100.0f, 4, variance));
    profile.white_level[1] = profile.black_level[1];
    assert(!profile.valid());
    profile.white_level[1] = 4095.0f;
    profile.black_pattern.pop_back();
    assert(!profile.valid());
}
