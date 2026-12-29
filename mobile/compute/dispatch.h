#pragma once
#include "../../core/src/stack_compute.h"
#include <mutex>
#include <cstdio>

namespace hdrer {
// Share one device and mapped buffer across HDR and stacking.
template<class Device> struct ComputeContext {
    std::mutex mutex;
    Device gpu;
};
template<class Device> ComputeContext<Device>& compute_context(){
    static ComputeContext<Device> context;
    return context;
}
// Dispatch a prepared HDR tile using the existing bounded buffer.
// For mode 101 (motion classification) the caller must store the motion
// threshold as float bits in words[3] before calling; the kernel reads it
// from data[3]. words[0..2] are overwritten by this function (pixels,
// count, mode).
template<class Device>
bool submit_hdr_tile(uint32_t* words,unsigned pixels,unsigned count,unsigned mode=100){
    if((mode!=100&&mode!=101)||!words||!pixels||pixels>rank_tile||!count||count>16)return false;
    auto& context=compute_context<Device>();
    std::unique_lock<std::mutex> lock(context.mutex,std::try_to_lock);
    if(!lock)return false;
    auto& gpu=context.gpu;
    auto* data=gpu.words();
    if(!data)return false;
    const size_t input=4+size_t(4)*count*pixels;
    std::copy_n(words,input,data);
    data[0]=pixels; data[1]=count; data[2]=mode;
    auto* result=data+input;
    for(unsigned i=0;i<pixels;++i)result[8*i+7]=0;
    if(!gpu.run(pixels))return false;
    for(unsigned i=0;i<pixels;++i){
        if(result[8*i+7]!=i+1)return false;
        if(mode==101&& (result[8*i]>1||result[8*i+1]>255))return false;
        for(unsigned c=mode==101?2u:0u;c<(mode==101?6u:4u);++c){
            float v; std::memcpy(&v,result+8*i+c,4);
            if(!std::isfinite(v)||v<0)return false;
        }
    }
    std::copy_n(result,size_t(8)*pixels,words+input);
    return true;
}
template<class Device>
bool submit_rank(const hdrer_stack_frame* frames,size_t count,unsigned width,
                 unsigned first,unsigned rows,hdrer_stack_mode mode,float* out,uint8_t* mask){
    auto& context=compute_context<Device>();
    std::unique_lock<std::mutex> lock(context.mutex,std::try_to_lock);
    if(!lock)return false;
    auto& gpu=context.gpu;
    // One small known-answer check per mode. Calling the public scalar
    // implementation here stays below its dispatch threshold.
    static unsigned verified=0;
    static bool disabled=false;
    if(disabled)return false;
    if(!(verified&(1u<<mode))){
        float input[4][9]{};
        uint8_t valid[4][3]={{1,1,0},{1,0,0},{1,1,0},{1,1,0}};
        hdrer_stack_frame test[4];
        for(unsigned f=0;f<4;++f){
            for(unsigned i=0;i<9;++i)input[f][i]=float((f*7+i*3)%11)/3.f;
            test[f]={input[f],valid[f],9,3};
        }
        float ref[9],actual[9];
        uint8_t expected[3],coverage[3];
        if(hdrer_stack_rows(test,4,3,1,0,1,0,mode,0,ref,expected)!=HDRER_OK||
           !rank_tiles(gpu,test,4,3,0,1,mode,actual,coverage)||
           std::memcmp(ref,actual,sizeof ref)||std::memcmp(expected,coverage,3)){
            disabled=true;
            std::fputs("HDRer GPU stack unavailable or parity check failed. Using CPU.\\n",stderr);
            return false;
        }
        verified|=1u<<mode;
    }
    return rank_tiles(gpu,frames,count,width,first,rows,mode,out,mask);
}
}
