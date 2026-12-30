#include "hdrer/gyro.h"
#include <algorithm>
#include <array>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {
struct J {
    enum Type { Null, Bool, Number, String, Array, Object } type = Null;
    bool b = false;
    double num = 0.0;
    std::string str;
    std::vector<J> arr;
    std::vector<std::pair<std::string, J>> obj;
    const J* get(const char* key) const {
        if (type != Object) return nullptr;
        for (const auto& kv : obj) if (kv.first == key) return &kv.second;
        return nullptr;
    }
};

struct Parser {
    const char* s; size_t n; size_t i = 0; size_t nodes = 0; int depth = 0;
    void ws() { while (i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) ++i; }
    bool literal(const char* lit) {
        size_t len = std::strlen(lit);
        if (i + len > n || std::memcmp(s + i, lit, len) != 0) return false;
        i += len; return true;
    }
    bool str(std::string& out) {
        if (i >= n || s[i] != '"') return false;
        ++i; out.clear();
        while (i < n) {
            unsigned char c = static_cast<unsigned char>(s[i++]);
            if (c == '"') return true;
            if (c < 0x20) return false;
            if (c == '\\') {
                if (i >= n) return false;
                char e = s[i++];
                switch (e) {
                    case '"': case '\\': case '/': out.push_back(e); break;
                    case 'b': out.push_back('\b'); break;
                    case 'f': out.push_back('\f'); break;
                    case 'n': out.push_back('\n'); break;
                    case 'r': out.push_back('\r'); break;
                    case 't': out.push_back('\t'); break;
                    case 'u': {
                        if (i + 4 > n) return false;
                        unsigned v = 0;
                        for (int k = 0; k < 4; ++k) {
                            char h = s[i++];
                            v <<= 4;
                            if (h >= '0' && h <= '9') v |= unsigned(h - '0');
                            else if (h >= 'a' && h <= 'f') v |= unsigned(h - 'a' + 10);
                            else if (h >= 'A' && h <= 'F') v |= unsigned(h - 'A' + 10);
                            else return false;
                        }
                        if (v < 0x80) out.push_back(char(v));
                        else if (v < 0x800) {
                            out.push_back(char(0xC0 | (v >> 6)));
                            out.push_back(char(0x80 | (v & 0x3F)));
                        } else {
                            out.push_back(char(0xE0 | (v >> 12)));
                            out.push_back(char(0x80 | ((v >> 6) & 0x3F)));
                            out.push_back(char(0x80 | (v & 0x3F)));
                        }
                        break;
                    }
                    default: return false;
                }
            } else out.push_back(char(c));
        }
        return false;
    }
    bool value(J& out) {
        ws();
        if (++nodes > 200000 || ++depth > 32) return false;
        bool ok = false;
        if (i < n && s[i] == '{') {
            out.type = J::Object; ++i; ws();
            if (i < n && s[i] == '}') { ++i; ok = true; }
            else {
                for (;;) {
                    ws();
                    std::string key;
                    if (!str(key)) break;
                    ws(); if (i >= n || s[i] != ':') break; ++i;
                    J v;
                    if (!value(v)) break;
                    out.obj.emplace_back(std::move(key), std::move(v));
                    ws();
                    if (i < n && s[i] == ',') { ++i; continue; }
                    if (i < n && s[i] == '}') { ++i; ok = true; }
                    break;
                }
            }
        } else if (i < n && s[i] == '[') {
            out.type = J::Array; ++i; ws();
            if (i < n && s[i] == ']') { ++i; ok = true; }
            else {
                for (;;) {
                    J v;
                    if (!value(v)) break;
                    out.arr.push_back(std::move(v));
                    ws();
                    if (i < n && s[i] == ',') { ++i; continue; }
                    if (i < n && s[i] == ']') { ++i; ok = true; }
                    break;
                }
            }
        } else if (i < n && s[i] == '"') {
            out.type = J::String; ok = str(out.str);
        } else if (literal("true")) { out.type = J::Bool; out.b = true; ok = true; }
        else if (literal("false")) { out.type = J::Bool; out.b = false; ok = true; }
        else if (literal("null")) { out.type = J::Null; ok = true; }
        else if (i < n && (s[i] == '-' || (s[i] >= '0' && s[i] <= '9'))) {
            char* end = nullptr;
            errno = 0;
            double v = std::strtod(s + i, &end);
            if (end == s + i || errno == ERANGE || !std::isfinite(v)) return false;
            i = size_t(end - s);
            out.type = J::Number; out.num = v; ok = true;
        }
        --depth;
        return ok;
    }
};

