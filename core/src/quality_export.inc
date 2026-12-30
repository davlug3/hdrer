// Included inside the private project namespace. Baseline uncompressed
// scanline OpenEXR and little-endian TIFF writers avoid optional codecs.
// Both formats retain explicit coverage as an alpha channel.
struct Crop { uint32_t x=0,y=0,w=0,h=0; };
Crop covered_rectangle(const uint8_t* mask,uint32_t w,uint32_t h) {
    Crop best;std::vector<uint32_t> height(w),stack;
    for(uint32_t y=0;y<h;++y){
        for(uint32_t x=0;x<w;++x)height[x]=mask[size_t(y)*w+x]?height[x]+1:0;
        stack.clear();
        for(uint32_t x=0;x<=w;++x){
            uint32_t cur=x==w?0:height[x];
            while(!stack.empty()&&height[stack.back()]>cur){
                uint32_t ht=height[stack.back()];stack.pop_back();
                uint32_t left=stack.empty()?0:stack.back()+1;
                if(uint64_t(x-left)*ht>uint64_t(best.w)*best.h)best={left,y+1-ht,x-left,ht};
            }
            if(x<w)stack.push_back(x);
        }
    }
    require(best.w&&best.h);return best;
}
using Bytes=std::vector<uint8_t>;
void le(Bytes& b,uint64_t v,unsigned bytes){for(unsigned i=0;i<bytes;++i)b.push_back(uint8_t(v>>(8*i)));}
void fp(Bytes& b,float v){uint32_t bits;std::memcpy(&bits,&v,4);le(b,bits,4);}
void zstr(Bytes& b,const char* s){while(*s)b.push_back(uint8_t(*s++));b.push_back(0);}
void attr(Bytes& h,const char* name,const char* type,const Bytes& v){
    zstr(h,name);zstr(h,type);le(h,v.size(),4);h.insert(h.end(),v.begin(),v.end());
}
void emit(std::ostream& out,const Bytes& b){
    out.write(reinterpret_cast<const char*>(b.data()),std::streamsize(b.size()));require(bool(out));
}
// IEEE-754 binary16 conversion with round-to-nearest-even. Half export rejects
// values outside the finite half range instead of clipping; underflow below
// the subnormal range is deterministic zero.
uint16_t half_bits(float value){
    require(std::isfinite(value));
    require(std::fabs(value)<=65504.0f);
    uint32_t bits;std::memcpy(&bits,&value,4);
    const uint16_t sign=uint16_t((bits>>16)&0x8000u);
    const int32_t exponent=int32_t((bits>>23)&0xffu)-127;
    const uint32_t mantissa=bits&0x7fffffu;
    if(exponent>15)require(false);
    if(exponent>=-14){
        uint32_t h_exp=uint32_t(exponent+15)<<10;
        uint32_t rounded=mantissa>>13;
        const uint32_t rem=mantissa&0x1fffu;
        if(rem>0x1000u||(rem==0x1000u&&(rounded&1u)))++rounded;
        if(rounded==0x400u){rounded=0;h_exp+=0x400u;require(h_exp<(31u<<10));}
        return uint16_t(sign|h_exp|rounded);
    }
    if(exponent<-25)return sign;
    const uint32_t sig=mantissa|0x800000u;
    const int shift=-exponent-1;
    uint32_t q=sig>>shift;
    if(shift>0){
        const uint32_t rem=sig&((1u<<shift)-1u);
        const uint32_t halfway=1u<<(shift-1);
        if(rem>halfway||(rem==halfway&&(q&1u)))++q;
    }
    if(q>=0x400u)return uint16_t(sign|0x0400u);
    return uint16_t(sign|q);
}
void write_exr(std::ostream& out,const float* bgr,const uint8_t* mask,uint32_t stride,Crop crop,int space=0,bool half=false,float white_luminance=1.f){
    require(std::isfinite(white_luminance)&&white_luminance>0);
    Bytes h,channels,box,value;
    le(h,20000630,4);le(h,2,4);
    for(const char* c:{"A","B","G","R"}){
        zstr(channels,c);le(channels,half?1:2,4);le(channels,0,4);le(channels,1,4);le(channels,1,4);
    }
    channels.push_back(0);attr(h,"channels","chlist",channels);
    attr(h,"compression","compression",Bytes{0});
    for(uint32_t n:{0u,0u,crop.w-1,crop.h-1})le(box,n,4);
    attr(h,"dataWindow","box2i",box);attr(h,"displayWindow","box2i",box);
    attr(h,"lineOrder","lineOrder",Bytes{0});
    fp(value,1);attr(h,"pixelAspectRatio","float",value);attr(h,"screenWindowWidth","float",value);
    value.clear();fp(value,0);fp(value,0);attr(h,"screenWindowCenter","v2f",value);
    value.clear();fp(value,white_luminance);attr(h,"whiteLuminance","float",value);
    value.clear(); // linear sRGB / Rec.709 primaries and D65 white
    const auto p=hdrer::display::spaces[space];
    for(double v:{p.rx,p.ry,p.gx,p.gy,p.bx,p.by,p.wx,p.wy})fp(value,float(v));
    const auto matrix=hdrer::display::conversion(0,space);
    attr(h,"chromaticities","chromaticities",value);h.push_back(0);
    const uint64_t sample_bytes=half?2:4;
    uint64_t offset=h.size()+uint64_t(crop.h)*8,row_bytes=uint64_t(crop.w)*4*sample_bytes;
    for(uint32_t y=0;y<crop.h;++y)le(h,offset+y*(8+row_bytes),8);
    emit(out,h);
    Bytes row;row.reserve(size_t(row_bytes+8));
    for(uint32_t y=0;y<crop.h;++y){
        row.clear();le(row,y,4);le(row,row_bytes,4);
        size_t start=size_t(y+crop.y)*stride+crop.x;
        for(int ch=-1;ch<3;++ch)for(uint32_t x=0;x<crop.w;++x){
            const bool valid=mask[start+x]!=0;
            const float* pixel=bgr+(start+x)*3;
            float v=ch<0?float(valid):!valid?0.f:space==0?pixel[ch]:float(hdrer::display::mul(matrix,hdrer::display::RGB{pixel[2],pixel[1],pixel[0]})[2-ch]);
            require(std::isfinite(v));
            if(half)le(row,half_bits(v),2);else fp(row,v);
        }
        emit(out,row);
    }
}
void write_tiff(std::ostream& out,const float* bgr,const uint8_t* mask,uint32_t w,uint32_t h,Crop crop,bool hdr,float ev=0){
    // Classic TIFF offsets are safe at the engine's 200 MP limit (1.6 GB).
    constexpr uint32_t entries=13, bits=8+2+entries*12+4, pixels=bits+8;
    uint32_t size=crop.w*crop.h*8;
    Bytes header{'I','I'};le(header,42,2);le(header,8,4);le(header,entries,2);
    auto tag=[&](uint32_t id,uint32_t type,uint32_t count,uint32_t v){
        le(header,id,2);le(header,type,2);le(header,count,4);le(header,v,4);
    };
    tag(256,4,1,crop.w);tag(257,4,1,crop.h);tag(258,3,4,bits);
    tag(259,3,1,1);tag(262,3,1,2);tag(273,4,1,pixels);
    tag(274,3,1,1);tag(277,3,1,4);tag(278,4,1,crop.h);tag(279,4,1,size);
    tag(284,3,1,1);tag(338,3,1,2);tag(339,3,1,1);
    le(header,0,4);for(int i=0;i<4;++i)le(header,16,2);require(header.size()==pixels);emit(out,header);
    float key=1;if(hdr)check(hdrer_exposure_key(bgr,mask,w,h,size_t(w)*3,w,&key));
    std::vector<uint16_t> codes(size_t(crop.w)*3);
    Bytes row;row.reserve(size_t(crop.w)*8);
    for(uint32_t y=0;y<crop.h;++y){
        size_t start=size_t(y+crop.y)*w+crop.x;
        if(hdr)check(hdrer_tone_u16(bgr+start*3,mask+start,crop.w,key,ev,codes.data()));
        else for(size_t j=0;j<size_t(crop.w)*3;++j){
            float v=bgr[start*3+j];require(std::isfinite(v));
            v=std::clamp(v*std::exp2(ev),0.f,1.f);
            codes[j]=uint16_t(std::lround(65535*(v<=.0031308f?12.92f*v:1.055f*std::pow(v,1.f/2.4f)-.055f)));
        }
        row.clear();
        for(uint32_t x=0;x<crop.w;++x){
            bool valid=mask[start+x]!=0;
            for(int ch=2;ch>=0;--ch)le(row,valid?codes[size_t(x)*3+ch]:0,2);
            le(row,valid?65535:0,2);
        }
        emit(out,row);
    }
}
