#pragma once
#include <libraw/libraw.h>
#include "hdrer/sensor_profile.h"
#include <fstream>
#include <cstdint>
#include <cmath>
// Android DngCreator can store exposure tags directly in IFD0.
inline void hdrer_recover_dng_exposure(LibRaw& raw,const char* path){
    auto& d=raw.imgdata;
    if(!d.idata.dng_version)return;
    auto valid=[](double x){return std::isfinite(x)&&x>0;};
    if(valid(d.other.iso_speed)&&valid(d.other.shutter)&&valid(d.other.aperture))return;
    std::ifstream f(path,std::ios::binary); if(!f)return;
    unsigned char h[8]; if(!f.read(reinterpret_cast<char*>(h),8))return;
    bool le=h[0]=='I'&&h[1]=='I'; if(!le&&!(h[0]=='M'&&h[1]=='M'))return;
    auto u16=[&](const unsigned char* p){return unsigned(le?p[0]+256u*p[1]:p[1]+256u*p[0]);};
    auto u32=[&](const unsigned char* p){return le?uint32_t(u16(p))+(uint32_t(u16(p+2))<<16):(uint32_t(u16(p))<<16)+u16(p+2);};
    if(u16(h+2)!=42)return;
    uint32_t offsets[2]={u32(h+4),0};
    for(unsigned j=0;j<2;++j){
        if(!offsets[j])continue;
        f.clear();f.seekg(offsets[j]);unsigned char n[2];if(!f.read(reinterpret_cast<char*>(n),2))continue;
        unsigned count=u16(n);if(count>4096)continue;
        for(unsigned i=0;i<count;++i){
            unsigned char e[12];if(!f.read(reinterpret_cast<char*>(e),12))break;
            unsigned tag=u16(e),type=u16(e+2);uint32_t num=u32(e+4);
            if(tag==34665&&type==4&&num==1&&j==0){offsets[1]=u32(e+8);continue;}
            if(num!=1||!(tag==34855||tag==33434||tag==33437))continue;
            double value=0;
            if(type==3)value=u16(e+8);else if(type==4)value=u32(e+8);else if(type==5){
                auto pos=f.tellg();unsigned char r[8];f.seekg(u32(e+8));if(f.read(reinterpret_cast<char*>(r),8)&&u32(r+4))value=double(u32(r))/u32(r+4);f.clear();f.seekg(pos);
            }
            if(!valid(value))continue;
            if(tag==34855&&!valid(d.other.iso_speed))d.other.iso_speed=value;
            if(tag==33434&&!valid(d.other.shutter))d.other.shutter=value;
            if(tag==33437&&!valid(d.other.aperture))d.other.aperture=value;
        }
    }
}
