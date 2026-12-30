#ifndef HDRER_GYRO_H
#define HDRER_GYRO_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif

/* Versioned gyro/rolling-shutter sidecar contract (capture schema 2).
 * Android and iOS ProCamera write one sidecar JSON per captured frame with
 * sensorTimestampNs, rollingShutterSkewNs and a bounded gyro window
 * {available, windowStartNs, windowEndNs, samples:[[tNs,gx,gy,gz],...]}.
 * Angular rates are rad/s in the platform sensor frame; caller buffers are
 * never retained. */
typedef struct hdrer_gyro_sample {
    int64_t timestamp_ns;
    float angular_velocity_rad_s[3];
} hdrer_gyro_sample;

typedef struct hdrer_gyro_sidecar {
    uint32_t schema_version;
    uint8_t available;
    uint8_t has_sensor_timestamp;
    uint8_t has_rolling_shutter_skew;
    uint8_t reserved;
    int64_t sensor_timestamp_ns;
    int64_t rolling_shutter_skew_ns;
    int64_t window_start_ns;
    int64_t window_end_ns;
    size_t sample_count;
    size_t samples_written;
} hdrer_gyro_sidecar;

/* Parse a frame sidecar JSON document. samples_written <= capacity; callers
 * detect a truncated sample buffer when samples_written < sample_count and
 * retry with sufficient capacity (capacity may be 0 to query counts).
 * Malformed JSON or missing fields return HDRER_INVALID_ARGUMENT; future
 * sidecar schemas return HDRER_UNSUPPORTED. */
hdrer_status hdrer_gyro_parse_sidecar_v1(const char* json, size_t length,
    hdrer_gyro_sidecar* info, hdrer_gyro_sample* samples, size_t capacity);

/* Read and parse a sidecar file, bounded to 4 MiB and no symlink following. */
hdrer_status hdrer_gyro_read_sidecar_v1(const char* path,
    hdrer_gyro_sidecar* info, hdrer_gyro_sample* samples, size_t capacity);

/* Trapezoidal angular integration over [t0_ns,t1_ns]. Samples must bracket
 * both endpoints with no gap larger than max_gap_ns; otherwise
 * HDRER_INVALID_ARGUMENT (no extrapolation). t0_ns > t1_ns returns the
 * negated integral. rotation_rad is axis*angle in radians. */
hdrer_status hdrer_gyro_integrate_v1(const hdrer_gyro_sample* samples,
    size_t count, int64_t t0_ns, int64_t t1_ns, int64_t max_gap_ns,
    double rotation_rad[3]);

/* Integrate rotation between reference and source mid-exposure times and
 * build the source->target (reference) rotation homography at focal_px
 * around the image center. Full-resolution coordinates use pixel centers at
 * (x+.5,y+.5). Returns HDRER_INVALID_ARGUMENT when timestamps/skew are
 * missing or gyro does not cover the interval. */
hdrer_status hdrer_gyro_prior_v1(const hdrer_gyro_sidecar* reference,
    const hdrer_gyro_sample* reference_samples,
    const hdrer_gyro_sidecar* source,
    const hdrer_gyro_sample* source_samples,
    double focal_px, uint32_t width, uint32_t height,
    double rotation_rad[3], double source_to_target_homography[9]);

/* Row-time rotation relative to mid-exposure (axis*angle radians) for
 * t_row = t0 + ((row+0.5)/height) * skew. Requires valid sensor timestamp,
 * skew and gyro coverage. */
hdrer_status hdrer_gyro_row_rotation_v1(const hdrer_gyro_sidecar* info,
    const hdrer_gyro_sample* samples, uint32_t row, uint32_t height,
    int64_t max_gap_ns, double rotation_rad[3]);

/* Undo within-frame rolling-shutter rotation by remapping every row from
 * its row-time orientation back to the mid-exposure view. src/dst are BGR
 * uint8 with caller strides; dst pixels whose source samples fall outside
 * the frame or outside gyro coverage are zeroed and marked invalid (valid may
 * be NULL). invalid_rows reports rows with incomplete gyro coverage. */
hdrer_status hdrer_gyro_unwarp_bgr_v1(const uint8_t* src, uint32_t width,
    uint32_t height, size_t src_stride, const hdrer_gyro_sidecar* info,
    const hdrer_gyro_sample* samples, double focal_px,
    uint8_t* dst, size_t dst_stride, uint8_t* valid, size_t valid_stride,
    size_t* invalid_rows);

/* Verify an image-derived source->target homography against a gyro rotation
 * prior at the image center and corners. consistent is 1 only when the
 * maximum projection discrepancy is <= max_discrepancy_px; otherwise 0 with
 * discrepancy_px reporting the measured maximum. Divergent gyro must be
 * ignored, never used to force alignment. */
hdrer_status hdrer_gyro_verify_alignment_v1(const double prior_source_to_target[9],
    const double image_source_to_target[9], uint32_t source_width,
    uint32_t source_height, double max_discrepancy_px, int* consistent,
    double* discrepancy_px);

#ifdef __cplusplus
}
#endif
#endif
