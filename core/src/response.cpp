#include "hdrer/codec.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <new>
#include <vector>

extern "C" hdrer_status hdrer_response_validate(const float* input,float* output){
    if(!input||!output)return HDRER_INVALID_ARGUMENT;
    size_t decreasing=0;
    for(size_t i=0;i<768;++i){
        if(!std::isfinite(input[i])||input[i]<=0)return HDRER_INVALID_ARGUMENT;
        if(i>=3&&input[i]<input[i-3])++decreasing;
    }
    if(double(decreasing)/765.>.15)return HDRER_NUMERIC_ERROR;
    std::array<float,3> high{};
    for(size_t i=0;i<768;++i){
        high[i%3]=std::max(high[i%3],input[i]);
        output[i]=high[i%3];
    }
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_response_srgb(const float* calibrated,float* output){
    if(!output)return HDRER_INVALID_ARGUMENT;
    auto linear=[](float x){return x<=.04045f?x/12.92f:std::pow((x+.055f)/1.055f,2.4f);};
    double scale=1.;
    if(calibrated){
        for(size_t i=0;i<768;++i)if(!std::isfinite(calibrated[i])||calibrated[i]<=0)return HDRER_INVALID_ARGUMENT;
        double logsum=0.;
        for(size_t c=0;c<3;++c)logsum+=std::log(double(calibrated[128*3+c]));
        scale=std::exp(logsum/3.)/linear(128.f/255.f);
    }
    if(!std::isfinite(scale)||scale>std::numeric_limits<float>::max())return HDRER_NUMERIC_ERROR;
    for(size_t i=0;i<256;++i){
        float v=float(std::max(1e-12,linear(float(i)/255.f)*scale));
        for(size_t c=0;c<3;++c)output[i*3+c]=v;
    }
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_exposure_key(const float* bgr,const uint8_t* mask,
    uint32_t width,uint32_t height,size_t bgr_stride,size_t mask_stride,float* key){
    if(!bgr||!key||!width||!height||width>32767||height>32767||
        uint64_t(width)*height>200000000||bgr_stride<size_t(width)*3||
        (mask&&mask_stride<width))return HDRER_INVALID_ARGUMENT;
    auto limit=std::numeric_limits<size_t>::max();
    if(height>1&&(bgr_stride>(limit-size_t(width)*3)/(height-1)||
        (mask&&mask_stride>(limit-width)/(height-1))))return HDRER_INVALID_ARGUMENT;
    try{
        uint32_t step=std::max(1u,uint32_t(std::ceil(std::sqrt(double(width)*height/250000.))));
        std::vector<float> samples;
        samples.reserve(size_t((height+step-1)/step)*((width+step-1)/step));
        for(uint32_t y=0;y<height;y+=step)
            for(uint32_t x=0;x<width;x+=step){
                if(mask&&!mask[size_t(y)*mask_stride+x])continue;
                const float* p=bgr+size_t(y)*bgr_stride+size_t(x)*3;
                float lum=p[0]*.0722f+p[1]*.7152f+p[2]*.2126f;
                if(std::isfinite(lum)&&lum>0)samples.push_back(lum);
            }
        if(samples.empty()){*key=1.;return HDRER_OK;}
        auto middle=samples.begin()+samples.size()/2;
        std::nth_element(samples.begin(),middle,samples.end());
        double median=*middle;
        if(samples.size()%2==0)median=(median+*std::max_element(samples.begin(),middle))/2.;
        *key=float(std::max(median,1e-8));
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
