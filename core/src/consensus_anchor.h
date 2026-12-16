#pragma once
#include <cstddef>
namespace hdrer {
// Select a real observation supported by a strict majority of usable frames.
// Never invent a sample or switch an ambiguous two-frame disagreement.
template<class Valid,class Agree,class Quality>
size_t majority_anchor(size_t n,size_t preferred,Valid valid,Agree agrees,Quality quality){
    size_t usable=0,support=0;
    for(size_t i=0;i<n;++i)if(valid(i)){
        ++usable;if(i==preferred||agrees(preferred,i))++support;
    }
    if(usable<3||support>usable/2)return preferred;
    size_t best=preferred,best_support=support;
    for(size_t i=0;i<n;++i)if(i!=preferred&&valid(i)){
        size_t votes=0;
        for(size_t j=0;j<n;++j)if(valid(j)&&(i==j||agrees(i,j)))++votes;
        if(votes>best_support||(votes==best_support&&quality(i)>quality(best))){
            best=i;best_support=votes;
        }
    }
    return best_support>usable/2?best:preferred;
}
}
