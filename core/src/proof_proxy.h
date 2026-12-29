#pragma once
#include <algorithm>
#include <cstddef>
#include <cmath>
#include <cstdint>
#include <vector>

namespace hdrer {
// An inspection-only, bounded stratified sample. Never used by merge,
// full-resolution development, clipping measurements for export or export.
// Missing samples contribute neither color nor weight.
struct ProofProxy {
    uint32_t width=0,height=0;
    std::vector<float> pixels;
    std::vector<uint8_t> coverage;
};
inline ProofProxy proof_proxy(const float* src,const uint8_t* mask,uint32_t w,uint32_t h,uint32_t edge){
    ProofProxy p;
    if(!edge||std::max(w,h)<=edge)return p;
    const double scale=double(edge)/std::max(w,h);
    p.width=std::max(1u,uint32_t(std::lround(w*scale)));
    p.height=std::max(1u,uint32_t(std::lround(h*scale)));
    const size_t area=size_t(p.width)*p.height;
    p.pixels.resize(area*3);
    p.coverage.resize(area);
    // Four interior samples per cell bound effort independent of source size.
    for(uint32_t y=0;y<p.height;++y){
        const uint32_t ys[2]={std::min(h-1,uint32_t((y+.25)*h/p.height)),
                              std::min(h-1,uint32_t((y+.75)*h/p.height))};
        for(uint32_t x=0;x<p.width;++x){
            const uint32_t xs[2]={std::min(w-1,uint32_t((x+.25)*w/p.width)),
                                  std::min(w-1,uint32_t((x+.75)*w/p.width))};
            double sum[3]{};unsigned count=0;
            for(auto yy:ys)for(auto xx:xs){
                const size_t i=size_t(yy)*w+xx;
                if(!mask[i])continue;
                for(int k=0;k<3;++k)sum[k]+=src[i*3+k];
                ++count;
            }
            const size_t i=size_t(y)*p.width+x;
            if(count){
                p.coverage[i]=255;
                for(int k=0;k<3;++k)p.pixels[i*3+k]=float(sum[k]/count);
            }
        }
    }
    return p;
}
}
