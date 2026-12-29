#include "hdrer/photo.h"
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <iostream>
#include <random>
#include <vector>
namespace {
int fail(const char* message) { std::cerr << message << '\n'; return 1; }
bool close_images(const cv::Mat& a,const cv::Mat& b,int tolerance) {
    if(a.size()!=b.size()||a.type()!=b.type())return false;
    cv::Mat delta;cv::absdiff(a,b,delta);double maximum=0;
    cv::minMaxLoc(delta.reshape(1),nullptr,&maximum);return maximum<=tolerance;
}
}
int main() {
    constexpr int width=1600,height=900;constexpr double step=24.;
    std::mt19937 rng(731);cv::Mat base(height,width,CV_8UC3);
    for(int y=0;y<height;++y){auto* row=base.ptr<cv::Vec3b>(y);for(int x=0;x<width;++x)for(int c=0;c<3;++c)row[x][c]=uint8_t(rng()&255u);}
    cv::GaussianBlur(base,base,cv::Size(3,3),.6);
    cv::Mat affine(2,3,CV_64F);
    affine.at<double>(0,0)=1; affine.at<double>(0,1)=0; affine.at<double>(0,2)=4;
    affine.at<double>(1,0)=0; affine.at<double>(1,1)=1; affine.at<double>(1,2)=-3;
    cv::Mat source;cv::warpAffine(base,source,affine,base.size(),cv::INTER_LINEAR,cv::BORDER_CONSTANT);
    const double scale=std::min(1.,1400./std::max(width,height));
    const int pw=int(std::round(width*scale)),ph=int(std::round(height*scale));
    const uint32_t cols=uint32_t(std::ceil((pw-1)/step))+1,rows=uint32_t(std::ceil((ph-1)/step))+1;
    std::vector<float> nodes(size_t(cols)*rows*2,0.f);hdrer_mesh_field field{cols,rows,0,step,nodes.data()};hdrer_registration_info info{};
    std::vector<float> short_nodes(9*7*2);hdrer_mesh_field short_field{9,7,0,step,short_nodes.data()};
    if(hdrer_mesh_compute(source.data,width,height,source.step,base.data,width,height,base.step,9,7,step,&short_field,&info)==HDRER_OK)
        return fail("mesh compute accepted a grid that does not cover the proxy");
    if(hdrer_mesh_compute(source.data,width,height,source.step,base.data,width,height,base.step,cols,rows,step,&field,&info)!=HDRER_OK)
        return fail("mesh compute failed for a full-coverage grid");
    if(!field.nodes||field.cols!=cols||field.rows!=rows||std::abs(field.scale-scale)>1e-9||info.model!=6||!info.inliers)
        return fail("mesh compute returned invalid field metadata");
    for(float value:nodes)if(!std::isfinite(value)||std::abs(value)>=100)return fail("mesh compute returned invalid displacement");
    for(uint32_t y=1;y+1<rows;++y)for(uint32_t x=1;x+1<cols;++x){
        size_t p=(size_t(y)*cols+x)*2;
        if(std::abs(nodes[p]-4*scale)>1.5||std::abs(nodes[p+1]+3*scale)>1.5)
            return fail("translation mesh is not spatially coherent");
    }
    const double global[9]={1,0,0,0,1,13,0,0,1};
    // Compare the global-only warp against an explicitly zeroed mesh. The
    // computed field above intentionally contains the measured translation.
    std::vector<float> zero_nodes(size_t(cols)*rows*2,0.f);
    hdrer_mesh_field zero_field{cols,rows,scale,step,zero_nodes.data()};
    cv::Mat mesh_color(height,width,CV_8UC3),base_color(height,width,CV_8UC3);
    cv::Mat mesh_mask(height,width,CV_8U),base_mask(height,width,CV_8U);
    for(int first=0;first<height;first+=37){int count=std::min(37,height-first);
        if(hdrer_mesh_warp_rows(source.data,width,height,source.step,&zero_field,global,width,height,first,count,mesh_color.ptr(first),mesh_mask.ptr(first))!=HDRER_OK||
           hdrer_warp_rows(source.data,width,height,source.step,width,height,global,first,count,base_color.ptr(first),base_mask.ptr(first))!=HDRER_OK)
            return fail("mesh/global strip warp failed");
    }
    if(!close_images(mesh_color,base_color,1)||cv::countNonZero(mesh_mask!=base_mask)!=0)
        return fail("zero mesh does not match global warp");
    for(uint32_t y=0;y<rows;++y)for(uint32_t x=0;x<cols;++x){size_t p=(size_t(y)*cols+x)*2;
        nodes[p]=2.f+.01f*float(std::min(x*step,double(pw-1)));
        nodes[p+1]=-1.f+.005f*float(std::min(y*step,double(ph-1)));
    }
    for(int first=0;first<height;first+=37){int count=std::min(37,height-first);
        if(hdrer_mesh_warp_rows(source.data,width,height,source.step,&field,nullptr,width,height,first,count,mesh_color.ptr(first),mesh_mask.ptr(first))!=HDRER_OK)
            return fail("spatial mesh strip warp failed");
    }
    cv::Mat expected,map_x(height,width,CV_32F),map_y(height,width,CV_32F);
    for(int y=0;y<height;++y){auto* mx=map_x.ptr<float>(y);auto* my=map_y.ptr<float>(y);
        for(int x=0;x<width;++x){mx[x]=float(x*1.01+2./scale);my[x]=float(y*1.005-1./scale);}}
    cv::remap(source,expected,map_x,map_y,cv::INTER_LINEAR,cv::BORDER_CONSTANT);
    cv::Mat delta;cv::absdiff(mesh_color(cv::Rect(40,40,width-80,height-80)),expected(cv::Rect(40,40,width-80,height-80)),delta);
    double maximum=0;cv::minMaxLoc(delta.reshape(1),nullptr,&maximum);
    if(maximum>2)return fail("bilinear mesh interpolation differs from linear reference field");
    cv::Mat interior=mesh_mask(cv::Rect(100,100,width-200,height-200));
    if(cv::countNonZero(interior)<int(interior.total()*.95))return fail("spatial mesh invalidated interior coverage");
    std::cout<<"Native mesh field: coverage, translation, strip consistency and bilinear interpolation passed\n";
    return 0;
}
