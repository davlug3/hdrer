// Shared by GLSL, Metal and the host parity test. All indices are words.
// Nonnegative finite IEEE float bit patterns sort as unsigned integers.
HDRER_KERNEL(
    uint pixels=data[0]; uint frames=data[1]; uint mode=data[2];
    if(id>=pixels)return;
    uint dst=4u+4u*frames*pixels+id*8u;
    for(uint c=0u;c<3u;++c){
        uint values[16];
        uint n=0u; uint lo=0xffffffffu; uint hi=0u;
        for(uint f=0u;f<frames;++f){
            uint pos=4u+4u*(f*pixels+id);
            if(data[pos+3u]==0u)continue;
            uint v=data[pos+c];
            if(mode==6u){
                uint j=n;
                while(j>0u && values[j-1u]>v){
                    values[j]=values[j-1u];
                    --j;
                }
                values[j]=v;
            }else{
                if(v<lo)lo=v;
                if(v>hi)hi=v;
            }
            ++n;
        }
        if(n==0u){lo=0u;hi=0u;}
        else if(mode==6u){lo=values[(n-1u)/2u];hi=values[n/2u];}
        else if(mode==4u)lo=hi;
        else hi=lo;
        data[dst+c]=lo;
        data[dst+4u+c]=hi;
        if(c==0u)data[dst+3u]=n;
    }
    data[dst+7u]=id+1u;
)
