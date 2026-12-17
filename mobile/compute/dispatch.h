#pragma once
#include "../../core/src/stack_compute.h"
#include <mutex>
#include <cstdio>

namespace hdrer {
template<class Device>
bool submit_rank(const hdrer_stack_frame* frames,size_t count,unsigned width,
                 unsigned first,unsigned rows,hdrer_stack_mode mode,float* out,uint8_t* mask){
    static std::mutex mutex;
    std::unique_lock<std::mutex> lock(mutex,std::try_to_lock);
    if(!lock)return false;
    static Device gpu;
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
