#ifndef HDRER_ROTATION_H
#define HDRER_ROTATION_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef enum hdrer_projection { HDRER_SPHERICAL=0, HDRER_CYLINDRICAL=1 } hdrer_projection;
/* Camera coordinates: x right, y down, z forward. Rotation maps camera
 * rays to world rays; row-major proper orthonormal matrix. Intrinsics
 * are in source pixels. Input is linear BGR with explicit validity mask. */
typedef struct hdrer_rotational_view {
    const float* bgr;
    const uint8_t* mask;
    uint32_t width,height;
    size_t bgr_stride,mask_stride;
    double fx,fy,cx,cy,rotation[9];
} hdrer_rotational_view;
/* Canvas coordinates: theta=(x+0.5)/scale+theta0, v=(y+0.5)/scale+v0.
 * Spherical v is latitude (positive down); cylindrical v is height/radius.
 * scale is pixels/radian (or pixels per unit cylindrical height).
 * Caller supplies bounds; no automatic camera solve or loop closure.
 * Up to 128 rows, tightly packed output, zero mask for uncovered pixels.
 * Robust radiance-consensus feather composition. No rescaling of inputs or per-view gains. */
hdrer_status hdrer_rotation_blend_rows(const hdrer_rotational_view* views,size_t count,
    hdrer_projection projection,double scale,double theta0,double v0,
    uint32_t width,uint32_t height,uint32_t first,uint32_t rows,
    float* output,uint8_t* coverage);
/* Brown-Conrady coefficients in normalized camera coordinates. */
typedef struct hdrer_lens_distortion { double k1,k2,p1,p2,k3; } hdrer_lens_distortion;
/* Same strip contract, with per-view forward lens distortion applied
 * to inverse-projected ideal rays. Caller provides calibrated bounds. */
hdrer_status hdrer_rotation_blend_distorted_rows(const hdrer_rotational_view* views,
    const hdrer_lens_distortion* distortion,size_t count,
    hdrer_projection projection,double scale,double theta0,double v0,
    uint32_t width,uint32_t height,uint32_t first,uint32_t rows,
    float* output,uint8_t* coverage);
#ifdef __cplusplus
}
#endif
#endif
