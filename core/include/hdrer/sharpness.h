#ifndef HDRER_SHARPNESS_H
#define HDRER_SHARPNESS_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif
/* Bayer-phase-safe scene-linear sharpness score. Input is tightly/strided
 * float32 BGR in scene-linear radiance (no tone mapping). Gradients compare
 * same-CFA-parity neighbours at offsets (+-2,0) and (0,+-2), normalized by
 * local mean brightness and edge-outlier capped. Saturated and near-black
 * samples are down-weighted. Optional mask marks valid pixels (zero invalid);
 * AF ROI rectangle [x0,x1) x [y0,y1) must lie within the image.
 * score is normalized to mean energy per valid comparison. */
hdrer_status hdrer_sharpness_score_v1(const float* bgr, uint32_t width,
    uint32_t height, size_t stride_floats, const uint8_t* mask,
    size_t mask_stride, uint32_t x0, uint32_t y0, uint32_t x1, uint32_t y1,
    float* score);
#ifdef __cplusplus
}
#endif
#endif
