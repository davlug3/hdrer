#ifndef HDRER_INGEST_H
#define HDRER_INGEST_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif

/* Versioned C ABI for sensor-physics ingestion. All buffers are caller-owned
 * and nonoverlapping. Integer CFA samples are unsigned 16-bit in the decoder
 * domain. cfa[4] is row-major top-left 2x2 channel order (0..3).
 * noise coefficients are in normalized sensor-signal units:
 * variance = shot_noise_gain * signal + read_noise_variance.
 * lens_shading_gain is channel-major (channel * rows * columns) and divides
 * the normalized sensor value (vignette correction). Missing calibration is
 * explicit: noise_calibrated=0 / zero shading dimensions yield no-op. */
typedef struct hdrer_sensor_profile_v2 {
    uint32_t struct_size;
    uint32_t channel_count;
    float black_level[4];
    float white_level[4];
    float shot_noise_gain[4];
    float read_noise_variance[4];
    uint32_t black_pattern_rows;
    uint32_t black_pattern_columns;
    const float* black_pattern;
    uint32_t lens_shading_rows;
    uint32_t lens_shading_columns;
    const float* lens_shading_gain;
    uint32_t noise_calibrated;
} hdrer_sensor_profile_v2;

typedef struct hdrer_sensor_ingest_stats {
    uint64_t clipped_pixels;
    uint64_t below_black_pixels;
    uint64_t interpolated_bad_pixels;
    uint64_t masked_pdaf_pixels;
    uint64_t unresolved_bad_pixels;
} hdrer_sensor_ingest_stats;

/* defect_mask values: 0 valid, 1 hot/dead pixel (interpolated from same-CFA
 * neighbors, validity propagated when no pair exists), 2 PDAF/optical-black
 * site excluded from imaging (masked invalid). The mask is optional but when
 * supplied must cover width x height with defect_stride >= width bytes.
 * Output radiance is single-channel scene-linear normalized sensor data
 * (before demosaic/color), tightly packed width x height floats. Saturated
 * (>= white level) and below-black samples are invalid and never clipped;
 * their radiance carries the unclipped ratio for diagnostics only. */
hdrer_status hdrer_sensor_ingest_bayer_v2(
    const uint16_t* raw, uint32_t width, uint32_t height, size_t stride_samples,
    const uint8_t cfa[4], const hdrer_sensor_profile_v2* profile,
    const uint8_t* defect_mask, size_t defect_stride,
    float* radiance, uint8_t* valid, hdrer_sensor_ingest_stats* stats);

/* Noise variance in normalized sensor-signal units. Returns false-like
 * HDRER_INVALID_ARGUMENT when noise is uncalibrated or signal invalid. */
hdrer_status hdrer_sensor_noise_variance_v2(
    const hdrer_sensor_profile_v2* profile, uint32_t channel,
    float normalized_signal, float* variance);

#ifdef __cplusplus
}
#endif
#endif
