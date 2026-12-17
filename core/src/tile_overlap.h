#pragma once
#include <cstddef>
#include <cstdint>
#include <vector>

namespace hdrer {
// Reconstruction cannot replace a central pixel with fewer than two valid
// observations. Examine already warped masks, not guessed geometric bounds.
class TileOverlap {
    size_t width,height;
    std::vector<uint8_t> seen;
    bool overlap=false;
public:
    TileOverlap(size_t w,size_t h):width(w),height(h),seen(w*h,0){}
    void observe(const uint8_t* central,size_t stride){
        if(overlap)return;
        for(size_t y=0;y<height;++y)for(size_t x=0;x<width;++x){
            if(!central[y*stride+x])continue;
            auto& cell=seen[y*width+x];
            if(cell){overlap=true;return;}
            cell=1;
        }
    }
    bool hasOverlap()const{return overlap;}
};
}
