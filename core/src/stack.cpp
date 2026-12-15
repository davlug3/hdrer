#include "hdrer/stack.h"
#include <algorithm>
#include <cmath>
#include <limits>

extern "C" hdrer_status hdrer_stack_rows(const hdrer_stack_frame *frames, size_t count,
    uint32_t width, uint32_t height, uint32_t first_row, uint32_t rows,
    size_t reference, hdrer_stack_mode mode, float tolerance,
    float *output, uint8_t *coverage) {
    if (!frames || !output || !coverage || count < 1 || count > 64 || reference >= count ||
        !width || !height || width > 32767 || height > 32767 ||
        uint64_t(width)*height > 200000000 || !rows || rows > 128 ||
        first_row >= height || rows > height-first_row ||
        (mode != HDRER_STACK_AVERAGE && mode != HDRER_STACK_MAJORITY &&
         mode != HDRER_STACK_CLEAN_PLATE) || !std::isfinite(tolerance) || tolerance < 0)
        return HDRER_INVALID_ARGUMENT;
    const size_t max = std::numeric_limits<size_t>::max();
    for (size_t i=0; i<count; ++i) {
        const auto &f=frames[i];
        if (!f.bgr || !f.mask || f.bgr_stride < size_t(width)*3 || f.mask_stride < width ||
            (height>1 && (f.bgr_stride>(max-size_t(width)*3)/(height-1) ||
                          f.mask_stride>(max-width)/(height-1))))
            return HDRER_INVALID_ARGUMENT;
    }
    auto agrees=[tolerance](const float *a,const float *b) {
        for(int c=0;c<3;++c)
            if(std::abs(double(a[c])-b[c])>tolerance) return false;
        return true;
    };
    for(uint32_t y=0;y<rows;++y) for(uint32_t x=0;x<width;++x) {
        const float *samples[64]={};
        size_t valid=0;
        for(size_t i=0;i<count;++i) {
            const auto &f=frames[i];
            size_t row=first_row+y;
            if(!f.mask[row*f.mask_stride+x]) continue;
            const float *p=f.bgr+row*f.bgr_stride+size_t(x)*3;
            for(int c=0;c<3;++c)
                if(!std::isfinite(p[c]) || p[c]<0) return HDRER_NUMERIC_ERROR;
            samples[i]=p; ++valid;
        }
        size_t dst=size_t(y)*width+x;
        float *out=output+dst*3;
        out[0]=out[1]=out[2]=0; coverage[dst]=0;
        if(!valid) continue;
        coverage[dst]=1;
        size_t anchor=reference;
        if(!samples[anchor]) for(size_t i=0;i<count;++i) if(samples[i]) {anchor=i;break;}
        if(mode!=HDRER_STACK_AVERAGE) {
            size_t best=0, chosen=anchor;
            for(size_t i=0;i<count;++i) if(samples[i]) {
                size_t votes=0;
                for(size_t j=0;j<count;++j) if(samples[j]&&agrees(samples[i],samples[j])) ++votes;
                if(votes>best || (votes==best && i==anchor)) {best=votes;chosen=i;}
            }
            size_t needed=mode==HDRER_STACK_CLEAN_PLATE ? (2*count+2)/3 : count/2+1;
            if(best<needed) {std::copy_n(samples[anchor],3,out);continue;}
            // Keep a real observed RGB triplet instead of synthesizing background.
            std::copy_n(samples[chosen],3,out); continue;
        }
        double sum[3]={};
        for(size_t i=0;i<count;++i) if(samples[i])
            for(int c=0;c<3;++c) sum[c]+=samples[i][c];
        for(int c=0;c<3;++c) out[c]=float(sum[c]/valid);
    }
    return HDRER_OK;
}
