#pragma once
#include <cstddef>
namespace hdrer {
// Agreement is symmetric but not transitive. A marginal reference can
// have a majority while a background observation has stronger support.
template<class Valid,class Agree,class Quality>
size_t majority_anchor(size_t n,size_t preferred,Valid valid,Agree agrees,Quality quality){
    // The native API accepts up to 250 frames. Keep scratch on the stack.
    if(n<3||n>250||preferred>=n||!valid(preferred))return preferred;
    unsigned char ids[250],votes[250];
    size_t count=1;
    ids[0]=static_cast<unsigned char>(preferred);
    votes[0]=1;
    for(size_t i=0;i<n;++i)if(i!=preferred&&valid(i)){
        ids[count]=static_cast<unsigned char>(i);
        votes[count++]=1;
    }
    if(count<3)return preferred;
    // Count each pair once. Preserve the fast path for static pixels.
    for(size_t i=0;i<count;++i){
        for(size_t j=i+1;j<count;++j)if(agrees(ids[i],ids[j])){
            ++votes[i];
            ++votes[j];
        }
        if(i==0&&votes[0]==count)return preferred;
    }
    size_t best=0;
    for(size_t i=1;i<count;++i){
        if(votes[i]>votes[best]||(best!=0&&votes[i]==votes[best]&&
            quality(ids[i])>quality(ids[best])))best=i;
    }
    return votes[best]>count/2?ids[best]:preferred;
}
}
