#ifndef HDRER_CORE_H
#define HDRER_CORE_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Version 2: BGR interleaved, row-major, scene-relative linear float32.
 * v2 (2026-12-30) formalizes the v1 API plus the appended statuses and
 * the project cancel-token entry points added during M0-M5; buffer
 * contracts are unchanged from v1.
 * Input and output buffers are caller-owned, nonoverlapping, and valid for
 * their declared extents. Masks use zero for invalid, nonzero for valid.
 * No retained pointers, I/O, global mutable state, or exceptions across ABI.
 */
enum { HDRER_CORE_ABI_VERSION = 2 };
/* Additive statuses appended after ABI v1 (existing values unchanged):
 * 5 = operation cancelled via token or progress callback,
 * 6 = alignment rejected: majority of coherent tiles rejected,
 * 7 = rotational solve diverged, 8 = thermal limit,
 * 9 = memory limit, 10 = exposure metadata unsupported/ambiguous. */
typedef enum hdrer_status {
    HDRER_OK = 0, HDRER_INVALID_ARGUMENT = 1,
    HDRER_OUT_OF_MEMORY = 2, HDRER_NUMERIC_ERROR = 3,
    HDRER_UNSUPPORTED = 4, HDRER_CANCELLED = 5,
    HDRER_ALIGNMENT_COHERENCE_FAILURE = 6, HDRER_ROTATION_DIVERGED = 7,
    HDRER_THERMAL_LIMIT = 8, HDRER_MEMORY_LIMIT = 9,
    HDRER_UNSUPPORTED_EXPOSURE_METADATA = 10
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

/* Estimate usable dynamic range of HDR radiance output in stops.
 * bgr is rows x width x 3 float scene-linear BGR; coverage marks valid pixels.
 * Returns min_stops (log2 of min usable positive radiance), max_stops (log2
 * of max usable radiance), and range_stops = max_stops - min_stops.
 * Only covered pixels with all channels > 0 are considered. pixels <= 4,194,304. */
hdrer_status hdrer_estimate_dynamic_range(const float *bgr, const uint8_t *coverage,
    size_t pixels, float *min_stops, float *max_stops, float *range_stops);

/* Extended merge statistics for HDR processing. */
typedef struct hdrer_merge_stats_extended {
    uint64_t covered_pixels;
    uint64_t motion_pixels;
    uint64_t missing_channels;
    uint64_t no_coherent_pixels;
    uint64_t highlight_clipped_pixels;  /* all channels >= 250 in at least one exposure */
    uint64_t shadow_clipped_pixels;     /* all channels <= 4 in all exposures */
    float dynamic_range_stops;          /* usable dynamic range in stops */
    float saturation_fraction;          /* fraction of covered pixels near saturation */
} hdrer_merge_stats_extended;

/* Merge with extended statistics. Same contract as hdrer_merge_rows but
 * fills hdrer_merge_stats_extended instead. algorithm: 0 reference deghost,
 * 1 consensus deghost, 2 static weighted HDR, 3 local deghost (spatial
 * consistency-gated local replacement for moving regions). */
hdrer_status hdrer_merge_rows_extended(const hdrer_frame *frames, size_t count,
    uint32_t width, uint32_t height, uint32_t first_row, uint32_t rows,
    const float *response, size_t reference, float ghost_stops, int algorithm,
    float *output, uint8_t *coverage, hdrer_merge_stats_extended *stats);

#ifdef __cplusplus
}
#endif
#endif
