#ifndef HDRER_PHOTO_H
#define HDRER_PHOTO_H
#include "hdrer/core.h"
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

/* Strict bracket metadata gate. Shutter varies; known camera, lens,
 * focal length, aperture, ISO, WB and color space must be compatible.
 * Unknown required shutter/aperture/ISO/make/model is an error. */
hdrer_status hdrer_photo_exposure_schedule(const hdrer_photo_info* info,size_t count,float* seconds);

typedef struct hdrer_registration_info {
    uint32_t model; /* 1 similarity, 2 affine, 3 homography */
    uint32_t inliers;
    float median_error_proxy_px;
    float feature_coverage;
} hdrer_registration_info;
/* Verified SIFT + RootSIFT + mutual ratio matching on reduced proxies.
 * Source-to-target full-resolution matrix, row-major double[9].
 * Conservative first port: rejects failed feature registration; no
 * phase/ECC/local warp or intermediary rescue yet. */
hdrer_status hdrer_register_pair(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double* transform,hdrer_registration_info* info);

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
