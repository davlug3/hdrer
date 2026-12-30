#pragma once
#include "hdrer/core.h"
#include "hdrer/merge_v2.h"
#include "grade.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <istream>
#include <sstream>
#include <string>
#include <vector>

namespace hdrer {
// Linear BGR. Keep a single exposure scale across angles. Never change the
// observations used to detect clipping, estimate response or reject motion.
// Source corners (TL,TR,BR,BL) sampled for each output corner under
// keystone correction on a w*h canvas. perspectiveY>0 narrows the top
// edge; perspectiveX>0 shortens the right edge. Each inset is capped at
// 45% of its dimension by validation, keeping the quad convex.
inline void perspective_corners(double w,double h,double kx,double ky,double corners[4][2]){
    const double topInset=ky*.45*w, sideInset=kx*.45*h;
    const double W=w-1,H=h-1;
    corners[0][0]=topInset;       corners[0][1]=0;
    corners[1][0]=W-topInset;     corners[1][1]=sideInset;
    corners[2][0]=W;              corners[2][1]=H-sideInset;
    corners[3][0]=0;              corners[3][1]=H;
}

struct PhotoEdit {
    // Core exposure/contrast controls (EV units).
    double ev=0, contrast=0, highlights=0, shadows=0, whites=0, blacks=0;
    // Color controls.
    double temperature=0, tint=0, vibrance=0, saturation=0;
    // White balance gains (derived from temperature/tint).
    double red=1, blue=1, green=1;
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
    // Perspective keystone (input geometry, like rotate/crop):
    // perspectiveY converges the top edge, perspectiveX the right edge.
    double perspectiveX=0, perspectiveY=0;
    bool cropEnabled=false;
    bool active=false;
    // Optional input development follows the legacy correction row.
    Grade grade;
    double exposure=1, light[5]={};
    int tone=0;
    bool graded=false;
    bool read(std::istream& in) {
        // Each edit is exactly one row. Support earlier 6/19-field projects
        // and the current 34/36-field schemas; never consume a subsequent row.
        std::string row;
        if (!std::getline(in >> std::ws, row)) return false;
        const auto separator=row.find('|');
        if(separator!=std::string::npos){
            std::istringstream recipe(row.substr(separator+1));
            int version;double stops;
            if(!(recipe>>version>>stops>>tone)||!std::isfinite(stops)||std::abs(stops)>24||
                tone<0||tone>7||(version<1||version>6))return false;
            for(double& v:light)if(!(recipe>>v)||!std::isfinite(v)||std::abs(v)>10)return false;
            if(version>=2&&!grade.read(recipe))return false;
            if(version>=3&&!grade.extensions(recipe,version==4||version>=5,version>=5,version>=6))return false;
            recipe>>std::ws;if(!recipe.eof())return false;
            graded=true;exposure=std::exp2(stops);
            row.resize(separator);
        }
        std::istringstream stream(row);
        std::vector<double> values;
        for (double v; stream >> v;) {
            if (!std::isfinite(v) || values.size() == 36) return false;
            values.push_back(v);
        }
        if (!stream.eof()) return false;
        double warmth=0, crop=0;
        if(values.size()==6) {
            ev=values[0]; contrast=values[1]; highlights=values[2];
            shadows=values[3]; warmth=values[4]; saturation=values[5];
        } else if(values.size()==19 || values.size()==34 || values.size()==36) {
            double* fields[] = {&ev,&contrast,&highlights,&shadows,&whites,&blacks,
                &temperature,&tint,&vibrance,&saturation,&clarity,&dehaze,&sharpness,
                &texture,&luminanceNr,&chrominanceNr,&lensDistortion,&lensVignette,
                &warmth,&rgbCurveR,&rgbCurveG,&rgbCurveB,&hslHue,&hslSaturation,
                &hslLightness,&levelsBlack,&levelsGamma,&levelsWhite,&crop,
                &cropX,&cropY,&cropWidth,&cropHeight,&rotate,&perspectiveX,&perspectiveY};
            for(size_t i=0;i<values.size();++i) *fields[i]=values[i];
        } else return false;
        cropEnabled=crop==1;
        if (!(std::abs(ev)<=3 && std::abs(contrast)<=1 && std::abs(highlights)<=1 &&
              std::abs(shadows)<=1 && std::abs(whites)<=1 && std::abs(blacks)<=1 &&
              std::abs(temperature)<=1 && std::abs(tint)<=1 &&
              std::abs(vibrance)<=1 && std::abs(saturation)<=1 &&
              std::abs(clarity)<=1 && std::abs(dehaze)<=1 &&
              std::abs(sharpness)<=1 && std::abs(texture)<=1 &&
              std::abs(luminanceNr)<=1 && std::abs(chrominanceNr)<=1 &&
              std::abs(lensDistortion)<=10 && std::abs(lensVignette)<=1 &&
              std::abs(warmth)<=1 &&
              std::abs(rgbCurveR)<=1 && std::abs(rgbCurveG)<=1 && std::abs(rgbCurveB)<=1 &&
              std::abs(hslHue)<=1 && std::abs(hslSaturation)<=1 && std::abs(hslLightness)<=1 &&
              levelsBlack>=0 && levelsBlack<levelsWhite && levelsWhite<=1 &&
              levelsGamma>=.1 && levelsGamma<=3 && (crop==0 || crop==1) &&
              cropX>=0 && cropX<=1 && cropY>=0 && cropY<=1 &&
              cropWidth>0 && cropWidth<=1 && cropHeight>0 && cropHeight<=1 &&
              (!cropEnabled || (cropX+cropWidth<=1.000001 && cropY+cropHeight<=1.000001)) &&
              std::abs(rotate)<=36000 &&
              std::abs(perspectiveX)<=.45 && std::abs(perspectiveY)<=.45)) return false;
        active=graded||ev||contrast||highlights||shadows||whites||blacks||
              temperature||tint||vibrance||saturation||
              clarity||dehaze||sharpness||texture||
              luminanceNr||chrominanceNr||lensDistortion||lensVignette||
              warmth||
              rgbCurveR||rgbCurveG||rgbCurveB||
              hslHue||hslSaturation||hslLightness||
              levelsBlack||(levelsGamma-1)||(levelsWhite-1)||
              cropX||cropY||(cropWidth-1)||(cropHeight-1)||
              rotate||perspectiveX||perspectiveY;
        // Warmth and tint affect actual linear channels, not only the preview.
        red=std::exp2((temperature+warmth)*.5);
        blue=1/red;
        green=std::exp2(tint*.5);
        saturation+=1;
        return true;
    }
    template<class T> void apply(T* p, double seconds=1) const {
        if(!active) return;
        // Apply white balance first.
        double b=p[0]*blue, g=p[1]*green, r=p[2]*red;
        double y=.0722*b+.7152*g+.2126*r;
        // Bound contrast and tonal gain smoothly without capping HDR values.
        double signal=std::max(0.,y*seconds);
        double bright=signal/(signal+.18);
        double scale=std::exp2(ev)*std::exp2(contrast*(2*bright-1)+
            highlights*bright*bright+shadows*(1-bright)*(1-bright)+
            whites*bright+blacks*(1-bright)+.5*dehaze*(2*bright-1));
        // Curves modulate gain in an exposure-relative, bounded domain.
        // They never replace scene-linear radiance with a normalized value.
        auto curve=[&](double v,double strength) {
            const double x=std::max(0.,v*seconds);
            return v*std::exp2(strength*(2*x/(x+.18)-1));
        };
        b=curve(b,rgbCurveB); g=curve(g,rgbCurveG); r=curve(r,rgbCurveR);
        // HSL on a normalized RGB triplet, restoring the original scene scale.
        if(hslHue || hslSaturation || hslLightness) {
            const double peak=std::max({1.,r,g,b});
            double rr=r/peak, gg=g/peak, bb=b/peak;
            const double mx=std::max({rr,gg,bb}), mn=std::min({rr,gg,bb});
            const double d=mx-mn, l=(mx+mn)/2;
            double h=0, sat=0;
            if(d>1e-12 && mn>=0) {
                sat=d/std::max(1e-12,1-std::abs(2*l-1));
                if(mx==rr) h=(gg-bb)/d;
                else if(mx==gg) h=(bb-rr)/d+2;
                else h=(rr-gg)/d+4;
                h=h/6+hslHue;
                h-=std::floor(h);
                sat=std::clamp(sat*(1+hslSaturation),0.,1.);
                const double c=(1-std::abs(2*l-1))*sat;
                const double hh=h*6, x=c*(1-std::abs(std::fmod(hh,2.)-1));
                const double m=l-c/2;
                switch(int(hh)%6) {
                    case 0: rr=c;gg=x;bb=0;break;
                    case 1: rr=x;gg=c;bb=0;break;
                    case 2: rr=0;gg=c;bb=x;break;
                    case 3: rr=0;gg=x;bb=c;break;
                    case 4: rr=x;gg=0;bb=c;break;
                    default: rr=c;gg=0;bb=x;break;
                }
                rr+=m;gg+=m;bb+=m;
            }
            const double gain=peak*std::exp2(hslLightness);
            r=rr*gain;g=gg*gain;b=bb*gain;
        }
        if(levelsBlack || levelsGamma!=1 || levelsWhite!=1) {
            auto level=[&](double v) {
                // Level parameters apply to measured exposure, not arbitrary
                // radiance units; retain values above the input white point.
                const double x=(v*seconds-levelsBlack)/(levelsWhite-levelsBlack);
                return std::pow(std::max(0.,x),1./levelsGamma)/seconds;
            };
            b=level(b);g=level(g);r=level(r);
        }
        y=.0722*b+.7152*g+.2126*r;
        const double low=std::min({b,g,r});
        double sat=saturation;
        const double chroma=std::max({b,g,r})-low;
        sat*=1+vibrance*(1-std::clamp(chroma/std::max(1e-12,std::max({b,g,r})),0.,1.));
        if (y>0 && low<y && low>=0) sat=std::min(sat,y/(y-low));
        auto channel=[&](double value) {
            const double result=(y+(value-y)*sat)*scale;
            return T(low>=0 ? std::max(0.,result) : result);
        };
        p[0]=channel(b);
        p[1]=channel(g);
        p[2]=channel(r);
    }
    // Bounded, edge-aware local development from unmodified neighboring
    // observations. Reader returns false for invalid/clipped neighbors.
    // Call before color development; motion decisions use original samples.
    template<class T,class Reader>
    void develop(T* p,double seconds,int x,int y,int width,int height,Reader read) const {
        if(!active) return;
        auto luma=[](const auto& v){return .0722*v[0]+.7152*v[1]+.2126*v[2];};
        if(clarity||texture||sharpness||luminanceNr||chrominanceNr){
            std::array<double,3> center{double(p[0]),double(p[1]),double(p[2])};
            const double cy=luma(center);
            auto average=[&](int radius) {
                std::array<double,3> sum=center;
                double weight=1;
                for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx){
                    if(!dx&&!dy)continue;
                    const int xx=x+dx*radius,yy=y+dy*radius;
                    if(xx<0||yy<0||xx>=width||yy>=height)continue;
                    std::array<double,3> v{};
                    if(!read(xx,yy,v))continue;
                    const double delta=std::abs(luma(v)-cy);
                    const double w=1./(1.+4*delta/std::max(.002/seconds,std::abs(cy)));
                    for(int k=0;k<3;++k)sum[k]+=v[k]*w;
                    weight+=w;
                }
                for(double& v:sum)v/=weight;
                return sum;
            };
            const auto fine=average(1);
            const auto broad=(clarity||texture)?average(3):fine;
            const double fy=luma(fine),by=luma(broad);
            const double detail=(sharpness*.8+texture*.5)*(cy-fy)+
                clarity*.7*(cy-by)-std::max(0.,luminanceNr)*(cy-fy);
            // Semantic proxy (hdrer_semantic_proxy_v1 rules, replicated on
            // the center pixel): suppress chroma NR on skin, halve on
            // foliage, full strength elsewhere. Neutral/other unchanged.
            double semantic_scale=1.;
            {
                const double sum=center[0]+center[1]+center[2];
                if(sum>0&&std::isfinite(sum)){
                    const double rn=center[2]/sum,gn=center[1]/sum,bn=center[0]/sum;
                    if(rn>gn&&gn>bn&&rn>.38&&rn<.70&&bn<.32)semantic_scale=.25;
                    else if(gn>rn&&gn>bn&&gn>.42)semantic_scale=.5;
                }
            }
            for(int k=0;k<3;++k){
                const double chroma=(fine[k]-fy)-(center[k]-cy);
                const double v=center[k]+detail+std::max(0.,chrominanceNr)*semantic_scale*chroma;
                p[k]=T(center[k]>=0?std::max(0.,v):v);
            }
        }
        if(lensVignette){
            const double xx=2*(x+.5)/width-1,yy=2*(y+.5)/height-1;
            const double gain=std::exp2(lensVignette*1.5*(xx*xx+yy*yy)/2);
            for(int k=0;k<3;++k)p[k]=T(p[k]*gain);
        }
        apply(p,seconds);
        if(!graded)return;
        // Work in measured input units, then restore the radiance scale.
        // Alignment, response fitting and deghost selection use untouched samples.
        using RGB=display::RGB;
        RGB c{p[2]*seconds,p[1]*seconds,p[0]*seconds};
        auto neighbor=[&](size_t j,RGB& n){
            if(!read(int(j%width),int(j/width),n))return false;
            std::swap(n[0],n[2]);
            for(double& a:n)a*=seconds;
            return true;
        };
        if(grade.detail)c=grade.spatial(c,x,y,width,height,neighbor);
        double l=std::max(0.,display::luma(c))*exposure;
        const double t=l/(l+.18);
        double gain=exposure*std::exp2(light[0]*(2*t-1)+light[1]*t*t+
            light[2]*(1-t)*(1-t)+light[3]*t+light[4]*(1-t));
        l*=gain/exposure;
        if(grade.v[14]&&l>1e-12){
            double local=l;
            if(tone==2||tone==5){
                const int step=std::max(1,std::min(width,height)/50);
                double sum=std::log(l);int count=1;
                for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                    int a=x+dx*step,b=y+dy*step;RGB n{};
                    if((dx||dy)&&a>=0&&a<width&&b>=0&&b<height&&neighbor(size_t(b)*width+a,n)){
                        sum+=std::log(std::max(1e-8,display::luma(n)*exposure));++count;
                    }
                }
                local=std::exp(sum/count);
            }
            gain*=1+grade.v[14]*(display::tone(l,1,local,tone)/l-1);
        }
        for(double& v:c)v*=gain;
        if(grade.enabled){
            const double headroom=(grade.curves||grade.hsl||grade.v[0]||grade.v[1]!=1||grade.v[2]!=1)
                ?std::max({1.,c[0],c[1],c[2]}):1.;
            for(double& v:c)v/=headroom;
            c=grade.color(c,2*(x+.5)/width-1,2*(y+.5)/height-1);
            for(double& v:c)v*=headroom;
        }
        for(int k=0;k<3;++k)p[k]=T(std::max(0.,c[2-k])/seconds);
    }

};

hdrer_status merge_edited(const hdrer_frame*,size_t,uint32_t,uint32_t,uint32_t,
    uint32_t,const float*,size_t,float,float*,uint8_t*,hdrer_merge_stats*,const PhotoEdit*,bool feather_motion=false,int algorithm=0,const hdrer_noise_params* noise=nullptr);
}