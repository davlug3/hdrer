#include "blend_policy.h"
#include "seam_policy.h"
#include "hdrer/panorama.h"
#include <opencv2/core.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/calib3d.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cmath>
#include <limits>
#include <new>
#include <vector>

namespace {
using H=cv::Matx33d;
using P=cv::Point2d;
constexpr uint64_t limit=200000000;
bool dims(uint32_t w,uint32_t h){return w&&h&&w<=32766&&h<=32766&&uint64_t(w)*h<=limit;}
bool stride_ok(size_t stride,size_t row,uint32_t height){
    return stride>=row&&(height<=1||stride<=(SIZE_MAX-row)/(height-1));
}
bool finite(const H& h){for(double v:h.val)if(!std::isfinite(v))return false;return true;}
bool inverse(const H& h,H& inv){if(!finite(h)||!cv::invert(h,inv,cv::DECOMP_LU))return false;return finite(inv);}
bool normalize(H& h){if(!finite(h)||std::abs(h(2,2))<1e-12)return false;h*=1./h(2,2);return finite(h);}
bool project(const H& h,P p,P& q){
    auto v=h*cv::Vec3d(p.x,p.y,1.);
    if(!std::isfinite(v[2])||std::abs(v[2])<1e-12)return false;
    q=P(v[0]/v[2],v[1]/v[2]);
    return std::isfinite(q.x)&&std::isfinite(q.y);
}
H diagonal(double x,double y){return H(x,0,0,0,y,0,0,0,1);}
bool quality(const H& h,cv::Size source,cv::Size target,double& score){
    H n=diagonal(1./target.width,1./target.height)*h*diagonal(source.width,source.height);
    double low=1e100,high=0,anisotropy=1,zmin=1e100,zmax=0;
    int sign=0;
    for(int y=0;y<5;++y)for(int x=0;x<5;++x){
        auto v=n*cv::Vec3d(x*.25,y*.25,1.);
        double z=v[2];
        if(!std::isfinite(z)||std::abs(z)<1e-12)return false;
        int s=z>0?1:-1;if(sign&&s!=sign)return false;sign=s;
        zmin=std::min(zmin,std::abs(z));zmax=std::max(zmax,std::abs(z));
        double u=v[0]/z,t=v[1]/z;
        double a=(n(0,0)-u*n(2,0))/z,b=(n(0,1)-u*n(2,1))/z;
        double c=(n(1,0)-t*n(2,0))/z,d=(n(1,1)-t*n(2,1))/z;
        double det=a*d-b*c,trace=a*a+b*b+c*c+d*d;
        if(!(det>0)||!std::isfinite(trace))return false;
        double hi=std::sqrt((trace+std::sqrt(std::max(0.,trace*trace-4*det*det)))*.5);
        double lo=det/hi;
        low=std::min(low,lo);high=std::max(high,hi);anisotropy=std::max(anisotropy,hi/lo);
    }
    if(zmax/zmin>4||low<.20||high>5||anisotropy>4||high/low>12)return false;
    score=std::max(std::abs(std::log(low)),std::abs(std::log(high)))+std::log(anisotropy);
    return std::isfinite(score);
}
struct Features{
    cv::Size size,proxy;
    H scale;
    std::vector<cv::KeyPoint> keys;
    cv::Mat descriptors;
};
Features features(const hdrer_panorama_reference& r){
    Features f;f.size=cv::Size(r.width,r.height);
    cv::Mat image(f.size,CV_8UC3,const_cast<uint8_t*>(r.bgr),r.stride),small,gray;
    double ratio=std::min(1.,1400./std::max(r.width,r.height));
    cv::resize(image,small,cv::Size(std::max(1,int(std::round(r.width*ratio))),std::max(1,int(std::round(r.height*ratio)))),0,0,cv::INTER_AREA);
    cv::cvtColor(small,gray,cv::COLOR_BGR2GRAY);
    cv::createCLAHE(2.,cv::Size(8,8))->apply(gray,gray);
    f.proxy=gray.size();f.scale=diagonal(double(gray.cols)/r.width,double(gray.rows)/r.height);
    cv::SIFT::create(4000,3,.025)->detectAndCompute(gray,cv::noArray(),f.keys,f.descriptors);
    for(int y=0;y<f.descriptors.rows;++y){
        auto* p=f.descriptors.ptr<float>(y);float sum=0;
        for(int x=0;x<f.descriptors.cols;++x)sum+=p[x];
        for(int x=0;x<f.descriptors.cols;++x)p[x]=std::sqrt(p[x]/std::max(sum,1e-12f));
    }
    return f;
}
std::vector<int> matches(const cv::Mat& a,const cv::Mat& b){
    std::vector<int> result(a.rows,-1);
    std::vector<std::vector<cv::DMatch>> pairs;
    cv::BFMatcher(cv::NORM_L2).knnMatch(a,b,pairs,2);
    for(auto& pair:pairs)if(pair.size()==2&&pair[0].distance<.78f*pair[1].distance)
        result[pair[0].queryIdx]=pair[0].trainIdx;
    return result;
}
struct Edge{size_t a,b;H transform;double confidence;};
bool match(const Features& a,const Features& b,Edge& e){
    if(a.descriptors.rows<2||b.descriptors.rows<2)return false;
    auto ba=matches(b.descriptors,a.descriptors),ab=matches(a.descriptors,b.descriptors);
    std::vector<cv::Point2f> src,dst;
    for(size_t i=0;i<ba.size();++i)if(ba[i]>=0&&ab[ba[i]]==int(i)){
        src.push_back(b.keys[i].pt);dst.push_back(a.keys[ba[i]].pt);
    }
    if(src.size()<16)return false;
    cv::Mat mask,M=cv::findHomography(src,dst,cv::RANSAC,3.,mask);
    if(M.empty()||mask.empty())return false;
    std::vector<cv::Point2f> x,y;
    for(size_t i=0;i<src.size();++i)if(mask.ptr<uint8_t>()[i]){x.push_back(src[i]);y.push_back(dst[i]);}
    if(x.size()<16||x.size()*2<src.size())return false;
    std::vector<cv::Point2f> hullx,hully;cv::convexHull(x,hullx);cv::convexHull(y,hully);
    double coverage=std::min(cv::contourArea(hullx)/double(b.proxy.area()),cv::contourArea(hully)/double(a.proxy.area()));
    if(coverage<.045)return false;
    H h;M.convertTo(M,CV_64F);std::copy(M.ptr<double>(),M.ptr<double>()+9,h.val);
    h=a.scale.inv()*h*b.scale;H inv;double score;
    if(!normalize(h)||!inverse(h,inv)||!quality(h,b.size,a.size,score)||!quality(inv,a.size,b.size,score))return false;
    e.transform=h;e.confidence=coverage*double(x.size())/src.size()*std::min(1.,x.size()/80.);
    return true;
}
}
extern "C" hdrer_status hdrer_panorama_solve(const hdrer_panorama_reference* refs,size_t count,
    uint64_t max_pixels,double* matrices,hdrer_panorama_geometry* geometry){
    if(!refs||!matrices||!geometry||count<2||count>16||!max_pixels||max_pixels>limit)return HDRER_INVALID_ARGUMENT;
    for(size_t i=0;i<count;++i)if(!refs[i].bgr||!dims(refs[i].width,refs[i].height)||!stride_ok(refs[i].stride,size_t(refs[i].width)*3,refs[i].height))return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<Features> f;for(size_t i=0;i<count;++i)f.push_back(features(refs[i]));
        std::vector<Edge> edges;
        for(size_t i=0;i<count;++i)for(size_t j=i+1;j<count;++j){
            Edge e{i,j,H::eye(),0};
            try{if(match(f[i],f[j],e))edges.push_back(e);}catch(const cv::Exception&){}
        }
        std::stable_sort(edges.begin(),edges.end(),[](const Edge& a,const Edge& b){return a.confidence>b.confidence;});
        std::vector<H> transforms(count,H::eye());std::vector<bool> known(count,false);known[0]=true;
        for(size_t n=1;n<count;++n){
            auto it=std::find_if(edges.begin(),edges.end(),[&](const Edge& e){return known[e.a]!=known[e.b];});
            if(it==edges.end())return HDRER_NUMERIC_ERROR;
            const auto& e=*it;size_t dest;
            if(known[e.a]){dest=e.b;transforms[dest]=transforms[e.a]*e.transform;}
            else{H inv;if(!inverse(e.transform,inv))return HDRER_NUMERIC_ERROR;dest=e.a;transforms[dest]=transforms[e.b]*inv;}
            if(!normalize(transforms[dest]))return HDRER_NUMERIC_ERROR;
            known[dest]=true;
        }
        double best=1e100;size_t anchor=0;std::vector<H> rebased;
        for(size_t i=0;i<count;++i){
            H inv;if(!inverse(transforms[i],inv))continue;
            std::vector<H> candidate;double worst=0,sum=0;
            for(size_t j=0;j<count;++j){
                H h=inv*transforms[j];double q;
                if(!normalize(h)||!quality(h,f[j].size,f[i].size,q))break;
                candidate.push_back(h);worst=std::max(worst,q);sum+=q;
            }
            double cost=worst+.25*sum/count;
            if(candidate.size()==count&&cost<best){best=cost;anchor=i;rebased=std::move(candidate);}
        }
        if(rebased.empty())return HDRER_NUMERIC_ERROR;
        double loop=0;
        for(auto& e:edges){
            double w=f[e.b].size.width,h=f[e.b].size.height;
            H expected=rebased[e.a]*e.transform;
            for(auto p:{P(w*.5,h*.5),P(w*.25,h*.25),P(w*.75,h*.75),P(w*.25,h*.75),P(w*.75,h*.25)}){
                P a,b;if(!project(expected,p,a)||!project(rebased[e.b],p,b))return HDRER_NUMERIC_ERROR;
                double err=cv::norm(a-b);if(err>std::max(8.,w*.02))return HDRER_NUMERIC_ERROR;loop=std::max(loop,err);
            }
        }
        double xmin=1e100,ymin=1e100,xmax=-1e100,ymax=-1e100;
        for(size_t i=0;i<count;++i){
            double w=f[i].size.width,h=f[i].size.height;
            for(auto p:{P(0,0),P(w,0),P(w,h),P(0,h)}){
                P q;if(!project(rebased[i],p,q))return HDRER_NUMERIC_ERROR;
                xmin=std::min(xmin,q.x);ymin=std::min(ymin,q.y);xmax=std::max(xmax,q.x);ymax=std::max(ymax,q.y);
            }
        }
        // Floor/ceil bounds without altering native image scale.
        double left=std::floor(xmin),top=std::floor(ymin),wd=std::ceil(xmax)-left,hd=std::ceil(ymax)-top;
        if(wd<1||hd<1||wd>32766||hd>32766||wd*hd>max_pixels)return HDRER_INVALID_ARGUMENT;
        H offset(1,0,-left,0,1,-top,0,0,1);
        for(size_t i=0;i<count;++i){
            H h=offset*rebased[i];if(!normalize(h))return HDRER_NUMERIC_ERROR;
            std::copy(h.val,h.val+9,matrices+9*i);
        }
        *geometry={uint32_t(wd),uint32_t(hd),uint32_t(anchor),uint32_t(edges.size()),loop};
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}
hdrer_status hdrer::planar_seamed_rows(const hdrer_panorama_view* views,size_t count,
    uint32_t w,uint32_t h,uint32_t first,uint32_t rows,float* output,uint8_t* coverage,const hdrer::SeamMap* seam,const hdrer::Sampling* sampling){
    if(!views||!output||!coverage||count<1||count>16||!dims(w,h)||!rows||rows>128||first>=h||rows>h-first)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<H> inverses(count);
        for(size_t i=0;i<count;++i){
            const auto& v=views[i];H m;std::copy(v.transform,v.transform+9,m.val);
            if(!v.bgr||!v.mask||!dims(v.width,v.height)||!stride_ok(v.bgr_stride,size_t(v.width)*3,v.height)||
               !stride_ok(v.mask_stride,v.width,v.height)||!inverse(m,inverses[i]))return HDRER_INVALID_ARGUMENT;
        }
        for(uint32_t y=0;y<rows;++y)for(uint32_t x=0;x<w;++x){
            hdrer::BlendSample samples[16];size_t used=0;
            for(size_t i=0;i<count;++i){
                const auto& v=views[i];P p;
                auto d=sampling?sampling->offset(i,x,first+y):std::array<double,2>{0,0};
                auto inside=[&](P point){return point.x>=0&&point.y>=0&&point.x<=v.width-1.&&point.y<=v.height-1.;};
                if(!project(inverses[i],P(x+d[0],first+y+d[1]),p)||!inside(p)){
                    if(!(d[0]||d[1])||!project(inverses[i],P(x,first+y),p)||!inside(p))continue;
                }
                if((d[0]||d[1])&&!v.mask[size_t(std::lround(p.y))*v.mask_stride+size_t(std::lround(p.x))]){
                    if(!project(inverses[i],P(x,first+y),p)||!inside(p))continue;
                }
                int x0=int(std::floor(p.x)),y0=int(std::floor(p.y));double dx=p.x-x0,dy=p.y-y0;
                double local[3]={},valid=0;
                for(int j=0;j<2;++j)for(int k=0;k<2;++k){
                    uint32_t sx=uint32_t(x0+k),sy=uint32_t(y0+j);
                    double a=(k?dx:1-dx)*(j?dy:1-dy);
                    if(!a||sx>=v.width||sy>=v.height||!v.mask[size_t(sy)*v.mask_stride+sx])continue;
                    const float* color=v.bgr+size_t(sy)*v.bgr_stride+size_t(sx)*3;
                    for(int c=0;c<3;++c){if(!std::isfinite(color[c])||color[c]<0)return HDRER_NUMERIC_ERROR;local[c]+=a*color[c];}
                    valid+=a;
                }
                if(valid<=1e-8)continue;
                double feather=std::min({p.x+1,p.y+1,v.width-p.x,v.height-p.y,64.});
                auto& sample=samples[used++];
                for(int c=0;c<3;++c)sample.color[c]=local[c]/valid;
                sample.weight=valid*feather;sample.source=unsigned(i+1);
            }
            size_t offset=size_t(y)*w+x;coverage[offset]=used?1:0;
            hdrer::robust_blend(samples,used,output+offset*3,seam?seam->at(x,first+y):0);
        }
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_panorama_blend_rows(const hdrer_panorama_view* v,size_t n,uint32_t w,uint32_t h,uint32_t first,uint32_t rows,float* out,uint8_t* mask){return hdrer::planar_seamed_rows(v,n,w,h,first,rows,out,mask,nullptr);}
