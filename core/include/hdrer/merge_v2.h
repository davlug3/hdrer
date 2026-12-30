#ifndef HDRER_MERGE_V2_H
#define HDRER_MERGE_V2_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif

/* Additive sensor-noise calibration for noise-weighted merging.
 * shot_noise_gain and read_noise_variance are in normalized sensor-signal
 * units (variance = g * S + r), where S is the linearized response value
 * before division by shutter time. noise_calibrated must be nonzero for
 * calibrated weights; otherwise the merge reports the uncalibrated heuristic
 * explicitly and never claims calibrated noise weighting. */
typedef struct hdrer_noise_params {
    float shot_noise_gain[3];
    float read_noise_variance[3];
    uint8_t noise_calibrated;
} hdrer_noise_params;

/* Merge with inverse-variance weights in scene-linear radiance space:
 * variance_radiance = (g * S + r) / seconds^2. Saturated (>=250 code value)
 * observations are excluded from fallback. algorithm 0..3 matches
 * hdrer_merge_rows_extended; algorithm 3 uses Tukey-biweight rejection
 * around the consensus anchor and spatially feathered replacement.
 * stats is required; on error discard outputs. */
hdrer_status hdrer_merge_rows_noise_weighted(const hdrer_frame* frames,
    const hdrer_noise_params* noise, size_t count, uint32_t width,
    uint32_t height, uint32_t first_row, uint32_t rows, const float* response,
    size_t reference, float ghost_stops, int algorithm, float* output,
    uint8_t* coverage, hdrer_merge_stats_extended* stats);

/* Precomputed Hann window table for bounded strip apodization. n >= 2. */
void hdrer_hann_window_v1(float* output, uint32_t n);

/* Deterministic 8x8 block-DCT Wiener shrinkage of scene-linear BGR using
 * calibrated per-channel noise variance. Only AC coefficients are shrunk;
 * DC is preserved. strength 0 disables shrinkage. Caller-owned buffer. */
hdrer_status hdrer_wiener_denoise_v1(float* bgr, uint32_t width, uint32_t height,
    float strength, const float noise_variance[3]);

#ifdef __cplusplus
}
#endif
#endif
