#pragma once
#include "hdrer/panorama.h"
#include <algorithm>
#include "hdrer/rotation.h"
#include <cstdint>
#include <vector>
namespace hdrer {
struct SeamMap {
    uint32_t width=0,height=0;
    double scale=1;
    std::vector<uint8_t> labels; // 0=no preference, 1..16=view index + 1
    uint8_t at(uint32_t x,uint32_t y) const {
        if(labels.empty())return 0;
        uint32_t px=std::min(width-1,uint32_t((x+.5)*scale));
        uint32_t py=std::min(height-1,uint32_t((y+.5)*scale));
        return labels[size_t(py)*width+px];
    }
};
hdrer_status planar_seamed_rows(const hdrer_panorama_view*,size_t,uint32_t,uint32_t,uint32_t,uint32_t,float*,uint8_t*,const SeamMap*);
hdrer_status rotational_seamed_rows(const hdrer_rotational_view*,size_t,hdrer_projection,double,double,double,uint32_t,uint32_t,uint32_t,uint32_t,float*,uint8_t*,const SeamMap*,const hdrer_lens_distortion* distortion=nullptr);
}
