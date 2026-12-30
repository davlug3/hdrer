// Bounded overlap proxies: estimates relative gains and small local residuals.
// Never modifies the original frames or the shared response calibration.
ProjectedProxy project_proxy(const std::vector<hdrer_panorama_view>& views,
    const std::vector<hdrer_rotational_view>& rv,const hdrer_rotation_canvas& canvas,
    int projection,uint32_t w,uint32_t h,double scale,size_t i,
    const hdrer_lens_distortion* distortion){
    uint32_t pw=std::max(1u,uint32_t(std::floor(w*scale))),ph=std::max(1u,uint32_t(std::floor(h*scale)));
    ProjectedProxy p{cv::Mat(int(ph),int(pw),CV_32FC3),cv::Mat(int(ph),int(pw),CV_8U),{}};
    hdrer_panorama_view pv{};
    if(projection<0){
        pv=views[i];double t=(scale-1)*.5;
        for(int k=0;k<3;++k){pv.transform[k]=scale*pv.transform[k]+t*pv.transform[6+k];pv.transform[3+k]=scale*pv.transform[3+k]+t*pv.transform[6+k];}
    }
    for(uint32_t y=0;y<ph;y+=32){
        uint32_t rows=std::min(32u,ph-y);
        if(projection>=0)check(hdrer::rotational_seamed_rows(&rv[i],1,static_cast<hdrer_projection>(projection),canvas.scale*scale,canvas.theta0,canvas.v0,pw,ph,y,rows,p.color.ptr<float>(y),p.mask.ptr<uint8_t>(y),nullptr,distortion?distortion+i:nullptr));
        else check(hdrer_panorama_blend_rows(&pv,1,pw,ph,y,rows,p.color.ptr<float>(y),p.mask.ptr<uint8_t>(y)));
    }
    cv::cvtColor(p.color,p.gray,cv::COLOR_BGR2GRAY);
    // Log luminance keeps patch correlation insensitive to moderate exposure offsets.
    p.gray+=1e-6f;cv::log(p.gray,p.gray);
    return p;
}
double median(std::vector<double>& v){
    auto mid=v.begin()+v.size()/2;std::nth_element(v.begin(),mid,v.end());return *mid;
}
struct GainEdge { size_t a,b;std::array<double,3> delta;double weight; };
std::vector<std::array<double,3>> overlap_gains(const std::vector<ProjectedProxy>& proxies){
    size_t n=proxies.size();std::vector<GainEdge> edges;
    for(size_t a=0;a<n;++a)for(size_t b=a+1;b<n;++b){
        const auto& p=proxies[a];const auto& q=proxies[b];
        std::vector<double> ratio[3];
        // Use interior samples, avoiding invalid boundaries and dark measurements.
        for(int y=2;y<p.mask.rows-2;y+=3)for(int x=2;x<p.mask.cols-2;x+=3){
            if(!p.mask.at<uint8_t>(y,x)||!q.mask.at<uint8_t>(y,x))continue;
            auto u=p.color.at<cv::Vec3f>(y,x),v=q.color.at<cv::Vec3f>(y,x);
            if(*std::min_element(u.val,u.val+3)<=1e-5||*std::min_element(v.val,v.val+3)<=1e-5)continue;
            for(int k=0;k<3;++k)ratio[k].push_back(std::log(double(u[k])/v[k]));
        }
        if(ratio[0].size()<80)continue;
        GainEdge edge{a,b,{},std::min(1000.,double(ratio[0].size()))};bool stable=true;
        for(int k=0;k<3;++k){
            double m=median(ratio[k]);edge.delta[k]=m;
            for(double& v:ratio[k])v=std::abs(v-m);
            if(median(ratio[k])>.09||std::abs(m)>.35)stable=false;
        }
        if(stable)edges.push_back(edge);
    }
    std::vector<std::array<double,3>> gains(n,{1,1,1});
    // Solve connected constraints with a fixed anchor. Regularize every view
    // toward unit gain and reject inconsistent loops instead of drifting.
    cv::Mat A=cv::Mat::zeros(int(edges.size()+n),int(n),CV_64F),B=cv::Mat::zeros(A.rows,3,CV_64F);
    for(size_t i=0;i<edges.size();++i){
        auto& e=edges[i];double w=std::sqrt(e.weight);
        A.at<double>(int(i),int(e.a))=-w;A.at<double>(int(i),int(e.b))=w;
        for(int k=0;k<3;++k)B.at<double>(int(i),k)=w*e.delta[k];
    }
    for(size_t i=0;i<n;++i)A.at<double>(int(edges.size()+i),int(i))=i?2.:10000.;
    cv::Mat x;if(!cv::solve(A,B,x,cv::DECOMP_SVD))return gains;
    for(auto& e:edges)for(int k=0;k<3;++k)
        if(std::abs(x.at<double>(int(e.b),k)-x.at<double>(int(e.a),k)-e.delta[k])>.08)return gains;
    for(size_t i=1;i<n;++i)for(int k=0;k<3;++k)gains[i][k]=std::exp(std::clamp(x.at<double>(int(i),k),-.35,.35));
    return gains;
}
// Confidence-gated local patch registration. Each control must be textured,
// unique, significantly improve NCC, and agree with neighboring controls.
// Unobserved regions remain at the global solution.
hdrer::WarpField overlap_mesh(const ProjectedProxy& a,const ProjectedProxy& b,double scale,unsigned* attempted,unsigned* rejected){
    hdrer::WarpField f;f.scale=scale;f.step=24;
    f.cols=uint32_t((a.gray.cols+23)/24+1);f.rows=uint32_t((a.gray.rows+23)/24+1);
    f.nodes.resize(size_t(f.cols)*f.rows);
    std::vector<uint8_t> good(f.nodes.size());
    constexpr int radius=10,search=4,r=radius+search;
    unsigned tried=0;
    // Strong matches peaking at zero displacement are consistent tiles, not
    // rejections: they need no local correction. Counting them as rejected
    // would declare any mostly-aligned pair unverifiable.
    unsigned zero_consistent=0;
    for(unsigned y=1;y+1<f.rows;++y)for(unsigned x=1;x+1<f.cols;++x){
        int cx=int(x*24),cy=int(y*24);
        if(cx-r<0||cy-r<0||cx+r>=a.gray.cols||cy+r>=a.gray.rows)continue;
        cv::Rect patch(cx-radius,cy-radius,2*radius+1,2*radius+1),window(cx-r,cy-r,2*r+1,2*r+1);
        if(cv::countNonZero(a.mask(window))!=window.area()||cv::countNonZero(b.mask(window))!=window.area())continue;
        cv::Scalar m,sd;cv::meanStdDev(a.gray(patch),m,sd);if(sd[0]<.08)continue;
        ++tried;
        cv::Mat corr;cv::matchTemplate(b.gray(window),a.gray(patch),corr,cv::TM_CCOEFF_NORMED);
        double score;cv::Point peak;cv::minMaxLoc(corr,nullptr,&score,nullptr,&peak);
        double base=corr.at<float>(search,search);
        auto reliable=[&](const cv::Mat& map,cv::Point pos,double value){
            return hdrer::reliable_peak(pos.x,pos.y,search,value,
                [&](int row,int col){return map.at<float>(row,col);});
        };
        if(peak.x==search&&peak.y==search&&score>=.6f){++zero_consistent;continue;}
        if(score-base<.045||!reliable(corr,peak,score))continue;
        // Reject one-way matches and fit the NCC maximum to subpixel accuracy.
        cv::Rect shifted=patch+cv::Point(peak.x-search,peak.y-search);
        if(shifted.x-r+radius<0||shifted.y-r+radius<0||
           shifted.x+shifted.width+search>a.gray.cols||shifted.y+shifted.height+search>a.gray.rows)continue;
        cv::Rect reverse_window(shifted.x-search,shifted.y-search,2*r+1,2*r+1);
        if(cv::countNonZero(a.mask(reverse_window))!=reverse_window.area())continue;
        cv::Mat reverse;cv::matchTemplate(a.gray(reverse_window),b.gray(shifted),reverse,cv::TM_CCOEFF_NORMED);
        cv::Point back;double reverse_score;cv::minMaxLoc(reverse,nullptr,&reverse_score,nullptr,&back);
        if(!reliable(reverse,back,reverse_score)||std::hypot(back.x+peak.x-2*search,back.y+peak.y-2*search)>1.)continue;
        auto fit=[](double l,double m,double r){
            double denom=l-2*m+r;return denom< -1e-6?std::clamp(.5*(l-r)/denom,-.5,.5):0.;
        };
        double dx=peak.x-search+fit(corr.at<float>(peak.y,peak.x-1),score,corr.at<float>(peak.y,peak.x+1));
        double dy=peak.y-search+fit(corr.at<float>(peak.y-1,peak.x),score,corr.at<float>(peak.y+1,peak.x));
        size_t j=size_t(y)*f.cols+x;
        f.nodes[j]={float(dx),float(dy)};good[j]=1;
    }
    auto accepted=good;size_t count=0;
    for(unsigned y=1;y+1<f.rows;++y)for(unsigned x=1;x+1<f.cols;++x){
        size_t j=size_t(y)*f.cols+x;if(!good[j])continue;
        unsigned support=0;
        for(size_t k:{j-1,j+1,j-f.cols,j+f.cols})if(good[k]&&
            std::hypot(f.nodes[j][0]-f.nodes[k][0],f.nodes[j][1]-f.nodes[k][1])<=1.5)++support;
        if(support<1)accepted[j]=0;else ++count;
    }
    if(attempted)*attempted=tried;
    if(rejected){
        const unsigned accounted=uint32_t(count)+zero_consistent;
        *rejected=tried>accounted?tried-accounted:0u;
    }
    if(count<3){f.nodes.clear();return f;}
    // Estimate a row-dependent affine residual when support spans a broad
    // portion of the image. This can regularize small rolling-shutter-like
    // distortions, but is not a physical sensor-readout model.
    if(count>=12){
        double sy=0,syy=0,weight=0;std::array<double,2> sv{},syv{};
        unsigned ymin=f.rows,ymax=0;
        for(unsigned y=0;y<f.rows;++y)for(unsigned x=0;x<f.cols;++x){
            size_t j=size_t(y)*f.cols+x;if(!accepted[j]||j%4==0)continue;
            double t=double(y)/std::max(1u,f.rows-1)-.5;
            sy+=t;syy+=t*t;++weight;ymin=std::min(ymin,y);ymax=std::max(ymax,y);
            for(int k=0;k<2;++k){sv[k]+=f.nodes[j][k];syv[k]+=t*f.nodes[j][k];}
        }
        double det=weight*syy-sy*sy;
        if(weight>=8&&det>1e-8&&ymax-ymin>=f.rows/3){
            std::array<double,2> intercept{},slope{};
            for(int k=0;k<2;++k){slope[k]=(weight*syv[k]-sy*sv[k])/det;intercept[k]=(sv[k]-slope[k]*sy)/weight;}
            double error=0,baseline=0;unsigned validation=0;
            for(size_t j=0;j<f.nodes.size();j+=4)if(accepted[j]){
                double t=double(j/f.cols)/std::max(1u,f.rows-1)-.5;
                for(int k=0;k<2;++k){
                    error+=std::pow(f.nodes[j][k]-intercept[k]-slope[k]*t,2);
                    baseline+=std::pow(f.nodes[j][k]-sv[k]/weight,2);
                }
                ++validation;
            }
            if(validation>=3&&error<baseline*.65&&std::hypot(slope[0],slope[1])>=.5&&std::hypot(slope[0],slope[1])<=6){
                f.row_model=true;
                for(size_t j=0;j<f.nodes.size();++j)if(accepted[j]){
                    double t=double(j/f.cols)/std::max(1u,f.rows-1)-.5;
                    for(int k=0;k<2;++k)f.nodes[j][k]=float(.5*f.nodes[j][k]+.5*(intercept[k]+slope[k]*t));
                }
            }
        }
    }
    for(size_t j=0;j<f.nodes.size();++j)if(!accepted[j])f.nodes[j]={0,0};
    return f;
}
