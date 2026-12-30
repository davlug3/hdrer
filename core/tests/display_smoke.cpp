#include "hdrer/core.h"
#include "hdrer/codec.h"
#include "../src/display_color.h"
#include "../src/grade.h"
#include "../src/icc_matrix.h"
#include "../src/proof_proxy.h"
#include "../src/gpu_proof.h"
#include "../src/tile_overlap.h"
#include <memory>
#include <cstring>
#include <iostream>
#include <filesystem>
#include <chrono>
#include <iomanip>
#include <limits>
#include <numeric>
void require(bool ok){if(!ok)throw std::runtime_error("Display regression failed");}
void check(hdrer_status s){require(s==HDRER_OK);}
#include "../src/quality_export.inc"
#include "../src/display_project.inc"
using namespace hdrer::display;
bool near(double a,double b,double tol=1e-7){return std::abs(a-b)<tol;}
int main(){
    try {
        // Signed log texture retains HDR headroom and negative channels;
        // quantization error is bounded to about 0.001 EV for inspection.
        require(hdrer::proof_log16(0)==0&&hdrer::proof_log16_decode(0)==0);
        for(double v:{-1e6,-2.,-.18,-1e-6,1e-6,.18,1.,4.,1e6}){
            auto decoded=hdrer::proof_log16_decode(hdrer::proof_log16(v));
            require((v<0)==(decoded<0)&&std::abs(std::log2(std::abs(decoded/v)))<.0011);
        }
        // Proofs are bounded, preserve aspect and exclude invalid samples.
        const uint32_t pw=8,ph=4;
        std::vector<float> proof_input(pw*ph*3,4.f);
        std::vector<uint8_t> proof_mask(pw*ph,255);
        for(unsigned y=0;y<2;++y)for(unsigned x=0;x<2;++x){
            proof_mask[y*pw+x]=0;
            for(int k=0;k<3;++k)proof_input[(y*pw+x)*3+k]=123.f;
        }
        const auto before_proof=proof_input;
        auto proxy=hdrer::proof_proxy(proof_input.data(),proof_mask.data(),pw,ph,4);
        require(proxy.width==4&&proxy.height==2&&proxy.pixels.size()==24);
        require(proxy.coverage[0]==0&&proxy.pixels[0]==0&&proxy.coverage[1]==255&&proxy.pixels[3]==4);
        require(proof_input==before_proof);
        require(hdrer::proof_proxy(proof_input.data(),proof_mask.data(),pw,ph,8).pixels.empty());
        auto narrow=hdrer::proof_proxy(proof_input.data(),proof_mask.data(),pw,1,2);
        require(narrow.width==2&&narrow.height==1);
        // Strided central masks: disjoint support cannot reconstruct any
        // central pixel, while overlap must retain all halo contributors.
        hdrer::TileOverlap coverage(3,2);
        uint8_t left[8]={1,0,0,255,1,0,0,255};
        uint8_t right[8]={0,0,1,255,0,0,1,255};
        uint8_t shared[8]={0,0,0,255,0,0,1,255};
        coverage.observe(left,4);coverage.observe(right,4);
        require(!coverage.hasOverlap());
        coverage.observe(shared,4);require(coverage.hasOverlap());
        for(int from=0;from<6;++from)for(int to=0;to<6;++to){
            auto m=conversion(from,to),inv=conversion(to,from);
            auto white=mul(m,RGB{1,1,1});
            for(auto v:white)require(near(v,1));
            for(RGB color:{RGB{.1,.5,2},RGB{1,0,0},RGB{0,1,0},RGB{0,0,1}}){
                auto round=mul(inv,mul(m,color));
                for(int i=0;i<3;++i)require(near(round[i],color[i]));
            }
        }
        // Independent published reference values.
        auto p3=mul(conversion(0,1),RGB{1,0,0});
        require(near(p3[0],.82246,2e-5)&&near(p3[1],.03319,2e-5)&&near(p3[2],.01708,2e-5));
        require(near(encode(.18,0),.461356,1e-5));
        require(near(encode(1./12,3),.5));
        require(near(encode(.1,4),.751827,1e-5));
        for(int t=0;t<6;++t)for(double v:{0.,.01,.1,.18,.5,1.})
            require(near(decode(encode(v,t),t),v,3e-5));
        for(int method=0;method<8;++method){
            double prev=-1;
            for(double x:{0.,.01,.1,.3,1.,2.,10.}){
                double out=tone(x,10,.18,method);
                require(std::isfinite(out)&&out>=prev-1e-9);prev=out;
            }
        }
        require(tone(.18,10,.18,6)>0&&tone(.18,10,.18,6)<1);
        require(tone(100.,100.,.18,6)>tone(.18,10,.18,6));
        require(tone(.18,10,.18,7)>0&&tone(.18,10,.18,7)<1);
        require(tone(100.,100.,.18,7)>tone(.18,10,.18,7));
        auto dir=std::filesystem::temp_directory_path()/("hdrer-color-"+std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));
        std::filesystem::create_directory(dir);
        auto cube=dir/"test.cube";
        {std::ofstream f(cube);f<<"LUT_3D_SIZE 2\n";for(int b=0;b<2;++b)for(int g=0;g<2;++g)for(int r=0;r<2;++r)f<<b<<" "<<g<<" "<<r<<"\n";}
        Cube swap(cube.string().c_str());auto v=swap.apply({.2,.4,.7});require(near(v[0],.7)&&near(v[1],.4)&&near(v[2],.2));
        {std::ofstream f(cube);f<<"LUT_3D_SIZE 65\n";}
        bool rejected=false;try{Cube bad(cube.string().c_str());}catch(...){rejected=true;}require(rejected);

        const uint32_t w=128,h=96;
        std::vector<float> image(size_t(w)*h*3);std::vector<uint8_t> mask(size_t(w)*h,1);
        for(size_t i=0;i<mask.size();++i){
            float y=.01f+float(i%w)*.2f;
            image[i*3]=y*.5f;image[i*3+1]=y;image[i*3+2]=y*1.5f;
        }
        mask[0]=0;auto unchanged=image;
        float key;check(hdrer_exposure_key(image.data(),mask.data(),w,h,w*3,w,&key));
        std::vector<uint16_t> old(image.size());
        check(hdrer_tone_u16(image.data(),mask.data(),mask.size(),key,0,old.data()));
        for(int m=0;m<8;++m){
            DisplayRender render(image.data(),mask.data(),w,h,true,m,0,0,0,nullptr);
            for(uint32_t y=0;y<h;++y)for(uint32_t x=0;x<w;++x){
                auto rgb=render.pixel(x,y);
                for(int i=0;i<3;++i){
                    require(std::isfinite(rgb[i])&&rgb[i]>=0&&rgb[i]<=1);
                    if(m==0)require(std::abs(std::lround(rgb[i]*65535)-old[(size_t(y)*w+x)*3+2-i])<=2);
                }
            }
        }
        require(image==unchanged);
        require(!read_development(dir,2).saved&&read_development(dir,2).ev==2);
        {std::ofstream f(dir/"develop.v1");f<<"1 -1 3 .2 -.4 .5 .1 -.2\n";}
        const auto dev=read_development(dir,2);
        require(dev.saved&&dev.ev==-1&&dev.tone==3);
        DisplayRender base(image.data(),mask.data(),w,h,true,3,0,0,dev.ev,nullptr);
        DisplayRender developed(image.data(),mask.data(),w,h,true,3,0,0,dev.ev,nullptr,nullptr,dev);
        require(!near(base.pixel(20,20)[1],developed.pixel(20,20)[1]));
        require(image==unchanged&&developed.pixel(0,0)==RGB{0,0,0});
        {std::ofstream f(dir/"develop.v1");f<<"1 25 0 0 0 0 0 0\n";}
        bool bad_recipe=false;try{read_development(dir,0);}catch(...){bad_recipe=true;}require(bad_recipe);
        // v5 recipe: color wheels (lift R, gain B) + film grain/halation.
        {
            std::ostringstream recipe;
            recipe<<"5 0 0 0 0 0 0 0";
            for(int i=0;i<56;++i){
                double v=i==1||i==2?1.:i>=18&&i<38?((i-18)%5)/4.:0.;
                recipe<<" "<<v;
            }
            recipe<<" 0 0 0 0 0";
            recipe<<" 11 0.9 0 0 0 0 0 0 0 0.9 0.5 0.25";
            std::ofstream f(dir/"develop.v1");f<<recipe.str();
        }
        const auto wdev=read_development(dir,0);
        require(wdev.grade.wheelsActive()&&wdev.grade.wheels[0]==0.9&&wdev.grade.wheels[8]==0.9&&
                wdev.grade.grain==0.5&&wdev.grade.halation==0.25);
        DisplayRender plain(image.data(),mask.data(),w,h,true,0,0,0,0,nullptr,nullptr,Development{});
        DisplayRender wheeled(image.data(),mask.data(),w,h,true,0,0,0,0,nullptr,nullptr,wdev);
        require(wheeled.pixel(20,20)[0]>plain.pixel(20,20)[0]);
        require(wheeled.pixel(30,30)==wheeled.pixel(30,30));
        bool grain_differs=false;
        for(uint32_t yy=10;yy<60&&!grain_differs;++yy)for(uint32_t xx=10;xx<100;++xx)
            if(wheeled.pixel(xx,yy)!=plain.pixel(xx,yy)){grain_differs=true;break;}
        require(grain_differs);
        {std::ofstream f(dir/"develop.v1");f<<"5 0 0 0 0 0 0 0";
         for(int i=0;i<56;++i)f<<" "<<(i==1||i==2?1.:i>=18&&i<38?((i-18)%5)/4.:0.);
         f<<" 0 0 0 0 0 11 2 0 0 0 0 0 0 0 0 0 0";}
        bool bad_wheels=false;try{read_development(dir,0);}catch(...){bad_wheels=true;}require(bad_wheels);
        // Real profile/TIFF/EXR writers, not just isolated matrix functions.
        auto be32=[](const Bytes& b,size_t i){return (uint32_t(b.at(i))<<24)|(uint32_t(b.at(i+1))<<16)|(uint32_t(b.at(i+2))<<8)|b.at(i+3);};
        for(int space=0;space<6;++space){
            auto icc=icc_profile(space,0);require(be32(icc,0)==icc.size());
            auto filename=dir/"test.icc";
            {std::ofstream out(filename,std::ios::binary);out.write(reinterpret_cast<const char*>(icc.data()),icc.size());}
            IccMatrix read(filename.string().c_str());
            auto result=mul(read.matrix,RGB{.3,.5,.1}),expected=mul(conversion(0,space),RGB{.3,.5,.1});
            for(int c=0;c<3;++c){require(near(result[c],expected[c],8e-5));require(near(read.encode(.18,c),encode(.18,0),7e-5));}
            require(std::string(icc.begin()+36,icc.begin()+40)=="acsp");
            for(uint32_t i=0;i<be32(icc,128);++i){size_t at=132+i*12;require(uint64_t(be32(icc,at+4))+be32(icc,at+8)<=icc.size());}
        }
        DisplayRender render(image.data(),mask.data(),w,h,true,4,4,4,0,nullptr);
        std::ostringstream tif;write_color_tiff(tif,render,{0,0,w,h},4,4);
        auto bytes=tif.str();require(bytes.substr(0,4)==std::string("II*\0",4));require(bytes.find("acsp")!=std::string::npos);
        std::ostringstream exr;write_exr(exr,image.data(),mask.data(),w,{0,0,w,h},5);
        require(exr.str().find("chromaticities")!=std::string::npos);
        require(exr.str().find("whiteLuminance")!=std::string::npos);
        std::ostringstream exr_half;write_exr(exr_half,image.data(),mask.data(),w,{0,0,w,h},5,true,1.f);
        require(exr_half.str().find("whiteLuminance")!=std::string::npos);
        // Half channel list pixel type 1 vs float pixel type 2; exact IEEE
        // binary16 round-trip values and range rejection without clipping.
        require(half_bits(1.f)==0x3c00u&&half_bits(.5f)==0x3800u&&
                half_bits(-2.f)==0xc000u&&half_bits(0.f)==0u&&half_bits(65504.f)==0x7bffu);
        bool half_rejected=false;
        try{half_bits(65536.f);}catch(...){half_rejected=true;}
        require(half_rejected);
        std::filesystem::remove_all(dir);
        std::cout<<"Display matrix round trips, transfer curves, LUT, legacy Reinhard parity, local operators, ICC/TIFF/EXR writers passed\n";
        return 0;
    }catch(const std::exception& e){std::cerr<<e.what()<<'\n';return 1;}
}
