#include "hdrer/sharpness.h"
#include <cmath>
#include <cstdio>
#include <vector>

static float score(const std::vector<float>& img, uint32_t w, uint32_t h) {
    float s = -1.f;
    if (hdrer_sharpness_score_v1(img.data(), w, h, size_t(w) * 3, nullptr, 0,
                                 0, 0, w, h, &s) != HDRER_OK)
        return -1.f;
    return s;
}

int main() {
    constexpr uint32_t w = 64, h = 64;
    std::vector<float> sharp(w * h * 3, 0.f), blurred(w * h * 3, 0.f),
        dark_noisy(w * h * 3, 0.f), flat_bad(w * h * 3, 0.f);
    // Sharp scene: vertical bars with some edges and texture every 2 px to
    // stress Bayer-parity safety.
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            float v = 0.35f + ((x / 4) % 2 ? 0.18f : 0.f) +
                      ((y / 6) % 2 ? 0.06f : 0.f);
            if (x % 4 >= 2) v += 0.08f;
            for (int c = 0; c < 3; ++c) sharp[(y * w + x) * 3 + c] = v;
        }
    }
    // Box-blurred version.
    for (uint32_t y = 0; y < h; ++y)
        for (uint32_t x = 0; x < w; ++x) {
            float acc[3] = {0, 0, 0};
            int n = 0;
            for (int dy = -2; dy <= 2; ++dy)
                for (int dx = -2; dx <= 2; ++dx) {
                    int xx = int(x) + dx, yy = int(y) + dy;
                    if (xx < 0 || yy < 0 || xx >= int(w) || yy >= int(h)) continue;
                    for (int c = 0; c < 3; ++c) acc[c] += sharp[(yy * w + xx) * 3 + c];
                    ++n;
                }
            for (int c = 0; c < 3; ++c) blurred[(y * w + x) * 3 + c] = acc[c] / n;
        }
    // Dark noisy frame: mean .01 with pseudo-random +-0.008 noise.
    for (uint32_t i = 0; i < w * h; ++i) {
        float u = float((i * 1103515245u + 12345u) >> 16) / 65535.f;
        float v = 0.01f + (u - 0.5f) * 0.016f;
        for (int c = 0; c < 3; ++c) dark_noisy[i * 3 + c] = std::max(0.f, v);
    }
    // Flat bright frame with single hot-pixel outlier: edge cap must keep
    // score low.
    for (size_t i = 0; i < flat_bad.size(); ++i) flat_bad[i] = 0.4f;
    for (int c = 0; c < 3; ++c) flat_bad[(32 * w + 32) * 3 + c] = 1.0f;
    for (int c = 0; c < 3; ++c) flat_bad[(32 * w + 30) * 3 + c] = 1.0f;

    const float s_sharp = score(sharp, w, h);
    const float s_blur = score(blurred, w, h);
    const float s_dark = score(dark_noisy, w, h);
    const float s_flat = score(flat_bad, w, h);
    if (!(s_sharp > s_blur * 2.f)) {
        std::fprintf(stderr, "sharp %f blur %f\n", s_sharp, s_blur);
        return 1;
    }
    if (!(s_sharp > s_dark)) {
        std::fprintf(stderr, "dark noisy won: %f > %f\n", s_dark, s_sharp);
        return 2;
    }
    if (!(s_sharp > s_flat * 3.f)) return 3;

    // Bayer phase invariance: shifting the whole scene by one pixel should
    // preserve same-parity gradient statistics (translation-invariant score).
    std::vector<float> shifted(w * h * 3, 0.f);
    for (uint32_t y = 1; y + 1 < h; ++y)
        for (uint32_t x = 1; x + 1 < w; ++x)
            for (int c = 0; c < 3; ++c)
                shifted[(y * w + x) * 3 + c] = sharp[((y - 1) * w + (x - 1)) * 3 + c];
    const float s_shift = score(shifted, w, h);
    // A 1-pixel phase shift must not collapse sharpness into blur-level
    // energy (same-parity comparisons stay on the Bayer lattice).
    if (!(s_shift > s_blur * 1.5f)) {
        std::fprintf(stderr, "shift %f vs %f blur %f\n", s_shift, s_sharp, s_blur);
        return 4;
    }
    // Saturated frame gets no sharpness credit.
    std::vector<float> saturated(w * h * 3, 1.0f);
    if (score(saturated, w, h) != 0.f) return 5;
    // Invalid buffers rejected.
    float s = 0.f;
    if (hdrer_sharpness_score_v1(sharp.data(), w, h, 3, nullptr, 0, 0, 0, w, h, &s) != HDRER_INVALID_ARGUMENT)
        return 6;
    if (hdrer_sharpness_score_v1(sharp.data(), w, h, size_t(w) * 3, nullptr, 0, 0, 0, w + 1, h, &s) != HDRER_INVALID_ARGUMENT)
        return 7;
    return 0;
}