bool number(const J* v, double& out) {
    if (!v || v->type != J::Number || !std::isfinite(v->num)) return false;
    out = v->num; return true;
}
bool integer64(const J* v, int64_t& out) {
    double d;
    if (!number(v, d) || d < -9.2e18 || d > 9.2e18 || std::floor(d) != d) return false;
    out = int64_t(d); return true;
}

bool integrate(const hdrer_gyro_sample* samples, size_t count, int64_t t0,
               int64_t t1, int64_t max_gap, double out[3]) {
    if (!samples || count < 2 || !out || max_gap <= 0) return false;
    for (size_t i = 0; i < count; ++i) {
        if (!std::isfinite(samples[i].angular_velocity_rad_s[0]) ||
            !std::isfinite(samples[i].angular_velocity_rad_s[1]) ||
            !std::isfinite(samples[i].angular_velocity_rad_s[2])) return false;
        if (i && samples[i].timestamp_ns <= samples[i - 1].timestamp_ns) return false;
    }
    if (t0 == t1) { out[0] = out[1] = out[2] = 0; return true; }
    const double sign = t1 > t0 ? 1.0 : -1.0;
    const int64_t a = std::min(t0, t1), b = std::max(t0, t1);
    if (a < samples[0].timestamp_ns || b > samples[count - 1].timestamp_ns) return false;
    size_t seg = 0;
    while (seg + 1 < count && samples[seg + 1].timestamp_ns <= a) ++seg;
    if (seg + 1 >= count) return false;
    if (samples[seg + 1].timestamp_ns - samples[seg].timestamp_ns > max_gap) return false;
    auto velocity_at = [&](int64_t t, double v[3]) -> bool {
        while (seg + 1 < count && samples[seg + 1].timestamp_ns <= t) ++seg;
        // If t is the final sample, use the last segment.
        size_t i = seg;
        if (i + 1 >= count) {
            if (t != samples[count - 1].timestamp_ns) return false;
            i = count - 2;
        }
        const auto& s0 = samples[i];
        const auto& s1 = samples[i + 1];
        if (t < s0.timestamp_ns || t > s1.timestamp_ns) return false;
        const int64_t span = s1.timestamp_ns - s0.timestamp_ns;
        if (span <= 0 || span > max_gap) return false;
        const double u = double(t - s0.timestamp_ns) / double(span);
        for (int k = 0; k < 3; ++k)
            v[k] = (1.0 - u) * double(s0.angular_velocity_rad_s[k]) +
                   u * double(s1.angular_velocity_rad_s[k]);
        return true;
    };
    double acc[3] = {0, 0, 0}, v0[3];
    int64_t t = a;
    if (!velocity_at(t, v0)) return false;
    while (t < b) {
        // segment index currently at or after t; determine next boundary
        while (seg + 1 < count && samples[seg + 1].timestamp_ns <= t) ++seg;
        if (seg + 1 >= count) return false;
        const int64_t seg_end = samples[seg + 1].timestamp_ns;
        const int64_t next = std::min(b, seg_end);
        if (next <= t) return false;
        const auto& s0 = samples[seg];
        const auto& s1 = samples[seg + 1];
        const int64_t span = s1.timestamp_ns - s0.timestamp_ns;
        if (span <= 0 || span > max_gap) return false;
        const double u = double(next - s0.timestamp_ns) / double(span);
        double v1[3];
        for (int k = 0; k < 3; ++k)
            v1[k] = (1.0 - u) * double(s0.angular_velocity_rad_s[k]) +
                    u * double(s1.angular_velocity_rad_s[k]);
        const double dt = double(next - t) * 1e-9;
        for (int k = 0; k < 3; ++k) acc[k] += 0.5 * (v0[k] + v1[k]) * dt;
        t = next;
        for (int k = 0; k < 3; ++k) v0[k] = v1[k];
    }
    for (int k = 0; k < 3; ++k) out[k] = sign * acc[k];
    return true;
}
void rodrigues(const double r[3], double R[9]) {
    const double theta = std::sqrt(r[0] * r[0] + r[1] * r[1] + r[2] * r[2]);
    if (theta < 1e-12) {
        R[0] = 1; R[1] = -r[2]; R[2] = r[1];
        R[3] = r[2]; R[4] = 1; R[5] = -r[0];
        R[6] = -r[1]; R[7] = r[0]; R[8] = 1;
        return;
    }
    const double x = r[0] / theta, y = r[1] / theta, z = r[2] / theta;
    const double c = std::cos(theta), s = std::sin(theta), C = 1 - c;
    R[0] = c + x * x * C; R[1] = x * y * C - z * s; R[2] = x * z * C + y * s;
    R[3] = y * x * C + z * s; R[4] = c + y * y * C; R[5] = y * z * C - x * s;
    R[6] = z * x * C - y * s; R[7] = z * y * C + x * s; R[8] = c + z * z * C;
}

