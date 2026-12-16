#include "hdrer/rotation_solve.h"
#include <opencv2/core.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/calib3d.hpp>
#include <algorithm>
#include <cmath>
#include <limits>
#include <vector>
#include <new>
namespace {
using M=cv::Matx33d;using V=cv::Vec3d;
constexpr double pi=3.14159265358979323846;
struct Feature {std::vector<cv::KeyPoint> points;cv::Mat desc;double sx,sy;};
bool dims(uint32_t w,uint32_t h){return w&&h&&w<=32766&&h<=32766&&uint64_t(w)*h<=200000000;}
bool valid(const hdrer_rotation_camera& c){
    if(!dims(c.width,c.height)||!std::isfinite(c.fx)||!std::isfinite(c.fy)||c.fx<=0||c.fy<=0||!std::isfinite(c.cx)||!std::isfinite(c.cy))return false;
    M R(c.rotation);for(double v:R.val)if(!std::isfinite(v))return false;
    return cv::norm(R.t()*R-M::eye())<1e-5&&std::abs(cv::determinant(R)-1)<1e-5;
}
V unit(V v){return v/cv::norm(v);}
double angle(V a,V b){return std::acos(std::clamp(a.dot(b),-1.,1.));}
M nearest_rotation(M h){
    cv::SVD svd(cv::Mat(h),cv::SVD::FULL_UV);
    M u,v;std::copy_n(svd.u.ptr<double>(),9,u.val);std::copy_n(svd.vt.ptr<double>(),9,v.val);
    M d=M::eye();d(2,2)=cv::determinant(u*v)<0?-1:1;
    return u*d*v;
}
Feature extract(const hdrer_panorama_reference& ref){
    cv::Mat raw(int(ref.height),int(ref.width),CV_8UC3,const_cast<uint8_t*>(ref.bgr),ref.stride),small,gray;
    double s=std::min(1.,1000./std::max(ref.width,ref.height));
    cv::resize(raw,small,cv::Size(std::max(1,int(std::round(ref.width*s))),std::max(1,int(std::round(ref.height*s)))),0,0,cv::INTER_AREA);
    cv::cvtColor(small,gray,cv::COLOR_BGR2GRAY);cv::createCLAHE(2.,cv::Size(8,8))->apply(gray,gray);
    Feature f;f.sx=double(gray.cols)/ref.width;f.sy=double(gray.rows)/ref.height;
    cv::SIFT::create(3000,3,.025)->detectAndCompute(gray,cv::noArray(),f.points,f.desc);
    for(int i=0;i<f.desc.rows;++i){float* p=f.desc.ptr<float>(i);float sum=0;for(int j=0;j<f.desc.cols;++j)sum+=p[j];for(int j=0;j<f.desc.cols;++j)p[j]=std::sqrt(p[j]/std::max(sum,1e-12f));}
    return f;
}
std::vector<int> matches(const cv::Mat& a,const cv::Mat& b){
    std::vector<int> out(a.rows,-1);std::vector<std::vector<cv::DMatch>> pairs;
    cv::BFMatcher(cv::NORM_L2).knnMatch(a,b,pairs,2);
    for(auto& p:pairs)if(p.size()==2&&p[0].distance<.75f*p[1].distance)out[p[0].queryIdx]=p[0].trainIdx;
    return out;
}
struct Edge{size_t a,b;M r;double weight;std::vector<V> rays_a,rays_b;};
struct FocalEdge{M h;double weight;};
// Normalize image coordinates by encoded width, centered at principal point.
// For a pure rotation K^-1 H K must be proportional to a rotation.
bool focal_edge(const Feature& a,const Feature& b,const hdrer_panorama_reference& ca,const hdrer_panorama_reference& cb,FocalEdge& edge){
    if(a.desc.rows<2||b.desc.rows<2)return false;
    auto ab=matches(a.desc,b.desc),ba=matches(b.desc,a.desc);
    std::vector<cv::Point2f> x,y;
    for(size_t i=0;i<ab.size();++i)if(ab[i]>=0&&ba[ab[i]]==int(i)){x.push_back(b.points[ab[i]].pt);y.push_back(a.points[i].pt);}
    if(x.size()<24)return false;
    cv::Mat mask,h=cv::findHomography(x,y,cv::RANSAC,2.5,mask);
    if(h.empty()||mask.empty())return false;
    std::vector<cv::Point2f> ix,iy,hx,hy;
    for(size_t i=0;i<x.size();++i)if(mask.ptr<uint8_t>()[i]){ix.push_back(x[i]);iy.push_back(y[i]);}
    if(ix.size()<24||ix.size()*2<x.size())return false;
    cv::convexHull(ix,hx);cv::convexHull(iy,hy);
    double area=std::min(cv::contourArea(hx)/(cb.width*double(cb.height)*b.sx*b.sy),cv::contourArea(hy)/(ca.width*double(ca.height)*a.sx*a.sy));
    if(area<.05)return false;
    M H;h.convertTo(h,CV_64F);std::copy_n(h.ptr<double>(),9,H.val);
    M A(1/(a.sx*ca.width),0,-(double(ca.width)-1)*.5/ca.width,0,1/(a.sy*ca.width),-(double(ca.height)-1)*.5/ca.width,0,0,1);
    M B(1/(b.sx*cb.width),0,-(double(cb.width)-1)*.5/cb.width,0,1/(b.sy*cb.width),-(double(cb.height)-1)*.5/cb.width,0,0,1);
    H=A*H*B.inv();
    double determinant=cv::determinant(H);
    if(!std::isfinite(determinant)||std::abs(determinant)<1e-12)return false;
    H*=1/std::cbrt(determinant);
    // Pure roll/identity carries almost no focal information.
    if(std::hypot(H(2,0),H(2,1))<.025||std::hypot(H(0,2),H(1,2))<.01)return false;
    edge={H,area*ix.size()};return true;
}
double focal_cost(const FocalEdge& edge,double ratio){
    M K(ratio,0,0,0,ratio,0,0,0,1);
    M R=K.inv()*edge.h*K;
    return cv::norm(R.t()*R-M::eye());
}

bool estimate(const Feature& a,const Feature& b,const hdrer_rotation_camera& ca,const hdrer_rotation_camera& cb,Edge& e,const hdrer_lens_distortion* da=nullptr,const hdrer_lens_distortion* db=nullptr){
    if(a.desc.rows<2||b.desc.rows<2)return false;
    auto ab=matches(a.desc,b.desc),ba=matches(b.desc,a.desc);
    std::vector<cv::Point2f> x,y;
    for(size_t i=0;i<ab.size();++i)if(ab[i]>=0&&ba[ab[i]]==int(i)){x.push_back(b.points[ab[i]].pt);y.push_back(a.points[i].pt);}
    if(x.size()<16)return false;
    auto rectify=[](std::vector<cv::Point2f>& points,const Feature& f,const hdrer_rotation_camera& c,const hdrer_lens_distortion* d){
        if(!d)return;
        M K(c.fx*f.sx,0,c.cx*f.sx,0,c.fy*f.sy,c.cy*f.sy,0,0,1);
        cv::Vec<double,5> D(d->k1,d->k2,d->p1,d->p2,d->k3);
        std::vector<cv::Point2f> result;
        cv::undistortPoints(points,result,K,D,cv::noArray(),K);
        points.swap(result);
    };
    rectify(x,b,cb,db);rectify(y,a,ca,da);

    cv::Mat mask,H=cv::findHomography(x,y,cv::RANSAC,2.5,mask);
    if(H.empty()||mask.empty())return false;
    M covariance=M::zeros();std::vector<V> rays_a,rays_b;std::vector<cv::Point2f> hull_a,hull_b,in_a,in_b;
    for(size_t i=0;i<x.size();++i)if(mask.ptr<uint8_t>()[i]){
        auto u=unit(V((y[i].x/a.sx-ca.cx)/ca.fx,(y[i].y/a.sy-ca.cy)/ca.fy,1));
        auto v=unit(V((x[i].x/b.sx-cb.cx)/cb.fx,(x[i].y/b.sy-cb.cy)/cb.fy,1));
        rays_a.push_back(u);rays_b.push_back(v);in_a.push_back(y[i]);in_b.push_back(x[i]);
        for(int j=0;j<3;++j)for(int k=0;k<3;++k)covariance(j,k)+=u[j]*v[k];
    }
    if(rays_a.size()<16||rays_a.size()*2<x.size())return false;
    cv::convexHull(in_a,hull_a);cv::convexHull(in_b,hull_b);
    double area=std::min(cv::contourArea(hull_a)/(ca.width*double(ca.height)*a.sx*a.sy),cv::contourArea(hull_b)/(cb.width*double(cb.height)*b.sx*b.sy));
    if(area<.035)return false;
    M R=nearest_rotation(covariance);std::vector<double> errors;
    for(size_t i=0;i<rays_a.size();++i)errors.push_back(angle(rays_a[i],R*rays_b[i]));
    std::sort(errors.begin(),errors.end());
    if(errors[errors.size()/2]>.009||errors[errors.size()*9/10]>.025)return false;
    e.r=R;e.weight=area*rays_a.size();
    // Keep bounded, spatially distributed verified observations.
    size_t step=std::max(size_t(1),(rays_a.size()+511)/512);
    for(size_t i=0;i<rays_a.size();i+=step){
        if(angle(rays_a[i],R*rays_b[i])<=.025){e.rays_a.push_back(rays_a[i]);e.rays_b.push_back(rays_b[i]);}
    }
    return e.rays_a.size()>=12;
}
// Fixed-intrinsics rotational bundle refinement. Each match represents
// one common world ray. Optimize all camera rotations jointly in SO(3),
// holding camera zero fixed. Huber loss limits residual outliers.
M skew(V v){return M(0,-v[2],v[1],v[2],0,-v[0],-v[1],v[0],0);}
V scaled_ray(V ray,double log_scale){
    double inv=std::exp(-log_scale);return unit(V(ray[0]*inv,ray[1]*inv,ray[2]));
}
V focal_derivative(V ray){
    V d(-ray[0],-ray[1],0);return d-ray*ray.dot(d);
}
double bundle_cost(const std::vector<M>& rotations,const std::vector<Edge>& edges,double log_scale){
    constexpr double delta=.008;double cost=0;
    for(const auto& e:edges)for(size_t i=0;i<e.rays_a.size();++i){
        double n=cv::norm(rotations[e.a]*scaled_ray(e.rays_a[i],log_scale)-rotations[e.b]*scaled_ray(e.rays_b[i],log_scale));
        cost+=n<=delta?.5*n*n:delta*(n-.5*delta);
    }
    return cost;
}
double refine_bundle(std::vector<M>& rotations,const std::vector<Edge>& edges,bool optimize_focal){
    int poses=int(3*(rotations.size()-1)),n=poses+(optimize_focal?1:0);
    double damping=1e-4,log_scale=0;
    double cost=bundle_cost(rotations,edges,log_scale);
    for(int iteration=0;iteration<30;++iteration){
        cv::Mat normal=cv::Mat::zeros(n,n,CV_64F),gradient=cv::Mat::zeros(n,1,CV_64F);
        for(const auto& e:edges)for(size_t i=0;i<e.rays_a.size();++i){
            V ra=scaled_ray(e.rays_a[i],log_scale),rb=scaled_ray(e.rays_b[i],log_scale);
            V a=rotations[e.a]*ra,b=rotations[e.b]*rb,res=a-b;
            V jf=rotations[e.a]*focal_derivative(ra)-rotations[e.b]*focal_derivative(rb);

            double weight=std::min(1.,.008/std::max(1e-12,cv::norm(res)));
            M j[2]={-skew(a),skew(b)};size_t ids[2]={e.a,e.b};
            if(optimize_focal){
                gradient.at<double>(poses)+=weight*jf.dot(res);
                normal.at<double>(poses,poses)+=weight*jf.dot(jf);
            }
            for(int s=0;s<2;++s)if(ids[s]){
                int row=int(3*(ids[s]-1));V g=j[s].t()*res;
                for(int k=0;k<3;++k)gradient.at<double>(row+k)+=weight*g[k];
                if(optimize_focal){
                    V cross=j[s].t()*jf;
                    for(int k=0;k<3;++k){
                        normal.at<double>(row+k,poses)+=weight*cross[k];
                        normal.at<double>(poses,row+k)+=weight*cross[k];
                    }
                }
                for(int t=0;t<2;++t)if(ids[t]){
                    int col=int(3*(ids[t]-1));M block=j[s].t()*j[t];
                    for(int k=0;k<3;++k)for(int l=0;l<3;++l)normal.at<double>(row+k,col+l)+=weight*block(k,l);
                }
            }
        }
        for(int i=0;i<n;++i)normal.at<double>(i,i)+=damping*std::max(1.,normal.at<double>(i,i));
        cv::Mat update;
        if(!cv::solve(normal,-gradient,update,cv::DECOMP_CHOLESKY)||!cv::checkRange(update))break;
        if(cv::norm(update)<1e-9)break;
        auto candidate=rotations;
        for(size_t i=1;i<rotations.size();++i){
            V v(update.at<double>(int(3*(i-1))),update.at<double>(int(3*(i-1)+1)),update.at<double>(int(3*(i-1)+2)));
            double length=cv::norm(v);if(length>.1)v*=.1/length;
            M increment;cv::Rodrigues(v,increment);candidate[i]=increment*rotations[i];
        }
        double trial=log_scale;
        if(optimize_focal)trial=std::clamp(log_scale+std::clamp(update.at<double>(poses),-.05,.05),std::log(.8),std::log(1.25));
        double next=bundle_cost(candidate,edges,trial);
        if(std::isfinite(next)&&next<cost){rotations.swap(candidate);log_scale=trial;double improvement=cost-next;cost=next;damping=std::max(1e-9,damping*.3);if(improvement<1e-12)break;}
        else{damping*=10;if(damping>1e8)break;}
    }
    return std::exp(log_scale);
}
}
extern "C" hdrer_status hdrer_rotation_estimate_focal(const hdrer_panorama_reference* refs,size_t count,double* ratio,double* residual){
    if(!refs||!ratio||!residual||count<2||count>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<Feature> features;
        for(size_t i=0;i<count;++i){
            const auto& r=refs[i];
            if(!r.bgr||!dims(r.width,r.height)||r.stride<size_t(r.width)*3||(r.height>1&&r.stride>(SIZE_MAX-size_t(r.width)*3)/(r.height-1)))return HDRER_INVALID_ARGUMENT;
            features.push_back(extract(r));
        }
        std::vector<FocalEdge> edges;
        for(size_t i=0;i<count;++i)for(size_t j=i+1;j<count;++j){FocalEdge edge;if(focal_edge(features[i],features[j],refs[i],refs[j],edge))edges.push_back(edge);}
        if(edges.empty())return HDRER_NUMERIC_ERROR;
        auto cost=[&](double r){
            double sum=0,weight=0;
            for(auto& e:edges){double v=focal_cost(e,r);sum+=e.weight*v*v;weight+=e.weight;}
            return std::sqrt(sum/weight);
        };
        double lo=std::log(.15),hi=std::log(10.),step=(hi-lo)/96;
        int best=-1;double value=1e100;
        for(int i=0;i<=96;++i){double v=cost(std::exp(lo+i*step));if(v<value){value=v;best=i;}}
        if(best<=0||best>=96)return HDRER_NUMERIC_ERROR;
        double left=lo+(best-1)*step,right=lo+(best+1)*step;
        for(int i=0;i<40;++i){double a=(2*left+right)/3,b=(left+2*right)/3;if(cost(std::exp(a))<cost(std::exp(b)))right=b;else left=a;}
        double r=std::exp((left+right)/2),err=cost(r);
        // Reject weakly identifiable or inconsistent calibrations.
        if(!std::isfinite(err)||err>.09||std::min(cost(r*.8),cost(r*1.25))-err<.015)return HDRER_NUMERIC_ERROR;
        *ratio=r;*residual=err;return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}
static hdrer_status solve_rotation(const hdrer_panorama_reference* refs,const double* focal,size_t count,hdrer_rotation_camera* cameras,double* loop,bool optimize_focal,const hdrer_rotation_camera* intrinsics=nullptr,const hdrer_lens_distortion* distortion=nullptr){
    if(!refs||(!focal&&!intrinsics)||!cameras||!loop||count<2||count>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<Feature> features;std::vector<hdrer_rotation_camera> c;
        for(size_t i=0;i<count;++i){
            auto& r=refs[i];
            if(!r.bgr||!dims(r.width,r.height)||r.stride<size_t(r.width)*3||(r.height>1&&r.stride>(SIZE_MAX-size_t(r.width)*3)/(r.height-1))||(!intrinsics&&(!std::isfinite(focal[i])||focal[i]<=0)))return HDRER_INVALID_ARGUMENT;
            hdrer_rotation_camera camera{r.width,r.height,0,0,0,0,{1,0,0,0,1,0,0,0,1}};
            if(intrinsics){
                const auto& k=intrinsics[i];
                if(k.width!=r.width||k.height!=r.height)return HDRER_INVALID_ARGUMENT;
                camera.fx=k.fx;camera.fy=k.fy;camera.cx=k.cx;camera.cy=k.cy;
            }else{camera.fx=camera.fy=focal[i];camera.cx=(r.width-1)*.5;camera.cy=(r.height-1)*.5;}
            if(!valid(camera))return HDRER_INVALID_ARGUMENT;
            if(distortion){const auto& d=distortion[i];for(double v:{d.k1,d.k2,d.p1,d.p2,d.k3})if(!std::isfinite(v)||std::abs(v)>3)return HDRER_INVALID_ARGUMENT;}
            c.push_back(camera);
            features.push_back(extract(r));
        }
        std::vector<Edge> edges;
        for(size_t i=0;i<count;++i)for(size_t j=i+1;j<count;++j){
            Edge e{i,j,M::eye(),0,{},{}};if(estimate(features[i],features[j],c[i],c[j],e,distortion?distortion+i:nullptr,distortion?distortion+j:nullptr))edges.push_back(e);
        }
        std::stable_sort(edges.begin(),edges.end(),[](const Edge& a,const Edge& b){return a.weight>b.weight;});
        std::vector<M> rotations(count,M::eye());std::vector<bool> known(count,false);known[0]=true;
        for(size_t i=1;i<count;++i){
            auto e=std::find_if(edges.begin(),edges.end(),[&](const Edge& x){return known[x.a]!=known[x.b];});
            if(e==edges.end())return HDRER_NUMERIC_ERROR;
            if(known[e->a]){rotations[e->b]=rotations[e->a]*e->r;known[e->b]=true;}
            else{rotations[e->a]=rotations[e->b]*e->r.t();known[e->a]=true;}
        }
        // Weighted rotation-graph refinement; fix the first camera as gauge.
        // This averages edge rotations, not a pixel-level bundle adjustment.
        auto objective=[&](const std::vector<M>& rs){
            double sum=0;for(auto& e:edges){double d=cv::norm(rs[e.a]*e.r-rs[e.b]);sum+=e.weight*d*d;}return sum;
        };
        double previous=objective(rotations);
        for(int iter=0;iter<30;++iter){
            auto candidate=rotations;
            for(size_t i=1;i<count;++i){
                M sum=M::zeros();double weight=0;
                for(auto& e:edges){
                    if(e.a==i){sum+=e.weight*(rotations[e.b]*e.r.t());weight+=e.weight;}
                    else if(e.b==i){sum+=e.weight*(rotations[e.a]*e.r);weight+=e.weight;}
                }
                if(weight>0)candidate[i]=nearest_rotation(sum+weight*rotations[i]);
            }
            double next=objective(candidate);
            if(!std::isfinite(next)||next>=previous)break;
            rotations.swap(candidate);if(previous-next<1e-12)break;previous=next;
        }
        double scale=refine_bundle(rotations,edges,optimize_focal);
        for(auto& camera:c){camera.fx*=scale;camera.fy*=scale;}
        double worst=0;
        for(auto& e:edges){
            M relative=e.r;
            if(optimize_focal){
                M covariance=M::zeros();
                for(size_t i=0;i<e.rays_a.size();++i){
                    V a=scaled_ray(e.rays_a[i],std::log(scale)),b=scaled_ray(e.rays_b[i],std::log(scale));
                    for(int j=0;j<3;++j)for(int k=0;k<3;++k)covariance(j,k)+=a[j]*b[k];
                }
                relative=nearest_rotation(covariance);
            }
            M error=rotations[e.a]*relative*rotations[e.b].t();
            double a=std::acos(std::clamp((error(0,0)+error(1,1)+error(2,2)-1)*.5,-1.,1.));
            worst=std::max(worst,a);
        }
        if(worst>.035)return HDRER_NUMERIC_ERROR;
        for(size_t i=0;i<count;++i){M R=nearest_rotation(rotations[i]);std::copy_n(R.val,9,c[i].rotation);}
        std::copy(c.begin(),c.end(),cameras);*loop=worst;return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}
extern "C" hdrer_status hdrer_rotation_solve(const hdrer_panorama_reference* refs,const double* focal,size_t count,hdrer_rotation_camera* cameras,double* loop){
    return solve_rotation(refs,focal,count,cameras,loop,false);
}
extern "C" hdrer_status hdrer_rotation_solve_calibrated(const hdrer_panorama_reference* refs,const hdrer_rotation_camera* intrinsics,size_t count,hdrer_rotation_camera* cameras,double* loop){
    if(!intrinsics)return HDRER_INVALID_ARGUMENT;
    return solve_rotation(refs,nullptr,count,cameras,loop,false,intrinsics);
}
extern "C" hdrer_status hdrer_rotation_solve_distorted(const hdrer_panorama_reference* refs,const hdrer_rotation_camera* intrinsics,const hdrer_lens_distortion* distortion,size_t count,hdrer_rotation_camera* cameras,double* loop){
    if(!intrinsics||!distortion)return HDRER_INVALID_ARGUMENT;
    return solve_rotation(refs,nullptr,count,cameras,loop,false,intrinsics,distortion);
}
extern "C" hdrer_status hdrer_rotation_solve_refined(const hdrer_panorama_reference* refs,const double* focal,size_t count,hdrer_rotation_camera* cameras,double* loop){
    return solve_rotation(refs,focal,count,cameras,loop,true);
}
static hdrer_status rotation_bounds(const hdrer_rotation_camera* cameras,size_t count,hdrer_projection projection,double scale,uint64_t max_pixels,hdrer_rotation_canvas* canvas,const hdrer_lens_distortion* distortion){
    if(!cameras||!canvas||count<1||count>16||!std::isfinite(scale)||scale<=0||!max_pixels||max_pixels>200000000||(projection!=HDRER_SPHERICAL&&projection!=HDRER_CYLINDRICAL))return HDRER_INVALID_ARGUMENT;
    try{
        auto project=[&](size_t i,V p){
            const auto& c=cameras[i];double x=p[0]/p[2],y=p[1]/p[2];
            if(distortion){const auto& d=distortion[i];double r=x*x+y*y,f=1+r*(d.k1+r*(d.k2+r*d.k3));if(!std::isfinite(f)||f<=0)return cv::Point2d(-1e100,-1e100);double a=x*f+2*d.p1*x*y+d.p2*(r+2*x*x);y=y*f+d.p1*(r+2*y*y)+2*d.p2*x*y;x=a;}
            return cv::Point2d(c.fx*x+c.cx,c.fy*y+c.cy);
        };
        std::vector<double> longitude;double low=1e100,high=-1e100;
        for(size_t i=0;i<count;++i){
            auto& c=cameras[i];if(!valid(c))return HDRER_INVALID_ARGUMENT;M R(c.rotation);
            if(distortion){const auto& d=distortion[i];for(double v:{d.k1,d.k2,d.p1,d.p2,d.k3})if(!std::isfinite(v)||std::abs(v)>3)return HDRER_INVALID_ARGUMENT;}
            // Reject cameras containing either pole: longitude bounds become ambiguous.
            for(double sign:{-1.,1.}){V p=R.t()*V(0,sign,0);if(p[2]>0){auto uv=project(i,p);double x=uv.x,y=uv.y;if(x>=0&&x<=c.width-1&&y>=0&&y<=c.height-1)return HDRER_NUMERIC_ERROR;}}
            for(int edge=0;edge<4;++edge)for(int k=0;k<=512;++k){
                double t=k/512.,x=edge<2?t*(c.width-1):(edge==2?0:c.width-1),y=edge>=2?t*(c.height-1):(edge==0?0:c.height-1);
                V ray((x-c.cx)/c.fx,(y-c.cy)/c.fy,1);
                if(distortion){
                    const auto& d=distortion[i];M K(c.fx,0,c.cx,0,c.fy,c.cy,0,0,1);
                    std::vector<cv::Point2d> in{{x,y}},out;
                    cv::undistortPoints(in,out,K,cv::Vec<double,5>(d.k1,d.k2,d.p1,d.p2,d.k3));
                    ray=V(out[0].x,out[0].y,1);
                    auto uv=project(i,ray);if(!std::isfinite(uv.x)||!std::isfinite(uv.y)||std::hypot(uv.x-x,uv.y-y)>1.)return HDRER_NUMERIC_ERROR;
                }
                V p=R*ray;
                double radius=std::hypot(p[0],p[2]);if(radius<1e-8)return HDRER_NUMERIC_ERROR;
                double theta=std::atan2(p[0],p[2]);if(theta<0)theta+=2*pi;
                longitude.push_back(theta);double v=projection==HDRER_SPHERICAL?std::atan2(p[1],radius):p[1]/radius;
                low=std::min(low,v);high=std::max(high,v);
            }
        }
        std::sort(longitude.begin(),longitude.end());double gap=0,start=0;
        for(size_t i=0;i<longitude.size();++i){double next=i+1<longitude.size()?longitude[i+1]:longitude[0]+2*pi;double d=next-longitude[i];if(d>gap){gap=d;start=next;}}
        // A dense boundary sample alone cannot establish closure. Verify a
        // continuous horizontal ring of rays inside actual camera footprints.
        // Use half-pixel angular steps at output scale, with a bounded minimum.
        bool full=false;
        if(gap<.1){
            if(scale>32766/(2*pi))return HDRER_INVALID_ARGUMENT;
            const int samples=std::max(720,int(std::ceil(4*pi*scale)));
            // Search for a common latitude, allowing a pitched capture ring.
            for(int row=0;row<=32&&!full;++row){
                double v=low+(high-low)*row/32.;
                if(row==0)v=(low+high)*.5;
                bool complete=true;
                for(int x=0;x<samples&&complete;++x){
                    double theta=2*pi*(x+.5)/samples;
                    double radial=projection==HDRER_SPHERICAL?std::cos(v):1.;
                    V ray(radial*std::sin(theta),projection==HDRER_SPHERICAL?std::sin(v):v,radial*std::cos(theta));
                    bool seen=false;
                    for(size_t i=0;i<count&&!seen;++i){
                        const auto& c=cameras[i];V q=M(c.rotation).t()*ray;
                        if(q[2]<=1e-10)continue;
                        auto uv=project(i,q);double px=uv.x,py=uv.y;
                        seen=px>=1&&py>=1&&px<=c.width-2.&&py<=c.height-2.;
                    }
                    complete=seen;
                }
                full=complete;
            }
            if(!full)return HDRER_NUMERIC_ERROR;
        }
        // Two-pixel conservative padding for sampled partial-view bounds.
        double theta0=start-2/scale,v0=low-2/scale,end=high+2/scale;
        if(projection==HDRER_SPHERICAL){v0=std::max(v0,-pi/2);end=std::min(end,pi/2);}
        double w;
        if(full){
            // Exact periodic longitude lattice, without a duplicated seam column.
            w=std::ceil(2*pi*scale);
            scale=w/(2*pi);
            theta0=-pi;
            v0=low-2/scale;end=high+2/scale;
            if(projection==HDRER_SPHERICAL){v0=std::max(v0,-pi/2);end=std::min(end,pi/2);}
        }else w=std::ceil((2*pi-gap)*scale+4);
        double h=std::ceil((end-v0)*scale);
        if(projection==HDRER_SPHERICAL&&v0+h/scale>pi/2)h=std::floor((pi/2-v0)*scale);
        if(w<1||h<1||w>32766||h>32766||w*h>max_pixels||w/scale>2*pi+1e-8)return HDRER_INVALID_ARGUMENT;
        *canvas={uint32_t(w),uint32_t(h),scale,theta0,v0};return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" hdrer_status hdrer_rotation_bounds(const hdrer_rotation_camera* c,size_t n,hdrer_projection p,double scale,uint64_t max,hdrer_rotation_canvas* out){return rotation_bounds(c,n,p,scale,max,out,nullptr);}
extern "C" hdrer_status hdrer_rotation_bounds_distorted(const hdrer_rotation_camera* c,const hdrer_lens_distortion* d,size_t n,hdrer_projection p,double scale,uint64_t max,hdrer_rotation_canvas* out){if(!d)return HDRER_INVALID_ARGUMENT;return rotation_bounds(c,n,p,scale,max,out,d);}

extern "C" hdrer_status hdrer_rotation_estimate_radial(const hdrer_panorama_reference* refs,
    const hdrer_rotation_camera* cameras,size_t count,double* k1){
    if(!refs||!cameras||!k1||count<2||count>16)return HDRER_INVALID_ARGUMENT;
    *k1=0;
    try{
        struct Pair{std::vector<cv::Point2d> a,b;};
        std::vector<Feature> f;
        for(size_t i=0;i<count;++i){
            if(!valid(cameras[i])||!refs[i].bgr||refs[i].width!=cameras[i].width||
               refs[i].height!=cameras[i].height||refs[i].stride<size_t(refs[i].width)*3)return HDRER_INVALID_ARGUMENT;
            f.push_back(extract(refs[i]));
        }
        std::vector<Pair> pairs;
        for(size_t a=0;a<count;++a)for(size_t b=a+1;b<count;++b){
            if(f[a].desc.rows<2||f[b].desc.rows<2)continue;
            auto ab=matches(f[a].desc,f[b].desc),ba=matches(f[b].desc,f[a].desc);
            Pair pair;double minr=10,maxr=0;
            auto norm=[&](size_t i,cv::Point2f p){return cv::Point2d((p.x/f[i].sx-cameras[i].cx)/cameras[i].fx,(p.y/f[i].sy-cameras[i].cy)/cameras[i].fy);};
            M A(cameras[a].rotation),B(cameras[b].rotation);
            for(size_t j=0;j<ab.size();++j)if(ab[j]>=0&&ba[ab[j]]==int(j)){
                auto u=norm(a,f[a].points[j].pt),v=norm(b,f[b].points[ab[j]].pt);
                if(angle(A*unit(V(u.x,u.y,1)),B*unit(V(v.x,v.y,1)))>.06)continue;
                double r=cv::norm(u);minr=std::min(minr,r);maxr=std::max(maxr,r);
                pair.a.push_back(u);pair.b.push_back(v);
            }
            if(pair.a.size()>=40&&maxr-minr>.20)pairs.push_back(std::move(pair));
        }
        if(pairs.empty())return HDRER_OK;
        auto undistort=[](cv::Point2d p,double k){
            double r2=p.dot(p),s=1;
            for(int i=0;i<8;++i){double factor=1+k*r2*s*s;if(factor<.5)return V(0,0,1);s=1/factor;}
            return unit(V(p.x*s,p.y*s,1));
        };
        auto score=[&](double k,bool heldout){
            std::vector<double> errors;
            for(const auto& p:pairs){
                M covariance=M::zeros();
                for(size_t i=0;i<p.a.size();++i)if(i%4!=0){
                    auto u=undistort(p.a[i],k),v=undistort(p.b[i],k);
                    for(int y=0;y<3;++y)for(int x=0;x<3;++x)covariance(y,x)+=u[y]*v[x];
                }
                M R=nearest_rotation(covariance);
                for(size_t i=0;i<p.a.size();++i)if((i%4==0)==heldout)
                    errors.push_back(angle(undistort(p.a[i],k),R*undistort(p.b[i],k)));
            }
            if(errors.size()<10)return 1.;
            std::sort(errors.begin(),errors.end());return errors[errors.size()/2]+.5*errors[errors.size()*3/4];
        };
        double baseline=score(0,false),best=baseline,coefficient=0;
        for(int i=-12;i<=12;++i){
            double k=i*.01,cost=score(k,false);
            if(cost<best){best=cost;coefficient=k;}
        }
        double val=score(0,true),trial=score(coefficient,true);
        if(std::abs(coefficient)>=.02&&std::abs(coefficient)<.12&&
           best<baseline*.8&&trial<val*.8&&val-trial>.0008)*k1=coefficient;
        return HDRER_OK;
    }catch(const std::bad_alloc&){return HDRER_OUT_OF_MEMORY;}
    catch(...){return HDRER_NUMERIC_ERROR;}
}
