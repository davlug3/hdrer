#pragma once
#include "display_color.h"
#include <istream>
#include "local_grade.h"

namespace hdrer {
// Recipe v2. All color transforms operate on a display copy, never merge data.
struct Grade {
    using RGB=display::RGB;
    std::array<double,56> v{};
    bool enabled=false, detail=false, hsl=false, curves=false;
    RGB gain{1,1,1};
    std::array<PointCurve,4> points;
    std::vector<LocalGrade> masks;
    std::array<int,12> links{};
    // Color wheels: lift RGB, gamma RGB, gain RGB (each -1..1), plus film
    // grain/halation amounts (0..1). Recipe v5 extension block.
    std::array<double,9> wheels{};
    double grain=0, halation=0;
    bool wheelsActive() const {
        if(grain>0||halation>0)return true;
        for(double v:wheels)if(v!=0)return true;
        return false;
    }
    std::array<std::vector<size_t>,12> children;
    int overlay=-1;
    int rootOf(int i)const{return links[i]<0?i:links[i]/3;}
    double combinedWeight(size_t i,const RGB& c,double x,double y)const{
        const auto& root=masks[i];
        if(!root.p[1])return 0;
        if(children[i].empty())return root.weight(c,x,y);
        double w=root.weight(c,x,y,false);
        for(size_t j:children[i]){
            if(!masks[j].p[1])continue;
            const double b=masks[j].weight(c,x,y);
            switch(links[j]%3){
                case 0:w=std::max(w,b);break;
                case 1:w*=1-b;break;
                case 2:w*=b;break;
            }
        }
        return w*root.p[9];
    }
    bool matte=false, sampleOnly=false;
    // Heal/clone spots: [destX, destY, radius, srcX, srcY] normalized.
    // Applied only by the single-photo editor (offset clone sampling).
    std::vector<std::array<double,5>> heal;
    bool healActive() const {return !heal.empty();}
    bool extensions(std::istream& in,bool combined=false,bool readWheels=false,bool readHeal=false){
        for(auto& line:points){
            if(!line.read(in))return false;
            if(!line.knots.empty())enabled=curves=true;
        }
        double count;
        if(!(in>>count)||count<0||count>12||count!=int(count))return false;
        masks.resize(int(count));
        for(auto& layer:masks)if(!layer.read(in))return false;
        if(combined||readWheels||readHeal){
            bool any=false;
            for(size_t i=0;i<masks.size();++i){
                double link;
                if(!readWheels&&masks.empty())return false;
                if(!(in>>link)||!std::isfinite(link)||link<-1||link>=count*3||link!=int(link))return false;
                links[i]=int(link);any|=link>=0;
            }
            // v5 always carries a links block (all -1 when independent);
            // v4 combined recipes must contain at least one real link.
            if(!any&&!readWheels&&!readHeal)return false;
            for(size_t i=0;i<masks.size();++i)if(links[i]>=0){
                const int parent=links[i]/3;
                if(size_t(parent)==i||links[parent]>=0)return false;
                children[parent].push_back(i);
            }
        }
        if(readWheels){
            double marker;
            if(!(in>>marker)||marker!=11)return false;
            for(double& v:wheels)if(!(in>>v)||!std::isfinite(v)||v<-1||v>1)return false;
            if(!(in>>grain)||!std::isfinite(grain)||grain<0||grain>1)return false;
            if(!(in>>halation)||!std::isfinite(halation)||halation<0||halation>1)return false;
            if(wheelsActive())enabled=true;
        }
        if(readHeal){
            double marker,count2;
            if(!(in>>marker)||marker!=14)return false;
            if(!(in>>count2)||!std::isfinite(count2)||count2<0||count2>256||count2!=int(count2))return false;
            heal.clear();
            for(int i=0;i<int(count2);++i){
                std::array<double,5> spot{};
                for(double& v:spot)if(!(in>>v)||!std::isfinite(v))return false;
                if(spot[2]<.002||spot[2]>.25)return false;
                for(int k:{0,1,3,4})if(spot[size_t(k)]<0||spot[size_t(k)]>1)return false;
                heal.push_back(spot);
            }
            if(healActive())enabled=true;
        }
        if(count)enabled=true;
        return true;
    }
    Grade(){
        links.fill(-1);
        v[1]=v[2]=1;
        for(int i=18;i<38;++i)v[i]=((i-18)%5)/4.;
    }
    bool read(std::istream& in){
        const Grade defaults;
        for(int i=0;i<56;++i){
            if(!(in>>v[i])||!std::isfinite(v[i]))return false;
            const bool control=i==0||i==2||(i>=18&&i<38);
            const bool channel=i>=15&&i<=17;
            const double lo=i==1?.001:control?-4:channel?-16:
                (i==9||i==10||i==11||i==14)?0:-10;
            const double hi=i==1?100:control?5:channel?16:10;
            if(v[i]<lo||v[i]>hi)return false;
            if(v[i]!=defaults.v[i]){
                enabled=true;
                if(i>=7&&i<=11)detail=true;
                if(i>=18&&i<38)curves=true;
                if(i>=38)hsl=true;
            }
        }
        if(v[0]>=v[2])return false;
        gain={std::exp2(v[15]+.5*v[3]),std::exp2(v[16]-.5*v[4]),std::exp2(v[17]-.5*v[3])};
        return true;
    }
    template<class Reader> RGB spatial(RGB c,int x,int y,int w,int h,Reader read)const{
        if(!detail)return c;
        const double l=display::luma(c);
        auto blur=[&](int step){
            RGB sum=c;double weight=1;
            for(int j=-1;j<=1;++j)for(int i=-1;i<=1;++i){
                int a=x+i*step,b=y+j*step;
                if((i==0&&j==0)||a<0||a>=w||b<0||b>=h)continue;
                RGB n{};if(!read(size_t(b)*w+a,n))continue;
                double delta=std::abs(display::luma(n)-l)/(.01+std::abs(l));
                double k=1/(1+delta*delta*12);
                for(int p=0;p<3;++p)sum[p]+=n[p]*k;
                weight+=k;
            }
            for(auto& a:sum)a/=weight;
            return sum;
        };
        if(v[10]>0 || v[11]>0){
            // Independent joint bilateral estimates in luminance and opponent
            // color. Scale tolerances with brightness to retain shadow detail.
            const double lum=std::min(1.,v[10]), chroma=std::min(1.,v[11]);
            const double scale=.012+.16*std::sqrt(std::abs(l))+.025*std::abs(l);
            const double sy=scale*(.32+lum), sc=scale*(.65+2*chroma);
            double sum=0, sq=0, wy=0, wc=0;
            RGB residual{};
            for(int j=-2;j<=2;++j)for(int i=-2;i<=2;++i){
                const int a=x+i,b=y+j;
                if(a<0||a>=w||b<0||b>=h)continue;
                RGB n=c;
                if((i||j)&&!read(size_t(b)*w+a,n))continue;
                const double d=display::luma(n)-l, spatialWeight=1./(1+.22*(i*i+j*j));
                const double z=d*d/(sy*sy);
                const double k=spatialWeight/(1+z*z);
                sum+=k*d;sq+=k*d*d;wy+=k;
                if(chroma){
                    RGB delta{};
                    double distance=0;
                    for(int p=0;p<3;p++){
                        delta[p]=n[p]-c[p]-d;
                        distance+=delta[p]*delta[p];
                    }
                    const double t=distance/(3*sc*sc);
                    const double q=spatialWeight/((1+t*t)*(1+d*d/(4*scale*scale)));
                    for(int p=0;p<3;p++)residual[p]+=q*delta[p];
                    wc+=q;
                }
            }
            const double mean=sum/wy;
            const double var=std::max(0.,sq/wy-mean*mean);
            const double noise=scale*scale*(.015+.12*lum);
            const double structure=std::max(0.,1-noise/std::max(1e-18,var));
            const double keep=1-lum*(1-structure);
            double dl=(1-keep)*mean;
            if(v[9])dl+=v[9]*1.6*keep*(l-display::luma(blur(1)));
            if(v[8])dl+=v[8]*keep*(l-display::luma(blur(3)));
            if(v[7])dl+=v[7]*(l+dl-display::luma(blur(std::max(5,std::min(w,h)/100))));
            for(int p=0;p<3;p++)c[p]=std::max(0.,c[p]+dl+(chroma?chroma*residual[p]/wc:0));
            return c;
        }
        const auto fine=blur(1);
        const double f=display::luma(fine);
        double dl=(v[9]*1.6-v[10])*(l-f);
        if(v[8])dl+=v[8]*(l-display::luma(blur(3)));
        if(v[7])dl+=v[7]*(l-display::luma(blur(std::max(5,std::min(w,h)/100))));
        for(int k=0;k<3;++k)c[k]=std::max(0.,c[k]+dl+v[11]*((fine[k]-f)-(c[k]-l)));
        return c;
    }
    double curve(int start,double x)const{
        const auto& line=points[(start-18)/5];
        if(!line.knots.empty())return line.sample(display::clamp(x));
        const double t=display::clamp(x)*4;
        const int i=std::min(3,int(t));
        return v[start+i]+(t-i)*(v[start+i+1]-v[start+i]);
    }
    RGB mixHsl(RGB c)const{
        const auto bounds=std::minmax_element(c.begin(),c.end());
        const double hi=*bounds.second,lo=*bounds.first,d=hi-lo;
        if(d<1e-9)return c;
        double l=(hi+lo)*.5,s=d/std::max(1e-12,1-std::abs(2*l-1));
        double h=hi==c[0]?(c[1]-c[2])/d:hi==c[1]?2+(c[2]-c[0])/d:4+(c[0]-c[1])/d;
        if(h<0)h+=6;
        const int i=int(h)%6;const double t=h-std::floor(h);
        auto mix=[&](int j){return (1-t)*v[38+3*i+j]+t*v[38+3*((i+1)%6)+j];};
        const double shift=mix(0),sat=mix(1),light=mix(2);
        h=std::fmod(h+shift+12,6.);
        l=display::clamp(l+light*std::min(l,1-l)*s);
        s=display::clamp(s*(1+sat));
        const double a=(1-std::abs(2*l-1))*s,b=a*(1-std::abs(std::fmod(h,2.)-1));
        const RGB hues[]={{a,b,0},{b,a,0},{0,a,b},{0,b,a},{b,0,a},{a,0,b}};
        c=hues[int(h)%6];for(auto& z:c)z+=l-a*.5;
        return c;
    }
    RGB color(RGB c,double x,double y)const{
        const double vignette=v[13]?std::exp2(-v[13]*(x*x+y*y)):1;
        for(int k=0;k<3;++k)c[k]*=gain[k]*vignette;
        const double l=display::luma(c);
        const double saturation=(1+v[6])*(1+v[5]*(1-display::clamp(
            (*std::max_element(c.begin(),c.end())-*std::min_element(c.begin(),c.end()))/std::max(.001,*std::max_element(c.begin(),c.end())))));
        for(int k=0;k<3;++k){
            double a=l+(c[k]-l)*saturation;
            if(v[12])a=(a-.18)*(1+.65*v[12])+.18;
            if(wheelsActive()){
                const double t=display::clamp(a);
                a+=wheels[k]*.18*(1.-t);
                a=std::pow(std::max(a,0.),1./(1.+.5*wheels[3+k]));
                a*=1.+.5*wheels[6+k]*t;
            }
            if(curves||hsl||v[0]||v[1]!=1||v[2]!=1){
                a=display::encode(a,0);
                a=std::pow(display::clamp((a-v[0])/(v[2]-v[0])),1/v[1]);
                if(curves)a=curve(23+5*k,curve(18,a));
                a=display::clamp(a);
                if(!hsl)a=display::decode(a,0);
            }
            c[k]=a;
        }
        if(hsl){c=mixHsl(c);for(auto& a:c)a=display::decode(a,0);}
        if(sampleOnly){
            for(auto& v:c)v=display::clamp(v);
            return c;
        }
        if(matte && overlay>=0 && size_t(overlay)<masks.size()){
            const auto a=display::decode(combinedWeight(rootOf(overlay),c,(x+1)*.5,(y+1)*.5),0);
            return {a,a,a};
        }
        const auto reference=c;
        double selection=0;
        for(size_t i=0;i<masks.size();++i){
            if(links[i]>=0)continue;
            double w=combinedWeight(i,reference,(x+1)*.5,(y+1)*.5);
            if(overlay>=0&&size_t(overlay)<masks.size()&&int(i)==rootOf(overlay))selection=w;
            masks[i].apply(c,w);
        }
        if(selection>0){
            const RGB red{1,.01,.06};
            for(int k=0;k<3;k++)c[k]+=.65*selection*(red[k]-c[k]);
        }
        return c;
    }
};
}
