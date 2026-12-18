#pragma once
#include "hdrer/stack.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>

namespace hdrer {
constexpr unsigned rank_tile=32768;
constexpr size_t rank_bytes=(4+rank_tile*(16*4+8))*sizeof(uint32_t);

// The platform owns one mapped buffer and serializes dispatch. On any
// failure the caller recomputes the entire strip using the scalar path.
template<class Backend>
bool rank_tiles(Backend& gpu,const hdrer_stack_frame* frames,size_t count,
                unsigned width,unsigned first,unsigned rows,hdrer_stack_mode mode,
                float* output,uint8_t* coverage){
    static_assert(sizeof(float)==4);
    if(count<3||count>16||!(mode==HDRER_STACK_MEDIAN||
       mode==HDRER_STACK_LIGHTEN||mode==HDRER_STACK_DARKEN))return false;
    auto* data=gpu.words();
    if(!data)return false;
    const unsigned total=width*rows;
    for(unsigned base=0;base<total;base+=rank_tile){
        unsigned pixels=std::min(rank_tile,total-base);
        data[0]=pixels;data[1]=unsigned(count);data[2]=unsigned(mode);
        std::fill_n(coverage+base,pixels,0);
        for(unsigned f=0;f<count;++f){
            const auto& frame=frames[f];
            auto* dst=data+4+4*f*pixels;
            for(unsigned i=0;i<pixels;){
                unsigned x=(base+i)%width,y=first+(base+i)/width;
                unsigned end=i+std::min(width-x,pixels-i);
                auto* mask=frame.mask+y*frame.mask_stride+x;
                auto* src=frame.bgr+y*frame.bgr_stride+3*x;
                for(;i<end;++i,++mask,src+=3,dst+=4){
                    dst[3]=*mask!=0;
                    if(!dst[3])continue;
                    ++coverage[base+i];
                    std::memcpy(dst,src,12);
                    // Also defer negative zero to preserve scalar tie semantics.
                    if(std::max({dst[0],dst[1],dst[2]})>=0x7f800000u)return false;
                }
            }
        }
        auto* result=data+4+4*count*pixels;
        for(unsigned i=0;i<pixels;++i)result[8*i+7]=0;
        if(!gpu.run(pixels))return false;
        for(unsigned i=0;i<pixels;++i,result+=8){
            if(result[7]!=i+1||result[3]!=coverage[base+i])return false;
            coverage[base+i]=result[3]!=0;
            for(unsigned c=0;c<3;++c){
                if(result[c]>result[4+c]||result[4+c]>=0x7f800000u)return false;
                float a,b;
                std::memcpy(&a,result+c,4);
                std::memcpy(&b,result+4+c,4);
                output[3*(base+i)+c]=float((double(a)+b)*.5);
            }
        }
    }
    return true;
}
bool compute_hdr_tile(uint32_t*,unsigned,unsigned) noexcept;
bool compute_motion_tile(uint32_t*,unsigned,unsigned) noexcept;
bool compute_stack(const hdrer_stack_frame*,size_t,unsigned,unsigned,unsigned,
                   hdrer_stack_mode,float*,uint8_t*) noexcept;
}
