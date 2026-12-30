#include "hdrer/core.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>

// Synthetic golden regression: known scene-linear radiance -> encoded
// brackets (linear response, quantization only) -> merged master must
// recover the golden radiance at PSNR >= 42 dB with exact coverage masks,
// including >1.0 HDR headroom (no clipping to SDR range).
int main() {
    constexpr uint32_t w = 64, h = 64;
    std::vector<float> golden(size_t(w) * h * 3);
    float peak = 0.f;
    for (uint32_t y = 0; y < h; ++y)
        for (uint32_t x = 0; x < w; ++x)
            for (int c = 0; c < 3; ++c) {
                const double grad = double(x) / w * 1.5 + double(y) / h * 0.75;
                const double check = ((x / 8) + (y / 8)) % 2 ? 0.35 : 0.05;
                const double wave = 0.25 * std::sin(x * .3) * std::cos(y * .23 + c);
                float v = float(std::max(0.01, grad + check + wave + 0.4 * c));
                if (x > 40 && y > 40) v = 3.5f + 0.1f * c; // HDR highlight block
                golden[(size_t(y) * w + x) * 3 + c] = v;
                peak = std::max(peak, v);
            }
    const float exposures[3] = {0.125f, 1.0f, 8.0f};
    std::vector<std::vector<uint8_t>> codes(3, std::vector<uint8_t>(size_t(w) * h * 3));
    std::vector<uint8_t> mask(size_t(w) * h, 1);
    for (uint32_t y = 5; y < 13; ++y)          // fully masked block
        for (uint32_t x = 5; x < 13; ++x) mask[size_t(y) * w + x] = 0;
    for (int f = 0; f < 3; ++f)
        for (size_t i = 0; i < golden.size(); ++i) {
            const double v = std::clamp(double(golden[i]) * exposures[f], 0.0, 1.0);
            codes[f][i] = uint8_t(std::lround(v * 255.0));
        }
    float lut[768];
    for (int i = 0; i < 256; ++i)
        for (int c = 0; c < 3; ++c) lut[i * 3 + c] = float(i ? i : 1) / 255.f;
    hdrer_frame frames[3];
    for (int f = 0; f < 3; ++f)
        frames[f] = {codes[f].data(), mask.data(), size_t(w) * 3, w, exposures[f]};
    std::vector<float> out(golden.size(), 0.f);
    std::vector<uint8_t> cov(size_t(w) * h, 9);
    hdrer_merge_stats stats{};
    if (hdrer_merge_rows(frames, 3, w, h, 0, h, lut, 1, 0.4f, out.data(), cov.data(),
                         &stats) != HDRER_OK) {
        std::fprintf(stderr, "golden merge failed\n");
        return 1;
    }
    double mse = 0; uint64_t n = 0; uint64_t mask_errors = 0;
    for (uint32_t y = 0; y < h; ++y)
        for (uint32_t x = 0; x < w; ++x) {
            const size_t idx = size_t(y) * w + x;
            const bool masked_block = mask[idx] == 0;
            if (cov[idx] != (masked_block ? 0 : 1)) ++mask_errors;
            if (masked_block) continue;
            for (int c = 0; c < 3; ++c) {
                const double d = double(out[idx * 3 + c]) - golden[idx * 3 + c];
                mse += d * d; ++n;
            }
        }
    mse /= double(n);
    const double psnr = 20.0 * std::log10(double(peak)) - 10.0 * std::log10(mse);
    std::printf("golden PSNR %.2f dB (peak %.3f), mask errors %llu\n", psnr, peak,
                (unsigned long long)mask_errors);
    if (mask_errors) return 2;
    if (!(psnr >= 42.0)) return 3;
    // HDR headroom preserved: highlight block stays well above 1.0.
    const size_t hi = (size_t(50) * w + 50) * 3;
    if (!(out[hi] > 3.0 && std::abs(out[hi] - golden[hi]) / golden[hi] < 0.05)) return 4;
    return 0;
}
