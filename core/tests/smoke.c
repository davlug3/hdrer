#include "hdrer/core.h"
#include <math.h>
#include <stdio.h>
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr,"failed: %s\n",#expr); return 1; } } while (0)
int main(void) {
    float lut[768];
    for (int i=0;i<256;++i) for(int c=0;c<3;++c)lut[i*3+c]=(i?i:1)/255.f;
    uint8_t a[]={64,64,64,64,64,64},b[]={128,128,128,128,128,128},mask[]={1,0};
    hdrer_frame frames[]={{a,mask,6,2,.5f},{b,mask,6,2,1.f}};
    float hdr[6];
    uint8_t coverage[2];
    uint16_t preview[6];
    hdrer_merge_stats stats;
    CHECK(hdrer_core_abi_version()==1);
    CHECK(hdrer_merge_rows(frames,2,2,1,0,1,lut,0,.4f,hdr,coverage,&stats)==HDRER_OK);
    CHECK(fabsf(hdr[0]-128.f/255.f)<1e-5f);
    CHECK(coverage[0]==1&&coverage[1]==0&&hdr[3]==0);
    CHECK(stats.covered_pixels==1&&stats.motion_pixels==0);
    CHECK(hdrer_tone_u16(hdr,coverage,2,hdr[0],0,preview)==HDRER_OK);
    CHECK(preview[0]>30200&&preview[0]<30300&&preview[3]==0);
    CHECK(hdrer_merge_rows(frames,2,2,1,1,1,lut,0,.4f,hdr,coverage,&stats)==HDRER_INVALID_ARGUMENT);
    return 0;
}
