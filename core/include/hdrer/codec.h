#ifndef HDRER_CODEC_H
#define HDRER_CODEC_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif
/* Callback streams are owned by the caller. Return bytes transferred;
 * short transfer is an error. No exceptions through callbacks. */
typedef size_t (*hdrer_read_fn)(void*,uint8_t*,size_t);
typedef size_t (*hdrer_write_fn)(void*,const uint8_t*,size_t);
typedef struct hdrer_rgbe_reader hdrer_rgbe_reader;
typedef struct hdrer_rgbe_writer hdrer_rgbe_writer;

/* Optional Radiance header metadata. exposure is a power-of-two factor that
 * converts encoded values to radiance (decoded = stored * exposure); when
 * absent it is 1. primaries is rx ry gx gy bx by wx wy; white_point is wx wy.
 * Missing fields are reported through the has_* flags, never guessed. */
typedef struct hdrer_rgbe_metadata {
    double exposure;
    uint8_t has_primaries;
    uint8_t has_white_point;
    uint8_t reserved[2];
    float primaries[8];
    float white_point[2];
} hdrer_rgbe_metadata;

typedef struct hdrer_rgbe_encode_report {
    double scale;
    uint8_t scaled;
    uint8_t reserved[7];
} hdrer_rgbe_encode_report;

/* Open consumes/emits the header. Supports standard -Y +X Radiance
 * RGBE, new scanline RLE and legacy flat/repeat decoding.
 * Caller supplies exactly width*3 float values per row, in BGR order.
 * No internal full-image allocation. Error invalidates the stream.
 * Caller closes handles even after errors. A failed/unfinished write
 * must not be published as a completed file. */
hdrer_status hdrer_rgbe_reader_open(hdrer_read_fn read,void* context,
    hdrer_rgbe_reader** reader,uint32_t* width,uint32_t* height);
hdrer_status hdrer_rgbe_read_row(hdrer_rgbe_reader* reader,float* bgr,size_t values);
void hdrer_rgbe_reader_close(hdrer_rgbe_reader* reader);
hdrer_status hdrer_rgbe_writer_open(hdrer_write_fn write,void* context,
    uint32_t width,uint32_t height,hdrer_rgbe_writer** writer);
hdrer_status hdrer_rgbe_write_row(hdrer_rgbe_writer* writer,const float* bgr,size_t values);
hdrer_status hdrer_rgbe_writer_finish(hdrer_rgbe_writer* writer);
void hdrer_rgbe_writer_close(hdrer_rgbe_writer* writer);

/* Read metadata parsed by reader_open. Missing EXPOSURE/PRIMARIES/WHITE-POINT
 * lines remain unset; exposure defaults to 1.0. */
hdrer_status hdrer_rgbe_reader_metadata(const hdrer_rgbe_reader* reader,
    hdrer_rgbe_metadata* metadata);

/* Open with optional RGBE header metadata and an explicit positive
 * exposure_scale: stored values are input / exposure_scale and the header
 * records EXPOSURE=<exposure_scale>, so readers recover the original radiance.
 * This replaces the out-of-range hard failure with deterministic scaling;
 * callers choose the scale from their measured range (or 1 when in range).
 * metadata may be NULL; primaries/white point are emitted only when flagged.
 * report (may be NULL) receives the applied scale and whether it differed
 * from 1. Per-pixel nonfinite/negative inputs remain errors, never clipped. */
hdrer_status hdrer_rgbe_writer_open_v2(hdrer_write_fn write,void* context,
    uint32_t width,uint32_t height,const hdrer_rgbe_metadata* metadata,
    double exposure_scale,hdrer_rgbe_encode_report* report,
    hdrer_rgbe_writer** writer);

/* Validate positive finite response, reject >15% decreasing entries,
 * monotonize each channel like the reference Debevec postprocessing.
 * Buffers contain 768 floats. Input/output may be identical. */
/* JPEG APP1/APP13/COM metadata scrub: copies the image segments verbatim
 * minus EXIF/XMP/comment application segments. Entropy-coded data after
 * SOS is copied untouched. Query sizing via out==NULL like the AVIF API. */
hdrer_status hdrer_jpeg_scrub_v1(const uint8_t* jpeg, size_t len,
    uint8_t* out, size_t capacity, size_t* out_len);
/* Google GPano XMP packet for an equirectangular panorama. */
hdrer_status hdrer_gpano_xmp_v1(char* buffer, size_t capacity, size_t* written,
    uint32_t full_width, uint32_t full_height,
    uint32_t crop_width, uint32_t crop_height,
    uint32_t crop_left, uint32_t crop_top);
/* Insert an APP1 XMP segment right after SOI (packet must fit one segment). */
hdrer_status hdrer_jpeg_insert_xmp_v1(const uint8_t* jpeg, size_t len,
    const char* xmp, size_t xmp_len, uint8_t* out, size_t capacity, size_t* out_len);
/* Insert an iTXt XMP chunk after IHDR in a PNG byte stream. */
hdrer_status hdrer_png_insert_xmp_v1(const uint8_t* png, size_t len,
    const char* xmp, size_t xmp_len, uint8_t* out, size_t capacity, size_t* out_len);

hdrer_status hdrer_response_validate(const float* input,float* output);
/* Standard inverse-sRGB approximation. Optional calibrated response
 * sets common geometric-mean code-128 normalization; NULL uses unit scale.
 * This is not camera calibration. */
hdrer_status hdrer_response_srgb(const float* calibrated,float* output);
/* Sample median luminance with Python reference sampling policy.
 * BGR stride is in floats; mask stride in bytes. NULL mask means valid.
 * Allocates at most approximately 250k sampled luminance values. */
hdrer_status hdrer_exposure_key(const float* bgr,const uint8_t* mask,
    uint32_t width,uint32_t height,size_t bgr_stride,size_t mask_stride,float* key);
#ifdef __cplusplus
}
#endif
#endif
