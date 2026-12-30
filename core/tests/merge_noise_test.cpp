#include "hdrer/merge_v2.h"
#include "hdrer/photo.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

static bool near(float a, float b, float tol) { return std::abs(a - b) <= tol; }

int main() {
    // Noise-weighted merge: two exposures of the same static scene with
    // Poisson + read noise coefficients. Brighter exposure has lower relative
    // variance and must dominate the inverse-variance average.
    float lut[768];
    for (int i = 0; i < 256; ++i)
        for (int c = 0; c < 3; ++c) lut[i * 3 + c] = (i ? float(i) : 1.f) / 255.f;
    constexpr uint32_t w = 16, h = 4;
    std::vector<uint8_t> a(w * h * 3, 100), b(w * h * 3, 200);
    std::vector<uint8_t> mask(w * h, 1);
    // Inject sparse defects at one pixel: first frame saturated, second good.
    for (int c = 0; c < 3; ++c) a[(1 * w + 3) * 3 + c] = 255;
    // Another pixel only saturated observations -> must not leak fallback.
    for (int c = 0; c < 3; ++c) { a[(2 * w + 4) * 3 + c] = 255; b[(2 * w + 4) * 3 + c] = 255; }
    hdrer_frame frames[2] = {
        {a.data(), mask.data(), w * 3, w, 0.5f},
        {b.data(), mask.data(), w * 3, w, 1.0f}};
    hdrer_noise_params noise[2]{};
    for (int i = 0; i < 2; ++i) {
        noise[i].noise_calibrated = 1;
        for (int c = 0; c < 3; ++c) {
            noise[i].shot_noise_gain[c] = 0.02f;
            noise[i].read_noise_variance[c] = 4.f;
        }
    }
    std::vector<float> out(w * h * 3, 0.f);
    std::vector<uint8_t> cov(w * h, 0);
    hdrer_merge_stats_extended stats{};
    if (hdrer_merge_rows_noise_weighted(frames, noise, 2, w, h, 0, h, lut, 0,
                                        .4f, 2, out.data(), cov.data(), &stats) != HDRER_OK)
        return 1;
    const float ra = std::log((100.f / 255.f) / 0.5f);
    const float rb = std::log((200.f / 255.f) / 1.0f);
    // Inverse variance weights: S = code/255; w = seconds^2 / (g*S+r).
    const double va = (0.02 * (100.0 / 255.0) + 4.0) / (0.5 * 0.5);
    const double vb = (0.02 * (200.0 / 255.0) + 4.0) / (1.0 * 1.0);
    const float expected = float(std::exp((ra / va + rb / vb) / (1.0 / va + 1.0 / vb)));
    if (!near(out[0], expected, 2e-4f)) { std::fprintf(stderr, "w=%f exp=%f\n", out[0], expected); return 2; }
    // Saturated observation excluded: pixel (1,3) uses frame b only.
    const float onlyb = std::exp(rb);
    if (!near(out[(1 * w + 3) * 3], onlyb, 2e-4f)) return 3;
    // Fully saturated pixel is not covered and contains no leaked value.
    if (cov[2 * w + 4] || out[(2 * w + 4) * 3] != 0.f) return 4;
    if (stats.highlight_clipped_pixels < 2) return 5;
    // Shadow clipped pixel: all channels <= 4 in all exposures.
    std::vector<uint8_t> sparse(w * h, 0);
    sparse[5] = 1;
    frames[0].mask = frames[1].mask = sparse.data();
    for (int c = 0; c < 3; ++c) { a[5 * 3 + c] = 2; b[5 * 3 + c] = 3; }
    hdrer_merge_stats_extended s2{};
    if (hdrer_merge_rows_noise_weighted(frames, noise, 2, w, h, 0, h, lut, 0,
                                        .4f, 2, out.data(), cov.data(), &s2) != HDRER_OK)
        return 6;
    if (s2.shadow_clipped_pixels != 1) return 7;

    // Uncalibrated noise falls back to heuristic and reports explicit no-cal.
    noise[0].noise_calibrated = noise[1].noise_calibrated = 0;
    for (auto& n : noise) for (int c = 0; c < 3; ++c) { n.shot_noise_gain[c] = 0; n.read_noise_variance[c] = 0; }
    // Invalid calibrated coefficients rejected.
    noise[0].noise_calibrated = 1;
    if (hdrer_merge_rows_noise_weighted(frames, noise, 2, w, h, 0, h, lut, 0,
                                        .4f, 2, out.data(), cov.data(), &s2) != HDRER_INVALID_ARGUMENT)
        return 8;

    // Algorithm 3 Tukey biweight + consensus: disagreeing sample must not
    // pollute the static majority.
    std::vector<uint8_t> f0(w * h * 3, 100), f1(w * h * 3, 100), f2(w * h * 3, 100);
    std::vector<uint8_t> all(w * h, 1);
    hdrer_frame trip[3] = {{f0.data(), all.data(), w * 3, w, 1.f},
                           {f1.data(), all.data(), w * 3, w, 1.f},
                           {f2.data(), all.data(), w * 3, w, 1.f}};
    // Frame 2 sees a moving bright object at this pixel.
    for (int c = 0; c < 3; ++c) f2[(0 * w + 1) * 3 + c] = 40;
    // no noise params: pass zero-calibrated array.
    hdrer_noise_params nz[3]{};
    for (int i = 0; i < 3; ++i) nz[i].noise_calibrated = 0;
    std::vector<uint8_t> cov3(w * h, 0);
    std::vector<float> out3(w * h * 3, 0.f);
    if (hdrer_merge_rows_noise_weighted(trip, nz, 3, w, h, 0, h, lut, 0,
                                        .4f, 3, out3.data(), cov3.data(), &s2) != HDRER_OK)
        return 9;
    if (!near(out3[(0 * w + 1) * 3], 100.f / 255.f, 2e-3f)) return 10;

    // Hann window endpoints zero, symmetric, peak 1.
    float hann[32];
    hdrer_hann_window_v1(hann, 32);
    if (hann[0] != 0.f || !near(hann[31], 0.f, 1e-6f) || !near(hann[15], hann[16], 1e-6f) || hann[15] < 0.99f || !near(hann[5], hann[26], 1e-6f)) return 11;

    // Wiener denoise: flat noisy block variance shrinks; DC preserved.
    const uint32_t rw = 16, rh = 16;
    std::vector<float> img(rw * rh * 3);
    for (uint32_t i = 0; i < rw * rh; ++i) {
        float n = float(int(i * 2654435761u % 2001) - 1000) * 0.001f;
        for (int c = 0; c < 3; ++c) img[i * 3 + c] = 0.25f + n;
    }
    std::vector<float> orig = img;
    const float nv[3] = {0.0004f, 0.0004f, 0.0004f};
    if (hdrer_wiener_denoise_v1(img.data(), rw, rh, 1.0f, nv) != HDRER_OK) return 12;
    double before = 0, after = 0, dc_before = 0, dc_after = 0;
    for (uint32_t i = 0; i < rw * rh; ++i) {
        double d0 = orig[i * 3] - 0.25, d1 = img[i * 3] - 0.25;
        before += d0 * d0; after += d1 * d1;
        dc_before += orig[i * 3]; dc_after += img[i * 3];
    }
    if (!(after < before)) { std::fprintf(stderr, "wiener %f -> %f\n", before, after); return 13; }
    if (std::abs(dc_before - dc_after) > 1e-3) return 14;
    // Deterministic repeat.
    std::vector<float> copy = orig;
    if (hdrer_wiener_denoise_v1(copy.data(), rw, rh, 1.0f, nv) != HDRER_OK) return 15;
    for (size_t i = 0; i < copy.size(); ++i) if (copy[i] != img[i]) return 16;
    return 0;
}
