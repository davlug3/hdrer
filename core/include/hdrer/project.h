#ifndef HDRER_PROJECT_H
#define HDRER_PROJECT_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif
/* Optional OpenCV/POSIX workflow. New private app-owned directory only.
 * Source paths are copied; original files are never modified.
 * Method 0: calibrated Debevec; 1: explicit standard inverse sRGB.
 * 2..16 JPEG/PNG inputs, compatible EXIF shutter brackets. */
hdrer_status hdrer_project_create(const char* root,const char* const* paths,size_t count,int method);
/* Stage order: register, calibrate, merge, master, preview.
 * Completed count 0..5; output published only after each stage completes.
 * Progress callback may return nonzero to cancel between operations.
 * No callback can interrupt an individual OpenCV operation. */
typedef int (*hdrer_project_progress)(void* context,uint32_t done,uint32_t total);
hdrer_status hdrer_project_completed(const char* root,uint32_t* completed);
hdrer_status hdrer_project_run(const char* root,uint32_t stage,hdrer_project_progress progress,void* context);
/* Invalidate stage and later generated artifacts. Caller MUST confirm.
 * Does not delete inputs. Export previous results before resetting. */
hdrer_status hdrer_project_reset(const char* root,uint32_t stage);
#ifdef __cplusplus
}
#endif
#endif
