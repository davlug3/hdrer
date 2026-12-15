#include "hdrer/stack.h"
#include <math.h>
#include <stdio.h>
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
    f[1].mask=no;f[2].mask=no;
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_MAJORITY,0,out,mask)==HDRER_OK);
    CHECK(out[0]==9);
    f[0].mask=no;
    CHECK(hdrer_stack_rows(f,3,2,1,0,1,0,HDRER_STACK_AVERAGE,0,out,mask)==HDRER_OK);
    CHECK(mask[0]==0 && out[0]==0);
    CHECK(hdrer_stack_rows(f,3,2,1,1,1,0,HDRER_STACK_AVERAGE,0,out,mask)==HDRER_INVALID_ARGUMENT);
    return 0;
}
