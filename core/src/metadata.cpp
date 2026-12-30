#include "hdrer/photo.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace {
uint16_t be16(const uint8_t* p){return uint16_t(p[0])<<8|p[1];}
uint32_t be32(const uint8_t* p){return uint32_t(p[0])<<24|uint32_t(p[1])<<16|uint32_t(p[2])<<8|p[3];}

struct Tiff {
    const uint8_t* p;
    size_t n;
    bool little;
    bool fits(size_t off,size_t count)const{return off<=n&&count<=n-off;}
    uint16_t u16(size_t off)const{
        return little?uint16_t(p[off])|uint16_t(p[off+1])<<8:be16(p+off);
    }
    uint32_t u32(size_t off)const{
        return little?uint32_t(p[off])|uint32_t(p[off+1])<<8|uint32_t(p[off+2])<<16|uint32_t(p[off+3])<<24:be32(p+off);
    }
    bool ifd(uint32_t offset,hdrer_photo_info& out,bool exif,uint32_t& child)const{
        if(!fits(offset,2))return false;
        size_t count=u16(offset);
        if(count>4096||!fits(size_t(offset)+2,count*12+4))return false;
        for(size_t i=0;i<count;++i){
            size_t e=size_t(offset)+2+i*12;
            uint16_t tag=u16(e),type=u16(e+2);
            uint32_t num=u32(e+4);
            uint32_t bit=0;
            char* str=nullptr;
            double* rational=nullptr;
            uint32_t* integer=nullptr;
            if(!exif){
                if(tag==0x010f){bit=HDRER_EXIF_MAKE;str=out.make;}
                else if(tag==0x0110){bit=HDRER_EXIF_MODEL;str=out.model;}
                else if(tag==0x0112){bit=HDRER_EXIF_ORIENTATION;integer=&out.orientation;}
                else if(tag==0x8769){
                    if(type!=4||num!=1)return false;
                    child=u32(e+8);continue;
                }
            }else{
                if(tag==0x829a){bit=HDRER_EXIF_SHUTTER;rational=&out.seconds;}
                else if(tag==0x829d){bit=HDRER_EXIF_APERTURE;rational=&out.f_number;}
                else if(tag==0x8827){bit=HDRER_EXIF_ISO;}
                else if(tag==0xa434){bit=HDRER_EXIF_LENS;str=out.lens;}
                else if(tag==0x920a){bit=HDRER_EXIF_FOCAL;rational=&out.focal_mm;}
                else if(tag==0xa403){bit=HDRER_EXIF_WB;integer=&out.white_balance;}
                else if(tag==0xa001){bit=HDRER_EXIF_COLOR;integer=&out.color_space;}
            }
            if(!bit)continue;
            if(out.present&bit)return false;
            if(str){
                if(type!=2||!num||num>128)return false;
                size_t pos=num<=4?e+8:u32(e+8);
                if(!fits(pos,num))return false;
                size_t length=0;
                while(length<num&&p[pos+length])++length;
                if(length>=128)return false;
                std::memcpy(str,p+pos,length);str[length]=0;
                if(!length)continue;
            }else if(rational){
                if(type!=5||num!=1)return false;
                size_t pos=u32(e+8);
                if(!fits(pos,8)||!u32(pos+4))return false;
                *rational=double(u32(pos))/u32(pos+4);
                if(*rational<=0)return false;
            }else{
                if(num!=1||(type!=3&&type!=4))return false;
                uint32_t v=type==3?u16(e+8):u32(e+8);
                if(integer)*integer=v;
                else {if(!v)return false;out.iso=v;}
                if(bit==HDRER_EXIF_ORIENTATION&&(v<1||v>8))return false;
            }
            out.present|=bit;
        }
        return true;
    }
};
bool tiff(const uint8_t* p,size_t n,hdrer_photo_info& out){
    if(n<8)return false;
    bool little=p[0]=='I'&&p[1]=='I';
    if(!little&&!(p[0]=='M'&&p[1]=='M'))return false;
    Tiff t{p,n,little};
    if(t.u16(2)!=42)return false;
    uint32_t child=0,unused=0;
    return t.ifd(t.u32(4),out,false,child)&&(!child||t.ifd(child,out,true,unused));
}
bool valid_size(uint32_t w,uint32_t h){return w&&h&&w<=32766&&h<=32766&&uint64_t(w)*h<=200000000;}
bool jpeg(const uint8_t* p,size_t n,hdrer_photo_info& out){
    size_t i=2;bool exif=false;
    while(i<n){
        if(p[i++]!=0xff)return false;
        while(i<n&&p[i]==0xff)++i;
        if(i>=n)return false;
        uint8_t marker=p[i++];
        if(marker==0xda||marker==0xd9)break;
        if(marker==0x01||(marker>=0xd0&&marker<=0xd7))continue;
        if(n-i<2)return false;
        size_t len=be16(p+i);
        if(len<2||len>n-i)return false;
        const auto* data=p+i+2;size_t size=len-2;
        if(marker==0xe1&&size>=6&&std::memcmp(data,"Exif\0\0",6)==0){
            if(exif||!tiff(data+6,size-6,out))return false;
            exif=true;
        }
        if((marker>=0xc0&&marker<=0xcf)&&marker!=0xc4&&marker!=0xc8&&marker!=0xcc){
            if(size<6||data[0]!=8)return false;
            uint32_t h=be16(data+1),w=be16(data+3);
            if(out.width&&(out.width!=w||out.height!=h))return false;
            if(data[5]!=1&&data[5]!=3)return false;
            out.width=w;out.height=h;
        }
        i+=len;
    }
    return valid_size(out.width,out.height);
}
bool png(const uint8_t* p,size_t n,hdrer_photo_info& out){
    size_t i=8;bool first=true,exif=false,end=false;
    while(n-i>=12){
        size_t len=be32(p+i);
        if(len>n-i-12)return false;
        const auto* name=p+i+4;const auto* data=p+i+8;
        if(first){
            if(std::memcmp(name,"IHDR",4)||len!=13||data[8]!=8)return false;
            out.width=be32(data);out.height=be32(data+4);
            if(!valid_size(out.width,out.height))return false;
            // Reject alpha-bearing images: compositing would change measurements.
            if(data[9]!=0&&data[9]!=2)return false;
            first=false;
        }
        if(!std::memcmp(name,"tRNS",4))return false;
        if(!std::memcmp(name,"eXIf",4)){
            if(exif||!tiff(data,len,out))return false;
            exif=true;
        }
        if(!std::memcmp(name,"IEND",4)){end=len==0;break;}
        i+=len+12;
    }
    return end&&!first;
}
bool equal_tag(const hdrer_photo_info& a,const hdrer_photo_info& b,uint32_t bit){
    if((a.present&bit)!=(b.present&bit))return false;
    if(!(a.present&bit))return true;
    switch(bit){
    case HDRER_EXIF_LENS:return std::strncmp(a.lens,b.lens,sizeof(a.lens))==0;
    case HDRER_EXIF_FOCAL:return a.focal_mm==b.focal_mm;
    case HDRER_EXIF_WB:return a.white_balance==b.white_balance;
    case HDRER_EXIF_COLOR:return a.color_space==b.color_space;
    default:return false;
    }
}
}
extern "C" hdrer_status hdrer_photo_metadata(const uint8_t* bytes,size_t size,hdrer_photo_info* info){
    if(!bytes||!info||size<8||size>256u*1024u*1024u)return HDRER_INVALID_ARGUMENT;
    hdrer_photo_info out{};
    bool ok=bytes[0]==0xff&&bytes[1]==0xd8?jpeg(bytes,size,out):
        std::memcmp(bytes,"\x89PNG\r\n\x1a\n",8)==0?png(bytes,size,out):false;
    if(!ok)return HDRER_INVALID_ARGUMENT;
    if(out.orientation>=5&&out.orientation<=8)std::swap(out.width,out.height);
    *info=out;return HDRER_OK;
}
extern "C" hdrer_status hdrer_photo_exposure_schedule(const hdrer_photo_info* info,size_t count,float* seconds){
    if(!info||!seconds||!count||count>250)return HDRER_INVALID_ARGUMENT;
    constexpr uint32_t required=HDRER_EXIF_SHUTTER|HDRER_EXIF_APERTURE|HDRER_EXIF_ISO|HDRER_EXIF_MAKE|HDRER_EXIF_MODEL;
    for(size_t i=0;i<count;++i){
        const auto& a=info[0];const auto& b=info[i];
        if((b.present&required)!=required||!b.make[0]||!b.model[0]||
           !std::isfinite(b.seconds)||!std::isfinite(b.iso)||!std::isfinite(b.f_number)||
           b.seconds<=0||b.seconds>std::numeric_limits<float>::max()||float(b.seconds)<=0||b.iso<=0||b.f_number<=0||
           a.f_number!=b.f_number||
           std::strncmp(a.make,b.make,sizeof(a.make))||std::strncmp(a.model,b.model,sizeof(a.model)))return HDRER_INVALID_ARGUMENT;
        for(uint32_t bit:{HDRER_EXIF_LENS,HDRER_EXIF_FOCAL,HDRER_EXIF_WB,HDRER_EXIF_COLOR})
            if(!equal_tag(a,b,bit))return HDRER_INVALID_ARGUMENT;
    }
    // Exposure schedule is ISO-normalized relative exposure (seconds *
    // ISO/100) so brackets with varying ISO normalize scene-linear radiance
    // correctly; alignment separately uses raw seconds + ISO metadata.
    for(size_t i=0;i<count;++i){
        const double exposure=double(info[i].seconds)*double(info[i].iso)/100.0;
        if(!std::isfinite(exposure)||exposure<=0||float(exposure)<=0||
           float(exposure)>std::numeric_limits<float>::max())
            return HDRER_INVALID_ARGUMENT;
        seconds[i]=float(exposure);
    }
    return HDRER_OK;
}
