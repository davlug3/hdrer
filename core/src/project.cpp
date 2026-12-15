#include "hdrer/project.h"
#include "hdrer/photo.h"
#include "hdrer/codec.h"
#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <memory>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace fs=std::filesystem;
namespace {
const std::array<const char*,5> names={"register","calibrate","merge","master","preview"};
struct Failure:std::runtime_error{using std::runtime_error::runtime_error;};
void require(bool v){if(!v)throw Failure("Invalid project or failed processing operation");}
void check(hdrer_status s){if(s!=HDRER_OK)throw Failure("Native stage failed: "+std::to_string(s));}
void tick(hdrer_project_progress f,void* ctx,uint32_t done,uint32_t total){
    if(f&&f(ctx,done,total))throw Failure("Cancelled");
}
struct Lock{
    int fd=-1;
    explicit Lock(const fs::path& root){
        fd=open((root/".lock").c_str(),O_CREAT|O_RDWR|O_NOFOLLOW,0600);
        if(fd<0||flock(fd,LOCK_EX|LOCK_NB)){
            if(fd>=0)close(fd);
            throw Failure("Project busy");
        }
    }
    ~Lock(){if(fd>=0)close(fd);}
    Lock(const Lock&)=delete;
};
struct Map{
    void* data=MAP_FAILED;size_t length=0;int fd=-1;bool writable=false;
    explicit Map(const fs::path& path,size_t size=0){
        writable=size!=0;fd=open(path.c_str(),writable?(O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW):(O_RDONLY|O_NOFOLLOW),0600);
        if(fd<0)throw Failure("Cannot open mapped file");
        try{
            if(writable){
                require(fs::space(path.parent_path()).available>=size+32u*1024u*1024u);
                bool allocated=false;
#if !defined(__APPLE__)
                int error=posix_fallocate(fd,0,off_t(size));
                if(error==0)allocated=true;
                else require(error==EOPNOTSUPP||error==ENOSYS||error==EINVAL);
#endif
                if(!allocated){
                    std::vector<uint8_t> zero(1024*1024);
                    for(size_t remaining=size;remaining;){
                        size_t n=std::min(remaining,zero.size());
                        ssize_t written=write(fd,zero.data(),n);
                        if(written<0&&errno==EINTR)continue;
                        require(written>0);remaining-=size_t(written);
                    }
                }
                length=size;
            }
            else{struct stat s{};require(fstat(fd,&s)==0&&S_ISREG(s.st_mode)&&s.st_size>0);length=size_t(s.st_size);}
            data=mmap(nullptr,length,writable?PROT_READ|PROT_WRITE:PROT_READ,MAP_SHARED,fd,0);
            require(data!=MAP_FAILED);
        }catch(...){close(fd);throw;}
    }
    ~Map(){if(data!=MAP_FAILED)munmap(data,length);if(fd>=0)close(fd);}
    Map(const Map&)=delete;
    template<class T> T* ptr(){return static_cast<T*>(data);}
    void sync(){require(!writable|| (msync(data,length,MS_SYNC)==0&&fsync(fd)==0));}
};
using Photo=std::unique_ptr<hdrer_photo,decltype(&hdrer_photo_close)>;
struct Config{size_t count;int method;std::vector<float> times;};
fs::path input(const fs::path& root,size_t i){return root/"input"/std::to_string(i);}
Config config(const fs::path& root){
    std::ifstream in(root/"project.txt");std::string version;Config c{};
    require(bool(in>>version>>c.count>>c.method)&&version=="HDRER1"&&c.count>=2&&c.count<=16&&(c.method==0||c.method==1));
    for(size_t i=0;i<c.count;++i){float t;require(bool(in>>t)&&std::isfinite(t)&&t>0);c.times.push_back(t);}
    return c;
}
void save(const fs::path& p,const std::string& value){
    std::ofstream out(p,std::ios::binary);out<<value;out.close();require(bool(out));
}
uint32_t completed(const fs::path& root){
    uint32_t n=0;while(n<names.size()&&fs::is_regular_file(root/names[n]/"done"))++n;return n;
}
struct Size{uint32_t w,h;size_t ref;};
Size size(const fs::path& root,const Config& c){
    Size s{};std::ifstream in(root/"register/size.txt");
    require(bool(in>>s.w>>s.h>>s.ref)&&s.w&&s.h&&s.w<=32766&&s.h<=32766&&uint64_t(s.w)*s.h<=200000000&&s.ref<c.count);
    return s;
}
Photo decode(const fs::path& path){
    Map data(path);hdrer_photo* p=nullptr;check(hdrer_photo_decode(data.ptr<uint8_t>(),data.length,&p));return Photo(p,hdrer_photo_close);
}
cv::Mat pixels(const Photo& p){
    const uint8_t* b;uint32_t w,h;size_t stride;
    check(hdrer_photo_view(p.get(),&b,&w,&h,&stride));
    return cv::Mat(int(h),int(w),CV_8UC3,const_cast<uint8_t*>(b),stride);
}
double score(const cv::Mat& im){
    cv::Mat small,gray,sharp;
    double ratio=std::min(1.,900./std::max(im.rows,im.cols));
    cv::resize(im,small,cv::Size(std::max(1,int(im.cols*ratio)),std::max(1,int(im.rows*ratio))),0,0,cv::INTER_AREA);
    cv::cvtColor(small,gray,cv::COLOR_BGR2GRAY);
    double usable=cv::countNonZero((gray>12)&(gray<243))/double(gray.total());
    cv::createCLAHE(2.,cv::Size(8,8))->apply(gray,gray);
    cv::GaussianBlur(gray,gray,cv::Size(3,3),.6);cv::Laplacian(gray,sharp,CV_32F);
    cv::Scalar m,d;cv::meanStdDev(sharp,m,d);
    return std::log1p(d[0]*d[0])*usable;
}
void register_all(const fs::path& root,const fs::path& out,const Config& c,hdrer_project_progress cb,void* ctx){
    std::vector<double> scores;std::vector<size_t> order(c.count);
    std::iota(order.begin(),order.end(),0);
    for(size_t i=0;i<c.count;++i){auto p=decode(input(root,i));scores.push_back(score(pixels(p)));tick(cb,ctx,uint32_t(i+1),uint32_t(c.count*4));}
    std::stable_sort(order.begin(),order.end(),[&](size_t a,size_t b){return scores[a]>scores[b];});
    for(size_t attempt=0;attempt<std::min(size_t(3),c.count);++attempt){
        size_t ref=order[attempt];
        auto target=decode(input(root,ref));auto b=pixels(target);
        uint32_t w=b.cols,h=b.rows;size_t area=size_t(w)*h;
        bool failed=false;
        for(size_t i=0;i<c.count;++i){
            auto dir=out/std::to_string(i);fs::create_directory(dir);
            Map color(dir/"bgr.u8",area*3),mask(dir/"mask.u8",area);
            if(i==ref){
                for(uint32_t y=0;y<h;++y)std::memcpy(color.ptr<uint8_t>()+size_t(y)*w*3,b.ptr(int(y)),size_t(w)*3);
                std::memset(mask.data,255,area);
            }else{
                auto src=decode(input(root,i));auto a=pixels(src);
                double H[9];hdrer_registration_info info{};
                if(hdrer_register_pair(a.data,a.cols,a.rows,a.step,b.data,w,h,b.step,H,&info)!=HDRER_OK){failed=true;break;}
                size_t valid=0;
                for(uint32_t first=0;first<h;first+=32){
                    uint32_t rows=std::min(32u,h-first);size_t offset=size_t(first)*w;
                    check(hdrer_warp_rows(a.data,a.cols,a.rows,a.step,w,h,H,first,rows,color.ptr<uint8_t>()+offset*3,mask.ptr<uint8_t>()+offset));
                    for(size_t j=0;j<size_t(rows)*w;++j)valid+=mask.ptr<uint8_t>()[offset+j]!=0;
                    tick(cb,ctx,uint32_t(c.count*(attempt+1)+i),uint32_t(c.count*4));
                }
                if(double(valid)/area<.65){failed=true;break;}
            }
            color.sync();mask.sync();
            tick(cb,ctx,uint32_t(c.count*(attempt+1)+i+1),uint32_t(c.count*4));
        }
        if(!failed){save(out/"size.txt",std::to_string(w)+" "+std::to_string(h)+" "+std::to_string(ref));return;}
        for(size_t i=0;i<c.count;++i)fs::remove_all(out/std::to_string(i));
    }
    throw Failure("No complete verified reference");
}
struct Aligned{
    std::vector<std::unique_ptr<Map>> storage;
    std::vector<hdrer_frame> frames;
    Aligned(const fs::path& root,const Config& c,Size s){
        size_t area=size_t(s.w)*s.h;
        for(size_t i=0;i<c.count;++i){
            auto dir=root/"register"/std::to_string(i);
            auto color=std::make_unique<Map>(dir/"bgr.u8");auto mask=std::make_unique<Map>(dir/"mask.u8");
            require(color->length==area*3&&mask->length==area);
            frames.push_back({color->ptr<uint8_t>(),mask->ptr<uint8_t>(),size_t(s.w)*3,s.w,c.times[i]});
            storage.push_back(std::move(color));storage.push_back(std::move(mask));
        }
    }
};
void calibrate(const fs::path& root,const fs::path& out,const Config& c,Size s){
    float curve[768];
    if(c.method==1)check(hdrer_response_srgb(nullptr,curve));
    else{
        Aligned a(root,c,s);std::vector<hdrer_frame> distinct;
        for(auto f:a.frames)if(std::none_of(distinct.begin(),distinct.end(),[&](auto x){return x.seconds==f.seconds;}))distinct.push_back(f);
        check(hdrer_calibrate_response(distinct.data(),distinct.size(),s.w,s.h,curve));
    }
    Map response(out/"response.f32",sizeof(curve));std::memcpy(response.data,curve,sizeof(curve));response.sync();
}
void merge(const fs::path& root,const fs::path& out,const Config& c,Size s,hdrer_project_progress cb,void* ctx){
    Aligned a(root,c,s);Map response(root/"calibrate/response.f32");
    require(response.length==768*sizeof(float));size_t area=size_t(s.w)*s.h;
    Map hdr(out/"hdr.f32",area*3*sizeof(float)),mask(out/"mask.u8",area);
    for(uint32_t first=0;first<s.h;first+=32){
        uint32_t rows=std::min(32u,s.h-first);size_t offset=size_t(first)*s.w;
        check(hdrer_merge_rows(a.frames.data(),a.frames.size(),s.w,s.h,first,rows,response.ptr<float>(),s.ref,.4f,hdr.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,nullptr));
        tick(cb,ctx,first+rows,s.h);
    }
    hdr.sync();mask.sync();
}
size_t write_bytes(void* f,const uint8_t* p,size_t n){return std::fwrite(p,1,n,static_cast<FILE*>(f));}
void master(const fs::path& root,const fs::path& out,Size s,hdrer_project_progress cb,void* ctx){
    Map hdr(root/"merge/hdr.f32");require(hdr.length==size_t(s.w)*s.h*3*sizeof(float));
    std::unique_ptr<FILE,decltype(&std::fclose)> f(std::fopen((out/"panorama.hdr").c_str(),"wb"),std::fclose);require(bool(f));
    hdrer_rgbe_writer* handle=nullptr;check(hdrer_rgbe_writer_open(write_bytes,f.get(),s.w,s.h,&handle));
    std::unique_ptr<hdrer_rgbe_writer,decltype(&hdrer_rgbe_writer_close)> writer(handle,hdrer_rgbe_writer_close);
    for(uint32_t y=0;y<s.h;++y){
        check(hdrer_rgbe_write_row(writer.get(),hdr.ptr<float>()+size_t(y)*s.w*3,size_t(s.w)*3));
        if(y%32==0)tick(cb,ctx,y,s.h);
    }
    check(hdrer_rgbe_writer_finish(writer.get()));require(std::fflush(f.get())==0&&fsync(fileno(f.get()))==0);
    require(std::fclose(f.release())==0);
}
void preview(const fs::path& root,const fs::path& out,Size s,hdrer_project_progress cb,void* ctx){
    Map hdr(root/"merge/hdr.f32"),mask(root/"merge/mask.u8");
    size_t area=size_t(s.w)*s.h;require(hdr.length==area*3*sizeof(float)&&mask.length==area);
    float key;check(hdrer_exposure_key(hdr.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,size_t(s.w)*3,s.w,&key));
    {
        Map mapped(out/"scratch.u16",area*3*sizeof(uint16_t));
        for(uint32_t first=0;first<s.h;first+=32){
            uint32_t rows=std::min(32u,s.h-first);size_t offset=size_t(first)*s.w;
            check(hdrer_tone_u16(hdr.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,size_t(rows)*s.w,key,0,mapped.ptr<uint16_t>()+offset*3));
            tick(cb,ctx,first+rows,s.h);
        }
        cv::Mat im(int(s.h),int(s.w),CV_16UC3,mapped.data);
        require(cv::imwrite((out/"preview.png").string(),im));
        // A bounded display derivative for phones, never a substitute for
        // the full-resolution 16-bit export or scene-linear master.
        double scale=std::min(1.,1280./std::max(s.w,s.h));
        cv::Mat thumbnail,small;
        cv::resize(im,small,cv::Size(std::max(1,int(s.w*scale)),std::max(1,int(s.h*scale))),0,0,cv::INTER_AREA);
        small.convertTo(thumbnail,CV_8UC3,1./257.);
        require(cv::imwrite((out/"thumbnail.png").string(),thumbnail));
    }
    fs::remove(out/"scratch.u16");
}
}
extern "C" hdrer_status hdrer_project_create(const char* root,const char* const* paths,size_t count,int method){
    if(!root||!paths||count<2||count>16||(method!=0&&method!=1))return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);if(!fs::create_directory(r))return HDRER_INVALID_ARGUMENT;
        try{
            fs::create_directory(r/"input");std::vector<hdrer_photo_info> info(count);std::vector<float> times(count);
            for(size_t i=0;i<count;++i){
                require(paths[i]&&fs::is_regular_file(paths[i]));
                require(fs::file_size(paths[i])<=256u*1024u*1024u);
                require(fs::copy_file(paths[i],input(r,i)));
                Map data(input(r,i));check(hdrer_photo_metadata(data.ptr<uint8_t>(),data.length,&info[i]));
                // No silent orientation mismatch: first prototype requires normal orientation.
                require(info[i].orientation==0||info[i].orientation==1);
            }
            check(hdrer_photo_exposure_schedule(info.data(),count,times.data()));
            require(*std::min_element(times.begin(),times.end())<*std::max_element(times.begin(),times.end()));
            std::ofstream out(r/"project.txt");out<<"HDRER1 "<<count<<" "<<method<<" "<<std::setprecision(9);
            for(auto t:times)out<<t<<" ";
            out.close();require(bool(out));
            return HDRER_OK;
        }catch(...){fs::remove_all(r);throw;}
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_status hdrer_project_completed(const char* root,uint32_t* value){
    if(!root||!value)return HDRER_INVALID_ARGUMENT;
    try{fs::path r(root);config(r);Lock lock(r);*value=completed(r);return HDRER_OK;}
    catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_status hdrer_project_run(const char* root,uint32_t stage,hdrer_project_progress cb,void* ctx){
    if(!root||stage>=names.size())return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);auto c=config(r);Lock lock(r);
        require(completed(r)==stage);
        fs::path tmp=r/(std::string("pending-")+names[stage]),dest=r/names[stage];
        require(!fs::exists(dest));fs::remove_all(tmp);fs::create_directory(tmp);
        try{
            tick(cb,ctx,0,1);
            if(stage==0)register_all(r,tmp,c,cb,ctx);
            else{
                auto s=size(r,c);
                if(stage==1)calibrate(r,tmp,c,s);
                if(stage==2)merge(r,tmp,c,s,cb,ctx);
                if(stage==3)master(r,tmp,s,cb,ctx);
                if(stage==4)preview(r,tmp,s,cb,ctx);
            }
            tick(cb,ctx,1,1);save(tmp/"done","HDRER1");fs::rename(tmp,dest);
        }catch(...){fs::remove_all(tmp);throw;}
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_project_reset(const char* root,uint32_t stage){
    if(!root||stage>=names.size())return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);config(r);Lock lock(r);
        for(size_t i=names.size();i>stage;--i){
            fs::remove_all(r/names[i-1]);fs::remove_all(r/(std::string("pending-")+names[i-1]));
        }
        return HDRER_OK;
    }catch(...){return HDRER_INVALID_ARGUMENT;}
}
