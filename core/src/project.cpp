#include "match_peak.h"
#include "consensus_anchor.h"
#include "hdrer/project.h"
#include "photo_edits.h"
#include "proof_proxy.h"
#include "gpu_proof.h"
#include "tile_overlap.h"
#include "display_color.h"
#include "camera_color.h"
#include "grade.h"
#include "icc_matrix.h"
#include "hdrer/photo.h"
#include "hdrer/codec.h"
#include "hdrer/ultra_hdr.h"
#include "hdrer/sharpness.h"
#include "hdrer/panorama.h"
#include "hdrer/rotation_solve.h"
#include "hdrer/stack.h"
#include "seam_policy.h"
#include "multiband.h"
#include <opencv2/stitching/detail/seam_finders.hpp>
#include <sstream>
#include <limits>
#ifdef HDRER_WITH_LIBRAW
#include <libraw/libraw.h>
#include <pthread.h>
#include <exception>
#include "raw_metadata.h"
#include <zlib.h>
#endif
extern "C" int hdrer_raw_version_v1(){
#ifdef HDRER_WITH_LIBRAW
    return LibRaw::versionNumber();
#else
    return 0;
#endif
}
#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#if CV_VERSION_MAJOR >= 5
#include <opencv2/geometry/2d.hpp>
#endif
#include <algorithm>
#include <chrono>
#include <array>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <memory>
#include <map>
#include <iterator>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#if defined(__APPLE__)
#include <sys/resource.h>
#endif
#include <unistd.h>

