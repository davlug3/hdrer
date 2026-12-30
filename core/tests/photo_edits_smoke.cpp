#include "../src/photo_edits.h"
#include "hdrer/project.h"
#include <opencv2/imgcodecs.hpp>
#include <filesystem>
#include <sstream>
#include <iostream>
#include <cmath>

#define CHECK(expr) do { if (!(expr)) { std::cerr << "Failed: " #expr << "\n"; return 1; } } while(false)

static std::string row(double ev=0, double warmth=0, double redCurve=0,
                       double hue=0, double gamma=1, double crop=0) {
    double v[34]={};
    v[0]=ev;v[18]=warmth;v[19]=redCurve;v[22]=hue;
    v[26]=gamma;v[27]=1;v[28]=crop;v[31]=1;v[32]=1;
    std::ostringstream out;
    for(double x:v) out<<x<<" ";
    return out.str();
}
int main(){
    std::istringstream rows(row(1)+"\n"+row(0,.5,0,0,1,1));
    hdrer::PhotoEdit first,second;
    CHECK(first.read(rows) && second.read(rows) && second.cropEnabled);
    float neutral[]={2,2,2};
    first.apply(neutral);
    CHECK(std::abs(neutral[0]-4)<1e-5 && std::abs(neutral[2]-4)<1e-5);
    second.apply(neutral);
    CHECK(neutral[2]>neutral[1] && neutral[1]>neutral[0]);
    hdrer::PhotoEdit curve;
    std::istringstream curves(row(0,0,.5));
    CHECK(curve.read(curves));
    float rgb[]={2,3,4};
    curve.apply(rgb);
    CHECK(std::abs(rgb[0]-2)<1e-5 && std::abs(rgb[1]-3)<1e-5 && rgb[2]>4);
    hdrer::PhotoEdit hue;
    std::istringstream hues(row(0,0,0,1./3.));
    CHECK(hue.read(hues));
    float red[]={0,0,4};
    hue.apply(red);
    CHECK(red[1]>3.99 && red[0]<.001 && red[2]<.001);
    hdrer::PhotoEdit levels;
    std::istringstream gammas(row(0,0,0,0,3));
    CHECK(levels.read(gammas));
    float high[]={8,8,8};
    levels.apply(high);
    CHECK(high[0]>1.99 && high[0]<2.01);
    hdrer::PhotoEdit detail;
    std::istringstream neutral_row(row());
    CHECK(detail.read(neutral_row));
    detail.active=true;
    detail.luminanceNr=1;
    float noisy[]={.8f,.8f,.8f};
    detail.develop(noisy,1,3,3,7,7,[](int,int,std::array<double,3>& n){
        n={.4,.4,.4};return true;
    });
    CHECK(noisy[0]<.8 && noisy[0]>.4 && std::abs(noisy[0]-noisy[2])<1e-5);
    // Semantic-aware chroma NR: skin-toned center gets quarter-strength
    // chroma smoothing, neutral center full strength (same neighbor delta).
    hdrer::PhotoEdit chroma_nr;
    std::istringstream neutral_row2(row());
    CHECK(chroma_nr.read(neutral_row2));
    chroma_nr.active=true;chroma_nr.chrominanceNr=1;
    float skin[]={.2f,.3f,.5f};
    chroma_nr.develop(skin,1,3,3,7,7,[](int,int,std::array<double,3>& n){
        n={.05,.35,.55};return true;
    });
    float neutral2[]={.5f,.5f,.5f};
    chroma_nr.develop(neutral2,1,3,3,7,7,[](int,int,std::array<double,3>& n){
        n={.35,.5,.65};return true;
    });
    const double skin_shift=std::abs(double(skin[2])-.5);
    const double neutral_shift=std::abs(double(neutral2[2])-.5);
    CHECK(skin_shift<neutral_shift*.6);
    // 36-field rows carry perspective keystone (fields 35-36); legacy
    // 34-field rows still parse with zero perspective.
    {
        std::ostringstream row36;
        double v[36]={};v[26]=1;v[27]=1;v[28]=0;v[31]=1;v[32]=1;v[34]=.2;v[35]=-.1;
        for(double x:v)row36<<x<<" ";
        std::istringstream in36(row36.str());
        hdrer::PhotoEdit persp;
        CHECK(persp.read(in36)&&persp.active);
        CHECK(std::abs(persp.perspectiveX-.2)<1e-12&&std::abs(persp.perspectiveY+.1)<1e-12);
        std::ostringstream bad36;
        double b[36]={};b[26]=1;b[27]=1;b[31]=1;b[32]=1;b[34]=.9;
        for(double x:b)bad36<<x<<" ";
        std::istringstream bin(bad36.str());
        hdrer::PhotoEdit rejected;
        CHECK(!rejected.read(bin));
        double corners[4][2]{};
        hdrer::perspective_corners(1000,500,.2,.4,corners);
        // ky=.4 -> top inset .4*.45*1000=180px each side; kx=.2 -> right inset .2*.45*500=45px.
        CHECK(std::abs(corners[0][0]-180)<1e-9&&std::abs(corners[1][0]-819)<1e-9);
        CHECK(std::abs(corners[1][1]-45)<1e-9&&std::abs(corners[2][1]-454)<1e-9);
        CHECK(corners[3][0]==0&&corners[3][1]==499);
    }
    // Editor heal/clone spot: destination on black half samples source
    // circle from the white half (offset clone), leaving other pixels.
    {
        namespace fs=std::filesystem;
        const auto dir=fs::temp_directory_path()/"hdrer-heal-smoke";
        std::error_code ec;fs::remove_all(dir,ec);fs::create_directories(dir);
        cv::Mat img(32,32,CV_8UC3,cv::Scalar(0,0,0));
        img(cv::Rect(0,0,16,32))=255;
        const auto src=dir/"src.png",dst=dir/"out.png";
        CHECK(cv::imwrite(src.string(),img));
        std::ostringstream recipe;
        recipe<<"input ";
        double v36[36]={};v36[26]=1;v36[27]=1;v36[31]=1;v36[32]=1;
        for(double x:v36)recipe<<x<<" ";
        recipe<<"| 6 0 0 0 0 0 0 0";
        for(int i=0;i<56;++i)recipe<<" "<<(i==1||i==2?1.:i>=18&&i<38?((i-18)%5)/4.:0.);
        recipe<<" 0 0 0 0 0";
        recipe<<" 11 0 0 0 0 0 0 0 0 0 0 0";
        recipe<<" 14 1 0.75 0.5 0.1 0.25 0.5";
        CHECK(hdrer_editor_v1(src.c_str(),dst.c_str(),recipe.str().c_str(),1,0,0)==HDRER_OK);
        const cv::Mat healed=cv::imread(dst.string(),cv::IMREAD_COLOR);
        CHECK(!healed.empty());
        CHECK(healed.at<cv::Vec3b>(16,24)[0]>200);
        CHECK(healed.at<cv::Vec3b>(2,31)[0]<10);
        fs::remove_all(dir,ec);
    }
    std::istringstream prior("1 0 0 0 .2 0");
    hdrer::PhotoEdit legacy;
    CHECK(legacy.read(prior));
    std::istringstream bad("0 0 0 0 0 0 0");
    CHECK(!legacy.read(bad));
    return 0;
}
