#ifndef HDRER_ULTRA_HDR_H
#define HDRER_ULTRA_HDR_H
#include "hdrer/core.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Ultra HDR / ISO 21496-1 style gain-map computation (primitive).
 * Inputs are scene-linear float BGR (master) and display-referred linear
 * SDR in the same primaries/scale (base), both tightly described by their
 * strides (in float elements for images, bytes for the mask). The output
 * is a single-channel 8-bit gain map downsampled by `downsample` (box
 * average in log2 domain), encoding ratio = master_luma / sdr_luma clamped
 * to [0, headroom_stops] stops: 0 = ratio 1, 255 = ratio 2^headroom.
 * Masked-out pixels and pixels with non-positive/non-finite luminance
 * encode as ratio 1 and are not counted as covered. Ratios outside the
 * headroom range are clamped AND counted in the report, never silently:
 * callers must check clamped_high before claiming lossless recovery.
 * Embedding the map into an MPF Ultra HDR JPEG (or HEIF/AVIF pairing) is
 * the platform caller's job; this module computes map + XMP metadata. */
typedef struct hdrer_gainmap_report {
    uint64_t covered_pixels;
    uint64_t clamped_high_pixels;
    uint64_t clamped_low_pixels;
    double max_ratio;
    double min_ratio;
} hdrer_gainmap_report;

hdrer_status hdrer_ultra_hdr_gainmap_v1(
    const float* master_bgr, size_t master_stride_values,
    const float* sdr_bgr, size_t sdr_stride_values,
    const uint8_t* mask, size_t mask_stride,
    uint32_t width, uint32_t height,
    double headroom_stops, uint32_t downsample,
    uint8_t* gain_out, uint32_t* gain_width, uint32_t* gain_height,
    hdrer_gainmap_report* report);

/* Minimal XMP GainMapMetadata snippet for the map produced above.
 * Writes a NUL-terminated string; *written (if non-null) receives the
 * required length excluding the NUL. Returns HDRER_INVALID_ARGUMENT when
 * the buffer is too small (nothing is silently truncated). */
hdrer_status hdrer_ultra_hdr_xmp_v1(char* buffer, size_t capacity,
    size_t* written, double headroom_stops, uint32_t downsample);

/* Standard hdrgm XMP (Adobe gain-map namespace) including the embedded
 * gain-map JPEG length, for use inside an MPF Ultra HDR file. */
hdrer_status hdrer_ultra_hdr_xmp_v2(char* buffer, size_t capacity,
    size_t* written, double headroom_stops, uint32_t downsample,
    size_t gain_jpeg_length);

/* Assemble a primary SDR JPEG + gain-map JPEG into one MPF file:
 * SOI + APP1 XMP (hdrgm) + APP2 MPF + primary JPEG body + gain-map JPEG.
 * Both inputs must be complete JPEG byte streams (SOI..EOI); they are
 * never modified. MPF entry offsets follow the usual convention: entry 0
 * offset 0 with size = primary JPEG length, entry 1 offset relative to
 * the start of the APP2 MPF segment. When out is NULL or capacity is too
 * small, *out_len (if non-null) receives the required total length and
 * HDRER_OK / HDRER_INVALID_ARGUMENT is returned respectively. */
hdrer_status hdrer_ultra_hdr_assemble_v1(
    const uint8_t* sdr_jpeg, size_t sdr_len,
    const uint8_t* gain_jpeg, size_t gain_len,
    double headroom_stops, uint32_t downsample,
    uint8_t* out, size_t capacity, size_t* out_len);

#ifdef __cplusplus
}
#endif
#endif
