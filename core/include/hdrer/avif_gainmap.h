#ifndef HDRER_AVIF_GAINMAP_H
#define HDRER_AVIF_GAINMAP_H
#include "hdrer/core.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ISO 21496-1 gain-map AVIF writer (optional module).
 * Encodes an 8-bit SDR base (tightly packed RGB) plus an 8-bit gain map
 * (tightly packed grayscale, already log2-encoded 0..255 over
 * [0, headroom_stops]) into one AVIF file via libavif. When the library
 * was built without HDRER_WITH_AVIF this returns HDRER_UNSUPPORTED.
 * Output sizing follows the usual query pattern: out may be NULL (or too
 * small), in which case *out_len receives the required length. */
hdrer_status hdrer_avif_write_gainmap_v1(const uint8_t* sdr_rgb8,
    const uint8_t* gain8, uint32_t width, uint32_t height,
    uint32_t gain_width, uint32_t gain_height, double headroom_stops,
    uint8_t* out, size_t capacity, size_t* out_len);

#ifdef __cplusplus
}
#endif
#endif
