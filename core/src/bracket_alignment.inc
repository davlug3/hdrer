// Confidence-gated local residual alignment inside a bracket. The global
// homography remains authoritative where no mutually consistent patch exists.
struct ProjectedProxy { cv::Mat color,mask,gray; };
hdrer::WarpField overlap_mesh(const ProjectedProxy&,const ProjectedProxy&,double);

struct BracketWarp {
    hdrer::WarpField field;
    double sx=1,sy=1;
    size_t controls=0;
    bool active() const {return !field.nodes.empty();}
    std::array<double,2> offset(double x,double y) const {
        if(!active())return {0,0};
        auto d=field.offset((x+.5)*sx-1,(y+.5)*sy-1);
        return {d[0]/sx,d[1]/sy};
    }
};

ProjectedProxy bracket_proxy(const cv::Mat& image,cv::Size size,const cv::Mat& usable){
    cv::Mat small;
    cv::resize(image,small,size,0,0,cv::INTER_AREA);
    ProjectedProxy p;
    cv::inRange(small,cv::Scalar(7,7,7),cv::Scalar(248,248,248),p.mask);
    if(!usable.empty()){
        cv::Mat valid;
        cv::resize(usable,valid,size,0,0,cv::INTER_AREA);
        cv::compare(valid,255,valid,cv::CMP_EQ);
        cv::bitwise_and(p.mask,valid,p.mask);
    }
    cv::cvtColor(small,p.gray,cv::COLOR_BGR2GRAY);
    p.gray.convertTo(p.gray,CV_32F,1./255.,.005);
    cv::log(p.gray,p.gray);
    return p;
}

cv::Matx33d proxy_scale(cv::Size original,cv::Size reduced){
    double x=double(reduced.width)/original.width,y=double(reduced.height)/original.height;
    return {x,0,(x-1)*.5,0,y,(y-1)*.5,0,0,1};
}

BracketWarp estimate_bracket_warp(const cv::Mat& source,const cv::Mat& reference,
    const cv::Matx33d& H,const cv::Mat& source_valid={},const cv::Mat& reference_valid={}){
    BracketWarp result;
    // Keep patch memory bounded. For a very small image there is not enough
    // room for reliable neighboring controls; retain the global transform.
    double scale=std::min(1.,1400./std::max({source.cols,source.rows,reference.cols,reference.rows}));
    auto dims=[&](cv::Size sz){return cv::Size(std::max(1,int(std::round(sz.width*scale))),
        std::max(1,int(std::round(sz.height*scale))));};
    auto sd=dims(source.size()),rd=dims(reference.size());
    if(std::min({sd.width,sd.height,rd.width,rd.height})<80)return result;
    auto a=bracket_proxy(reference,rd,reference_valid),b=bracket_proxy(source,sd,source_valid);
    auto P=proxy_scale(reference.size(),rd)*H*proxy_scale(source.size(),sd).inv();
    ProjectedProxy aligned;
    cv::warpPerspective(b.gray,aligned.gray,P,rd,cv::INTER_LINEAR,cv::BORDER_CONSTANT);
    cv::warpPerspective(b.mask,aligned.mask,P,rd,cv::INTER_LINEAR,cv::BORDER_CONSTANT);
    cv::compare(aligned.mask,255,aligned.mask,cv::CMP_EQ);
    result.field=overlap_mesh(a,aligned,1.);
    result.sx=double(rd.width)/reference.cols;
    result.sy=double(rd.height)/reference.rows;
    for(const auto& n:result.field.nodes)result.controls+=std::hypot(n[0],n[1])>1e-4;
    if(result.controls<3)result.field.nodes.clear();
    return result;
}

void bracket_coordinates(const BracketWarp& field,const cv::Matx33d& inverse,
    int width,int first,int rows,cv::Mat& mx,cv::Mat& my){
    mx.create(rows,width,CV_32F);my.create(rows,width,CV_32F);
    for(int y=0;y<rows;++y)for(int x=0;x<width;++x){
        auto d=field.offset(x,first+y);
        auto p=inverse*cv::Vec3d(x+d[0],first+y+d[1],1);
        double u=p[0]/p[2],v=p[1]/p[2];
        bool finite=std::isfinite(u)&&std::isfinite(v)&&std::abs(u)<1e6&&std::abs(v)<1e6;
        mx.at<float>(y,x)=finite?float(u):-1.f;
        my.at<float>(y,x)=finite?float(v):-1.f;
    }
}

void bracket_geometry(const cv::Mat& mx,const cv::Mat& my,cv::Size source,cv::Mat& mask){
    mask.create(mx.size(),CV_8U);
    for(int y=0;y<mx.rows;++y)for(int x=0;x<mx.cols;++x){
        float u=mx.at<float>(y,x),v=my.at<float>(y,x);
        mask.at<uint8_t>(y,x)=u>=0&&v>=0&&u<=source.width-1&&v<=source.height-1?255:0;
    }
}

// Match the existing conservative edge erosion, including strip halos. The
// original source is sampled directly, never a previously resampled image.
void warp_bracket_u8(const cv::Mat& source,const cv::Matx33d& H,const BracketWarp& field,
    int width,int height,int first,int rows,uint8_t* color,uint8_t* valid){
    int top=std::max(0,first-1),bottom=std::min(height,first+rows+1);
    cv::Mat mx,my,bgr,mask;
    bracket_coordinates(field,H.inv(),width,top,bottom-top,mx,my);
    cv::remap(source,bgr,mx,my,cv::INTER_LINEAR,cv::BORDER_CONSTANT);
    bracket_geometry(mx,my,source.size(),mask);
    cv::erode(mask,mask,cv::Mat::ones(3,3,CV_8U),cv::Point(-1,-1),1,cv::BORDER_CONSTANT,cv::Scalar(0));
    for(int y=0;y<rows;++y){
        std::memcpy(color+size_t(y)*width*3,bgr.ptr(first-top+y),size_t(width)*3);
        std::memcpy(valid+size_t(y)*width,mask.ptr(first-top+y),width);
    }
}
