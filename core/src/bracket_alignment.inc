// Confidence-gated local residual alignment inside a bracket. The global
// homography remains authoritative where no mutually consistent patch exists.
struct ProjectedProxy { cv::Mat color,mask,gray; };
hdrer::WarpField overlap_mesh(const ProjectedProxy&,const ProjectedProxy&,double,
    unsigned* attempted=nullptr,unsigned* rejected=nullptr);

// One shared coordinate convention: CV pixel-center mapping used by
// cv::resize and warpPerspective. proxy = (full + .5) * s - .5.
inline std::array<double,2> full_to_proxy(double x,double y,double sx,double sy){
    return {(x+.5)*sx-.5,(y+.5)*sy-.5};
}
inline std::array<double,2> proxy_to_full(double x,double y,double sx,double sy){
    return {(x+.5)/sx-.5,(y+.5)/sy-.5};
}

struct BracketWarp {
    hdrer::WarpField field;
    double sx=1,sy=1,strength=1;
    size_t controls=0;
    bool unverifiable=false;
    std::string status="no local residual requested";
    bool active() const {return !field.nodes.empty();}
    std::array<double,2> offset(double x,double y) const {
        if(!active())return {0,0};
        auto p=full_to_proxy(x,y,sx,sy);
        auto d=field.offset(p[0],p[1]);
        return {strength*d[0]/sx,strength*d[1]/sy};
    }
    std::string status_line() const {
        return std::to_string(controls)+" supported local controls, "+
            (unverifiable?"status UNVERIFIABLE: ":"status ")+
            (active()?"local residual active: ":"global homography retained: ")+status;
    }
};
inline std::string registration_line(const hdrer_registration_info& info){
    std::string status=info.model==4?"status verified-phase-translation":
        (info.model>=1&&info.model<=3&&info.inliers>=14?"status verified":
         "status UNVERIFIABLE");
    return std::to_string(info.inliers)+" inliers, median error "+
        std::to_string(info.median_error_proxy_px)+" proxy px, model "+
        std::to_string(info.model)+", "+status;
}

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
    auto t=full_to_proxy(0,0,x,y);
    return {x,0,t[0],0,y,t[1],0,0,1};
}

BracketWarp estimate_bracket_warp(const cv::Mat& source,const cv::Mat& reference,
    const cv::Matx33d& H,const cv::Mat& source_valid={},const cv::Mat& reference_valid={}){
    BracketWarp result;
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
    unsigned attempted=0,rejected=0;
    result.field=overlap_mesh(a,aligned,1.,&attempted,&rejected);
    result.sx=double(rd.width)/reference.cols;
    result.sy=double(rd.height)/reference.rows;
    for(const auto& n:result.field.nodes)result.controls+=std::hypot(n[0],n[1])>1e-4;
    std::string problem;
    if(attempted>=4&&rejected*2>attempted)
        problem="coherent local tiles rejected "+std::to_string(rejected)+"/"+std::to_string(attempted)+" (>50%)";
    if(problem.empty()&&result.controls<3){
        result.field.nodes.clear();
        result.status="insufficient supported local controls ("+
            std::to_string(attempted)+" textured tiles attempted)";
        return result;
    }
    if(problem.empty()&&result.active()){
        // Jacobian determinant/anisotropy/strain bounds on the control grid.
        const auto& f=result.field;
        const double step=f.step;
        double max_disp=0;
        for(const auto& n:f.nodes)max_disp=std::max(max_disp,std::hypot(double(n[0]),double(n[1])));
        if(max_disp>std::max(6.0,.03*std::min(rd.width,rd.height)))
            problem="displacement outside handheld bound";
        for(unsigned y=0;problem.empty()&&y+1<f.rows;++y)
            for(unsigned x=0;problem.empty()&&x+1<f.cols;++x){
                const size_t i=size_t(y)*f.cols+x,j=i+1,k=i+f.cols,m=k+1;
                const auto nonzero=[&](size_t q){return f.nodes[q][0]!=0||f.nodes[q][1]!=0;};
                if(!nonzero(i)||!nonzero(j)||!nonzero(k)||!nonzero(m))continue;
                // Central differences on the node grid; offsets map full→proxy
                // displacement of a unit proxy coordinate delta.
                const double ux=(double(f.nodes[j][0])-double(f.nodes[i][0]))/step;
                const double uy=(double(f.nodes[j][1])-double(f.nodes[i][1]))/step;
                const double vx=(double(f.nodes[k][0])-double(f.nodes[i][0]))/step;
                const double vy=(double(f.nodes[k][1])-double(f.nodes[i][1]))/step;
                const double a11=1+ux,a12=vx,a21=uy,a22=1+vy;
                const double det=a11*a22-a12*a21;
                const double tr=a11*a11+a12*a12+a21*a21+a22*a22;
                if(!(det>0)||!std::isfinite(tr)){problem="non-invertible local strain";break;}
                const double hi=std::sqrt(std::max(0.,(tr+std::sqrt(std::max(0.,tr*tr-4*det*det)))*.5));
                const double lo=hi>0?det/hi:0;
                if(lo<.75||hi>1.35||hi/std::max(lo,1e-9)>1.6){
                    problem="local strain/anisotropy outside bounds";break;
                }
            }
    }
    if(!problem.empty()){
        result.unverifiable=true;
        result.status=problem;
        result.field.nodes.clear();
        result.controls=0;
    }else if(result.active()){
        result.status="span " + std::to_string(attempted) + " textured tiles, "+
            std::to_string(rejected) + " inconsistent";
    }else{
        result.status="no coherent local residual required";
    }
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

// Sample the original source once and preserve conservative strip-edge masks.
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
