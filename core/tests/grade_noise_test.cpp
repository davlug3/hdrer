#include "grade.h"
#include <iostream>
#include <random>
#include <cassert>
int main(){
 using RGB=hdrer::Grade::RGB;
 hdrer::Grade g;g.detail=true;g.v[8]=-.05561;g.v[9]=.34453;g.v[10]=.85858;g.v[11]=.89552;
 std::mt19937 rng(23);std::normal_distribution<double> noise(0,.012);
 std::vector<RGB> pixels(128*64);double before=0,after=0,left=0,right=0;
 for(int i=0;i<8192;i++)for(auto&v:pixels[i])v=(i%128<64?.12:.65)+noise(rng);
 for(int i=0;i<8192;i++){
 int x=i%128;double ref=x<64?.12:.65;
 auto out=g.spatial(pixels[i],x,i/128,128,64,[&](size_t j,RGB& n){n=pixels.at(j);return true;});
 for(int k=0;k<3;k++){before+=pow(pixels[i][k]-ref,2);after+=pow(out[k]-ref,2);}
 if(x==63)left+=out[0];if(x==64)right+=out[0];
 }
 std::cout<<sqrt(after/before)<<" "<<(right-left)/64<<std::endl;
 assert(after<before*.6 && (right-left)/64>.49);
}
