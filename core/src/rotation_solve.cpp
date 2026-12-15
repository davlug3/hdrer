#include "hdrer/rotation_solve.h"
#include <opencv2/core.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/calib3d.hpp>
#include <algorithm>
#include <cmath>
#include <limits>
#include <vector>
#include <new>
namespace {
using M=cv::Matx33d;using V=cv::Vec3d;
constexpr double pi=3.14159265358979323846;
struct Feature {std::vector<cv::KeyPoint> points;cv::Mat desc;double sx,sy;};
bool dims(uint32_t w,uint32_t h){return w&&h&&w<=32766&&h<=32766&&uint64_t(w)*h<=200000000;}
bool valid(const hdrer_rotation_camera& c){
    if(!dims(c.width,c.height)||!std::isfinite(c.fx)||!std::isfinite(c.fy)||c.fx<=0||c.fy<=0||!std::isfinite(c.cx)||!std::isfinite(c.cy))return false;
    M R(c.rotation);for(double v:R.val)if(!std::isfinite(v))return false;
    return cv::norm(R.t()*R-M::eye())<1e-5&&std::abs(cv::determinant(R)-1)<1e-5;
}
V unit(V v){return v/cv::norm(v);}
double angle(V a,V b){return std::acos(std::clamp(a.dot(b),-1.,1.));}
M nearest_rotation(M h){
    cv::SVD svd(cv::Mat(h),cv::SVD::FULL_UV);
    M u,v;std::copy_n(svd.u.ptr<double>(),9,u.val);std::copy_n(svd.vt.ptr<double>(),9,v.val);
    M d=M::eye();d(2,2)=cv::determinant(u*v)<0?-1:1;
    return u*d*v;
}
Feature extract(const hdrer_panorama_reference& ref){
    cv::Mat raw(int(ref.height),int(ref.width),CV_8UC3,const_cast<uint8_t*>(ref.bgr),ref.stride),small,gray;
    double s=std::min(1.,1000./std::max(ref.width,ref.height));
    cv::resize(raw,small,cv::Size(std::max(1,int(std::round(ref.width*s))),std::max(1,int(std::round(ref.height*s)))),0,0,cv::INTER_AREA);
    cv::cvtColor(small,gray,cv::COLOR_BGR2GRAY);cv::createCLAHE(2.,cv::Size(8,8))->apply(gray,gray);
    Feature f;f.sx=double(gray.cols)/ref.width;f.sy=double(gray.rows)/ref.height;
    cv::SIFT::create(3000,3,.025)->detectAndCompute(gray,cv::noArray(),f.points,f.desc);
    for(int i=0;i<f.desc.rows;++i){float* p=f.desc.ptr<float>(i);float sum=0;for(int j=0;j<f.desc.cols;++j)sum+=p[j];for(int j=0;j<f.desc.cols;++j)p[j]=std::sqrt(p[j]/std::max(sum,1e-12f));}
    return f;
}
std::vector<int> matches(const cv::Mat& a,const cv::Mat& b){
    std::vector<int> out(a.rows,-1);std::vector<std::vector<cv::DMatch>> pairs;
    cv::BFMatcher(cv::NORM_L2).knnMatch(a,b,pairs,2);
    for(auto& p:pairs)if(p.size()==2&&p[0].distance<.75f*p[1].distance)out[p[0].queryIdx]=p[0].trainIdx;
    return out;
}
struct Edge{size_t a,b;M r;double weight;};
bool estimate(const Feature& a,const Feature& b,const hdrer_rotation_camera& ca,const hdrer_rotation_camera& cb,Edge& e){
    if(a.desc.rows<2||b.desc.rows<2)return false;
    auto ab=matches(a.desc,b.desc),ba=matches(b.desc,a.desc);
    std::vector<cv::Point2f> x,y;
    for(size_t i=0;i<ab.size();++i)if(ab[i]>=0&&ba[ab[i]]==int(i)){x.push_back(b.points[ab[i]].pt);y.push_back(a.points[i].pt);}
    if(x.size()<16)return false;
    cv::Mat mask,H=cv::findHomography(x,y,cv::RANSAC,2.5,mask);
    if(H.empty()||mask.empty())return false;
    M covariance=M::zeros();std::vector<V> rays_a,rays_b;std::vector<cv::Point2f> hull_a,hull_b,in_a,in_b;
    for(size_t i=0;i<x.size();++i)if(mask.ptr<uint8_t>()[i]){
        auto u=unit(V((y[i].x/a.sx-ca.cx)/ca.fx,(y[i].y/a.sy-ca.cy)/ca.fy,1));
        auto v=unit(V((x[i].x/b.sx-cb.cx)/cb.fx,(x[i].y/b.sy-cb.cy)/cb.fy,1));
        rays_a.push_back(u);rays_b.push_back(v);in_a.push_back(y[i]);in_b.push_back(x[i]);
        for(int j=0;j<3;++j)for(int k=0;k<3;++k)covariance(j,k)+=u[j]*v[k];
    }
    if(rays_a.size()<16||rays_a.size()*2<x.size())return false;
    cv::convexHull(in_a,hull_a);cv::convexHull(in_b,hull_b);
    double area=std::min(cv::contourArea(hull_a)/(ca.width*double(ca.height)*a.sx*a.sy),cv::contourArea(hull_b)/(cb.width*double(cb.height)*b.sx*b.sy));
    if(area<.035)return false;
    M R=nearest_rotation(covariance);std::vector<double> errors;
    for(size_t i=0;i<rays_a.size();++i)errors.push_back(angle(rays_a[i],R*rays_b[i]));
    std::sort(errors.begin(),errors.end());
    if(errors[errors.size()/2]>.009||errors[errors.size()*9/10]>.025)return false;
    e.r=R;e.weight=area*rays_a.size();return true;
}
}
extern "C" hdrer_status hdrer_rotation_solve(const hdrer_panorama_reference* refs,const double* focal,size_t count,hdrer_rotation_camera* cameras,double* loop){
    if(!refs||!focal||!cameras||!loop||count<2||count>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<Feature> features;std::vector<hdrer_rotation_camera> c;
        for(size_t i=0;i<count;++i){
            auto& r=refs[i];
            if(!r.bgr||!dims(r.width,r.height)||r.stride<size_t(r.width)*3||(r.height>1&&r.stride>(SIZE_MAX-size_t(r.width)*3)/(r.height-1))||!std::isfinite(focal[i])||focal[i]<=0)return HDRER_INVALID_ARGUMENT;
            c.push_back({r.width,r.height,focal[i],focal[i],(r.width-1)*.5,(r.height-1)*.5,{1,0,0,0,1,0,0,0,1}});
            features.push_back(extract(r));
        }
        std::vector<Edge> edges;
        for(size_t i=0;i<count;++i)for(size_t j=i+1;j<count;++j){
            Edge e{i,j,M::eye(),0};if(estimate(features[i],features[j],c[i],c[j],e))edges.push_back(e);
        }
        std::stable_sort(edges.begin(),edges.end(),[](const Edge& a,const Edge& b){return a.weight>b.weight;});
        std::vector<M> rotations(count,M::eye());std::vector<bool> known(count,false);known[0]=true;
        for(size_t i=1;i<count;++i){
            auto e=std::find_if(edges.begin(),edges.end(),[&](const Edge& x){return known[x.a]!=known[x.b];});
            if(e==edges.end())return HDRER_NUMERIC_ERROR;
            if(known[e->a]){rotations[e->b]=rotations[e->a]*e->r;known[e->b]=true;}
            else{rotations[e->a]=rotations[e->b]*e->r.t();known[e->a]=true;}
        }
        double worst=0;
        for(auto& e:edges){
            M error=rotations[e.a]*e.r*rotations[e.b].t();
            double a=std::acos(std::clamp((error(0,0)+error(1,1)+error(2,2)-1)*.5,-1.,1.));
            worst=std::max(worst,a);
        }
        if(worst>.035)return HDRER_NUMERIC_ERROR;
        for(size_t i=0;i<count;++i){M R=nearest_rotation(rotations[i]);std::copy_n(R.val,9,c[i].rotation);}
        std::copy(c.begin(),c.end(),cameras);*loop=worst;return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_rotation_bounds(const hdrer_rotation_camera* cameras,size_t count,hdrer_projection projection,double scale,uint64_t max_pixels,hdrer_rotation_canvas* canvas){
    if(!cameras||!canvas||count<1||count>16||!std::isfinite(scale)||scale<=0||!max_pixels||max_pixels>200000000||(projection!=HDRER_SPHERICAL&&projection!=HDRER_CYLINDRICAL))return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<double> longitude;double low=1e100,high=-1e100;
        for(size_t i=0;i<count;++i){
            auto& c=cameras[i];if(!valid(c))return HDRER_INVALID_ARGUMENT;M R(c.rotation);
            // Reject cameras containing either pole: longitude bounds become ambiguous.
            for(double sign:{-1.,1.}){V p=R.t()*V(0,sign,0);if(p[2]>0){double x=c.fx*p[0]/p[2]+c.cx,y=c.fy*p[1]/p[2]+c.cy;if(x>=0&&x<=c.width-1&&y>=0&&y<=c.height-1)return HDRER_NUMERIC_ERROR;}}
            for(int edge=0;edge<4;++edge)for(int k=0;k<=512;++k){
                double t=k/512.,x=edge<2?t*(c.width-1):(edge==2?0:c.width-1),y=edge>=2?t*(c.height-1):(edge==0?0:c.height-1);
                V p=R*V((x-c.cx)/c.fx,(y-c.cy)/c.fy,1);
                double radius=std::hypot(p[0],p[2]);if(radius<1e-8)return HDRER_NUMERIC_ERROR;
                double theta=std::atan2(p[0],p[2]);if(theta<0)theta+=2*pi;
                longitude.push_back(theta);double v=projection==HDRER_SPHERICAL?std::atan2(p[1],radius):p[1]/radius;
                low=std::min(low,v);high=std::max(high,v);
            }
        }
        std::sort(longitude.begin(),longitude.end());double gap=0,start=0;
        for(size_t i=0;i<longitude.size();++i){double next=i+1<longitude.size()?longitude[i+1]:longitude[0]+2*pi;double d=next-longitude[i];if(d>gap){gap=d;start=next;}}
        if(gap<.1)return HDRER_NUMERIC_ERROR;
        // Two-pixel conservative padding for sampled partial-view bounds.
        double theta0=start-2/scale,v0=low-2/scale,end=high+2/scale;
        if(projection==HDRER_SPHERICAL){v0=std::max(v0,-pi/2);end=std::min(end,pi/2);}
        double w=std::ceil((2*pi-gap)*scale+4),h=std::ceil((end-v0)*scale);
        if(projection==HDRER_SPHERICAL&&v0+h/scale>pi/2)h=std::floor((pi/2-v0)*scale);
        if(w<1||h<1||w>32766||h>32766||w*h>max_pixels||w/scale>2*pi)return HDRER_INVALID_ARGUMENT;
        *canvas={uint32_t(w),uint32_t(h),scale,theta0,v0};return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}
