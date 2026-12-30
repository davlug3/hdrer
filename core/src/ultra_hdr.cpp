#include "hdrer/ultra_hdr.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {
double luma709(const float* bgr) {
    // BGR order; Rec.709 weights on RGB.
    return 0.2126 * double(bgr[2]) + 0.7152 * double(bgr[1]) + 0.0722 * double(bgr[0]);
}
bool finite_positive(double v) { return std::isfinite(v) && v > 0.0; }
} // namespace

extern "C" hdrer_status hdrer_ultra_hdr_gainmap_v1(
    const float* master_bgr, size_t master_stride_values,
    const float* sdr_bgr, size_t sdr_stride_values,
    const uint8_t* mask, size_t mask_stride,
    uint32_t width, uint32_t height,
    double headroom_stops, uint32_t downsample,
    uint8_t* gain_out, uint32_t* gain_width, uint32_t* gain_height,
    hdrer_gainmap_report* report) {
    if (!master_bgr || !sdr_bgr || !mask || !gain_out || !width || !height ||
        !std::isfinite(headroom_stops) || headroom_stops <= 0.0 || headroom_stops > 8.0 ||
        downsample < 1 || downsample > 16 ||
        master_stride_values < size_t(width) * 3 ||
        sdr_stride_values < size_t(width) * 3 || mask_stride < width)
        return HDRER_INVALID_ARGUMENT;
    const uint32_t gw = (width + downsample - 1) / downsample;
    const uint32_t gh = (height + downsample - 1) / downsample;
    if (gain_width) *gain_width = gw;
    if (gain_height) *gain_height = gh;
    hdrer_gainmap_report rep{};
    rep.max_ratio = 1.0;
    rep.min_ratio = 1.0;
    // Accumulate clamped log2 ratios per output cell, then encode once so
    // downsampling averages in the log domain (no double rounding).
    std::vector<double> sums(size_t(gw) * gh, 0.0);
    std::vector<uint32_t> counts(size_t(gw) * gh, 0);
    bool any = false;
    for (uint32_t y = 0; y < height; ++y) {
        const float* mrow = master_bgr + size_t(y) * master_stride_values;
        const float* srow = sdr_bgr + size_t(y) * sdr_stride_values;
        const uint8_t* krow = mask + size_t(y) * mask_stride;
        const uint32_t gy = y / downsample;
        for (uint32_t x = 0; x < width; ++x) {
            const size_t cell = size_t(gy) * gw + (x / downsample);
            double log_ratio = 0.0;
            if (krow[x]) {
                const double lm = luma709(mrow + size_t(x) * 3);
                const double ls = luma709(srow + size_t(x) * 3);
                if (finite_positive(lm) && finite_positive(ls)) {
                    const double ratio = lm / ls;
                    if (!std::isfinite(ratio)) return HDRER_NUMERIC_ERROR;
                    if (!any) { rep.max_ratio = rep.min_ratio = ratio; any = true; }
                    rep.max_ratio = std::max(rep.max_ratio, ratio);
                    rep.min_ratio = std::min(rep.min_ratio, ratio);
                    ++rep.covered_pixels;
                    log_ratio = std::log2(ratio);
                    if (log_ratio > headroom_stops) { log_ratio = headroom_stops; ++rep.clamped_high_pixels; }
                    else if (log_ratio < 0.0) { log_ratio = 0.0; ++rep.clamped_low_pixels; }
                    sums[cell] += log_ratio;
                    ++counts[cell];
                }
            }
        }
    }
    for (size_t i = 0; i < sums.size(); ++i) {
        const double avg = counts[i] ? sums[i] / double(counts[i]) : 0.0;
        const double v = std::clamp(avg / headroom_stops, 0.0, 1.0) * 255.0;
        gain_out[i] = uint8_t(std::lround(v));
    }
    if (report) *report = rep;
    return HDRER_OK;
}

