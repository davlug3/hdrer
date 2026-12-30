#ifdef HDRER_STACK_COMPUTE
#include "stack_compute.h"
#endif
#include "hdrer/stack.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <thread>
#include <cmath>
#include <limits>
#include <vector>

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
#ifdef HDRER_STACK_COMPUTE
    if(width*rows>=8192 && count>=3 && count<=16 &&
       (mode==HDRER_STACK_MEDIAN||mode==HDRER_STACK_LIGHTEN||mode==HDRER_STACK_DARKEN)&&
       hdrer::compute_stack(frames,count,width,first_row,rows,mode,output,coverage))
        return HDRER_OK;
#endif
    auto agrees=[tolerance](const float *a,const float *b) {
        for(int c=0;c<3;++c)
            if(std::abs(double(a[c])-b[c])>tolerance) return false;
        return true;
    };
    // Rows are independent (each output row depends only on input rows at
    // the same y), so large strips run on a bounded worker set with
    // deterministic output regardless of scheduling.
    auto process_range=[&](uint32_t y_begin,uint32_t y_end)->bool{
    for(uint32_t y=y_begin;y<y_end;++y) for(uint32_t x=0;x<width;++x) {
        const float *samples[64]={};
        size_t valid=0;
        for(size_t i=0;i<count;++i) {
            const auto &f=frames[i];
            size_t row=first_row+y;
            if(!f.mask[row*f.mask_stride+x]) continue;
            const float *p=f.bgr+row*f.bgr_stride+size_t(x)*3;
            for(int c=0;c<3;++c)
                if(!std::isfinite(p[c]) || p[c]<0) return false;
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
        if(mode==HDRER_STACK_MERTENS){
            // Mertens exposure fusion: per-pixel weights from contrast,
            // saturation and exposure. Display-referred; no radiance recovery.
            for(int c=0;c<3;++c){
                double wsum=0,vsum=0;
                for(size_t i=0;i<count;++i)if(samples[i]){
                    const auto* p=samples[i];
                    double l=std::sqrt(std::min(1.,.0722*p[0]+.7152*p[1]+.2126*p[2]));
                    double wc=1.-std::exp(-4.*std::abs(double(p[c])-l));
                    double ws=1.-std::exp(-4.*std::abs(double(p[c])-double(p[(c+1)%3])));
                    double we=std::exp(-4.*(l-.5)*(l-.5));
                    double w=wc*ws*we;
                    wsum+=w;vsum+=p[c]*w;
                }
                out[c]=wsum>0?float(vsum/wsum):float(samples[anchor][c]);
            }
            continue;
        }
        if(mode==HDRER_STACK_SIGMA_CLIP){
            // Iterative sigma clipping: reject samples beyond k*sigma from mean.
            float values[64][3];size_t n=0;bool used[64]={};
            for(size_t i=0;i<count;++i)if(samples[i]){
                for(int c=0;c<3;++c)values[n][c]=samples[i][c];
                used[n]=true;++n;
            }
            for(int iter=0;iter<5&&n>1;++iter){
                double mean[3]={},var[3]={};
                size_t m=0;
                for(size_t i=0;i<n;++i)if(used[i]){
                    for(int c=0;c<3;++c)mean[c]+=values[i][c];
                    ++m;
                }
                if(m==0)break;
                for(int c=0;c<3;++c)mean[c]/=m;
                for(size_t i=0;i<n;++i)if(used[i]){
                    for(int c=0;c<3;++c)var[c]+=std::pow(values[i][c]-mean[c],2);
                }
                for(int c=0;c<3;++c)var[c]/=m;
                double k=1.5;bool changed=false;
                for(size_t i=0;i<n;++i)if(used[i]){
                    for(int c=0;c<3;++c)
                        if(std::abs(values[i][c]-mean[c])>k*std::sqrt(std::max(var[c],1e-12))){
                            used[i]=false;changed=true;break;
                        }
                }
                if(!changed)break;
            }
            double sum[3]={};size_t m=0;
            for(size_t i=0;i<n;++i)if(used[i]){
                for(int c=0;c<3;++c)sum[c]+=values[i][c];
                ++m;
            }
            if(m==0){std::copy_n(samples[anchor],3,out);continue;}
            for(int c=0;c<3;++c)out[c]=float(sum[c]/m);
            continue;
        }
        if(mode==HDRER_STACK_ROBUST){
            // Trimmed mean: drop top/bottom fraction per channel.
            std::vector<std::array<float,3>> values;
            values.reserve(count);
            for(size_t i=0;i<count;++i)if(samples[i]){
                values.push_back({{samples[i][0],samples[i][1],samples[i][2]}});
            }
            size_t n=values.size();
            double trim=0.2;size_t drop=size_t(std::ceil(double(n)*trim));
            for(int c=0;c<3;++c){
                std::sort(values.begin(),values.end(),
                    [c](const std::array<float,3>&a,const std::array<float,3>&b){return a[c]<b[c];});
                double sum=0;size_t m=0;
                for(size_t i=drop;i<n-drop;++i){sum+=values[i][c];++m;}
                out[c]=m?float(sum/m):float(samples[anchor][c]);
            }
            continue;
        }
        for(size_t i=0;i<count;++i) if(samples[i])
            for(int c=0;c<3;++c) sum[c]+=samples[i][c];
        for(int c=0;c<3;++c){
            const double v=mode==HDRER_STACK_ADD?sum[c]:sum[c]/valid;
            if(!std::isfinite(v)||v>std::numeric_limits<float>::max())return false;
            out[c]=float(v);
        }
    }
    return true;
    };
    const uint64_t pixels=uint64_t(width)*rows;
    unsigned workers=1;
    if(pixels>=65536&&rows>=4){
        const unsigned hw=std::thread::hardware_concurrency();
        workers=std::min({4u,rows,hw?hw:1u});
    }
    if(workers<=1)
        return process_range(0,rows)?HDRER_OK:HDRER_NUMERIC_ERROR;
    std::atomic<bool> failed{false};
    std::vector<std::thread> pool;
    std::vector<std::pair<uint32_t,uint32_t>> ranges;
    for(unsigned t=0;t<workers;++t){
        const uint32_t begin=rows*t/workers, end=rows*(t+1)/workers;
        if(begin<end) ranges.emplace_back(begin,end);
    }
    size_t spawned=0;
    try{
        for(;spawned<ranges.size();++spawned){
            const auto [begin,end]=ranges[spawned];
            pool.emplace_back([&,begin,end]{
                try{ if(!process_range(begin,end)) failed.store(true); }
                catch(...){ failed.store(true); }
            });
        }
    }catch(...){
        // Thread creation failed partway: join what started, finish the
        // remaining ranges sequentially below.
    }
    for(auto& th:pool) if(th.joinable()) th.join();
    for(size_t i=spawned;i<ranges.size();++i){
        try{ if(!process_range(ranges[i].first,ranges[i].second)) failed.store(true); }
        catch(...){ failed.store(true); }
    }
    return failed.load()?HDRER_NUMERIC_ERROR:HDRER_OK;
}
