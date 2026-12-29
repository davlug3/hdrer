#include "../src/consensus_anchor.h"
#include "../src/match_peak.h"
#include "../src/photo_edits.h"
#include <cmath>
#include <cstdlib>
#include <vector>
#include <iostream>

int main(){
    constexpr unsigned w=17,h=11,cx=8,cy=5;
    std::vector<uint8_t> a(w*h*3,60),b(w*h*3,126),mask(w*h,255);
    std::vector<float> lut(768);
    for(unsigned i=0;i<256;++i)for(unsigned k=0;k<3;++k)
        lut[i*3+k]=std::max(1e-6f,float(i)/255.f);
    for(int k=0;k<3;++k){b[(cy*w+cx)*3+k]=210;b[(cy*w+cx-3)*3+k]=150;}
    hdrer_frame frames[2]={{a.data(),mask.data(),w*3,w,1},{b.data(),mask.data(),w*3,w,2}};
    std::vector<float> baseline(w*h*3),quality(w*h*3),strip(w*h*3);
    std::vector<uint8_t> m0(w*h),m1(w*h),m2(w*h);
    hdrer_merge_stats s0{},s1{};
    auto run=[&](unsigned first,unsigned rows,float* out,uint8_t* valid,bool feather,hdrer_merge_stats* stats){
        return hdrer::merge_edited(frames,2,w,h,first,rows,lut.data(),0,.4f,out,valid,stats,nullptr,feather)==HDRER_OK;
    };
    if(!run(0,h,baseline.data(),m0.data(),false,&s0)||
       !run(0,h,quality.data(),m1.data(),true,&s1))return 1;
    for(unsigned y=0;y<h;y+=3)
        if(!run(y,std::min(3u,h-y),strip.data()+y*w*3,m2.data()+y*w,true,nullptr))return 2;
    auto idx=[](unsigned x,unsigned y){return (y*w+x)*3;};
    if(m0!=m1||m1!=m2||strip!=quality||s0.motion_pixels!=s1.motion_pixels)return 3;
    for(auto x:{cx-1,cx,cx+1,cx-3,cx+5})
        if(quality[idx(x,cy)]!=baseline[idx(x,cy)])return 4;
    if(!(quality[idx(cx+3,cy)]>quality[idx(cx+2,cy)]&&
         quality[idx(cx+2,cy)]>baseline[idx(cx+2,cy)]&&
         quality[idx(cx+3,cy)]<quality[idx(cx+5,cy)]))return 5;
    // A reference-only moving object must not defeat two consistent exposures.
    std::vector<uint8_t> c(w*h*3,180);
    std::fill(b.begin(),b.end(),120);
    for(int k=0;k<3;++k)a[idx(cx,cy)+k]=210;
    hdrer_frame bracket[3]={{a.data(),mask.data(),w*3,w,1},
        {b.data(),mask.data(),w*3,w,2},{c.data(),mask.data(),w*3,w,3}};
    auto merge=[&](int algorithm,std::vector<float>& out,std::vector<uint8_t>& valid){
        return hdrer::merge_edited(bracket,3,w,h,0,h,lut.data(),0,.4f,
            out.data(),valid.data(),nullptr,nullptr,true,algorithm)==HDRER_OK;
    };
    if(!merge(0,baseline,m0)||!merge(1,quality,m1)||!merge(2,strip,m2))return 6;
    const auto center=idx(cx,cy);
    if(std::abs(quality[center]-60.f/255.f)>1e-5f||
        !(baseline[center]>strip[center]&&strip[center]>quality[center])||m0!=m1||m1!=m2)return 7;
    // Tied two-frame evidence keeps the preferred observation.
    if(hdrer::merge_edited(bracket,2,w,h,0,h,lut.data(),0,.4f,
        strip.data(),m2.data(),nullptr,nullptr,true,1)!=HDRER_OK||
        std::abs(strip[center]-baseline[center])>1e-6f)return 8;
    // A moving edge agrees with two intermediate samples but the
    // intermediate samples agree with every exposure. Prefer the latter.
    uint8_t pixels[5][3]{},ok[5]={255,255,255,255,255};
    hdrer_frame stack[5]{};
    const int levels[]={60,96,144,160,200};
    for(int i=0;i<5;++i){
        for(auto& v:pixels[i])v=levels[i];
        stack[i]={pixels[i],ok+i,3,1,float(i+1)};
    }
    auto check=[&](float expected){
        return hdrer::merge_edited(stack,5,1,1,0,1,lut.data(),0,.4f,
            strip.data(),m2.data(),nullptr,nullptr,true,1)==HDRER_OK&&
            m2[0]&&std::abs(strip[0]-expected/255.f)<1e-6f;
    };
    if(!check(48))return 9;
    ok[3]=ok[4]=0;
    // With both conflicting observations masked, normal fusion resumes.
    if(hdrer::merge_edited(stack,5,1,1,0,1,lut.data(),0,.4f,
        baseline.data(),m0.data(),nullptr,nullptr,true,0)!=HDRER_OK||
        !check(baseline[0]*255.f))return 10;
    int calls=0;
    auto chosen=hdrer::majority_anchor(250,249,[](size_t){return true;},
        [&](size_t i,size_t j){++calls;return i!=249&&j!=249;},
        [](size_t i){return i;});
    if(chosen!=248||calls!=250*249/2)return 11;

    float scores[9][9]{};
    auto peak=[&](int x){
        return hdrer::reliable_peak(x,4,4,.94,
            [&](int y,int col){return scores[y][col];});
    };
    scores[4][5]=.93f; // Adjacent subpixel shoulder.
    if(!peak(4)||peak(8))return 12;
    scores[4][1]=.92f; // Distant repeat in the reverse search.
    if(peak(4))return 13;
    std::cout<<"Handheld motion: core preserved, compatible outer transition feathered, strip parity\n";
}
