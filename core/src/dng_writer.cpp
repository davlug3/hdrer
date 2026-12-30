#include "hdrer/dng.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <limits>
#include <string>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

namespace {

enum : uint16_t {
    T_BYTE = 1, T_ASCII = 2, T_SHORT = 3, T_LONG = 4,
    T_RATIONAL = 5, T_UNDEFINED = 7, T_SRATIONAL = 10, T_DOUBLE = 12
};

struct Entry {
    uint16_t tag, type;
    uint32_t count;
    std::vector<uint8_t> data;
    uint64_t offset = 0; // out-of-line offset when data.size() > 4
};

void append16(std::vector<uint8_t>& b, uint16_t v) {
    b.push_back(static_cast<uint8_t>(v));
    b.push_back(static_cast<uint8_t>(v >> 8));
}
void append32(std::vector<uint8_t>& b, uint32_t v) {
    for (int i = 0; i < 4; ++i) b.push_back(static_cast<uint8_t>(v >> (8 * i)));
}
void append64(std::vector<uint8_t>& b, uint64_t v) {
    for (int i = 0; i < 8; ++i) b.push_back(static_cast<uint8_t>(v >> (8 * i)));
}
void append_double(std::vector<uint8_t>& b, double v) {
    uint64_t bits = 0;
    std::memcpy(&bits, &v, sizeof(bits));
    append64(b, bits);
}
std::vector<uint8_t> u16(uint16_t v) { std::vector<uint8_t> b; append16(b, v); return b; }
std::vector<uint8_t> u32(uint32_t v) { std::vector<uint8_t> b; append32(b, v); return b; }
std::vector<uint8_t> ascii(const char* s, size_t max_len) {
    size_t n = 0;
    while (n < max_len && s[n] != '\0') ++n;
    std::vector<uint8_t> b(s, s + n);
    b.push_back(0);
    if (b.size() & 1) b.push_back(0);
    return b;
}
bool finite_pos(float v) { return std::isfinite(v) && v > 0.f; }
bool finite_nonneg(float v) { return std::isfinite(v) && v >= 0.f; }

std::vector<uint8_t> rational(float v, uint32_t den = 100000) {
    if (!finite_pos(v)) return {};
    double scaled = static_cast<double>(v) * den;
    if (scaled > static_cast<double>(std::numeric_limits<uint32_t>::max())) return {};
    uint32_t num = static_cast<uint32_t>(std::llround(scaled));
    std::vector<uint8_t> b;
    append32(b, num);
    append32(b, den);
    return b;
}
std::vector<uint8_t> srational(float v, uint32_t den = 100000) {
    if (!std::isfinite(v)) return {};
    double scaled = static_cast<double>(v) * den;
    if (std::abs(scaled) > static_cast<double>(std::numeric_limits<int32_t>::max())) return {};
    int32_t num = static_cast<int32_t>(std::llround(scaled));
    std::vector<uint8_t> b;
    append32(b, static_cast<uint32_t>(num));
    append32(b, den);
    return b;
}
void append_rational_array(std::vector<uint8_t>& out, const float* v, size_t n,
                           uint32_t den = 100000) {
    for (size_t i = 0; i < n; ++i) {
        auto part = rational(v[i], den);
        if (part.empty()) { out.clear(); return; }
        out.insert(out.end(), part.begin(), part.end());
    }
}
void append_srational_array(std::vector<uint8_t>& out, const float* v, size_t n,
                            uint32_t den = 100000) {
    for (size_t i = 0; i < n; ++i) {
        auto part = srational(v[i], den);
        if (part.empty()) { out.clear(); return; }
        out.insert(out.end(), part.begin(), part.end());
    }
}
bool nonzero(const float* v, size_t n) {
    for (size_t i = 0; i < n; ++i) if (v[i] != 0.f) return true;
    return false;
}
void add(std::vector<Entry>& entries, uint16_t tag, uint16_t type,
         uint32_t count, std::vector<uint8_t> data) {
    if (data.empty()) return;
    entries.push_back(Entry{tag, type, count, std::move(data), 0});
}
void add_matrix(std::vector<Entry>& entries, uint16_t tag, const float* m) {
    if (!nonzero(m, 9)) return;
    std::vector<uint8_t> data;
    append_srational_array(data, m, 9);
    if (!data.empty()) add(entries, tag, T_SRATIONAL, 9, std::move(data));
}
void finalize_entries(std::vector<Entry>& entries) {
    std::sort(entries.begin(), entries.end(),
              [](const Entry& a, const Entry& b) { return a.tag < b.tag; });
    for (auto& entry : entries) {
        size_t n = entry.type == T_BYTE || entry.type == T_ASCII || entry.type == T_UNDEFINED ? 1 :
                   entry.type == T_SHORT ? 2 :
                   entry.type == T_LONG ? 4 :
                   entry.type == T_DOUBLE ? 8 : 8;
        if (entry.count == 0) entry.count = static_cast<uint32_t>(entry.data.size() / n);
    }
}
uint64_t layout_entries(std::vector<Entry>& entries, uint64_t cursor) {
    cursor = (cursor + 1) & ~uint64_t{1};
    for (auto& entry : entries) {
        if (entry.data.size() > 4) {
            entry.offset = cursor;
            cursor += entry.data.size();
            cursor = (cursor + 1) & ~uint64_t{1};
        }
    }
    return cursor;
}
void set_data_le32(Entry& entry, uint32_t v) {
    entry.data.assign(4, 0);
    for (int i = 0; i < 4; ++i) entry.data[i] = static_cast<uint8_t>(v >> (8 * i));
}
bool write_ifd(FILE* out, const std::vector<Entry>& entries, uint32_t next_ifd) {
    auto put16 = [&](uint16_t v) {
        const uint8_t b[2] = {static_cast<uint8_t>(v),
                              static_cast<uint8_t>(v >> 8)};
        return std::fwrite(b, 1, 2, out) == 2;
    };
    auto put32 = [&](uint32_t v) {
        const uint8_t b[4] = {static_cast<uint8_t>(v),
                              static_cast<uint8_t>(v >> 8),
                              static_cast<uint8_t>(v >> 16),
                              static_cast<uint8_t>(v >> 24)};
        return std::fwrite(b, 1, 4, out) == 4;
    };
    if (!put16(static_cast<uint16_t>(entries.size()))) return false;
    for (const auto& entry : entries) {
        if (!put16(entry.tag) || !put16(entry.type) || !put32(entry.count))
            return false;
        if (entry.data.size() <= 4) {
            uint8_t inline_data[4] = {0, 0, 0, 0};
            std::memcpy(inline_data, entry.data.data(), entry.data.size());
            if (std::fwrite(inline_data, 1, 4, out) != 4) return false;
        } else {
            if (!put32(static_cast<uint32_t>(entry.offset))) return false;
        }
    }
    return put32(next_ifd);
}
bool write_payloads(FILE* out, const std::vector<Entry>& entries) {
    for (const auto& entry : entries) {
        if (entry.data.size() > 4) {
            if (std::fwrite(entry.data.data(), 1, entry.data.size(), out) != entry.data.size())
                return false;
            if (entry.data.size() & 1) {
                const uint8_t pad = 0;
                if (std::fwrite(&pad, 1, 1, out) != 1) return false;
            }
        }
    }
    return true;
}

} // namespace

