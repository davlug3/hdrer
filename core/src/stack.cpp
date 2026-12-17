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
        (mode < HDRER_STACK_AVERAGE || mode > HDRER_STACK_SCREEN) || !std::isfinite(tolerance) || tolerance < 0)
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
        if(mode==HDRER_STACK_MAJORITY || mode==HDRER_STACK_CLEAN_PLATE) {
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
        if(mode==HDRER_STACK_MEDIAN || mode==HDRER_STACK_LIGHTEN || mode==HDRER_STACK_DARKEN || mode==HDRER_STACK_SCREEN){
            for(int c=0;c<3;++c){
                float values[64];size_t n=0;double product=1;
                for(size_t i=0;i<count;++i)if(samples[i]){
                    values[n++]=samples[i][c];product*=1.-std::min(1.f,samples[i][c]);
                }
                if(mode==HDRER_STACK_LIGHTEN)out[c]=*std::max_element(values,values+n);
                else if(mode==HDRER_STACK_DARKEN)out[c]=*std::min_element(values,values+n);
                else if(mode==HDRER_STACK_SCREEN)out[c]=float(1-product);
                else {std::sort(values,values+n);out[c]=float((double(values[(n-1)/2])+values[n/2])*.5);}
            }
            continue;
        }
        double sum[3]={}, weight=0;
        if(mode==HDRER_STACK_WELL_EXPOSED){
            // Smooth per-observation exposure weight in perceptual luminance.
            // No camera response recovery or spatial pyramid (not Mertens).
            for(size_t i=0;i<count;++i)if(samples[i]){
                const auto* p=samples[i];
                const double l=std::sqrt(std::min(1.,.0722*p[0]+.7152*p[1]+.2126*p[2]));
                const double w=std::max(1e-6,std::exp(-12.5*(l-.5)*(l-.5)));
                for(int c=0;c<3;++c)sum[c]+=p[c]*w;
                weight+=w;
            }
            for(int c=0;c<3;++c)out[c]=float(sum[c]/weight);
            continue;
        }
        for(size_t i=0;i<count;++i) if(samples[i])
            for(int c=0;c<3;++c) sum[c]+=samples[i][c];
        for(int c=0;c<3;++c){
            const double v=mode==HDRER_STACK_ADD?sum[c]:sum[c]/valid;
            if(!std::isfinite(v)||v>std::numeric_limits<float>::max())return HDRER_NUMERIC_ERROR;
            out[c]=float(v);
        }
    }
    return HDRER_OK;
}
