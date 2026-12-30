#pragma once
// CCT-interpolated camera color matrices (DNG model), internal header.
// ColorMatrix1/2 map CIE XYZ (PCS, D50) -> camera reference space;
// CameraCalibration1/2 map camera reference -> native camera space;
// ForwardMatrix1/2 map camera reference -> CIE XYZ (PCS). Matrices are
// interpolated between the two calibration illuminants by inverse
// correlated color temperature. Missing/invalid profile data is reported
// by returning false; callers must fall back explicitly (e.g. to scalar
// gains) rather than treating an absent profile as calibrated.
#include "display_color.h"
#include <algorithm>
#include <array>
#include <cmath>

namespace hdrer::camera_color {
using hdrer::display::Mat;
using hdrer::display::RGB;

struct Profile {
    Mat color_matrix1{}, color_matrix2{};
    Mat calibration1{{{{1,0,0}},{{0,1,0}},{{0,0,1}}}};
    Mat calibration2{{{{1,0,0}},{{0,1,0}},{{0,0,1}}}};
    Mat forward1{}, forward2{};
    RGB illuminant1_xy{0, 0, 0}, illuminant2_xy{0, 0, 0};
    bool has_matrix1 = false, has_matrix2 = false;
    bool has_forward1 = false, has_forward2 = false;
    bool has_calibration1 = false, has_calibration2 = false;
};

inline bool finite_mat(const Mat& m) {
    for (const auto& row : m) for (double v : row) if (!std::isfinite(v)) return false;
    return true;
}
inline bool nonzero_mat(const Mat& m) {
    if (!finite_mat(m)) return false;
    double s = 0; for (const auto& row : m) for (double v : row) s += std::abs(v);
    return s > 1e-12;
}

// Planckian locus by inverse-temperature interpolation over a CIE table
// (standard tabulated values, xy accurate to ~0.002). kelvin_xy and
// cct_from_xy below are exact inverses on this locus by construction.
inline RGB kelvin_xy(double kelvin) {
    if (!std::isfinite(kelvin) || kelvin <= 0) return {0, 0, 0};
    static constexpr double table[][3] = {
        {1667, 0.5656, 0.4152}, {2000, 0.5267, 0.4133}, {2500, 0.4770, 0.4137},
        {2856, 0.4476, 0.4074}, {3000, 0.4369, 0.4041}, {3500, 0.4053, 0.3907},
        {4000, 0.3805, 0.3768}, {4500, 0.3611, 0.3636}, {5000, 0.3447, 0.3516},
        {5500, 0.3325, 0.3411}, {6000, 0.3221, 0.3318}, {6500, 0.3135, 0.3237},
        {7000, 0.3064, 0.3166}, {8000, 0.2952, 0.3048}, {10000, 0.2807, 0.2884},
        {15000, 0.2635, 0.2673}, {20000, 0.2560, 0.2570}, {25000, 0.2510, 0.2510},
    };
    const double T = std::clamp(kelvin, table[0][0], table[16][0] + 5000.0);
    if (T >= table[17][0]) return {table[17][1], table[17][2], table[17][1]};
    for (int i = 0; i + 1 < 18; ++i) {
        const double t0 = table[i][0], t1 = table[i + 1][0];
        if (T <= t1) {
            const double w = (1.0 / T - 1.0 / t0) / (1.0 / t1 - 1.0 / t0);
            const double x = table[i][1] * (1 - w) + table[i + 1][1] * w;
            const double y = table[i][2] * (1 - w) + table[i + 1][2] * w;
            return {x, y, x};
        }
    }
    return {0, 0, 0};
}

// CCT from CIE xy: nearest point on the tabulated locus (dense scan).
inline double cct_from_xy(RGB xy) {
    if (!std::isfinite(xy[0]) || !std::isfinite(xy[1]) || xy[1] <= 0) return 0.0;
    double best_k = 0, best_d = 1e30;
    for (int i = 0; i <= 800; ++i) {
        const double k = std::exp(std::log(1667.0) +
            (std::log(25000.0) - std::log(1667.0)) * i / 800.0);
        const RGB l = kelvin_xy(k);
        const double dx = l[0] - xy[0], dy = l[1] - xy[1];
        const double d = dx * dx + dy * dy;
        if (d < best_d) { best_d = d; best_k = k; }
    }
    return best_k;
}

// Weight of illuminant 2 for kelvin, interpolating in inverse temperature.
inline double bracket_weight(double kelvin, double k1, double k2) {
    if (!(kelvin > 0) || !(k1 > 0) || !(k2 > 0) || k1 == k2) return 0.0;
    const double w = (1.0 / kelvin - 1.0 / k1) / (1.0 / k2 - 1.0 / k1);
    return std::clamp(w, 0.0, 1.0);
}
inline Mat lerp_mat(const Mat& a, const Mat& b, double w) {
    Mat o{};
    for (int i = 0; i < 3; ++i) for (int j = 0; j < 3; ++j)
        o[i][j] = a[i][j] * (1.0 - w) + b[i][j] * w;
    return o;
}

// Interpolated XYZ(PCS) -> camera reference matrix at kelvin.
// Returns false when neither matrix exists or the chosen one is invalid.
inline bool xyz_to_camera_reference(const Profile& p, double kelvin, Mat& out) {
    const double k1 = cct_from_xy(p.illuminant1_xy);
    const double k2 = cct_from_xy(p.illuminant2_xy);
    if (p.has_matrix1 && p.has_matrix2 && k1 > 0 && k2 > 0 && k1 != k2 &&
        nonzero_mat(p.color_matrix1) && nonzero_mat(p.color_matrix2)) {
        out = lerp_mat(p.color_matrix1, p.color_matrix2, bracket_weight(kelvin, k1, k2));
        return finite_mat(out);
    }
    if (p.has_matrix1 && nonzero_mat(p.color_matrix1)) { out = p.color_matrix1; return true; }
    if (p.has_matrix2 && nonzero_mat(p.color_matrix2)) { out = p.color_matrix2; return true; }
    return false;
}

// Camera reference -> XYZ(PCS): interpolated ForwardMatrix when present,
// otherwise the inverse of the interpolated ColorMatrix.
inline bool camera_reference_to_xyz(const Profile& p, double kelvin, Mat& out) {
    const double k1 = cct_from_xy(p.illuminant1_xy);
    const double k2 = cct_from_xy(p.illuminant2_xy);
    const double w = bracket_weight(kelvin, k1, k2);
    if (p.has_forward1 && p.has_forward2 && k1 > 0 && k2 > 0 && k1 != k2 &&
        nonzero_mat(p.forward1) && nonzero_mat(p.forward2)) {
        out = lerp_mat(p.forward1, p.forward2, w);
        return finite_mat(out);
    }
    if (p.has_forward1 && nonzero_mat(p.forward1)) { out = p.forward1; return true; }
    if (p.has_forward2 && nonzero_mat(p.forward2)) { out = p.forward2; return true; }
    Mat cm;
    if (!xyz_to_camera_reference(p, kelvin, cm)) return false;
    try { out = hdrer::display::inverse(cm); } catch (...) { return false; }
    return finite_mat(out);
}

// White-balance gains (green normalized to 1) for native camera channels
// at kelvin: Gains = 1 / (interpolated ColorMatrix * white XYZ), with the
// white taken on the Planckian locus at kelvin. False when uncalibrated.
inline bool white_balance_gains(const Profile& p, double kelvin, RGB& gains) {
    Mat cm;
    if (!xyz_to_camera_reference(p, kelvin, cm)) return false;
    // White point: interpolate the calibration illuminant whites in xy by
    // the same inverse-temperature bracket (DNG model), so gains are unity
    // for a matrix derived from that illuminant. Fall back to the Planckian
    // locus only when no illuminant xy is recorded.
    RGB wxy = kelvin_xy(kelvin);
    const double k1 = cct_from_xy(p.illuminant1_xy);
    const double k2 = cct_from_xy(p.illuminant2_xy);
    const bool has1 = p.illuminant1_xy[1] > 0 && k1 > 0;
    const bool has2 = p.illuminant2_xy[1] > 0 && k2 > 0;
    if (has1 && has2 && k1 != k2) {
        const double w = bracket_weight(kelvin, k1, k2);
        wxy = {p.illuminant1_xy[0] * (1 - w) + p.illuminant2_xy[0] * w,
               p.illuminant1_xy[1] * (1 - w) + p.illuminant2_xy[1] * w, 0};
    } else if (has1) {
        wxy = p.illuminant1_xy;
    } else if (has2) {
        wxy = p.illuminant2_xy;
    }
    if (wxy[1] <= 0) return false;
    const RGB white = hdrer::display::xy(wxy[0], wxy[1]);
    const RGB cam = hdrer::display::mul(cm, white);
    for (double v : cam) if (!std::isfinite(v) || v <= 0) return false;
    gains = {1.0 / cam[0], 1.0 / cam[1], 1.0 / cam[2]};
    if (gains[1] <= 0) return false;
    for (double& v : gains) v /= gains[1];
    return true;
}
} // namespace hdrer::camera_color
