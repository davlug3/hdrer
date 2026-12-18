// Shared by GLSL, Metal and the host parity test. All indices are words.
// Nonnegative finite IEEE float bit patterns sort as unsigned integers.
HDRER_KERNEL(
    uint pixels=data[0]; uint frames=data[1]; uint mode=data[2];
    if(id>=pixels)return;
    uint dst=4u+4u*frames*pixels+id*8u;
    // Mode 100: weighted geometric radiance mean. Input channels are
    // scene-linear floats; the fourth word holds the positive weight.
    // Mode 101: motion classification. Fourth word is well-exposed
    // score (zero for unusable samples); frame zero is the reference.
    if(mode==101u){
        uint anchor=0u; uint quality=0u;
        for(uint f=0u;f<frames;++f){
            uint pos=4u+4u*(f*pixels+id);
            uint well=data[pos+3u];
            uint score=well+((f==0u&&well>12u)?128u:0u);
            if(score>quality){quality=score;anchor=pos;}
        }
        uint motion=0u;
        if(quality>12u){
            for(uint f=0u;f<frames;++f){
                uint pos=4u+4u*(f*pixels+id);
                if(data[pos+3u]<=12u)continue;
                for(uint c=0u;c<3u;++c){
                    float delta=log2(max(HDRER_FLOAT(data[pos+c]),1e-12f))-log2(max(HDRER_FLOAT(data[anchor+c]),1e-12f));
                    if(abs(delta)>HDRER_FLOAT(data[3]))motion=1u;
                }
            }
        }
        float weightSum=0.0f; float b=0.0f; float g=0.0f; float r=0.0f;
        for(uint f=0u;f<frames;++f){
            uint pos=4u+4u*(f*pixels+id);
            float w=float(data[pos+3u])/127.0f; w*=w;
            if(w<=0.0f)continue;
            b+=log(max(HDRER_FLOAT(data[pos]),1e-12f))*w;
            g+=log(max(HDRER_FLOAT(data[pos+1u]),1e-12f))*w;
            r+=log(max(HDRER_FLOAT(data[pos+2u]),1e-12f))*w;
            weightSum+=w;
        }
        data[dst+2u]=HDRER_BITS(weightSum>0.0f?exp(b/max(weightSum,1e-12f)):0.0f);
        data[dst+3u]=HDRER_BITS(weightSum>0.0f?exp(g/max(weightSum,1e-12f)):0.0f);
        data[dst+4u]=HDRER_BITS(weightSum>0.0f?exp(r/max(weightSum,1e-12f)):0.0f);
        data[dst+5u]=HDRER_BITS(weightSum);
        data[dst]=motion; data[dst+1u]=quality;
        data[dst+7u]=id+1u;
        return;
    }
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
