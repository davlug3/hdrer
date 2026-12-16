#ifndef HDRER_ROTATION_SOLVE_H
#define HDRER_ROTATION_SOLVE_H
#include "hdrer/rotation.h"
#include "hdrer/panorama.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef struct hdrer_rotation_camera {
    uint32_t width,height;
    double fx,fy,cx,cy,rotation[9];
} hdrer_rotation_camera;
typedef struct hdrer_rotation_canvas {
    uint32_t width,height;
    double scale,theta0,v0;
} hdrer_rotation_canvas;
/* Estimate shared focal pixels / image width from pure-rotation homographies.
 * Reject weak observability, inconsistent estimates and excessive residual. */
hdrer_status hdrer_rotation_estimate_focal(const hdrer_panorama_reference* refs,size_t count,double* ratio,double* residual);
/* Optional OpenCV module. Estimate rotations from unordered overlapping
 * references with known focal lengths in pixels. Centered pinhole cameras.
 * Output camera-to-world rotations relative to first reference.
 * Reject disconnected or inconsistent rotational matches. */
hdrer_status hdrer_rotation_solve(const hdrer_panorama_reference* refs,const double* focal,
    size_t count,hdrer_rotation_camera* cameras,double* max_loop_radians);
/* Calibrated pinhole intrinsics per reference. Input rotations ignored.
 * Dimensions must match reference; fx/fy and cx/cy are preserved exactly.
 * Images must already be rectified; no distortion coefficients implied. */
hdrer_status hdrer_rotation_solve_calibrated(const hdrer_panorama_reference* refs,
    const hdrer_rotation_camera* intrinsics,size_t count,hdrer_rotation_camera* cameras,double* max_loop_radians);
/* Calibrated distorted references. Brown-Conrady coefficients per view.
 * Match verification takes place in rectified pixel coordinates. */
hdrer_status hdrer_rotation_solve_distorted(const hdrer_panorama_reference* refs,
    const hdrer_rotation_camera* intrinsics,const hdrer_lens_distortion* distortion,
    size_t count,hdrer_rotation_camera* cameras,double* max_loop_radians);
/* Refine a shared focal scale jointly with rotations, starting from
 * observable automatic calibration. Scale limited to 0.8..1.25 of input.
 * Manual calibration should continue using hdrer_rotation_solve. */
hdrer_status hdrer_rotation_solve_refined(const hdrer_panorama_reference* refs,const double* focal,
    size_t count,hdrer_rotation_camera* cameras,double* max_loop_radians);
/* Conservative sampled boundary canvas, using caller-selected scale.
 * Supports partial panoramas and verified 360-degree horizontal rings.
 * Full-ring scale may increase by less than one pixel per revolution to
 * obtain an exact periodic grid. Rejects polar and ambiguous ring coverage. */
hdrer_status hdrer_rotation_bounds(const hdrer_rotation_camera* cameras,size_t count,
    hdrer_projection projection,double scale,uint64_t max_pixels,hdrer_rotation_canvas* canvas);
/* Bounds from calibrated distorted sensor footprints. */
hdrer_status hdrer_rotation_bounds_distorted(const hdrer_rotation_camera* cameras,
    const hdrer_lens_distortion* distortion,size_t count,hdrer_projection projection,
    double scale,uint64_t max_pixels,hdrer_rotation_canvas* canvas);
/* Shared first-order radial coefficient estimated on held-out feature matches.
 * Returns zero when evidence does not justify changing the lens model. */
hdrer_status hdrer_rotation_estimate_radial(const hdrer_panorama_reference* refs,
    const hdrer_rotation_camera* cameras,size_t count,double* k1);
#ifdef __cplusplus
}
#endif
#endif
