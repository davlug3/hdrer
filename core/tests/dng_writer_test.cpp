#include "hdrer/dng.h"
#include <libraw/libraw.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

struct TiffValue {
    uint16_t type = 0;
    uint32_t count = 0;
    std::vector<uint8_t> bytes;
};

uint16_t u16(const uint8_t* p) {
    return static_cast<uint16_t>(p[0] | (p[1] << 8));
}
uint32_t u32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}

bool find_tag(const std::vector<uint8_t>& f, uint16_t want, TiffValue* out) {
    if (f.size() < 8 || f[0] != 'I' || f[1] != 'I' || u16(f.data() + 2) != 42) return false;
    const uint32_t ifd = u32(f.data() + 4);
    if (static_cast<size_t>(ifd) + 2 > f.size()) return false;
    const uint16_t n = u16(f.data() + ifd);
    for (uint16_t i = 0; i < n; ++i) {
        const size_t p = static_cast<size_t>(ifd) + 2 + 12 * i;
        if (p + 12 > f.size()) return false;
        if (u16(f.data() + p) != want) continue;
        const uint16_t type = u16(f.data() + p + 2);
        const uint32_t count = u32(f.data() + p + 4);
        const size_t unit = type == 1 || type == 2 || type == 7 ? 1 : type == 3 ? 2 :
                            type == 4 ? 4 : type == 5 || type == 10 || type == 12 ? 8 : 0;
        if (!unit) return false;
        // RATIONAL/SRATIONAL/DOUBLE are 8 bytes per value.
        const size_t width = (type == 5 || type == 10 || type == 12) ? 8 : unit;
        const size_t size = count * width;
        out->type = type;
        out->count = count;
        if (size <= 4) {
            out->bytes.assign(f.data() + p + 8, f.data() + p + 8 + size);
        } else {
            const uint32_t off = u32(f.data() + p + 8);
            if (static_cast<size_t>(off) + size > f.size()) return false;
            out->bytes.assign(f.data() + off, f.data() + off + size);
        }
        return true;
    }
    return false;
}

std::vector<uint8_t> read_file(const char* path) {
    std::vector<uint8_t> out;
    FILE* f = std::fopen(path, "rb");
    if (!f) return out;
    std::fseek(f, 0, SEEK_END);
    const long size = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    if (size > 0) {
        out.resize(static_cast<size_t>(size));
        if (std::fread(out.data(), 1, out.size(), f) != out.size()) out.clear();
    }
    std::fclose(f);
    return out;
}

bool expect_tag(const std::vector<uint8_t>& f, uint16_t tag, uint16_t type,
                uint32_t count, const std::vector<uint8_t>& want) {
    TiffValue v;
    if (!find_tag(f, tag, &v) || v.type != type || v.count != count || v.bytes != want) {
        std::fprintf(stderr, "Tag %u mismatch\n", tag);
        return false;
    }
    return true;
}

uint16_t short_val(const std::vector<uint8_t>& f, uint16_t tag) {
    TiffValue v;
    if (!find_tag(f, tag, &v) || v.type != 3 || v.count != 1 || v.bytes.size() < 2) return 0;
    return u16(v.bytes.data());
}

uint32_t long_val(const std::vector<uint8_t>& f, uint16_t tag) {
    TiffValue v;
    if (!find_tag(f, tag, &v) || v.type != 4 || v.count != 1 || v.bytes.size() < 4) return 0;
    return u32(v.bytes.data());
}

} // namespace

