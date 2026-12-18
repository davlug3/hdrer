// Shared by GLSL, Metal and the host parity test. All indices are words.
// Nonnegative finite IEEE float bit patterns sort as unsigned integers.
HDRER_KERNEL(
    uint pixels=data[0]; uint frames=data[1]; uint mode=data[2];
    if(id>=pixels)return;
    uint dst=4u+4u*frames*pixels+id*8u;
    // Mode 100: weighted geometric radiance mean. Input channels are
    // scene-linear floats; the fourth word holds the positive weight.
    if(mode==100u){
        float sum=0.0f;
        float b=0.0f; float g=0.0f; float r=0.0f;
        for(uint f=0u;f<frames;++f){
            uint pos=4u+4u*(f*pixels+id);
            float w=HDRER_FLOAT(data[pos+3u]);
            if(w<=0.0f)continue;
            b+=log(max(HDRER_FLOAT(data[pos]),1e-12f))*w;
            g+=log(max(HDRER_FLOAT(data[pos+1u]),1e-12f))*w;
            r+=log(max(HDRER_FLOAT(data[pos+2u]),1e-12f))*w;
            sum+=w;
        }
        data[dst]=HDRER_BITS(sum>0.0f?exp(b/max(sum,1e-12f)):0.0f);
        data[dst+1u]=HDRER_BITS(sum>0.0f?exp(g/max(sum,1e-12f)):0.0f);
        data[dst+2u]=HDRER_BITS(sum>0.0f?exp(r/max(sum,1e-12f)):0.0f);
        data[dst+3u]=HDRER_BITS(sum);
        data[dst+7u]=id+1u;
        return;
    }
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
