#pragma once
#include "display_color.h"
#include <memory>

namespace hdrer {
// Version 3 adds free X/Y knots and local corrections in image coordinates.
struct PointCurve {
    struct Knot { double x,y,slope; };
    std::vector<Knot> knots;
    bool read(std::istream& in){
        double count;
        if(!(in>>count)||count<0||count>16||count==1||count!=int(count))return false;
        for(int i=0;i<count;i++){
            double x,y;
            if(!(in>>x>>y)||!(x>=0&&x<=1&&y>=-4&&y<=5)||
               (i==0?x!=0:x<=knots.back().x)||(i==count-1&&x!=1))return false;
            knots.push_back({x,y,0});
        }
        auto slope=[&](int i){return (knots[i+1].y-knots[i].y)/(knots[i+1].x-knots[i].x);};
        for(int i=0;i<count;i++){
            const double a=slope(i?i-1:0),b=slope(i<count-1?i:i-1);
            knots[i].slope=a*b>0?2*a*b/(a+b):0;
            if(!std::isfinite(knots[i].slope))return false;
        }
        return true;
    }
    double sample(double x)const{
        size_t i=1;
        while(i+1<knots.size()&&x>knots[i].x)++i;
        const auto& a=knots[i-1];const auto& b=knots[i];
        double w=b.x-a.x,t=(x-a.x)/w,u=1-t;
        return a.y+(b.y-a.y)*t*t*(3-2*t)+w*t*u*(u*a.slope-t*b.slope);
    }
};

struct LocalGrade {
    using RGB=display::RGB;
    // kind, enabled, inverse, center, radii, degrees, feather, opacity,
    // EV, contrast, warmth, tint, saturation, luminance limits
    std::array<double,17> p{};
    static constexpr int side=512;
    std::shared_ptr<std::vector<uint8_t>> brush;
    double cs=1,sn=0;
    static double smooth(double x){
        x=display::clamp(x);return x*x*(3-2*x);
    }
    bool read(std::istream& in){
        constexpr double low[]={0,0,0,0,0,.001,.001,-36000,0,0,-16,-4,-4,-4,-4,0,0};
        constexpr double high[]={4,1,1,1,1,2,2,36000,1,1,16,4,4,4,4,1,1};
        for(int i=0;i<17;i++)if(!(in>>p[i])||!std::isfinite(p[i])||p[i]<low[i]||p[i]>high[i]||
            (i<3&&int(p[i])!=p[i]))return false;
        if(p[15]>p[16])return false;
        cs=std::cos(p[7]*.017453292519943295);sn=std::sin(p[7]*.017453292519943295);
        double count;
        if(!(in>>count)||count<0||count>2048||count!=int(count)||(count&&p[0]!=4))return false;
        if(count)brush=std::make_shared<std::vector<uint8_t>>(side*side,0);
        for(int i=0;i<count;i++){
            double x,y,r;
            if(!(in>>x>>y>>r)||!(x>=0&&x<=1&&y>=0&&y<=1&&std::abs(r)>=.002&&std::abs(r)<=.25))return false;
            int radius=int(std::ceil(std::abs(r)*side));
            x*=side-1;y*=side-1;
            for(int j=std::max(0,int(y)-radius);j<=std::min(side-1,int(y)+radius);++j)
            for(int k=std::max(0,int(x)-radius);k<=std::min(side-1,int(x)+radius);++k){
                double d=std::sqrt((j-y)*(j-y)+(k-x)*(k-x))/std::abs(r*side);
                if(d>=1)continue;
                auto& a=(*brush)[j*side+k];
                double w=smooth((1-d)/std::max(.001,p[8]));
                a=uint8_t(std::round(r<0?std::min(double(a),255*(1-w)):std::max(double(a),255*w)));
            }
        }
        return true;
    }
    double weight(const RGB& c,double x,double y)const{
        if(!p[1])return 0;
        const double dx=x-p[3],dy=y-p[4],u=(dx*cs+dy*sn)/p[5],v=(dy*cs-dx*sn)/p[6];
        const double f=std::max(.0001,p[8]);
        double w=1;
        if(p[0]==0)w=smooth((1-std::sqrt(u*u+v*v))/f);
        if(p[0]==1)w=smooth(.5-u/(2*f));
        if(p[0]==3){
            const double hi=std::max({c[0],c[1],c[2]}),d=hi-std::min({c[0],c[1],c[2]});
            if(d<1e-8)w=0;
            else{
                const double h=hi==c[0]?(c[1]-c[2])/d:hi==c[1]?2+(c[2]-c[0])/d:4+(c[0]-c[1])/d;
                w=smooth((1-std::abs(std::remainder(h/6-p[3],1.))/p[5])/f);
            }
        }
        if(p[0]==4){
            x*=side-1;y*=side-1;
            const int a=std::min(int(x),side-2),b=std::min(int(y),side-2);
            auto row=[&](int j){return (1-x+a)*(*brush)[j*side+a]+(x-a)*(*brush)[j*side+a+1];};
            w=brush?((1-y+b)*row(b)+(y-b)*row(b+1))/255.:0.;
        }
        if(p[15]>0||p[16]<1){
            const double l=display::encode(display::luma(c),0);
            if(p[15]>0)w*=smooth(1+(l-p[15])/(f*.25));
            if(p[16]<1)w*=smooth(1+(p[16]-l)/(f*.25));
        }
        return (p[2]?1-w:w)*p[9];
    }
    void apply(RGB& c,double w)const{
        if(w<=0)return;
        double l=display::luma(c);
        double gain=std::exp2(p[10]+p[11]*(2*l/(l+.18)-1));
        for(int i=0;i<3;i++){
            double tint=i==0?p[12]:i==1?-p[13]:-p[12];
            double adjusted=(l+(c[i]-l)*(1+p[14]))*gain*std::exp2(.5*tint);
            c[i]+=w*(std::max(0.,adjusted)-c[i]);
        }
    }
};
}
