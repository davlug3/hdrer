#pragma once
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#include <array>
#include <cmath>
#include <limits>
namespace hdrer {
// Undecimated Laplacian bands with finite support. The largest kernel is
// 33x33; tiles require a 16-pixel halo. All accumulation uses float64.
class MultibandTile {
    cv::Size size;
    std::array<cv::Mat,4> sums,weights;
    cv::Mat count,low,high;
    bool guard;
    cv::Mat conflict;
    static cv::Mat smooth(const cv::Mat& m,int k){
        if(k==1)return m;
        cv::Mat result;cv::GaussianBlur(m,result,cv::Size(k,k),0,0,cv::BORDER_REPLICATE);return result;
    }
public:
    static constexpr int halo=16;
    explicit MultibandTile(cv::Size s,bool protect=false):size(s),count(cv::Mat::zeros(s,CV_8U)),guard(protect){
        if(guard){low=cv::Mat(s,CV_32FC3,cv::Scalar::all(std::numeric_limits<float>::max()));high=cv::Mat::zeros(s,CV_32FC3);}
        for(int b=0;b<4;++b){sums[b]=cv::Mat::zeros(s,CV_64FC3);weights[b]=cv::Mat::zeros(s,CV_64F);}
    }
    void add(const cv::Mat& image,const cv::Mat& valid,const cv::Mat& select){
        // Count all valid observations (even unselected ones). A view
        // with zero selected weight contributes no bands, but its valid
        // pixels must still participate in the coverage/conflict guard.
        for(int y=0;y<size.height;++y)for(int x=0;x<size.width;++x)if(valid.at<uint8_t>(y,x)){
            ++count.at<uint8_t>(y,x);
            if(guard){
                const auto v=image.at<cv::Vec3f>(y,x);
                auto& a=low.at<cv::Vec3f>(y,x);auto& b=high.at<cv::Vec3f>(y,x);
                for(int k=0;k<3;++k){a[k]=std::min(a[k],v[k]);b[k]=std::max(b[k],v[k]);}
            }
        }
        if(cv::countNonZero(select)==0)return;
        cv::Mat signal,mask,selection;image.convertTo(signal,CV_64FC3);valid.convertTo(mask,CV_64F);select.convertTo(selection,CV_64F);
        cv::Mat prev=signal;
        const int kernels[4]={1,5,13,33};
        for(int b=0;b<4;++b){
            cv::Mat next;
            if(b<3){
                cv::Mat den=smooth(mask,kernels[b+1]);next=smooth(signal,kernels[b+1]);
                for(int y=0;y<size.height;++y)for(int x=0;x<size.width;++x){double d=den.at<double>(y,x);auto& v=next.at<cv::Vec3d>(y,x);if(d>1e-12)v/=d;else v=cv::Vec3d(0,0,0);}
            }
            cv::Mat weight=smooth(selection,kernels[b]);
            for(int y=0;y<size.height;++y)for(int x=0;x<size.width;++x){
                if(!valid.at<uint8_t>(y,x))continue;
                double w=weight.at<double>(y,x);
                if(w<=1e-12)continue;
                cv::Vec3d v=prev.at<cv::Vec3d>(y,x);if(b<3)v-=next.at<cv::Vec3d>(y,x);
                sums[b].at<cv::Vec3d>(y,x)+=v*w;weights[b].at<double>(y,x)+=w;
            }
            if(b<3)prev=next;
        }
    }
    void prepare(){
        if(!guard)return;
        conflict=cv::Mat::zeros(size,CV_8U);
        for(int y=0;y<size.height;++y)for(int x=0;x<size.width;++x)if(count.at<uint8_t>(y,x)>=2){
            auto a=low.at<cv::Vec3f>(y,x),b=high.at<cv::Vec3f>(y,x);
            for(int k=0;k<3;++k)if(b[k]-a[k]>.25f*std::max(b[k],1e-6f))conflict.at<uint8_t>(y,x)=255;
        }
        cv::dilate(conflict,conflict,cv::Mat::ones(5,5,CV_8U));
    }
    // Preserve baseline at sole-source pixels or if any band is unsupported.
    // No clipping: reject invalid reconstruction and keep verified radiance.
    bool reconstruct(int x,int y,float* result)const{
        if(count.at<uint8_t>(y,x)<2)return false;
        if(guard&&!conflict.empty()&&conflict.at<uint8_t>(y,x))return false;
        cv::Vec3d v(0,0,0);
        for(int b=0;b<4;++b){double w=weights[b].at<double>(y,x);if(w<=1e-12)return false;v+=sums[b].at<cv::Vec3d>(y,x)/w;}
        for(int c=0;c<3;++c)if(!std::isfinite(v[c])||v[c]<0||v[c]>std::numeric_limits<float>::max())return false;
        for(int c=0;c<3;++c)result[c]=float(v[c]);return true;
    }
};
}
