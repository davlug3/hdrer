#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace hdrer {
// Inspection texture encoding only: sign plus 15-bit log2 magnitude,
// two RGB8 texels per scene-linear RGB sample. Zero has its own code.
// This is NOT an export/intermediate format.
inline uint16_t proof_log16(double value){
    if(value==0)return 0;
    const double lg=std::clamp(std::log2(std::abs(value)),-32.,32.);
    const auto magnitude=uint16_t(1+std::lround((lg+32.)*(32766./64.)));
    return uint16_t(magnitude+(value<0?32768:0));
}
inline double proof_log16_decode(uint16_t code){
    const auto magnitude=uint16_t(code&32767);
    if(!magnitude)return 0;
    return ((code&32768)?-1.:1.)*std::exp2((magnitude-1)*(64./32766.)-32.);
}
}
