#pragma once
#include "display_color.h"
#include <iterator>
#include <map>
namespace hdrer::display {
// Restricted RGB matrix/TRC ICC output profiles (v2/v4). CLUT-based
// profiles and non-RGB/XYZ profiles are explicitly rejected, never faked.
struct IccMatrix {
    std::vector<uint8_t> bytes;
    Mat matrix;
    std::array<std::vector<double>,3> curves;
    static void require(bool ok){if(!ok)throw std::runtime_error("Unsupported or malformed matrix/TRC ICC profile");}
    uint32_t u32(size_t p) const {require(p<=bytes.size()&&bytes.size()-p>=4);return (uint32_t(bytes[p])<<24)|(uint32_t(bytes[p+1])<<16)|(uint32_t(bytes[p+2])<<8)|bytes[p+3];}
    uint16_t u16(size_t p) const {require(p<=bytes.size()&&bytes.size()-p>=2);return uint16_t((uint16_t(bytes[p])<<8)|bytes[p+1]);}
    double fixed(size_t p) const{return int32_t(u32(p))/65536.;}
    std::string sig(size_t p)const{require(p<=bytes.size()&&bytes.size()-p>=4);return std::string(bytes.begin()+p,bytes.begin()+p+4);}
    explicit IccMatrix(const char* path){
        std::ifstream in(path,std::ios::binary|std::ios::ate);
        require(bool(in));auto size=in.tellg();require(size>=132&&size<=4*1024*1024);
        bytes.resize(size_t(size));in.seekg(0);in.read(reinterpret_cast<char*>(bytes.data()),size);require(bool(in));
        require(u32(0)==bytes.size()&&sig(36)=="acsp"&&sig(16)=="RGB "&&sig(20)=="XYZ ");
        require(bytes[8]==2||bytes[8]==4);
        require(sig(12)=="mntr"||sig(12)=="scnr"||sig(12)=="spac");
        auto count=u32(128);require(count<=256&&132+12*count<=bytes.size());
        std::map<std::string,std::pair<size_t,size_t>> tags;
        for(uint32_t i=0;i<count;++i){
            size_t p=132+i*12,off=u32(p+4),len=u32(p+8);auto name=sig(p);
            require(off>=132+12*count&&off<=bytes.size()&&len>=8&&len<=bytes.size()-off);
            require(name.substr(0,3)!="A2B"&&name.substr(0,3)!="B2A"&&name.substr(0,3)!="D2B"&&name.substr(0,3)!="B2D");
            require(tags.emplace(name,std::make_pair(off,len)).second);
        }
        Mat forward{};
        const char* xt[]={"rXYZ","gXYZ","bXYZ"};const char* ct[]={"rTRC","gTRC","bTRC"};
        for(int c=0;c<3;++c){
            require(tags.count(xt[c])&&tags.count(ct[c]));auto [off,len]=tags.at(xt[c]);
            require(len>=20&&sig(off)=="XYZ ");
            for(int j=0;j<3;++j){forward[j][c]=fixed(off+8+j*4);require(std::abs(forward[j][c])<=4);}
            auto [t,n]=tags.at(ct[c]);auto type=sig(t);
            curves[c].reserve(4097);
            if(type=="curv"){
                require(n>=12);auto samples=u32(t+8);require(samples<=32768&&12+2ull*samples<=n);
                if(samples==1)require(u16(t+12)>0);
                for(int k=0;k<=4096;++k){
                    double x=k/4096.,y=x;
                    if(samples==1)y=std::pow(x,u16(t+12)/256.);
                    else if(samples>1){double pos=x*(samples-1);uint32_t a=std::min(samples-2,uint32_t(pos));double f=pos-a;y=((1-f)*u16(t+12+a*2)+f*u16(t+14+a*2))/65535.;}
                    curves[c].push_back(y);
                }
            }else if(type=="para"){
                require(n>=12);auto typeId=u16(t+8);const int lengths[]={1,3,4,5,7};
                require(typeId<=4&&n>=size_t(12+4*lengths[typeId]));
                double p[7]{};for(int i=0;i<lengths[typeId];++i)p[i]=fixed(t+12+i*4);
                require(p[0]>0&&(typeId==0||p[1]>0));
                for(int k=0;k<=4096;++k){
                    double x=k/4096.,y=0;
                    if(typeId==0)y=std::pow(x,p[0]);
                    else if(typeId==1)y=x>=-p[2]/p[1]?std::pow(std::max(0.,p[1]*x+p[2]),p[0]):0;
                    else if(typeId==2)y=x>=-p[2]/p[1]?std::pow(std::max(0.,p[1]*x+p[2]),p[0])+p[3]:p[3];
                    else if(typeId==3)y=x>=p[4]?std::pow(std::max(0.,p[1]*x+p[2]),p[0]):p[3]*x;
                    else y=x>=p[4]?std::pow(std::max(0.,p[1]*x+p[2]),p[0])+p[5]:p[3]*x+p[6];
                    curves[c].push_back(y);
                }
            }else require(false);
            const auto& curve=curves[c];
            require(curve.front()>=-.001&&curve.back()<=1.01&&curve.back()>.85);
            for(size_t i=0;i<curve.size();++i)require(std::isfinite(curve[i])&&(i==0||curve[i]>=curve[i-1]-1e-8));
        }
        const auto work=spaces[0];matrix=mul(inverse(forward),mul(adapt(xy(work.wx,work.wy),RGB{.9642,1,.8249}),xyz(work)));
        for(auto& row:matrix)for(double v:row)require(std::isfinite(v)&&std::abs(v)<20);
    }
    double encode(double v,int c)const{
        const auto& curve=curves[c];v=clamp(v);
        auto it=std::lower_bound(curve.begin(),curve.end(),v);
        if(it==curve.begin())return 0;if(it==curve.end())return 1;
        const size_t i=size_t(it-curve.begin());double f=(v-curve[i-1])/std::max(1e-12,curve[i]-curve[i-1]);
        return (i-1+f)/(curve.size()-1);
    }
};
}