namespace {
int format_xmp(char* tmp, size_t cap, double headroom_stops, uint32_t downsample,
               size_t gain_jpeg_length, bool standard) {
    if (standard) {
        return std::snprintf(tmp, cap,
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
            "<rdf:Description rdf:about=\"\" xmlns:hdrgm=\"http://ns.adobe.com/hdr-gain-map/1.0/\" hdrgm:version=\"1.0\">"
            "<hdrgm:GainMapMetadata><rdf:Description hdrgm:gainMapMin=\"0\" hdrgm:gainMapMax=\"%.17g\" hdrgm:gamma=\"1\" hdrgm:offsetSdr=\"0\" hdrgm:offsetHhdr=\"0\" hdrgm:hdrCapacityMin=\"0\" hdrgm:hdrCapacityMax=\"%.17g\" hdrgm:baseRenditionIsHDR=\"0\"/></hdrgm:GainMapMetadata>"
            "<hdrgm:ItemSequence><rdf:Seq><rdf:li rdf:parseType=\"Resource\"><hdrgm:Item><rdf:Description>"
            "<hdrgm:MIMEType>image/jpeg</hdrgm:MIMEType><hdrgm:Length>%zu</hdrgm:Length><hdrgm:Padding>0</hdrgm:Padding>"
            "</rdf:Description></hdrgm:Item></rdf:li></rdf:Seq></hdrgm:ItemSequence>"
            "</rdf:Description></rdf:RDF></x:xmpmeta>",
            headroom_stops, headroom_stops, gain_jpeg_length);
    }
    (void)downsample;
    return std::snprintf(tmp, cap,
        "<hdrer:gainMapMetadata>"
        "<hdrer:gainMapMin>0</hdrer:gainMapMin>"
        "<hdrer:gainMapMax>%.17g</hdrer:gainMapMax>"
        "<hdrer:gamma>1</hdrer:gamma>"
        "<hdrer:offsetSdr>0</hdrer:offsetSdr>"
        "<hdrer:offsetHhdr>0</hdrer:offsetHhdr>"
        "<hdrer:hdrCapacityMin>0</hdrer:hdrCapacityMin>"
        "<hdrer:hdrCapacityMax>%.17g</hdrer:hdrCapacityMax>"
        "<hdrer:downsample>%u</hdrer:downsample>"
        "</hdrer:gainMapMetadata>",
        headroom_stops, headroom_stops, unsigned(downsample));
}
bool valid_params(double headroom_stops, uint32_t downsample) {
    return std::isfinite(headroom_stops) && headroom_stops > 0.0 &&
        headroom_stops <= 8.0 && downsample >= 1 && downsample <= 16;
}
void put_be16(uint8_t* p, uint16_t v) { p[0] = uint8_t(v >> 8); p[1] = uint8_t(v); }
void put_be32(uint8_t* p, uint32_t v) {
    p[0] = uint8_t(v >> 24); p[1] = uint8_t(v >> 16); p[2] = uint8_t(v >> 8); p[3] = uint8_t(v);
}
bool is_jpeg(const uint8_t* p, size_t n) {
    return p && n >= 4 && p[0] == 0xFF && p[1] == 0xD8 &&
        p[n - 2] == 0xFF && p[n - 1] == 0xD9;
}
} // namespace

