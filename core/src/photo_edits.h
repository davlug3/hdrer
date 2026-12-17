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
    // RGB curve control points (per-channel S-curve strength).
    double rgbCurveR=0, rgbCurveG=0, rgbCurveB=0;
    // HSL adjustments (global, degrees for hue).
    double hslHue=0, hslSaturation=0, hslLightness=0;
    // Levels: input black offset, gamma, input white scale.
    double levelsBlack=0, levelsGamma=1, levelsWhite=1;
    // Crop (normalized rect) and rotate (degrees).
    double cropX=0, cropY=0, cropWidth=1, cropHeight=1, rotate=0;
    bool cropEnabled=false;
    bool active=false;
    bool read(std::istream& in) {
        // 31 fields: ev contrast highlights shadows whites blacks temperature
        // tint vibrance saturation clarity dehaze sharpness texture luminanceNr
        // chrominanceNr lensDistortion lensVignette warmth rgbCurveR/G/B
        // hslHue/Saturation/Lightness levelsBlack/Gamma/White cropX/Y/Width/Height rotate
        double warmth;
        if (!(in >> ev >> contrast >> highlights >> shadows >> whites >> blacks >>
              temperature >> tint >> vibrance >> saturation >>
              clarity >> dehaze >> sharpness >> texture >>
              luminanceNr >> chrominanceNr >> lensDistortion >> lensVignette >>
              warmth >>
              rgbCurveR >> rgbCurveG >> rgbCurveB >>
              hslHue >> hslSaturation >> hslLightness >>
              levelsBlack >> levelsGamma >> levelsWhite >>
              cropX >> cropY >> cropWidth >> cropHeight >> rotate))
            return false;
        if (!(std::abs(ev)<=3 && std::abs(contrast)<=1 && std::abs(highlights)<=1 &&
              std::abs(shadows)<=1 && std::abs(whites)<=1 && std::abs(blacks)<=1 &&
              std::abs(temperature)<=1 && std::abs(tint)<=1 &&
              std::abs(vibrance)<=1 && std::abs(saturation)<=1 &&
              std::abs(clarity)<=1 && std::abs(dehaze)<=1 &&
              std::abs(sharpness)<=1 && std::abs(texture)<=1 &&
              std::abs(luminanceNr)<=1 && std::abs(chrominanceNr)<=1 &&
              std::abs(lensDistortion)<=1 && std::abs(lensVignette)<=1 &&
              std::abs(warmth)<=1 &&
              std::abs(rgbCurveR)<=1 && std::abs(rgbCurveG)<=1 && std::abs(rgbCurveB)<=1 &&
              std::abs(hslHue)<=1 && std::abs(hslSaturation)<=1 && std::abs(hslLightness)<=1 &&
              std::abs(levelsBlack)<=1 && std::abs(levelsGamma-1)<=1 &&
              std::abs(levelsWhite-1)<=1 &&
              std::abs(cropX)<=1 && std::abs(cropY)<=1 &&
              std::abs(cropWidth-1)<=1 && std::abs(cropHeight-1)<=1 &&
              std::abs(rotate)<=180))
            return false;
        active=ev||contrast||highlights||shadows||whites||blacks||
              temperature||tint||vibrance||saturation||
              clarity||dehaze||sharpness||texture||
              luminanceNr||chrominanceNr||lensDistortion||lensVignette||
              warmth||
              rgbCurveR||rgbCurveG||rgbCurveB||
              hslHue||hslSaturation||hslLightness||
              levelsBlack||(levelsGamma-1)||(levelsWhite-1)||
              cropX||cropY||(cropWidth-1)||(cropHeight-1)||
              rotate;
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
        // Apply RGB curve as per-channel S-curve adjustment.
        for (int c=0; c<3; c++) {
            double ch = c==0 ? b : (c==1 ? g : r);
            double curve = c==0 ? rgbCurveR : (c==1 ? rgbCurveG : rgbCurveB);
            if (std::abs(curve) > 1e-6) {
                double t = std::clamp(ch / std::max(y, 1e-12), 0.0, 1.0);
                // S-curve: t^2*(3-2*t) smoothed by curve strength
                double smooth = t*t*(3.0-2.0*t);
                double adjusted = t + curve*(smooth - t) * 0.5;
                if (c==0) b=adjusted; else if (c==1) g=adjusted; else r=adjusted;
            }
        }
        y=.0722*b+.7152*g+.2126*r;
        // Vibrance: boosts less-saturated colors more.
        double sat=saturation;
        const double low=std::min({b,g,r});
        if (y>0 && low<y && low>=0) sat=std::min(sat,y/(y-low));
        double vib=1.0+vibrance*(1.0-std::min(1.0, y*2.0));
        sat*=vib;
        // HSL adjustments: rotate hue, scale saturation/lightness.
        if (std::abs(hslHue) > 1e-6 || std::abs(hslSaturation) > 1e-6 || std::abs(hslLightness) > 1e-6) {
            // Convert to HSL
            double mx=std::max({b,g,r}), mn=std::min({b,g,r});
            double h=0, s=0, l=(mx+mn)/2;
            if (mx != mn) {
                double d=mx-mn;
                s = l > 0.5 ? d/(2-mx-mn) : d/(mx+mn);
                if (mx==b) h=(g-r)/d + (g<r ? 6 : 0);
                else if (mx==g) h=(r-b)/d + 2;
                else h=(b-g)/d + 4;
                h/=6;
            }
            // Apply adjustments
            h = std::fmod(h + hslHue, 1.0);
            if (h < 0) h += 1.0;
            s = std::clamp(s * (1.0 + hslSaturation), 0.0, 1.0);
            l = std::clamp(l * (1.0 + hslLightness), 0.0, 1.0);
            // Convert back to RGB
            if (s == 0) {
                b=g=r=l;
            } else {
                auto hue2rgb=[&](double p,double q,double t) {
                    if (t < 0) t += 1;
                    if (t > 1) t -= 1;
                    if (t < 1/6.0) return p + (q-p)*6*t;
                    if (t < 1/2.0) return q;
                    if (t < 2/3.0) return p + (q-p)*(2/3.0 - t)*6;
                    return p;
                };
                double q = l < 0.5 ? l*(1+s) : l+s - l*s;
                double p = 2*l - q;
                b = hue2rgb(p, q, h + 1/3.0);
                g = hue2rgb(p, q, h);
                r = hue2rgb(p, q, h - 1/3.0);
            }
            y=.0722*b+.7152*g+.2126*r;
        }
        // Levels: input black offset, gamma, input white scale.
        double inBlack = std::clamp(levelsBlack, 0.0, 1.0);
        double inWhite = std::clamp(levelsWhite, 0.0, 1.0);
        if (inWhite > inBlack) {
            for (int c=0; c<3; c++) {
                double ch = c==0 ? b : (c==1 ? g : r);
                ch = std::clamp((ch - inBlack) / (inWhite - inBlack), 0.0, 1.0);
                ch = std::pow(ch, 1.0/levelsGamma);
                if (c==0) b=ch; else if (c==1) g=ch; else r=ch;
            }
            y=.0722*b+.7152*g+.2126*r;
        }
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