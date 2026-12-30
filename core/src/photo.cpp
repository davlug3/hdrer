#include "hdrer/photo.h"
#include "hdrer/gyro.h"
#include "hdrer/codec.h"
#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/calib3d.hpp>
#include <opencv2/photo.hpp>
#include <opencv2/video.hpp>
#include <algorithm>
#include <array>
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
    scale=cv::Mat(cv::Matx33d(double(gray.cols)/im.cols,0,0,0,double(gray.rows)/im.rows,0,0,0,1));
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
    cv::BFMatcher(a.depth()==CV_8U?cv::NORM_HAMMING:cv::NORM_L2).knnMatch(a,b,matches,2);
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
    H=cv::Mat(cv::Matx33d(1,0,shift.x,0,1,shift.y,0,0,1));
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
        if(im.empty()||im.type()!=CV_8UC3)return HDRER_INVALID_ARGUMENT;
        switch(meta.orientation){
        case 2: cv::flip(im,im,1);break;
        case 3: cv::rotate(im,im,cv::ROTATE_180);break;
        case 4: cv::flip(im,im,0);break;
        case 5: cv::transpose(im,im);break;
        case 6: cv::rotate(im,im,cv::ROTATE_90_CLOCKWISE);break;
        case 7: cv::transpose(im,im);cv::flip(im,im,-1);break;
        case 8: cv::rotate(im,im,cv::ROTATE_90_COUNTERCLOCKWISE);break;
        default: break;
        }
        if(uint32_t(im.cols)!=meta.width||uint32_t(im.rows)!=meta.height)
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
namespace {
hdrer_status match_proxies(cv::Mat a,cv::Mat sa,cv::Mat b,cv::Mat sb,
    double* transform,hdrer_registration_info* info){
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
}
cv::Mat exposure_proxy(const cv::Mat& im,double exposure_scale,cv::Mat& scale){
    double ratio=std::min(1.,1400./std::max(im.rows,im.cols));
    cv::Mat small;
    if(ratio<1)cv::resize(im,small,cv::Size(std::max(1,int(std::round(im.cols*ratio))),
        std::max(1,int(std::round(im.rows*ratio)))),0,0,cv::INTER_AREA);
    else small=im;
    static const std::array<float,256> decode=[]{
        std::array<float,256> table{};
        for(int i=0;i<256;++i){
            const double v=i/255.;
            table[size_t(i)]=float(v<=.04045?v/12.92:std::pow((v+.055)/1.055,2.4));
        }
        return table;
    }();
    cv::Mat gray(small.rows,small.cols,CV_32F);
    const double range=std::log1p(16.*8.);
    for(int y=0;y<small.rows;++y){
        const auto* p=small.ptr<uint8_t>(y);
        auto* g=gray.ptr<float>(y);
        for(int x=0;x<small.cols;++x){
            const double b=decode[p[size_t(x)*3]],gr=decode[p[size_t(x)*3+1]],r=decode[p[size_t(x)*3+2]];
            const double lum=.0722*b+.7152*gr+.2126*r;
            g[x]=float(std::log1p(std::max(0.,lum*exposure_scale))/range);
        }
    }
    // Registration-only proxy: normalize the log range per frame so 8-bit
    // quantization does not erase local contrast in low/high-key frames, then
    // apply CLAHE. The exposure scale above is applied before this purely
    // numerical normalization; the proxy is never used for rendered radiance.
    if(!gray.empty()){
        const size_t count=gray.total();
        std::vector<float> values(gray.begin<float>(),gray.end<float>());
        const size_t lo_index=count/100, hi_index=std::min(count-1,count*99/100);
        std::nth_element(values.begin(),values.begin()+lo_index,values.end());
        const float lo=values[lo_index];
        std::nth_element(values.begin(),values.begin()+hi_index,values.end());
        const float hi=values[hi_index];
        const float inv=hi>lo?1.f/(hi-lo):0.f;
        for(size_t i=0;i<count;++i)gray.ptr<float>()[i]=std::clamp((gray.ptr<float>()[i]-lo)*inv,0.f,1.f);
    }
    gray.convertTo(gray,CV_8U,255.0);
    cv::createCLAHE(2.,cv::Size(8,8))->apply(gray,gray);
    scale=cv::Mat(cv::Matx33d(double(gray.cols)/im.cols,0,0,0,double(gray.rows)/im.rows,0,0,0,1));
    return gray;
}
}
extern "C" hdrer_status hdrer_register_pair(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat sa,sb,a=proxy(view(source,sw,sh,ss),sa),b=proxy(view(target,tw,th,ts),sb);
        return match_proxies(a,sa,b,sb,transform,info);
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_register_pair_exposed(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const hdrer_registration_exposure* source_exposure,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    const hdrer_registration_exposure* target_exposure,
    double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!source_exposure||!target_exposure||
       !size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    if(!std::isfinite(source_exposure->seconds)||source_exposure->seconds<=0||
       !std::isfinite(source_exposure->iso)||source_exposure->iso<=0||
       !std::isfinite(target_exposure->seconds)||target_exposure->seconds<=0||
       !std::isfinite(target_exposure->iso)||target_exposure->iso<=0)
        return HDRER_INVALID_ARGUMENT;
    const double gain=(target_exposure->seconds*target_exposure->iso)/
                      (source_exposure->seconds*source_exposure->iso);
    if(!std::isfinite(gain)||gain<=0)return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat sa,sb;
        cv::Mat a=exposure_proxy(view(source,sw,sh,ss),gain,sa);
        cv::Mat b=exposure_proxy(view(target,tw,th,ts),1.,sb);
        return match_proxies(a,sa,b,sb,transform,info);
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_register_pair_gyro_v1(
    const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const hdrer_registration_exposure* source_exposure,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    const hdrer_registration_exposure* target_exposure,
    const hdrer_registration_gyro_input* source_gyro,
    const hdrer_registration_gyro_input* target_gyro,
    double* transform,hdrer_registration_info* info,
    hdrer_registration_gyro_report* gyro_report){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))
        return HDRER_INVALID_ARGUMENT;
    if((source_exposure==nullptr)!=(target_exposure==nullptr))
        return HDRER_INVALID_ARGUMENT;
    if(source_exposure&&target_exposure){
        if(!std::isfinite(source_exposure->seconds)||source_exposure->seconds<=0||
           !std::isfinite(source_exposure->iso)||source_exposure->iso<=0||
           !std::isfinite(target_exposure->seconds)||target_exposure->seconds<=0||
           !std::isfinite(target_exposure->iso)||target_exposure->iso<=0)
            return HDRER_INVALID_ARGUMENT;
    }
    if(gyro_report){
        hdrer_registration_gyro_report r{};
        *gyro_report=r;
    }
    try{
        cv::Mat sa,sb,a,b;
        if(source_exposure){
            const double gain=(target_exposure->seconds*target_exposure->iso)/
                              (source_exposure->seconds*source_exposure->iso);
            if(!std::isfinite(gain)||gain<=0)return HDRER_INVALID_ARGUMENT;
            a=exposure_proxy(view(source,sw,sh,ss),gain,sa);
            b=exposure_proxy(view(target,tw,th,ts),1.,sb);
        }else{
            a=proxy(view(source,sw,sh,ss),sa);
            b=proxy(view(target,tw,th,ts),sb);
        }
        const bool have_source_gyro=source_gyro&&source_gyro->sidecar&&source_gyro->samples;
        const bool have_target_gyro=target_gyro&&target_gyro->sidecar&&target_gyro->samples;
        if(have_source_gyro&&have_target_gyro){
            hdrer_registration_gyro_report rep{};
            const hdrer_gyro_sidecar& ssc=*source_gyro->sidecar;
            const hdrer_gyro_sidecar& tsc=*target_gyro->sidecar;
            const bool usable=ssc.available&&tsc.available&&
                ssc.has_sensor_timestamp&&tsc.has_sensor_timestamp;
            if(usable){
                rep.available=1;
                double focal_full=source_gyro->focal_px>0?source_gyro->focal_px:
                    (target_gyro->focal_px>0?target_gyro->focal_px:0.);
                if(!(focal_full>0)){
                    focal_full=double(std::max(sw,sh));
                    rep.focal_estimated=1;
                }
                rep.focal_px_used=focal_full;
                // Scale focal length into each matching proxy.
                const double sx=double(a.cols)/double(sw), sy=double(a.rows)/double(sh);
                const double fax=focal_full*std::sqrt(sx*sy);
                const double fbx=focal_full*(double(b.cols)/double(tw)+
                    double(b.rows)/double(th))*.5;
                cv::Mat ua,ub;
                a.copyTo(ua);b.copyTo(ub);
                const bool skew_source=ssc.has_rolling_shutter_skew;
                const bool skew_target=tsc.has_rolling_shutter_skew;
                size_t invalid_a=0,invalid_b=0;
                std::vector<uint8_t> va(size_t(ua.rows)*ua.cols,0),vb(size_t(ub.rows)*ub.cols,0);
                if(skew_source){
                    cv::Mat out(ua.rows,ua.cols,CV_8UC3);
                    if(hdrer_gyro_unwarp_bgr_v1(ua.data,uint32_t(ua.cols),uint32_t(ua.rows),
                        ua.step,source_gyro->sidecar,source_gyro->samples,fax,
                        out.data,out.step,va.data(),size_t(ua.cols),&invalid_a)==HDRER_OK)
                        ua=out;
                    else rep.applied=0;
                }
                if(skew_target){
                    cv::Mat out(ub.rows,ub.cols,CV_8UC3);
                    if(hdrer_gyro_unwarp_bgr_v1(ub.data,uint32_t(ub.cols),uint32_t(ub.rows),
                        ub.step,target_gyro->sidecar,target_gyro->samples,fbx,
                        out.data,out.step,vb.data(),size_t(ub.cols),&invalid_b)==HDRER_OK)
                        ub=out;
                }
                if((skew_source&&invalid_a<size_t(ua.rows))||(skew_target&&invalid_b<size_t(ub.rows)))
                    rep.applied=1;
                // Replace proxies only for matching; scale matrices stay valid
                // because unwarp preserves proxy dimensions.
                a=ua;b=ub;
                double rotation[3]{},prior_h[9]{};
                if(hdrer_gyro_prior_v1(target_gyro->sidecar,target_gyro->samples,
                    source_gyro->sidecar,source_gyro->samples,focal_full,
                    sw,sh,rotation,prior_h)==HDRER_OK){
                    for(int k=0;k<3;++k)rep.rotation_rad[k]=rotation[k];
                    double H[9];
                    hdrer_status st=match_proxies(a,sa,b,sb,H,info);
                    if(st!=HDRER_OK){
                        if(gyro_report)*gyro_report=rep;
                        return st;
                    }
                    int consistent=0;
                    double disc=0;
                    const double threshold=std::max(12.0,0.04*double(std::min(sw,sh)));
                    if(hdrer_gyro_verify_alignment_v1(prior_h,H,sw,sh,threshold,
                        &consistent,&disc)==HDRER_OK){
                        rep.prior_discrepancy_px=disc;
                        rep.prior_verified=consistent?1:0;
                        rep.divergent=consistent?0:1;
                    }
                    std::memcpy(transform,H,9*sizeof(double));
                    if(gyro_report)*gyro_report=rep;
                    return HDRER_OK;
                }
                // Prior unavailable: continue with unwarped proxies only.
                rep.divergent=1;
                hdrer_status st=match_proxies(a,sa,b,sb,transform,info);
                if(gyro_report)*gyro_report=rep;
                return st;
            }
            if(gyro_report)*gyro_report=rep;
        }
        return match_proxies(a,sa,b,sb,transform,info);
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
// Common feature-based registration: detect, match, estimate geometry.
// Returns HDRER_OK if a validated transform is found, HDRER_NUMERIC_ERROR otherwise.
static hdrer_status feature_register(const cv::Mat& a,const cv::Mat& b,
    const cv::Ptr<cv::Feature2D>& detector,
    double* transform,hdrer_registration_info* info){
    cv::Mat sa,sb;
    cv::Mat ga=proxy(a,sa),gb=proxy(b,sb);
    std::vector<cv::KeyPoint> ka,kb;cv::Mat da,db;
    detector->detectAndCompute(ga,cv::noArray(),ka,da);
    detector->detectAndCompute(gb,cv::noArray(),kb,db);
    std::vector<int> ab,ba;
    if(da.rows>=2&&db.rows>=2){ab=ratio_matches(da,db);ba=ratio_matches(db,da);}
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
        if(!geometry_ok(H,ga.size(),gb.size()))continue;
        std::vector<cv::Point2f> in_a,in_b,pred;
        cv::perspectiveTransform(src,pred,H);
        double cost=0;std::vector<float> errors;
        for(size_t i=0;i<src.size();++i){
            float e=float(cv::norm(pred[i]-dst[i]));cost+=std::min(e,8.f);
            if(mask.ptr<uint8_t>()[i]){in_a.push_back(src[i]);in_b.push_back(dst[i]);errors.push_back(e);}
        }
        if(in_a.size()<14||in_a.size()*2<src.size())continue;
        std::vector<cv::Point2f> hull_a,hull_b;cv::convexHull(in_a,hull_a);cv::convexHull(in_b,hull_b);
        double coverage=std::min(cv::contourArea(hull_a)/double(ga.total()),cv::contourArea(hull_b)/double(gb.total()));
        if(coverage<.06)continue;
        cost=cost/src.size()+.1*(model-1);
        if(cost<bestcost){
            std::sort(errors.begin(),errors.end());
            float median=(errors[(errors.size()-1)/2]+errors[errors.size()/2])*.5f;
            best=H;bestcost=cost;chosen={model,uint32_t(errors.size()),median,float(coverage)};
        }
    }
    if(best.empty())return HDRER_NUMERIC_ERROR;
    cv::Mat H=sb.inv()*best*sa;H/=H.at<double>(2,2);
    if(!cv::checkRange(H))return HDRER_NUMERIC_ERROR;
    std::memcpy(transform,H.ptr<double>(),9*sizeof(double));if(info)*info=chosen;
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_register_pair_orb(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat a=view(source,sw,sh,ss),b=view(target,tw,th,ts);
        auto orb=cv::ORB::create(4000,1.2f,8,31,0,2,cv::ORB::HARRIS_SCORE,31,20);
        return feature_register(a,b,orb,transform,info);
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_register_pair_akaze(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
#if CV_VERSION_MAJOR >= 5
    // AKAZE is absent in the pinned 5.1 SDK. Keep the ABI symbol; report
    // unsupported rather than silently switching algorithms.
    (void)info;
    return HDRER_INVALID_ARGUMENT;
#else
    try{
        cv::Mat a=view(source,sw,sh,ss),b=view(target,tw,th,ts);
        auto akaze=cv::AKAZE::create();
        return feature_register(a,b,akaze,transform,info);
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
#endif
}

extern "C" hdrer_status hdrer_register_ecc(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    int warp_mode,int max_iterations,double epsilon,
    double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    if(sw!=tw||sh!=th)return HDRER_INVALID_ARGUMENT;
    if(warp_mode<0||warp_mode>3||max_iterations<1||epsilon<0)return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat sa,sb,a=view(source,sw,sh,ss),b=view(target,tw,th,ts);
        cv::Mat ga,gb;
        cv::cvtColor(a,ga,cv::COLOR_BGR2GRAY);
        cv::cvtColor(b,gb,cv::COLOR_BGR2GRAY);
        ga.convertTo(ga,CV_32F);gb.convertTo(gb,CV_32F);
        cv::Mat warp=cv::Mat::eye(2,3,CV_32F);
        int cv_mode=cv::MOTION_TRANSLATION;
        if(warp_mode==1)cv_mode=cv::MOTION_EUCLIDEAN;
        else if(warp_mode==2)cv_mode=cv::MOTION_AFFINE;
        else if(warp_mode==3)cv_mode=cv::MOTION_HOMOGRAPHY;
        cv::TermCriteria criteria(cv::TermCriteria::COUNT+cv::TermCriteria::EPS,
            max_iterations,epsilon);
        double cc=cv::findTransformECC(ga,gb,warp,cv_mode,criteria,cv::noArray(),5);
        if(!std::isfinite(cc)||cc<0.1)return HDRER_NUMERIC_ERROR;
        cv::Mat H=cv::Mat::eye(3,3,CV_64F);
        if(warp_mode==0){
            H.at<double>(0,2)=warp.at<float>(0,2);H.at<double>(1,2)=warp.at<float>(1,2);
        }else if(warp_mode==1){
            H.at<double>(0,0)=warp.at<float>(0,0);H.at<double>(0,1)=warp.at<float>(0,1);
            H.at<double>(0,2)=warp.at<float>(0,2);
            H.at<double>(1,0)=warp.at<float>(1,0);H.at<double>(1,1)=warp.at<float>(1,1);
            H.at<double>(1,2)=warp.at<float>(1,2);
        }else if(warp_mode==2){
            for(int y=0;y<2;++y)for(int x=0;x<3;++x)H.at<double>(y,x)=warp.at<float>(y,x);
        }else{
            cv::Mat warp3=warp.reshape(0,3);
            for(int y=0;y<3;++y)for(int x=0;x<3;++x)H.at<double>(y,x)=warp3.at<float>(y,x);
        }
        if(!geometry_ok(H,a.size(),b.size()))return HDRER_NUMERIC_ERROR;
        cv::Mat Hfull=sb.inv()*H*sa;Hfull/=Hfull.at<double>(2,2);
        if(!cv::checkRange(Hfull))return HDRER_NUMERIC_ERROR;
        hdrer_registration_info chosen{static_cast<uint32_t>(warp_mode==0?4:warp_mode),0,0,0};
        std::memcpy(transform,Hfull.ptr<double>(),9*sizeof(double));if(info)*info=chosen;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_register_optical_flow(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double flow_scale,double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    if(sw!=tw||sh!=th)return HDRER_INVALID_ARGUMENT;
    if(!std::isfinite(flow_scale)||flow_scale<=0)return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat sa,sb,a=view(source,sw,sh,ss),b=view(target,tw,th,ts);
        cv::Mat ga,gb;
        cv::cvtColor(a,ga,cv::COLOR_BGR2GRAY);
        cv::cvtColor(b,gb,cv::COLOR_BGR2GRAY);
        cv::Mat flow;
        cv::calcOpticalFlowFarneback(ga,gb,flow,0.5,3,15,3,5,1.2,0);
        std::vector<float> fx,fy;
        fx.reserve(flow.rows*flow.cols);fy.reserve(flow.rows*flow.cols);
        for(int y=0;y<flow.rows;++y){
            const cv::Vec2f* p=flow.ptr<cv::Vec2f>(y);
            for(int x=0;x<flow.cols;++x){
                float dx=p[x][0],dy=p[x][1];
                if(std::isfinite(dx)&&std::isfinite(dy)&&std::hypot(dx,dy)<100.f){
                    fx.push_back(dx);fy.push_back(dy);
                }
            }
        }
        if(fx.empty())return HDRER_NUMERIC_ERROR;
        std::sort(fx.begin(),fx.end());std::sort(fy.begin(),fy.end());
        float medx=fx[fx.size()/2],medy=fy[fy.size()/2];
        int agree=0;for(size_t i=0;i<fx.size();++i)
            if(std::hypot(fx[i]-medx,fy[i]-medy)<1.5f)++agree;
        float ratio=float(agree)/float(fx.size());
        if(ratio<.5f)return HDRER_NUMERIC_ERROR;
        cv::Mat H=cv::Mat::eye(3,3,CV_64F);
        H.at<double>(0,2)=double(medx)*flow_scale;
        H.at<double>(1,2)=double(medy)*flow_scale;
        if(!geometry_ok(H,a.size(),b.size()))return HDRER_NUMERIC_ERROR;
        hdrer_registration_info chosen{4,uint32_t(fx.size()),0,float(ratio)};
        std::memcpy(transform,H.ptr<double>(),9*sizeof(double));if(info)*info=chosen;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_register_auto(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    double* transform,hdrer_registration_info* info){
    if(!source||!target||!transform||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat a=view(source,sw,sh,ss),b=view(target,tw,th,ts);
        auto sift=cv::SIFT::create(4000,3,.025);
        hdrer_registration_info chosen{};double bestcost=std::numeric_limits<double>::infinity();
        auto try_method=[&](const cv::Ptr<cv::Feature2D>& det)->bool{
            hdrer_registration_info inf{};double t[9]={};
            if(feature_register(a,b,det,t,&inf)!=HDRER_OK)return false;
            double cost=0;if(inf.median_error_proxy_px>0)cost=double(inf.median_error_proxy_px);
            if(cost<bestcost){bestcost=cost;chosen=inf;std::copy_n(t,9,transform);}
            return true;
        };
        try_method(sift);
        auto orb=cv::ORB::create(4000,1.2f,8,31,0,2,cv::ORB::HARRIS_SCORE,31,20);
        try_method(orb);
#if CV_VERSION_MAJOR < 5
        auto akaze=cv::AKAZE::create();
        try_method(akaze);
#endif
        if(bestcost==std::numeric_limits<double>::infinity()){
            double t[9]={};hdrer_registration_info inf{};
            if(hdrer_register_ecc(source,sw,sh,ss,target,tw,th,ts,3,50,1e-6,t,&inf)==HDRER_OK){
                chosen=inf;
            }else{
                // hdrer_register_pair already handles phase fallback internally
                if(hdrer_register_pair(source,sw,sh,ss,target,tw,th,ts,t,&inf)!=HDRER_OK)
                    return HDRER_NUMERIC_ERROR;
                chosen=inf;
            }
            std::copy_n(t,9,transform);
        }
        // All registration methods above already return full-resolution
        // transforms (proxy-to-full conversion is done internally), so the
        // buffer in `transform` is ready to copy out as-is.
        cv::Mat H(3,3,CV_64F,transform);
        if(!cv::checkRange(H))return HDRER_NUMERIC_ERROR;
        if(info)*info=chosen;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

// Compute a grid of local displacement vectors from dense optical flow.
// Nodes are spaced `step` proxy pixels apart; each node holds (dx, dy)
// in proxy-coordinate space. Nodes with incoherent local flow are set to
// (0, 0) and treated as "use global transform" by the warp step.
extern "C" hdrer_status hdrer_mesh_compute(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const uint8_t* target,uint32_t tw,uint32_t th,size_t ts,
    uint32_t cols,uint32_t rows,double step,
    hdrer_mesh_field* field,hdrer_registration_info* info){
    if(!source||!target||!field||!info||!size_ok(sw,sh,ss)||!size_ok(tw,th,ts))return HDRER_INVALID_ARGUMENT;
    if(cols<2||rows<2||!std::isfinite(step)||step<=0)return HDRER_INVALID_ARGUMENT;
    if(sw!=tw||sh!=th)return HDRER_INVALID_ARGUMENT;
    try{
        // proxy() already returns CLAHE-normalized single-channel grayscale.
        cv::Mat sa,sb,ga=proxy(view(source,sw,sh,ss),sa),gb=proxy(view(target,tw,th,ts),sb);
        // A step-spaced grid must cover the complete proxy. Reject undersized
        // caller buffers rather than silently applying local correction to only
        // the top-left portion of the frame.
        if(!field->nodes ||
           double(cols-1)*step+1e-6 < ga.cols-1 ||
           double(rows-1)*step+1e-6 < ga.rows-1)return HDRER_INVALID_ARGUMENT;
        cv::Mat flow;
        cv::calcOpticalFlowFarneback(gb,ga,flow,0.5,3,21,4,7,1.5,0);
        // Flow goes from target (gb) coordinates to source (ga) sampling coords.
        // Nodes are placed on a step-spaced proxy grid starting at the origin.
        // The final row/column may extend past the proxy and is edge-clamped.
        const double scale=std::min(1.,1400./std::max(sw,sh));
        field->cols=cols;field->rows=rows;field->scale=scale;field->step=step;
        // Caller owns cols*rows*2 writable floats for (dx,dy) proxy offsets.
        float* nodes=const_cast<float*>(field->nodes);
        size_t trusted=0;
        float total_mag=0;
        // Nodes store the measured flow displacement (proxy pixels):
        // mesh_warp_rows adds them to the caller global-transform mapping.
        // Callers wanting residual-only refinement subtract their global
        // component themselves (e.g. by zeroing or fitting).
        for(uint32_t ry=0;ry<rows;++ry){
            // Match sample_mesh() in the warp path: node (rx, ry) is
            // located at (rx * step, ry * step), clamped to the proxy edge.
            double fy_d=std::min(double(ry)*step,double(ga.rows-1));
            for(uint32_t rx=0;rx<cols;++rx){
                double fx_d=std::min(double(rx)*step,double(ga.cols-1));
                size_t idx=size_t(ry)*cols*2+rx*2;
                // Sample flow in a 5x5 neighborhood around (fx_d, fy_d) in proxy space.
                int px=int(std::round(fx_d)),py=int(std::round(fy_d));
                if(px<0||px>=ga.cols||py<0||py>=ga.rows){nodes[idx]=0;nodes[idx+1]=0;continue;}
                std::vector<float> dxs,dys;
                for(int dy=-2;dy<=2;++dy)for(int dx=-2;dx<=2;++dx){
                    int x2=px+dx,y2=py+dy;
                    if(x2<0||x2>=ga.cols||y2<0||y2>=ga.rows)continue;
                    const cv::Vec2f& f=flow.ptr<cv::Vec2f>(y2)[x2];
                    if(std::isfinite(f[0])&&std::isfinite(f[1])&&std::hypot(f[0],f[1])<100.f){
                        dxs.push_back(f[0]);dys.push_back(f[1]);
                    }
                }
                if(dxs.empty()){nodes[idx]=0;nodes[idx+1]=0;continue;}
                std::sort(dxs.begin(),dxs.end());std::sort(dys.begin(),dys.end());
                float medx=dxs[dxs.size()/2],medy=dys[dys.size()/2];
                // Coherence: fraction of samples within 1px of median.
                int agree=0;for(size_t i=0;i<dxs.size();++i)
                    if(std::hypot(dxs[i]-medx,dys[i]-medy)<1.5f)++agree;
                float ratio=float(agree)/float(dxs.size());
                if(ratio<.5f){nodes[idx]=0;nodes[idx+1]=0;continue;}
                nodes[idx]=medx;nodes[idx+1]=medy;
                total_mag+=std::hypot(medx,medy);++trusted;
            }
        }
        hdrer_registration_info chosen{6,uint32_t(trusted),trusted?total_mag/float(trusted):0.f,0.f};

        if(info)*info=chosen;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

// Warp a strip using a mesh displacement field plus optional global transform.
// For each output pixel, applies global_transform then adds mesh displacement.
extern "C" hdrer_status hdrer_mesh_warp_rows(const uint8_t* source,uint32_t sw,uint32_t sh,size_t ss,
    const hdrer_mesh_field* field,const double* global_transform,
    uint32_t tw,uint32_t th,uint32_t first,uint32_t rows,
    uint8_t* bgr,uint8_t* mask){
    if(!source||!field||!bgr||!mask||!size_ok(sw,sh,ss)||!size_ok(tw,th,size_t(tw)*3)||
       first>=th||!rows||rows>128||rows>th-first||!field->nodes)return HDRER_INVALID_ARGUMENT;
    if(field->cols<2||field->rows<2||!std::isfinite(field->scale)||field->scale<=0||
       !std::isfinite(field->step)||field->step<=0)return HDRER_INVALID_ARGUMENT;
    try{
        cv::Mat H=cv::Mat::eye(3,3,CV_64F);
        if(global_transform){
            H=cv::Mat(3,3,CV_64F,const_cast<double*>(global_transform));
            if(!cv::checkRange(H)||std::abs(cv::determinant(H))<1e-12)return HDRER_INVALID_ARGUMENT;
        }
        uint32_t top=first?first-1:0,bottom=std::min(th,first+rows+1);
        cv::Mat color,valid(int(bottom-top),int(tw),CV_8U);
        cv::Mat inv=H.inv();
        auto sample_mesh=[&](double px,double py,float& dx,float& dy){
            double gx=std::max(0.,std::min(double(field->cols-1),px/field->step));
            double gy=std::max(0.,std::min(double(field->rows-1),py/field->step));
            uint32_t x0=uint32_t(std::floor(gx)),y0=uint32_t(std::floor(gy));
            uint32_t x1=std::min(field->cols-1,x0+1),y1=std::min(field->rows-1,y0+1);
            double tx=gx-x0,ty=gy-y0;
            auto node=[&](uint32_t x,uint32_t y,int component){
                float v=field->nodes[(size_t(y)*field->cols+x)*2+component];
                return std::isfinite(v)?double(v):0.;
            };
            for(int component=0;component<2;++component){
                double a=node(x0,y0,component)*(1-tx)+node(x1,y0,component)*tx;
                double b=node(x0,y1,component)*(1-tx)+node(x1,y1,component)*tx;
                double value=a*(1-ty)+b*ty;
                if(component==0)dx=float(value);else dy=float(value);
            }
        };
        for(uint32_t y=0;y<bottom-top;++y){
            uint32_t fy=top+y;
            auto* p=valid.ptr<uint8_t>(int(y));
            for(uint32_t x=0;x<tw;++x){
                // Map output pixel to source via inverse global transform.
                double z=inv.at<double>(2,0)*x+inv.at<double>(2,1)*fy+inv.at<double>(2,2);
                double xx=(inv.at<double>(0,0)*x+inv.at<double>(0,1)*fy+inv.at<double>(0,2))/z;
                double yy=(inv.at<double>(1,0)*x+inv.at<double>(1,1)*fy+inv.at<double>(1,2))/z;
                if(!std::isfinite(xx)||!std::isfinite(yy)){p[x]=0;continue;}
                // Sample mesh at proxy location.
                double px=xx*field->scale, py=yy*field->scale;
                float dx=0,dy=0;
                sample_mesh(px,py,dx,dy);
                // Apply mesh displacement in full-resolution coordinates.
                xx+=double(dx)/field->scale; yy+=double(dy)/field->scale;
                if(xx>=-.5&&yy>=-.5&&xx<double(sw)-.5&&yy<double(sh)-.5)p[x]=255;
                else p[x]=0;
            }
        }
        cv::erode(valid,valid,cv::Mat::ones(3,3,CV_8U),cv::Point(-1,-1),1,cv::BORDER_CONSTANT,cv::Scalar(0));
        // Bilinear remap using combined transform + mesh displacement.
        // Build per-pixel maps for remap.
        cv::Mat mx(rows,int(tw),CV_32F),my(rows,int(tw),CV_32F);
        cv::Mat Hinv=H.inv();
        for(uint32_t y=0;y<rows;++y){
            uint32_t fy=first+y;
            auto* pmx=mx.ptr<float>(int(y));auto* pmy=my.ptr<float>(int(y));
            for(uint32_t x=0;x<tw;++x){
                double z=Hinv.at<double>(2,0)*x+Hinv.at<double>(2,1)*fy+Hinv.at<double>(2,2);
                double xx=(Hinv.at<double>(0,0)*x+Hinv.at<double>(0,1)*fy+Hinv.at<double>(0,2))/z;
                double yy=(Hinv.at<double>(1,0)*x+Hinv.at<double>(1,1)*fy+Hinv.at<double>(1,2))/z;
                double px=xx*field->scale,py=yy*field->scale;
                float dx=0,dy=0;
                sample_mesh(px,py,dx,dy);
                xx+=double(dx)/field->scale;yy+=double(dy)/field->scale;
                pmx[x]=float(xx);pmy[x]=float(yy);
            }
        }
        cv::remap(view(source,sw,sh,ss),color,mx,my,cv::INTER_LINEAR,cv::BORDER_CONSTANT);
        for(uint32_t y=0;y<rows;++y){
            std::memcpy(bgr+size_t(y)*tw*3,color.ptr(y),size_t(tw)*3);
            std::memcpy(mask+size_t(y)*tw,valid.ptr(int(first-top+y)),tw);
        }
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
        cv::Mat T=cv::Mat(cv::Matx33d(1,0,0,0,1,-double(top),0,0,1));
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
