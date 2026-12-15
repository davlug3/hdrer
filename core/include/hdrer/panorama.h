#ifndef HDRER_PANORAMA_H
#define HDRER_PANORAMA_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif

/* Optional OpenCV module. The registration references must be full-resolution
 * BGR8 views of the same scene. No tone-mapped HDR should be used for geometry.
 * Images are borrowed, immutable and use byte strides. */
typedef struct hdrer_panorama_reference {
    const uint8_t* bgr;
    uint32_t width,height;
    size_t stride;
} hdrer_panorama_reference;

typedef struct hdrer_panorama_geometry {
    uint32_t width,height,anchor,verified_edges;
    double max_loop_error_px;
} hdrer_panorama_geometry;

/* Unordered 2..16 references. Match mutual RootSIFT features, solve a
 * connected maximum-confidence graph, select a stable actual camera anchor,
 * verify all overlap loops, and translate into a positive canvas.
 * matrices is count*9 row-major doubles, view-to-canvas homographies.
 * max_pixels must be 1..200,000,000. Reject implausible geometry or
 * oversized output, never automatically resize. No spherical fallback. */
hdrer_status hdrer_panorama_solve(const hdrer_panorama_reference* references,size_t count,
    uint64_t max_pixels,double* matrices,hdrer_panorama_geometry* geometry);

/* Scene-linear views must share a single response curve and exposure scale.
 * No automatic per-view gain or tone mapping. Strides: bgr in floats,
 * mask in bytes. Transform is row-major view-to-canvas homography. */
typedef struct hdrer_panorama_view {
    const float* bgr;
    const uint8_t* mask;
    uint32_t width,height;
    size_t bgr_stride,mask_stride;
    double transform[9];
} hdrer_panorama_view;

/* Compose a consecutive strip of <=128 rows. Output is tightly packed BGR
 * float32 and byte coverage (0/1). Inverse bilinear sampling ignores masked
 * pixels; feather weights use view-border distance. Invalid output is zero.
 * Caller owns storage; no full canvas or full-frame auxiliary allocations.
 * On nonzero status discard this strip. Conflicting samples use robust weighted radiance consensus; global graph-cut/multiband not implemented. */
hdrer_status hdrer_panorama_blend_rows(const hdrer_panorama_view* views,size_t count,
    uint32_t width,uint32_t height,uint32_t first_row,uint32_t rows,
    float* output,uint8_t* coverage);

#ifdef __cplusplus
}
#endif
#endif
