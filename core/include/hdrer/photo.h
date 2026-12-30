#ifndef HDRER_PHOTO_H
#define HDRER_PHOTO_H
#include "hdrer/core.h"
#include "hdrer/gyro.h"
#ifdef __cplusplus
extern "C" {
#endif

/* Optional HDRER_WITH_OPENCV module. All images are BGR8, with
 * orientation explicitly left as encoded. Callers must normalize EXIF
 * orientation consistently before matching. No automatic color conversion
 * from camera profiles beyond the decoder's ordinary BGR conversion. */
typedef struct hdrer_photo hdrer_photo;
typedef struct hdrer_photo_info {
    uint32_t width,height;
    uint32_t orientation; /* 0 unknown, 1..8 EXIF */
    double seconds, f_number, iso; /* 0 missing */
    uint32_t present; /* HDRER_EXIF_* bits */
    char make[128], model[128], lens[128];
    double focal_mm;
    uint32_t white_balance,color_space;
} hdrer_photo_info;
enum {
    HDRER_EXIF_SHUTTER=1, HDRER_EXIF_APERTURE=2, HDRER_EXIF_ISO=4,
    HDRER_EXIF_MAKE=8, HDRER_EXIF_MODEL=16, HDRER_EXIF_LENS=32,
    HDRER_EXIF_FOCAL=64, HDRER_EXIF_WB=128, HDRER_EXIF_COLOR=256,
    HDRER_EXIF_ORIENTATION=512
};
/* Read JPEG APP1 Exif or PNG eXIf. No external process. Missing tags
 * are not inferred. Reject malformed recognized metadata. */
hdrer_status hdrer_photo_metadata(const uint8_t* bytes,size_t size,hdrer_photo_info* info);
/* JPEG/PNG encoded bytes. Reject files with unsupported dimensions/depth
 * before decode. Returned handle owns the decoded image. */
hdrer_status hdrer_photo_decode(const uint8_t* bytes,size_t size,hdrer_photo** photo);
hdrer_status hdrer_photo_view(const hdrer_photo* photo,const uint8_t** bgr,
    uint32_t* width,uint32_t* height,size_t* stride);
void hdrer_photo_close(hdrer_photo* photo);

/* Strict bracket metadata gate. Shutter and ISO may vary; known camera,
 * lens, focal length, aperture, WB and color space must be compatible.
 * Unknown required shutter/aperture/ISO/make/model is an error. */
hdrer_status hdrer_photo_exposure_schedule(const hdrer_photo_info* info,size_t count,float* seconds);

typedef struct hdrer_registration_info {
    uint32_t model; /* 1 similarity, 2 affine, 3 homography, 4 phase translation */
    uint32_t inliers;
    float median_error_proxy_px;
    float feature_coverage;
} hdrer_registration_info;
/* Verified SIFT + RootSIFT + mutual ratio matching on reduced proxies.
 * Source-to-target full-resolution matrix, row-major double[9].
 * Verified phase translation fallback; no ECC/local warp or
 * intermediary rescue yet. */
hdrer_status hdrer_register_pair(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double* transform,hdrer_registration_info* info);

/* Exposure/ISO metadata for exposure-normalized registration. Scene-linear
 * source proxy is scaled by (target.seconds*target.iso) /
 * (source.seconds*source.iso) before matching. Both values must be positive;
 * missing or ambiguous metadata is rejected, never guessed. */
typedef struct hdrer_registration_exposure {
    double seconds;
    double iso;
} hdrer_registration_exposure;
hdrer_status hdrer_register_pair_exposed(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const hdrer_registration_exposure* source_exposure,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    const hdrer_registration_exposure* target_exposure,
    double* transform,hdrer_registration_info* info);

/* Optional gyro/rolling-shutter inputs for registration. focal_px is the
 * full-resolution focal length in pixels; <=0 uses max(width,height) as an
 * explicit approximation reported in focal_estimated. */
typedef struct hdrer_registration_gyro_input {
    const hdrer_gyro_sidecar* sidecar;
    const hdrer_gyro_sample* samples;
    double focal_px;
} hdrer_registration_gyro_input;

typedef struct hdrer_registration_gyro_report {
    uint8_t available;
    uint8_t applied;
    uint8_t prior_verified;
    uint8_t divergent;
    uint8_t focal_estimated;
    uint8_t reserved[3];
    double rotation_rad[3];
    double prior_discrepancy_px;
    double focal_px_used;
} hdrer_registration_gyro_report;

/* Registration with optional per-frame gyro rolling-shutter unwarp applied to
 * the matching proxies and gyro rotation-prior verification of the final
 * image homography. exposure pointers may both be NULL to skip exposure
 * normalization; one NULL is invalid. Divergent gyro is ignored with
 * divergent=1 and never forces alignment. gyro_report may be NULL. */
hdrer_status hdrer_register_pair_gyro_v1(
    const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const hdrer_registration_exposure* source_exposure,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    const hdrer_registration_exposure* target_exposure,
    const hdrer_registration_gyro_input* source_gyro,
    const hdrer_registration_gyro_input* target_gyro,
    double* transform,hdrer_registration_info* info,
    hdrer_registration_gyro_report* gyro_report);

/* ORB feature-based registration on reduced proxies. Fast binary descriptor
 * matching with mutual ratio test and RANSAC geometric verification.
 * Same output contract as hdrer_register_pair. */
hdrer_status hdrer_register_pair_orb(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double* transform,hdrer_registration_info* info);

/* AKAZE feature-based registration on reduced proxies. Nonlinear scale space
 * with diffusion-based features, robust to blur and compression artifacts.
 * Same output contract as hdrer_register_pair. */
/* AKAZE is unavailable in the pinned OpenCV 5.1 SDK; this ABI entry returns HDRER_INVALID_ARGUMENT rather than substituting another detector. */
hdrer_status hdrer_register_pair_akaze(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double* transform,hdrer_registration_info* info);

/* ECC (Enhanced Correlation Coefficient) direct pixel alignment.
 * Maximizes similarity between source and target under a warp model.
 * warp_mode: 0 translation, 1 Euclidean, 2 affine, 3 homography.
 * Returns the warp matrix as row-major double[9] (bottom row [0,0,1]
 * for translation/Euclidean/affine). Iterations and termination epsilon
 * bound the refinement. */
hdrer_status hdrer_register_ecc(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    int warp_mode,int max_iterations,double epsilon,
    double* transform,hdrer_registration_info* info);

/* Dense optical flow (Farneback) registration.
 * Computes per-pixel displacement and reports the robust median flow
 * as a translation matrix. Suitable for small, locally varying motion
 * where feature matching fails. flow_scale scales the computed flow
 * before median estimation. */
hdrer_status hdrer_register_optical_flow(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double flow_scale,double* transform,hdrer_registration_info* info);

/* Automatic algorithm selection. Tries SIFT, ORB, AKAZE, ECC, and phase
 * correlation in order, returning the first result that passes geometric
 * validation with sufficient inlier coverage. Records the chosen method
 * in info->model (1 similarity, 2 affine, 3 homography, 4 phase translation,
 * 5 ECC, 6 optical flow). */
hdrer_status hdrer_register_auto(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double* transform,hdrer_registration_info* info);

/* Mesh-based local displacement field.
 * Computes dense optical flow between source and target on reduced proxies,
 * then aggregates into a caller-owned float2 grid (dx,dy) in proxy pixels.
 * Stored nodes are the measured flow displacements; hdrer_mesh_warp_rows
 * adds them (scaled back to full resolution) on top of the caller global
 * transform mapping. A zero field therefore reproduces the global warp.
 * Grid nodes start at proxy origin and are spaced by step; cols/rows must
 * cover the complete proxy (ceil((dimension-1)/step)+1 nodes per axis).
 * The final node may lie beyond the proxy edge and is edge-clamped.
 * The field must remain valid for all hdrer_mesh_warp_rows calls.
 *
 * scale: proxy scale relative to full resolution. Warping bilinearly
 * interpolates the step-spaced grid; unsupported nodes contribute zero.
 * Returns info->model=6, info->inliers=trusted node count, and
 * info->median_error_proxy_px=mean trusted flow magnitude (legacy field name).
 */
typedef struct hdrer_mesh_field {
    uint32_t cols, rows;
    double scale, step;
    const float *nodes; /* cols*rows*2 floats: dx,dy per node (proxy scale) */
} hdrer_mesh_field;

hdrer_status hdrer_mesh_compute(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    uint32_t cols,uint32_t rows,double step,
    hdrer_mesh_field* field,hdrer_registration_info* info);

/* Warp one target strip using a mesh displacement field plus an optional
 * global transform. For each output pixel, samples the mesh at the
 * corresponding proxy location, adds the displacement to the global
 * transform mapping, and bilinearly samples the source. Validity mask is
 * eroded at strip edges. Caller buffers tightly packed.
 *
 * The mesh field nodes are in proxy-coordinate space; scale converts
 * between full-resolution and proxy coordinates.
 */
hdrer_status hdrer_mesh_warp_rows(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const hdrer_mesh_field* field,const double* global_transform,
    uint32_t tw,uint32_t th,uint32_t first,uint32_t rows,
    uint8_t* bgr,uint8_t* mask);

/* Warp one target strip; caller buffers tightly packed. Full-resolution
 * source retained, bilinear sampling, eroded validity mask with halo. */
hdrer_status hdrer_warp_rows(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    uint32_t tw,uint32_t th,const double* transform,uint32_t first,uint32_t rows,
    uint8_t* bgr,uint8_t* mask);

/* Actual Debevec response estimation on common valid samples.
 * Samples must be aligned, distinct positive shutter times, >=1024 common
 * pixels. Deterministic uniform-rank sampling, not NumPy random parity. */
hdrer_status hdrer_calibrate_response(const hdrer_frame* frames,size_t count,
    uint32_t width,uint32_t height,float* response);
#ifdef __cplusplus
}
#endif
#endif
