#ifndef HDRER_CORE_H
#define HDRER_CORE_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Version 1: BGR interleaved, row-major, scene-relative linear float32.
 * Input and output buffers are caller-owned, nonoverlapping, and valid for
 * their declared extents. Masks use zero for invalid, nonzero for valid.
 * No retained pointers, I/O, global mutable state, or exceptions across ABI.
 */
enum { HDRER_CORE_ABI_VERSION = 1 };
typedef enum hdrer_status {
    HDRER_OK = 0, HDRER_INVALID_ARGUMENT = 1,
    HDRER_OUT_OF_MEMORY = 2, HDRER_NUMERIC_ERROR = 3
} hdrer_status;

typedef struct hdrer_frame {
    const uint8_t *bgr;
    const uint8_t *mask;
    size_t bgr_stride; /* bytes per row */
    size_t mask_stride; /* bytes per row */
    float seconds;
} hdrer_frame;

typedef struct hdrer_merge_stats {
    uint64_t covered_pixels;
    uint64_t motion_pixels;
    uint64_t missing_channels;
    uint64_t no_coherent_pixels;
} hdrer_merge_stats;

uint32_t hdrer_core_abi_version(void);

/* Merge up to 128 rows, with automatic three-row motion halo.
 * Frames contain width x height aligned pixels, 2D mask, positive shutter
 * time. response is 256 x 3 positive finite BGR LUT in code order.
 * reference is a zero-based frame index. Output is tightly packed
 * rows x width x 3 float BGR and rows x width byte coverage mask.
 * stats is optional; counts only requested rows. On error discard outputs.
 * Call repeatedly with consecutive row ranges to bound working memory.
 */
hdrer_status hdrer_merge_rows(const hdrer_frame *frames, size_t count,
    uint32_t width, uint32_t height, uint32_t first_row, uint32_t rows,
    const float *response, size_t reference, float ghost_stops,
    float *output, uint8_t *coverage, hdrer_merge_stats *stats);

/* Display-only 16-bit sRGB encoding; key is a shared positive luminance.
 * BGR order is preserved. Invalid pixels are zero. No change to HDR input.
 * pixels <= 4,194,304 per call. mask may be NULL. */
hdrer_status hdrer_tone_u16(const float *bgr, const uint8_t *mask,
    size_t pixels, float key, float ev, uint16_t *output);

#ifdef __cplusplus
}
#endif
#endif
