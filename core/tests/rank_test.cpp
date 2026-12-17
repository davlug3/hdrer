#include "../../mobile/compute/dispatch.h"
#include <vector>
#include <limits>
#include <cstdio>

struct Host {
    std::vector<uint32_t> storage=std::vector<uint32_t>(hdrer::rank_bytes/4);
    uint32_t* words(){return storage.data();}
    void thread(unsigned id){
        using uint=uint32_t;
        auto* data=words();
#define HDRER_KERNEL(body) body
#include "../../mobile/compute/rank.inc"
#undef HDRER_KERNEL
    }
    bool run(unsigned n){
        for(unsigned i=0;i<n+63;++i)thread(i);
        return true;
    }
};

int main(){
    constexpr unsigned w=521,h=70,stride=w+3,n=w*(h-1);
    std::vector<float> input(16*stride*h*3),cpu(n*3),gpu(n*3);
    std::vector<uint8_t> masks(input.size()/3),a(n),b(n);
    hdrer_stack_frame frames[16];
    for(unsigned f=0;f<16;++f){
        auto start=f*stride*h;
        frames[f]={input.data()+3*start,masks.data()+start,3*stride,stride};
        for(unsigned i=0;i<stride*h;++i){
            masks[start+i]=(i%17 && (i+f)%5)?255:0;
            for(unsigned c=0;c<3;++c)
                input[3*(start+i)+c]=float((i*(f+1)+13*c+f*7)%127)/23.f;
        }
    }

    for(unsigned count:{3u,4u,9u,16u})
        for(auto mode:{HDRER_STACK_MEDIAN,HDRER_STACK_LIGHTEN,HDRER_STACK_DARKEN}){
            // Single rows stay below the GPU dispatch threshold.
            for(unsigned y=1;y<h;++y)
                if(hdrer_stack_rows(frames,count,w,h,y,1,0,mode,0,
                    cpu.data()+(y-1)*w*3,a.data()+(y-1)*w)!=HDRER_OK)return 1;
            if(!hdrer::submit_rank<Host>(frames,count,w,1,h-1,mode,gpu.data(),b.data())||
               cpu!=gpu||a!=b)return 2;
#ifdef HDRER_TEST_ICD
            std::fill(gpu.begin(),gpu.end(),-1.f);
            if(!hdrer::compute_stack(frames,count,w,1,h-1,mode,gpu.data(),b.data())||
               cpu!=gpu||a!=b)return 3;
#endif
        }
    Host host;
    masks[stride]=1;
    input[3*stride]=std::numeric_limits<float>::infinity();
    if(hdrer::rank_tiles(host,frames,4,w,1,h-1,HDRER_STACK_MEDIAN,gpu.data(),b.data()))return 4;
    if(hdrer_stack_rows(frames,4,w,h,1,h-1,0,HDRER_STACK_MEDIAN,0,
        gpu.data(),b.data())!=HDRER_NUMERIC_ERROR)return 5;
    puts("Rank kernels match CPU samples and coverage");
}