namespace wire {

constexpr size_t kHeaderSize = 432;
constexpr uint32_t kMagic = 0x31474E44u; // "DNG1"

uint32_t rd32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}
uint64_t rd64(const uint8_t* p) {
    uint64_t v = 0;
    for (int i = 0; i < 8; ++i) v |= static_cast<uint64_t>(p[i]) << (8 * i);
    return v;
}
float rdf32(const uint8_t* p) {
    uint32_t bits = rd32(p);
    float v = 0.f;
    std::memcpy(&v, &bits, sizeof(v));
    return v;
}
double rdf64(const uint8_t* p) {
    uint64_t bits = rd64(p);
    double v = 0.0;
    std::memcpy(&v, &bits, sizeof(v));
    return v;
}
void read_f32_array(const uint8_t* p, float* out, size_t n) {
    for (size_t i = 0; i < n; ++i) out[i] = rdf32(p + 4 * i);
}
struct Span {
    const uint8_t* data = nullptr;
    size_t size = 0;
    bool valid = true;
};
Span read_span(const uint8_t* w, size_t wb, size_t off_field, size_t size_field) {
    const uint32_t off = rd32(w + off_field);
    const uint32_t size = rd32(w + size_field);
    if (size == 0) return {};
    if (off < kHeaderSize || static_cast<uint64_t>(off) + size > wb) return {nullptr, 0, false};
    return {w + off, size, true};
}
void copy_text(const Span& s, char* dst, size_t cap) {
    std::memset(dst, 0, cap);
    if (!s.data || cap == 0) return;
    const size_t n = std::min(s.size, cap - 1);
    std::memcpy(dst, s.data, n);
}

} // namespace wire

