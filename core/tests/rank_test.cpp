#include "../../mobile/compute/dispatch.h"
#include <vector>
#include <algorithm>
#include "../src/photo_edits.h"
#include <limits>
#include <cstdio>

struct Host {
    std::vector<uint32_t> storage=std::vector<uint32_t>(hdrer::rank_bytes/4);
    uint32_t* words(){return storage.data();}
    void thread(unsigned id){
        using uint=uint32_t;
        auto* data=words();
using std::max; using std::log; using std::exp; using std::log2; using std::abs;
        auto as_float=[](uint32_t v){float x; std::memcpy(&x,&v,4); return x;};
        auto as_bits=[](float v){uint32_t x; std::memcpy(&x,&v,4); return x;};
#define HDRER_FLOAT(v) as_float(v)
#define HDRER_BITS(v) as_bits(v)
#define HDRER_KERNEL(body) body
#include "../../mobile/compute/rank.inc"
#undef HDRER_KERNEL
#undef HDRER_FLOAT
#undef HDRER_BITS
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
                    cpu.data()+(y-1)*w*3,a.data()+(y-1)*w)!=HDRER_OK){ std::fprintf(stderr,"rank_test fail 1\n"); return 1; }
            if(!hdrer::submit_rank<Host>(frames,count,w,1,h-1,mode,gpu.data(),b.data())||
               cpu!=gpu||a!=b){ std::fprintf(stderr,"rank_test fail 2\n"); return 2; }
#ifdef HDRER_TEST_ICD
            std::fill(gpu.begin(),gpu.end(),-1.f);
            if(!hdrer::compute_stack(frames,count,w,1,h-1,mode,gpu.data(),b.data())||
               cpu!=gpu||a!=b){std::fprintf(stderr,"rank_test: Vulkan stack mismatch count=%u mode=%d\n",count,int(mode));{ std::fprintf(stderr,"rank_test fail 3\n"); return 3; }}
#endif
        }
    // Exercise HDR shader with unequal weights, missing observations and HDR values.
    Host hdr;
    auto* words=hdr.words();
    auto bits=[](float v){uint32_t u; std::memcpy(&u,&v,4); return u;};
    auto value=[](uint32_t u){float v; std::memcpy(&v,&u,4); return v;};
    words[0]=2; words[1]=3; words[2]=100;
    for(unsigned f=0;f<3;++f){
        auto* in=words+4+8*f;
        for(unsigned c=0;c<3;++c)in[c]=bits(f==0?4.f:16.f);
        in[3]=bits(f==0?1.f:f==1?3.f:0.f);
        in[7]=0;
    }
    if(!hdr.run(2)){ std::fprintf(stderr,"rank_test fail 6\n"); return 6; }
    auto* result=words+4+4*3*2;
    for(unsigned c=0;c<3;++c)
        if(std::abs(value(result[c])-std::sqrt(128.f))>1e-5f){ std::fprintf(stderr,"rank_test fail 7\n"); return 7; }
    if(value(result[3])!=4.f||result[7]!=1||result[15]!=2){ std::fprintf(stderr,"rank_test fail 8\n"); return 8; }
    for(unsigned c=0;c<4;++c)if(result[8+c]!=0){ std::fprintf(stderr,"rank_test fail 9\n"); return 9; }
#ifdef HDRER_TEST_ICD
    // Compare the real Vulkan dispatch against the host HDR shader.
    words[0]=2; words[1]=3; words[2]=100;
    if(!hdrer::compute_hdr_tile(words,2,3)){std::fprintf(stderr,"rank_test: Vulkan HDR dispatch failed\n");{ std::fprintf(stderr,"rank_test fail 10\n"); return 10; }}
    for(unsigned c=0;c<3;++c)
        if(std::abs(value(result[c])-std::sqrt(128.f))>1e-4f){std::fprintf(stderr,"rank_test: Vulkan HDR value mismatch\n");{ std::fprintf(stderr,"rank_test fail 11\n"); return 11; }}
    if(value(result[3])!=4.f||result[7]!=1||result[15]!=2){ std::fprintf(stderr,"rank_test fail 12\n"); return 12; }