int main() {
    const uint32_t w = 64, h = 48;
    std::vector<uint8_t> raw(static_cast<size_t>(w) * h * 2);
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            const uint16_t v = static_cast<uint16_t>(512 + ((y * 37 + x * 13) % 4096));
            const size_t off = (static_cast<size_t>(y) * w + x) * 2;
            raw[off] = static_cast<uint8_t>(v);
            raw[off + 1] = static_cast<uint8_t>(v >> 8);
        }
    }
    hdrer_dng_meta m{};
    m.width = w; m.height = h;
    m.cfa[0] = 0; m.cfa[1] = 1; m.cfa[2] = 1; m.cfa[3] = 2; // RGGB
    m.active_top = 2; m.active_left = 2; m.active_bottom = h - 2; m.active_right = w - 2;
    m.black[0] = 128; m.black[1] = 128; m.black[2] = 132; m.black[3] = 130;
    for (int i = 0; i < 4; ++i) m.white[i] = 16383;
    m.color_matrix1[0] = 0.7f; m.color_matrix1[4] = 0.6f; m.color_matrix1[8] = 0.5f;
    m.calibration1[0] = 1.01f; m.calibration1[4] = 1.0f; m.calibration1[8] = 0.99f;
    m.forward_matrix1[0] = 1.2f; m.forward_matrix1[4] = 1.1f; m.forward_matrix1[8] = 1.0f;
    m.color_matrix2[0] = 0.5f; m.color_matrix2[4] = 0.4f; m.color_matrix2[8] = 0.3f;
    m.calibration2[0] = 1.02f; m.calibration2[4] = 1.0f; m.calibration2[8] = 0.98f;
    m.forward_matrix2[0] = 1.3f; m.forward_matrix2[4] = 1.2f; m.forward_matrix2[8] = 1.1f;
    m.as_shot_neutral[0] = 1.f; m.as_shot_neutral[1] = 1.f; m.as_shot_neutral[2] = 1.f;
    m.exposure_s = 1.f / 125.f; m.iso = 200; m.aperture = 1.8f; m.focal_length_mm = 26.f;
    m.orientation = 1; m.calibration_illuminant1 = 21; // D65
    m.calibration_illuminant2 = 17; // Standard Light A
    m.noise_profile_count = 6;
    const double np[6] = {1.5e-5, 2.0e-7, 1.4e-5, 1.9e-7, 1.6e-5, 2.1e-7};
    std::memcpy(m.noise_profile, np, sizeof(np));
    const uint8_t opcodes2[4] = {0, 0, 0, 0};
    m.opcode_list2 = opcodes2; m.opcode_list2_size = sizeof(opcodes2);
    std::strcpy(m.make, "HDRer"); std::strcpy(m.model, "Synthetic");
    std::strcpy(m.software, "dng_writer_test"); std::strcpy(m.date_time, "2026:12:30 00:00:00");

    const char* tmp = std::getenv("TMPDIR");
    const std::string path = std::string(tmp && *tmp ? tmp : ".") + "/hdrer_dng_writer_test.dng";
    std::remove(path.c_str());
    if (hdrer_dng_write(raw.data(), raw.size(), &m, path.c_str()) != 0) {
        std::fprintf(stderr, "DNG write failed\n");
        return 1;
    }
    if (hdrer_dng_write(raw.data(), raw.size(), &m, path.c_str()) == 0) {
        std::fprintf(stderr, "DNG writer overwrote an existing file\n");
        return 2;
    }
    if (std::remove(path.c_str()) != 0) {
        std::fprintf(stderr, "DNG file missing after write\n");
        return 1;
    }
    // Ambiguous per-channel WhiteLevel must be rejected rather than averaged.
    {
        hdrer_dng_meta bad = m;
        bad.white[1] = 16000;
        if (hdrer_dng_write(raw.data(), raw.size(), &bad, path.c_str()) != 4) {
            std::fprintf(stderr, "Mismatched per-channel WhiteLevel was not rejected\n");
            return 9;
        }
        bad = m;
        bad.noise_profile[0] = 0.0;
        if (hdrer_dng_write(raw.data(), raw.size(), &bad, path.c_str()) != 3) {
            std::fprintf(stderr, "Invalid NoiseProfile was not rejected\n");
            return 9;
        }
    }
    if (hdrer_dng_write(raw.data(), raw.size(), &m, path.c_str()) != 0) {
        std::fprintf(stderr, "Second DNG write failed\n");
        return 1;
    }

    const std::vector<uint8_t> file = read_file(path.c_str());
    if (file.empty()) {
        std::fprintf(stderr, "Could not read back DNG\n");
        return 2;
    }
    const std::vector<uint8_t> active = {2, 0, 0, 0, 2, 0, 0, 0, 46, 0, 0, 0, 62, 0, 0, 0};
    const std::vector<uint8_t> crop = {60, 0, 0, 0, 44, 0, 0, 0};
    const std::vector<uint8_t> repeat2x2 = {2, 0, 2, 0};
    const std::vector<uint8_t> cfa = {0, 1, 1, 2};
    {
        TiffValue strip, exif_ptr;
        if (!find_tag(file, 273, &strip) || strip.type != 4 || strip.count != 1 ||
            !find_tag(file, 34665, &exif_ptr) || exif_ptr.type != 4 || exif_ptr.count != 1)
            return 11;
        const uint32_t strip_off = u32(strip.bytes.data());
        const uint32_t exif_off = u32(exif_ptr.bytes.data());
        if (strip_off + raw.size() != file.size() || exif_off <= 8 || exif_off >= strip_off) {
            std::fprintf(stderr, "IFD/raw layout mismatch\n");
            return 11;
        }
    }
    if (!expect_tag(file, 50829, 4, 4, active) ||
        !expect_tag(file, 50720, 4, 2, crop) ||
        !expect_tag(file, 50713, 3, 2, repeat2x2) ||
        !expect_tag(file, 33421, 3, 2, repeat2x2) ||
        !expect_tag(file, 33422, 1, 4, cfa) ||
        !expect_tag(file, 50717, 4, 1, {0xff, 0x3f, 0, 0}) ||
        !expect_tag(file, 50778, 3, 1, {21, 0})) {
        return 12;
    }
    if (short_val(file, 34855) != 200 || short_val(file, 274) != 1 ||
        long_val(file, 256) != w || long_val(file, 257) != h ||
        short_val(file, 50778) != 21 || short_val(file, 50779) != 17) {
        std::fprintf(stderr, "Basic tag mismatch\n");
        return 13;
    }
    {
        TiffValue noise, op2;
        uint64_t bits0 = 0;
        std::memcpy(&bits0, m.noise_profile, sizeof(bits0));
        if (!find_tag(file, 51041, &noise) || noise.type != 12 || noise.count != 6 ||
            noise.bytes.size() != 48) {
            std::fprintf(stderr, "NoiseProfile tag mismatch\n");
            return 14;
        }
        double got0 = 0.0;
        uint64_t got_bits = 0;
        for (int i = 0; i < 8; ++i)
            got_bits |= static_cast<uint64_t>(noise.bytes[i]) << (8 * i);
        std::memcpy(&got0, &got_bits, sizeof(got0));
        if (got0 != m.noise_profile[0]) {
            std::fprintf(stderr, "NoiseProfile round-trip mismatch\n");
            return 14;
        }
        if (!find_tag(file, 51009, &op2) || op2.type != 7 || op2.count != 4 ||
            op2.bytes != std::vector<uint8_t>(opcodes2, opcodes2 + 4)) {
            std::fprintf(stderr, "OpcodeList2 tag mismatch\n");
            return 14;
        }
    }
    {
        TiffValue calm, colm;
        if (!find_tag(file, 50721, &colm) || !find_tag(file, 50723, &calm) ||
            colm.type != 10 || colm.count != 9 || calm.type != 10 || calm.count != 9)
            return 14;
        // ColorMatrix1 is stored directly (not pre-multiplied by calibration).
        const int32_t num = static_cast<int32_t>(u32(colm.bytes.data()));
        const uint32_t den = u32(colm.bytes.data() + 4);
        if (std::fabs(static_cast<double>(num) / den - 0.7) > 1e-3) {
            std::fprintf(stderr, "ColorMatrix1 was pre-composed or mis-encoded\n");
            return 15;
        }
    }

    LibRaw lr;
    int rc = lr.open_file(path.c_str());
    if (rc != LIBRAW_SUCCESS) {
        std::fprintf(stderr, "LibRaw open failed: %s\n", LibRaw::strerror(rc));
        return 3;
    }
    if (lr.imgdata.sizes.raw_width != w || lr.imgdata.sizes.raw_height != h ||
        lr.imgdata.sizes.width != w - 4 || lr.imgdata.sizes.height != h - 4 ||
        lr.imgdata.sizes.left_margin != 2 || lr.imgdata.sizes.top_margin != 2) {
        std::fprintf(stderr, "Unexpected dimensions raw=%ux%u active=%ux%u margins=%u,%u\n",
                     lr.imgdata.sizes.raw_width, lr.imgdata.sizes.raw_height,
                     lr.imgdata.sizes.width, lr.imgdata.sizes.height,
                     lr.imgdata.sizes.left_margin, lr.imgdata.sizes.top_margin);
        return 4;
    }
    rc = lr.unpack();
    if (rc != LIBRAW_SUCCESS) {
        std::fprintf(stderr, "LibRaw unpack failed: %s\n", LibRaw::strerror(rc));
        return 5;
    }
    const unsigned short* pixels = lr.imgdata.rawdata.raw_image;
    if (!pixels) { std::fprintf(stderr, "No raw image decoded\n"); return 6; }
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            const unsigned short got = pixels[static_cast<size_t>(y) * w + x];
            const size_t off = (static_cast<size_t>(y) * w + x) * 2;
            const unsigned short want = static_cast<unsigned short>(raw[off] | (raw[off + 1] << 8));
            if (got != want) {
                std::fprintf(stderr, "Pixel mismatch at %u,%u: %u != %u\n", x, y, got, want);
                return 7;
            }
        }
    }
    const auto& levels = lr.imgdata.color.dng_levels;
    if (levels.dng_whitelevel[0] != 16383) {
        std::fprintf(stderr, "WhiteLevel mismatch: %u\n", levels.dng_whitelevel[0]);
        return 8;
    }
    if (levels.dng_cblack[4] != 2 || levels.dng_cblack[5] != 2 ||
        levels.dng_cblack[6] != 128 || levels.dng_cblack[7] != 128 ||
        levels.dng_cblack[8] != 132 || levels.dng_cblack[9] != 130) {
        std::fprintf(stderr, "Per-channel BlackLevel mismatch\n");
        return 10;
    }
    if (std::fabs(lr.imgdata.other.shutter - 1.0 / 125.0) > 1e-5 ||
        std::fabs(lr.imgdata.other.aperture - 1.8) > 1e-3 ||
        std::fabs(lr.imgdata.other.focal_len - 26.0) > 1e-2 ||
        std::fabs(lr.imgdata.other.iso_speed - 200.0) > 0.5) {
        std::fprintf(stderr, "EXIF exposure metadata mismatch iso=%.1f\n",
                     lr.imgdata.other.iso_speed);
        return 16;
    }
    // Wire-format bridge must produce a byte-identical DNG and reject bad spans.
    {
        std::vector<uint8_t> wire(432, 0);
        auto w32 = [&](size_t off, uint32_t v) {
            for (int i = 0; i < 4; ++i) wire[off + i] = static_cast<uint8_t>(v >> (8 * i));
        };
        auto wf = [&](size_t off, float v) {
            uint32_t bits = 0;
            std::memcpy(&bits, &v, 4);
            w32(off, bits);
        };
        auto wd = [&](size_t off, double v) {
            uint64_t bits = 0;
            std::memcpy(&bits, &v, 8);
            for (int i = 0; i < 8; ++i) wire[off + i] = static_cast<uint8_t>(bits >> (8 * i));
        };
        auto append = [&](const void* p, size_t n) -> uint32_t {
            const uint32_t off = static_cast<uint32_t>(wire.size());
            const auto* b = static_cast<const uint8_t*>(p);
            wire.insert(wire.end(), b, b + n);
            return off;
        };
        w32(0, 0x31474E44u); w32(4, 1);
        w32(8, w); w32(12, h);
        w32(16, m.active_top); w32(20, m.active_left);
        w32(24, m.active_bottom); w32(28, m.active_right);
        w32(32, m.orientation);
        w32(36, m.calibration_illuminant1); w32(40, m.calibration_illuminant2);
        w32(44, m.noise_profile_count);
        wf(48, m.exposure_s); wf(52, m.iso); wf(56, m.aperture);
        wf(60, m.focal_length_mm); wf(64, m.baseline_exposure);
        const uint32_t op2_off = append(m.opcode_list2, m.opcode_list2_size);
        w32(68, op2_off); w32(72, static_cast<uint32_t>(m.opcode_list2_size));
        w32(76, 0); w32(80, 0);
        auto set_str = [&](size_t off_field, const char* s) {
            const uint32_t off = append(s, std::strlen(s));
            w32(off_field, off); w32(off_field + 4, static_cast<uint32_t>(std::strlen(s)));
        };
        set_str(84, m.make); set_str(92, m.model);
        set_str(100, m.software); set_str(108, m.date_time);
        for (int i = 0; i < 4; ++i) wire[116 + i] = m.cfa[i];
        for (int i = 0; i < 4; ++i) wf(120 + 4 * i, m.black[i]);
        for (int i = 0; i < 4; ++i) wf(136 + 4 * i, m.white[i]);
        auto wmat = [&](size_t off, const float* mat) {
            for (int i = 0; i < 9; ++i) wf(off + 4 * i, mat[i]);
        };
        wmat(152, m.color_matrix1); wmat(188, m.calibration1); wmat(224, m.forward_matrix1);
        wmat(260, m.color_matrix2); wmat(296, m.calibration2); wmat(332, m.forward_matrix2);
        for (int i = 0; i < 3; ++i) wf(368 + 4 * i, m.as_shot_neutral[i]);
        for (int i = 0; i < 6; ++i) wd(380 + 8 * i, m.noise_profile[i]);
        const std::string wire_path = path + ".wire";
        std::remove(wire_path.c_str());
        if (hdrer_dng_write_wire(raw.data(), raw.size(), wire.data(), wire.size(),
                                 wire_path.c_str()) != 0) {
            std::fprintf(stderr, "Wire DNG write failed\n");
            return 17;
        }
        const std::vector<uint8_t> wire_file = read_file(wire_path.c_str());
        if (wire_file != file) {
            std::fprintf(stderr, "Wire DNG differs from direct DNG\n");
            return 17;
        }
        std::remove(wire_path.c_str());
        wire[0] = 0;
        if (hdrer_dng_write_wire(raw.data(), raw.size(), wire.data(), wire.size(),
                                 wire_path.c_str()) != 1) {
            std::fprintf(stderr, "Bad wire magic was accepted\n");
            return 18;
        }
        wire[0] = 'D';
        w32(84, static_cast<uint32_t>(wire.size())); // string starts past end
        if (hdrer_dng_write_wire(raw.data(), raw.size(), wire.data(), wire.size(),
                                 wire_path.c_str()) != 1) {
            std::fprintf(stderr, "Out-of-range wire span was accepted\n");
            return 18;
        }
    }
    std::remove(path.c_str());
    std::printf("DNG writer round-trip: exact %ux%u raw16, black/white/matrices/crop, no overwrite\n", w, h);
    return 0;
}
