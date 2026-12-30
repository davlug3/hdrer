#pragma once
// Portable display/output transforms. Internal storage is scene-linear
// Rec.709/sRGB primaries, BGR float. No conversion changes the master.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <vector>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <string>
namespace hdrer::display {
using RGB=std::array<double,3>;
using Mat=std::array<RGB,3>;
struct Primaries { double rx,ry,gx,gy,bx,by,wx,wy; };
inline constexpr Primaries spaces[]={
    {.64,.33,.30,.60,.15,.06,.3127,.3290}, // sRGB
    {.68,.32,.265,.69,.15,.06,.3127,.3290}, // P3
    {.64,.33,.21,.71,.15,.06,.3127,.3290}, // Adobe RGB
    {.64,.33,.30,.60,.15,.06,.3127,.3290}, // Rec.709
    {.708,.292,.170,.797,.131,.046,.3127,.3290}, // Rec.2020
    {.713,.293,.165,.830,.128,.044,.32168,.33767} // ACEScg AP1 D60
};
inline RGB mul(const Mat& m,const RGB& v){
    RGB o{};for(int i=0;i<3;++i)for(int j=0;j<3;++j)o[i]+=m[i][j]*v[j];return o;
}
inline Mat mul(const Mat& a,const Mat& b){
    Mat o{};for(int i=0;i<3;++i)for(int j=0;j<3;++j)for(int k=0;k<3;++k)o[i][j]+=a[i][k]*b[k][j];return o;
}
inline Mat inverse(Mat a) {
    Mat b{{{1,0,0},{0,1,0},{0,0,1}}};
    for(int k=0;k<3;++k){
        int p=k;for(int i=k+1;i<3;++i)if(std::abs(a[i][k])>std::abs(a[p][k]))p=i;
        std::swap(a[p],a[k]);std::swap(b[p],b[k]);double f=a[k][k];
        if(std::abs(f)<1e-12)throw std::runtime_error("Singular color matrix");
        for(int j=0;j<3;++j){a[k][j]/=f;b[k][j]/=f;}
        for(int i=0;i<3;++i)if(i!=k){f=a[i][k];for(int j=0;j<3;++j){a[i][j]-=f*a[k][j];b[i][j]-=f*b[k][j];}}
    }return b;
}
inline RGB xy(double x,double y){return {x/y,1,(1-x-y)/y};}
inline Mat xyz(const Primaries& p){
    RGB r=xy(p.rx,p.ry),g=xy(p.gx,p.gy),b=xy(p.bx,p.by);
    Mat a{{{r[0],g[0],b[0]},{r[1],g[1],b[1]},{r[2],g[2],b[2]}}};
    RGB s=mul(inverse(a),xy(p.wx,p.wy));for(auto& row:a)for(int j=0;j<3;++j)row[j]*=s[j];return a;
}
inline Mat adapt(const RGB& from,const RGB& to){
    const Mat br{{{.8951,.2664,-.1614},{-.7502,1.7135,.0367},{.0389,-.0685,1.0296}}};
    auto a=mul(br,from),b=mul(br,to);Mat d{};for(int i=0;i<3;++i)d[i][i]=b[i]/a[i];
    return mul(inverse(br),mul(d,br));
}
inline Mat conversion(int from,int to){
    if(from<0||from>5||to<0||to>5)throw std::runtime_error("Invalid color space");
    auto a=spaces[from],b=spaces[to];
    return mul(inverse(xyz(b)),mul(adapt(xy(a.wx,a.wy),xy(b.wx,b.wy)),xyz(a)));
}
inline double luma(const RGB& v){return .2126*v[0]+.7152*v[1]+.0722*v[2];}
inline double clamp(double x){return std::clamp(x,0.,1.);}
// Transfer IDs: sRGB, gamma 2.19921875, Rec.709, HLG, ST2084 PQ, linear.
// PQ value 1.0 denotes 10000 cd/m2; the caller sets absolute peak scaling.
inline double encode(double x,int transfer){
    x=clamp(x);
    switch(transfer){
    case 0:return x<=.0031308?12.92*x:1.055*std::pow(x,1/2.4)-.055;
    case 1:return std::pow(x,256./563);
    case 2:return x<.018?4.5*x:1.099*std::pow(x,.45)-.099;
    case 3:return x<=1./12?std::sqrt(3*x):.17883277*std::log(12*x-.28466892)+.55991073;
    case 4:{double p=std::pow(x,2610./16384);return std::pow((3424./4096+2413./128*p)/(1+2392./128*p),2523./32);}
    case 5:return x;
    default:throw std::runtime_error("Invalid transfer");
    }
}
inline double decode(double x,int transfer){
    x=clamp(x);
    switch(transfer){
    case 0:return x<=.04045?x/12.92:std::pow((x+.055)/1.055,2.4);
    case 1:return std::pow(x,563./256);
    case 2:return x<.081?x/4.5:std::pow((x+.099)/1.099,1/.45);
    case 3:return x<=.5?x*x/3:(std::exp((x-.55991073)/.17883277)+.28466892)/12;
    case 4:{double p=std::pow(x,32./2523);return std::pow(std::max(0.,p-3424./4096)/(2413./128-2392./128*p),16384./2610);}
    case 5:return x;
    default:throw std::runtime_error("Invalid transfer");
    }
}
// Global tone curves: Reinhard, Drago adaptive log, Durand-style base/detail,
// Hable filmic, ACES-inspired rational fit, local adaptive Reinhard.
inline double tone(double x,double peak,double local,int method){
    x=std::max(0.,x);peak=std::max(1.,peak);local=std::max(1e-8,local);
    switch(method){
    case 0:return x/(1+x);
    case 1:return std::log1p(x)/std::log1p(peak)*std::log(10.)/std::log(2+8*std::pow(clamp(x/peak),std::log(.85)/std::log(.5)));
    case 2:{double base=local/(1+local);return base*std::pow(x/local,.75);}
    case 3:{auto h=[](double v){return ((v*(.15*v+.05)+.004)/(v*(.15*v+.5)+.06))-.02/.3;};return h(x)/h(11.2);}
    case 4:return x*(2.51*x+.03)/(x*(2.43*x+.59)+.14);
    case 5:{double v=x/std::sqrt(local+.01);return v/(1+v);}
    // AgX-style log2 sigmoid (default contrast) on scene luminance. Scalar
    // luminance path preserves the existing chroma-ratio render contract; the
    // per-channel inset/outset matrix transform remains a GPU-proof option.
    case 6:{
        // AgX-style log2 sigmoid: scene luminance is mapped over
        // [-12.47393, 4.026069] EV through a renormalized logistic curve
        // (endpoints exactly 0 and 1). This is the scalar-luminance form;
        // the full AgX inset/outset matrix transform is not claimed here.
        const double min_ev=-12.47393,max_ev=4.026069;
        const double log_v=std::log2(std::max(x,1e-10));
        const double t=clamp((log_v-min_ev)/(max_ev-min_ev));
        const double k=12.0, mid=0.5;
        auto logistic=[&](double u){return 1.0/(1.0+std::exp(-k*(u-mid)));};
        const double lo=logistic(0.0),hi=logistic(1.0);
        return clamp((logistic(t)-lo)/std::max(1e-12,hi-lo));
    }
    // ACES fitted RRT+ODT (Stephen Hill fit). For neutral Rec.709 input the
    // ACES input/output matrix row sums are unity, so the scalar luminance
    // curve equals the fitted transform; gamut mapping still runs afterwards.
    case 7:{
        auto fit=[](double v){
            return (v*(v+0.0245786)-0.000090537)/(v*(0.983729*v+0.432951)+0.238081);
        };
        return clamp(fit(std::max(0.,x)));
    }
    default:throw std::runtime_error("Invalid tone operator");
    }
}
inline RGB gamut(RGB v,double y){
    y=clamp(y);double mix=1;
    for(auto x:v){if(x>1)mix=std::min(mix,(1-y)/std::max(x-y,1e-12));if(x<0)mix=std::min(mix,y/std::max(y-x,1e-12));}
    for(auto& x:v)x=clamp(y+mix*(x-y));
    return v;
}
struct Cube {
    int n=0;RGB lo{0,0,0},hi{1,1,1};std::vector<RGB> values;
    explicit Cube(const char* path=nullptr){
        if(!path||!*path)return;
        std::ifstream in(path,std::ios::ate);if(!in||in.tellg()>32*1024*1024)throw std::runtime_error("Cannot read LUT or LUT too large");
        in.seekg(0);
        std::string line;size_t lines=0;
        while(std::getline(in,line)){
            if(++lines>300000||line.size()>4096)throw std::runtime_error("LUT too large");
            line=line.substr(0,line.find('#'));std::istringstream s(line);std::string k;if(!(s>>k))continue;
            if(k=="TITLE")continue;
            if(k=="LUT_3D_SIZE"){if(n||!(s>>n)||n<2||n>64)throw std::runtime_error("LUT size must be 2..64");}
            else if(k=="DOMAIN_MIN"||k=="DOMAIN_MAX"){auto& v=k=="DOMAIN_MIN"?lo:hi;for(auto& x:v)if(!(s>>x)||!std::isfinite(x))throw std::runtime_error("Invalid LUT domain");}
            else {if(!n||values.size()>=size_t(n)*n*n)throw std::runtime_error("Unsupported LUT format");RGB v;std::istringstream row(line);for(auto& x:v)if(!(row>>x)||!std::isfinite(x)||std::abs(x)>16)throw std::runtime_error("Invalid LUT value");std::string extra;if(row>>extra)throw std::runtime_error("Invalid LUT row");values.push_back(v);}
        }
        if(n<2||values.size()!=size_t(n)*n*n)throw std::runtime_error("Incomplete LUT");
        for(int i=0;i<3;++i)if(!(hi[i]>lo[i]))throw std::runtime_error("Invalid LUT domain");
    }
    RGB apply(RGB v)const{
        if(!n)return v;
        int a[3];double f[3];for(int i=0;i<3;++i){double p=clamp((v[i]-lo[i])/(hi[i]-lo[i]))*(n-1);a[i]=std::min(n-2,int(p));f[i]=p-a[i];}
        RGB o{};for(int b=0;b<2;++b)for(int g=0;g<2;++g)for(int r=0;r<2;++r){
            double w=(r?f[0]:1-f[0])*(g?f[1]:1-f[1])*(b?f[2]:1-f[2]);
            auto& c=values[((a[2]+b)*n+a[1]+g)*n+a[0]+r];for(int i=0;i<3;++i)o[i]+=w*c[i];
        }
        return o;
    }
};
inline RGB render(RGB rgb,const Mat& m,bool hdr,double scale,double peak,double local,int method,int transfer,const Cube& lut,double pqPeak=1000){
    double y=std::max(0.,luma(rgb)),out=y*scale;
    if(hdr)out=tone(out,peak,local,method);
    for(auto& x:rgb)x=y>1e-12?x*out/y:0;
    rgb=gamut(mul(m,rgb),out);
    for(auto& x:rgb)x=encode(x*(transfer==4?pqPeak/10000:1),transfer);
    return lut.apply(rgb);
}
}
