#include "hdrer/codec.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

struct Buffer {
    std::vector<uint8_t> bytes;
    size_t pos = 0;
};
static size_t write_cb(void* ctx, const uint8_t* p, size_t n) {
    auto* b = static_cast<Buffer*>(ctx);
    b->bytes.insert(b->bytes.end(), p, p + n);
    return n;
}
static size_t read_cb(void* ctx, uint8_t* p, size_t n) {
    auto* b = static_cast<Buffer*>(ctx);
    if (b->pos + n > b->bytes.size()) n = b->bytes.size() - b->pos;
    std::memcpy(p, b->bytes.data() + b->pos, n);
    b->pos += n;
    return n;
}
static hdrer_status encode(const float* bgr, uint32_t w, uint32_t h,
                           const hdrer_rgbe_metadata* md, double scale,
                           Buffer& out, hdrer_rgbe_encode_report* report) {
    hdrer_rgbe_writer* writer = nullptr;
    hdrer_status st = hdrer_rgbe_writer_open_v2(write_cb, &out, w, h, md, scale,
                                               report, &writer);
    if (st != HDRER_OK) return st;
    st = hdrer_rgbe_write_row(writer, bgr, size_t(w) * 3);
    if (st == HDRER_OK) st = hdrer_rgbe_writer_finish(writer);
    hdrer_rgbe_writer_close(writer);
    return st;
}
int main() {
    constexpr uint32_t w = 8, h = 1;
    // Values near float max require a deterministic >1 exposure scale.
    std::vector<float> big(size_t(w) * h * 3);
    for (uint32_t x = 0; x < w; ++x) {
        big[x * 3] = 3.0e38f * (float(x + 1) / 8.f);
        big[x * 3 + 1] = 2.0e38f * (float(x + 1) / 8.f);
        big[x * 3 + 2] = 1.0e38f * (float(x + 1) / 8.f);
    }
    hdrer_rgbe_metadata md{};
    md.exposure = 2.0;
    md.has_primaries = 1;
    for (int i = 0; i < 8; ++i) md.primaries[i] = float(0.1 + 0.05 * i);
    md.has_white_point = 1;
    md.white_point[0] = .3127f; md.white_point[1] = .3290f;
    Buffer out;
    hdrer_rgbe_encode_report rep{};
    { hdrer_status st = encode(big.data(), w, h, &md, 2.0, out, &rep); if (st != HDRER_OK) { std::fprintf(stderr, "encode big st=%d\n", int(st)); return 1; } }
    if (!rep.scaled || rep.scale != 2.0) return 2;
    std::string header(out.bytes.begin(), out.bytes.end());
    if (header.find("EXPOSURE=2") == std::string::npos ||
        header.find("PRIMARIES=") == std::string::npos ||
        header.find("WHITE-POINT=0.3127 0.329") == std::string::npos) return 3;
    Buffer input{out.bytes, 0};
    hdrer_rgbe_reader* reader = nullptr;
    uint32_t rw = 0, rh = 0;
    if (hdrer_rgbe_reader_open(read_cb, &input, &reader, &rw, &rh) != HDRER_OK) return 4;
    if (rw != w || rh != h) return 5;
    hdrer_rgbe_metadata parsed{};
    if (hdrer_rgbe_reader_metadata(reader, &parsed) != HDRER_OK) return 6;
    if (std::fabs(parsed.exposure - 2.0) > 1e-12 || !parsed.has_primaries ||
        !parsed.has_white_point || std::fabs(parsed.primaries[0] - md.primaries[0]) > 1e-5 ||
        std::fabs(parsed.white_point[0] - md.white_point[0]) > 1e-5) return 7;
    std::vector<float> decoded(size_t(w) * 3, 0.f);
    if (hdrer_rgbe_read_row(reader, decoded.data(), decoded.size()) != HDRER_OK) return 8;
    hdrer_rgbe_reader_close(reader);
    for (size_t i = 0; i < decoded.size(); ++i) {
        if (!(big[i] > 0)) continue;
        const double rel = std::fabs(double(decoded[i]) - double(big[i])) / double(big[i]);
        if (rel > 0.02) {
            std::fprintf(stderr, "decode mismatch i=%zu got=%g want=%g rel=%g\n",
                         i, decoded[i], big[i], rel);
            return 9;
        }
    }
    // Tiny values use scale < 1 and remain recoverable (not flushed to zero).
    std::vector<float> tiny(size_t(w) * 3, 0.f);
    for (uint32_t x = 0; x < w; ++x) tiny[x * 3] = 1.0e-39f * float(x + 1);
    Buffer smallout;
    if (encode(tiny.data(), w, h, nullptr, 0.25, smallout, &rep) != HDRER_OK) return 10;
    if (!rep.scaled || rep.scale != 0.25) return 11;
    Buffer sm{smallout.bytes, 0};
    reader = nullptr;
    if (hdrer_rgbe_reader_open(read_cb, &sm, &reader, &rw, &rh) != HDRER_OK) return 12;
    if (hdrer_rgbe_reader_metadata(reader, &parsed) != HDRER_OK ||
        parsed.has_primaries || parsed.has_white_point ||
        std::fabs(parsed.exposure - 0.25) > 1e-12) return 13;
    std::fill(decoded.begin(), decoded.end(), 0.f);
    if (hdrer_rgbe_read_row(reader, decoded.data(), decoded.size()) != HDRER_OK) return 14;
    hdrer_rgbe_reader_close(reader);
    for (uint32_t x = 1; x < w; ++x) {
        const float got = decoded[x * 3];
        const float want = tiny[x * 3];
        if (!(got > 0) || std::fabs(double(got) - double(want)) / double(want) > 0.02)
            return 15;
    }
    // Out-of-range with scale 1 remains a hard error (no silent clipping).
    Buffer failout;
    if (encode(big.data(), w, h, nullptr, 1.0, failout, nullptr) != HDRER_NUMERIC_ERROR)
        return 16;
    // Malformed known metadata is rejected rather than guessed.
    std::string bad = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\nEXPOSURE=nan\n\n-Y 1 +X 8\n";
    Buffer badbuf{std::vector<uint8_t>(bad.begin(), bad.end()), 0};
    reader = nullptr;
    if (hdrer_rgbe_reader_open(read_cb, &badbuf, &reader, &rw, &rh) != HDRER_INVALID_ARGUMENT)
        return 17;
    std::printf("RGBE metadata/scaling test passed\n");
    return 0;
}
