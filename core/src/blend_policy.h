#pragma once
#include <algorithm>
#include <cmath>
#include <cstddef>
namespace hdrer {
// Per-pixel robust radiance consensus. In consistent overlaps preserve
// feather blending; in conflicting overlaps favor a reliable source.
// This is not a globally optimized seam or a Laplacian pyramid.
struct BlendSample { double color[3]; double weight; unsigned source; };
inline void robust_blend(const BlendSample* samples,size_t n,float* out,unsigned preferred=0){
    double sum[3]={},total=0;
    if(!n){out[0]=out[1]=out[2]=0;return;}
    size_t anchor=0;
    double best=-1;
    auto distance=[](const BlendSample& a,const BlendSample& b){
        double d=0;for(int c=0;c<3;++c){double hi=std::max(a.color[c],b.color[c]);d=std::max(d,std::abs(a.color[c]-b.color[c])/std::max(hi,1e-12));}return d;
    };
    // Pick a weighted medoid supported by nearby observations, with a
    // deterministic view-order tie break. No per-image gain or tone mapping.
    for(size_t i=0;i<n;++i){double score=0;for(size_t j=0;j<n;++j){double d=distance(samples[i],samples[j]);score+=samples[j].weight*std::max(0.,1.-d/.25);}if(score>best){best=score;anchor=i;}}
    if(preferred)for(size_t i=0;i<n;++i)if(samples[i].source==preferred){anchor=i;break;}
    for(size_t i=0;i<n;++i){double d=distance(samples[i],samples[anchor]);double t=std::clamp((.30-d)/.20,0.,1.);double w=samples[i].weight*t*t*(3.-2.*t);total+=w;for(int c=0;c<3;++c)sum[c]+=samples[i].color[c]*w;}
    for(int c=0;c<3;++c)out[c]=float(sum[c]/total);
}
}
