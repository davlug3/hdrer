#pragma once
#include <cmath>

namespace hdrer {
// Reject truncated peaks and distant competing matches in either direction.
template<class Score>
bool reliable_peak(int x,int y,int radius,double peak,Score score){
    if(!(peak>=.82)||x<=0||y<=0||x>=2*radius||y>=2*radius)return false;
    for(int row=0;row<=2*radius;++row)
        for(int col=0;col<=2*radius;++col)
            if((std::abs(col-x)>1||std::abs(row-y)>1)&&
               !(peak-score(row,col)>=.045))return false;
    return true;
}
}