#endif
    // Motion: consistent, contested, clipped, and uncovered samples.
    words[0]=4; words[1]=3; words[2]=101; words[3]=bits(.5f);
    for(unsigned f=0;f<3;++f)for(unsigned i=0;i<4;++i){
        auto* in=words+4+4*(4*f+i);
        for(unsigned c=0;c<3;++c)in[c]=bits(f==1&&i==1?8.f:2.f);
        in[3]=i==3?0u:i==2&&f==0?0u:64u;
    }
    if(!hdr.run(4)){ std::fprintf(stderr,"rank_test fail 17\n"); return 17; }
    result=words+4+4*3*4;
    const unsigned expectedMotion[]={0,1,0,0}, expectedQuality[]={192,192,64,0};
    for(unsigned i=0;i<4;++i)
        if(result[8*i]!=expectedMotion[i]||result[8*i+1]!=expectedQuality[i]||result[8*i+7]!=i+1){ std::fprintf(stderr,"rank_test fail 18\n"); return 18; }
#ifdef HDRER_TEST_ICD
    if(!hdrer::compute_motion_tile(words,4,3)){std::fprintf(stderr,"rank_test: Vulkan motion dispatch failed\n");{ std::fprintf(stderr,"rank_test fail 19\n"); return 19; }}
    for(unsigned i=0;i<4;++i)
        if(result[8*i]!=expectedMotion[i]||result[8*i+1]!=expectedQuality[i]||result[8*i+7]!=i+1){ std::fprintf(stderr,"rank_test fail 20\n"); return 20; }