extern "C" int hdrer_dng_write_wire(const uint8_t* raw16, size_t raw_bytes,
                                    const uint8_t* w, size_t wb, const char* path) {
    if (!raw16 || !w || wb < wire::kHeaderSize || !path || !*path) return 1;
    if (wire::rd32(w + 0) != wire::kMagic || wire::rd32(w + 4) != 1) return 1;
    hdrer_dng_meta m{};
    m.width = wire::rd32(w + 8);
    m.height = wire::rd32(w + 12);
    m.active_top = wire::rd32(w + 16);
    m.active_left = wire::rd32(w + 20);
    m.active_bottom = wire::rd32(w + 24);
    m.active_right = wire::rd32(w + 28);
    m.orientation = static_cast<int32_t>(wire::rd32(w + 32));
    m.calibration_illuminant1 = static_cast<int32_t>(wire::rd32(w + 36));
    m.calibration_illuminant2 = static_cast<int32_t>(wire::rd32(w + 40));
    m.noise_profile_count = wire::rd32(w + 44);
    m.exposure_s = wire::rdf32(w + 48);
    m.iso = wire::rdf32(w + 52);
    m.aperture = wire::rdf32(w + 56);
    m.focal_length_mm = wire::rdf32(w + 60);
    m.baseline_exposure = wire::rdf32(w + 64);
    const wire::Span op2 = wire::read_span(w, wb, 68, 72);
    const wire::Span op3 = wire::read_span(w, wb, 76, 80);
    const wire::Span make = wire::read_span(w, wb, 84, 88);
    const wire::Span model = wire::read_span(w, wb, 92, 96);
    const wire::Span software = wire::read_span(w, wb, 100, 104);
    const wire::Span datetime = wire::read_span(w, wb, 108, 112);
    if (!op2.valid || !op3.valid || !make.valid || !model.valid ||
        !software.valid || !datetime.valid) return 1;
    for (int i = 0; i < 4; ++i) m.cfa[i] = w[116 + i];
    wire::read_f32_array(w + 120, m.black, 4);
    wire::read_f32_array(w + 136, m.white, 4);
    wire::read_f32_array(w + 152, m.color_matrix1, 9);
    wire::read_f32_array(w + 188, m.calibration1, 9);
    wire::read_f32_array(w + 224, m.forward_matrix1, 9);
    wire::read_f32_array(w + 260, m.color_matrix2, 9);
    wire::read_f32_array(w + 296, m.calibration2, 9);
    wire::read_f32_array(w + 332, m.forward_matrix2, 9);
    wire::read_f32_array(w + 368, m.as_shot_neutral, 3);
    for (int i = 0; i < 6; ++i) m.noise_profile[i] = wire::rdf64(w + 380 + 8 * i);
    wire::copy_text(make, m.make, sizeof(m.make));
    wire::copy_text(model, m.model, sizeof(m.model));
    wire::copy_text(software, m.software, sizeof(m.software));
    wire::copy_text(datetime, m.date_time, sizeof(m.date_time));
    m.opcode_list2 = op2.data;
    m.opcode_list2_size = op2.size;
    m.opcode_list3 = op3.data;
    m.opcode_list3_size = op3.size;
    return hdrer_dng_write(raw16, raw_bytes, &m, path);
}

