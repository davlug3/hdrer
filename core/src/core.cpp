#include "photo_edits.h"
#include "consensus_anchor.h"
#ifdef HDRER_STACK_COMPUTE
#include "stack_compute.h"
#endif
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <new>
#include <vector>

namespace {
using Color=std::array<float,3>;
constexpr float epsilon=1e-12f;
constexpr uint32_t max_side=32766;
constexpr uint64_t max_pixels=200000000;
struct Pixel {
    Color result{},anchor{};
    float anchor_score=0;
    uint8_t covered=0,motion=0,missing=0,no_coherent=0;
};
struct Observation {
    Color value;
    int well,count;
    bool good,valid;
};

Observation observe(const hdrer_frame& f,const float* lut,uint32_t x,uint32_t y) {
    const auto* p=f.bgr+size_t(y)*f.bgr_stride+size_t(x)*3;
    Observation o{};
    o.valid=f.mask[size_t(y)*f.mask_stride+x]!=0;
    o.well=127;
    for(size_t c=0;c<3;++c){
        o.value[c]=lut[size_t(p[c])*3+c]/f.seconds;
        o.well=std::min(o.well,std::min(int(p[c]),255-int(p[c])));
        o.count+=(p[c]>=4&&p[c]<=250);
    }
    o.good=o.valid&&o.count==3;
    return o;
}

Pixel reconstruct(const hdrer_frame* frames,size_t count,const float* lut,
                  size_t reference,uint32_t x,uint32_t y,uint32_t width,uint32_t height,float stops,const hdrer::PhotoEdit* edits,int algorithm,int classified=-1) {
    Pixel p{};
    Color fallback{},numerator{},originalAnchor{};
    std::array<bool,3> recoverable{};
    float fallback_score=-1,denominator=0;
    size_t anchor_index=reference;
    bool coherent=false;
    auto develop=[&](size_t i,Color& value){
        if(!edits)return;
        edits[i].develop(value.data(),frames[i].seconds,x,y,width,height,
            [&](int xx,int yy,std::array<double,3>& v){
                auto n=observe(frames[i],lut,xx,yy);
                if(!n.good)return false;
                for(int k=0;k<3;++k)v[k]=n.value[k];
                return true;
            });
    };
    // Stable reference-first ordering, exactly like radiance.py.
    auto index=[&](size_t k){return k==0?reference:k<=reference?k-1:k;};
    for(size_t k=0;k<count;++k){
        size_t i=index(k);
        auto o=observe(frames[i],lut,x,y);
        const auto* b=frames[i].bgr+size_t(y)*frames[i].bgr_stride+size_t(x)*3;
        for(size_t c=0;c<3;++c)recoverable[c]|=o.valid&&b[c]>=4&&b[c]<=250;
        coherent|=o.good;
        float quality=float(o.well)+(i==reference&&o.well>12?128.f:0.f);
        const Color original=o.value;
        develop(i,o.value);
        if(o.good&&quality>p.anchor_score){originalAnchor=original;p.anchor=o.value;p.anchor_score=quality;anchor_index=i;}
        float score=float(o.count*128+o.well)+(i==reference?.01f:0.f);
        if(o.valid&&score>fallback_score){fallback=o.value;fallback_score=score;}
    }
    for(size_t k=0;k<count;++k){
        size_t i=index(k);
        auto o=observe(frames[i],lut,x,y);
        if(!o.good)continue;
        float weight=float(o.well)/127.f;
        weight*=weight;
        const Color original=o.value;
        develop(i,o.value);
        for(size_t c=0;c<3;++c){
            float v=std::max(o.value[c],epsilon);
            if(classified<0&&algorithm!=2&&o.well>12&&p.anchor_score>12&&
               std::abs(std::log2(std::max(original[c],epsilon))-std::log2(std::max(originalAnchor[c],epsilon)))>stops)p.motion=1;
            numerator[c]+=std::log(v)*weight;
        }
        denominator+=weight;
    }
    if(classified>=0)p.motion=uint8_t(classified);
    // Only contested pixels need the extra consensus search. Keep the
    // original reference on tied support or without a strict majority.
    if(algorithm==1&&p.motion&&count>=3){
        std::array<Observation,250> samples;
        for(size_t i=0;i<count;++i)samples[i]=observe(frames[i],lut,x,y);
        auto usable=[&](size_t i){return samples[i].good&&samples[i].well>12;};
        auto agree=[&](size_t i,size_t j){
            for(size_t k=0;k<3;++k)
                if(std::abs(std::log2(std::max(samples[i].value[k],epsilon))-
                            std::log2(std::max(samples[j].value[k],epsilon)))>stops)return false;
            return true;
        };
        if(usable(anchor_index)){
            size_t best=hdrer::majority_anchor(count,anchor_index,usable,agree,
                [&](size_t i){return samples[i].well;});
            if(best!=anchor_index){
                p.anchor=samples[best].value;
                develop(best,p.anchor);
                p.anchor_score=float(samples[best].well);
            }
        }
    }
    if(algorithm==2)p.motion=0; // static exposure-weighted HDR, not SDR
    p.covered=fallback_score>=0;
    p.no_coherent=p.covered&&!coherent;
    for(size_t c=0;c<3;++c){
        p.result[c]=!p.covered?0.f:!coherent?fallback[c]:
            std::exp(numerator[c]/std::max(denominator,epsilon));
        p.missing+=p.covered&&!recoverable[c];
    }
    return p;
}

bool valid_color(const Color& v){
    for(float c:v)if(!std::isfinite(c)||c<0)return false;
    return true;
}

bool valid_stride(size_t stride,size_t row_bytes,uint32_t height){
    return stride>=row_bytes&&(height==1||
        stride<=(std::numeric_limits<size_t>::max()-row_bytes)/(height-1));
}
}

