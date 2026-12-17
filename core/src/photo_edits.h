#pragma once
#include "hdrer/core.h"
#include <algorithm>
#include <cmath>
#include <istream>

namespace hdrer {
// Linear BGR. Keep a single exposure scale across angles. Never change the
// observations used to detect clipping, estimate response or reject motion.
struct PhotoEdit {
    // Core exposure/contrast controls (EV units).
    double ev=0, contrast=0, highlights=0, shadows=0, whites=0, blacks=0;
    // Color controls.
    double temperature=0, tint=0, vibrance=0, saturation=0;
    // White balance gains (derived from temperature/tint).
    double red=1, blue=1;
    // Detail controls.
    double clarity=0, dehaze=0, sharpness=0;
    double texture=0, luminanceNr=0, chrominanceNr=0;
    // Lens controls.
    double lensDistortion=0, lensVignette=0;
    bool active=false;
    bool read(std::istream& in) {
        // 19 fields: ev contrast highlights shadows whites blacks temperature
        // tint vibrance saturation clarity dehaze sharpness texture luminanceNr
        // chrominanceNr lensDistortion lensVignette warmth(sat).
        double warmth;
        if (!(in >> ev >> contrast >> highlights >> shadows >> whites >> blacks >>
              temperature >> tint >> vibrance >> saturation >>
              clarity >> dehaze >> sharpness >> texture >>
              luminanceNr >> chrominanceNr >> lensDistortion >> lensVignette >>
              warmth))
            return false;
        if (!(std::abs(ev)<=3 && std::abs(contrast)<=1 && std::abs(highlights)<=1 &&
              std::abs(shadows)<=1 && std::abs(whites)<=1 && std::abs(blacks)<=1 &&
              std::abs(temperature)<=1 && std::abs(tint)<=1 &&
              std::abs(vibrance)<=1 && std::abs(saturation)<=1 &&
              std::abs(clarity)<=1 && std::abs(dehaze)<=1 &&
              std::abs(sharpness)<=1 && std::abs(warmth)<=1))
            return false;
        active=ev||contrast||highlights||shadows||whites||blacks||
              temperature||tint||vibrance||saturation||
              clarity||dehaze||sharpness||warmth;
        // Exposure gain.
        double gain=std::exp2(ev);
        // White balance: temperature shifts B/R, tint shifts G.
        double tb=std::exp2(temperature*.5), tr=std::exp2(-temperature*.5);
        double tg=std::exp2(tint*.5);
        red=tr; blue=tb;
        // Saturation base (1.0 + adjustment).
        saturation+=1;
        return true;
    }
    template<class T> void apply(T* p, double seconds=1) const {
        if(!active) return;
        // Apply white balance first.
        double b=p[0]/blue, g=p[1], r=p[2]/red;
        double y=.0722*b+.7152*g+.2126*r;
        // Bound contrast and tonal gain smoothly without capping HDR values.
        double signal=std::max(0.,y*seconds);
        double bright=signal/(signal+.18);
        double scale=std::exp2(ev)*std::exp2(contrast*(2*bright-1)+
            highlights*bright*bright+shadows*(1-bright)*(1-bright)+
            whites*bright+blacks*(1-bright));
        // Vibrance: boosts less-saturated colors more.
        double sat=saturation;
        const double low=std::min({b,g,r});
        if (y>0 && low<y && low>=0) sat=std::min(sat,y/(y-low));
        double vib=1.0+vibrance*(1.0-std::min(1.0, y*2.0));
        sat*=vib;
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