extern "C" int hdrer_dng_write(const uint8_t* raw16, size_t raw_bytes,
                               const hdrer_dng_meta* m, const char* path) {
    if (!raw16 || !m || !path || !*path) return 1;
    if (m->width < 2 || m->height < 2 || m->width > 65535 || m->height > 65535) return 1;
    const uint64_t expected = static_cast<uint64_t>(m->width) * m->height * 2;
    if (raw_bytes != expected) return 1;
    for (int i = 0; i < 4; ++i) {
        if (!finite_nonneg(m->black[i]) || !finite_pos(m->white[i]) ||
            m->white[i] <= m->black[i]) return 3;
        if (std::abs(m->white[i] - m->white[0]) > 0.5f) return 4;
    }
    if (m->active_top >= m->height || m->active_left >= m->width ||
        m->active_bottom <= m->active_top || m->active_right <= m->active_left ||
        m->active_bottom > m->height || m->active_right > m->width) return 1;
    if (m->orientation < 1 || m->orientation > 8) return 1;
    if (std::lround(m->white[0]) < 1 || std::lround(m->white[0]) > 65535) return 3;
    for (int i = 0; i < 4; ++i)
        if (std::lround(m->black[i]) < 0 || std::lround(m->black[i]) >= std::lround(m->white[0]))
            return 3;
    if (raw_bytes > static_cast<uint64_t>(std::numeric_limits<uint32_t>::max())) return 1;
    if (m->noise_profile_count != 0 && m->noise_profile_count != 2 &&
        m->noise_profile_count != 6) return 1;
    for (uint32_t i = 0; i + 1 < m->noise_profile_count; i += 2) {
        if (!std::isfinite(m->noise_profile[i]) || m->noise_profile[i] <= 0.0 ||
            !std::isfinite(m->noise_profile[i + 1]) || m->noise_profile[i + 1] < 0.0)
            return 3;
    }
    if ((m->opcode_list2_size > 0 && !m->opcode_list2) ||
        (m->opcode_list3_size > 0 && !m->opcode_list3)) return 1;
    if (m->opcode_list2_size > std::numeric_limits<uint32_t>::max() ||
        m->opcode_list3_size > std::numeric_limits<uint32_t>::max()) return 1;

    std::vector<uint8_t> cfa;
    for (int i = 0; i < 4; ++i) {
        if (m->cfa[i] > 2) return 1;
        cfa.push_back(m->cfa[i]);
    }

    std::vector<Entry> e;
    add(e, 254, T_LONG, 1, u32(0));                       // NewSubfileType
    add(e, 256, T_LONG, 1, u32(m->width));                 // ImageWidth
    add(e, 257, T_LONG, 1, u32(m->height));                // ImageLength
    add(e, 258, T_SHORT, 1, u16(16));                      // BitsPerSample
    add(e, 259, T_SHORT, 1, u16(1));                       // Compression: none
    add(e, 262, T_SHORT, 1, u16(32803));                   // PhotometricInterpretation: CFA
    add(e, 271, T_ASCII, 0, ascii(m->make, sizeof(m->make)));       // Make
    add(e, 272, T_ASCII, 0, ascii(m->model, sizeof(m->model)));     // Model
    add(e, 274, T_SHORT, 1, u16(static_cast<uint16_t>(m->orientation)));
    add(e, 277, T_SHORT, 1, u16(1));                       // SamplesPerPixel
    add(e, 278, T_LONG, 1, u32(m->height));                // RowsPerStrip
    add(e, 279, T_LONG, 1, u32(static_cast<uint32_t>(raw_bytes))); // StripByteCounts
    add(e, 280, T_SHORT, 1, u16(0));                       // MinSampleValue
    add(e, 281, T_SHORT, 1, u16(65535));                   // MaxSampleValue
    add(e, 284, T_SHORT, 1, u16(1));                       // PlanarConfiguration
    add(e, 305, T_ASCII, 0, ascii(m->software, sizeof(m->software))); // Software
    if (m->date_time[0])
        add(e, 306, T_ASCII, 0, ascii(m->date_time, sizeof(m->date_time))); // DateTime
    add(e, 33421, T_SHORT, 2, [] { std::vector<uint8_t> b; append16(b, 2); append16(b, 2); return b; }());
    add(e, 33422, T_BYTE, 4, cfa);                         // CFAPattern
    if (finite_pos(m->exposure_s))
        add(e, 33434, T_RATIONAL, 1, rational(m->exposure_s, 1000000)); // ExposureTime
    if (finite_pos(m->aperture))
        add(e, 33437, T_RATIONAL, 1, rational(m->aperture, 100));       // FNumber
    if (finite_pos(m->iso))
        add(e, 34855, T_SHORT, 1, u16(static_cast<uint16_t>(
            std::lround(std::clamp(m->iso, 1.f, 65535.f)))));           // ISOSpeedRatings
    if (finite_pos(m->focal_length_mm))
        add(e, 37386, T_RATIONAL, 1, rational(m->focal_length_mm, 100)); // FocalLength
    add(e, 50706, T_BYTE, 4, std::vector<uint8_t>{1, 4, 0, 0});      // DNGVersion 1.4
    add(e, 50707, T_BYTE, 4, std::vector<uint8_t>{1, 1, 0, 0});      // DNGBackwardVersion 1.1
    add(e, 50708, T_ASCII, 0, ascii(m->model, sizeof(m->model)));   // UniqueCameraModel
    add(e, 50710, T_BYTE, 3, std::vector<uint8_t>{0, 1, 2}); // CFAPlaneColor RGB
    add(e, 50711, T_SHORT, 1, u16(1));                     // CFALayout rectangular
    // Per-CFA-plane black levels repeat with the 2x2 CFA pattern.
    add(e, 50713, T_SHORT, 2, [] { std::vector<uint8_t> b; append16(b, 2); append16(b, 2); return b; }());
    {
        std::vector<uint8_t> black;
        append_rational_array(black, m->black, 4, 1000);
        if (!black.empty()) add(e, 50714, T_RATIONAL, 4, std::move(black));
    }
    // DNG WhiteLevel is per sample plane; CFA has one sample per pixel.
    add(e, 50717, T_LONG, 1, u32(static_cast<uint32_t>(std::lround(m->white[0]))));
    {
        // Default crop covers the whole ActiveArea; origin is relative to it.
        add(e, 50719, T_LONG, 2, [] { std::vector<uint8_t> b; append32(b, 0); append32(b, 0); return b; }());
        std::vector<uint8_t> crop;
        append32(crop, m->active_right - m->active_left);
        append32(crop, m->active_bottom - m->active_top);
        add(e, 50720, T_LONG, 2, std::move(crop));         // DefaultCropSize
    }
    {
        // DNG stores XYZ -> reference camera in ColorMatrix1 and reference ->
        // device camera in CameraCalibration1; readers apply both. Do not
        // pre-compose or the calibration transform is applied twice.
        add_matrix(e, 50721, m->color_matrix1);            // ColorMatrix1
        add_matrix(e, 50722, m->color_matrix2);            // ColorMatrix2
        add_matrix(e, 50723, m->calibration1);             // CameraCalibration1
        add_matrix(e, 50724, m->calibration2);             // CameraCalibration2
        add_matrix(e, 50964, m->forward_matrix1);          // ForwardMatrix1
        add_matrix(e, 50965, m->forward_matrix2);          // ForwardMatrix2
    }
    if (nonzero(m->as_shot_neutral, 3)) {
        std::vector<uint8_t> neutral;
        append_rational_array(neutral, m->as_shot_neutral, 3);
        if (!neutral.empty()) add(e, 50728, T_RATIONAL, 3, std::move(neutral));
    }
    if (m->calibration_illuminant1 > 0)
        add(e, 50778, T_SHORT, 1, u16(static_cast<uint16_t>(m->calibration_illuminant1)));
    if (m->calibration_illuminant2 > 0)
        add(e, 50779, T_SHORT, 1, u16(static_cast<uint16_t>(m->calibration_illuminant2)));
    if (std::isfinite(m->baseline_exposure)) {
        auto be = srational(m->baseline_exposure, 100);
        if (!be.empty()) add(e, 50730, T_SRATIONAL, 1, std::move(be));
    }
    if (m->noise_profile_count) {
        std::vector<uint8_t> noise;
        for (uint32_t i = 0; i < m->noise_profile_count; ++i)
            append_double(noise, m->noise_profile[i]);
        add(e, 51041, T_DOUBLE, m->noise_profile_count, std::move(noise)); // NoiseProfile
    }
    if (m->opcode_list2_size) {
        add(e, 51009, T_UNDEFINED, static_cast<uint32_t>(m->opcode_list2_size),
            std::vector<uint8_t>(m->opcode_list2, m->opcode_list2 + m->opcode_list2_size));
    }
    if (m->opcode_list3_size) {
        add(e, 51022, T_UNDEFINED, static_cast<uint32_t>(m->opcode_list3_size),
            std::vector<uint8_t>(m->opcode_list3, m->opcode_list3 + m->opcode_list3_size));
    }
    {
        std::vector<uint8_t> area;
        append32(area, m->active_top);
        append32(area, m->active_left);
        append32(area, m->active_bottom);
        append32(area, m->active_right);
        add(e, 50829, T_LONG, 4, std::move(area));         // ActiveArea
    }
    // Offsets are filled in after layout. Keep placeholder entries present even
    // when the value is zero.
    add(e, 273, T_LONG, 1, u32(0));                        // StripOffsets
    add(e, 34665, T_LONG, 1, u32(0));                      // Exif IFD pointer

    // EXIF sub-IFD carries capture tags that DNG readers (including LibRaw)
    // only parse from the Exif IFD.
    std::vector<Entry> exif;
    if (finite_pos(m->iso))
        add(exif, 34855, T_SHORT, 1, u16(static_cast<uint16_t>(
            std::lround(std::clamp(m->iso, 1.f, 65535.f)))));
    add(exif, 36864, T_UNDEFINED, 4, std::vector<uint8_t>{'0', '2', '3', '2'});
    if (m->date_time[0])
        add(exif, 36867, T_ASCII, 0, ascii(m->date_time, sizeof(m->date_time)));

    finalize_entries(e);
    finalize_entries(exif);

    const uint64_t ifd0_off = 8;
    uint64_t cursor = ifd0_off + 2 + 12 * e.size() + 4;
    cursor = layout_entries(e, cursor);
    const uint64_t exif_off = cursor;
    cursor = layout_entries(exif, exif_off + 2 + 12 * exif.size() + 4);
    const uint64_t raw_offset = cursor;
    if (raw_offset + raw_bytes > static_cast<uint64_t>(std::numeric_limits<uint32_t>::max()))
        return 1;
    for (auto& entry : e) {
        if (entry.tag == 273) set_data_le32(entry, static_cast<uint32_t>(raw_offset));
        else if (entry.tag == 34665) set_data_le32(entry, static_cast<uint32_t>(exif_off));
    }

    // Exclusive create: never overwrite an existing original.
#ifdef _WIN32
    const int fd = _open(path, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
#else
    const int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
#endif
    if (fd < 0) return 2;
#ifdef _WIN32
    FILE* out = _fdopen(fd, "wb");
#else
    FILE* out = fdopen(fd, "wb");
#endif
    if (!out) {
#ifdef _WIN32
        _close(fd);
#else
        close(fd);
#endif
        std::remove(path);
        return 2;
    }
    auto fail_write = [&]() -> int {
        std::fclose(out);
        std::remove(path);
        return 2;
    };
    const uint8_t header[8] = {'I', 'I', 42, 0, 8, 0, 0, 0};
    if (std::fwrite(header, 1, 8, out) != 8) return fail_write();
    if (!write_ifd(out, e, 0)) return fail_write();
    if (!write_payloads(out, e)) return fail_write();
    if (!write_ifd(out, exif, 0)) return fail_write();
    if (!write_payloads(out, exif)) return fail_write();
    if (std::fwrite(raw16, 1, raw_bytes, out) != raw_bytes) return fail_write();
    if (std::fflush(out) != 0) return fail_write();
#ifndef _WIN32
    if (fsync(fileno(out)) != 0) return fail_write();
#endif
    if (std::fclose(out) != 0) {
        std::remove(path);
        return 2;
    }
    return 0;
}
