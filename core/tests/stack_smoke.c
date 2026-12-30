#include "hdrer/stack.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define CHECK(e) do { if(!(e)){fprintf(stderr,"failed: %s\n",#e);return 1;} } while(0)
int main(void) {
    float a[]={9,9,9, 2,4,6}, b[]={1,2,3, 4,6,8}, c[]={1,2,3, 6,8,10};
    uint8_t yes[]={1,1}, no[]={0,0};
    hdrer_stack_frame f[]={{a,yes,6,2},{b,yes,6,2},{c,yes,6,2}};
    float out[6]; uint8_t mask[2];
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_MAJORITY,.01f,out,mask)==HDRER_OK);
    CHECK(out[0]==1 && out[1]==2 && out[2]==3 && out[3]==2 && mask[1]==1);
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_CLEAN_PLATE,.01f,out,mask)==HDRER_OK);
    CHECK(out[0]==1 && out[3]==2);
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_AVERAGE,0,out,mask)==HDRER_OK);
    CHECK(fabsf(out[0]-11.f/3)<1e-6f && out[3]==4 && out[5]==8);
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_ADD,0,out,mask)==HDRER_OK);
    CHECK(out[0]==11 && out[3]==12 && out[5]==24);
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_LIGHTEN,0,out,mask)==HDRER_OK);
    CHECK(out[0]==9 && out[3]==6);
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_DARKEN,0,out,mask)==HDRER_OK);
    CHECK(out[0]==1 && out[3]==2);
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_MEDIAN,0,out,mask)==HDRER_OK);
    CHECK(out[0]==1 && out[3]==4 && out[5]==8);
    float d[]={.01f,.01f,.01f,.25f,.25f,.25f}, e[]={.25f,.25f,.25f,.5f,.5f,.5f}, g[]={.99f,.99f,.99f,.5f,.5f,.5f};
    hdrer_stack_frame exposure[]={{d,yes,6,2},{e,yes,6,2},{g,yes,6,2}};
    CHECK(hdrer_stack_rows(exposure,3,2,1,0,1,0,HDRER_STACK_WELL_EXPOSED,0,out,mask)==HDRER_OK);
    CHECK(out[0]>.20f && out[0]<.40f);
    CHECK(hdrer_stack_rows(exposure,3,2,1,0,1,0,HDRER_STACK_SCREEN,0,out,mask)==HDRER_OK);
    CHECK(fabsf(out[3]-.8125f)<1e-6f);
    f[1].mask=no;f[2].mask=no;
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_MAJORITY,0,out,mask)==HDRER_OK);
    CHECK(out[0]==9);
    f[0].mask=no;
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_AVERAGE,0,out,mask)==HDRER_OK);
    CHECK(mask[0]==0 && out[0]==0);
    CHECK(hdrer_stack_rows(f,3,2,1,1,1,0,HDRER_STACK_AVERAGE,0,out,mask)==HDRER_INVALID_ARGUMENT);
    /* Threaded path: large strips (>=65536 px) split across bounded workers
       must be bitwise deterministic and equal to the per-pixel average. */
    {
        enum { W=512, H=256 };
        float *fa=malloc((size_t)W*H*3*sizeof(float));
        uint8_t *all=malloc((size_t)W*H);
        float *o1=malloc((size_t)W*H*3*sizeof(float));
        float *o2=malloc((size_t)W*H*3*sizeof(float));
        uint8_t *m1=malloc((size_t)W*H), *m2=malloc((size_t)W*H);
        CHECK(fa&&all&&o1&&o2&&m1&&m2);
        memset(all,1,(size_t)W*H);
        for(size_t i=0;i<(size_t)W*H*3;++i) fa[i]=((i*2654435761u)>>8 & 1023)/1024.f;
        float *fb=malloc((size_t)W*H*3*sizeof(float));
        float *fc=malloc((size_t)W*H*3*sizeof(float));
        CHECK(fb&&fc);
        for(size_t i=0;i<(size_t)W*H*3;++i){ fb[i]=1.f-fa[i]; fc[i]=.5f; }
        hdrer_stack_frame big[]={{fa,all,W*3,W},{fb,all,W*3,W},{fc,all,W*3,W}};
        for(int run=0;run<2;++run){
            float *o=run?o2:o1; uint8_t *mm=run?m2:m1;
            CHECK(hdrer_stack_rows(big,3,W,H,0,128,0,HDRER_STACK_AVERAGE,0,o,mm)==HDRER_OK);
            CHECK(hdrer_stack_rows(big,3,W,H,128,128,0,HDRER_STACK_AVERAGE,0,o+(size_t)128*W*3,mm+(size_t)128*W)==HDRER_OK);
        }
        CHECK(memcmp(o1,o2,(size_t)W*H*3*sizeof(float))==0);
        CHECK(memcmp(m1,m2,(size_t)W*H)==0);
        for(size_t i=0;i<(size_t)W*H*3;i+=997){
            float expected=(fa[i]+fb[i]+fc[i])/3.f;
            CHECK(fabsf(o1[i]-expected)<1e-6f);
        }
        free(fa);free(fb);free(fc);free(all);free(o1);free(o2);free(m1);free(m2);
    }
    return 0;
}