#endif
    // Compare production static HDR strips against single-row CPU reference.
    {
        constexpr unsigned W=521,H=70,N=W*H;
        std::vector<uint8_t> raw(3*N*3),valid(3*N),cpuMask(N),gpuMask(N);
        std::vector<float> cpuHDR(3*N),gpuHDR(3*N);
        float lut[768]; hdrer_frame bracket[3];
        for(unsigned i=0;i<768;++i)lut[i]=float(i/3+1)/256.f;
        for(unsigned f=0;f<3;++f){
            bracket[f]={raw.data()+3*N*f,valid.data()+N*f,3*W,W,float(1u<<f)/100.f};
            for(unsigned i=0;i<N;++i){
                valid[N*f+i]=(i%17 && (i+f)%5)?255:0;
                for(unsigned c=0;c<3;++c)raw[3*(N*f+i)+c]=(i%13==0)?255:uint8_t((i*(f+1)+c*13)%256);
            }
        }
        hdrer_merge_stats expected{},actual{};
        for(unsigned y=0;y<H;++y){
            hdrer_merge_stats row{};
            if(hdrer::merge_edited(bracket,3,W,H,y,1,lut,1,.4f,cpuHDR.data()+3*W*y,cpuMask.data()+W*y,&row,nullptr,false,2)!=HDRER_OK){ std::fprintf(stderr,"rank_test fail 13\n"); return 13; }
            expected.covered_pixels+=row.covered_pixels;
            expected.missing_channels+=row.missing_channels;
            expected.no_coherent_pixels+=row.no_coherent_pixels;
        }
        if(hdrer::merge_edited(bracket,3,W,H,0,H,lut,1,.4f,gpuHDR.data(),gpuMask.data(),&actual,nullptr,false,2)!=HDRER_OK){ std::fprintf(stderr,"rank_test fail 14\n"); return 14; }
        size_t mask_mismatch=0; for(size_t i=0;i<cpuMask.size();++i) if(cpuMask[i]!=gpuMask[i]) ++mask_mismatch;
        if(cpuMask!=gpuMask||expected.covered_pixels!=actual.covered_pixels||expected.missing_channels!=actual.missing_channels||expected.no_coherent_pixels!=actual.no_coherent_pixels||actual.motion_pixels){ std::fprintf(stderr,"rank_test fail 15 maskdiff=%zu exp{ cov=%llu miss=%llu coh=%llu } act{ cov=%llu miss=%llu coh=%llu motion=%llu }\n", mask_mismatch, (unsigned long long)expected.covered_pixels,(unsigned long long)expected.missing_channels,(unsigned long long)expected.no_coherent_pixels,(unsigned long long)actual.covered_pixels,(unsigned long long)actual.missing_channels,(unsigned long long)actual.no_coherent_pixels,(unsigned long long)actual.motion_pixels); return 15; }
        for(unsigned i=0;i<3*N;++i)if(std::abs(cpuHDR[i]-gpuHDR[i])>1e-5f*std::max(1.f,cpuHDR[i])){ std::fprintf(stderr,"rank_test fail 16\n"); return 16; }
    }
    // Motion-aware strip parity including halo boundaries and feathering.
    {
        constexpr unsigned W=521,H=70,N=W*H;
        std::vector<uint8_t> raw(9*N),valid(3*N,255),a(N),b(N);
        std::vector<float> cpu(3*N),gpu(3*N);
        hdrer_frame frames[3]; float lut[768];
        for(unsigned i=0;i<768;++i)lut[i]=float(i/3+1)/256.f;
        for(unsigned f=0;f<3;++f){
            frames[f]={raw.data()+3*N*f,valid.data()+N*f,3*W,W,float(1u<<f)};
            for(unsigned i=0;i<N;++i){
                unsigned x=i%W,y=i/W;
                unsigned v=(20+(x+y)%30)*(1u<<f)-1;
                if(f==1&&x>100&&x<160&&y>20&&y<45)v+=70;
                if(i%97==0)v=255;
                if(i%113==0)valid[f*N+i]=0;
                for(unsigned c=0;c<3;++c)raw[3*(f*N+i)+c]=uint8_t(v);
            }
        }
        for(int algorithm:{0,1})for(bool feather:{false,true}){
            hdrer_merge_stats expected{},actual{};
            for(unsigned y=0;y<H;++y){
                hdrer_merge_stats row{};
                if(hdrer::merge_edited(frames,3,W,H,y,1,lut,1,.4f,cpu.data()+3*W*y,a.data()+W*y,&row,nullptr,feather,algorithm)!=HDRER_OK){ std::fprintf(stderr,"rank_test fail 21\n"); return 21; }
                expected.covered_pixels+=row.covered_pixels;expected.motion_pixels+=row.motion_pixels;
                expected.missing_channels+=row.missing_channels;expected.no_coherent_pixels+=row.no_coherent_pixels;
            }
            if(hdrer::merge_edited(frames,3,W,H,0,H,lut,1,.4f,gpu.data(),b.data(),&actual,nullptr,feather,algorithm)!=HDRER_OK){ std::fprintf(stderr,"rank_test fail 22\n"); return 22; }
            if(a!=b||cpu!=gpu||expected.covered_pixels!=actual.covered_pixels||expected.motion_pixels!=actual.motion_pixels||expected.missing_channels!=actual.missing_channels||expected.no_coherent_pixels!=actual.no_coherent_pixels){ std::fprintf(stderr,"rank_test fail 23\n"); return 23; }
        }
    }
    Host host;
    masks[stride]=1;
    input[3*stride]=std::numeric_limits<float>::infinity();
    if(hdrer::rank_tiles(host,frames,4,w,1,h-1,HDRER_STACK_MEDIAN,gpu.data(),b.data())){ std::fprintf(stderr,"rank_test fail 4\n"); return 4; }
    if(hdrer_stack_rows(frames,4,w,h,1,h-1,0,HDRER_STACK_MEDIAN,0,
        gpu.data(),b.data())!=HDRER_NUMERIC_ERROR){ std::fprintf(stderr,"rank_test fail 5\n"); return 5; }
    puts("Rank kernels match CPU samples and coverage");
}
