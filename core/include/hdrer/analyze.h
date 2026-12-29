#ifndef HDRER_ANALYZE_H
#define HDRER_ANALYZE_H
#include "hdrer/project.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef enum hdrer_suggestion {
    HDRER_REVIEW=0, HDRER_HDR=1, HDRER_HDR_PANORAMA=2, HDRER_SDR_STACK=3
} hdrer_suggestion;
typedef struct hdrer_analysis {
    uint32_t group_count, duplicate_count, ambiguous_pairs;
    hdrer_suggestion suggestion;
} hdrer_analysis;
/* Read-only, at most 24 JPEG/PNG paths. Caller provides count entries
 * for group_ids and duplicate_of (UINT32_MAX means not a duplicate).
 * Group IDs are zero based; duplicates inherit the original group.
 * Suggestions require compatible EXIF and complete pairwise groups.
 * Multi-angle HDR also requires a verified connected proxy panorama.
 * No project is created; review grouping before processing. */
const char* hdrer_analysis_error_v1(void);
hdrer_status hdrer_analyze_paths(const char* const* paths,size_t count,
    uint32_t* group_ids,uint32_t* duplicate_of,hdrer_analysis* report,
    hdrer_project_progress progress,void* context);
#ifdef __cplusplus
}
#endif
#endif
