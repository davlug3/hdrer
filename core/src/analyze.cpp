#include "hdrer/analyze.h"
#include "hdrer/photo.h"
#include "hdrer/panorama.h"
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <vector>
#include <new>
#include <string>
#include <stdexcept>
static thread_local std::string analysis_error;
extern "C" const char* hdrer_analysis_error_v1(){return analysis_error.c_str();}
#ifdef HDRER_WITH_LIBRAW
#include <libraw/libraw.h>
#include "raw_metadata.h"
#include <cstdio>

// Use the sensor image, not the potentially cropped embedded JPEG.
static bool raw_proxy(const char* path, hdrer_photo_info& meta, cv::Mat& proxy) {
    LibRaw decoder;
    int rc=decoder.open_file(path); if(rc!=LIBRAW_SUCCESS)throw std::runtime_error(std::string("LibRaw open: ")+libraw_strerror(rc));
    hdrer_recover_dng_exposure(decoder,path);
    auto& d=decoder.imgdata;
    if(!(d.other.shutter>0&&d.other.iso_speed>0&&d.other.aperture>0))throw std::runtime_error("Missing or invalid shutter, ISO or aperture metadata");
    meta={};
    meta.width=d.sizes.flip&4?d.sizes.height:d.sizes.width;
    meta.height=d.sizes.flip&4?d.sizes.width:d.sizes.height;
    meta.seconds=d.other.shutter;meta.iso=d.other.iso_speed;
    meta.f_number=d.other.aperture;meta.orientation=1;
    std::snprintf(meta.make,sizeof(meta.make),"%s",d.idata.make);
    std::snprintf(meta.model,sizeof(meta.model),"%s",d.idata.model);
    meta.present=HDRER_EXIF_SHUTTER|HDRER_EXIF_APERTURE|HDRER_EXIF_ISO|HDRER_EXIF_MAKE|HDRER_EXIF_MODEL;
    if(d.other.focal_len>0){meta.focal_mm=d.other.focal_len;meta.present|=HDRER_EXIF_FOCAL;}
    d.params.half_size=1;d.params.output_bps=8;d.params.use_camera_wb=1;
    rc=decoder.unpack(); if(rc!=LIBRAW_SUCCESS)throw std::runtime_error(std::string("LibRaw unpack: ")+libraw_strerror(rc));
    rc=decoder.dcraw_process(); if(rc!=LIBRAW_SUCCESS)throw std::runtime_error(std::string("LibRaw process: ")+libraw_strerror(rc));
    int error=0;
    std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)>
        im(decoder.dcraw_make_mem_image(&error),LibRaw::dcraw_clear_mem);
    if(error||!im||im->type!=LIBRAW_IMAGE_BITMAP||im->colors!=3||im->bits!=8||!im->width||!im->height)return false;
    double scale=std::min(1.,640./std::max(im->width,im->height));
    cv::Mat small;
    cv::resize(cv::Mat(im->height,im->width,CV_8UC3,im->data),small,
        cv::Size(std::max(1,int(std::round(im->width*scale))),std::max(1,int(std::round(im->height*scale)))),0,0,cv::INTER_AREA);
    cv::cvtColor(small,proxy,cv::COLOR_RGB2BGR);
    return true;
}
#endif
namespace {
struct Input { hdrer_photo_info meta{}; cv::Mat proxy; uint64_t hash=0; uintmax_t size=0; };
bool equal_files(const char* a,const char* b){
    std::ifstream x(a,std::ios::binary),y(b,std::ios::binary);
    if(!x||!y)return false;
    char p[8192],q[8192];
    do {x.read(p,sizeof p);y.read(q,sizeof q);
        if(x.gcount()!=y.gcount()||std::memcmp(p,q,size_t(x.gcount())))return false;
    }while(x&&y);
    return x.eof()&&y.eof()&&!x.bad()&&!y.bad();
}
bool near_identity(const double* h,uint32_t w,uint32_t height){
    for(double x:{0.,double(w-1)})for(double y:{0.,double(height-1)}){
        double z=h[6]*x+h[7]*y+h[8];
        if(!std::isfinite(z)||std::abs(z)<1e-8)return false;
        double xx=(h[0]*x+h[1]*y+h[2])/z,yy=(h[3]*x+h[4]*y+h[5])/z;
        if(!std::isfinite(xx)||!std::isfinite(yy)||std::abs(xx-x)>.12*w||std::abs(yy-y)>.12*height)return false;
    }
    return true;
}
}
extern "C" hdrer_status hdrer_analyze_paths(const char* const* paths,size_t count,
    uint32_t* ids,uint32_t* duplicates,hdrer_analysis* report,hdrer_project_progress cb,void* ctx){
    analysis_error.clear();
    if(!paths||!ids||!duplicates||!report||count<2||count>24)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<Input> photos(count);
        std::vector<size_t> unique;
        hdrer_analysis result{};
        const uint32_t total=uint32_t(count+count*(count-1)/2);
        uint32_t done=0;
        auto tick=[&](){return !cb||!cb(ctx,done,total);};
        if(!tick())return HDRER_NUMERIC_ERROR;
        for(size_t i=0;i<count;++i){
            analysis_error="Frame "+std::to_string(i+1)+(paths[i]?" ("+std::filesystem::path(paths[i]).filename().string()+")":"")+": ";
            if(!paths[i]||!std::filesystem::is_regular_file(paths[i]))return HDRER_INVALID_ARGUMENT;
            auto& p=photos[i];p.size=std::filesystem::file_size(paths[i]);
            if(!p.size||p.size>256u*1024u*1024u)return HDRER_INVALID_ARGUMENT;
            std::vector<uint8_t> bytes(static_cast<size_t>(p.size));
            std::ifstream in(paths[i],std::ios::binary);
            if(!in.read(reinterpret_cast<char*>(bytes.data()),bytes.size()))return HDRER_INVALID_ARGUMENT;
            p.hash=14695981039346656037ull;
            for(auto b:bytes){p.hash^=b;p.hash*=1099511628211ull;}
            duplicates[i]=UINT32_MAX;
            for(auto j:unique)if(p.hash==photos[j].hash&&p.size==photos[j].size&&equal_files(paths[i],paths[j])){
                duplicates[i]=uint32_t(j);++result.duplicate_count;break;
            }
            if(duplicates[i]==UINT32_MAX){
#ifdef HDRER_WITH_LIBRAW
                if(hdrer_photo_metadata(bytes.data(),bytes.size(),&p.meta)!=HDRER_OK){
                    std::vector<uint8_t>().swap(bytes);
                    if(!raw_proxy(paths[i],p.meta,p.proxy)){analysis_error+="Unsupported RAW preview output";return HDRER_INVALID_ARGUMENT;}
                }else
#endif
                {
                if(hdrer_photo_metadata(bytes.data(),bytes.size(),&p.meta)!=HDRER_OK){analysis_error+="Image metadata parsing failed";return HDRER_INVALID_ARGUMENT;}
                if(p.meta.orientation!=0&&p.meta.orientation!=1){analysis_error+="Unsupported EXIF orientation "+std::to_string(p.meta.orientation);return HDRER_INVALID_ARGUMENT;}
                hdrer_photo* raw=nullptr;
                auto status=hdrer_photo_decode(bytes.data(),bytes.size(),&raw);
                if(status!=HDRER_OK){analysis_error+="Image decoding failed (status "+std::to_string(status)+")";return status;}
                std::unique_ptr<hdrer_photo,decltype(&hdrer_photo_close)> handle(raw,hdrer_photo_close);
                const uint8_t* bgr;uint32_t w,h;size_t stride;
                if(hdrer_photo_view(raw,&bgr,&w,&h,&stride)!=HDRER_OK)return HDRER_NUMERIC_ERROR;
                double scale=std::min(1.,640./std::max(w,h));
                cv::resize(cv::Mat(int(h),int(w),CV_8UC3,const_cast<uint8_t*>(bgr),stride),p.proxy,
                    cv::Size(std::max(1,int(std::round(w*scale))),std::max(1,int(std::round(h*scale)))),0,0,cv::INTER_AREA);
                }
                unique.push_back(i);
            }
            ++done;if(!tick())return HDRER_NUMERIC_ERROR;
        }
        std::vector<std::vector<bool>> same(count,std::vector<bool>(count,false));
        bool uncertain=false;
        for(size_t a=0;a<unique.size();++a)for(size_t b=a+1;b<unique.size();++b){
            size_t i=unique[a],j=unique[b];auto& p=photos[i];auto& q=photos[j];
            if(p.proxy.size()==q.proxy.size()&&p.meta.width==q.meta.width&&p.meta.height==q.meta.height){
                double h[9];
                if(hdrer_register_pair(p.proxy.data,p.proxy.cols,p.proxy.rows,p.proxy.step,
                    q.proxy.data,q.proxy.cols,q.proxy.rows,q.proxy.step,h,nullptr)==HDRER_OK){
                    same[i][j]=same[j][i]=near_identity(h,p.proxy.cols,p.proxy.rows);
                }
            }
            ++done;if(!tick())return HDRER_NUMERIC_ERROR;
        }
        std::vector<std::vector<size_t>> groups;
        for(auto i:unique){
            std::vector<size_t> matches;
            for(size_t g=0;g<groups.size();++g){
                size_t links=0;for(auto j:groups[g])links+=same[i][j];
                if(links==groups[g].size())matches.push_back(g);
                else if(links){uncertain=true;++result.ambiguous_pairs;}
            }
            if(matches.size()==1){ids[i]=uint32_t(matches[0]);groups[matches[0]].push_back(i);}
            else{if(matches.size()>1){uncertain=true;++result.ambiguous_pairs;}
                ids[i]=uint32_t(groups.size());groups.push_back({i});}
        }
        for(size_t i=0;i<count;++i)if(duplicates[i]!=UINT32_MAX)ids[i]=ids[duplicates[i]];
        result.group_count=uint32_t(groups.size());result.suggestion=HDRER_REVIEW;
        std::vector<hdrer_photo_info> meta;for(auto i:unique)meta.push_back(photos[i].meta);
        std::vector<float> times(meta.size());
        if(!uncertain&&result.duplicate_count==0&&unique.size()>=2&&
            hdrer_photo_exposure_schedule(meta.data(),meta.size(),times.data())==HDRER_OK){
            bool brackets=true,equal=true;
            for(const auto& group:groups){
                bool distinct=false,all_equal=true;
                for(auto i:group){distinct|=photos[i].meta.seconds!=photos[group[0]].meta.seconds;
                    all_equal&=photos[i].meta.seconds==photos[group[0]].meta.seconds;}
                brackets&=group.size()>=2&&group.size()<=16&&distinct;
                equal&=group.size()>=2&&group.size()<=16&&all_equal;
            }
            if(groups.size()==1&&brackets)result.suggestion=HDRER_HDR;
            else if(groups.size()==1&&equal)result.suggestion=HDRER_SDR_STACK;
            else if(brackets&&groups.size()>=2&&groups.size()<=16){
                // Use a middle exposure from each group; geometry must form a
                // verified connected overlap graph. This remains a suggestion.
                std::vector<hdrer_panorama_reference> refs;
                for(const auto& group:groups){
                    auto ordered=group;
                    std::stable_sort(ordered.begin(),ordered.end(),[&](size_t a,size_t b){return photos[a].meta.seconds<photos[b].meta.seconds;});
                    const auto& p=photos[ordered[ordered.size()/2]].proxy;
                    refs.push_back({p.data,uint32_t(p.cols),uint32_t(p.rows),p.step});
                }
                std::vector<double> matrices(refs.size()*9);hdrer_panorama_geometry geometry{};
                if(!tick())return HDRER_NUMERIC_ERROR;
                if(hdrer_panorama_solve(refs.data(),refs.size(),20000000,matrices.data(),&geometry)==HDRER_OK)
                    result.suggestion=HDRER_HDR_PANORAMA;
            }
        }
        done=total;if(!tick())return HDRER_NUMERIC_ERROR;
        *report=result;return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(const std::exception& e){analysis_error+=e.what();return HDRER_INVALID_ARGUMENT;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