void rotation_homography(const double r[3], double f, double cx, double cy, double H[9]) {
    double R[9];
    rodrigues(r, R);
    // K R K^-1 with K=[[f,0,cx],[0,f,cy],[0,0,1]]
    const double h00 = R[0] + (cx / f) * R[6];
    const double h01 = R[1] + (cx / f) * R[7];
    const double h02 = f * R[2] + cx * R[8] - cx * h00 - cy * h01;
    const double h10 = R[3] + (cy / f) * R[6];
    const double h11 = R[4] + (cy / f) * R[7];
    const double h12 = f * R[5] + cy * R[8] - cx * h10 - cy * h11;
    H[0] = h00; H[1] = h01; H[2] = h02;
    H[3] = h10; H[4] = h11; H[5] = h12;
    H[6] = R[6] / f; H[7] = R[7] / f;
    H[8] = R[8] - (cx * R[6] + cy * R[7]) / f;
}

bool sidecar_ready(const hdrer_gyro_sidecar* info) {
    return info && info->available && info->has_sensor_timestamp;
}
} // namespace

extern "C" hdrer_status hdrer_gyro_parse_sidecar_v1(const char* json, size_t length,
    hdrer_gyro_sidecar* info, hdrer_gyro_sample* samples, size_t capacity) {
    if (!json || !info || !length || length > 4u * 1024u * 1024u) return HDRER_INVALID_ARGUMENT;
    if (capacity && !samples) return HDRER_INVALID_ARGUMENT;
    try {
        J root;
        Parser p{json, length};
        if (!p.value(root) || root.type != J::Object) return HDRER_INVALID_ARGUMENT;
        p.ws();
        if (p.i != length) return HDRER_INVALID_ARGUMENT;
        double schema_d = 0;
        if (!number(root.get("schema"), schema_d) || schema_d != std::floor(schema_d))
            return HDRER_INVALID_ARGUMENT;
        if (schema_d < 1) return HDRER_INVALID_ARGUMENT;
        if (schema_d > 2) return HDRER_UNSUPPORTED;
        hdrer_gyro_sidecar out{};
        out.schema_version = uint32_t(schema_d);
        int64_t v = 0;
        if (integer64(root.get("sensorTimestampNs"), v)) {
            out.sensor_timestamp_ns = v; out.has_sensor_timestamp = 1;
        }
        if (integer64(root.get("rollingShutterSkewNs"), v)) {
            if (v < 0) return HDRER_INVALID_ARGUMENT;
            out.rolling_shutter_skew_ns = v; out.has_rolling_shutter_skew = 1;
        }
        const J* gyro = root.get("gyro");
        if (gyro && gyro->type == J::Object) {
            const J* avail = gyro->get("available");
            if (avail && avail->type == J::Bool) out.available = avail->b ? 1 : 0;
            if (integer64(gyro->get("windowStartNs"), v)) out.window_start_ns = v;
            if (integer64(gyro->get("windowEndNs"), v)) out.window_end_ns = v;
            const J* arr = gyro->get("samples");
            if (arr && arr->type == J::Array) {
                if (arr->arr.size() > 100000) return HDRER_INVALID_ARGUMENT;
                out.sample_count = arr->arr.size();
                size_t written = 0;
                for (const auto& item : arr->arr) {
                    if (item.type != J::Array || item.arr.size() != 4)
                        return HDRER_INVALID_ARGUMENT;
                    int64_t ts = 0;
                    if (!integer64(&item.arr[0], ts)) return HDRER_INVALID_ARGUMENT;
                    double vals[3];
                    for (int k = 0; k < 3; ++k)
                        if (!number(&item.arr[size_t(k) + 1], vals[k]))
                            return HDRER_INVALID_ARGUMENT;
                    if (written < capacity) {
                        hdrer_gyro_sample& dst = samples[written];
                        dst.timestamp_ns = ts;
                        for (int k = 0; k < 3; ++k)
                            dst.angular_velocity_rad_s[k] = float(vals[k]);
                        ++written;
                    }
                }
                out.samples_written = written;
            }
        }
        *info = out;
        return HDRER_OK;
    } catch (const std::bad_alloc&) { return HDRER_OUT_OF_MEMORY; }
    catch (...) { return HDRER_NUMERIC_ERROR; }
}

