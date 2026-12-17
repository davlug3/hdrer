#ifndef HDRER_STACK_H
#define HDRER_STACK_H
#include "hdrer/core.h"
#ifdef __cplusplus
extern "C" {
#endif
/* Aligned linear BGR frames (equal exposure required for legacy modes); caller owns nonaliasing arrays.
 * A mask is required for each frame. Strides are in elements, not bytes.
 * Output and coverage are tightly packed for the requested row range.
 * Reference fallback retains observed pixels when consensus is insufficient.
 * On error discard output. No geometric alignment or exposure normalization. */
typedef struct hdrer_stack_frame {
    const float *bgr;
    const uint8_t *mask;
    size_t bgr_stride, mask_stride;
} hdrer_stack_frame;
typedef enum hdrer_stack_mode {
    HDRER_STACK_AVERAGE = 0, HDRER_STACK_MAJORITY = 1, HDRER_STACK_CLEAN_PLATE = 2,
    HDRER_STACK_ADD = 3, HDRER_STACK_LIGHTEN = 4, HDRER_STACK_DARKEN = 5,
    HDRER_STACK_MEDIAN = 6, HDRER_STACK_WELL_EXPOSED = 7, HDRER_STACK_SCREEN = 8
} hdrer_stack_mode;
hdrer_status hdrer_stack_rows(const hdrer_stack_frame *frames, size_t count,
    uint32_t width, uint32_t height, uint32_t first_row, uint32_t rows,
    size_t reference, hdrer_stack_mode mode, float tolerance,
    float *output, uint8_t *coverage);
#ifdef __cplusplus
}
#endif
#endif
