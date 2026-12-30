#include "hdrer/gyro.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

static const char* kSidecar = R"JSON({
  "schema": 2,
  "file": "frame-1.dng",
  "sensorTimestampNs": 1000000000,
  "rollingShutterSkewNs": 20000000,
  "gyro": {
    "available": true,
    "windowStartNs": 995000000,
    "windowEndNs": 1025000000,
    "samples": [
      [995000000, 0.0, 0.5, 0.0],
      [1000000000, 0.0, 0.5, 0.0],
      [1005000000, 0.0, 0.5, 0.0],
      [1010000000, 0.0, 0.5, 0.0],
      [1015000000, 0.0, 0.5, 0.0],
      [1020000000, 0.0, 0.5, 0.0],
      [1025000000, 0.0, 0.5, 0.0]
    ]
  }
})JSON";

int main() {
    hdrer_gyro_sidecar info{};
    hdrer_gyro_sample samples[16]{};
    if (hdrer_gyro_parse_sidecar_v1(kSidecar, std::strlen(kSidecar), &info, samples, 16) != HDRER_OK)
        return 1;
    if (info.schema_version != 2 || !info.available || !info.has_sensor_timestamp ||
        !info.has_rolling_shutter_skew || info.sample_count != 7 || info.samples_written != 7 ||
        info.rolling_shutter_skew_ns != 20000000 || info.sensor_timestamp_ns != 1000000000)
        return 2;
    // capacity smaller than sample count reports counts for two-pass retry.
    hdrer_gyro_sidecar small{};
    if (hdrer_gyro_parse_sidecar_v1(kSidecar, std::strlen(kSidecar), &small, samples, 2) !=
        HDRER_OK) return 3;
    if (small.sample_count != 7 || small.samples_written != 2) return 4;
    // Future schema explicitly unsupported; malformed rejected.
    const char* future = R"({"schema":3,"gyro":{"available":true,"samples":[]}})";
    if (hdrer_gyro_parse_sidecar_v1(future, std::strlen(future), &info, samples, 16) !=
        HDRER_UNSUPPORTED) return 5;
    const char* bad = R"({"schema":2,"gyro":)";
    if (hdrer_gyro_parse_sidecar_v1(bad, std::strlen(bad), &info, samples, 16) !=
        HDRER_INVALID_ARGUMENT) return 6;

    // Integration of constant 0.5 rad/s about Y over 10 ms = 0.005 rad.
    hdrer_gyro_parse_sidecar_v1(kSidecar, std::strlen(kSidecar), &info, samples, 16);
    double rot[3]{};
    if (hdrer_gyro_integrate_v1(samples, 7, 1000000000LL, 1010000000LL, 5000000, rot) != HDRER_OK)
        return 7;
    if (std::abs(rot[1] - 0.005) > 1e-9 || std::abs(rot[0]) > 1e-12) return 8;
    // Reversed interval negates; gap/coverage failure is explicit.
    double rev[3]{};
    if (hdrer_gyro_integrate_v1(samples, 7, 1010000000LL, 1000000000LL, 5000000, rev) != HDRER_OK)
        return 9;
    if (std::abs(rev[1] + 0.005) > 1e-9) return 10;
    if (hdrer_gyro_integrate_v1(samples, 7, 900000000LL, 1010000000LL, 5000000, rot) !=
        HDRER_INVALID_ARGUMENT) return 11;
    if (hdrer_gyro_integrate_v1(samples, 7, 1000000000LL, 1000000000LL, 5000000, rot) != HDRER_OK ||
        rot[0] != 0 || rot[1] != 0 || rot[2] != 0) return 12;

    // Prior homography: source frame mid-exposure 20 ms after reference gives
    // 0.01 rad yaw, mapping source to target in the opposite direction.
    hdrer_gyro_sidecar ref = info;
    hdrer_gyro_sidecar src = info;
    src.sensor_timestamp_ns = 1020000000LL; // mid at 1.03 s, 20 ms after ref mid 1.01 s
    // Need samples covering 1.03 s; extend sample series.
    std::vector<hdrer_gyro_sample> ext;
    for (int i = 0; i < 9; ++i) {
        hdrer_gyro_sample s{};
        s.timestamp_ns = 995000000LL + int64_t(i) * 5000000LL;
        s.angular_velocity_rad_s[0] = 0.f;
        s.angular_velocity_rad_s[1] = 0.5f;
        s.angular_velocity_rad_s[2] = 0.f;
        ext.push_back(s);
    }
    ref.samples_written = ext.size();
    src.samples_written = ext.size();
    double prior_rot[3]{}, prior_h[9]{};
    const double f = 100.0, W = 400.0, Hh = 300.0;
    if (hdrer_gyro_prior_v1(&ref, ext.data(), &src, ext.data(), f, uint32_t(W), uint32_t(Hh),
                            prior_rot, prior_h) != HDRER_OK) return 13;
    if (std::abs(prior_rot[1] - 0.01) > 1e-9) return 14;
    // Center maps to center for a pure rotation homography.
    const double cx = W * 0.5, cy = Hh * 0.5;
    const double pz = prior_h[6] * cx + prior_h[7] * cy + prior_h[8];
    const double px = (prior_h[0] * cx + prior_h[1] * cy + prior_h[2]) / pz;
    const double py = (prior_h[3] * cx + prior_h[4] * cy + prior_h[5]) / pz;
    // Source->target rotation is -0.01 rad yaw: a source point at the
    // image center maps to target x shifted by -f*tan(0.01) pixels.
    if (std::abs(px - (cx - f * std::tan(0.01))) > 1e-6 || std::abs(py - cy) > 1e-6) return 15;
    // Verify alignment: identical homography consistent, divergent rejected.
    int consistent = 0;
    double disc = 0;
    if (hdrer_gyro_verify_alignment_v1(prior_h, prior_h, uint32_t(W), uint32_t(Hh), 5.0,
                                       &consistent, &disc) != HDRER_OK || !consistent || disc > 1e-9)
        return 16;
    double shifted[9];
    std::memcpy(shifted, prior_h, sizeof(shifted));
    shifted[2] += 25.0; // 25 px translation divergence
    if (hdrer_gyro_verify_alignment_v1(prior_h, shifted, uint32_t(W), uint32_t(Hh), 5.0,
                                       &consistent, &disc) != HDRER_OK || consistent || disc < 24.0)
        return 17;

    // Rolling-shutter unwarp: simulate captured image from a static scene.
    const uint32_t width = 160, height = 80;
    std::vector<float> scene(size_t(width) * height * 3);
    auto hash = [](int x, int y) {
        uint32_t v = uint32_t(x * 7349 + y * 9151);
        v ^= v >> 13; v *= 0x5bd1e995u; v ^= v >> 15;
        return float(v & 255u) / 255.f;
    };
    for (uint32_t y = 0; y < height; ++y)
        for (uint32_t x = 0; x < width; ++x) {
            // Smoothly varying textured scene, deterministic.
            float v = 0.25f + 0.5f * std::sin(x * 0.11f) * std::cos(y * 0.13f) +
                      0.15f * std::sin((x + y) * 0.07f);
            v += 0.03f * (hash(int(x), int(y)) - 0.5f);
            for (int c = 0; c < 3; ++c) scene[(size_t(y) * width + x) * 3 + c] = v;
        }
    // Gyro with high yaw rate 4 rad/s and 20 ms skew over 160 px height.
    const double f_sim = 160.0;
    hdrer_gyro_sidecar sim = info;
    sim.sensor_timestamp_ns = 1000000000LL;
    sim.rolling_shutter_skew_ns = 20000000LL;
    std::vector<hdrer_gyro_sample> sim_samples;
    for (int i = 0; i < 20; ++i) {
        hdrer_gyro_sample s{};
        s.timestamp_ns = 990000000LL + int64_t(i) * 2000000LL;
        s.angular_velocity_rad_s[0] = 0.f;
        s.angular_velocity_rad_s[1] = 4.0f;
        s.angular_velocity_rad_s[2] = 0.f;
        sim_samples.push_back(s);
    }
    sim.samples_written = sim_samples.size();
    // Build captured image by inverse row warp (sample scene using H_row^-1).
    std::vector<uint8_t> captured(size_t(width) * height * 3), scene8(size_t(width) * height * 3);
    for (size_t i = 0; i < scene8.size(); ++i)
        scene8[i] = uint8_t(std::clamp(int(std::llround(scene[i] * 255.f)), 0, 255));
    auto sample_scene = [&](double sx, double sy, int c) -> double {
        sx = std::clamp(sx, 0.0, double(width) - 1.001);
        sy = std::clamp(sy, 0.0, double(height) - 1.001);
        int x0 = int(std::floor(sx)), y0 = int(std::floor(sy));
        double fx = sx - x0, fy = sy - y0;
        auto at = [&](int x, int y) {
            return double(scene8[(size_t(y) * width + x) * 3 + c]);
        };
        return (1 - fx) * (1 - fy) * at(x0, y0) + fx * (1 - fy) * at(x0 + 1, y0) +
               (1 - fx) * fy * at(x0, y0 + 1) + fx * fy * at(x0 + 1, y0 + 1);
    };
    // Captured pixel p_cap at row r has time t(r); p_cap = K R(t_mid->t(r)) K^-1 p_mid
    // => scene at p_mid = H_r^-1 * p_cap.
    auto yaw_h = [](double theta, double f, double cx, double cy, double H[9]) {
        const double c = std::cos(theta), s = std::sin(theta);
        // R_y(theta) = [[c,0,s],[0,1,0],[-s,0,c]]
        const double R0 = c, R1 = 0, R2 = s, R3 = 0, R4 = 1, R5 = 0,
                     R6 = -s, R7 = 0, R8 = c;
        const double h00 = R0 + (cx / f) * R6;
        const double h01 = R1 + (cx / f) * R7;
        const double h02 = f * R2 + cx * R8 - cx * h00 - cy * h01;
        const double h10 = R3 + (cy / f) * R6;
        const double h11 = R4 + (cy / f) * R7;
        const double h12 = f * R5 + cy * R8 - cx * h10 - cy * h11;
        H[0] = h00; H[1] = h01; H[2] = h02;
        H[3] = h10; H[4] = h11; H[5] = h12;
        H[6] = R6 / f; H[7] = R7 / f;
        H[8] = R8 - (cx * R6 + cy * R7) / f;
    };
    const double cx2 = width * 0.5, cy2 = height * 0.5;
    for (uint32_t y = 0; y < height; ++y) {
        double rvec[3]{};
        if (hdrer_gyro_row_rotation_v1(&sim, sim_samples.data(), y, height, 5000000, rvec) != HDRER_OK)
            return 18;
        double Hinv[9];
        yaw_h(-rvec[1], f_sim, cx2, cy2, Hinv);
        for (uint32_t x = 0; x < width; ++x) {
            double X = Hinv[0] * (x + .5) + Hinv[1] * (y + .5) + Hinv[2];
            double Y = Hinv[3] * (x + .5) + Hinv[4] * (y + .5) + Hinv[5];
            double Wd = Hinv[6] * (x + .5) + Hinv[7] * (y + .5) + Hinv[8];
            double mx = X / Wd - .5, my = Y / Wd - .5;
            for (int ch = 0; ch < 3; ++ch)
                captured[(size_t(y) * width + x) * 3 + ch] =
                    uint8_t(std::clamp(int(std::llround(sample_scene(mx, my, ch))), 0, 255));
        }
    }
    std::vector<uint8_t> unwarped(size_t(width) * height * 3), valid(size_t(width) * height, 0);
    size_t invalid_rows = 0;
    if (hdrer_gyro_unwarp_bgr_v1(captured.data(), width, height, size_t(width) * 3, &sim,
                                 sim_samples.data(), f_sim, unwarped.data(),
                                 size_t(width) * 3, valid.data(), width, &invalid_rows) != HDRER_OK)
        return 19;
    if (invalid_rows > height) return 20;
    double mse_before = 0, mse_after = 0;
    size_t count = 0;
    const uint32_t x0 = 30, x1 = width - 30, y0 = 10, y1 = height - 10;
    for (uint32_t y = y0; y < y1; ++y)
        for (uint32_t x = x0; x < x1; ++x) {
            if (!valid[size_t(y) * width + x]) return 21;
            for (int ch = 0; ch < 3; ++ch) {
                const size_t idx = (size_t(y) * width + x) * 3 + ch;
                double d0 = double(captured[idx]) - double(scene8[idx]);
                double d1 = double(unwarped[idx]) - double(scene8[idx]);
                mse_before += d0 * d0; mse_after += d1 * d1; ++count;
            }
        }
    mse_before /= double(count); mse_after /= double(count);
    if (!(mse_after < mse_before * 0.35)) {
        std::fprintf(stderr, "rolling shutter unwarp mse %f -> %f\n", mse_before, mse_after);
        return 22;
    }
    // Missing gyro sidecar: explicit invalid rows, copied image unchanged.
    hdrer_gyro_sidecar absent{};
    std::vector<uint8_t> same(size_t(width) * height * 3, 0);
    if (hdrer_gyro_unwarp_bgr_v1(captured.data(), width, height, size_t(width) * 3, &absent,
                                 sim_samples.data(), f_sim, same.data(), size_t(width) * 3,
                                 valid.data(), width, &invalid_rows) != HDRER_OK)
        return 23;
    if (invalid_rows != height || same != captured) return 24;
    return 0;
}