extern "C" uint32_t hdrer_core_abi_version(void){return HDRER_CORE_ABI_VERSION;}

hdrer_status hdrer::merge_edited(const hdrer_frame* frames,size_t count,
    uint32_t width,uint32_t height,uint32_t first,uint32_t rows,const float* lut,
    size_t reference,float stops,float* output,uint8_t* coverage,hdrer_merge_stats* stats,const PhotoEdit* edits,bool feather_motion,int algorithm){
    if(!frames||!lut||!output||!coverage||count<1||count>250||reference>=count||
       !width||!height||width>max_side||height>max_side||uint64_t(width)*height>max_pixels||
       first>=height||!rows||rows>128||rows>height-first||
       !std::isfinite(stops)||stops<0||algorithm<0||algorithm>2)return HDRER_INVALID_ARGUMENT;
    for(size_t k=0;k<768;++k)if(!std::isfinite(lut[k])||lut[k]<=0)return HDRER_INVALID_ARGUMENT;
    const float max_lut=*std::max_element(lut,lut+768);
    for(size_t i=0;i<count;++i){
        const auto& f=frames[i];
        if(!f.bgr||!f.mask||!std::isfinite(f.seconds)||f.seconds<=0||
           !valid_stride(f.bgr_stride,size_t(width)*3,height)||
           !valid_stride(f.mask_stride,width,height))return HDRER_INVALID_ARGUMENT;
        if(!std::isfinite(max_lut/f.seconds))return HDRER_NUMERIC_ERROR;
    }
    try{
#ifdef HDRER_STACK_COMPUTE
        // Initially accelerate only unedited static brackets. CPU handles
        // uncovered/clipped pixels and remains the fallback for any failed tile.
        if(algorithm==2&&!edits&&count>=3&&count<=16&&uint64_t(width)*rows>=8192){
            const unsigned total_pixels=width*rows;
            std::vector<uint32_t> words(4+size_t(4*count+8)*std::min(total_pixels,rank_tile));
            hdrer_merge_stats total{};
            bool success=true;
            auto bits=[](float v){uint32_t u; std::memcpy(&u,&v,4); return u;};
            auto value=[](uint32_t u){float v; std::memcpy(&v,&u,4); return v;};
            for(unsigned base=0;base<total_pixels&&success;base+=rank_tile){
                unsigned n=std::min(rank_tile,total_pixels-base);
                for(size_t k=0;k<count;++k){
                    size_t f=k==0?reference:k<=reference?k-1:k;
                    for(unsigned i=0;i<n;++i){
                        unsigned x=(base+i)%width,y=first+(base+i)/width;
                        auto o=observe(frames[f],lut,x,y);
                        auto* dst=words.data()+4+4*(k*n+i);
                        for(unsigned c=0;c<3;++c)dst[c]=bits(o.value[c]);
                        float w=float(o.well)/127.f;
                        dst[3]=bits(o.good?w*w:0.f);
                    }
                }
                if(!compute_hdr_tile(words.data(),n,unsigned(count))){success=false;break;}
                auto* result=words.data()+4+4*count*n;
                for(unsigned i=0;i<n;++i){
                    unsigned x=(base+i)%width,y=first+(base+i)/width;
                    size_t dst=base+i;
                    if(value(result[8*i+3])>0){
                        for(unsigned c=0;c<3;++c)output[3*dst+c]=value(result[8*i+c]);
                        coverage[dst]=1;
                        ++total.covered_pixels;
                    }else{
                        auto p=reconstruct(frames,count,lut,reference,x,y,width,height,stops,nullptr,algorithm);
                        if(!valid_color(p.result))return HDRER_NUMERIC_ERROR;
                        std::copy(p.result.begin(),p.result.end(),output+3*dst);
                        coverage[dst]=p.covered;
                        total.covered_pixels+=p.covered;
                        total.missing_channels+=p.missing;
                        total.no_coherent_pixels+=p.no_coherent;
                    }
                }
            }
            if(success){if(stats)*stats=total;return HDRER_OK;}
        }
#endif
        // Static HDR has no motion mask or halo. Stream directly to output.
        if(algorithm==2){
            hdrer_merge_stats total{};
            for(uint32_t y=first;y<first+rows;++y)
                for(uint32_t x=0;x<width;++x){
                    const auto p=reconstruct(frames,count,lut,reference,x,y,width,height,stops,edits,algorithm);
                    if(!valid_color(p.result))return HDRER_NUMERIC_ERROR;
                    const size_t dst=size_t(y-first)*width+x;
                    std::copy(p.result.begin(),p.result.end(),output+dst*3);
                    coverage[dst]=p.covered;
                    total.covered_pixels+=p.covered;
                    total.missing_channels+=p.missing;
                    total.no_coherent_pixels+=p.no_coherent;
                }
            if(stats)*stats=total;
            return HDRER_OK;
        }
        uint32_t top=first>3?first-3:0,bottom=std::min(height,first+rows+3);
        std::vector<Pixel> pixels(size_t(bottom-top)*width);
        bool classified=false;
#ifdef HDRER_STACK_COMPUTE
        if(!edits&&count>=3&&count<=16&&pixels.size()>=8192){
            try {
                std::vector<uint32_t> words(4+size_t(4*count+8)*std::min<size_t>(pixels.size(),rank_tile));
                auto bits=[](float v){uint32_t u;std::memcpy(&u,&v,4);return u;};
                classified=true;
                for(size_t base=0;base<pixels.size();base+=rank_tile){
                    unsigned n=unsigned(std::min<size_t>(rank_tile,pixels.size()-base));
                    // words[3] carries the motion threshold (float bits) read by
                    // the mode-101 kernel from data[3]; see submit_hdr_tile.
                    words[3]=bits(stops);
                    for(size_t k=0;k<count;++k){
                        size_t f=k==0?reference:k<=reference?k-1:k;
                        for(unsigned i=0;i<n;++i){
                            auto o=observe(frames[f],lut,(base+i)%width,top+(base+i)/width);
                            auto* dst=words.data()+4+4*(k*n+i);
                            for(unsigned c=0;c<3;++c)dst[c]=bits(o.value[c]);
                            dst[3]=o.good?unsigned(o.well):0u;
                        }
                    }
                    if(!compute_motion_tile(words.data(),n,unsigned(count))){classified=false;break;}
                    auto* result=words.data()+4+4*count*n;
                    for(unsigned i=0;i<n;++i)
                        pixels[base+i]=reconstruct(frames,count,lut,reference,(base+i)%width,top+(base+i)/width,width,height,stops,edits,algorithm,int(result[8*i]));
                }
            }catch(const std::bad_alloc&){classified=false;}
        }
#endif
        if(!classified)
        for(uint32_t y=top;y<bottom;++y)
            for(uint32_t x=0;x<width;++x)
                pixels[size_t(y-top)*width+x]=reconstruct(frames,count,lut,reference,x,y,width,height,stops,edits,algorithm);
        // Separable 7x7 dilation; use only the strip plus halo, not a full-frame mask.
        std::vector<uint8_t> horizontal(pixels.size());
        for(uint32_t y=top;y<bottom;++y)
            for(uint32_t x=0;x<width;++x){
                for(uint32_t xx=x>3?x-3:0;xx<std::min(width,x+4);++xx)
                    if(pixels[size_t(y-top)*width+xx].motion){
                        auto strength=uint8_t(4-std::abs(int(x)-int(xx)));
                        auto& h=horizontal[size_t(y-top)*width+x];
                        h=std::max(h,strength);
                    }
            }
        hdrer_merge_stats total{};
        for(uint32_t y=first;y<first+rows;++y)
            for(uint32_t x=0;x<width;++x){
                const auto& p=pixels[size_t(y-top)*width+x];
                uint8_t strength=0;
                for(uint32_t yy=y>3?y-3:0;yy<std::min(height,y+4);++yy){
                    auto h=horizontal[size_t(yy-top)*width+x];
                    if(h)strength=std::max(strength,std::min(h,uint8_t(4-std::abs(int(y)-int(yy)))));
                }
                bool use=strength>0&&p.anchor_score>0;
                Color v=use?p.anchor:p.result;
                // Preserve the motion core and immediate neighbors. Only fade
                // the outer ring where the radiances are already consistent;
                // never average incompatible object/background observations.
                if(feather_motion&&use&&strength<=2){
                    bool consistent=true;
                    for(size_t k=0;k<3;++k)
                        consistent&=std::abs(p.anchor[k]-p.result[k])<=.12f*std::max(p.anchor[k],p.result[k])+epsilon;
                    if(consistent){
                        float alpha=float(strength)/3.f;
                        for(size_t k=0;k<3;++k)v[k]=alpha*p.anchor[k]+(1-alpha)*p.result[k];
                    }
                }
                if(!valid_color(v))return HDRER_NUMERIC_ERROR;
                size_t dst=size_t(y-first)*width+x;
                std::copy(v.begin(),v.end(),output+dst*3);
                coverage[dst]=p.covered;
                total.covered_pixels+=p.covered;
                total.motion_pixels+=use;
                total.missing_channels+=p.missing;
                total.no_coherent_pixels+=p.no_coherent;
            }
        if(stats)*stats=total;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_tone_u16(const float* bgr,const uint8_t* mask,
    size_t pixels,float key,float ev,uint16_t* output){
    if(!bgr||!output||!pixels||pixels>4194304||
       !std::isfinite(key)||key<=0||!std::isfinite(ev))return HDRER_INVALID_ARGUMENT;
    double scale=(.18/.82)*std::exp2(double(ev))/key;
    if(!std::isfinite(scale)||scale<=0)return HDRER_NUMERIC_ERROR;
    for(size_t i=0;i<pixels;++i){
        if(mask&&!mask[i]){std::fill(output+i*3,output+i*3+3,0);continue;}
        double x[3];
        for(size_t c=0;c<3;++c){
            float v=bgr[i*3+c];
            if(!std::isfinite(v))return HDRER_NUMERIC_ERROR;
            x[c]=std::max(v,0.f);
        }
        double lum=x[0]*.0722+x[1]*.7152+x[2]*.2126;
        double den=1+lum*scale;
        if(!std::isfinite(den))return HDRER_NUMERIC_ERROR;
        double mapped=lum*scale/den;
        for(double& v:x)v*=scale/den;
        double peak=*std::max_element(x,x+3);
        double mix=std::min(1.,(1-mapped)/std::max(peak-mapped,1e-8));
        for(size_t c=0;c<3;++c){
            double v=std::clamp(mapped+(x[c]-mapped)*mix,0.,1.);
            double encoded=v<=.0031308?12.92*v:1.055*std::pow(v,1./2.4)-.055;
            output[i*3+c]=static_cast<uint16_t>(std::round(std::clamp(encoded,0.,1.)*65535.));
        }
    }
    return HDRER_OK;
}

extern "C" hdrer_status hdrer_merge_rows(const hdrer_frame* frames,size_t count,
    uint32_t width,uint32_t height,uint32_t first,uint32_t rows,const float* lut,
    size_t reference,float stops,float* output,uint8_t* coverage,hdrer_merge_stats* stats){
    return hdrer::merge_edited(frames,count,width,height,first,rows,lut,reference,
                              stops,output,coverage,stats,nullptr);
}

extern "C" hdrer_status hdrer_estimate_dynamic_range(const float* bgr,
    const uint8_t* coverage,size_t pixels,float* min_stops,float* max_stops,
    float* range_stops){
    if(!bgr||!min_stops||!max_stops||!range_stops||!pixels||
        pixels>4194304)return HDRER_INVALID_ARGUMENT;
    try{
        float lo=std::numeric_limits<float>::max(),hi=-std::numeric_limits<float>::max();
        size_t n=0;
        for(size_t i=0;i<pixels;++i){
            if(coverage&&!coverage[i])continue;
            const auto* p=bgr+i*3;
            float lum=(p[0]*.0722f+p[1]*.7152f+p[2]*.2126f);
            if(!std::isfinite(lum)||lum<=0.f)continue;
            float s=std::log2(lum);
            lo=std::min(lo,s);hi=std::max(hi,s);++n;
        }
        if(n==0){
            *min_stops=0.f;*max_stops=0.f;*range_stops=0.f;
            return HDRER_OK;
        }
        *min_stops=lo;*max_stops=hi;*range_stops=hi-lo;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}

// Extended merge with local deghost (algorithm 3). Currently a conservative
// implementation: motion pixels keep the global reference anchor to avoid
// halo artifacts at moving-object boundaries. A full spatial consistency
// gate can be added in a follow-up once the strip-local neighbor data is
// available across strip boundaries.
extern "C" hdrer_status hdrer_merge_rows_extended(const hdrer_frame* frames,
    size_t count,uint32_t width,uint32_t height,uint32_t first,uint32_t rows,
    const float* lut,size_t reference,float ghost_stops,int algorithm,
    float* output,uint8_t* coverage,hdrer_merge_stats_extended* stats){
    if(!frames||!lut||!output||!coverage||!stats||count<1||count>250||
       reference>=count||!width||!height||width>32766||height>32766||
       uint64_t(width)*height>200000000||first>=height||!rows||
       rows>128||rows>height-first||!std::isfinite(ghost_stops)||
       ghost_stops<0||algorithm<0||algorithm>3)return HDRER_INVALID_ARGUMENT;
    for(size_t k=0;k<768;++k)if(!std::isfinite(lut[k])||lut[k]<=0)
        return HDRER_INVALID_ARGUMENT;
    for(size_t i=0;i<count;++i){
        const auto& f=frames[i];
        if(!f.bgr||!f.mask||!std::isfinite(f.seconds)||f.seconds<=0||
           !valid_stride(f.bgr_stride,size_t(width)*3,height)||
           !valid_stride(f.mask_stride,width,height))
            return HDRER_INVALID_ARGUMENT;
    }
    try{
        uint32_t top=first>3?first-3:0,bottom=std::min(height,first+rows+3);
        std::vector<Pixel> pixels(size_t(bottom-top)*width);
        for(uint32_t y=top;y<bottom;++y)
            for(uint32_t x=0;x<width;++x){
                if(algorithm==3)
                    pixels[size_t(y-top)*width+x]=reconstruct(
                        frames,count,lut,reference,x,y,width,height,ghost_stops,nullptr,
                        algorithm);
                else
                    pixels[size_t(y-top)*width+x]=reconstruct(
                        frames,count,lut,reference,x,y,width,height,ghost_stops,nullptr,
                        algorithm);
            }
        // Separable 7x7 dilation for motion halo.
        std::vector<uint8_t> horizontal(pixels.size());
        for(uint32_t y=top;y<bottom;++y)
            for(uint32_t x=0;x<width;++x){
                for(uint32_t xx=x>3?x-3:0;xx<std::min(width,x+4);++xx)
                    if(pixels[size_t(y-top)*width+xx].motion){
                        auto strength=uint8_t(4-std::abs(int(x)-int(xx)));
                        auto& h=horizontal[size_t(y-top)*width+x];
                        h=std::max(h,strength);
                    }
            }
        hdrer_merge_stats_extended total{};
        for(uint32_t y=first;y<first+rows;++y){
            for(uint32_t x=0;x<width;++x){
                const auto& p=pixels[size_t(y-top)*width+x];
                uint8_t strength=0;
                for(uint32_t yy=y>3?y-3:0;yy<std::min(height,y+4);++yy){
                    auto h=horizontal[size_t(yy-top)*width+x];
                    if(h)strength=std::max(strength,std::min(h,
                        uint8_t(4-std::abs(int(y)-int(yy)))));
                }
                bool use=strength>0&&p.anchor_score>0;
                Color v=use?p.anchor:p.result;
                if(!valid_color(v))return HDRER_NUMERIC_ERROR;
                size_t dst=size_t(y-first)*width+x;
                std::copy(v.begin(),v.end(),output+dst*3);
                coverage[dst]=p.covered;
                total.covered_pixels+=p.covered;
                total.motion_pixels+=use;
                total.missing_channels+=p.missing;
                total.no_coherent_pixels+=p.no_coherent;
                // Highlight/shadow clipping estimates from the merged result.
                const auto* o=output+dst*3;
                float mx=std::max({o[0],o[1],o[2]});
                if(mx>=1e3f)total.highlight_clipped_pixels++;
                if(mx>0.f&&mx<1e-4f)total.shadow_clipped_pixels++;
            }
        }
        size_t covered=total.covered_pixels;
        if(covered){
            total.dynamic_range_stops=0.f;
            float sat=0.f;
            // Simple dynamic range estimate from output radiance values.
            float lo=std::numeric_limits<float>::max(),
                  hi=-std::numeric_limits<float>::max();
            size_t n=0;
            for(uint32_t y=first;y<first+rows;++y){
                for(uint32_t x=0;x<width;++x){
                    if(!coverage[size_t(y-first)*width+x])continue;
                    const auto* o=output+size_t(y-first)*width*3+x*3;
                    float lum=(o[0]*.0722f+o[1]*.7152f+o[2]*.2126f);
                    if(!std::isfinite(lum)||lum<=0.f)continue;
                    float s=std::log2(lum);
                    lo=std::min(lo,s);hi=std::max(hi,s);++n;
                    // Saturation: near max representable radiance.
                    if(lum>=100.f)sat+=1.f;
                }
            }
            if(n){
                total.dynamic_range_stops=hi-lo;
                total.saturation_fraction=sat/float(n);
            }else{
                total.dynamic_range_stops=0.f;
                total.saturation_fraction=0.f;
            }
        }
        if(stats)*stats=total;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