extern "C" hdrer_status hdrer_ultra_hdr_xmp_v1(char* buffer, size_t capacity,
    size_t* written, double headroom_stops, uint32_t downsample) {
    if (!buffer || !capacity || !valid_params(headroom_stops, downsample))
        return HDRER_INVALID_ARGUMENT;
    char tmp[1024];
    const int n = format_xmp(tmp, sizeof(tmp), headroom_stops, downsample, 0, false);
    if (n < 0 || size_t(n) >= sizeof(tmp)) return HDRER_NUMERIC_ERROR;
    if (written) *written = size_t(n);
    if (size_t(n) + 1 > capacity) return HDRER_INVALID_ARGUMENT;
    std::memcpy(buffer, tmp, size_t(n) + 1);
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_ultra_hdr_xmp_v2(char* buffer, size_t capacity,
    size_t* written, double headroom_stops, uint32_t downsample,
    size_t gain_jpeg_length) {
    if (!buffer || !capacity || !valid_params(headroom_stops, downsample) || !gain_jpeg_length)
        return HDRER_INVALID_ARGUMENT;
    char tmp[2048];
    const int n = format_xmp(tmp, sizeof(tmp), headroom_stops, downsample, gain_jpeg_length, true);
    if (n < 0 || size_t(n) >= sizeof(tmp)) return HDRER_NUMERIC_ERROR;
    if (written) *written = size_t(n);
    if (size_t(n) + 1 > capacity) return HDRER_INVALID_ARGUMENT;
    std::memcpy(buffer, tmp, size_t(n) + 1);
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_ultra_hdr_assemble_v1(
    const uint8_t* sdr_jpeg, size_t sdr_len,
    const uint8_t* gain_jpeg, size_t gain_len,
    double headroom_stops, uint32_t downsample,
    uint8_t* out, size_t capacity, size_t* out_len) {
    if (!valid_params(headroom_stops, downsample) ||
        !is_jpeg(sdr_jpeg, sdr_len) || !is_jpeg(gain_jpeg, gain_len) ||
        sdr_len > 0xFFFFFFF0ull || gain_len > 0xFFFFFFF0ull)
        return HDRER_INVALID_ARGUMENT;
    // APP1 XMP segment: standard XMP identifier + hdrgm packet.
    char xmp[2048];
    size_t xmp_len = 0;
    if (hdrer_ultra_hdr_xmp_v2(xmp, sizeof(xmp), &xmp_len, headroom_stops,
                               downsample, gain_len) != HDRER_OK)
        return HDRER_NUMERIC_ERROR;
    static const char kXmpId[] = "http://ns.adobe.com/xap/1.0/";
    const size_t xmp_payload = (sizeof(kXmpId) - 1) + 1 + xmp_len; // id + NUL + packet
    const size_t xmp_segment = 4 + xmp_payload;                    // marker + length + payload
    const size_t mpf_segment = 4 + 4 + 4 + 4 + 32 + 4;             // marker/len, id, version, count, entries, next-IFD
    if (xmp_payload + 2 > 0xFFFF) return HDRER_INVALID_ARGUMENT;
    const size_t primary_len = 2 + xmp_segment + mpf_segment + (sdr_len - 2);
    const size_t total = primary_len + gain_len;
    if (primary_len > 0xFFFFFFFFull) return HDRER_INVALID_ARGUMENT;
    if (out_len) *out_len = total;
    if (!out) return HDRER_OK;
    if (capacity < total) return HDRER_INVALID_ARGUMENT;
    const size_t mpf_offset = 2 + xmp_segment; // file offset of APP2 marker
    const uint32_t gain_entry_offset = uint32_t(primary_len - mpf_offset);
    uint8_t* w = out;
    *w++ = 0xFF; *w++ = 0xD8;
    // APP1 XMP
    *w++ = 0xFF; *w++ = 0xE1;
    put_be16(w, uint16_t(xmp_payload + 2)); w += 2;
    std::memcpy(w, kXmpId, sizeof(kXmpId) - 1); w += sizeof(kXmpId) - 1;
    *w++ = 0;
    std::memcpy(w, xmp, xmp_len); w += xmp_len;
    // APP2 MPF
    *w++ = 0xFF; *w++ = 0xE2;
    put_be16(w, uint16_t(mpf_segment - 2)); w += 2;
    std::memcpy(w, "MPF\0", 4); w += 4;
    std::memcpy(w, "0100", 4); w += 4;
    put_be32(w, 2); w += 4;
    auto entry=[&](uint32_t attr, uint32_t size, uint32_t off){
        put_be32(w, attr); w += 4;
        put_be32(w, size); w += 4;
        put_be32(w, off); w += 4;
        put_be32(w, 0); w += 4; // dependent-image entries
    };
    entry(0x00030000u, uint32_t(primary_len), 0);
    entry(0x00010000u, uint32_t(gain_len), gain_entry_offset);
    put_be32(w, 0); w += 4; // next IFD offset
    // Primary JPEG body (skip its SOI, already emitted) + gain-map JPEG.
    std::memcpy(w, sdr_jpeg + 2, sdr_len - 2); w += sdr_len - 2;
    std::memcpy(w, gain_jpeg, gain_len); w += gain_len;
    return (size_t)(w - out) == total ? HDRER_OK : HDRER_NUMERIC_ERROR;
}
