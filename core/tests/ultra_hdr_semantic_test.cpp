#include "hdrer/ultra_hdr.h"
#include "hdrer/semantic.h"
#include "../src/camera_color.h"
#include "../src/display_color.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

static int failures = 0;
static void expect(bool ok, const char* what) {
    if (!ok) { std::fprintf(stderr, "FAIL: %s\n", what); ++failures; }
}
static bool near(double a, double b, double tol) { return std::abs(a - b) <= tol; }

int main() {
    // --- Ultra HDR gain map: ratio 4 (2 stops) at headroom 2 -> 255.
    constexpr uint32_t w = 8, h = 4;
    std::vector<float> master(size_t(w) * h * 3), sdr(size_t(w) * h * 3);
    std::vector<uint8_t> mask(size_t(w) * h, 1);
    for (size_t i = 0; i < size_t(w) * h; ++i) {
        master[i * 3] = master[i * 3 + 1] = master[i * 3 + 2] = 4.0f;
        sdr[i * 3] = sdr[i * 3 + 1] = sdr[i * 3 + 2] = 1.0f;
    }
    mask[0] = 0; // masked pixel must encode ratio 1 (0) and not count covered
    std::vector<uint8_t> gain(size_t(w) * h, 9);
    uint32_t gw = 0, gh = 0;
    hdrer_gainmap_report rep{};
    expect(hdrer_ultra_hdr_gainmap_v1(master.data(), size_t(w) * 3, sdr.data(),
           size_t(w) * 3, mask.data(), w, w, h, 2.0, 1, gain.data(), &gw, &gh,
           &rep) == HDRER_OK, "gainmap ok");
    expect(gw == w && gh == h, "gainmap dims full res");
    expect(rep.covered_pixels == size_t(w) * h - 1, "gainmap covered excludes mask");
    expect(rep.clamped_high_pixels == 0 && rep.clamped_low_pixels == 0, "gainmap no clamp at exactly 2 stops");
    expect(near(rep.max_ratio, 4.0, 1e-12), "gainmap max ratio");
    expect(gain[1] == 255, "ratio 4 at 2-stop headroom encodes 255");
    expect(gain[0] == 0, "masked pixel encodes ratio 1");
    // Reconstruction from the map recovers the master ratio within 1 step.
    const double rec = std::pow(2.0, double(gain[1]) / 255.0 * 2.0);
    expect(near(rec, 4.0, 0.03), "gainmap reconstruction");
    // Over-range ratio clamps AND is counted.
    for (auto& v : master) v = 64.0f;
    expect(hdrer_ultra_hdr_gainmap_v1(master.data(), size_t(w) * 3, sdr.data(),
           size_t(w) * 3, mask.data(), w, w, h, 2.0, 2, gain.data(), &gw, &gh,
           &rep) == HDRER_OK, "gainmap clamped ok");
    expect(gw == w / 2 && gh == h / 2, "gainmap downsampled dims");
    expect(rep.clamped_high_pixels > 0, "gainmap clamp counted");
    expect(gain[0] == 255, "clamped cell encodes 255");
    // Rejections.
    expect(hdrer_ultra_hdr_gainmap_v1(master.data(), size_t(w) * 3, sdr.data(),
           size_t(w) * 3, mask.data(), w, w, h, 0.0, 1, gain.data(), &gw, &gh,
           &rep) == HDRER_INVALID_ARGUMENT, "zero headroom rejected");
    expect(hdrer_ultra_hdr_gainmap_v1(nullptr, 0, sdr.data(), size_t(w) * 3,
           mask.data(), w, w, h, 2.0, 1, gain.data(), &gw, &gh,
           &rep) == HDRER_INVALID_ARGUMENT, "null master rejected");
    char xmp[1024];
    size_t written = 0;
    expect(hdrer_ultra_hdr_xmp_v1(xmp, sizeof(xmp), &written, 2.0, 4) == HDRER_OK,
           "xmp ok");
    expect(std::strstr(xmp, "gainMapMax") && std::strstr(xmp, "downsample"),
           "xmp carries metadata");
    expect(hdrer_ultra_hdr_xmp_v1(xmp, 8, &written, 2.0, 4) == HDRER_INVALID_ARGUMENT,
           "xmp small buffer rejected not truncated");

    // --- Semantic proxy rules on channel ratios.
    const float px[5][3] = {{0.2f, 0.3f, 0.5f},   // R dominant, B low -> skin
                            {0.5f, 0.3f, 0.2f},   // B dominant -> sky
                            {0.2f, 0.5f, 0.3f},   // G dominant -> foliage
                            {0.3f, 0.3f, 0.3f},   // neutral -> other
                            {-1.f, 0.f, 0.f}};    // invalid -> other
    uint8_t labels[5] = {9, 9, 9, 9, 9};
    expect(hdrer_semantic_proxy_v1(&px[0][0], 5, 1, labels) == HDRER_OK, "semantic ok");
    expect(labels[0] == HDRER_SEMANTIC_SKIN, "skin label");
    expect(labels[1] == HDRER_SEMANTIC_SKY, "sky label");
    expect(labels[2] == HDRER_SEMANTIC_FOLIAGE, "foliage label");
    expect(labels[3] == HDRER_SEMANTIC_OTHER && labels[4] == HDRER_SEMANTIC_OTHER,
           "neutral/invalid other");
    expect(hdrer_semantic_proxy_v1(nullptr, 5, 1, labels) == HDRER_INVALID_ARGUMENT,
           "semantic null rejected");

    // --- Camera color: CCT interpolation + white balance gains.
    using namespace hdrer::camera_color;
    expect(near(cct_from_xy({0.3127, 0.3290}), 6500.0, 600.0), "D65 CCT approx");
    const RGB lunch = kelvin_xy(6500.0);
    expect(near(lunch[0], 0.3127, 0.01) && near(lunch[1], 0.3290, 0.01),
           "6500K xy near D65");
    // sRGB XYZ matrix inverted is a valid ColorMatrix for D65 white.
    const auto xyz_srgb = hdrer::display::xyz(hdrer::display::spaces[0]);
    hdrer::camera_color::Profile prof;
    prof.color_matrix1 = hdrer::display::inverse(xyz_srgb);
    prof.has_matrix1 = true;
    prof.illuminant1_xy = {0.3127, 0.3290};
    // Second illuminant: same matrix scaled row-wise (distinct profile).
    prof.color_matrix2 = prof.color_matrix1;
    for (int i = 0; i < 3; ++i) prof.color_matrix2[i][0] *= 1.0 + 0.1 * i;
    prof.has_matrix2 = true;
    prof.illuminant2_xy = {0.4476, 0.4074}; // ~2856 K (A)
    RGB gains{};
    expect(white_balance_gains(prof, 6500.0, gains), "wb gains at D65");
    expect(near(gains[0], 1.0, 0.05) && near(gains[1], 1.0, 1e-9) && near(gains[2], 1.0, 0.08),
           "D65 gains near unity for sRGB-derived matrix");
    RGB warm{};
    expect(white_balance_gains(prof, 2856.0, warm), "wb gains at A");
    expect(warm[1] == 1.0 && warm[0] > 0 && warm[2] > 0, "A gains normalized to green");
    expect(!near(warm[0], gains[0], 0.02) || !near(warm[2], gains[2], 0.02),
           "gains actually interpolate with temperature");
    hdrer::camera_color::Profile empty;
    RGB none{};
    expect(!white_balance_gains(empty, 6500.0, none), "missing profile reported, not guessed");
    Mat cm;
    expect(xyz_to_camera_reference(prof, 6500.0, cm), "interpolated matrix at k1");
    expect(near(cm[0][0], prof.color_matrix1[0][0], 1e-9),
           "endpoint interpolation returns matrix1");

    if (failures) return 1;
    std::printf("ultra HDR / semantic / camera color test passed\n");
    return 0;
}