namespace fs=std::filesystem;
struct hdrer_cancel_token { std::atomic<int> cancelled{0}; };
namespace {
const std::array<const char*,5> names={"register","calibrate","merge","master","preview"};
struct Failure:std::runtime_error{using std::runtime_error::runtime_error;};
void require(bool v){if(!v)throw Failure("Invalid project or failed processing operation");}
void check(hdrer_status s){if(s!=HDRER_OK)throw Failure("Native stage failed: "+std::to_string(s));}
thread_local const hdrer_cancel_token* current_cancel_token=nullptr;
void tick(hdrer_project_progress f,void* ctx,uint32_t done,uint32_t total){
    if(current_cancel_token&&current_cancel_token->cancelled.load(std::memory_order_acquire))
        throw Failure("Cancelled");
    if(f&&f(ctx,done,total))throw Failure("Cancelled");
}
// Best-effort UI telemetry. It is deliberately outside the render checkpoint
// and never affects output/cancellation or the versioned callback ABI.
struct StatusReporter{
    using Clock=std::chrono::steady_clock;
    fs::path live,temp;
    uint32_t stage;
    uint64_t sequence=0;
    std::string session,context;
    Clock::time_point last{};
    StatusReporter(const fs::path& root,uint32_t index):
        live(root/".flutter-status"),temp(root/".flutter-status.tmp"),stage(index),
        session(std::to_string(Clock::now().time_since_epoch().count())){}
    void publish(const std::string& label,bool throttle=false) noexcept{
        try{
            auto now=Clock::now();
            if(throttle&&now-last<std::chrono::seconds(1))return;
            last=now;
            const auto data=std::to_string(stage)+"\n"+session+"-"+std::to_string(++sequence)+"\n"+context+label+"\n";
            unlink(temp.c_str());
            int fd=open(temp.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
            if(fd<0)return;
            size_t offset=0;
            while(offset<data.size()){
                auto n=write(fd,data.data()+offset,data.size()-offset);
                if(n<0&&errno==EINTR)continue;
                if(n<=0)break;
                offset+=size_t(n);
            }
            close(fd);
            std::error_code ec;
            if(offset==data.size())fs::rename(temp,live,ec);
            if(offset!=data.size()||ec)fs::remove(temp,ec);
        }catch(...){}
    }
};
thread_local StatusReporter* current_status=nullptr;
struct StatusScope{
    StatusReporter* previous;
    explicit StatusScope(StatusReporter& status):previous(current_status){current_status=&status;}
    ~StatusScope(){current_status=previous;}
};
struct StatusContext{
    StatusReporter* reporter;
    std::string previous;
    explicit StatusContext(std::string label):reporter(current_status){
        if(reporter){previous=reporter->context;reporter->context=std::move(label);}
    }
    ~StatusContext(){if(reporter)reporter->context=std::move(previous);}
};
void note(const std::string& text,bool throttle=false) noexcept{
    if(current_status)current_status->publish(text,throttle);
}
// Per-stage telemetry.json (elapsed + peak RSS), best-effort only: written
// on every run exit (success or failure) and never affects the checkpoint.
inline uint64_t peak_rss_kib() noexcept {
#if defined(__APPLE__)
    struct rusage ru{};
    if (getrusage(RUSAGE_SELF, &ru) == 0) return uint64_t(ru.ru_maxrss) / 1024;
    return 0;
#else
    std::ifstream in("/proc/self/status");
    std::string line;
    while (std::getline(in, line)) {
        if (line.rfind("VmHWM:", 0) == 0) {
            std::istringstream ss(line.substr(6));
            uint64_t kb = 0; ss >> kb; return kb;
        }
    }
    return 0;
#endif
}
struct StageTelemetry {
    fs::path root;
    uint32_t stage;
    int* status;
    std::chrono::steady_clock::time_point start=std::chrono::steady_clock::now();
    StageTelemetry(const fs::path& r, uint32_t st, int* s):root(r),stage(st),status(s){}
    ~StageTelemetry(){
        try{
            const auto elapsed=std::chrono::duration_cast<std::chrono::nanoseconds>(
                std::chrono::steady_clock::now()-start).count();
            const std::string data="{\"stage\":"+std::to_string(stage)+
                ",\"status\":"+std::to_string(status?*status:-1)+
                ",\"elapsedNs\":"+std::to_string(elapsed)+
                ",\"peakRssKiB\":"+std::to_string(peak_rss_kib())+"}\n";
            const fs::path tmp=root/".telemetry.tmp", live=root/"telemetry.json";
            {std::ofstream out(tmp,std::ios::trunc);out<<data;if(!out)return;}
            std::error_code ec; fs::rename(tmp,live,ec);
            if(ec) fs::remove(tmp,ec);
        }catch(...){}
    }
};
std::string counter(const char* label,size_t current,size_t total){
    return std::string(label)+" "+std::to_string(current)+"/"+std::to_string(total);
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
    explicit Map(const fs::path& path,size_t size=0,bool update=false){
        writable=size!=0||update;fd=open(path.c_str(),size?(O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW):((update?O_RDWR:O_RDONLY)|O_NOFOLLOW),0600);
        if(fd<0)throw Failure("Cannot open mapped file");
        try{
            if(size){
                const auto available=fs::space(path.parent_path()).available;
                if(available<size+32u*1024u*1024u){
                    note("Insufficient storage: buffer needs "+std::to_string((size+1048575)/1048576)+" MiB plus 32 MiB reserve; "+std::to_string(available/1048576)+" MiB available");
                    throw Failure("Insufficient storage");
                }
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
struct BracketTuning{float local=1.f,tolerance=1.f; bool feather=true; int algorithm=0,stack_mode=-1;};
struct Config{bool direct=false,best=false,balance=false,level=false,feather=true,stack_tuned=false,composite=false; float local_strength=1.f,motion_tolerance=1.f,preview_ev=0.f; int algorithm=0;std::vector<BracketTuning> tuning;std::vector<float> angle_gains;std::vector<hdrer::PhotoEdit> edits;size_t count;int method;std::vector<float> times;std::vector<size_t> groups;size_t offset=0;int stack_mode=-1;int projection=-1;double focal_ratio=0;std::vector<hdrer_rotation_camera> intrinsics;std::vector<hdrer_lens_distortion> distortion;};
fs::path input(const fs::path& root,size_t i){return root/"input"/std::to_string(i);}
Config config(const fs::path& root){
    std::ifstream in(root/"project.txt");std::string version;Config c{};
    require(bool(in>>version>>c.count>>c.method)&&(version=="HDRER1"||version=="HDRER2"||version=="HDRER3"||(version=="HDRER4"||version=="HDRER5"))&&c.count>=2&&c.count<=((version=="HDRER2"||(version=="HDRER4"||version=="HDRER5"))?64:16)&&(c.method==0||c.method==1||c.method==3||c.method==5||((c.method==2||c.method==4||c.method==6)&&hdrer_raw_version_v1())));
    c.direct=c.method==3||c.method==4;
    c.composite=c.method>=5;
    if(c.composite){require(version=="HDRER2"||version=="HDRER4"||version=="HDRER5");c.method-=4;}
    if(c.direct){require(version=="HDRER2"||version=="HDRER4"||version=="HDRER5");c.method-=2;}
    for(size_t i=0;i<c.count;++i){float t;require(bool(in>>t)&&std::isfinite(t)&&t>0);c.times.push_back(t);}
    if(version=="HDRER2"||(version=="HDRER4"||version=="HDRER5")){
        size_t n=0,total=0;require(bool(in>>n)&&n>=2&&n<=16);
        for(size_t i=0;i<n;++i){size_t k;require(bool(in>>k)&&(c.direct?k==1:k>=2)&&k<=16);c.groups.push_back(k);total+=k;}
        require(total==c.count);
    }else c.groups.push_back(c.count);
    if((version=="HDRER4"||version=="HDRER5")){require(bool(in>>c.projection>>c.focal_ratio)&&(c.projection==0||c.projection==1)&&std::isfinite(c.focal_ratio)&&(c.focal_ratio==0||(c.focal_ratio>=.15&&c.focal_ratio<=10)));}
    if(version=="HDRER5")for(size_t i=0;i<c.groups.size();++i){
        hdrer_rotation_camera k{};hdrer_lens_distortion d{};
        require(bool(in>>k.width>>k.height>>k.fx>>k.fy>>k.cx>>k.cy>>d.k1>>d.k2>>d.p1>>d.p2>>d.k3));
        c.intrinsics.push_back(k);c.distortion.push_back(d);
    }
    if(version=="HDRER3"){require(c.method!=0&&bool(in>>c.stack_mode)&&c.stack_mode>=0&&c.stack_mode<=8);}
    const auto path=root/"edits.v1";
    if(fs::exists(path)){
        std::ifstream edits(path);
        size_t count=0;
        require(bool(edits>>count)&&count==c.count);
        c.edits.resize(count);
        for(auto& edit:c.edits) require(edit.read(edits));
        edits>>std::ws;
        require(edits.eof());
    }
    const auto quality=root/"quality.v1";
    if(fs::exists(quality)){
        int best,balance,level;
        std::ifstream in(quality);
        require(bool(in>>best>>balance>>level)&&best==1&&balance>=0&&balance<=1&&level>=0&&level<=1);
        c.best=true;c.balance=balance!=0;c.level=level!=0;
    }
    const auto tuning=root/"bracket.v1";
    if(fs::exists(tuning)){
        std::ifstream in(tuning);int feather=0;
        require(bool(in>>c.local_strength>>c.motion_tolerance>>feather>>c.preview_ev)
            && c.local_strength>=0 && c.local_strength<=2
            && c.motion_tolerance>=.01f && c.motion_tolerance<=5.f
            && (feather==0||feather==1) && std::abs(c.preview_ev)<=3);
        in>>std::ws;require(in.eof());
        c.feather=feather!=0;
    }
    const auto per_angle=root/"brackets.v2";
    if(fs::exists(per_angle)){
        std::ifstream in(per_angle);size_t count=0;
        require(!fs::exists(tuning)&&!c.direct&&!c.composite&&c.stack_mode<0&&bool(in>>count>>c.preview_ev)
            &&count==c.groups.size()&&std::abs(c.preview_ev)<=3);
        for(size_t i=0;i<count;++i){
            BracketTuning t;int feather=0;
            require(bool(in>>t.local>>t.tolerance>>feather>>t.algorithm)
                &&t.local>=0&&t.local<=2&&t.tolerance>=.01f&&t.tolerance<=5
                &&(feather==0||feather==1)&&t.algorithm>=0&&t.algorithm<=2);
            t.feather=feather!=0;c.tuning.push_back(t);
        }
        in>>std::ws;require(in.eof());
        if(count==1){const auto& t=c.tuning.front();c.local_strength=t.local;
            c.motion_tolerance=t.tolerance;c.feather=t.feather;c.algorithm=t.algorithm;}
    }
    if(c.composite){
        require(!fs::exists(tuning)&&!fs::exists(per_angle)&&c.groups.size()>1);
        std::ifstream in(root/"composites.v1");size_t count=0;
        require(bool(in>>count>>c.preview_ev)&&count==c.groups.size()&&std::abs(c.preview_ev)<=3);
        size_t offset=0;
        for(size_t i=0;i<count;++i){
            BracketTuning t;
            require(bool(in>>t.local>>t.tolerance>>t.stack_mode)&&t.local>=0&&t.local<=2
                &&t.tolerance>=.01f&&t.tolerance<=5&&t.stack_mode>=0&&t.stack_mode<=8);
            if(t.stack_mode<=2){
                require(!fs::exists(root/"display-unit-weights.txt"));
                for(size_t j=0;j<c.groups[i];++j)require(c.times[offset+j]==c.times[offset]);
            }
            offset+=c.groups[i];c.tuning.push_back(t);
        }
        in>>std::ws;require(in.eof());
    }
    const auto stack_tuning=root/"stack.v1";
    if(fs::exists(stack_tuning)){
        std::ifstream in(stack_tuning);
        require(c.stack_mode>=0&&bool(in>>c.local_strength>>c.motion_tolerance>>c.preview_ev)
            &&c.local_strength>=0&&c.local_strength<=2&&c.motion_tolerance>=.01f&&c.motion_tolerance<=5
            &&std::abs(c.preview_ev)<=3);
        in>>std::ws;require(in.eof());c.stack_tuned=true;
    }
    const auto gains=root/"angle-gains.v1";
    if(fs::exists(gains)){
        std::ifstream in(gains);size_t count=0;
        require(bool(in>>count)&&count==c.groups.size());
        for(size_t i=0;i<count;++i){
            float ev;require(bool(in>>ev)&&std::isfinite(ev)&&std::abs(ev)<=16);
            c.angle_gains.push_back(ev);
        }
        in>>std::ws;require(in.eof());
    }
    return c;
}
void apply_angle_gain(const fs::path& dir,float ev){
    if(ev==0)return;
    note("Applying angle radiance correction");
    Map pixels(dir/"hdr.f32",0,true);
    const double gain=std::exp2(double(ev));
    for(size_t i=0;i<pixels.length/sizeof(float);++i){
        const double v=pixels.ptr<float>()[i]*gain;
        require(std::isfinite(v)&&std::abs(v)<=std::numeric_limits<float>::max());
        pixels.ptr<float>()[i]=float(v);
    }
    pixels.sync();
}
Config angle(const Config& c,size_t i){
    Config a{};a.count=c.groups.at(i);a.method=c.method;a.direct=c.direct;a.best=c.best; a.local_strength=c.local_strength;a.motion_tolerance=c.motion_tolerance;a.feather=c.feather;a.preview_ev=c.preview_ev;a.algorithm=c.algorithm;
    if(!c.tuning.empty()){const auto& t=c.tuning.at(i);a.local_strength=t.local;a.motion_tolerance=t.tolerance;a.feather=t.feather;a.algorithm=t.algorithm;if(c.composite){a.stack_mode=t.stack_mode;a.stack_tuned=true;}}
    a.offset=std::accumulate(c.groups.begin(),c.groups.begin()+i,size_t(0));
    if(!c.edits.empty())
        a.edits.assign(c.edits.begin()+a.offset,c.edits.begin()+a.offset+a.count);
    a.times.assign(c.times.begin()+a.offset,c.times.begin()+a.offset+a.count);
    return a;
}
fs::path angle_dir(const fs::path& base,size_t i){return base/("angle-"+std::to_string(i));}
void save(const fs::path& p,const std::string& value){
    std::ofstream out(p,std::ios::binary);out<<value;out.close();require(bool(out));
}
uint32_t completed(const fs::path& root){
    uint32_t n=0;while(n<names.size()&&fs::is_regular_file(root/names[n]/"done"))++n;return n;
}
struct Size{uint32_t w,h;size_t ref;};
Size registered_size(const fs::path& directory,const Config& c){
    Size s{};std::ifstream in(directory/"size.txt");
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
    if(im.empty()||im.type()!=CV_8UC3)return 0.;
    // Scene-linear, Bayer-phase-safe gradient energy on a bounded proxy.
    // No CLAHE or tone-mapped Laplacian heuristic.
    cv::Mat small;
    const double ratio=std::min(1.,1024./std::max(im.rows,im.cols));
    if(ratio<1)cv::resize(im,small,cv::Size(std::max(1,int(im.cols*ratio)),
        std::max(1,int(im.rows*ratio))),0,0,cv::INTER_AREA);
    else small=im;
    static const std::array<float,256> decode=[]{
        std::array<float,256> table{};
        for(int i=0;i<256;++i){
            const double v=i/255.;
            table[size_t(i)]=float(v<=.04045?v/12.92:std::pow((v+.055)/1.055,2.4));
        }
        return table;
    }();
    cv::Mat linear(small.rows,small.cols,CV_32FC3);
    for(int y=0;y<small.rows;++y){
        const auto* src=small.ptr<uint8_t>(y);
        auto* dst=linear.ptr<float>(y);
        for(int x=0;x<small.cols;++x)
            for(int c=0;c<3;++c)dst[size_t(x)*3+c]=decode[src[size_t(x)*3+c]];
    }
    float value=0.f;
    if(hdrer_sharpness_score_v1(linear.ptr<float>(),uint32_t(linear.cols),
        uint32_t(linear.rows),size_t(linear.cols)*3,nullptr,0,0,0,
        uint32_t(linear.cols),uint32_t(linear.rows),&value)!=HDRER_OK)
        return 0.;
    return double(value);
}
#include "bracket_alignment.inc"
#include "hdrer/gyro.h"
namespace {
struct FrameGyro {
    bool usable=false;
    hdrer_gyro_sidecar sidecar{};
    std::vector<hdrer_gyro_sample> samples;
};
FrameGyro load_frame_gyro(const fs::path& path){
    FrameGyro out;
    if(!fs::is_regular_file(path))return out;
    std::error_code ec;
    if(fs::file_size(path,ec)>4u*1024u*1024u||ec)return out;
    hdrer_gyro_sidecar info{};
    hdrer_status st=hdrer_gyro_read_sidecar_v1(path.c_str(),&info,nullptr,0);
    if(st!=HDRER_OK||info.sample_count>100000)return out;
    if(info.sample_count){
        try{out.samples.resize(info.sample_count);}catch(...){return out;}
        st=hdrer_gyro_read_sidecar_v1(path.c_str(),&info,out.samples.data(),out.samples.size());
        if(st!=HDRER_OK||info.samples_written!=info.sample_count)return out;
    }
    out.sidecar=info;
    out.usable=info.available!=0&&info.has_sensor_timestamp!=0&&
        info.samples_written>=2;
    return out;
}
std::string gyro_line(const hdrer_registration_gyro_report& g){
    if(!g.available)return "gyro: unavailable (no verified sidecar trace)";
    std::string s="gyro: ";
    s+=g.applied?"rolling-shutter row unwarp applied":"rolling-shutter row unwarp not applied";
    s+=g.focal_estimated?" (approximate focal from max dimension)":"";
    if(g.prior_verified)s+=", rotation prior verified ("+
        std::to_string(g.prior_discrepancy_px)+" px discrepancy)";
    else if(g.divergent)s+=", status UNVERIFIABLE: gyro prior divergent ("+
        std::to_string(g.prior_discrepancy_px)+" px discrepancy) - ignored, image alignment retained";
    else s+=", rotation prior unverifiable - ignored";
    return s;
}
}
#include "raw_project.inc"
void register_all(const fs::path& root,const fs::path& out,const Config& c,hdrer_project_progress cb,void* ctx){
#ifdef HDRER_WITH_LIBRAW
    if(c.method==2)return register_raw(root,out,c,cb,ctx);
#endif
    note("Scoring bracket sharpness and choosing reference");
    std::vector<hdrer_photo_info> infos(c.count);
    std::vector<FrameGyro> gyros(c.count);
    for(size_t i=0;i<c.count;++i){
        project_info(root,c.offset+i,c.method,infos[i],false);
        gyros[i]=load_frame_gyro(input(root,c.offset+i).concat(".json").string());
    }
    std::vector<double> scores;std::vector<size_t> order(c.count);
    std::iota(order.begin(),order.end(),0);
    for(size_t i=0;i<c.count;++i){auto p=decode(input(root,c.offset+i));scores.push_back(score(pixels(p)));tick(cb,ctx,uint32_t(i+1),uint32_t(c.count*4));}
    std::stable_sort(order.begin(),order.end(),[&](size_t a,size_t b){return scores[a]>scores[b];});
    for(size_t attempt=0;attempt<std::min(size_t(3),c.count);++attempt){
        note(counter("Reference candidate",attempt+1,std::min(size_t(3),c.count)));
        size_t ref=order[attempt];
        auto target=decode(input(root,c.offset+ref));auto b=pixels(target);
        uint32_t w=b.cols,h=b.rows;size_t area=size_t(w)*h;
        bool failed=false;
        for(size_t i=0;i<c.count;++i){
            note(counter("Aligning frame",i+1,c.count));
            auto dir=out/std::to_string(i);fs::create_directory(dir);
            Map color(dir/"bgr.u8",area*3),mask(dir/"mask.u8",area);
            if(i==ref){
                for(uint32_t y=0;y<h;++y)std::memcpy(color.ptr<uint8_t>()+size_t(y)*w*3,b.ptr(int(y)),size_t(w)*3);
                std::memset(mask.data,255,area);
            }else{
                auto src=decode(input(root,c.offset+i));auto a=pixels(src);
                double H[9];hdrer_registration_info info{};
                const auto& si=infos[i];const auto& ri=infos[ref];
                const bool exposure_known=
                    (si.present&HDRER_EXIF_SHUTTER)&&(si.present&HDRER_EXIF_ISO)&&
                    (ri.present&HDRER_EXIF_SHUTTER)&&(ri.present&HDRER_EXIF_ISO)&&
                    si.seconds>0&&si.iso>0&&ri.seconds>0&&ri.iso>0&&
                    std::isfinite(si.seconds)&&std::isfinite(si.iso)&&
                    std::isfinite(ri.seconds)&&std::isfinite(ri.iso);
                hdrer_registration_exposure se{},te{};
                hdrer_registration_gyro_input sg{},tg{};
                const bool use_gyro=gyros[i].usable&&gyros[ref].usable;
                if(use_gyro){
                    sg.sidecar=&gyros[i].sidecar;
                    sg.samples=gyros[i].samples.empty()?nullptr:gyros[i].samples.data();
                    sg.focal_px=0.;
                    tg.sidecar=&gyros[ref].sidecar;
                    tg.samples=gyros[ref].samples.empty()?nullptr:gyros[ref].samples.data();
                    tg.focal_px=0.;
                }
                hdrer_registration_gyro_report greport{};
                hdrer_status reg_status;
                if(exposure_known){
                    se={si.seconds,si.iso};te={ri.seconds,ri.iso};
                    reg_status=hdrer_register_pair_gyro_v1(a.data,a.cols,a.rows,a.step,&se,
                        b.data,w,h,b.step,&te,use_gyro?&sg:nullptr,use_gyro?&tg:nullptr,
                        H,&info,&greport);
                }else{
                    reg_status=hdrer_register_pair_gyro_v1(a.data,a.cols,a.rows,a.step,nullptr,
                        b.data,w,h,b.step,nullptr,use_gyro?&sg:nullptr,use_gyro?&tg:nullptr,
                        H,&info,&greport);
                }
                if(reg_status!=HDRER_OK){failed=true;break;}
                BracketWarp residual;
                cv::Matx33d global(H);
                if(c.best&&!c.direct&&(c.stack_mode<0||c.stack_tuned)&&c.local_strength>0){residual=estimate_bracket_warp(a,b,global);residual.strength=c.local_strength;}
                save(dir/"alignment.txt",registration_line(info)+
                    (exposure_known?"; exposure-normalized":"; status UNVERIFIABLE: missing exposure/ISO metadata (un-normalized fallback)")+
                    "\nlocal: "+residual.status_line()+"\n"+gyro_line(greport)+"\n");
                save(dir/"bracket-local.txt",residual.status_line());
                size_t valid=0;
                for(uint32_t first=0;first<h;first+=32){
                    uint32_t rows=std::min(32u,h-first);size_t offset=size_t(first)*w;
                    if(residual.active())warp_bracket_u8(a,global,residual,w,h,first,rows,color.ptr<uint8_t>()+offset*3,mask.ptr<uint8_t>()+offset);
                    else check(hdrer_warp_rows(a.data,a.cols,a.rows,a.step,w,h,H,first,rows,color.ptr<uint8_t>()+offset*3,mask.ptr<uint8_t>()+offset));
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
void transform_input(const cv::Mat& src,cv::Mat& dst,const hdrer::PhotoEdit& e,
                     Size s,const cv::Mat& rotation,uint32_t y,uint32_t rows,bool mask){
    const bool perspective=e.perspectiveX!=0||e.perspectiveY!=0;
    if(e.lensDistortion!=0||perspective){
        // Remap path: optional keystone homography (output->input) first,
        // then the existing rotation/distortion sampling around the center.
        double hom[9]={1,0,0,0,1,0,0,0,1};
        if(perspective){
            double corners[4][2]{};
            hdrer::perspective_corners(double(s.w),double(s.h),e.perspectiveX,e.perspectiveY,corners);
            const cv::Point2f dst_pts[4]={{0,0},{float(s.w-1),0},{float(s.w-1),float(s.h-1)},{0,float(s.h-1)}};
            const cv::Point2f src_pts[4]={{float(corners[0][0]),float(corners[0][1])},{float(corners[1][0]),float(corners[1][1])},
                                           {float(corners[2][0]),float(corners[2][1])},{float(corners[3][0]),float(corners[3][1])}};
            const cv::Mat H=cv::getPerspectiveTransform(dst_pts,src_pts);
            for(int i=0;i<9;++i)hom[i]=H.at<double>(i/3,i%3);
        }
        const double cx=(s.w-1)*.5,cy=(s.h-1)*.5;
        const double norm=std::max(s.w,s.h)*.5;
        const double rad=e.rotate*std::acos(-1.)/180;
        const double co=std::cos(rad),si=std::sin(rad);
        cv::Mat mx(rows,s.w,CV_32F),my(rows,s.w,CV_32F);
        for(uint32_t j=0;j<rows;++j)for(uint32_t x=0;x<s.w;++x){
            double px=x,py=y+j;
            if(perspective){
                const double zw=hom[6]*px+hom[7]*py+hom[8];
                px=(hom[0]*px+hom[1]*py+hom[2])/zw;
                py=(hom[3]*px+hom[4]*py+hom[5])/zw;
            }
            const double xx=px-cx,yy=py-cy;
            const double rx=co*xx-si*yy,ry=si*xx+co*yy;
            const double factor=1+.25*e.lensDistortion*(rx*rx+ry*ry)/(norm*norm);
            mx.at<float>(j,x)=float(cx+rx*factor);
            my.at<float>(j,x)=float(cy+ry*factor);
        }
        cv::remap(src,dst,mx,my,cv::INTER_LINEAR,cv::BORDER_CONSTANT);
        if(mask) cv::compare(dst,255,dst,cv::CMP_EQ);
    }else if(e.rotate!=0){
        auto T=rotation.clone();
        T.at<double>(1,2)-=y;
        cv::warpAffine(src,dst,T,dst.size(),cv::INTER_LINEAR,
            cv::BORDER_CONSTANT);
        if(mask) cv::compare(dst,255,dst,cv::CMP_EQ);
    }else src.rowRange(y,y+rows).copyTo(dst);
    if(mask && e.cropEnabled){
        for(uint32_t j=0;j<rows;++j){
            auto* data=dst.ptr<uint8_t>(j);
            const double yy=(y+j+.5)/s.h;
            for(uint32_t x=0;x<s.w;++x){
                const double xx=(x+.5)/s.w;
                if(xx<e.cropX || xx>=e.cropX+e.cropWidth ||
                   yy<e.cropY || yy>=e.cropY+e.cropHeight) data[x]=0;
            }
        }
    }
}
// Geometry is an explicit edit of registered observations, not a mutation
// of source files. Rotation preserves canvas dimensions and crop is a validity
// mask, so other bracket frames may still contribute outside this crop.
void apply_registered_geometry(const fs::path& root,const Config& c,
    hdrer_project_progress cb,void* ctx){
    if(c.edits.empty()) return;
    const auto s=registered_size(root,c);
    const size_t area=size_t(s.w)*s.h;
    for(size_t i=0;i<c.count;++i){
        const auto& e=c.edits[i];
        if(!e.cropEnabled && e.rotate==0 && e.lensDistortion==0 && e.perspectiveX==0 && e.perspectiveY==0) continue;
        const auto dir=root/std::to_string(i);
        const auto rotation=cv::getRotationMatrix2D(
            cv::Point2f((s.w-1)*.5f,(s.h-1)*.5f), e.rotate,1.);
        for(const auto& item:std::array<std::pair<const char*,int>,4>{{
            {"bgr.u8",CV_8UC3},{"linear.f32",CV_32FC3},
            {"mask.u8",CV_8U},{"coverage.u8",CV_8U}}}){
            const auto path=dir/item.first;
            if(!fs::exists(path)) continue;
            const bool mask=item.second==CV_8U;
            if(e.rotate==0 && e.lensDistortion==0 && e.perspectiveX==0 && e.perspectiveY==0 && !mask) continue;
            const auto temp=dir/(std::string(item.first)+".geometry");
            const size_t pixel=CV_ELEM_SIZE(item.second);
            {
                Map input(path),output(temp,area*pixel);
                require(input.length==area*pixel);
                cv::Mat src(s.h,s.w,item.second,input.data);
                for(uint32_t y=0;y<s.h;y+=32){
                    const auto rows=std::min(32u,s.h-y);
                    cv::Mat dst(rows,s.w,item.second,
                        output.ptr<uint8_t>()+size_t(y)*s.w*pixel);
                    transform_input(src,dst,e,s,rotation,y,rows,mask);
                    tick(cb,ctx,y+rows,s.h);
                }
                output.sync();
            }
            fs::rename(temp,path);
        }
    }
}
struct Aligned{
    std::vector<std::unique_ptr<Map>> storage;
    std::vector<hdrer_frame> frames;
    Aligned(const fs::path& directory,const Config& c,Size s){
        size_t area=size_t(s.w)*s.h;
        for(size_t i=0;i<c.count;++i){
            auto dir=directory/std::to_string(i);
            auto color=std::make_unique<Map>(dir/"bgr.u8");auto mask=std::make_unique<Map>(dir/"mask.u8");
            require(color->length==area*3&&mask->length==area);
            frames.push_back({color->ptr<uint8_t>(),mask->ptr<uint8_t>(),size_t(s.w)*3,s.w,c.times[i]});
            storage.push_back(std::move(color));storage.push_back(std::move(mask));
        }
    }
};
void calibrate(const fs::path& directory,const fs::path& out,const Config& c,Size s){
    if(c.method==2)return save(out/"linear.txt","RAW scene linear");
    float curve[768];
    if(c.method==1)check(hdrer_response_srgb(nullptr,curve));
    else{
        Aligned a(directory,c,s);std::vector<hdrer_frame> distinct;
        for(auto f:a.frames)if(std::none_of(distinct.begin(),distinct.end(),[&](auto x){return x.seconds==f.seconds;}))distinct.push_back(f);
        check(hdrer_calibrate_response(distinct.data(),distinct.size(),s.w,s.h,curve));
    }
    Map response(out/"response.f32",sizeof(curve));std::memcpy(response.data,curve,sizeof(curve));response.sync();
}
void merge(const fs::path& directory,const fs::path& response_path,const fs::path& out,const Config& c,Size s,hdrer_project_progress cb,void* ctx){
    if(c.method==2)return merge_raw(directory,out,c,s,cb,ctx);
    note("Allocating and merging HDR radiance rows");
    Aligned a(directory,c,s);Map response(response_path);
    require(response.length==768*sizeof(float));size_t area=size_t(s.w)*s.h;
    Map hdr(out/"hdr.f32",area*3*sizeof(float)),mask(out/"mask.u8",area);
    uint64_t motion=0,missing=0,covered=0;
    for(uint32_t first=0;first<s.h;first+=32){
        uint32_t rows=std::min(32u,s.h-first);size_t offset=size_t(first)*s.w;
        note(counter("Merging HDR row",first+1,s.h),true);
        hdrer_merge_stats stats{};
        if(c.direct){
            const auto& f=a.frames.front();
            for(size_t j=offset;j<offset+size_t(rows)*s.w;++j){
                double v[3];
                for(int k=0;k<3;++k){
                    auto code=f.bgr[j*3+k];
                    missing+=code==255;
                    double x=code/255.;
                    v[k]=x<=.04045?x/12.92:std::pow((x+.055)/1.055,2.4);
                }
                if(!c.edits.empty())c.edits.front().develop(v,1.,j%s.w,j/s.w,s.w,s.h,
                    [&](int x,int y,std::array<double,3>& p){
                        const size_t n=size_t(y)*s.w+x;
                        if(!f.mask[n])return false;
                        for(int k=0;k<3;++k){
                            const double z=f.bgr[n*3+k]/255.;
                            p[k]=z<=.04045?z/12.92:std::pow((z+.055)/1.055,2.4);
                        }
                        return true;
                    });
                for(int k=0;k<3;++k)hdr.ptr<float>()[j*3+k]=float(v[k]);
                mask.ptr<uint8_t>()[j]=f.mask[j];
                covered+=f.mask[j]!=0;
            }
        }else check(hdrer::merge_edited(a.frames.data(),a.frames.size(),s.w,s.h,first,rows,response.ptr<float>(),s.ref,.4f*c.motion_tolerance,hdr.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,&stats,c.edits.empty()?nullptr:c.edits.data(),c.best&&c.feather,c.algorithm));
        motion+=stats.motion_pixels;missing+=stats.missing_channels;covered+=stats.covered_pixels;
        tick(cb,ctx,first+rows,s.h);
    }
    save(out/"quality.txt",std::to_string(covered)+"/"+std::to_string(area)+" covered pixels, "+
         std::to_string(missing)+(c.direct?" saturated channels": " missing channels, "+std::to_string(motion)+" motion pixels"));
    note("Flushing merged radiance and coverage");
    hdr.sync();mask.sync();
}
// Stack jobs use explicit inverse sRGB (display-referred, not HDR).
// Convert only one strip per aligned frame; bounded by a 32 MiB float budget.
void merge_stack(const fs::path& directory,const fs::path& out,const Config& c,Size s,hdrer_project_progress cb,void* ctx){
    note("Allocating and stacking linear pixels");
    size_t area=size_t(s.w)*s.h;
    if(c.method==2){
        std::vector<std::unique_ptr<Map>> colors,masks;
        std::vector<hdrer_stack_frame> frames;
        for(size_t i=0;i<c.count;i++){
            auto dir=directory/std::to_string(i);
            colors.emplace_back(new Map(dir/"linear.f32"));
            masks.emplace_back(new Map(dir/"coverage.u8"));
            require(colors.back()->length==area*12&&masks.back()->length==area);
            if(!c.edits.empty() && c.edits[i].active){
                const auto temp=out/("edited-"+std::to_string(i)+".f32");
                auto edited=std::make_unique<Map>(temp,area*12);
                auto* src=colors.back()->ptr<float>();
                for(size_t j=0;j<area;++j){
                    auto* dst=edited->ptr<float>()+j*3;
                    std::copy_n(src+j*3,3,dst);
                    c.edits[i].develop(dst,1.,j%s.w,j/s.w,s.w,s.h,
                        [&](int x,int y,std::array<double,3>& p){
                            const auto n=size_t(y)*s.w+x;
                            if(!masks.back()->ptr<uint8_t>()[n])return false;
                            for(int k=0;k<3;++k)p[k]=src[n*3+k];
                            return true;
                        });
                    for(int k=0;k<3;++k)dst[k]=std::clamp(dst[k],0.f,1.f);
                    if(j%(size_t(s.w)*32)==0)tick(cb,ctx,j/s.w,s.h);
                }
                edited->sync();
                fs::remove(temp);
                colors.back()=std::move(edited);
            }
            frames.push_back({colors.back()->ptr<float>(),masks.back()->ptr<uint8_t>(),size_t(s.w)*3,s.w});
        }
        Map linear(out/"hdr.f32",area*12),mask(out/"mask.u8",area);
        for(uint32_t y=0;y<s.h;y+=32){
            note(counter("Stacking RAW row",y+1,s.h),true);
            auto rows=std::min(32u,s.h-y);size_t offset=size_t(y)*s.w;
            check(hdrer_stack_rows(frames.data(),frames.size(),s.w,s.h,y,rows,s.ref,
                static_cast<hdrer_stack_mode>(c.stack_mode),.025f*c.motion_tolerance,linear.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset));
            tick(cb,ctx,y+rows,s.h);
        }
        note("Flushing stack pixels and coverage");
        linear.sync();mask.sync();return;
    }
    Aligned a(directory,c,s);
    Map linear(out/"hdr.f32",area*3*sizeof(float)),mask(out/"mask.u8",area);
    float lut[256];for(int i=0;i<256;++i){float v=i/255.f;lut[i]=v<=.04045f?v/12.92f:std::pow((v+.055f)/1.055f,2.4f);}
    size_t row_bytes=size_t(s.w)*3*sizeof(float)*c.count;
    uint32_t strip=uint32_t(std::max(size_t(1),std::min(size_t(32),size_t(32*1024*1024)/row_bytes)));
    std::vector<std::vector<float>> storage(c.count);
    std::vector<hdrer_stack_frame> frames(c.count);
    for(uint32_t first=0;first<s.h;first+=strip){
        note(counter("Stacking row",first+1,s.h),true);
        uint32_t rows=std::min(strip,s.h-first);size_t offset=size_t(first)*s.w, n=size_t(rows)*s.w;
        for(size_t i=0;i<c.count;++i){
            auto& buf=storage[i];buf.resize(n*3);
            auto src=a.frames[i].bgr+offset*3;
            for(size_t j=0;j<n*3;++j)buf[j]=lut[src[j]];
            if(!c.edits.empty())for(size_t j=0;j<n;j++){
                auto pixel=buf.data()+3*j;
                c.edits[i].develop(pixel,1.,(offset+j)%s.w,(offset+j)/s.w,s.w,s.h,
                    [&](int x,int y,std::array<double,3>& p){
                        const auto n=size_t(y)*s.w+x;
                        if(!a.frames[i].mask[n])return false;
                        for(int k=0;k<3;++k)p[k]=lut[a.frames[i].bgr[n*3+k]];
                        return true;
                    });
                for(int k=0;k<3;k++)pixel[k]=std::clamp(pixel[k],0.f,1.f);
            }
            frames[i]={buf.data(),a.frames[i].mask+offset,size_t(s.w)*3,s.w};
        }
        check(hdrer_stack_rows(frames.data(),frames.size(),s.w,rows,0,rows,s.ref,
            static_cast<hdrer_stack_mode>(c.stack_mode),.025f*c.motion_tolerance,linear.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset));
        tick(cb,ctx,first+rows,s.h);
    }
    note("Flushing stack pixels and coverage");
    linear.sync();mask.sync();
}
// Stack output is SDR. Encode the linear values to sRGB without HDR tone mapping.
void stack_png(const fs::path& root,const fs::path& out,Size s,bool thumbnail,hdrer_project_progress cb,void* ctx,bool direct=false,float ev=0){
    size_t clipped=0;
    Map linear(root/"merge/hdr.f32"),mask(root/"merge/mask.u8");
    size_t area=size_t(s.w)*s.h;require(linear.length==area*3*sizeof(float)&&mask.length==area);
    {
        Map scratch(out/"scratch.u16",area*3*sizeof(uint16_t));
        for(uint32_t y=0;y<s.h;++y){
            if(y%32==0)note(counter("Converting output row",y+1,s.h),true);
            size_t offset=size_t(y)*s.w;
            for(size_t x=0;x<s.w;++x)for(int ch=0;ch<3;++ch){
                size_t k=(offset+x)*3+ch;float v=linear.ptr<float>()[k];
                require(std::isfinite(v));
                v*=std::exp2(ev);
                if(v<0||v>1){++clipped;v=std::clamp(v,0.f,1.f);}
                float srgb=v<=.0031308f?12.92f*v:1.055f*std::pow(v,1.f/2.4f)-.055f;
                scratch.ptr<uint16_t>()[k]=mask.ptr<uint8_t>()[offset+x]?uint16_t(std::lround(std::clamp(srgb,0.f,1.f)*65535)):0;
            }
            if(y%32==0)tick(cb,ctx,y,s.h);
        }
        cv::Mat im(int(s.h),int(s.w),CV_16UC3,scratch.data);
        note("Encoding full-resolution PNG (native encoder)");
        require(cv::imwrite((out/(thumbnail?"preview.png":direct?"panorama.png":"stack.png")).string(),im));
        if(direct&&!thumbnail){
            // Stamp equirectangular GPano XMP into the panorama PNG.
            const fs::path pano=out/"panorama.png";
            std::ifstream pin(pano,std::ios::binary);require(bool(pin));
            std::vector<uint8_t> pbytes((std::istreambuf_iterator<char>(pin)),std::istreambuf_iterator<char>());
            char xmp[1024];size_t xn=0;
            check(hdrer_gpano_xmp_v1(xmp,sizeof(xmp),&xn,s.w,s.h,s.w,s.h,0,0));
            size_t need=0;
            check(hdrer_png_insert_xmp_v1(pbytes.data(),pbytes.size(),xmp,xn,nullptr,0,&need));
            std::vector<uint8_t> withxmp(need);
            check(hdrer_png_insert_xmp_v1(pbytes.data(),pbytes.size(),xmp,xn,withxmp.data(),withxmp.size(),&need));
            const fs::path tmp=out/"panorama.png.gpano.tmp";
            {std::ofstream o(tmp,std::ios::binary);o.write(reinterpret_cast<const char*>(withxmp.data()),std::streamsize(withxmp.size()));require(bool(o));}
            fs::rename(tmp,pano);
        }
        if(thumbnail){
            double scale=std::min(1.,1280./std::max(s.w,s.h));cv::Mat small,thumb;
            cv::resize(im,small,cv::Size(std::max(1,int(s.w*scale)),std::max(1,int(s.h*scale))),0,0,cv::INTER_AREA);
            small.convertTo(thumb,CV_8UC3,1./257.);
            require(cv::imwrite((out/"thumbnail.png").string(),thumb));
        }
    }
    save(out/"quality.txt",std::to_string(clipped)+" channels clipped to SDR range");
    fs::remove(out/"scratch.u16");
}
// Grouped projects share one response, estimated from angle 1 or explicitly
// chosen inverse sRGB. No independent radiometric normalization is allowed.
struct GroupProgress {
    hdrer_project_progress cb;void* ctx;uint32_t part,total;
};
int group_tick(void* p,uint32_t done,uint32_t total){
    auto& g=*static_cast<GroupProgress*>(p);
    uint32_t local=total?uint32_t(std::min(1000ull,1000ull*done/total)):0;
    return g.cb?g.cb(g.ctx,g.part*1000+local,g.total*1000):0;
}
void register_grouped(const fs::path& root,const fs::path& out,const Config& c,hdrer_project_progress cb,void* ctx){
    for(size_t i=0;i<c.groups.size();++i){
        StatusContext detail(counter("Angle",i+1,c.groups.size())+" · ");
        note("Registering bracket");
        auto dir=angle_dir(out,i);fs::create_directory(dir);
        GroupProgress gp{cb,ctx,uint32_t(i),uint32_t(c.groups.size())};
        register_all(root,dir,angle(c,i),group_tick,&gp);
        apply_registered_geometry(dir,angle(c,i),group_tick,&gp);
    }
}
#include "overlap_quality.inc"
// Pairwise graph cuts on a bounded common-projection proxy. Proxy colors
// are log-compressed only for seam costs, never for final HDR samples.
hdrer::SeamMap optimize_seams(const std::vector<hdrer_panorama_view>& views,
    const std::vector<hdrer_rotational_view>& rv,const hdrer_rotation_canvas& canvas,
    int projection,uint32_t w,uint32_t h,const hdrer_lens_distortion* distortion,hdrer_project_progress cb,void* ctx,
    const hdrer::WarpField* fields=nullptr,bool best=false){
    hdrer::SeamMap seam;
    size_t n=projection>=0?rv.size():views.size();
    const bool periodic=projection>=0&&std::abs(w/canvas.scale-2*std::acos(-1.))<1e-8;
    seam.scale=std::min(1.,(best?640.:384.)/std::max(w,h));
    if(periodic)seam.scale=std::max(1.,std::floor(w*seam.scale))/w;
    seam.width=std::max(1u,uint32_t(std::floor(w*seam.scale)));
    seam.height=std::max(1u,uint32_t(std::floor(h*seam.scale)));
    const uint32_t pw=seam.width,ph=seam.height;
    // Tiny projected dimensions cannot support a meaningful spatial seam.
    if(pw<2||ph<2)return {};
    std::vector<cv::UMat> images,masks;
    std::vector<cv::Mat> originals;
    std::vector<cv::Point> corners(n,cv::Point(0,0));
    for(size_t i=0;i<n;++i){
        note(counter("Preparing seam proxy for angle",i+1,n));
        cv::Mat image(int(ph),int(pw),CV_32FC3),mask(int(ph),int(pw),CV_8U);
        hdrer_panorama_view pv{};
        if(projection<0){
            pv=views[i];
            const double t=(seam.scale-1.)*.5;
            for(int k=0;k<3;++k){pv.transform[k]=seam.scale*views[i].transform[k]+t*views[i].transform[6+k];pv.transform[3+k]=seam.scale*views[i].transform[3+k]+t*views[i].transform[6+k];}
        }
        hdrer::Sampling sampling{fields?fields+i:nullptr,0,0,seam.scale};
        for(uint32_t y=0;y<ph;y+=32){
            uint32_t rows=std::min(32u,ph-y);
            if(projection>=0)check(hdrer::rotational_seamed_rows(&rv[i],1,static_cast<hdrer_projection>(projection),canvas.scale*seam.scale,canvas.theta0,canvas.v0,pw,ph,y,rows,image.ptr<float>(y),mask.ptr<uint8_t>(y),nullptr,distortion?distortion+i:nullptr,&sampling));
            else check(hdrer::planar_seamed_rows(&pv,1,pw,ph,y,rows,image.ptr<float>(y),mask.ptr<uint8_t>(y),nullptr,&sampling));
            tick(cb,ctx,uint32_t(i*ph+y+rows),uint32_t((n+1)*ph));
        }
        for(uint32_t y=0;y<ph;++y){float* row=image.ptr<float>(y);for(uint32_t x=0;x<pw*3;++x)row[x]=float(32.*std::log1p(double(row[x])));}
        mask*=255;
        originals.push_back(mask.clone());
        images.push_back(image.getUMat(cv::ACCESS_READ));masks.push_back(mask.getUMat(cv::ACCESS_RW));
    }
    // Duplicate a narrow longitude halo for graph-cut context at the wrap.
    int wrap=periodic?std::min(32,int(pw)/4):0;
    if(wrap)for(size_t i=0;i<n;++i){cv::Mat a,b;cv::copyMakeBorder(images[i].getMat(cv::ACCESS_READ),a,0,0,wrap,wrap,cv::BORDER_WRAP);cv::copyMakeBorder(masks[i].getMat(cv::ACCESS_READ),b,0,0,wrap,wrap,cv::BORDER_WRAP);images[i]=a.getUMat(cv::ACCESS_READ);masks[i]=b.getUMat(cv::ACCESS_RW);}
    cv::detail::GraphCutSeamFinder finder(cv::detail::GraphCutSeamFinderBase::COST_COLOR_GRAD);
    note("Optimizing graph-cut seams (native solver)");
    finder.find(images,corners,masks);
    note("Building final seam ownership map");
    seam.labels.assign(size_t(pw)*ph,0);
    for(size_t i=0;i<n;++i){auto mask=masks[i].getMat(cv::ACCESS_READ);for(uint32_t y=0;y<ph;++y)for(uint32_t x=0;x<pw;++x){size_t j=size_t(y)*pw+x;if(!seam.labels[j]&&mask.at<uint8_t>(y,x+wrap)&&originals[i].at<uint8_t>(y,x))seam.labels[j]=uint8_t(i+1);}}
    // Never require a proxy label to establish full-resolution coverage.
    // Any uncovered/ambiguous proxy cell falls back to the robust compositor.
    tick(cb,ctx,uint32_t((n+1)*ph),uint32_t((n+1)*ph));
    return seam;
}
// Reconstruct finite-support Laplacian bands in independent halo tiles.
// Rendering coordinates remain at native output resolution.
size_t multiband_strip(const std::vector<hdrer_panorama_view>& views,
    const std::vector<hdrer_rotational_view>& rv,const hdrer_rotation_canvas& canvas,
    int projection,uint32_t w,uint32_t h,uint32_t first,uint32_t rows,
    const hdrer::SeamMap& seam,const hdrer_lens_distortion* distortion,float* output,hdrer_project_progress cb,void* ctx,const hdrer::WarpField* fields=nullptr,bool best=false){
    if(seam.labels.empty())return 0;
    size_t n=projection>=0?rv.size():views.size(),changed=0;
    constexpr uint32_t halo=hdrer::MultibandTile::halo;
    const bool periodic=projection>=0&&std::abs(w/canvas.scale-2*std::acos(-1.))<1e-8&&w>2*halo;
    uint32_t top=first>halo?first-halo:0,bottom=std::min(h,first+rows+halo);
    for(uint32_t left=0;left<w;left+=256){
        note(counter("Multiband row strip",first/32+1,(h+31)/32)+" · "+counter("tile",left/256+1,(w+255)/256),true);
        uint32_t right=std::min(w,left+256);
        int x0=periodic?int(left)-int(halo):int(left>halo?left-halo:0),x1=periodic?int(right)+int(halo):int(std::min(w,right+halo));
        uint32_t tw=uint32_t(x1-x0),th=bottom-top;
        struct WarpedTile{size_t index;cv::Mat color,valid;};
        std::vector<WarpedTile> warped;warped.reserve(n);
        hdrer::TileOverlap overlap(right-left,rows);
        for(size_t i=0;i<n;++i){
            cv::Mat color(int(th),int(tw),CV_32FC3),valid(int(th),int(tw),CV_8U);
            hdrer::Sampling sampling{fields?fields+i:nullptr,double(x0),double(top),1};
            if(projection>=0){
                // Split narrow rings into chunks no wider than one revolution.
                for(uint32_t start=0;start<tw;){sampling.x0=x0+int(start);uint32_t cols=std::min(w,tw-start);cv::Mat cpart(int(th),int(cols),CV_32FC3),mpart(int(th),int(cols),CV_8U);check(hdrer::rotational_seamed_rows(&rv[i],1,static_cast<hdrer_projection>(projection),canvas.scale,canvas.theta0+(x0+int(start))/canvas.scale,canvas.v0+top/canvas.scale,cols,th,0,th,cpart.ptr<float>(),mpart.ptr<uint8_t>(),nullptr,distortion?distortion+i:nullptr,&sampling));cpart.copyTo(color.colRange(start,start+cols));mpart.copyTo(valid.colRange(start,start+cols));start+=cols;}
            }
            else{
                auto pv=views[i];for(int k=0;k<3;++k){pv.transform[k]-=x0*pv.transform[6+k];pv.transform[3+k]-=top*pv.transform[6+k];}
                check(hdrer::planar_seamed_rows(&pv,1,tw,th,0,th,color.ptr<float>(),valid.ptr<uint8_t>(),nullptr,&sampling));
            }
            if(cv::countNonZero(valid)==0)continue;
            overlap.observe(valid.ptr<uint8_t>(first-top)+(int(left)-x0),valid.step);
            warped.push_back({i,std::move(color),std::move(valid)});
        }
        if(!overlap.hasOverlap()){
            // Sole-source central pixels keep the identical baseline pixels.
            // Do not allocate float64 bands or execute Gaussian convolutions.
            tick(cb,ctx,first,h);continue;
        }
        hdrer::MultibandTile bands{cv::Size(int(tw),int(th)),best};
        cv::Mat selection(int(th),int(tw),CV_8U);
        for(const auto& view:warped){
            const auto& valid=view.valid;const auto i=view.index;
            for(uint32_t y=0;y<th;++y)for(uint32_t x=0;x<tw;++x){int global=x0+int(x);if(periodic)global=(global%int(w)+int(w))%int(w);auto label=seam.at(uint32_t(global),y+top);selection.at<uint8_t>(y,x)=valid.at<uint8_t>(y,x)&&(!label||label==i+1);}
            bands.add(view.color,valid,selection);
        }
        bands.prepare();
        for(uint32_t y=0;y<rows;++y)for(uint32_t x=left;x<right;++x){if(bands.reconstruct(int(x)-x0,first+y-top,output+(size_t(y)*w+x)*3))++changed;}
        tick(cb,ctx,first,h);
    }
    return changed;
}
void compose_grouped(const fs::path& root,const fs::path& out,const Config& c,hdrer_project_progress cb,void* ctx){
    size_t n=c.groups.size();
    note("Loading registered angle references");
    std::vector<Size> sizes;std::vector<std::unique_ptr<Map>> ref_storage;
    std::vector<hdrer_panorama_reference> refs;
    for(size_t i=0;i<n;++i){
        auto dir=angle_dir(root/"register",i);auto a=angle(c,i);auto s=registered_size(dir,a);
        sizes.push_back(s);
        auto ref=std::make_unique<Map>(dir/std::to_string(s.ref)/"bgr.u8");
        require(ref->length==size_t(s.w)*s.h*3);
        refs.push_back({ref->ptr<uint8_t>(),s.w,s.h,size_t(s.w)*3});
        ref_storage.push_back(std::move(ref));
    }
    std::vector<double> matrices(n*9);hdrer_panorama_geometry geometry{};
    std::vector<hdrer_rotation_camera> cameras(n);hdrer_rotation_canvas canvas{};double loop=0;
    bool rotational=c.projection>=0;
    std::vector<hdrer_lens_distortion> auto_distortion;
    note(rotational?"Solving camera rotations and panorama bounds":"Matching angle overlaps and solving planar geometry");
    if(rotational&&!c.intrinsics.empty()){
        check(hdrer_rotation_solve_distorted(refs.data(),c.intrinsics.data(),c.distortion.data(),n,cameras.data(),&loop));
        std::vector<double> scales;for(auto& k:cameras)scales.push_back(k.fx);
        std::sort(scales.begin(),scales.end());
        check(hdrer_rotation_bounds_distorted(cameras.data(),c.distortion.data(),n,static_cast<hdrer_projection>(c.projection),scales[n/2],200000000,&canvas));
        save(out/"focal.txt","calibrated-profile\n");
    }else if(rotational){
        double ratio=c.focal_ratio,calibration_residual=0;
        if(ratio==0)check(hdrer_rotation_estimate_focal(refs.data(),n,&ratio,&calibration_residual));
        std::vector<double> focal;for(auto s:sizes)focal.push_back(ratio*s.w);
        std::ostringstream calibration;
        calibration<<std::setprecision(17)<<(c.focal_ratio==0?"auto":"manual")<<" "<<ratio<<" "<<calibration_residual<<"\n";
        save(out/"focal.txt",calibration.str());
        if(c.focal_ratio==0)check(hdrer_rotation_solve_refined(refs.data(),focal.data(),n,cameras.data(),&loop));
        else check(hdrer_rotation_solve(refs.data(),focal.data(),n,cameras.data(),&loop));
        for(size_t i=0;i<n;++i)focal[i]=cameras[i].fx;
        if(c.focal_ratio==0){std::ostringstream refined;refined<<std::setprecision(17)<<cameras[0].fx/sizes[0].w<<"\n";save(out/"focal-refined.txt",refined.str());}
        auto ordered=focal;std::sort(ordered.begin(),ordered.end());
        check(hdrer_rotation_bounds(cameras.data(),n,static_cast<hdrer_projection>(c.projection),ordered[n/2],200000000,&canvas));
    }else check(hdrer_panorama_solve(refs.data(),n,200000000,matrices.data(),&geometry));
    if(rotational&&c.best&&c.intrinsics.empty()&&c.focal_ratio==0){
        note("Estimating shared radial lens correction");
        double radial=0;
        if(hdrer_rotation_estimate_radial(refs.data(),cameras.data(),n,&radial)==HDRER_OK&&radial!=0){
            std::vector<hdrer_lens_distortion> candidate(n,{radial,0,0,0,0});
            auto refined=cameras;hdrer_rotation_canvas bounds{};double error=0;
            if(hdrer_rotation_solve_distorted(refs.data(),cameras.data(),candidate.data(),n,refined.data(),&error)==HDRER_OK&&
               error<=std::max(.008,loop*1.25)&&
               hdrer_rotation_bounds_distorted(refined.data(),candidate.data(),n,static_cast<hdrer_projection>(c.projection),canvas.scale,200000000,&bounds)==HDRER_OK){
                cameras.swap(refined);canvas=bounds;loop=error;
                // The project config stays immutable. Adopt the local model below.
                auto_distortion=std::move(candidate);
            }
        }
        save(out/"radial.txt",auto_distortion.empty()?"Automatic radial correction not supported by matches":"Estimated shared k1 "+std::to_string(radial));
    }
    const auto& lens_distortion=auto_distortion.empty()?c.distortion:auto_distortion;
    if(rotational&&c.level){
        note("Checking horizon and camera-up consistency");
        cv::Vec3d down(0,0,0);
        for(const auto& cam:cameras)down+=cv::Vec3d(cam.rotation[1],cam.rotation[4],cam.rotation[7]);
        double norm=cv::norm(down);
        bool accepted=norm>n*.93;
        if(accepted){
            down/=norm;
            for(const auto& cam:cameras)if(down.dot(cv::Vec3d(cam.rotation[1],cam.rotation[4],cam.rotation[7]))<.87)accepted=false;
        }
        if(accepted){
            cv::Vec3d axis=down.cross(cv::Vec3d(0,1,0));double sine=cv::norm(axis),cosine=down[1];
            if(sine>1e-9&&cosine>0.7){
                cv::Matx33d K(0,-axis[2],axis[1],axis[2],0,-axis[0],-axis[1],axis[0],0);
                cv::Matx33d R=cv::Matx33d::eye()+K+K*K*(1/(1+cosine));
                auto leveled=cameras;
                for(auto& cam:leveled){cv::Matx33d pose=R*cv::Matx33d(cam.rotation);std::copy_n(pose.val,9,cam.rotation);}
                hdrer_rotation_canvas candidate{};
                auto result=lens_distortion.empty()?hdrer_rotation_bounds(leveled.data(),n,static_cast<hdrer_projection>(c.projection),canvas.scale,200000000,&candidate):
                    hdrer_rotation_bounds_distorted(leveled.data(),lens_distortion.data(),n,static_cast<hdrer_projection>(c.projection),canvas.scale,200000000,&candidate);
                if(result==HDRER_OK){cameras.swap(leveled);canvas=candidate;}
                else accepted=false;
            }else if(cosine<=.7)accepted=false;
        }
        save(out/"level.txt",accepted?"Camera-up-relative horizon leveling":"Leveling skipped: inconsistent camera up directions or invalid canvas");
    }
    ref_storage.clear();refs.clear();
    tick(cb,ctx,1000,uint32_t((n+2)*1000));
    std::vector<std::unique_ptr<Map>> stores;std::vector<hdrer_panorama_view> views;std::vector<hdrer_rotational_view> rotational_views;
    for(size_t i=0;i<n;++i){
        StatusContext detail(counter("Angle",i+1,n)+" · ");
        note(c.composite?"Compositing bracket (full resolution)":"Merging bracket (full resolution)");
        auto dir=angle_dir(out,i);fs::create_directory(dir);
        GroupProgress gp{cb,ctx,uint32_t(i+1),uint32_t(n+2)};
        auto s=sizes[i];
        auto a=angle(c,i);
        if(c.composite)merge_stack(angle_dir(root/"register",i),dir,a,s,group_tick,&gp);
        else merge(angle_dir(root/"register",i),root/"calibrate/response.f32",dir,a,s,group_tick,&gp);
        if(!c.angle_gains.empty())apply_angle_gain(dir,c.angle_gains[i]);
        auto hdr=std::make_unique<Map>(dir/"hdr.f32",0,c.balance),mask=std::make_unique<Map>(dir/"mask.u8");
        size_t area=size_t(s.w)*s.h;
        require(hdr->length==area*3*sizeof(float)&&mask->length==area);
        hdrer_panorama_view view{hdr->ptr<float>(),mask->ptr<uint8_t>(),s.w,s.h,size_t(s.w)*3,s.w,{}};
        if(rotational){
            const auto& cam=cameras[i];
            hdrer_rotational_view rv{hdr->ptr<float>(),mask->ptr<uint8_t>(),s.w,s.h,size_t(s.w)*3,s.w,cam.fx,cam.fy,cam.cx,cam.cy,{}};
            std::copy_n(cam.rotation,9,rv.rotation);rotational_views.push_back(rv);
        }else{
            std::copy_n(matrices.data()+9*i,9,view.transform);views.push_back(view);
        }
        stores.push_back(std::move(hdr));stores.push_back(std::move(mask));
    }
    uint32_t w=rotational?canvas.width:geometry.width,h=rotational?canvas.height:geometry.height;size_t area=size_t(w)*h,covered=0;
    // Estimate from shared-scale projected radiance; never normalize each
    // view independently. Skip mesh on 360-degree wrap to preserve closure.
    std::vector<hdrer::WarpField> fields(n);
    if(c.best){
        double scale=std::min(1.,640./std::max(w,h));
        std::vector<ProjectedProxy> proxies;
        auto distortion=lens_distortion.empty()?nullptr:lens_distortion.data();
        for(size_t i=0;i<n;++i){
            note(counter("Projecting overlap proxy",i+1,n));
            proxies.push_back(project_proxy(views,rotational_views,canvas,c.projection,w,h,scale,i,distortion));
            tick(cb,ctx,uint32_t((n+1)*1000),uint32_t((n+2)*1000));
        }
        if(c.balance){
            note("Estimating exposure and color agreement across overlaps");
            auto gains=overlap_gains(proxies);std::ostringstream report;
            for(size_t i=0;i<n;++i){
                note(counter("Applying overlap color gains to angle",i+1,n));
                report<<i<<" BGR gain "<<gains[i][0]<<" "<<gains[i][1]<<" "<<gains[i][2]<<"\n";
                auto& mapped=*stores[2*i];
                for(size_t j=0;j<mapped.length/sizeof(float);++j){
                    double v=mapped.ptr<float>()[j]*gains[i][j%3];
                    require(std::isfinite(v)&&v<=std::numeric_limits<float>::max());
                    mapped.ptr<float>()[j]=float(v);
                }
            }
            save(out/"balance.txt",report.str());
        }
        bool periodic=rotational&&std::abs(w/canvas.scale-2*std::acos(-1.))<1e-8;
        std::ostringstream report;
        if(!periodic)for(size_t i=1;i<n;++i){
            note(counter("Estimating local overlap mesh for angle",i+1,n));
            size_t anchor=n;int largest=0;
            for(size_t j=0;j<i;++j)if(fields[j].nodes.empty()){
                cv::Mat overlap;cv::bitwise_and(proxies[j].mask,proxies[i].mask,overlap);
                int count=cv::countNonZero(overlap);if(count>largest){largest=count;anchor=j;}
            }
            if(anchor<n)fields[i]=overlap_mesh(proxies[anchor],proxies[i],scale);
            report<<i<<" controls "<<std::count_if(fields[i].nodes.begin(),fields[i].nodes.end(),[](auto v){return v[0]!=0||v[1]!=0;})<<" row model "<<fields[i].row_model<<"\n";
        }
        if(periodic)report<<"Mesh skipped for closed 360-degree canvas\n";
        save(out/"mesh.txt",report.str());
    }
    hdrer::Sampling sampling{c.best?fields.data():nullptr,0,0,1};
    note("Allocating "+std::to_string(w)+" x "+std::to_string(h)+" panorama buffers ("+std::to_string((area*13+1048575)/1048576)+" MiB)");
    Map hdr(out/"hdr.f32",area*3*sizeof(float)),mask(out/"mask.u8",area);
    GroupProgress gp{cb,ctx,uint32_t(n+1),uint32_t(n+2)};
    // Split the final stage progress between proxy seams and rendering.
    GroupProgress seam_progress{cb,ctx,uint32_t(n+1),uint32_t(n+2)};
    note("Building graph-cut seam proxies");
    auto seam=optimize_seams(views,rotational_views,canvas,c.projection,w,h,lens_distortion.empty()?nullptr:lens_distortion.data(),
        [](void* context,uint32_t done,uint32_t total)->int{auto* p=static_cast<GroupProgress*>(context);return group_tick(p,done,total*4);},&seam_progress,c.best?fields.data():nullptr,c.best);
    if(!seam.labels.empty()){
        note("Saving seam map");
        save(out/"seam.txt",std::to_string(seam.width)+" "+std::to_string(seam.height)+" graph-cut-color-gradient\n");
        Map labels(out/"seam.u8",seam.labels.size());std::copy(seam.labels.begin(),seam.labels.end(),labels.ptr<uint8_t>());labels.sync();
    }
    size_t multiband_pixels=0;
    note("Rendering full-resolution panorama: "+std::to_string(w)+" x "+std::to_string(h));
    for(uint32_t first=0;first<h;first+=32){
        note(counter("Warping panorama rows",first+1,h),true);
        uint32_t rows=std::min(32u,h-first);size_t offset=size_t(first)*w;
        if(rotational)check(hdrer::rotational_seamed_rows(rotational_views.data(),n,static_cast<hdrer_projection>(c.projection),canvas.scale,canvas.theta0,canvas.v0,w,h,first,rows,hdr.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,&seam,lens_distortion.empty()?nullptr:lens_distortion.data(),&sampling));
        else check(hdrer::planar_seamed_rows(views.data(),n,w,h,first,rows,hdr.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,&seam,&sampling));
        multiband_pixels+=multiband_strip(views,rotational_views,canvas,c.projection,w,h,first,rows,seam,lens_distortion.empty()?nullptr:lens_distortion.data(),hdr.ptr<float>()+offset*3,[](void* context,uint32_t done,uint32_t total)->int{return group_tick(context,total+3*done,4*total);},&gp,c.best?fields.data():nullptr,c.best);
        for(size_t j=0;j<size_t(rows)*w;++j)covered+=mask.ptr<uint8_t>()[offset+j]!=0;
        tick(group_tick,&gp,h+3*(first+rows),4*h);
    }
    note("Flushing full-resolution panorama buffers to storage");
    require(covered>0);hdr.sync();mask.sync();
    std::ostringstream report;
    if(rotational){
        report<<std::setprecision(17)<<"HDRER_ROTATION "<<c.projection<<" "<<w<<" "<<h<<" "<<canvas.scale<<" "<<canvas.theta0<<" "<<canvas.v0<<" "<<loop<<" "<<double(covered)/area<<"\n";
        for(const auto& cam:cameras){report<<cam.width<<" "<<cam.height<<" "<<cam.fx<<" "<<cam.fy<<" "<<cam.cx<<" "<<cam.cy<<" ";for(double v:cam.rotation)report<<v<<" ";report<<"\n";}
    }else{
    report<<std::setprecision(17)<<geometry.width<<" "<<geometry.height<<" "<<geometry.anchor<<" "<<geometry.verified_edges<<" "<<geometry.max_loop_error_px<<" "<<double(covered)/area<<"\n";
    for(size_t i=0;i<n;++i){for(size_t j=0;j<9;++j)report<<matrices[i*9+j]<<" ";report<<"\n";}
    }
    save(out/"multiband.txt","undecimated-laplacian 4 bands 16 halo "+std::to_string(multiband_pixels)+" reconstructed pixels\n");
    save(out/"geometry.txt",report.str());
    save(out/"size.txt",std::to_string(w)+" "+std::to_string(h)+" "+std::to_string(geometry.anchor));
    note("Cleaning intermediate angle buffers and saving geometry");
    // Retain only the composed master buffers and geometry report.
    views.clear();rotational_views.clear();stores.clear();
    for(size_t i=0;i<n;++i){
        if(c.method==2&&!c.composite){
            auto dir=angle_dir(out,i);
            fs::rename(dir/"raw-stats.txt",out/("raw-stats-"+std::to_string(i)+".txt"));
            fs::rename(dir/"clipped.u8",out/("clipped-"+std::to_string(i)+".u8"));
            if(fs::exists(dir/"motion.txt"))fs::rename(dir/"motion.txt",out/("motion-"+std::to_string(i)+".txt"));
        }
        if(c.method!=2&&!c.composite)fs::rename(angle_dir(out,i)/"quality.txt",out/("quality-"+std::to_string(i)+".txt"));
        fs::remove_all(angle_dir(out,i));
    }
}
size_t write_bytes(void* f,const uint8_t* p,size_t n){return std::fwrite(p,1,n,static_cast<FILE*>(f));}
void master(const fs::path& root,const fs::path& out,Size s,hdrer_project_progress cb,void* ctx){
    Map hdr(root/"merge/hdr.f32");require(hdr.length==size_t(s.w)*s.h*3*sizeof(float));
    // Choose one deterministic power-of-two exposure scale from the actual
    // per-pixel maxima so values outside the RGBE exponent range are encoded
    // with an explicit EXPOSURE header rather than hard-failing or clipping.
    int min_exp=0,max_exp=0;bool any=false;
    const float* values=hdr.ptr<float>();
    for(size_t i=0;i<size_t(s.w)*s.h;++i){
        float m=std::max({values[i*3],values[i*3+1],values[i*3+2]});
        if(!(m>0.f))continue;
        int e=0;std::frexp(m,&e);
        if(!any){min_exp=max_exp=e;any=true;}
        else{min_exp=std::min(min_exp,e);max_exp=std::max(max_exp,e);}
    }
    int shift=0;
    if(any){
        if(max_exp>127)shift=max_exp-127;
        else if(min_exp<-127)shift=min_exp+127;
        require((max_exp-shift)<=127&&(min_exp-shift)>=-127);
    }
    const double rgb_scale=std::ldexp(1.0,shift);
    hdrer_rgbe_metadata metadata{};
    metadata.exposure=rgb_scale;
    metadata.has_primaries=1;
    const auto prim=hdrer::display::spaces[0];
    metadata.primaries[0]=float(prim.rx);metadata.primaries[1]=float(prim.ry);
    metadata.primaries[2]=float(prim.gx);metadata.primaries[3]=float(prim.gy);
    metadata.primaries[4]=float(prim.bx);metadata.primaries[5]=float(prim.by);
    metadata.primaries[6]=float(prim.wx);metadata.primaries[7]=float(prim.wy);
    metadata.has_white_point=1;
    metadata.white_point[0]=float(prim.wx);metadata.white_point[1]=float(prim.wy);
    hdrer_rgbe_encode_report report{};
    std::unique_ptr<FILE,decltype(&std::fclose)> f(std::fopen((out/"panorama.hdr").c_str(),"wb"),std::fclose);require(bool(f));
    hdrer_rgbe_writer* handle=nullptr;
    check(hdrer_rgbe_writer_open_v2(write_bytes,f.get(),s.w,s.h,&metadata,rgb_scale,&report,&handle));
    require(report.scaled==(shift!=0?1:0));
    std::unique_ptr<hdrer_rgbe_writer,decltype(&hdrer_rgbe_writer_close)> writer(handle,hdrer_rgbe_writer_close);
    for(uint32_t y=0;y<s.h;++y){
        if(y%32==0)note(counter("Writing HDR row",y+1,s.h),true);
        check(hdrer_rgbe_write_row(writer.get(),hdr.ptr<float>()+size_t(y)*s.w*3,size_t(s.w)*3));
        if(y%32==0)tick(cb,ctx,y,s.h);
    }
    note("Flushing Radiance HDR master to storage");
    check(hdrer_rgbe_writer_finish(writer.get()));require(std::fflush(f.get())==0&&fsync(fileno(f.get()))==0);
    require(std::fclose(f.release())==0);
}
#include "quality_export.inc"
#include "display_project.inc"
void developed_preview(const fs::path& root,const fs::path& out,Size s,bool hdr,
    const Development& d,hdrer_project_progress cb,void* ctx){
    Map data(root/"merge/hdr.f32"),mask(root/"merge/mask.u8");
    const size_t area=size_t(s.w)*s.h;
    require(data.length==area*12&&mask.length==area);
    note("Preparing saved development settings");
    DisplayRender render(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,hdr,d.tone,0,0,d.ev,nullptr,nullptr,d);
    {
        Map mapped(out/"scratch.u16",area*6);
        for(uint32_t y=0;y<s.h;++y){
            if(y%32==0){
                note(counter("Developing preview row",y+1,s.h),true);
                tick(cb,ctx,y,s.h);
            }
            for(uint32_t x=0;x<s.w;++x){
                const auto rgb=render.pixel(x,y);
                const size_t i=(size_t(y)*s.w+x)*3;
                for(int ch=0;ch<3;++ch)mapped.ptr<uint16_t>()[i+ch]=uint16_t(std::lround(hdrer::display::clamp(rgb[2-ch])*65535));
            }
        }
        cv::Mat im(int(s.h),int(s.w),CV_16UC3,mapped.data);
        note("Encoding developed 16-bit PNG");
        require(cv::imwrite((out/"preview.png").string(),im));
        const double scale=std::min(1.,1280./std::max(s.w,s.h));
        cv::Mat small,thumbnail;
        cv::resize(im,small,cv::Size(std::max(1,int(s.w*scale)),std::max(1,int(s.h*scale))),0,0,cv::INTER_AREA);
        small.convertTo(thumbnail,CV_8UC3,1./257.);
        require(cv::imwrite((out/"thumbnail.png").string(),thumbnail));
    }
    fs::remove(out/"scratch.u16");
    fs::copy_file(root/"develop.v1",out/"development.snapshot");
}
void preview(const fs::path& root,const fs::path& out,Size s,float ev,hdrer_project_progress cb,void* ctx){
    Map hdr(root/"merge/hdr.f32"),mask(root/"merge/mask.u8");
    size_t area=size_t(s.w)*s.h;require(hdr.length==area*3*sizeof(float)&&mask.length==area);
    note("Measuring scene exposure for tone mapping");
    float key;check(hdrer_exposure_key(hdr.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,size_t(s.w)*3,s.w,&key));
    {
        Map mapped(out/"scratch.u16",area*3*sizeof(uint16_t));
        for(uint32_t first=0;first<s.h;first+=32){
            uint32_t rows=std::min(32u,s.h-first);size_t offset=size_t(first)*s.w;
            note(counter("Tone mapping row",first+1,s.h),true);
            check(hdrer_tone_u16(hdr.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,size_t(rows)*s.w,key,ev,mapped.ptr<uint16_t>()+offset*3));
            tick(cb,ctx,first+rows,s.h);
        }
        cv::Mat im(int(s.h),int(s.w),CV_16UC3,mapped.data);
        note("Encoding 16-bit full-resolution preview PNG");
        require(cv::imwrite((out/"preview.png").string(),im));
        // A bounded display derivative for phones, never a substitute for
        // the full-resolution 16-bit export or scene-linear master.
        double scale=std::min(1.,1280./std::max(s.w,s.h));
        cv::Mat thumbnail,small;
        cv::resize(im,small,cv::Size(std::max(1,int(s.w*scale)),std::max(1,int(s.h*scale))),0,0,cv::INTER_AREA);
        small.convertTo(thumbnail,CV_8UC3,1./257.);
        note("Encoding display thumbnail");
        require(cv::imwrite((out/"thumbnail.png").string(),thumbnail));
    }
    fs::remove(out/"scratch.u16");
}
}
static thread_local std::string create_error;
extern "C" const char* hdrer_project_create_error_v1(){return create_error.c_str();}
static void validate_create_exposure(const std::vector<hdrer_photo_info>& info,const char* const* paths){
    for(size_t i=0;i<info.size();++i){
        float t=0; if(hdrer_photo_exposure_schedule(&info[i],1,&t)!=HDRER_OK)
            throw Failure("Frame "+std::to_string(i+1)+" ("+fs::path(paths[i]).filename().string()+"): missing or invalid exposure metadata");
        if(i){hdrer_photo_info pair[]={info[0],info[i]};float times[2];
            if(hdrer_photo_exposure_schedule(pair,2,times)!=HDRER_OK)
                throw Failure("Frame "+std::to_string(i+1)+" ("+fs::path(paths[i]).filename().string()+"): exposure metadata incompatible with frame 1");}
    }
}
// Only callers with immutable app-owned data may request sharing. Hard links
// survive sandbox relocation and deletion of another directory entry.
static void share_or_copy(const fs::path& from,const fs::path& to){
    require(fs::is_regular_file(fs::symlink_status(from)));
    std::error_code ec;
    fs::create_hard_link(from,to,ec);
    if(!ec)return;
    if(ec!=std::errc::cross_device_link && ec!=std::errc::operation_not_supported &&
       ec!=std::errc::operation_not_permitted && ec!=std::errc::permission_denied &&
       ec!=std::errc::function_not_supported && ec!=std::errc::too_many_links)
        throw fs::filesystem_error("Cannot share immutable file",from,to,ec);
    require(fs::copy_file(from,to));
}
static void freeze_input(const fs::path& from,const fs::path& root,size_t i,bool shared){
    if(!shared){require(fs::copy_file(from,input(root,i)));return;}
    // RenderPlan copies imports into unique sources-* directories. Do not
    // hard-link external picker paths or user-editable files.
    require(root.parent_path().filename().string().rfind(".creating-",0)==0);
    const auto workspace=fs::canonical(root.parent_path().parent_path());
    const auto source=fs::canonical(from);
    const auto relative=source.lexically_relative(workspace);
    require(!relative.empty() && relative.begin()->string().rfind("sources-",0)==0 &&
            std::distance(relative.begin(),relative.end())==3 &&
            fs::is_regular_file(fs::symlink_status(from)));
    share_or_copy(source,input(root,i));
}
extern "C" hdrer_status hdrer_storage_clone_v1(const char* from,const char* to){
    if(!from||!to)return HDRER_INVALID_ARGUMENT;
    try{share_or_copy(from,to);return HDRER_OK;}
    catch(...){return HDRER_INVALID_ARGUMENT;}
}
static hdrer_status create_grouped(const char* root,const char* const* paths,size_t count,const uint32_t* groups,size_t group_count,int method,int projection,double focal_ratio,const hdrer_rotation_camera* intrinsics=nullptr,const hdrer_lens_distortion* distortion=nullptr,bool shared=false){
    create_error.clear();
    if(!root||!paths||!groups||!group_count||group_count>16||count<2||count>64||(method<0||method>6))return HDRER_INVALID_ARGUMENT;
    const bool direct=method==3||method==4, composite=method>=5;
    if(composite&&group_count<2)return HDRER_INVALID_ARGUMENT;
    if(projection!=-1&&(group_count<2||(projection!=0&&projection!=1)||!std::isfinite(focal_ratio)||(focal_ratio!=0&&(focal_ratio<.15||focal_ratio>10))))return HDRER_INVALID_ARGUMENT;
    size_t sum=0;
    for(size_t i=0;i<group_count;++i){if((direct?groups[i]!=1:groups[i]<2)||groups[i]>16)return HDRER_INVALID_ARGUMENT;sum+=groups[i];}
    if(sum!=count)return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);if(!fs::create_directory(r))return HDRER_INVALID_ARGUMENT;
        try{
            fs::create_directory(r/"input");std::vector<hdrer_photo_info> info(count);std::vector<float> times(count);
            for(size_t i=0;i<count;++i){
                require(paths[i]&&fs::is_regular_file(paths[i]));
                require(fs::file_size(paths[i])<=256u*1024u*1024u);
                freeze_input(paths[i],r,i,shared);
                // Preserve an optional per-frame gyro sidecar next to the
                // original capture (same stem, .json) inside the immutable
                // project inputs for M2 alignment. Originals untouched.
                {
                    fs::path sidecar=fs::path(paths[i]);
                    sidecar.replace_extension(".json");
                    std::error_code ec;
                    if(sidecar!=fs::path(paths[i])&&fs::is_regular_file(sidecar,ec)&&
                       !ec&&fs::file_size(sidecar,ec)<=4u*1024u*1024u&&!ec){
                        fs::path dst=r/"input"/(std::to_string(i)+".json");
                        require(!fs::exists(dst));
                        fs::copy_file(sidecar,dst);
                    }
                }
                try{project_info(r,i,composite?method-4:direct?method-2:method,info[i]);}catch(const std::exception& e){throw Failure("Frame "+std::to_string(i+1)+" ("+fs::path(paths[i]).filename().string()+"): "+e.what());}
                // JPEG/PNG decoding normalizes EXIF orientation.
            }
            if(intrinsics){
                size_t offset=0;
                for(size_t g=0;g<group_count;++g){
                    const auto& k=intrinsics[g];const auto& d=distortion[g];
                    require(k.width&&k.height&&k.fx>0&&k.fy>0);
                    for(double v:{k.fx,k.fy,k.cx,k.cy})require(std::isfinite(v));
                    for(double v:{d.k1,d.k2,d.p1,d.p2,d.k3})require(std::isfinite(v)&&std::abs(v)<=3);
                    for(size_t j=0;j<groups[g];++j)require(info[offset+j].width==k.width&&info[offset+j].height==k.height);
                    offset+=groups[g];
                }
            }
            if(method!=3){
                auto status=hdrer_photo_exposure_schedule(info.data(),count,times.data());
                if(method==5&&status!=HDRER_OK){
                    std::fill(times.begin(),times.end(),1.f);
                    save(r/"display-unit-weights.txt","No measured compatible exposure schedule; display-only composite.\n");
                }else if(status!=HDRER_OK){validate_create_exposure(info,paths);throw Failure("Incompatible exposure schedule");}
            }
            if(direct){
                if(method==4)require(*std::min_element(times.begin(),times.end())==*std::max_element(times.begin(),times.end()));
                else std::fill(times.begin(),times.end(),1.f);
            }
            size_t start=0;
            for(size_t i=0;i<group_count;++i){
                auto begin=times.begin()+start,end=begin+groups[i];
                if(!direct&&!composite&&*std::min_element(begin,end)==*std::max_element(begin,end))throw Failure("Angle "+std::to_string(i+1)+": HDR requires different shutter times");start+=groups[i];
            }
            std::ofstream out(r/"project.txt");out<<(intrinsics?"HDRER5 ":projection>=0?"HDRER4 ":group_count==1?"HDRER1 ":"HDRER2 ")<<count<<" "<<method<<" "<<std::setprecision(9);
            for(auto t:times)out<<t<<" ";
            if(group_count>1){out<<group_count<<" ";for(size_t i=0;i<group_count;++i)out<<groups[i]<<" ";}
            if(projection>=0)out<<projection<<" "<<std::setprecision(17)<<focal_ratio;
            if(intrinsics)for(size_t g=0;g<group_count;++g){const auto& k=intrinsics[g];const auto& d=distortion[g];out<<" "<<k.width<<" "<<k.height<<" "<<k.fx<<" "<<k.fy<<" "<<k.cx<<" "<<k.cy<<" "<<d.k1<<" "<<d.k2<<" "<<d.p1<<" "<<d.p2<<" "<<d.k3;}
            out.close();require(bool(out));
            return HDRER_OK;
        }catch(...){fs::remove_all(r);throw;}
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(const std::exception& e){create_error=e.what();return HDRER_INVALID_ARGUMENT;}
    catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_status hdrer_project_create_grouped(const char* root,const char* const* paths,size_t count,const uint32_t* groups,size_t group_count,int method){
    return create_grouped(root,paths,count,groups,group_count,method,-1,0);
}
extern "C" hdrer_status hdrer_project_create_rotational(const char* root,const char* const* paths,size_t count,const uint32_t* groups,size_t group_count,int method,int projection,double focal_ratio){
    if(projection!=0&&projection!=1)return HDRER_INVALID_ARGUMENT;
    return create_grouped(root,paths,count,groups,group_count,method,projection,focal_ratio);
}
extern "C" hdrer_status hdrer_project_create_calibrated(const char* root,const char* const* paths,size_t count,const uint32_t* groups,size_t group_count,int method,int projection,const hdrer_rotation_camera* k,const hdrer_lens_distortion* d){
    if(!k||!d||(projection!=0&&projection!=1))return HDRER_INVALID_ARGUMENT;
    return create_grouped(root,paths,count,groups,group_count,method,projection,0,k,d);
}
extern "C" hdrer_status hdrer_project_create(const char* root,const char* const* paths,size_t count,int method){
    if(count>16)return HDRER_INVALID_ARGUMENT;
    uint32_t group=uint32_t(count);
    return hdrer_project_create_grouped(root,paths,count,&group,1,method);
}
static hdrer_status create_stack(const char* root,const char* const* paths,size_t count,int mode,bool shared){
    create_error.clear();
    int method=1;
    if(mode>=10&&mode<=18){method=2;mode-=10;}
    if(!root||!paths||count<2||count>16||mode<0||mode>8)return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);if(!fs::create_directory(r))return HDRER_INVALID_ARGUMENT;
        try{
            fs::create_directory(r/"input");std::vector<hdrer_photo_info> info(count);std::vector<float> times(count);
            for(size_t i=0;i<count;++i){
                require(paths[i]&&fs::is_regular_file(paths[i])&&fs::file_size(paths[i])<=256u*1024u*1024u);
                freeze_input(paths[i],r,i,shared);
                try{project_info(r,i,method,info[i]);}catch(const std::exception& e){throw Failure("Frame "+std::to_string(i+1)+" ("+fs::path(paths[i]).filename().string()+"): "+e.what());}
                // JPEG/PNG decoding normalizes EXIF orientation.
                require(info[i].width==info[0].width&&info[i].height==info[0].height);
            }
            // Display composites do not infer exposure or normalize radiance.
            // RAW development still requires measured metadata and a common profile.
            if(method==2||mode<=2){if(hdrer_photo_exposure_schedule(info.data(),count,times.data())!=HDRER_OK){validate_create_exposure(info,paths);throw Failure("Incompatible exposure schedule");}}
            else std::fill(times.begin(),times.end(),1.f); // unused by display blending
            if(mode<=2)for(auto t:times)require(t==times[0]);
            std::ofstream out(r/"project.txt");out<<"HDRER3 "<<count<<" "<<method<<" "<<std::setprecision(9);
            for(auto t:times)out<<t<<" ";
            out<<mode;out.close();require(bool(out));return HDRER_OK;
        }catch(...){fs::remove_all(r);throw;}
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(const std::exception& e){create_error=e.what();return HDRER_INVALID_ARGUMENT;}
    catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_status hdrer_project_create_stack(const char* root,const char* const* paths,size_t count,int mode){
    return create_stack(root,paths,count,mode,false);
}
extern "C" hdrer_status hdrer_project_create_shared_v1(const char* root,const char* const* paths,size_t count,const uint32_t* groups,size_t group_count,int method,int projection,double focal_ratio,int stack,const hdrer_rotation_camera* k,const hdrer_lens_distortion* d){
    create_error.clear();
    if(stack<-1||stack>8)return HDRER_INVALID_ARGUMENT;
    if(stack>=0){
        if(group_count!=1||!groups||groups[0]!=count||(method<0||method>2))return HDRER_INVALID_ARGUMENT;
        return create_stack(root,paths,count,method==2?stack+10:stack,true);
    }
    if((k==nullptr)!=(d==nullptr)||(k&&projection<0))return HDRER_INVALID_ARGUMENT;
    return create_grouped(root,paths,count,groups,group_count,method,projection,focal_ratio,k,d,true);
}
extern "C" hdrer_status hdrer_project_completed(const char* root,uint32_t* value){
    if(!root||!value)return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);auto c=config(r);Lock lock(r);
        verify_raw_inputs(r,c);
        *value=completed(r);return HDRER_OK;
    }
    catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_cancel_token* hdrer_cancel_token_create(void){
    try{return new hdrer_cancel_token;}catch(...){return nullptr;}
}
extern "C" void hdrer_cancel_token_cancel(hdrer_cancel_token* token){
    if(token)token->cancelled.store(1,std::memory_order_release);
}
extern "C" int hdrer_cancel_token_cancelled(const hdrer_cancel_token* token){
    return token?token->cancelled.load(std::memory_order_acquire):0;
}
extern "C" void hdrer_cancel_token_destroy(hdrer_cancel_token* token){delete token;}
extern "C" hdrer_status hdrer_project_run(const char* root,uint32_t stage,hdrer_project_progress cb,void* ctx){
    return hdrer_project_run_v2(root,stage,cb,ctx,nullptr);
}
extern "C" hdrer_status hdrer_project_run_v2(const char* root,uint32_t stage,hdrer_project_progress cb,void* ctx,hdrer_cancel_token* token){
    if(!root||stage>=names.size())return HDRER_INVALID_ARGUMENT;
    if(token&&hdrer_cancel_token_cancelled(token))return HDRER_CANCELLED;
    struct CancelScope{
        const hdrer_cancel_token* previous;
        explicit CancelScope(const hdrer_cancel_token* t):previous(current_cancel_token){current_cancel_token=t;}
        ~CancelScope(){current_cancel_token=previous;}
    } cancel_scope(token);
    int telemetry_status=int(HDRER_NUMERIC_ERROR);
    StageTelemetry telemetry(fs::path(root),stage,&telemetry_status);
    try{
        fs::path r(root);auto c=config(r);Lock lock(r);
        require(completed(r)==stage);
        StatusReporter reporter(r,stage);StatusScope status_scope(reporter);
        note("Preparing checkpoint and verifying storage");
        fs::path tmp=r/(std::string("pending-")+names[stage]),dest=r/names[stage];
        require(!fs::exists(dest));fs::remove_all(tmp);fs::create_directory(tmp);
        try{
            tick(cb,ctx,0,1);
            note("Verifying original image inputs");
            verify_raw_inputs(r,c);
            bool grouped=c.groups.size()>1;
            auto registration=r/"register";
            if(stage==0){
                note("Registering source brackets and aligning frames");
                if(grouped)register_grouped(r,tmp,c,cb,ctx);
                else {register_all(r,tmp,c,cb,ctx);apply_registered_geometry(tmp,c,cb,ctx);}
            }else if(stage==1){
                note("Calibrating shared exposure response");
                auto a=angle(c,0);auto dir=grouped?angle_dir(registration,0):registration;
                calibrate(dir,tmp,a,registered_size(dir,a));
            }else if(stage==2){
                note("Merging registered exposures at native resolution");
                if(c.stack_mode>=0)merge_stack(registration,tmp,c,registered_size(registration,c),cb,ctx);
                else if(grouped)compose_grouped(r,tmp,c,cb,ctx);
                else merge(registration,r/"calibrate/response.f32",tmp,c,registered_size(registration,c),cb,ctx);
                if(!grouped&&!c.angle_gains.empty())apply_angle_gain(tmp,c.angle_gains.front());
            }else{
                note(stage==3?"Writing full-resolution master":"Generating display preview");
                auto s=registered_size(grouped?r/"merge":registration,c);
                if(stage==4&&fs::exists(r/"develop.v1"))
                    developed_preview(r,tmp,s,c.stack_mode<0&&!c.direct&&!c.composite,read_development(r,c.preview_ev),cb,ctx);
                else if(c.stack_mode>=0||c.direct||c.composite)stack_png(r,tmp,s,stage==4,cb,ctx,c.direct||c.composite,c.preview_ev);
                else{
                    if(stage==3)master(r,tmp,s,cb,ctx);
                    if(stage==4)preview(r,tmp,s,c.preview_ev,cb,ctx);
                }
            }
            note("Committing validated checkpoint to storage");
            tick(cb,ctx,1,1);save(tmp/"done","HDRER1");fs::rename(tmp,dest);
            note("Checkpoint committed");
        }catch(...){fs::remove_all(tmp);throw;}
        telemetry_status=int(HDRER_OK);
        return HDRER_OK;
    }catch(const Failure& e){
        if(token&&hdrer_cancel_token_cancelled(token)){telemetry_status=int(HDRER_CANCELLED);return HDRER_CANCELLED;}
        if(std::string(e.what())=="Cancelled"){telemetry_status=int(HDRER_CANCELLED);return HDRER_CANCELLED;}
        return HDRER_NUMERIC_ERROR;
    }
    catch(const std::bad_alloc&){telemetry_status=int(HDRER_OUT_OF_MEMORY);return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_storage_usage_v1(const char* root,uint64_t* bytes){
    if(!root||!bytes)return HDRER_INVALID_ARGUMENT;
    try{
        const fs::path r(root);
        std::map<std::pair<uint64_t,uint64_t>,std::pair<int,uint64_t>> files;
        for(const auto& entry:fs::recursive_directory_iterator(r)){
            struct stat st{};
            if(lstat(entry.path().c_str(),&st)!=0)throw Failure("Storage scan failed");
            if(!S_ISREG(st.st_mode))continue;
            const auto rel=entry.path().lexically_relative(r);
            auto it=rel.begin();
            const auto first=it->string();
            int category=4; // final results, metadata and miscellaneous files
            if(first.rfind("sources-",0)==0)category=1;
            else{
                if(first.rfind("project-",0)==0&&++it==rel.end())continue;
                const auto component=it->string();
                if(component=="input")category=2;
                else if(component=="register"||component=="calibrate"||
                        component=="pending-register"||component=="pending-calibrate")category=3;
            }
            const auto key=std::make_pair(uint64_t(st.st_dev),uint64_t(st.st_ino));
            const auto allocation=uint64_t(st.st_blocks)*512;
            auto found=files.find(key);
            if(found==files.end())files.emplace(key,std::make_pair(category,allocation));
            else found->second.first=std::min(found->second.first,category);
        }
        std::fill_n(bytes,5,uint64_t(0));bytes[0]=fs::space(r).available;
        for(const auto& file:files)bytes[file.second.first]+=file.second.second;
        return HDRER_OK;
    }catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_status hdrer_project_compact_v1(const char* root){
    if(!root)return HDRER_INVALID_ARGUMENT;
    try{
        const fs::path r(root);Lock lock(r);const auto c=config(r);
        require(completed(r)==5);
        verify_raw_inputs(r,c);
        for(size_t i=0;i<c.count;++i)require(fs::is_regular_file(input(r,i)));
        const auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        const auto pixels=uint64_t(s.w)*s.h;
        require(fs::file_size(r/"merge/hdr.f32")==pixels*12 &&
                fs::file_size(r/"merge/mask.u8")==pixels);
        const auto master=c.stack_mode>=0?"stack.png":c.direct||c.composite?"panorama.png":"panorama.hdr";
        require(fs::file_size(r/"master"/master)>0 && fs::file_size(r/"preview/preview.png")>0);
        // Commit the marker first. If interrupted, any subsequent reset that
        // needs alignment restarts from zero rather than using missing files.
        const auto reg=r/"register";
        save(reg/"compacted.tmp","HDRER1");
        fs::rename(reg/"compacted.tmp",reg/"compacted");
        for(size_t g=0;g<c.groups.size();++g){
            const auto dir=c.groups.size()>1?angle_dir(reg,g):reg;
            for(size_t i=0;i<c.groups[g];++i)
                for(const char* name:{"linear.f32","bgr.u8","mask.u8","coverage.u8"})
                    fs::remove(dir/std::to_string(i)/name);
        }
        return HDRER_OK;
    }catch(...){return HDRER_INVALID_ARGUMENT;}
}
extern "C" hdrer_status hdrer_project_reset(const char* root,uint32_t stage){
    if(!root||stage>=names.size())return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);config(r);Lock lock(r);
        if(stage<=2&&fs::exists(r/"register/compacted"))stage=0;
        for(size_t i=names.size();i>stage;--i){
            fs::remove_all(r/names[i-1]);fs::remove_all(r/(std::string("pending-")+names[i-1]));
        }
        return HDRER_OK;
    }catch(...){return HDRER_INVALID_ARGUMENT;}
}

extern "C" hdrer_status hdrer_project_export_v1(const char* root,const char* path,int format,int crop){
    if(!root||!path||format<0||format>1||crop<0||crop>1)return HDRER_INVALID_ARGUMENT;
    bool created=false;
    try{
        fs::path r(root),dest(path);Lock lock(r);auto c=config(r);
        require(completed(r)>=3&&!fs::exists(dest));
        auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
        size_t area=size_t(s.w)*s.h;require(data.length==area*12&&mask.length==area);
        Crop region=crop?covered_rectangle(mask.ptr<uint8_t>(),s.w,s.h):Crop{0,0,s.w,s.h};
        // Reserve the name exclusively. On failure remove only our output.
        int fd=open(dest.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0);created=true;close(fd);
        std::ofstream out(dest,std::ios::binary|std::ios::trunc);require(bool(out));
        if(format==0)write_exr(out,data.ptr<float>(),mask.ptr<uint8_t>(),s.w,region);
        else write_tiff(out,data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,region,c.stack_mode<0&&!c.direct&&!c.composite,c.preview_ev);
        out.close();require(bool(out));return HDRER_OK;
    }catch(const std::bad_alloc&){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_OUT_OF_MEMORY;}
    catch(...){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_project_view_v1(const char* root,const char* path,float ev){
    if(!root||!path||!std::isfinite(ev)||std::abs(ev)>8)return HDRER_INVALID_ARGUMENT;
    bool created=false;
    try{
        fs::path r(root),dest(path);Lock lock(r);auto c=config(r);
        require(completed(r)==5);
        auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
        size_t area=size_t(s.w)*s.h;require(data.length==area*12&&mask.length==area);
        int fd=open(dest.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0);created=true;close(fd);
        auto scratch=dest; scratch += ".scratch";
        try {
            Map mapped(scratch,area*6);
            float key=1;
            bool hdr=c.stack_mode<0&&!c.direct&&!c.composite;
            if(hdr)check(hdrer_exposure_key(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,size_t(s.w)*3,s.w,&key));
            for(size_t offset=0;offset<area;){
                size_t n=std::min(size_t(65536),area-offset);
                if(hdr)check(hdrer_tone_u16(data.ptr<float>()+offset*3,mask.ptr<uint8_t>()+offset,n,key,ev+c.preview_ev,mapped.ptr<uint16_t>()+offset*3));
                else for(size_t i=offset;i<offset+n;++i)for(int ch=0;ch<3;++ch){
                    float v=data.ptr<float>()[i*3+ch];require(std::isfinite(v));
                    v=std::clamp(v*std::exp2(ev+c.preview_ev),0.f,1.f);
                    float enc=v<=.0031308f?12.92f*v:1.055f*std::pow(v,1.f/2.4f)-.055f;
                    mapped.ptr<uint16_t>()[i*3+ch]=mask.ptr<uint8_t>()[i]?uint16_t(std::lround(std::clamp(enc,0.f,1.f)*65535)):0;
                }
                offset+=n;
            }
            require(cv::imwrite(dest.string(),cv::Mat(int(s.h),int(s.w),CV_16UC3,mapped.data)));
        }catch(...){std::error_code ec;fs::remove(scratch,ec);throw;}
        fs::remove(scratch);return HDRER_OK;
    }catch(...){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_NUMERIC_ERROR;}
}

static hdrer_status view_proof(const char* root,const char* path,float ev,
    int tone,int channel,int overlay,const char* lut,uint32_t max_edge,hdrer_view_stats* stats){
    if(!root||!path||!stats||!std::isfinite(ev)||std::abs(ev)>8||tone<0||tone>7||channel<0||channel>3||overlay<0||overlay>2||(max_edge!=0&&(max_edge<256||max_edge>2048)))return HDRER_INVALID_ARGUMENT;
    bool created=false;
    try{
        fs::path r(root),dest(path);Lock lock(r);auto c=config(r);
        require(completed(r)>=3);
        auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
        size_t area=size_t(s.w)*s.h;require(data.length==area*12&&mask.length==area);
        const uint32_t source_w=s.w,source_h=s.h;
        auto proxy=hdrer::proof_proxy(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,max_edge);
        const float* radiance=data.ptr<float>();
        const uint8_t* coverage=mask.ptr<uint8_t>();
        if(proxy.width){
            s.w=proxy.width;s.h=proxy.height;area=size_t(s.w)*s.h;
            radiance=proxy.pixels.data();coverage=proxy.coverage.data();
        }
        const auto d=read_development(r,c.preview_ev);
        DisplayRender render(radiance,coverage,s.w,s.h,
            c.stack_mode<0&&!c.direct&&!c.composite,tone,0,0,ev+d.ev,lut,nullptr,d);
        hdrer_view_stats report{};report.width=source_w;report.height=source_h;
        int fd=open(dest.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0);created=true;close(fd);
        auto scratch=dest;scratch+=".scratch";
        require(!fs::exists(scratch));
        try{
            Map mapped(scratch,area*3);
            auto* output=mapped.ptr<uint8_t>();
            for(uint32_t y=0;y<s.h;++y)for(uint32_t x=0;x<s.w;++x){
                size_t i=size_t(y)*s.w+x;auto v=render.pixel(x,y);
                if(coverage[i]){
                    ++report.covered;bool high=*std::max_element(v.begin(),v.end())>=.999,
                          low=*std::max_element(v.begin(),v.end())<=.001;
                    report.highlights+=high;report.shadows+=low;
                    ++report.histogram[unsigned(std::lround(255*hdrer::display::clamp(hdrer::display::luma(v))))];
                    if(channel)v.fill(v[channel-1]);
                    if(overlay==1){if(high)v={1,0,0};else if(low)v={0,.5,1};}
                    if(overlay==2&&x+1<s.w&&y+1<s.h&&coverage[i+1]&&coverage[i+s.w]){
                        auto l=[&](size_t j){return hdrer::display::luma(render.at(j))*render.scale;};
                        double a=l(i),b=l(i+1),d=l(i+s.w);
                        if((std::abs(a-b)+std::abs(a-d))/(.15+std::abs(a))>.3)v={.1,1,.2};
                    }
                }
                for(int k=0;k<3;++k)output[i*3+k]=uint8_t(std::lround(255*hdrer::display::clamp(v[2-k])));
            }
            require(cv::imwrite(dest.string(),cv::Mat(int(s.h),int(s.w),CV_8UC3,mapped.data)));
        }catch(...){std::error_code ec;fs::remove(scratch,ec);throw;}
        fs::remove(scratch);*stats=report;return HDRER_OK;
    }catch(const std::bad_alloc&){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_OUT_OF_MEMORY;}
    catch(...){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_project_view_v2(const char* root,const char* path,float ev,
    int tone,int channel,int overlay,const char* lut,hdrer_view_stats* stats){
    return view_proof(root,path,ev,tone,channel,overlay,lut,0,stats);
}
extern "C" hdrer_status hdrer_project_view_v3(const char* root,const char* path,float ev,
    int tone,int channel,int overlay,const char* lut,uint32_t max_edge,hdrer_view_stats* stats){
    return view_proof(root,path,ev,tone,channel,overlay,lut,max_edge,stats);
}
// Pack a bounded scene-linear texture once per interactive viewer. The
// shader handles EV/tone changes without PNG encoding or an isolate call.
extern "C" hdrer_status hdrer_project_gpu_proof_v1(const char* root,const char* path,uint32_t edge){
    if(!root||!path||edge<256||edge>1024)return HDRER_INVALID_ARGUMENT;
    bool created=false;
    try{
        fs::path r(root),dest(path);Lock lock(r);auto c=config(r);
        require(completed(r)>=3);
        auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
        const size_t area=size_t(s.w)*s.h;require(data.length==area*12&&mask.length==area);
        auto proxy=hdrer::proof_proxy(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,edge);
        const float* radiance=data.ptr<float>();const uint8_t* coverage=mask.ptr<uint8_t>();
        if(proxy.width){s.w=proxy.width;s.h=proxy.height; radiance=proxy.pixels.data();coverage=proxy.coverage.data();}
        const bool hdr=c.stack_mode<0&&!c.direct&&!c.composite;
        const auto d=read_development(r,c.preview_ev);
        float key=1;
        if(hdr)check(hdrer_exposure_key(radiance,coverage,s.w,s.h,size_t(s.w)*3,s.w,&key));
        const double scale=std::exp2(double(d.ev))*(hdr?(.18/.82)/key:1.);
        require(std::isfinite(scale)&&scale>0);
        int fd=open(dest.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0);created=true;close(fd);
        std::ofstream out(dest,std::ios::binary);require(bool(out));
        Bytes header{'H','G','P','1'};le(header,s.w,4);le(header,s.h,4);le(header,hdr?1:0,4);emit(out,header);
        Bytes row(size_t(s.w)*8);
        for(uint32_t y=0;y<s.h;++y){
            for(uint32_t x=0;x<s.w;++x){
                const size_t i=size_t(y)*s.w+x,j=size_t(x)*8;
                for(int k=0;k<3;++k){
                    const double v=coverage[i]?double(radiance[i*3+2-k])*scale:0.;
                    require(std::isfinite(v));
                    const auto code=hdrer::proof_log16(v);
                    row[j+k]=uint8_t(code>>8);row[j+4+k]=uint8_t(code);
                }
                row[j+3]=row[j+7]=coverage[i]?255:0;
            }
            emit(out,row);
        }
        out.close();require(bool(out));return HDRER_OK;
    }catch(const std::bad_alloc&){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_OUT_OF_MEMORY;}
    catch(...){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_project_export_v2(const char* root,const char* path,int format,int crop,
    int space,int transfer,int tone,float ev,const char* lut,const char* icc){
    if(!root||!path||format<0||format>3||crop<0||crop>1||space<0||space>5||transfer<0||transfer>5||tone<0||tone>7||!std::isfinite(ev)||std::abs(ev)>8)return HDRER_INVALID_ARGUMENT;
    if((format==0||format==2)&&(transfer!=5||(lut&&*lut)||(icc&&*icc)||ev!=0))return HDRER_INVALID_ARGUMENT;
    if(format==3&&((lut&&*lut)||(icc&&*icc)))return HDRER_INVALID_ARGUMENT;
    if(format==1&&(transfer==3||transfer==4)&&(space!=4||(icc&&*icc)))return HDRER_INVALID_ARGUMENT;
    bool created=false;
    try{
        fs::path r(root),dest(path);Lock lock(r);auto c=config(r);require(completed(r)>=3);
        auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
        size_t area=size_t(s.w)*s.h;require(data.length==area*12&&mask.length==area);
        Crop region=crop?covered_rectangle(mask.ptr<uint8_t>(),s.w,s.h):Crop{0,0,s.w,s.h};
        int fd=open(dest.c_str(),O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0);created=true;close(fd);
        std::ofstream out(dest,std::ios::binary|std::ios::trunc);require(bool(out));
        if(format==0||format==2)write_exr(out,data.ptr<float>(),mask.ptr<uint8_t>(),s.w,region,space,format==2);
        else if(format==3){
            // Ultra HDR: display-rendered SDR JPEG base (project development)
            // plus a 4x-downsampled gain map from the linear master, joined
            // into one MPF file. The linear master is never modified.
            const auto d=read_development(r,c.preview_ev);
            DisplayRender render(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,c.stack_mode<0&&!c.direct&&!c.composite,tone,space,transfer,ev+d.ev,nullptr,nullptr,d);
            const auto conv=hdrer::display::conversion(0,space);
            const uint32_t gw=(region.w+3)/4,gh=(region.h+3)/4;
            std::vector<uint8_t> gainmap(size_t(gw)*gh,0);
            cv::Mat sdr_bgr(int(region.h),int(region.w),CV_8UC3);
            const float* master=data.ptr<float>();
            const uint8_t* coverage=mask.ptr<uint8_t>();
            for(uint32_t by=0;by<region.h;){
                uint32_t chunk=std::min<uint32_t>(256,region.h-by);
                if(by+chunk<region.h)chunk=(chunk+3)&~3u;
                std::vector<float> mb(size_t(region.w)*chunk*3),sb(size_t(region.w)*chunk*3);
                std::vector<uint8_t> kb(size_t(region.w)*chunk,0);
                for(uint32_t y=0;y<chunk;++y)for(uint32_t x=0;x<region.w;++x){
                    const uint32_t px=region.x+x,py=region.y+y;
                    const size_t idx=size_t(py)*s.w+px;
                    const auto enc=render.pixel(px,py);
                    auto* dst=sdr_bgr.ptr<uint8_t>(int(y))+size_t(x)*3;
                    for(int c=0;c<3;++c)dst[c]=cv::saturate_cast<uint8_t>(hdrer::display::clamp(enc[2-c])*255.);
                    hdrer::display::RGB mr{master[idx*3+2],master[idx*3+1],master[idx*3]};
                    if(space!=0)mr=hdrer::display::mul(conv,mr);
                    const size_t o=(size_t(y)*region.w+x)*3;
                    mb[o]=float(mr[2]);mb[o+1]=float(mr[1]);mb[o+2]=float(mr[0]);
                    for(int c=0;c<3;++c){
                        double lin=hdrer::display::decode(enc[c],transfer);
                        if(transfer==4)lin*=10.;
                        sb[o+2-c]=float(lin);
                    }
                    kb[size_t(y)*region.w+x]=coverage[idx];
                }
                std::vector<uint8_t> band(size_t(gw)*((chunk+3)/4),0);
                uint32_t gbw=0,gbh=0;hdrer_gainmap_report grep{};
                check(hdrer_ultra_hdr_gainmap_v1(mb.data(),size_t(region.w)*3,sb.data(),size_t(region.w)*3,
                    kb.data(),region.w,region.w,chunk,4.0,4,band.data(),&gbw,&gbh,&grep));
                require(gbw==gw);
                std::memcpy(gainmap.data()+size_t(by/4)*gw,band.data(),size_t(gbw)*gbh);
                by+=chunk;
            }
            std::vector<uint8_t> sdr_jpeg,gain_jpeg;
            require(cv::imencode(".jpg",sdr_bgr,sdr_jpeg,{cv::IMWRITE_JPEG_QUALITY,95}));
            cv::Mat gain_mat(int(gh),int(gw),CV_8UC1,gainmap.data());
            require(cv::imencode(".jpg",gain_mat,gain_jpeg,{cv::IMWRITE_JPEG_QUALITY,95}));
            size_t need=0;
            check(hdrer_ultra_hdr_assemble_v1(sdr_jpeg.data(),sdr_jpeg.size(),gain_jpeg.data(),gain_jpeg.size(),4.0,4,nullptr,0,&need));
            std::vector<uint8_t> assembled(need);
            check(hdrer_ultra_hdr_assemble_v1(sdr_jpeg.data(),sdr_jpeg.size(),gain_jpeg.data(),gain_jpeg.size(),4.0,4,assembled.data(),assembled.size(),&need));
            out.write(reinterpret_cast<const char*>(assembled.data()),std::streamsize(assembled.size()));require(bool(out));
        }
        else{
            const auto d=read_development(r,c.preview_ev);
            DisplayRender render(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,c.stack_mode<0&&!c.direct&&!c.composite,tone,space,transfer,ev+d.ev,lut,icc,d);
            write_color_tiff(out,render,region,space,transfer);
        }
        out.close();require(bool(out));return HDRER_OK;
    }catch(const std::bad_alloc&){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_OUT_OF_MEMORY;}
    catch(...){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_project_inspect_v1(const char* root,uint32_t x,uint32_t y,float* bgr,uint8_t* valid){
    if(!root||!bgr||!valid)return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);Lock lock(r);auto c=config(r);require(completed(r)>=3);
        auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
        require(x<s.w&&y<s.h);Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
        size_t area=size_t(s.w)*s.h;require(data.length==area*12&&mask.length==area);
        size_t i=size_t(y)*s.w+x;*valid=mask.ptr<uint8_t>()[i];
        for(int k=0;k<3;++k)bgr[k]=*valid?data.ptr<float>()[i*3+k]:0;
        return HDRER_OK;
    }catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_project_source_info_v1(const char* root,uint32_t index,hdrer_photo_info* info){
    if(!root||!info)return HDRER_INVALID_ARGUMENT;
    try{
        fs::path r(root);Lock lock(r);auto c=config(r);require(index<c.count);
        *info=hdrer_photo_info{};project_info(r,index,c.method,*info,false);return HDRER_OK;
    }catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_raw_preview_v1(const char* path,const char* dest){
    if(!path||!dest)return HDRER_INVALID_ARGUMENT;
#ifdef HDRER_WITH_LIBRAW
    try{
        require(!fs::exists(dest));
        LibRaw raw;
        require(raw.open_file(path)==LIBRAW_SUCCESS);
        auto& d=raw.imgdata;
        require(uint64_t(d.sizes.width)*d.sizes.height<=64000000);
        // The explicitly reserved app-cache suffix requests a small display
        // derivative, without changing the full-resolution inspection API.
        const std::string output(dest),suffix=".hdrer-thumb.jpg";
        const bool thumb=output.size()>=suffix.size()&&output.compare(output.size()-suffix.size(),suffix.size(),suffix)==0;
        d.params.output_bps=8;d.params.output_color=1;d.params.use_camera_wb=1;
        d.params.half_size=thumb?1:0;d.params.user_qual=thumb?0:3;d.params.no_auto_bright=1;
        require(raw.unpack()==LIBRAW_SUCCESS&&raw.dcraw_process()==LIBRAW_SUCCESS);
        int error=0;
        std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)>
            im(raw.dcraw_make_mem_image(&error),LibRaw::dcraw_clear_mem);
        require(!error&&im&&im->type==LIBRAW_IMAGE_BITMAP&&im->colors==3&&im->bits==8);
        require(im->width&&im->height&&uint64_t(im->width)*im->height<=64000000);
        cv::Mat rgb(im->height,im->width,CV_8UC3,im->data),small,bgr;
        if(thumb&&std::max(rgb.cols,rgb.rows)>320){
            const double scale=320./std::max(rgb.cols,rgb.rows);
            cv::resize(rgb,small,cv::Size(std::max(1,int(rgb.cols*scale)),std::max(1,int(rgb.rows*scale))),0,0,cv::INTER_AREA);
        }
        cv::cvtColor(small.empty()?rgb:small,bgr,cv::COLOR_RGB2BGR);
        require(cv::imwrite(dest,bgr));return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
#else
    return HDRER_INVALID_ARGUMENT;
#endif
}

// Non-destructive editor: render an unsaved recipe without changing the
// workspace, preview checkpoint, or the input used for registration.
static cv::Mat editor_source(const char* source,int kind,int edge){
    cv::Mat image;
    if(kind==1){
        image=cv::imread(source,cv::IMREAD_ANYDEPTH|cv::IMREAD_COLOR);
        require(!image.empty()&&(image.type()==CV_8UC3||image.type()==CV_16UC3));
    }else{
#ifdef HDRER_WITH_LIBRAW
        auto raw=std::make_unique<LibRaw>();
        require(raw->open_file(source)==LIBRAW_SUCCESS);
        auto& d=raw->imgdata;
        require(uint64_t(d.sizes.width)*d.sizes.height<=64000000);
        d.params.output_bps=16;d.params.output_color=1;d.params.use_camera_wb=1;
        d.params.no_auto_bright=1;d.params.half_size=edge?1:0;
        d.params.gamm[0]=1;d.params.gamm[1]=1;
        require(raw->unpack()==LIBRAW_SUCCESS&&raw->dcraw_process()==LIBRAW_SUCCESS);
        int error=0;
        std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)>
            im(raw->dcraw_make_mem_image(&error),LibRaw::dcraw_clear_mem);
        require(!error&&im&&im->type==LIBRAW_IMAGE_BITMAP&&im->colors==3&&im->bits==16);
        raw.reset();
        cv::cvtColor(cv::Mat(im->height,im->width,CV_16UC3,im->data),image,cv::COLOR_RGB2BGR);
#else
        throw Failure("RAW decoder unavailable");
#endif
    }
    require(!image.empty()&&image.total()<=64000000);
    if(edge&&std::max(image.cols,image.rows)>edge){
        const double scale=double(edge)/std::max(image.cols,image.rows);
        cv::Mat small;
        cv::resize(image,small,cv::Size(std::max(1,int(image.cols*scale)),std::max(1,int(image.rows*scale))),0,0,cv::INTER_AREA);
        return small;
    }
    return image;
}

extern "C" hdrer_status hdrer_editor_v1(const char* source,const char* path,const char* recipe,
    int kind,int edge,int channel){
    if(!source||!path||!recipe||kind<0||kind>2||channel<0||channel>28||
       (edge&&(edge<256||edge>2048))||(!edge&&(!kind||channel)))return HDRER_INVALID_ARGUMENT;
    bool created=false;
    try{
        const fs::path dest(path);
        require(dest.extension()==".png");
        std::istringstream in(recipe);
        hdrer::PhotoEdit edit;
        Development d;
        const bool inputRecipe=kind&&std::strncmp(recipe,"input ",6)==0;
        if(inputRecipe){
            in.ignore(6);require(edit.read(in));in>>std::ws;require(in.eof());
        }else d=parse_development(in);
        if(channel>=4){
            auto& grade=inputRecipe?edit.grade:d.grade;
            grade.sampleOnly=channel==28;
            if(!grade.sampleOnly){
                grade.matte=channel>=16;
                grade.overlay=channel-(grade.matte?16:4);
                require(size_t(grade.overlay)<grade.masks.size());
            }
            channel=0;
        }
        const int fd=open(path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        require(fd>=0);created=true;close(fd);
        auto render=[&](const float* data,const uint8_t* mask,int w,int h,bool hdr){
            DisplayRender proof(data,mask,w,h,hdr,d.tone,0,0,d.ev,nullptr,nullptr,d);
            cv::Mat img(h,w,CV_16UC3);
            for(int y=0;y<h;++y){
                auto* row=img.ptr<uint16_t>(y);
                for(int x=0;x<w;++x){
                    auto rgb=inputRecipe?hdrer::display::RGB{}:proof.pixel(x,y);
                    if(inputRecipe&&mask[size_t(y)*w+x]){
                        const auto* src=data+(size_t(y)*w+x)*3;
                        double p[]={src[0],src[1],src[2]};
                        edit.develop(p,1.,x,y,w,h,[&](int a,int b,std::array<double,3>& n){
                            const size_t j=size_t(b)*w+a;
                            if(!mask[j])return false;
                            std::copy_n(data+j*3,3,n.begin());return true;
                        });
                        rgb={p[2],p[1],p[0]};
                        rgb=hdrer::display::gamut(rgb,hdrer::display::luma(rgb));
                        for(auto& v:rgb)v=hdrer::display::encode(v,0);
                    }
                    if(channel)rgb.fill(rgb[channel-1]);
                    for(int k=0;k<3;++k)row[3*x+k]=uint16_t(std::lround(65535*hdrer::display::clamp(rgb[2-k])));
                }
            }
            require(cv::imwrite(path,img,{cv::IMWRITE_PNG_COMPRESSION,1}));
        };
        if(kind==0){
            fs::path r(source);Lock lock(r);auto c=config(r);require(completed(r)>=3);
            auto s=registered_size(c.groups.size()>1?r/"merge":r/"register",c);
            Map data(r/"merge/hdr.f32"),mask(r/"merge/mask.u8");
            const size_t n=size_t(s.w)*s.h;require(data.length==n*12&&mask.length==n);
            auto p=hdrer::proof_proxy(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,edge);
            const bool hdr=c.stack_mode<0&&!c.direct&&!c.composite;
            if(p.width)render(p.pixels.data(),p.coverage.data(),p.width,p.height,hdr);
            else render(data.ptr<float>(),mask.ptr<uint8_t>(),s.w,s.h,hdr);
        }else{
            auto input=editor_source(source,kind,edge);
            const int w=input.cols,h=input.rows;const size_t n=input.total();
            const bool u8=input.type()==CV_8UC3;
            // Unlink the scratch mapping immediately. It is reclaimed even
            // if the editor is closed during a full-resolution export.
            const auto scratch=dest.string()+".linear";
            Map linear(scratch,n*12);require(fs::remove(scratch));
            auto* pixels=linear.ptr<float>();
            std::vector<uint8_t> coverage(n,255);
            const bool geometry=edit.rotate||edit.lensDistortion||edit.cropEnabled||edit.perspectiveX||edit.perspectiveY;
            const Size size{uint32_t(w),uint32_t(h),0};
            const auto rotation=cv::getRotationMatrix2D(cv::Point2f((w-1)*.5f,(h-1)*.5f),edit.rotate,1.);
            cv::Mat valid,strip;
            if(geometry)valid=cv::Mat(h,w,CV_8U,cv::Scalar(255));
            for(int y=0;y<h;++y){
                if(geometry&&y%32==0){
                    const int rows=std::min(32,h-y);
                    strip.create(rows,w,input.type());
                    cv::Mat m(rows,w,CV_8U,coverage.data()+size_t(y)*w);
                    transform_input(input,strip,edit,size,rotation,y,rows,false);
                    transform_input(valid,m,edit,size,rotation,y,rows,true);
                }
                const auto* row=geometry?strip.ptr(y%32):input.ptr(y);
                for(int j=0;j<3*w;++j){
                    double v=u8?row[j]/255.:reinterpret_cast<const uint16_t*>(row)[j]/65535.;
                    pixels[size_t(y)*w*3+j]=float(kind==2?v:hdrer::display::decode(v,0));
                }
            }
            input.release();valid.release();strip.release();
            // Heal/clone spots (offset sampling from the same editor image):
            // each spot copies source-circle pixels to the destination
            // circle. Source values are snapshotted per spot first.
            {
                const hdrer::Grade& hg=inputRecipe?edit.grade:d.grade;
                for(const auto& spot:hg.heal){
                    const double dcx=spot[0]*w,dcy=spot[1]*h;
                    const double radius=spot[2]*std::min(w,h);
                    const double offx=(spot[3]-spot[0])*w,offy=(spot[4]-spot[1])*h;
                    const int x0=std::max(0,int(std::floor(dcx-radius))),x1=std::min(w-1,int(std::ceil(dcx+radius)));
                    const int y0=std::max(0,int(std::floor(dcy-radius))),y1=std::min(h-1,int(std::ceil(dcy+radius)));
                    std::vector<float> pending;
                    std::vector<size_t> targets;
                    for(int yy=y0;yy<=y1;++yy)for(int xx=x0;xx<=x1;++xx){
                        const double ddx=xx+.5-dcx,ddy=yy+.5-dcy;
                        if(ddx*ddx+ddy*ddy>radius*radius)continue;
                        const int sx=int(std::floor(xx+.5+offx)),sy=int(std::floor(yy+.5+offy));
                        if(sx<0||sy<0||sx>=w||sy>=h)continue;
                        const size_t src=(size_t(sy)*w+sx)*3;
                        pending.insert(pending.end(),{pixels[src],pixels[src+1],pixels[src+2]});
                        targets.push_back((size_t(yy)*w+xx)*3);
                    }
                    for(size_t i=0;i<targets.size();++i)
                        for(int c=0;c<3;++c)pixels[targets[i]+c]=pending[i*3+c];
                }
            }
            render(pixels,coverage.data(),w,h,false);
        }
        return HDRER_OK;
    }catch(const std::bad_alloc&){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_OUT_OF_MEMORY;}
    catch(...){if(created){std::error_code ec;fs::remove(path,ec);}return HDRER_NUMERIC_ERROR;}
}
