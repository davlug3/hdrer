#pragma once
#include "hdrer/panorama.h"
#include <algorithm>
#include <array>
#include <cmath>
#include "hdrer/rotation.h"
#include <cstdint>
#include <vector>
namespace hdrer {
// Projected local displacement fields. Coordinates are in the original
// panorama canvas; tile origin and proxy scale are supplied by the caller.
struct WarpField {
    uint32_t cols=0,rows=0;
    double scale=1,step=24;
    std::vector<std::array<float,2>> nodes;
    bool row_model=false;
    std::array<double,2> offset(double x,double y)const{
        if(nodes.empty())return {0,0};
        x=std::clamp((x+.5)*scale/step,0.,double(cols-1));
        y=std::clamp((y+.5)*scale/step,0.,double(rows-1));
        unsigned a=unsigned(x),b=unsigned(y),c=std::min(a+1,cols-1),d=std::min(b+1,rows-1);
        double dx=x-a,dy=y-b;
        // Do not interpolate across distinct local motion layers (a likely
        // foreground/background discontinuity). Taper to global geometry
        // when two incompatible displacement hypotheses have similar support.
        const size_t indices[4]={size_t(b)*cols+a,size_t(b)*cols+c,size_t(d)*cols+a,size_t(d)*cols+c};
        const double weights[4]={(1-dy)*(1-dx),(1-dy)*dx,dy*(1-dx),dy*dx};
        int anchor=-1;double largest=0;
        for(int i=0;i<4;++i)if((nodes[indices[i]][0]||nodes[indices[i]][1])&&weights[i]>largest){
            largest=weights[i];anchor=i;
        }
        if(anchor>=0){
            double agree=0,disagree=0;
            for(int i=0;i<4;++i){
                const auto& n=nodes[indices[i]];const auto& ref=nodes[indices[anchor]];
                if(n[0]||n[1]){
                    if(std::hypot(n[0]-ref[0],n[1]-ref[1])>1.5)disagree+=weights[i];
                    else agree+=weights[i];
                }
            }
            if(disagree>.15){
                if(agree<2*disagree)return {0,0};
                std::array<double,2> v{};
                for(int i=0;i<4;++i){
                    const auto& n=nodes[indices[i]];const auto& ref=nodes[indices[anchor]];
                    if(std::hypot(n[0]-ref[0],n[1]-ref[1])<=1.5)
                        for(int k=0;k<2;++k)v[k]+=n[k]*weights[i]/scale;
                }
                return v;
            }
        }
        std::array<double,2> result{};
        for(int k=0;k<2;++k)
            result[k]=((1-dy)*((1-dx)*nodes[size_t(b)*cols+a][k]+dx*nodes[size_t(b)*cols+c][k])+
                dy*((1-dx)*nodes[size_t(d)*cols+a][k]+dx*nodes[size_t(d)*cols+c][k]))/scale;
        return result;
    }
};
struct Sampling {
    const WarpField* fields=nullptr;
    double x0=0,y0=0,scale=1;
    std::array<double,2> offset(size_t i,double x,double y)const{
        if(!fields)return {0,0};
        auto d=fields[i].offset(x0+(x+.5)/scale-.5,y0+(y+.5)/scale-.5);
        return {d[0]*scale,d[1]*scale};
    }
};
struct SeamMap {
    uint32_t width=0,height=0;
    double scale=1;
    std::vector<uint8_t> labels; // 0=no preference, 1..16=view index + 1
    uint8_t at(uint32_t x,uint32_t y) const {
        if(labels.empty())return 0;
        uint32_t px=std::min(width-1,uint32_t((x+.5)*scale));
        uint32_t py=std::min(height-1,uint32_t((y+.5)*scale));
        return labels[size_t(py)*width+px];
    }
};
hdrer_status planar_seamed_rows(const hdrer_panorama_view*,size_t,uint32_t,uint32_t,uint32_t,uint32_t,float*,uint8_t*,const SeamMap*,const Sampling* sampling=nullptr);
hdrer_status rotational_seamed_rows(const hdrer_rotational_view*,size_t,hdrer_projection,double,double,double,uint32_t,uint32_t,uint32_t,uint32_t,float*,uint8_t*,const SeamMap*,const hdrer_lens_distortion* distortion=nullptr,const Sampling* sampling=nullptr);
}
