#include "hdrer/photo.h"
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

static double project_x(const double H[9], double x, double y) {
    const double w = H[6] * x + H[7] * y + H[8];
    return (H[0] * x + H[1] * y + H[2]) / w;
}
static double project_y(const double H[9], double x, double y) {
    const double w = H[6] * x + H[7] * y + H[8];
    return (H[3] * x + H[4] * y + H[5]) / w;
}

int main() {
    constexpr uint32_t w = 640, h = 480;
    // Deterministic textured scene with distinctive corners and gradients.
    cv::Mat target(h, w, CV_8UC3, cv::Scalar(90, 100, 110));
    uint32_t state = 12345;
    for (int i = 0; i < 60; ++i) {
        state = state * 1664525u + 1013904223u;
        const int x = int(state % (w - 60));
        state = state * 1664525u + 1013904223u;
        const int y = int(state % (h - 60));
        state = state * 1664525u + 1013904223u;
        const int rw = 12 + int(state % 60), rh = 12 + int((state >> 12) % 60);
        const auto color = cv::Scalar(30 + (state & 127), 40 + ((state >> 8) & 127),
                                      50 + ((state >> 16) & 127));
        cv::rectangle(target, cv::Rect(x, y, rw, rh), color, cv::FILLED);
    }
    for (uint32_t y = 0; y < h; ++y) {
        auto* row = target.ptr<cv::Vec3b>(int(y));
        for (uint32_t x = 0; x < w; ++x) {
            state = state * 1664525u + 1013904223u;
            const double wave = 18.0 * std::sin(x * .11) * std::cos(y * .07);
            const int noise = int((state >> 24) & 31) - 16;
            for (int c = 0; c < 3; ++c)
                row[x][c] = cv::saturate_cast<uint8_t>(row[x][c] + wave + noise);
        }
    }
    cv::GaussianBlur(target, target, cv::Size(3, 3), .6);

    // Build gyro sidecars: ref at 1.0 s, source at 1.02 s, skew 10 ms,
    // constant yaw 1.5 rad/s => delta ~0.03 rad.
    std::vector<hdrer_gyro_sample> samples(30);
    for (int i = 0; i < 30; ++i) {
        samples[size_t(i)].timestamp_ns = 990000000LL + int64_t(i) * 2000000LL;
        samples[size_t(i)].angular_velocity_rad_s[0] = 0.f;
        samples[size_t(i)].angular_velocity_rad_s[1] = 1.5f;
        samples[size_t(i)].angular_velocity_rad_s[2] = 0.f;
    }
    auto make_sidecar = [&](int64_t ts) {
        hdrer_gyro_sidecar s{};
        s.schema_version = 2; s.available = 1; s.has_sensor_timestamp = 1;
        s.has_rolling_shutter_skew = 1; s.sensor_timestamp_ns = ts;
        s.rolling_shutter_skew_ns = 10000000;
        s.sample_count = samples.size(); s.samples_written = samples.size();
        return s;
    };
    hdrer_gyro_sidecar ref_sc = make_sidecar(1000000000LL);
    hdrer_gyro_sidecar src_sc = make_sidecar(1020000000LL);

    // Prior homography + warped source consistent with it.
    double rot[3]{}, prior[9]{};
    if (hdrer_gyro_prior_v1(&ref_sc, samples.data(), &src_sc, samples.data(),
                            double(std::max(w, h)), w, h, rot, prior) != HDRER_OK)
        return 1;
    // warpAffine warps content forward by its matrix, so synthesizing a
    // source whose source->target homography is `prior` requires warping
    // the target by the inverse homography.
    cv::Mat P(3, 3, CV_64F);
    for (int i = 0; i < 9; ++i) P.at<double>(i / 3, i % 3) = prior[i];
    cv::Mat Pinv;
    cv::invert(P, Pinv);
    cv::Mat M = Pinv.rowRange(0, 2).clone();
    cv::Mat source;
    cv::warpAffine(target, source, M, cv::Size(int(w), int(h)), cv::INTER_LINEAR,
                   cv::BORDER_REFLECT);
    // Compose in 3x3 to compare affine to homography approximately.
    double prior_affine[9] = {prior[0], prior[1], prior[2], prior[3], prior[4], prior[5], 0, 0, 1};

    double H[9]{};
    hdrer_registration_info info{};
    hdrer_registration_exposure se{1.0, 100.0}, te{1.0, 100.0};
    hdrer_registration_gyro_input sg{&src_sc, samples.data(), 0.0};
    hdrer_registration_gyro_input tg{&ref_sc, samples.data(), 0.0};
    hdrer_registration_gyro_report rep{};
    hdrer_status st = hdrer_register_pair_gyro_v1(source.data, w, h, size_t(w) * 3, &se,
                                    target.data, w, h, size_t(w) * 3, &te,
                                    &sg, &tg, H, &info, &rep);
    if (st != HDRER_OK) {
        std::fprintf(stderr, "consistent gyro registration failed st=%d avail=%d app=%d disc=%f rot=%f,%f,%f\n", int(st), rep.available, rep.applied, rep.prior_discrepancy_px, rep.rotation_rad[0], rep.rotation_rad[1], rep.rotation_rad[2]);
        return 2;
    }
    if (!rep.available || !rep.applied || !rep.focal_estimated || rep.divergent ||
        !rep.prior_verified) {
        std::fprintf(stderr, "gyro report avail=%d applied=%d est=%d verified=%d divergent=%d disc=%f\n",
                     rep.available, rep.applied, rep.focal_estimated, rep.prior_verified,
                     rep.divergent, rep.prior_discrepancy_px);
        return 3;
    }
    if (std::abs(project_x(prior_affine, 100, 100) - project_x(H, 100, 100)) > 4.0 ||
        std::abs(project_y(prior_affine, 100, 100) - project_y(H, 100, 100)) > 4.0)
        return 4;

    // Divergent gyro: image is a 24 px translation while gyro claims rotation.
    cv::Mat translated;
    cv::Mat Mt(2, 3, CV_64F);
    Mt.at<double>(0, 0) = 1; Mt.at<double>(0, 1) = 0; Mt.at<double>(0, 2) = 24;
    Mt.at<double>(1, 0) = 0; Mt.at<double>(1, 1) = 1; Mt.at<double>(1, 2) = 0;
    cv::warpAffine(target, translated, Mt, cv::Size(int(w), int(h)), cv::INTER_LINEAR,
                   cv::BORDER_REFLECT);
    // Divergent gyro: opposite yaw, so the prior rotation disagrees with
    // the pure translation in the image by roughly twice the rotation.
    std::vector<hdrer_gyro_sample> neg_samples = samples;
    for (auto& smp : neg_samples) smp.angular_velocity_rad_s[1] = -1.5f;
    hdrer_registration_gyro_input nsg{&src_sc, neg_samples.data(), 0.0};
    hdrer_registration_gyro_input ntg{&ref_sc, neg_samples.data(), 0.0};
    hdrer_registration_gyro_report rep2{};
    if (hdrer_register_pair_gyro_v1(translated.data, w, h, size_t(w) * 3, &se,
                                    target.data, w, h, size_t(w) * 3, &te,
                                    &nsg, &ntg, H, &info, &rep2) != HDRER_OK) {
        std::fprintf(stderr, "divergent gyro registration failed\n");
        return 5;
    }
    if (!rep2.divergent || rep2.prior_verified || rep2.prior_discrepancy_px < 10.0) {
        std::fprintf(stderr, "divergent gyro not flagged: verified=%d divergent=%d disc=%f\n",
                     rep2.prior_verified, rep2.divergent, rep2.prior_discrepancy_px);
        return 6;
    }
    // Image alignment is retained despite divergent gyro: source->target shift -24 px.
    const double sx = project_x(H, 200, 200), tx = project_x(prior_affine, 200, 200);
    (void)sx; (void)tx;
    if (std::abs((project_x(H, 320, 240) - 320) + 24.0) > 3.0) {
        std::fprintf(stderr, "image alignment not retained under divergent gyro: dx=%f\n",
                     project_x(H, 320, 240) - 320);
        return 7;
    }
    // No gyro sidecar: explicit unavailable, image registration still works.
    hdrer_registration_gyro_report rep3{};
    if (hdrer_register_pair_gyro_v1(translated.data, w, h, size_t(w) * 3, &se,
                                    target.data, w, h, size_t(w) * 3, &te,
                                    nullptr, nullptr, H, &info, &rep3) != HDRER_OK)
        return 8;
    if (rep3.available || rep3.prior_verified || rep3.divergent) return 9;
    return 0;
}
