#include "grade.h"
#include <cmath>
#include <iostream>
#include <random>
#include <vector>

int main() {
    using RGB = hdrer::Grade::RGB;
    hdrer::Grade grade;
    grade.detail = true;
    grade.v[8] = -.05561;
    grade.v[9] = .34453;
    grade.v[10] = .85858;
    grade.v[11] = .89552;

    std::mt19937 rng(23);
    std::normal_distribution<double> noise(0, .012);
    std::vector<RGB> pixels(128 * 64);
    double before = 0, after = 0, left = 0, right = 0;

    for (int i = 0; i < 8192; ++i) {
        const double base = i % 128 < 64 ? .12 : .65;
        for (auto& channel : pixels[i]) channel = base + noise(rng);
    }

    for (int i = 0; i < 8192; ++i) {
        const int x = i % 128;
        const double reference = x < 64 ? .12 : .65;
        const auto output = grade.spatial(
            pixels[i], x, i / 128, 128, 64,
            [&](size_t index, RGB& neighbor) {
                neighbor = pixels.at(index);
                return true;
            });
        for (int channel = 0; channel < 3; ++channel) {
            before += std::pow(pixels[i][channel] - reference, 2);
            after += std::pow(output[channel] - reference, 2);
        }
        if (x == 63) left += output[0];
        if (x == 64) right += output[0];
    }

    const double error_ratio = after / before;
    const double edge_contrast = (right - left) / 64;
    std::cout << error_ratio << " " << edge_contrast << '\\n';
    if (!(error_ratio < .6 && edge_contrast > .49)) {
        std::cerr << "Grade noise regression failed\\n";
        return 1;
    }
    return 0;
}
