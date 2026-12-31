#ifndef HDRER_CRASH_H
#define HDRER_CRASH_H
#include "hdrer/core.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Install process signal crash logging (SIGSEGV/SIGABRT/SIGBUS).
 * Appends a timestamped header + backtrace to the file at path, then
 * re-raises with the default handler so platform crash reporting still
 * happens. Install once at startup; repeat calls are no-ops. The file
 * is opened in append mode and kept open for the process lifetime. */
hdrer_status hdrer_crash_install(const char* path);

#ifdef __cplusplus
}
#endif
#endif