extern "C" hdrer_status hdrer_gyro_read_sidecar_v1(const char* path,
    hdrer_gyro_sidecar* info, hdrer_gyro_sample* samples, size_t capacity) {
    if (!path || !*path || !info) return HDRER_INVALID_ARGUMENT;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return HDRER_INVALID_ARGUMENT;
    struct stat st{};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
        st.st_size > 4 * 1024 * 1024) { close(fd); return HDRER_INVALID_ARGUMENT; }
    const size_t size = size_t(st.st_size);
    std::string text;
    try { text.resize(size); } catch (...) { close(fd); return HDRER_OUT_OF_MEMORY; }
    size_t got = 0;
    while (got < size) {
        ssize_t r = read(fd, text.data() + got, size - got);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) { close(fd); return HDRER_INVALID_ARGUMENT; }
        got += size_t(r);
    }
    close(fd);
    return hdrer_gyro_parse_sidecar_v1(text.data(), size, info, samples, capacity);
}

extern "C" hdrer_status hdrer_gyro_integrate_v1(const hdrer_gyro_sample* samples,
    size_t count, int64_t t0_ns, int64_t t1_ns, int64_t max_gap_ns,
    double rotation_rad[3]) {
    if (!samples || !rotation_rad || count < 2 || max_gap_ns <= 0)
        return HDRER_INVALID_ARGUMENT;
    if (!integrate(samples, count, t0_ns, t1_ns, max_gap_ns, rotation_rad))
        return HDRER_INVALID_ARGUMENT;
    for (int k = 0; k < 3; ++k)
        if (!std::isfinite(rotation_rad[k])) return HDRER_NUMERIC_ERROR;
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_gyro_row_rotation_v1(const hdrer_gyro_sidecar* info,
    const hdrer_gyro_sample* samples, uint32_t row, uint32_t height,
    int64_t max_gap_ns, double rotation_rad[3]) {
    if (!info || !samples || !rotation_rad || !height || row >= height ||
        max_gap_ns <= 0) return HDRER_INVALID_ARGUMENT;
    if (!sidecar_ready(info) || !info->has_rolling_shutter_skew)
        return HDRER_INVALID_ARGUMENT;
    const int64_t skew = info->rolling_shutter_skew_ns;
    const double frac = (double(row) + .5) / double(height);
    const int64_t t_row = info->sensor_timestamp_ns +
        int64_t(std::llround(double(skew) * frac));
    const int64_t t_mid = info->sensor_timestamp_ns + skew / 2;
    return hdrer_gyro_integrate_v1(samples, info->samples_written, t_mid, t_row,
                                   max_gap_ns, rotation_rad);
}

extern "C" hdrer_status hdrer_gyro_prior_v1(const hdrer_gyro_sidecar* reference,
    const hdrer_gyro_sample* reference_samples, const hdrer_gyro_sidecar* source,
    const hdrer_gyro_sample* source_samples, double focal_px, uint32_t width,
    uint32_t height, double rotation_rad[3], double source_to_target_homography[9]) {
    if (!reference || !source || !reference_samples || !source_samples ||
        !rotation_rad || !source_to_target_homography || !std::isfinite(focal_px) ||
        focal_px <= 0 || !width || !height) return HDRER_INVALID_ARGUMENT;
    if (!sidecar_ready(reference) || !sidecar_ready(source))
        return HDRER_INVALID_ARGUMENT;
    const int64_t r_mid = reference->sensor_timestamp_ns +
        (reference->has_rolling_shutter_skew ? reference->rolling_shutter_skew_ns / 2 : 0);
    const int64_t s_mid = source->sensor_timestamp_ns +
        (source->has_rolling_shutter_skew ? source->rolling_shutter_skew_ns / 2 : 0);
    double delta[3];
    int64_t max_gap = 50LL * 1000 * 1000; // 50 ms max sample gap
    hdrer_status st = hdrer_gyro_integrate_v1(source_samples, source->samples_written,
        r_mid, s_mid, max_gap, delta);
    if (st != HDRER_OK) return st;
    for (int k = 0; k < 3; ++k) rotation_rad[k] = delta[k];
    // H maps source pixel -> target pixel: rotation from target(mid) to
    // source(mid) is delta; inverse is -delta.
    double inv[3] = {-delta[0], -delta[1], -delta[2]};
    rotation_homography(inv, focal_px, width * 0.5, height * 0.5,
                        source_to_target_homography);
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_gyro_unwarp_bgr_v1(const uint8_t* src,
    uint32_t width, uint32_t height, size_t src_stride,
    const hdrer_gyro_sidecar* info, const hdrer_gyro_sample* samples,
    double focal_px, uint8_t* dst, size_t dst_stride, uint8_t* valid,
    size_t valid_stride, size_t* invalid_rows) {
    if (!src || !dst || !info || !samples || !width || !height ||
        !std::isfinite(focal_px) || focal_px <= 0 ||
        src_stride < size_t(width) * 3 || dst_stride < size_t(width) * 3 ||
        (valid && valid_stride < width)) return HDRER_INVALID_ARGUMENT;
    if (invalid_rows) *invalid_rows = 0;
    if (!sidecar_ready(info) || !info->has_rolling_shutter_skew) {
        // No usable gyro timing: report all rows unverifiable, keep image
        // untouched except copying so callers never get garbage.
        for (uint32_t y = 0; y < height; ++y) {
            std::memcpy(dst + size_t(y) * dst_stride, src + size_t(y) * src_stride,
                        size_t(width) * 3);
            if (valid) std::memset(valid + size_t(y) * valid_stride, 0, width);
        }
        if (invalid_rows) *invalid_rows = height;
        return HDRER_OK;
    }
    constexpr int64_t kMaxGap = 50LL * 1000 * 1000;
    // Precompute per-input-row rotation from midpoint to row time.
    std::vector<std::array<double, 3>> row_rot(size_t(height), {0.0, 0.0, 0.0});
    std::vector<uint8_t> row_ok(size_t(height), 0);
    for (uint32_t y = 0; y < height; ++y) {
        double r[3];
        if (hdrer_gyro_row_rotation_v1(info, samples, y, height, kMaxGap, r) == HDRER_OK) {
            row_rot[y] = {r[0], r[1], r[2]};
            row_ok[y] = 1;
        }
    }
    // Constant roll component at the image center: sample mid row.
    // Per-row vertical/horizontal shifts are evaluated through the 3x3
    // rotation homography at each candidate input row.
    const double cx = width * 0.5, cy = height * 0.5;
    for (uint32_t y = 0; y < height; ++y) {
        bool full_row = true;
        for (uint32_t x = 0; x < width; ++x) {
            // Solve for input pixel p_row such that H_row(p_row)(p_mid)=p_row.
            double in_x = double(x) + .5, in_y = double(y) + .5;
            bool ok = false;
            int used_row = -1;
            for (int iter = 0; iter < 3; ++iter) {
                int r = int(std::floor(in_y));
                if (r < 0) r = 0; if (r >= int(height)) r = int(height) - 1;
                if (!row_ok[size_t(r)]) { ok = false; used_row = r; break; }
                double H[9];
                rotation_homography(row_rot[size_t(r)].data(), focal_px, cx, cy, H);
                const double X = H[0] * (double(x) + .5) + H[1] * (double(y) + .5) + H[2];
                const double Y = H[3] * (double(x) + .5) + H[4] * (double(y) + .5) + H[5];
                const double W = H[6] * (double(x) + .5) + H[7] * (double(y) + .5) + H[8];
                if (!std::isfinite(W) || std::abs(W) < 1e-12) { ok = false; break; }
                in_x = X / W; in_y = Y / W;
                used_row = r;
                if (in_y < 0 || in_y >= height || in_x < 0 || in_x >= width) {
                    ok = false; break;
                }
                ok = row_ok[size_t(int(std::floor(in_y)))] != 0;
            }
            if (ok && used_row >= 0 && row_ok[size_t(used_row)])
                ok = row_ok[size_t(int(std::floor(in_y)))] != 0;
            uint8_t* out = dst + size_t(y) * dst_stride + size_t(x) * 3;
            uint8_t* vout = valid ? valid + size_t(y) * valid_stride + x : nullptr;
            if (!ok) {
                out[0] = out[1] = out[2] = 0;
                if (vout) *vout = 0;
                full_row = false;
                continue;
            }
            const double sx = in_x - .5, sy = in_y - .5;
            const int x0 = int(std::floor(sx)), y0 = int(std::floor(sy));
            if (x0 < 0 || y0 < 0 || x0 + 1 >= int(width) || y0 + 1 >= int(height)) {
                if (sx >= -1e-9 && sy >= -1e-9 && sx <= width - 1 + 1e-9 &&
                    sy <= height - 1 + 1e-9) {
                    const int ix = std::clamp(int(std::llround(sx)), 0, int(width) - 1);
                    const int iy = std::clamp(int(std::llround(sy)), 0, int(height) - 1);
                    const uint8_t* p = src + size_t(iy) * src_stride + size_t(ix) * 3;
                    out[0] = p[0]; out[1] = p[1]; out[2] = p[2];
                    if (vout) *vout = 1;
                    continue;
                }
                out[0] = out[1] = out[2] = 0;
                if (vout) *vout = 0;
                full_row = false;
                continue;
            }
            const double fx = sx - x0, fy = sy - y0;
            const uint8_t* p00 = src + size_t(y0) * src_stride + size_t(x0) * 3;
            const uint8_t* p10 = p00 + 3;
            const uint8_t* p01 = p00 + src_stride;
            const uint8_t* p11 = p01 + 3;
            for (int c = 0; c < 3; ++c) {
                const double top = (1 - fx) * p00[c] + fx * p10[c];
                const double bot = (1 - fx) * p01[c] + fx * p11[c];
                out[c] = uint8_t(std::clamp(int(std::llround((1 - fy) * top + fy * bot)), 0, 255));
            }
            if (vout) *vout = 1;
        }
        if (!full_row && invalid_rows) ++*invalid_rows;
    }
    return HDRER_OK;
}


extern "C" hdrer_status hdrer_gyro_verify_alignment_v1(
    const double prior_source_to_target[9],
    const double image_source_to_target[9], uint32_t source_width,
    uint32_t source_height, double max_discrepancy_px, int* consistent,
    double* discrepancy_px) {
    if (!prior_source_to_target || !image_source_to_target || !consistent ||
        !discrepancy_px || !source_width || !source_height ||
        !std::isfinite(max_discrepancy_px) || max_discrepancy_px < 0)
        return HDRER_INVALID_ARGUMENT;
    for (int k = 0; k < 9; ++k)
        if (!std::isfinite(prior_source_to_target[k]) ||
            !std::isfinite(image_source_to_target[k]))
            return HDRER_INVALID_ARGUMENT;
    const double pts[5][2] = {
        {source_width * 0.5, source_height * 0.5},
        {0, 0}, {double(source_width), 0},
        {0, double(source_height)}, {double(source_width), double(source_height)}};
    double worst = 0.0;
    for (const auto& pt : pts) {
        const double p[3] = {prior_source_to_target[0] * pt[0] +
                             prior_source_to_target[1] * pt[1] + prior_source_to_target[2],
                             prior_source_to_target[3] * pt[0] +
                             prior_source_to_target[4] * pt[1] + prior_source_to_target[5],
                             prior_source_to_target[6] * pt[0] +
                             prior_source_to_target[7] * pt[1] + prior_source_to_target[8]};
        const double q[3] = {image_source_to_target[0] * pt[0] +
                             image_source_to_target[1] * pt[1] + image_source_to_target[2],
                             image_source_to_target[3] * pt[0] +
                             image_source_to_target[4] * pt[1] + image_source_to_target[5],
                             image_source_to_target[6] * pt[0] +
                             image_source_to_target[7] * pt[1] + image_source_to_target[8]};
        if (std::abs(p[2]) < 1e-12 || std::abs(q[2]) < 1e-12)
            return HDRER_NUMERIC_ERROR;
        const double dx = p[0] / p[2] - q[0] / q[2];
        const double dy = p[1] / p[2] - q[1] / q[2];
        const double dist = std::hypot(dx, dy);
        if (!std::isfinite(dist)) return HDRER_NUMERIC_ERROR;
        worst = std::max(worst, dist);
    }
    *discrepancy_px = worst;
    *consistent = worst <= max_discrepancy_px ? 1 : 0;
    return HDRER_OK;
}
