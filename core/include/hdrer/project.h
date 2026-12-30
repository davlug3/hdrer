#ifndef HDRER_PROJECT_H
#define HDRER_PROJECT_H
#include "hdrer/core.h"
#include "hdrer/photo.h"
#include "hdrer/rotation_solve.h"
#ifdef __cplusplus
extern "C" {
#endif
/* LibRaw numeric version, or zero in decoder-disabled builds. */
int hdrer_raw_version_v1(void);
/* Optional OpenCV/POSIX workflow. New private app-owned directory only.
 * Source paths are copied; original files are never modified.
 * Method 0: calibrated Debevec; 1: explicit standard inverse sRGB.
 * Method 2: linear compatible integer CFA RAW via LibRaw. Never mix input types.
 * 2..16 JPEG/PNG or supported RAW inputs, compatible EXIF shutter brackets. */
hdrer_status hdrer_project_create(const char* root,const char* const* paths,size_t count,int method);
/* Explicit consecutive angle groups, 2..16 brackets per group, <=64
 * photos total, 1..16 groups. Camera compatibility across all groups
 * and distinct shutter times within each group required. For multiple
 * groups, estimate one response from the first group, then perform
 * planar geometry and feather composition inside the merge stage.
 * Direct panorama methods 3 (sRGB) and 4 (matched-exposure RAW) instead
 * require 2..16 singletons. Output is a 16-bit sRGB panorama.png.
 * Composite panorama methods 5 (sRGB) and 6 (RAW) use multiple groups
 * with explicit composites.v1 rows and output 16-bit panorama.png, not HDR.
 * Existing single-angle projects remain compatible. */
/* Thread-local diagnostic from the most recent project creation. */
const char* hdrer_project_create_error_v1(void);
hdrer_status hdrer_project_create_grouped(const char* root,const char* const* paths,size_t count,
    const uint32_t* group_sizes,size_t group_count,int method);
/* Experimental partial rotational panorama. projection: 0 spherical,
 * 1 cylindrical. focal_ratio is calibrated focal pixels / encoded image
 * width (same lens and framing across all views), not EXIF millimeters.
 * Zero explicitly requests experimental automatic pure-rotation calibration.
 * No automatic fallback to planar. Existing project stages and HDR output. */
hdrer_status hdrer_project_create_rotational(const char* root,const char* const* paths,size_t count,
    const uint32_t* group_sizes,size_t group_count,int method,int projection,double focal_ratio);
/* Explicit calibration per angle group; native encoded dimensions must match. */
hdrer_status hdrer_project_create_calibrated(const char* root,const char* const* paths,size_t count,
    const uint32_t* group_sizes,size_t group_count,int method,int projection,
    const hdrer_rotation_camera* intrinsics,const hdrer_lens_distortion* distortion);
/* Experimental SDR stack: 2..16 equal-exposure compatible JPEG/PNG inputs.
 * Add 10 to the stack mode for linear RAW input.
 * mode: 0 average, 1 majority, 2 clean plate (equal exposure required);
 * 3 additive, 4 lighten, 5 darken, 6 median, 7 well-exposed weighted blend,
 * 8 screen (display composites; no radiance normalization). Additive sums
 * remain unclipped in float EXR, while display exports report clipping.
 * Output master/stack.png is 16-bit SDR, never panorama.hdr. */
hdrer_status hdrer_project_create_stack(const char* root,const char* const* paths,size_t count,int mode);
/* Opt-in sharing only for immutable files in an app-owned sources-* batch
 * beneath the workspace that owns the .creating-* project directory.
 * Existing create APIs still make independent copies. stack=-1 for HDR/grouped,
 * otherwise 0..8; projection=-1 for planar; calibration pointers optional. */
hdrer_status hdrer_project_create_shared_v1(const char* root,const char* const* paths,size_t count,
    const uint32_t* groups,size_t group_count,int method,int projection,double focal_ratio,int stack,
    const hdrer_rotation_camera* intrinsics,const hdrer_lens_distortion* distortion);
/* Link immutable committed cache files; copy only when linking is unsupported.
 * Destination must not exist. Caller owns both paths and must never mutate a
 * shared inode. */
hdrer_status hdrer_storage_clone_v1(const char* from,const char* to);
/* Five uint64_t values: available, original sources, extra input copies,
 * registration/calibration, other. Unique allocated file blocks per inode;
 * excludes directory allocation and files outside root. */
hdrer_status hdrer_storage_usage_v1(const char* root,uint64_t* bytes);
/* For a complete, validated render, discard reproducible alignment pixels
 * while retaining original inputs, geometry, merged radiance and all outputs. */
hdrer_status hdrer_project_compact_v1(const char* root);
/* Stage order: register, calibrate, merge/compose, master, preview.
 * Completed count 0..5; output published only after each stage completes.
 * Progress callback may return nonzero to cancel between operations.
 * No callback can interrupt an individual OpenCV operation. */
typedef int (*hdrer_project_progress)(void* context,uint32_t done,uint32_t total);
hdrer_status hdrer_project_completed(const char* root,uint32_t* completed);
hdrer_status hdrer_project_run(const char* root,uint32_t stage,hdrer_project_progress progress,void* context);
/* Atomic cancellation token. Thread-safe; cancel() may be called from any
 * thread while a run is in progress. The token is checked at the same
 * strip/tile checkpoints as the progress callback, and a cancelled run
 * returns HDRER_CANCELLED without publishing its stage checkpoint. */
typedef struct hdrer_cancel_token hdrer_cancel_token;
hdrer_cancel_token* hdrer_cancel_token_create(void);
void hdrer_cancel_token_cancel(hdrer_cancel_token* token);
int hdrer_cancel_token_cancelled(const hdrer_cancel_token* token);
void hdrer_cancel_token_destroy(hdrer_cancel_token* token);
hdrer_status hdrer_project_run_v2(const char* root,uint32_t stage,
    hdrer_project_progress progress,void* context,hdrer_cancel_token* token);
/* Invalidate stage and later generated artifacts. Caller MUST confirm.
 * Does not delete inputs. A compacted registration resets from stage zero
 * when stage 0..2 is requested. Export previous results before resetting. */
hdrer_status hdrer_project_reset(const char* root,uint32_t stage);
/* Export from the completed linear merge buffers. format 0: float EXR,
 * 1: display-referred 16-bit TIFF. crop=1 selects largest covered rectangle.
 * Both have coverage alpha; destination must not exist. */
hdrer_status hdrer_project_export_v1(const char* root,const char* path,int format,int crop);
/* Full-size demosaiced RAW inspection PNG (camera WB, display approximation). */
/* Full-resolution display derivative; does not modify project masters. */
hdrer_status hdrer_project_view_v1(const char* root,const char* path,float ev);
/* Display operators 0..5: Reinhard, Drago, Durand-style, filmic, ACES-inspired, local.
 * Output spaces 0..5: sRGB, P3, Adobe RGB, Rec.709, Rec.2020, ACEScg.
 * Transfer 0..5: sRGB, Adobe gamma, Rec.709, HLG, PQ (1000-nit target), linear.
 * EXR always linear; TIFF carries an embedded matrix/TRC ICC profile.
 * Optional .cube LUT applied to encoded RGB only; not used for EXR.
 * Optional custom ICC is a matrix/TRC RGB profile for SDR TIFF only.
 * Viewer is always SDR sRGB; diagnostics are calculated from covered pixels.
 * channel: 0 RGB, 1 R, 2 G, 3 B; overlay: 0 off, 1 clipping, 2 focus. */
typedef struct hdrer_view_stats {
    uint32_t width,height;
    uint64_t covered, shadows, highlights;
    uint64_t histogram[256];
} hdrer_view_stats;
hdrer_status hdrer_project_view_v2(const char* root,const char* path,float ev,
    int tone,int channel,int overlay,const char* lut,hdrer_view_stats* stats);
/* Bounded inspection-only proof. max_edge=256..2048, or 0 for full-size.
 * Width/height describe the source; histogram and coverage count sampled
 * proof pixels when reduced. No inputs, checkpoints or exports are changed. */
hdrer_status hdrer_project_view_v3(const char* root,const char* path,float ev,
    int tone,int channel,int overlay,const char* lut,uint32_t max_edge,hdrer_view_stats* stats);
/* Temporary inspection texture HGP1, little-endian width/height/HDR flag,
 * then two RGBA8888 texels per sample (signed log16 RGB, coverage alpha).
 * Fixed 256..1024 longest-edge bound. Never a master or export. */
hdrer_status hdrer_project_gpu_proof_v1(const char* root,const char* path,uint32_t max_edge);
hdrer_status hdrer_project_export_v2(const char* root,const char* path,int format,int crop,
    int space,int transfer,int tone,float ev,const char* lut,const char* icc);
hdrer_status hdrer_project_inspect_v1(const char* root,uint32_t x,uint32_t y,
    float* bgr,uint8_t* valid);
/* Read supported EXIF/LibRaw fields from a copied project input. */
hdrer_status hdrer_project_source_info_v1(const char* root,uint32_t index,hdrer_photo_info* info);
/* Develop a RAW inspection image. A destination ending in the reserved
 * ".hdrer-thumb.jpg" suffix explicitly requests a <=320px approximate
 * half-size-developed thumbnail; all other destinations retain full resolution.
 * Both are display derivatives, never inputs to the imaging pipeline. */
hdrer_status hdrer_raw_preview_v1(const char* path,const char* dest);
/* Unsaved display recipe to a new 16-bit sRGB PNG. kind: 0 project, 1 sRGB
 * photo, 2 RAW. edge: 256..2048 proof or 0 for a full standalone copy.
 * channel: 0 RGB, 1..3 isolated R/G/B, 4..15 mask overlay, 16..27 matte, 28 pre-mask picker RGB (proof only). */
hdrer_status hdrer_editor_v1(const char* source,const char* path,const char* recipe,
    int kind,int edge,int channel);
#ifdef __cplusplus
}
#endif
#endif
