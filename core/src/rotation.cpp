#include "blend_policy.h"
#include "seam_policy.h"
#include "hdrer/rotation.h"
#include <algorithm>
#include <cmath>
#include <limits>
namespace {
constexpr double pi=3.14159265358979323846;
bool dims(uint32_t w,uint32_t h){return w&&h&&w<=32766&&h<=32766&&uint64_t(w)*h<=200000000;}
bool stride(size_t n,size_t row,uint32_t h){return n>=row&&(h<=1||n<=(SIZE_MAX-row)/(h-1));}
bool rotation_ok(const double* r){
    for(int i=0;i<9;++i)if(!std::isfinite(r[i]))return false;
    for(int i=0;i<3;++i)for(int j=0;j<3;++j){
        double dot=0;for(int k=0;k<3;++k)dot+=r[k*3+i]*r[k*3+j];
        if(std::abs(dot-(i==j?1.:0.))>1e-5)return false;
    }
    double det=r[0]*(r[4]*r[8]-r[5]*r[7])-r[1]*(r[3]*r[8]-r[5]*r[6])+r[2]*(r[3]*r[7]-r[4]*r[6]);
    return std::abs(det-1.)<1e-5;
}
}
hdrer_status hdrer::rotational_seamed_rows(const hdrer_rotational_view* views,size_t count,
    hdrer_projection projection,double scale,double theta0,double v0,
    uint32_t width,uint32_t height,uint32_t first,uint32_t rows,float* output,uint8_t* coverage,const hdrer::SeamMap* seam,const hdrer_lens_distortion* distortion,const hdrer::Sampling* sampling){
    if(!views||!output||!coverage||count<1||count>16||!dims(width,height)||
       !rows||rows>128||first>=height||rows>height-first||
       (projection!=HDRER_SPHERICAL&&projection!=HDRER_CYLINDRICAL)||
       !std::isfinite(scale)||scale<=0||!std::isfinite(theta0)||!std::isfinite(v0)||
       !std::isfinite(width/scale)||width/scale>2*pi+1e-8||
       !std::isfinite(v0+height/scale))return HDRER_INVALID_ARGUMENT;
    if(projection==HDRER_SPHERICAL&&(v0< -pi/2-1e-8||v0+height/scale>pi/2+1e-8))
        return HDRER_INVALID_ARGUMENT;
    for(size_t i=0;i<count;++i){
        const auto& a=views[i];
        if(distortion){const auto& d=distortion[i];for(double v:{d.k1,d.k2,d.p1,d.p2,d.k3})if(!std::isfinite(v))return HDRER_INVALID_ARGUMENT;}
        if(!a.bgr||!a.mask||!dims(a.width,a.height)||!stride(a.bgr_stride,size_t(a.width)*3,a.height)||
            !stride(a.mask_stride,a.width,a.height)||!std::isfinite(a.fx)||!std::isfinite(a.fy)||
            a.fx<=0||a.fy<=0||!std::isfinite(a.cx)||!std::isfinite(a.cy)||!rotation_ok(a.rotation))
            return HDRER_INVALID_ARGUMENT;
    }
    for(uint32_t y=0;y<rows;++y){
        double v=(double(first+y)+.5)/scale+v0;
        double vertical=projection==HDRER_SPHERICAL?std::sin(v):v;
        double radial=projection==HDRER_SPHERICAL?std::cos(v):1.;
        for(uint32_t x=0;x<width;++x){
            double theta=(double(x)+.5)/scale+theta0;
            double world[3]={radial*std::sin(theta),vertical,radial*std::cos(theta)};
            hdrer::BlendSample samples[16];size_t used=0;
            for(size_t i=0;i<count;++i){
                const auto& a=views[i];
                auto project=[&](const double* ray,double& sx,double& sy){
                    double camera[3]={};
                    for(int j=0;j<3;++j)for(int k=0;k<3;++k)camera[j]+=a.rotation[k*3+j]*ray[k];
                    if(camera[2]<=1e-10)return false;
                    double nx=camera[0]/camera[2],ny=camera[1]/camera[2];
                    if(distortion){
                        const auto& d=distortion[i];double r2=nx*nx+ny*ny;
                        double radial=1+r2*(d.k1+r2*(d.k2+r2*d.k3));
                        if(!std::isfinite(radial)||radial<=0)return false;
                        double dx=nx*radial+2*d.p1*nx*ny+d.p2*(r2+2*nx*nx);
                        double dy=ny*radial+d.p1*(r2+2*ny*ny)+2*d.p2*nx*ny;
                        nx=dx;ny=dy;
                    }
                    sx=a.fx*nx+a.cx;sy=a.fy*ny+a.cy;
                    return std::isfinite(sx)&&std::isfinite(sy)&&sx>=0&&sy>=0&&sx<=a.width-1.&&sy<=a.height-1.;
                };
                double sx=0,sy=0;bool used_warp=false;
                if(sampling){
                    auto d=sampling->offset(i,x,first+y);
                    if(d[0]||d[1]){
                        double t=theta+d[0]/scale,z=v+d[1]/scale;
                        if(projection!=HDRER_SPHERICAL||(z>=-pi/2&&z<=pi/2)){
                            double r=projection==HDRER_SPHERICAL?std::cos(z):1.;
                            double corrected[3]={r*std::sin(t),projection==HDRER_SPHERICAL?std::sin(z):z,r*std::cos(t)};
                            used_warp=project(corrected,sx,sy)&&a.mask[size_t(std::lround(sy))*a.mask_stride+size_t(std::lround(sx))];
                        }
                    }
                }
                if(!used_warp&&!project(world,sx,sy))continue;
                uint32_t x0=uint32_t(std::floor(sx)),y0=uint32_t(std::floor(sy));
                double dx=sx-x0,dy=sy-y0,local[3]={},valid=0;
                for(uint32_t j=0;j<2;++j)for(uint32_t k=0;k<2;++k){
                    uint32_t xx=x0+k,yy=y0+j;
                    double w=(k?dx:1-dx)*(j?dy:1-dy);
                    if(w<=0||xx>=a.width||yy>=a.height||!a.mask[size_t(yy)*a.mask_stride+xx])continue;
                    const float* p=a.bgr+size_t(yy)*a.bgr_stride+size_t(xx)*3;
                    for(int c=0;c<3;++c){if(!std::isfinite(p[c])||p[c]<0)return HDRER_NUMERIC_ERROR;local[c]+=w*p[c];}
                    valid+=w;
                }
                if(valid<=1e-8)continue;
                double feather=std::min({sx+1,sy+1,a.width-sx,a.height-sy,64.});
                auto& sample=samples[used++];
                for(int c=0;c<3;++c)sample.color[c]=local[c]/valid;
                sample.weight=valid*feather;sample.source=unsigned(i+1);
            }
            size_t p=size_t(y)*width+x;coverage[p]=used?1:0;
            hdrer::robust_blend(samples,used,output+p*3,seam?seam->at(x,first+y):0);
        }
    }
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_rotation_blend_rows(const hdrer_rotational_view* v,size_t n,hdrer_projection p,double scale,double theta0,double v0,uint32_t w,uint32_t h,uint32_t first,uint32_t rows,float* out,uint8_t* mask){return hdrer::rotational_seamed_rows(v,n,p,scale,theta0,v0,w,h,first,rows,out,mask,nullptr);}

extern "C" hdrer_status hdrer_rotation_blend_distorted_rows(const hdrer_rotational_view* v,const hdrer_lens_distortion* d,size_t n,hdrer_projection p,double scale,double theta0,double v0,uint32_t w,uint32_t h,uint32_t first,uint32_t rows,float* out,uint8_t* mask){
    if(!d)return HDRER_INVALID_ARGUMENT;
    return hdrer::rotational_seamed_rows(v,n,p,scale,theta0,v0,w,h,first,rows,out,mask,nullptr,d);
}
