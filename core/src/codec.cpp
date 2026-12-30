#include "hdrer/codec.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <new>
#include <iomanip>
#include <sstream>
#include <string>
#include <vector>

struct hdrer_rgbe_reader {
    hdrer_read_fn read;
    void* context;
    uint32_t width=0,height=0,row=0;
    bool failed=false;
    std::vector<uint8_t> bytes;
    hdrer_rgbe_metadata metadata{1.0,0,0,{0,0},{0}, {0,0}};
};
struct hdrer_rgbe_writer {
    hdrer_write_fn write;
    void* context;
    uint32_t width,height,row=0;
    bool failed=false;
    std::vector<uint8_t> bytes;
    double scale=1.0;
};

namespace {
bool dimensions(uint32_t w,uint32_t h){
    return w>0&&h>0&&uint64_t(w)*h<=200000000&&w<=200000000;
}
bool exact(hdrer_rgbe_reader& r,uint8_t* p,size_t n){
    return r.read(r.context,p,n)==n;
}
bool emit(hdrer_rgbe_writer& w,const uint8_t* p,size_t n){
    return w.write(w.context,p,n)==n;
}
bool line(hdrer_rgbe_reader& r,std::string& s,size_t limit){
    s.clear();
    for(size_t i=0;i<limit;++i){
        uint8_t c;
        if(!exact(r,&c,1))return false;
        if(c=='\n'){
            if(!s.empty()&&s.back()=='\r')s.pop_back();
            return true;
        }
        if(c==0)return false;
        s.push_back(char(c));
    }
    return false;
}
bool header(hdrer_rgbe_reader& r){
    std::string s;
    if(!line(r,s,1024)||(s!="#?RADIANCE"&&s!="#?RGBE"))return false;
    bool format=false,ended=false;
    double exposure=1.0;
    for(int i=0;i<128;++i){
        if(!line(r,s,4096))return false;
        if(s.find_first_not_of(" \t")==std::string::npos){ended=true;break;}
        if(s.rfind("FORMAT=",0)==0){
            format=s=="FORMAT=32-bit_rle_rgbe";
        }else if(s.rfind("EXPOSURE=",0)==0){
            std::istringstream in(s.substr(9));
            double value=0;std::string extra;
            if(!(in>>value)||in>>extra||!std::isfinite(value)||value<=0.0)return false;
            exposure*=value;
            if(!std::isfinite(exposure)||exposure<=0.0)return false;
        }else if(s.rfind("PRIMARIES=",0)==0){
            std::istringstream in(s.substr(10));
            for(int k=0;k<8;++k)if(!(in>>r.metadata.primaries[k])||!std::isfinite(r.metadata.primaries[k]))return false;
            std::string extra;if(in>>extra)return false;
            r.metadata.has_primaries=1;
        }else if(s.rfind("WHITE-POINT=",0)==0){
            std::istringstream in(s.substr(12));
            for(int k=0;k<2;++k)if(!(in>>r.metadata.white_point[k])||!std::isfinite(r.metadata.white_point[k]))return false;
            std::string extra;if(in>>extra)return false;
            r.metadata.has_white_point=1;
        }
    }
    r.metadata.exposure=exposure;
    if(!ended||!format||!line(r,s,256))return false;
    std::istringstream in(s);
    std::string a,b,extra;
    uint64_t h,w;
    if(!(in>>a>>h>>b>>w)||in>>extra||a!="-Y"||b!="+X"||
       w>UINT32_MAX||h>UINT32_MAX||!dimensions(uint32_t(w),uint32_t(h)))return false;
    r.width=uint32_t(w);r.height=uint32_t(h);
    return true;
}
bool read_scanline(hdrer_rgbe_reader& r){
    uint8_t p[4];
    if(!exact(r,p,4))return false;
    auto& b=r.bytes;
    const uint32_t w=r.width;
    if(w>=8&&w<=32767&&p[0]==2&&p[1]==2&&!(p[2]&128)){
        if((uint32_t(p[2])<<8|p[3])!=w)return false;
        for(size_t c=0;c<4;++c){
            uint32_t x=0;
            while(x<w){
                uint8_t n;
                if(!exact(r,&n,1)||n==0)return false;
                uint32_t count=n>128?n-128:n;
                if(count>w-x)return false;
                if(n>128){
                    uint8_t value;
                    if(!exact(r,&value,1))return false;
                    for(uint32_t j=0;j<count;++j)b[size_t(x+j)*4+c]=value;
                }else{
                    uint8_t literal[128];
                    if(!exact(r,literal,count))return false;
                    for(uint32_t j=0;j<count;++j)b[size_t(x+j)*4+c]=literal[j];
                }
                x+=count;
            }
        }
        return true;
    }
    uint32_t x=0,shift=0;
    while(x<w){
        if(x&& !exact(r,p,4))return false;
        if(p[0]==1&&p[1]==1&&p[2]==1){
            if(!x||shift>24)return false;
            uint64_t n=uint64_t(p[3])<<shift;
            if(!n||n>w-x)return false;
            for(uint64_t j=0;j<n;++j)std::memcpy(b.data()+size_t(x+j)*4,b.data()+size_t(x-1)*4,4);
            x+=uint32_t(n);shift+=8;
        }else{
            std::memcpy(b.data()+size_t(x)*4,p,4);
            ++x;shift=0;
        }
    }
    return true;
}
bool encode_scanline(hdrer_rgbe_writer& w,const float* bgr){
    for(uint32_t x=0;x<w.width;++x){
        const float* p=bgr+size_t(x)*3;
        for(int c=0;c<3;++c)if(!std::isfinite(p[c])||p[c]<0)return false;
        const double scaled[3]={double(p[0])/w.scale,double(p[1])/w.scale,double(p[2])/w.scale};
        for(double value:scaled)if(!std::isfinite(value)||value<0)return false;
        double max=*std::max_element(scaled,scaled+3);
        auto* dst=w.bytes.data()+size_t(x)*4;
        if(max==0){std::fill(dst,dst+4,0);continue;}
        int exponent;
        std::frexp(max,&exponent);
        if(max<std::ldexp(1.,-128)||exponent>127)return false;
        for(int c=0;c<3;++c)dst[c]=uint8_t(std::floor(std::ldexp(scaled[2-c],8-exponent)));
        dst[3]=uint8_t(exponent+128);
    }
    return true;
}
bool emit_scanline(hdrer_rgbe_writer& w){
    if(w.width<8||w.width>32767)return emit(w,w.bytes.data(),w.bytes.size());
    uint8_t head[]={2,2,uint8_t(w.width>>8),uint8_t(w.width&255)};
    if(!emit(w,head,4))return false;
    uint8_t packet[129];
    for(size_t c=0;c<4;++c)
        for(uint32_t x=0;x<w.width;x+=128){
            uint32_t n=std::min(128u,w.width-x);packet[0]=uint8_t(n);
            for(uint32_t j=0;j<n;++j)packet[j+1]=w.bytes[size_t(x+j)*4+c];
            if(!emit(w,packet,n+1))return false;
        }
    return true;
}
}
extern "C" hdrer_status hdrer_rgbe_reader_open(hdrer_read_fn read,void* ctx,hdrer_rgbe_reader** out,uint32_t* w,uint32_t* h){
    if(!out)return HDRER_INVALID_ARGUMENT;
    *out=nullptr;
    if(!read||!w||!h)return HDRER_INVALID_ARGUMENT;
    try{
        hdrer_rgbe_reader r{read,ctx,0,0,0,false,{}};
        if(!header(r))return HDRER_INVALID_ARGUMENT;
        // Bound width independently of image pixel count.
        if(r.width>32767)return HDRER_INVALID_ARGUMENT;
        r.bytes.resize(size_t(r.width)*4);
        auto* handle=new hdrer_rgbe_reader(std::move(r));
        *w=handle->width;*h=handle->height;*out=handle;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_rgbe_read_row(hdrer_rgbe_reader* r,float* bgr,size_t values){
    if(!r||r->failed||!bgr||values!=size_t(r->width)*3||r->row>=r->height)return HDRER_INVALID_ARGUMENT;
    try{
        if(!read_scanline(*r)){r->failed=true;return HDRER_INVALID_ARGUMENT;}
        for(uint32_t x=0;x<r->width;++x){
            const auto* p=r->bytes.data()+size_t(x)*4;
            for(size_t c=0;c<3;++c)bgr[size_t(x)*3+c]=p[3]
                ?float(std::ldexp(float(p[2-c]),int(p[3])-136)*r->metadata.exposure):0.f;
        }
        ++r->row;return HDRER_OK;
    }catch(...){r->failed=true;return HDRER_NUMERIC_ERROR;}
}
extern "C" void hdrer_rgbe_reader_close(hdrer_rgbe_reader* r){delete r;}
extern "C" hdrer_status hdrer_rgbe_reader_metadata(const hdrer_rgbe_reader* reader,
    hdrer_rgbe_metadata* metadata){
    if(!reader||!metadata)return HDRER_INVALID_ARGUMENT;
    *metadata=reader->metadata;
    return HDRER_OK;
}
extern "C" hdrer_status hdrer_rgbe_writer_open_v2(hdrer_write_fn write,void* ctx,
    uint32_t w,uint32_t h,const hdrer_rgbe_metadata* metadata,double exposure_scale,
    hdrer_rgbe_encode_report* report,hdrer_rgbe_writer** out){
    if(!out)return HDRER_INVALID_ARGUMENT;
    *out=nullptr;
    if(report){hdrer_rgbe_encode_report r{};r.scale=1.0;*report=r;}
    if(!write||!dimensions(w,h)||w>32767||!std::isfinite(exposure_scale)||exposure_scale<=0.0)
        return HDRER_INVALID_ARGUMENT;
    if(metadata){
        if(metadata->has_primaries)
            for(float v:metadata->primaries)if(!std::isfinite(v))return HDRER_INVALID_ARGUMENT;
        if(metadata->has_white_point)
            for(float v:metadata->white_point)if(!std::isfinite(v))return HDRER_INVALID_ARGUMENT;
    }
    try{
        hdrer_rgbe_writer writer{write,ctx,w,h,0,false,{},exposure_scale};
        writer.bytes.resize(size_t(w)*4);
        std::ostringstream header;
        header<<"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n";
        if(metadata||exposure_scale!=1.0)
            header<<"EXPOSURE="<<std::setprecision(17)<<exposure_scale
                  <<std::setprecision(6)<<"\n";
        if(metadata&&metadata->has_primaries){
            header<<"PRIMARIES=";
            for(int k=0;k<8;++k)header<<(k?" ":"")<<metadata->primaries[k];
            header<<"\n";
        }
        if(metadata&&metadata->has_white_point)
            header<<"WHITE-POINT="<<metadata->white_point[0]<<" "<<metadata->white_point[1]<<"\n";
        header<<"\n-Y "<<h<<" +X "<<w<<"\n";
        std::string text=header.str();
        if(!emit(writer,reinterpret_cast<const uint8_t*>(text.data()),text.size()))return HDRER_INVALID_ARGUMENT;
        *out=new hdrer_rgbe_writer(std::move(writer));
        if(report){hdrer_rgbe_encode_report r{};r.scale=exposure_scale;r.scaled=exposure_scale!=1.0?1:0;*report=r;}
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_rgbe_writer_open(hdrer_write_fn write,void* ctx,uint32_t w,uint32_t h,hdrer_rgbe_writer** out){
    return hdrer_rgbe_writer_open_v2(write,ctx,w,h,nullptr,1.0,nullptr,out);
}
extern "C" hdrer_status hdrer_rgbe_write_row(hdrer_rgbe_writer* w,const float* bgr,size_t values){
    if(!w||w->failed||!bgr||values!=size_t(w->width)*3||w->row>=w->height)return HDRER_INVALID_ARGUMENT;
    try{
        if(!encode_scanline(*w,bgr)){w->failed=true;return HDRER_NUMERIC_ERROR;}
        if(!emit_scanline(*w)){w->failed=true;return HDRER_INVALID_ARGUMENT;}
        ++w->row;return HDRER_OK;
    }catch(...){w->failed=true;return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_rgbe_writer_finish(hdrer_rgbe_writer* w){
    return w&&!w->failed&&w->row==w->height?HDRER_OK:HDRER_INVALID_ARGUMENT;
}
extern "C" void hdrer_rgbe_writer_close(hdrer_rgbe_writer* w){delete w;}

namespace {
uint32_t be32v(const uint8_t* p) {
    return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3];
}
void put32(uint8_t* p, uint32_t v) {
    p[0] = uint8_t(v >> 24); p[1] = uint8_t(v >> 16); p[2] = uint8_t(v >> 8); p[3] = uint8_t(v);
}
uint32_t png_crc(const uint8_t* p, size_t n) {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; ++i) {
        crc ^= p[i];
        for (int k = 0; k < 8; ++k)
            crc = (crc >> 1) ^ (0xEDB88320u & uint32_t(-int(crc & 1)));
    }
    return crc ^ 0xFFFFFFFFu;
}
bool jpeg_ok(const uint8_t* p, size_t n) {
    return p && n >= 4 && p[0] == 0xFF && p[1] == 0xD8 && p[n - 2] == 0xFF && p[n - 1] == 0xD9;
}
// Walks JPEG segments; returns offset just past SOS header (entropy data
// start) or len when no SOS. Segment at *pos must be a length segment.
bool jpeg_segment(const uint8_t* p, size_t n, size_t& pos, uint8_t& marker, size_t& seg_len) {
    if (pos + 4 > n || p[pos] != 0xFF) return false;
    marker = p[pos + 1];
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD9)) {
        seg_len = 2;
        pos += 2;
        return true;
    }
    const size_t length = (size_t(p[pos + 2]) << 8) | p[pos + 3];
    if (length < 2) return false;
    seg_len = length + 2; // marker bytes plus length field and payload
    if (pos + seg_len > n) return false;
    pos += seg_len;
    return true;
}
} // namespace

extern "C" hdrer_status hdrer_jpeg_scrub_v1(const uint8_t* jpeg, size_t len,
    uint8_t* out, size_t capacity, size_t* out_len) {
    if (!jpeg_ok(jpeg, len)) return HDRER_INVALID_ARGUMENT;
    size_t total = len;
    size_t pos = 2;
    while (pos < len) {
        const size_t seg_start = pos;
        uint8_t marker = 0;
        size_t seg_len = 0;
        size_t next = pos;
        if (!jpeg_segment(jpeg, len, next, marker, seg_len)) return HDRER_INVALID_ARGUMENT;
        if (marker == 0xDA) break; // SOS: entropy data copied verbatim below
        const bool scrub = marker == 0xE1 || marker == 0xED || marker == 0xFE;
        if (scrub) total -= seg_len;
        pos = next;
        (void)seg_start;
    }
    if (out_len) *out_len = total;
    if (!out) return HDRER_OK;
    if (capacity < total) return HDRER_INVALID_ARGUMENT;
    uint8_t* w = out;
    std::memcpy(w, jpeg, 2); w += 2;
    pos = 2;
    while (pos < len) {
        const size_t seg_start = pos;
        uint8_t marker = 0;
        size_t seg_len = 0;
        size_t next = pos;
        if (!jpeg_segment(jpeg, len, next, marker, seg_len)) return HDRER_INVALID_ARGUMENT;
        if (marker == 0xDA) break;
        if (!(marker == 0xE1 || marker == 0xED || marker == 0xFE)) {
            std::memcpy(w, jpeg + seg_start, seg_len);
            w += seg_len;
        }
        pos = next;
    }
    std::memcpy(w, jpeg + pos, len - pos);
    w += len - pos;
    return size_t(w - out) == total ? HDRER_OK : HDRER_NUMERIC_ERROR;
}

extern "C" hdrer_status hdrer_gpano_xmp_v1(char* buffer, size_t capacity, size_t* written,
    uint32_t full_width, uint32_t full_height,
    uint32_t crop_width, uint32_t crop_height,
    uint32_t crop_left, uint32_t crop_top) {
    if (!buffer || !capacity || !full_width || !full_height || !crop_width || !crop_height ||
        crop_left + crop_width > full_width || crop_top + crop_height > full_height)
        return HDRER_INVALID_ARGUMENT;
    char tmp[1024];
    const int n = std::snprintf(tmp, sizeof(tmp),
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
        "<rdf:Description rdf:about=\"\" xmlns:GPano=\"http://ns.google.com/photos/1.0/panorama/\" "
        "GPano:ProjectionType=\"equirectangular\" GPano:FullPanoWidthPixels=\"%u\" "
        "GPano:FullPanoHeightPixels=\"%u\" GPano:CroppedAreaImageWidthPixels=\"%u\" "
        "GPano:CroppedAreaImageHeightPixels=\"%u\" GPano:CroppedAreaLeftPixels=\"%u\" "
        "GPano:CroppedAreaTopPixels=\"%u\"/></rdf:RDF></x:xmpmeta>",
        full_width, full_height, crop_width, crop_height, crop_left, crop_top);
    if (n < 0 || size_t(n) >= sizeof(tmp)) return HDRER_NUMERIC_ERROR;
    if (written) *written = size_t(n);
    if (size_t(n) + 1 > capacity) return HDRER_INVALID_ARGUMENT;
    std::memcpy(buffer, tmp, size_t(n) + 1);
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_jpeg_insert_xmp_v1(const uint8_t* jpeg, size_t len,
    const char* xmp, size_t xmp_len, uint8_t* out, size_t capacity, size_t* out_len) {
    static const char kId[] = "http://ns.adobe.com/xap/1.0/";
    if (!jpeg_ok(jpeg, len) || !xmp || !xmp_len) return HDRER_INVALID_ARGUMENT;
    const size_t payload = (sizeof(kId) - 1) + 1 + xmp_len;
    if (payload + 2 > 0xFFFF) return HDRER_INVALID_ARGUMENT;
    const size_t total = len + 4 + payload;
    if (out_len) *out_len = total;
    if (!out) return HDRER_OK;
    if (capacity < total) return HDRER_INVALID_ARGUMENT;
    uint8_t* w = out;
    *w++ = 0xFF; *w++ = 0xD8;
    *w++ = 0xFF; *w++ = 0xE1;
    const uint16_t seg = uint16_t(payload + 2);
    *w++ = uint8_t(seg >> 8); *w++ = uint8_t(seg);
    std::memcpy(w, kId, sizeof(kId) - 1); w += sizeof(kId) - 1;
    *w++ = 0;
    std::memcpy(w, xmp, xmp_len); w += xmp_len;
    std::memcpy(w, jpeg + 2, len - 2);
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_png_insert_xmp_v1(const uint8_t* png, size_t len,
    const char* xmp, size_t xmp_len, uint8_t* out, size_t capacity, size_t* out_len) {
    static const uint8_t kSig[8] = {137, 80, 78, 71, 13, 10, 26, 10};
    if (!png || !xmp || !xmp_len || len < 8 + 12 + 13 ||
        std::memcmp(png, kSig, 8) != 0 || be32v(png + 8) != 13 ||
        std::memcmp(png + 12, "IHDR", 4) != 0)
        return HDRER_INVALID_ARGUMENT;
    const size_t ihdr_end = 8 + 12 + 13;
    // iTXt payload: keyword NUL, compression flag 0, compression method 0,
    // language NUL, translated keyword NUL, text.
    static const char kKeyword[] = "XML:com.adobe.xmp";
    const size_t payload = (sizeof(kKeyword) - 1) + 1 + 1 + 1 + 1 + 1 + xmp_len;
    const size_t chunk_total = 12 + payload;
    const size_t total = len + chunk_total;
    if (out_len) *out_len = total;
    if (!out) return HDRER_OK;
    if (capacity < total) return HDRER_INVALID_ARGUMENT;
    std::memcpy(out, png, ihdr_end);
    uint8_t* w = out + ihdr_end;
    put32(w, uint32_t(payload)); w += 4;
    uint8_t* const chunk_start = w;
    std::memcpy(w, "iTXt", 4); w += 4;
    std::memcpy(w, kKeyword, sizeof(kKeyword) - 1); w += sizeof(kKeyword) - 1;
    *w++ = 0; *w++ = 0; *w++ = 0; *w++ = 0; *w++ = 0;
    std::memcpy(w, xmp, xmp_len); w += xmp_len;
    put32(w, png_crc(chunk_start, size_t(w - chunk_start))); w += 4;
    std::memcpy(w, png + ihdr_end, len - ihdr_end);
    return HDRER_OK;
}
