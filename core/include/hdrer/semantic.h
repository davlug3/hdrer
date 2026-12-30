#ifndef HDRER_SEMANTIC_H
#define HDRER_SEMANTIC_H
#include "hdrer/core.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Deterministic semantic proxy (default-off hook, NOT a neural model).
 * Labels scene-linear BGR float pixels (tightly packed, caller-owned):
 * 0 = other/unclassified, 1 = skin-like, 2 = sky-like, 3 = foliage-like.
 * Rules operate on per-pixel channel ratios only, so the result is
 * exposure-scale invariant. Non-finite or negative pixels label 0.
 * Callers may use the proxy for conservative local adjustments (e.g. sky
 * chroma-noise suppression); it must never alter the linear master. */
enum {
    HDRER_SEMANTIC_OTHER = 0, HDRER_SEMANTIC_SKIN = 1,
    HDRER_SEMANTIC_SKY = 2, HDRER_SEMANTIC_FOLIAGE = 3
};

hdrer_status hdrer_semantic_proxy_v1(const float* bgr, uint32_t width,
    uint32_t height, uint8_t* labels);

#ifdef __cplusplus
}
#endif
#endif
