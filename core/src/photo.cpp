#include "hdrer/photo.h"
#include "hdrer/codec.h"
#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/calib3d.hpp>
#include <opencv2/photo.hpp>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <new>
#include <vector>

struct hdrer_photo { cv::Mat image; };
namespace {
bool size_ok(uint32_t w,uint32_t h,size_t stride){
    return w&&h&&w<=32766&&h<=32766&&uint64_t(w)*h<=200000000&&
        stride>=size_t(w)*3&&(h==1||stride<=(SIZE_MAX-size_t(w)*3)/(h-1));
}
cv::Mat view(const uint8_t* p,uint32_t w,uint32_t h,size_t stride){
    return cv::Mat(int(h),int(w),CV_8UC3,const_cast<uint8_t*>(p),stride);
}
cv::Mat proxy(const cv::Mat& im,cv::Mat& scale){
    double ratio=std::min(1.,1400./std::max(im.rows,im.cols));
    cv::Mat small,gray;
    if(ratio<1)cv::resize(im,small,cv::Size(std::max(1,int(std::round(im.cols*ratio))),
        std::max(1,int(std::round(im.rows*ratio)))),0,0,cv::INTER_AREA);
    else small=im;
    cv::cvtColor(small,gray,cv::COLOR_BGR2GRAY);
    cv::createCLAHE(2.,cv::Size(8,8))->apply(gray,gray);
    scale=(cv::Mat_<double>(3,3)<<double(gray.cols)/im.cols,0,0,0,double(gray.rows)/im.rows,0,0,0,1);
    return gray;
}
void rootsift(cv::Mat& d){
    for(int y=0;y<d.rows;++y){
        float* p=d.ptr<float>(y);float sum=0;
        for(int x=0;x<d.cols;++x)sum+=p[x];
        for(int x=0;x<d.cols;++x)p[x]=std::sqrt(p[x]/std::max(sum,1e-12f));
    }
}
std::vector<int> ratio_matches(const cv::Mat& a,const cv::Mat& b){
    std::vector<int> result(a.rows,-1);
    std::vector<std::vector<cv::DMatch>> matches;
    cv::BFMatcher(cv::NORM_L2).knnMatch(a,b,matches,2);
    for(const auto& m:matches)if(m.size()==2&&m[0].distance<.78f*m[1].distance)
        result[m[0].queryIdx]=m[0].trainIdx;
    return result;
}
bool geometry_ok(const cv::Mat& H,cv::Size a,cv::Size b){
    if(H.empty()||!cv::checkRange(H)||std::abs(H.at<double>(2,2))<1e-12)return false;
    std::vector<cv::Point2f> corners={{0,0},{float(a.width),0},{float(a.width),float(a.height)},{0,float(a.height)}},projected;
    int sign=0;
    for(auto p:corners){
        double z=H.at<double>(2,0)*p.x+H.at<double>(2,1)*p.y+H.at<double>(2,2);
        if(std::abs(z)<1e-8||!std::isfinite(z))return false;
        int s=z>0?1:-1;if(sign&&sign!=s)return false;sign=s;
    }
    cv::perspectiveTransform(corners,projected,H);
    for(auto p:projected)if(!std::isfinite(p.x)||!std::isfinite(p.y))return false;
    if(!cv::isContourConvex(projected))return false;
    double area=cv::contourArea(projected,true),target=double(b.width)*b.height;
    if(area/target<.65||area/target>1.5)return false;
    std::vector<cv::Point2f> box={{0,0},{float(b.width),0},{float(b.width),float(b.height)},{0,float(b.height)}},intersection;
    double overlap=cv::intersectConvexConvex(projected,box,intersection);
    return overlap/target>=.66&&overlap/area>=.62;
}
// Independent high-pass tile agreement for translation fallback.
bool phase_verified(const cv::Mat& a,const cv::Mat& b,cv::Mat& H){
    if(a.size()!=b.size()||std::min(a.rows,a.cols)<32)return false;
    cv::Mat aa,bb,blur,window;
    a.convertTo(aa,CV_32F);b.convertTo(bb,CV_32F);
    cv::GaussianBlur(aa,blur,cv::Size(),2.);aa-=blur;
    cv::GaussianBlur(bb,blur,cv::Size(),2.);bb-=blur;
    cv::Scalar mean,dev1,dev2;cv::meanStdDev(aa,mean,dev1);cv::meanStdDev(bb,mean,dev2);
    if(std::min(dev1[0],dev2[0])<1.5)return false;
    cv::createHanningWindow(window,a.size(),CV_32F);
    double response=0;
    cv::Point2d shift=cv::phaseCorrelate(aa.clone(),bb.clone(),window,&response);
    H=(cv::Mat_<double>(3,3)<<1,0,shift.x,0,1,shift.y,0,0,1);
    if(response<.18||!geometry_ok(H,a.size(),b.size()))return false;
    cv::Mat aligned,valid;
    cv::warpPerspective(a,aligned,H,b.size());
    cv::warpPerspective(cv::Mat(a.size(),CV_8U,cv::Scalar(255)),valid,H,b.size(),cv::INTER_NEAREST);
    cv::erode(valid,valid,cv::Mat::ones(7,7,CV_8U),cv::Point(-1,-1),1,cv::BORDER_CONSTANT,cv::Scalar(0));
    aligned.convertTo(aa,CV_32F);cv::GaussianBlur(aa,blur,cv::Size(),2.);aa-=blur;
    std::vector<double> scores;
    int good=0;
    for(int r=0;r<4;++r)for(int c=0;c<4;++c){
        cv::Rect tile(c*b.cols/4,r*b.rows/4,(c+1)*b.cols/4-c*b.cols/4,(r+1)*b.rows/4-r*b.rows/4);
        auto m=valid(tile),x=aa(tile),y=bb(tile);
        double n=cv::countNonZero(m);
        if(n<tile.area()*.5)continue;
        cv::Scalar mx,my,sx,sy;cv::meanStdDev(x,mx,sx,m);cv::meanStdDev(y,my,sy,m);
        if(std::min(sx[0],sy[0])<1.5)continue;
        double dot=0;
        for(int j=0;j<tile.height;++j)for(int i=0;i<tile.width;++i)
            if(m.at<uint8_t>(j,i))dot+=(x.at<float>(j,i)-mx[0])*(y.at<float>(j,i)-my[0]);
        double score=dot/(n*sx[0]*sy[0]);
        scores.push_back(score);good+=score>.35;
    }
    if(scores.size()<6||good<std::max(5,int(std::ceil(scores.size()*.7))))return false;
    std::sort(scores.begin(),scores.end());
    return (scores[(scores.size()-1)/2]+scores[scores.size()/2])*.5>=.5;
}
}
extern "C" hdrer_status hdrer_photo_decode(const uint8_t* bytes,size_t size,hdrer_photo** photo){
    if(!photo)return HDRER_INVALID_ARGUMENT;
    *photo=nullptr;hdrer_photo_info meta{};
    if(hdrer_photo_metadata(bytes,size,&meta)!=HDRER_OK)return HDRER_INVALID_ARGUMENT;
    try{
        auto im=cv::imdecode(cv::Mat(1,int(size),CV_8U,const_cast<uint8_t*>(bytes)),
            cv::IMREAD_COLOR|cv::IMREAD_IGNORE_ORIENTATION);
        if(im.empty()||im.type()!=CV_8UC3||uint32_t(im.cols)!=meta.width||uint32_t(im.rows)!=meta.height)
            return HDRER_INVALID_ARGUMENT;
        *photo=new hdrer_photo{im};return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_photo_view(const hdrer_photo* photo,const uint8_t** bgr,uint32_t* w,uint32_t* h,size_t* stride){
    if(!photo||!bgr||!w||!h||!stride)return HDRER_INVALID_ARGUMENT;
    *bgr=photo->image.data;*w=photo->image.cols;*h=photo->image.rows;*stride=photo->image.step;
    return HDRER_OK;
}
extern "C" void hdrer_photo_close(hdrer_photo* photo){delete photo;}
extern "C" hdrer_status hdrer_register_pair(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat sa,sb,a=proxy(view(source,sw,sh,ss),sa),b=proxy(view(target,tw,th,ts),sb);
        auto sift=cv::SIFT::create(4000,3,.025);
        std::vector<cv::KeyPoint> ka,kb;cv::Mat da,db;
        sift->detectAndCompute(a,cv::noArray(),ka,da);sift->detectAndCompute(b,cv::noArray(),kb,db);
        std::vector<int> ab,ba;
        if(da.rows>=2&&db.rows>=2){rootsift(da);rootsift(db);ab=ratio_matches(da,db);ba=ratio_matches(db,da);}
        std::vector<cv::Point2f> src,dst;
        for(size_t i=0;i<ab.size();++i)if(ab[i]>=0&&ba[ab[i]]==int(i)){
            src.push_back(ka[i].pt);dst.push_back(kb[ab[i]].pt);
        }
        cv::Mat best;hdrer_registration_info chosen{};double bestcost=std::numeric_limits<double>::infinity();
        for(uint32_t model=1;src.size()>=16&&model<=3;++model){
            cv::Mat H,mask;
            if(model==1)H=cv::estimateAffinePartial2D(src,dst,mask,cv::RANSAC,2.);
            if(model==2)H=cv::estimateAffine2D(src,dst,mask,cv::RANSAC,2.);
            if(model==3)H=cv::findHomography(src,dst,cv::RANSAC,2.,mask);
            if(H.empty()||mask.empty())continue;
            H.convertTo(H,CV_64F);
            if(model<3){cv::Mat full=cv::Mat::eye(3,3,CV_64F);H.copyTo(full.rowRange(0,2));H=full;}
            if(!geometry_ok(H,a.size(),b.size()))continue;
            std::vector<cv::Point2f> in_a,in_b,pred;
            cv::perspectiveTransform(src,pred,H);
            double cost=0;std::vector<float> errors;
            for(size_t i=0;i<src.size();++i){
                float e=float(cv::norm(pred[i]-dst[i]));cost+=std::min(e,8.f);
                if(mask.ptr<uint8_t>()[i]){in_a.push_back(src[i]);in_b.push_back(dst[i]);errors.push_back(e);}
            }
            if(in_a.size()<14||in_a.size()*2<src.size())continue;
            std::vector<cv::Point2f> hull_a,hull_b;cv::convexHull(in_a,hull_a);cv::convexHull(in_b,hull_b);
            double coverage=std::min(cv::contourArea(hull_a)/double(a.total()),cv::contourArea(hull_b)/double(b.total()));
            if(coverage<.06)continue;
            cost=cost/src.size()+.1*(model-1);
            if(cost<bestcost){
                std::sort(errors.begin(),errors.end());
                float median=(errors[(errors.size()-1)/2]+errors[errors.size()/2])*.5f;
                best=H;bestcost=cost;chosen={model,uint32_t(errors.size()),median,float(coverage)};
            }
        }
        if(best.empty()){
            if(!phase_verified(a,b,best))return HDRER_NUMERIC_ERROR;
            chosen={4,0,0,0};
        }
        cv::Mat H=sb.inv()*best*sa;H/=H.at<double>(2,2);
        if(!cv::checkRange(H))return HDRER_NUMERIC_ERROR;
        std::memcpy(transform,H.ptr<double>(),9*sizeof(double));if(info)*info=chosen;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_warp_rows(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    uint32_t tw,uint32_t th,const double* transform,uint32_t first,uint32_t rows,uint8_t* bgr,uint8_t* mask){
    if(!source||!transform||!bgr||!mask||!size_ok(sw,sh,ss)||!size_ok(tw,th,size_t(tw)*3)||
       first>=th||!rows||rows>128||rows>th-first)return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat H(3,3,CV_64F,const_cast<double*>(transform));
        if(!cv::checkRange(H)||std::abs(cv::determinant(H))<1e-12)return HDRER_INVALID_ARGUMENT;
        // Warp a constant mask by inverse nearest-neighbor sampling without
        // allocating a second full-resolution source image.
        uint32_t top=first?first-1:0,bottom=std::min(th,first+rows+1);
        cv::Mat T=(cv::Mat_<double>(3,3)<<1,0,0,0,1,-double(top),0,0,1);
        T=T*H;
        cv::Mat color,valid(int(bottom-top),int(tw),CV_8U);
        cv::warpPerspective(view(source,sw,sh,ss),color,T,valid.size(),cv::INTER_LINEAR);
        cv::Mat inv=T.inv();
        for(uint32_t y=0;y<bottom-top;++y){
            auto* p=valid.ptr<uint8_t>(int(y));
            for(uint32_t x=0;x<tw;++x){
                double z=inv.at<double>(2,0)*x+inv.at<double>(2,1)*y+inv.at<double>(2,2);
                double xx=(inv.at<double>(0,0)*x+inv.at<double>(0,1)*y+inv.at<double>(0,2))/z;
                double yy=(inv.at<double>(1,0)*x+inv.at<double>(1,1)*y+inv.at<double>(1,2))/z;
                p[x]=std::isfinite(xx)&&std::isfinite(yy)&&xx>=-.5&&yy>=-.5&&xx<double(sw)-.5&&yy<double(sh)-.5?255:0;
            }
        }
        cv::erode(valid,valid,cv::Mat::ones(3,3,CV_8U),cv::Point(-1,-1),1,cv::BORDER_CONSTANT,cv::Scalar(0));
        for(uint32_t y=0;y<rows;++y){
            std::memcpy(bgr+size_t(y)*tw*3,color.ptr(int(first-top+y)),size_t(tw)*3);
            std::memcpy(mask+size_t(y)*tw,valid.ptr(int(first-top+y)),tw);
        }
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_calibrate_response(const hdrer_frame* frames,size_t count,uint32_t w,uint32_t h,float* response){
    if(!frames||!response||count<2||count>250||!size_ok(w,h,size_t(w)*3))return HDRER_INVALID_ARGUMENT;
    for(size_t i=0;i<count;++i){
        const auto& f=frames[i];
        if(!f.bgr||!f.mask||!size_ok(w,h,f.bgr_stride)||f.mask_stride<w||
           (h>1&&f.mask_stride>(SIZE_MAX-w)/(h-1))||!std::isfinite(f.seconds)||f.seconds<=0)return HDRER_INVALID_ARGUMENT;
        for(size_t j=0;j<i;++j)if(frames[j].seconds==f.seconds)return HDRER_INVALID_ARGUMENT;
    }
    try{
        auto common=[&](uint32_t x,uint32_t y){
            for(size_t i=0;i<count;++i)if(!frames[i].mask[size_t(y)*frames[i].mask_stride+x])return false;
            return true;
        };
        size_t total=0;
        for(uint32_t y=0;y<h;++y)for(uint32_t x=0;x<w;++x)total+=common(x,y);
        if(total<1024)return HDRER_INVALID_ARGUMENT;
        constexpr size_t samples=256;
        std::vector<cv::Mat> data;cv::Mat times(int(count),1,CV_32F);
        for(size_t i=0;i<count;++i){data.emplace_back(16,16,CV_8UC3);times.at<float>(int(i))=frames[i].seconds;}
        size_t rank=0,k=0;
        for(uint32_t y=0;y<h&&k<samples;++y)for(uint32_t x=0;x<w&&k<samples;++x){
            if(!common(x,y))continue;
            if(rank++!=size_t(uint64_t(k)*total/samples))continue;
            for(size_t i=0;i<count;++i)std::memcpy(data[i].ptr<uint8_t>(int(k/16))+(k%16)*3,
                frames[i].bgr+size_t(y)*frames[i].bgr_stride+x*3,3);
            ++k;
        }
        cv::Mat curve;
        // Fixed OpenCV RNG seed would alter process-global state. Use deterministic
        // grid selection on the 16x16 uniformly sampled common pixels instead.
        cv::createCalibrateDebevec(256,20.f,false)->process(data,curve,times);
        if(curve.total()!=256||curve.type()!=CV_32FC3)return HDRER_NUMERIC_ERROR;
        return hdrer_response_validate(curve.ptr<float>(),response);
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
