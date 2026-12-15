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

/* Validate positive finite response, reject >15% decreasing entries,
 * monotonize each channel like the reference Debevec postprocessing.
 * Buffers contain 768 floats. Input/output may be identical. */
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
