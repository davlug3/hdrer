#include "hdrer/rotation.h"
#include <math.h>
#include <stdio.h>
#define CHECK(e) do { if(!(e)){fprintf(stderr,"failed: %s\n",#e);return 1;} } while(0)
int main(void){
    float image[27];uint8_t mask[9];
    for(int i=0;i<9;++i){image[i*3]=i;image[i*3+1]=2*i;image[i*3+2]=3*i;mask[i]=1;}
    hdrer_rotational_view view={image,mask,3,3,9,3,2,2,1,1,{1,0,0,0,1,0,0,0,1}};
    float out[9];uint8_t valid[3];
    CHECK(hdrer_rotation_blend_rows(&view,1,HDRER_SPHERICAL,10,-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==1&&fabsf(out[0]-4)<1e-5f&&fabsf(out[2]-12)<1e-5f);
    CHECK(hdrer_rotation_blend_rows(&view,1,HDRER_CYLINDRICAL,10,-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==1&&fabsf(out[1]-8)<1e-5f);
    CHECK(hdrer_rotation_blend_rows(&view,1,HDRER_SPHERICAL,10,3.141592653589793-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==0&&out[0]==0);
    mask[4]=0;
    CHECK(hdrer_rotation_blend_rows(&view,1,HDRER_SPHERICAL,10,-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==0);
    mask[4]=1;
    view.rotation[0]=0;view.rotation[2]=1;view.rotation[6]=-1;view.rotation[8]=0;
    CHECK(hdrer_rotation_blend_rows(&view,1,HDRER_SPHERICAL,10,1.5707963267948966-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==1&&fabsf(out[0]-4)<1e-5f);
    // An inconsistent bright observation must not create a ghost average.
    float other[27];for(int i=0;i<27;++i)other[i]=image[i]*10;
    hdrer_rotational_view pair[2]={view,view};pair[1].bgr=other;
    CHECK(hdrer_rotation_blend_rows(pair,2,HDRER_SPHERICAL,10,1.5707963267948966-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==1&&fabsf(out[0]-4)<1e-5f);
    hdrer_rotational_view lens=view;
    lens.rotation[0]=1;lens.rotation[2]=0;lens.rotation[6]=0;lens.rotation[8]=1;
    hdrer_lens_distortion d={.5,0,0,0,0};
    // At normalized x=.25, the radial scale is 1.03125.
    CHECK(hdrer_rotation_blend_distorted_rows(&lens,&d,1,HDRER_CYLINDRICAL,10,atan(.25)-.05,-.05,1,1,0,1,out,valid)==HDRER_OK);
    CHECK(valid[0]==1&&fabsf(out[0]-4.515625f)<1e-5f);
    d.k1=NAN;
    CHECK(hdrer_rotation_blend_distorted_rows(&lens,&d,1,HDRER_CYLINDRICAL,10,0,0,1,1,0,1,out,valid)==HDRER_INVALID_ARGUMENT);
    view.rotation[0]=2;
    CHECK(hdrer_rotation_blend_rows(&view,1,HDRER_SPHERICAL,10,-.05,-.05,1,1,0,1,out,valid)==HDRER_INVALID_ARGUMENT);
    return 0;
}
