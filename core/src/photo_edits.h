#pragma once
#include "hdrer/core.h"
#include <algorithm>
#include <cmath>
#include <istream>

namespace hdrer {
// Linear BGR. Keep a single exposure scale across angles. Never change the
// observations used to detect clipping, estimate response or reject motion.
struct PhotoEdit {
    double gain=1, contrast=0, highlights=0, shadows=0, red=1, saturation=1;
    bool active=false;
    bool read(std::istream& in) {
        double ev, warmth;
        if (!(in >> ev >> contrast >> highlights >> shadows >> warmth >> saturation))
            return false;
        if (!(std::abs(ev)<=3 && std::abs(contrast)<=1 && std::abs(highlights)<=1 &&
              std::abs(shadows)<=1 && std::abs(warmth)<=1 && std::abs(saturation)<=1))
            return false;
        active=ev||contrast||highlights||shadows||warmth||saturation;
        gain=std::exp2(ev);
        red=std::exp2(warmth*.5);
        saturation+=1;
        return true;
    }
    template<class T> void apply(T* p, double seconds=1) const {
        if(!active) return;
        double b=p[0]/red, g=p[1], r=p[2]*red;
        double y=.0722*b+.7152*g+.2126*r;
        // Bound contrast and tonal gain smoothly without capping HDR values.
        double signal=std::max(0.,y*seconds);
        double bright=signal/(signal+.18);
        double scale=gain*std::exp2(contrast*(2*bright-1)+
            highlights*bright*bright+shadows*(1-bright)*(1-bright));
        double sat=saturation;
        const double low=std::min({b,g,r});
        if (y>0 && low<y && low>=0) sat=std::min(sat,y/(y-low));
        auto channel=[&](double value) {
            const double result=(y+(value-y)*sat)*scale;
            return T(low>=0 ? std::max(0.,result) : result);
        };
        p[0]=channel(b);
        p[1]=channel(g);
        p[2]=channel(r);
    }
};

hdrer_status merge_edited(const hdrer_frame*,size_t,uint32_t,uint32_t,uint32_t,
    uint32_t,const float*,size_t,float,float*,uint8_t*,hdrer_merge_stats*,const PhotoEdit*,bool feather_motion=false,int algorithm=0);
}
