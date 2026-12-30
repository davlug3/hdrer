#include "hdrer/project.h"
#include <opencv2/imgcodecs.hpp>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <sstream>

#define CHECK(expr) do { if (!(expr)) { std::fprintf(stderr, "Failed: " #expr "\n"); return 1; } } while(false)

int main() {
    namespace fs = std::filesystem;
    const auto dir = fs::temp_directory_path() / "hdrer-heal-test";
    std::error_code ec;
    fs::remove_all(dir, ec);
    fs::create_directories(dir);
    cv::Mat img(32, 32, CV_8UC3, cv::Scalar(0, 0, 0));
    img(cv::Rect(0, 0, 16, 32)) = 255;
    const auto src = dir / "src.png", dst = dir / "out.png";
    CHECK(cv::imwrite(src.string(), img));
    std::ostringstream recipe;
    recipe << "input ";
    double v36[36] = {};
    v36[26] = 1; v36[27] = 1; v36[31] = 1; v36[32] = 1;
    for (double x : v36) recipe << x << " ";
    recipe << "| 6 0 0 0 0 0 0 0";
    for (int i = 0; i < 56; ++i)
        recipe << " " << (i == 1 || i == 2 ? 1. : i >= 18 && i < 38 ? ((i - 18) % 5) / 4. : 0.);
    recipe << " 0 0 0 0 0";
    recipe << " 11 0 0 0 0 0 0 0 0 0 0 0";
    recipe << " 14 1 0.75 0.5 0.1 0.25 0.5";
    CHECK(hdrer_editor_v1(src.c_str(), dst.c_str(), recipe.str().c_str(), 1, 0, 0) == HDRER_OK);
    const cv::Mat healed = cv::imread(dst.string(), cv::IMREAD_COLOR);
    CHECK(!healed.empty());
    CHECK(healed.at<cv::Vec3b>(16, 24)[0] > 200);
    CHECK(healed.at<cv::Vec3b>(2, 31)[0] < 10);
    fs::remove_all(dir, ec);
    std::printf("editor heal spot test passed\n");
    return 0;
}
