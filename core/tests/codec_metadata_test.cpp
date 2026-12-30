#include "hdrer/codec.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

struct Buffer {
    std::vector<uint8_t> bytes;
    size_t pos = 0;
};
static size_t write_cb(void* ctx, const uint8_t* p, size_t n) {
    auto* b = static_cast<Buffer*>(ctx);
    b->bytes.insert(b->bytes.end(), p, p + n);
    return n;
}
static size_t read_cb(void* ctx, uint8_t* p, size_t n) {
    auto* b = static_cast<Buffer*>(ctx);
    if (b->pos + n > b->bytes.size()) n = b->bytes.size() - b->pos;
    std::memcpy(p, b->bytes.data() + b->pos, n);
    b->pos += n;
    return n;
}
static hdrer_status encode(const float* bgr, uint32_t w, uint32_t h,
                           const hdrer_rgbe_metadata* md, double scale,
                           Buffer& out, hdrer_rgbe_encode_report* report) {
    hdrer_rgbe_writer* writer = nullptr;
    hdrer_status st = hdrer_rgbe_writer_open_v2(write_cb, &out, w, h, md, scale,
                                               report, &writer);
    if (st != HDRER_OK) return st;
    st = hdrer_rgbe_write_row(writer, bgr, size_t(w) * 3);
    if (st == HDRER_OK) st = hdrer_rgbe_writer_finish(writer);
    hdrer_rgbe_writer_close(writer);
    return st;
}
int main() {
    constexpr uint32_t w = 8, h = 1;
    // Values near float max require a deterministic >1 exposure scale.
    std::vector<float> big(size_t(w) * h * 3);
    for (uint32_t x = 0; x < w; ++x) {
        big[x * 3] = 3.0e38f * (float(x + 1) / 8.f);
        big[x * 3 + 1] = 2.0e38f * (float(x + 1) / 8.f);
        big[x * 3 + 2] = 1.0e38f * (float(x + 1) / 8.f);
    }
    hdrer_rgbe_metadata md{};
    md.exposure = 2.0;
    md.has_primaries = 1;
    for (int i = 0; i < 8; ++i) md.primaries[i] = float(0.1 + 0.05 * i);
    md.has_white_point = 1;
    md.white_point[0] = .3127f; md.white_point[1] = .3290f;
    Buffer out;
    hdrer_rgbe_encode_report rep{};
    { hdrer_status st = encode(big.data(), w, h, &md, 2.0, out, &rep); if (st != HDRER_OK) { std::fprintf(stderr, "encode big st=%d\n", int(st)); return 1; } }
    if (!rep.scaled || rep.scale != 2.0) return 2;
    std::string header(out.bytes.begin(), out.bytes.end());
    if (header.find("EXPOSURE=2") == std::string::npos ||
        header.find("PRIMARIES=") == std::string::npos ||
        header.find("WHITE-POINT=0.3127 0.329") == std::string::npos) return 3;
    Buffer input{out.bytes, 0};
    hdrer_rgbe_reader* reader = nullptr;
    uint32_t rw = 0, rh = 0;
    if (hdrer_rgbe_reader_open(read_cb, &input, &reader, &rw, &rh) != HDRER_OK) return 4;
    if (rw != w || rh != h) return 5;
    hdrer_rgbe_metadata parsed{};
    if (hdrer_rgbe_reader_metadata(reader, &parsed) != HDRER_OK) return 6;
    if (std::fabs(parsed.exposure - 2.0) > 1e-12 || !parsed.has_primaries ||
        !parsed.has_white_point || std::fabs(parsed.primaries[0] - md.primaries[0]) > 1e-5 ||
        std::fabs(parsed.white_point[0] - md.white_point[0]) > 1e-5) return 7;
    std::vector<float> decoded(size_t(w) * 3, 0.f);
    if (hdrer_rgbe_read_row(reader, decoded.data(), decoded.size()) != HDRER_OK) return 8;
    hdrer_rgbe_reader_close(reader);
    for (size_t i = 0; i < decoded.size(); ++i) {
        if (!(big[i] > 0)) continue;
        const double rel = std::fabs(double(decoded[i]) - double(big[i])) / double(big[i]);
        if (rel > 0.02) {
            std::fprintf(stderr, "decode mismatch i=%zu got=%g want=%g rel=%g\n",
                         i, decoded[i], big[i], rel);
            return 9;
        }
    }
    // Tiny values use scale < 1 and remain recoverable (not flushed to zero).
    std::vector<float> tiny(size_t(w) * 3, 0.f);
    for (uint32_t x = 0; x < w; ++x) tiny[x * 3] = 1.0e-39f * float(x + 1);
    Buffer smallout;
    if (encode(tiny.data(), w, h, nullptr, 0.25, smallout, &rep) != HDRER_OK) return 10;
    if (!rep.scaled || rep.scale != 0.25) return 11;
    Buffer sm{smallout.bytes, 0};
    reader = nullptr;
    if (hdrer_rgbe_reader_open(read_cb, &sm, &reader, &rw, &rh) != HDRER_OK) return 12;
    if (hdrer_rgbe_reader_metadata(reader, &parsed) != HDRER_OK ||
        parsed.has_primaries || parsed.has_white_point ||
        std::fabs(parsed.exposure - 0.25) > 1e-12) return 13;
    std::fill(decoded.begin(), decoded.end(), 0.f);
    if (hdrer_rgbe_read_row(reader, decoded.data(), decoded.size()) != HDRER_OK) return 14;
    hdrer_rgbe_reader_close(reader);
    for (uint32_t x = 1; x < w; ++x) {
        const float got = decoded[x * 3];
        const float want = tiny[x * 3];
        if (!(got > 0) || std::fabs(double(got) - double(want)) / double(want) > 0.02)
            return 15;
    }
    // Out-of-range with scale 1 remains a hard error (no silent clipping).
    Buffer failout;
    if (encode(big.data(), w, h, nullptr, 1.0, failout, nullptr) != HDRER_NUMERIC_ERROR)
        return 16;
    // Malformed known metadata is rejected rather than guessed.
    std::string bad = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\nEXPOSURE=nan\n\n-Y 1 +X 8\n";
    Buffer badbuf{std::vector<uint8_t>(bad.begin(), bad.end()), 0};
    reader = nullptr;
    if (hdrer_rgbe_reader_open(read_cb, &badbuf, &reader, &rw, &rh) != HDRER_INVALID_ARGUMENT)
        return 17;
    // --- JPEG scrub: APP1/COM dropped, image segments + entropy verbatim.
    {
        std::vector<uint8_t> jpg = {0xFF,0xD8};
        auto seg=[&](uint8_t marker, const std::vector<uint8_t>& payload){
            jpg.push_back(0xFF);jpg.push_back(marker);
            const uint16_t L=uint16_t(payload.size()+2);
            jpg.push_back(uint8_t(L>>8));jpg.push_back(uint8_t(L));
            jpg.insert(jpg.end(),payload.begin(),payload.end());
        };
        seg(0xE0,{'J','F','I','F',0,1});
        seg(0xE1,{'E','x','i','f',0,0,'x','x'});
        seg(0xFE,{'h','i','d','e','n'});
        seg(0xDA,{1,2,3,4,5,6});
        jpg.insert(jpg.end(),{0x11,0x22,0xFF,0x00,0x33,0xFF,0xD9});
        size_t need=0;
        if (hdrer_jpeg_scrub_v1(jpg.data(),jpg.size(),nullptr,0,&need)!=HDRER_OK) return 20;
        std::vector<uint8_t> clean(need,0);
        if (hdrer_jpeg_scrub_v1(jpg.data(),jpg.size(),clean.data(),clean.size(),&need)!=HDRER_OK) return 21;
        std::string cs(clean.begin(),clean.end());
        if (cs.find("Exif")!=std::string::npos||cs.find("hidden")!=std::string::npos) return 22;
        if (cs.find("JFIF")==std::string::npos||clean[0]!=0xFF||clean[1]!=0xD8) return 23;
        if (clean[clean.size()-2]!=0xFF||clean[clean.size()-1]!=0xD9) return 24;
        // Entropy bytes survive verbatim.
        if (cs.find(std::string("\x11\x22",2))==std::string::npos) return 25;
        // GPano XMP + JPEG insertion.
        char xmp[1024];size_t xn=0;
        if (hdrer_gpano_xmp_v1(xmp,sizeof(xmp),&xn,4096,2048,4096,2048,0,0)!=HDRER_OK) return 26;
        if (std::string(xmp).find("equirectangular")==std::string::npos||
            std::string(xmp).find("4096")==std::string::npos) return 27;
        size_t jneed=0;
        if (hdrer_jpeg_insert_xmp_v1(jpg.data(),jpg.size(),xmp,xn,nullptr,0,&jneed)!=HDRER_OK) return 28;
        std::vector<uint8_t> jout(jneed,0);
        if (hdrer_jpeg_insert_xmp_v1(jpg.data(),jpg.size(),xmp,xn,jout.data(),jout.size(),&jneed)!=HDRER_OK) return 29;
        std::string js(jout.begin(),jout.end());
        if (js.find("http://ns.adobe.com/xap/1.0/")==std::string::npos||
            js.find("GPano:ProjectionType")==std::string::npos) return 30;
        if (jout[2]!=0xFF||jout[3]!=0xE1) return 31;
        // PNG iTXt insertion with verifiable CRC.
        std::vector<uint8_t> png={137,80,78,71,13,10,26,10};
        auto chunk=[&](const char* type,const std::vector<uint8_t>& d){
            const uint32_t L=uint32_t(d.size());
            png.insert(png.end(),{uint8_t(L>>24),uint8_t(L>>16),uint8_t(L>>8),uint8_t(L)});
            png.insert(png.end(),type,type+4);
            png.insert(png.end(),d.begin(),d.end());
            png.insert(png.end(),{0,0,0,0});
        };
        chunk("IHDR",{0,0,0,64,0,0,0,48,8,2,0,0,0});
        chunk("IEND",{});
        size_t pneed=0;
        if (hdrer_png_insert_xmp_v1(png.data(),png.size(),xmp,xn,nullptr,0,&pneed)!=HDRER_OK) return 32;
        std::vector<uint8_t> pout(pneed,0);
        if (hdrer_png_insert_xmp_v1(png.data(),png.size(),xmp,xn,pout.data(),pout.size(),&pneed)!=HDRER_OK) return 33;
        std::string ps(pout.begin(),pout.end());
        const size_t itxt=ps.find("iTXt");
        if (itxt==std::string::npos||ps.find("XML:com.adobe.xmp")==std::string::npos) return 34;
        auto crc32of=[&](const uint8_t* d,size_t n){
            uint32_t crc=0xFFFFFFFFu;
            for(size_t i=0;i<n;++i){crc^=d[i];for(int k=0;k<8;++k)crc=(crc>>1)^(0xEDB88320u&uint32_t(-int(crc&1)));}
            return crc^0xFFFFFFFFu;
        };
        const uint32_t clen=(uint32_t(pout[itxt-4])<<24)|(uint32_t(pout[itxt-3])<<16)|(uint32_t(pout[itxt-2])<<8)|pout[itxt-1];
        const uint32_t stored=(uint32_t(pout[itxt+4+clen])<<24)|(uint32_t(pout[itxt+5+clen])<<16)|(uint32_t(pout[itxt+6+clen])<<8)|pout[itxt+7+clen];
        if (crc32of(&pout[itxt],4+clen)!=stored) return 35;
    }
    std::printf("RGBE metadata/scaling test passed\n");
    return 0;
}
