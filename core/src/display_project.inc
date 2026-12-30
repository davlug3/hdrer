// Derived, read-only render from the project's scene-linear buffer.
// Coarse log-luminance grid gives bounded-memory local adaptation.
// Durand-style base/detail is an approximation using range-weighted grid
// interpolation, not a pixel-domain bilateral Durand reference port.
struct Development {
    hdrer::Grade grade;
    bool saved=false;
    float ev=0;
    int tone=0;
    double contrast=0,highlights=0,shadows=0,whites=0,blacks=0;
    bool tonal() const {return contrast||highlights||shadows||whites||blacks;}
    double luminance(double y) const {
        if(!tonal())return y;
        const double t=std::max(0.,y)/(std::max(0.,y)+.18);
        return y*std::exp2(contrast*(2*t-1)+highlights*t*t+shadows*(1-t)*(1-t)+whites*t+blacks*(1-t));
    }
};
Development parse_development(std::istream& in){
    Development d;int version=0;
    require(bool(in>>version>>d.ev>>d.tone>>d.contrast>>d.highlights>>d.shadows>>d.whites>>d.blacks)
        &&(version>=1&&version<=6)&&std::isfinite(d.ev)&&std::abs(d.ev)<=24&&d.tone>=0&&d.tone<=7);
    for(double v:{d.contrast,d.highlights,d.shadows,d.whites,d.blacks})
        require(std::isfinite(v)&&std::abs(v)<=10);
    if(version>=2)require(d.grade.read(in));
    if(version>=3)require(d.grade.extensions(in,version==4||version>=5,version>=5,version>=6));
    in>>std::ws;require(in.eof());d.saved=true;return d;
}
Development read_development(const std::filesystem::path& root,float legacy_ev){
    const auto path=root/"develop.v1";
    if(!std::filesystem::exists(path)){Development d;d.ev=legacy_ev;return d;}
    std::ifstream in(path);return parse_development(in);
}
struct DisplayRender {
    const float* data;const uint8_t* mask;uint32_t w,h;
    bool hdr;int method,transfer;double scale=1,peak=1;
    Development development;
    hdrer::display::Mat matrix;
    hdrer::display::Cube lut;
    std::unique_ptr<hdrer::display::IccMatrix> custom;
    const uint32_t cell=64;
    static constexpr int lumBins=16;
    uint32_t gw=0,gh=0;
    // Fast bilateral grid: spatial cells x 16 log-luminance bins holding
    // weighted sum of log luminance and total weight. Bounded memory.
    std::vector<double> grid,weights;
    using RGB=hdrer::display::RGB;
    RGB at(size_t i) const {auto p=data+i*3;return {p[2],p[1],p[0]};}
    DisplayRender(const float* pixels,const uint8_t* coverage,uint32_t width,uint32_t height,
        bool isHdr,int tone,int colorSpace,int tr,float ev,const char* cube,const char* icc=nullptr,Development d={}):
        data(pixels),mask(coverage),w(width),h(height),hdr(isHdr),method(tone),transfer(tr),development(d),
        matrix(hdrer::display::conversion(0,colorSpace)),lut(cube) {
        if(icc&&*icc){custom=std::make_unique<hdrer::display::IccMatrix>(icc);matrix=custom->matrix;}
        float key=1;
        if(hdr)check(hdrer_exposure_key(data,mask,w,h,size_t(w)*3,w,&key));
        scale=std::exp2(ev)*(hdr?(.18/.82)/key:1);
        if((hdr||d.grade.v[14])&&(method==2||method==5)){
            gw=(w+cell-1)/cell;gh=(h+cell-1)/cell;
            const size_t n=size_t(gw)*gh*lumBins;
            grid.assign(n,0);weights.assign(n,0);
            const double log_min=-10,log_max=10;
            for(uint32_t y=0;y<h;++y)for(uint32_t x=0;x<w;++x){
                size_t i=size_t(y)*w+x;if(!mask[i])continue;
                const double l=development.luminance(hdrer::display::luma(at(i))*scale);
                require(std::isfinite(l)&&l>=0);
                const double lg=std::log(std::max(1e-8,l));
                double u=(x+.5)/cell-.5,v=(y+.5)/cell-.5;
                double z=(std::log2(std::max(l,1e-8))-log_min)/(log_max-log_min)*(lumBins-1);
                int iu=int(std::floor(u)),iv=int(std::floor(v)),iz=int(std::floor(z));
                double fu=u-iu,fv=v-iv,fz=z-iz;
                for(int dz=0;dz<2;++dz)for(int dv=0;dv<2;++dv)for(int du=0;du<2;++du){
                    const int gu=std::clamp(iu+du,0,int(gw)-1);
                    const int gv=std::clamp(iv+dv,0,int(gh)-1);
                    const int gz=std::clamp(iz+dz,0,lumBins-1);
                    const double wt=(du?fu:1-fu)*(dv?fv:1-fv)*(dz?fz:1-fz);
                    const size_t g=(size_t(gv)*gw+gu)*lumBins+gz;
                    grid[g]+=lg*wt;weights[g]+=wt;
                }
            }
        }
        if((hdr||d.grade.v[14])&&method==1)for(size_t i=0;i<size_t(w)*h;++i)if(mask[i]){
            double v=development.luminance(hdrer::display::luma(at(i))*scale);require(std::isfinite(v));peak=std::max(peak,v);
        }
    }
    double local(uint32_t x,uint32_t y,double l) const {
        if(grid.empty())return 1;
        const double log_min=-10,log_max=10;
        double u=(x+.5)/cell-.5,v=(y+.5)/cell-.5;
        double z=(std::log2(std::max(l,1e-8))-log_min)/(log_max-log_min)*(lumBins-1);
        int iu=int(std::floor(u)),iv=int(std::floor(v)),iz=int(std::floor(z));
        double fu=u-iu,fv=v-iv,fz=z-iz;
        double sum=0,total=0;
        for(int dz=0;dz<2;++dz)for(int dv=0;dv<2;++dv)for(int du=0;du<2;++du){
            const int gu=std::clamp(iu+du,0,int(gw)-1);
            const int gv=std::clamp(iv+dv,0,int(gh)-1);
            const int gz=std::clamp(iz+dz,0,lumBins-1);
            const double wt=(du?fu:1-fu)*(dv?fv:1-fv)*(dz?fz:1-fz);
            const size_t g=(size_t(gv)*gw+gu)*lumBins+gz;
            sum+=grid[g]*wt;total+=weights[g]*wt;
        }
        if(total<=1e-12){
            // Empty neighborhood: fall back to the broadest spatial/range
            // average already accumulated at the nearest spatial cell.
            const int gu=std::clamp(int(std::lround(u)),0,int(gw)-1);
            const int gv=std::clamp(int(std::lround(v)),0,int(gh)-1);
            for(int gz=0;gz<lumBins;++gz){
                const size_t g=(size_t(gv)*gw+gu)*lumBins+gz;
                sum+=grid[g];total+=weights[g];
            }
            if(total<=1e-12)return 1;
        }
        return std::exp(sum/total);
    }
    RGB pixel(uint32_t x,uint32_t y) const {
        size_t i=size_t(y)*w+x;if(!mask[i])return {0,0,0};
        auto rgb=at(i);for(double v:rgb)require(std::isfinite(v));
        const auto& grade=development.grade;
        if(grade.detail)rgb=grade.spatial(rgb,x,y,w,h,[&](size_t j,RGB& n){
            if(!mask[j])return false;
            n=at(j);return true;
        });
        double y0=std::max(0.,hdrer::display::luma(rgb)),out=development.luminance(y0*scale);
        if(hdr)out=hdrer::display::tone(out,peak,local(x,y,out),method);
        else if(grade.v[14])out+=grade.v[14]*(hdrer::display::tone(out,peak,local(x,y,out),method)-out);
        for(auto& v:rgb)v=y0>1e-12?v*out/y0:0;
        if(grade.enabled){
            rgb=grade.color(rgb,2*(x+.5)/w-1,2*(y+.5)/h-1);
            out=hdrer::display::luma(rgb);
        }
        if(development.grade.grain>0||development.grade.halation>0){
            auto& gr=development.grade;
            if(gr.halation>0){
                double excess=0;int n=0;
                for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx){
                    const int xx=int(x)+dx,yy=int(y)+dy;
                    if(xx<0||yy<0||xx>=int(w)||yy>=int(h))continue;
                    const size_t j=size_t(yy)*w+xx;
                    if(!mask[j])continue;
                    excess+=std::max(0.,hdrer::display::luma(at(j))-.85);++n;
                }
                if(n){excess/=n;rgb[0]+=excess*gr.halation*.6;rgb[1]+=excess*gr.halation*.18;rgb[2]+=excess*gr.halation*.05;}
            }
            if(gr.grain>0){
                for(int c=0;c<3;++c){
                    uint64_t z=(uint64_t(i)+1)*0x9E3779B97F4A7C15ull^(uint64_t(c+1)*0xBF58476D1CE4E5B9ull);
                    z=(z^(z>>30))*0xBF58476D1CE4E5B9ull;
                    z=(z^(z>>27))*0x94D049BB133111EBull;
                    z^=z>>31;
                    const double u=double(z>>11)*(1./9007199254740992.)-.5;
                    rgb[c]=std::max(0.,rgb[c]+u*gr.grain*.08);
                }
            }
        }
        rgb=hdrer::display::gamut(hdrer::display::mul(matrix,rgb),out);
        for(int i=0;i<3;++i)rgb[i]=custom?custom->encode(rgb[i],i):
            hdrer::display::encode(rgb[i]*(transfer==4?.1:1),transfer);
        return lut.apply(rgb);
    }
};
void be(Bytes& b,uint32_t v,unsigned n=4){for(unsigned i=n;i>0;--i)b.push_back(uint8_t(v>>(8*(i-1))));}
void four(Bytes& b,const char* s){for(int i=0;i<4;++i)b.push_back(uint8_t(s[i]));}
void fixed(Bytes& b,double v){be(b,uint32_t(int32_t(std::lround(v*65536))));}
void put_be(Bytes& b,size_t i,uint32_t v){for(int j=0;j<4;++j)b[i+j]=uint8_t(v>>(24-8*j));}
Bytes icc_profile(int space,int transfer){
    using namespace hdrer::display;
    const auto p=spaces[space];
    const auto d50=RGB{.9642,1,.8249};
    auto matrix=mul(adapt(xy(p.wx,p.wy),d50),xyz(p));
    std::vector<std::pair<std::string,Bytes>> tags;
    auto xyzTag=[&](const char* name,RGB v){Bytes b;four(b,"XYZ ");be(b,0);for(double x:v)fixed(b,x);tags.emplace_back(name,b);};
    xyzTag("wtpt",d50);
    xyzTag("rXYZ",{matrix[0][0],matrix[1][0],matrix[2][0]});
    xyzTag("gXYZ",{matrix[0][1],matrix[1][1],matrix[2][1]});
    xyzTag("bXYZ",{matrix[0][2],matrix[1][2],matrix[2][2]});
    Bytes chad;four(chad,"sf32");be(chad,0);for(auto row:adapt(xy(p.wx,p.wy),d50))for(double v:row)fixed(chad,v);tags.emplace_back("chad",chad);
    Bytes trc;four(trc,"curv");be(trc,0);be(trc,4096);
    for(int i=0;i<4096;++i){double v=hdrer::display::decode(i/4095.,transfer);if(transfer==4)v/=0.1;be(trc,uint32_t(std::lround(clamp(v)*65535)),2);}
    for(auto name:{"rTRC","gTRC","bTRC"})tags.emplace_back(name,trc);
    const char* names[]={"sRGB","Display P3","Adobe RGB","Rec.709","Rec.2020","ACEScg"};
    const char* curves[]={"sRGB","gamma 2.199","Rec.709","HLG scene signal","PQ 1000 nit target","linear"};
    std::string name=std::string("HDRer ")+names[space]+" / "+curves[transfer];
    Bytes desc;four(desc,"desc");be(desc,0);be(desc,name.size()+1);
    for(char c:name)desc.push_back(uint8_t(c));desc.push_back(0);
    be(desc,0);be(desc,0);be(desc,0,2);desc.push_back(0);desc.resize(desc.size()+67,0);tags.emplace_back("desc",desc);
    Bytes copyright;four(copyright,"text");be(copyright,0);zstr(copyright,"Generated by HDRer");tags.emplace_back("cprt",copyright);
    Bytes profile(128,0);
    put_be(profile,8,0x02100000);std::memcpy(profile.data()+12,"mntrRGB XYZ ",12);
    profile[24]=7;profile[25]=234;profile[27]=1;profile[29]=1;
    std::memcpy(profile.data()+36,"acsp",4);std::memcpy(profile.data()+80,"HDRR",4);
    Bytes white;for(double v:d50)fixed(white,v);std::copy(white.begin(),white.end(),profile.begin()+68);
    be(profile,tags.size());size_t index=profile.size();profile.resize(index+12*tags.size());
    for(auto& t:tags){
        while(profile.size()%4)profile.push_back(0);
        std::memcpy(profile.data()+index,t.first.data(),4);put_be(profile,index+4,profile.size());put_be(profile,index+8,t.second.size());index+=12;
        profile.insert(profile.end(),t.second.begin(),t.second.end());
    }
    while(profile.size()%4)profile.push_back(0);put_be(profile,0,profile.size());return profile;
}
void write_color_tiff(std::ostream& out,const DisplayRender& render,Crop crop,int space,int transfer){
    // Embed ICC colorimetry and a human-readable transfer declaration.
    const Bytes profile=render.custom?render.custom->bytes:icc_profile(space,transfer);
    std::string desc=transfer==4?"HDRer ST2084 PQ, 1000 cd/m2 target; relative scene tone map":
        transfer==3?"HDRer HLG scene signal; display OOTF not baked in":"HDRer display-referred RGB";
    Bytes description(desc.begin(),desc.end());description.push_back(0);
    constexpr uint32_t entries=15,bits=8+2+entries*12+4;
    uint32_t descriptionOffset=bits+8,iccOffset=descriptionOffset+description.size();
    uint32_t pixels=iccOffset+profile.size();if(pixels%2)++pixels;
    uint32_t size=crop.w*crop.h*8;
    Bytes header{'I','I'};le(header,42,2);le(header,8,4);le(header,entries,2);
    auto tag=[&](uint32_t id,uint32_t type,uint32_t count,uint32_t v){le(header,id,2);le(header,type,2);le(header,count,4);le(header,v,4);};
    tag(256,4,1,crop.w);tag(257,4,1,crop.h);tag(258,3,4,bits);tag(259,3,1,1);
    tag(262,3,1,2);tag(270,2,description.size(),descriptionOffset);tag(273,4,1,pixels);
    tag(274,3,1,1);tag(277,3,1,4);tag(278,4,1,crop.h);tag(279,4,1,size);
    tag(284,3,1,1);tag(338,3,1,2);tag(339,3,1,1);tag(34675,7,profile.size(),iccOffset);
    le(header,0,4);for(int i=0;i<4;++i)le(header,16,2);
    header.insert(header.end(),description.begin(),description.end());header.insert(header.end(),profile.begin(),profile.end());header.resize(pixels,0);emit(out,header);
    Bytes row;row.reserve(size_t(crop.w)*8);
    for(uint32_t y=0;y<crop.h;++y){
        row.clear();
        for(uint32_t x=0;x<crop.w;++x){
            uint32_t px=x+crop.x,py=y+crop.y;auto rgb=render.pixel(px,py);
            for(double v:rgb)le(row,uint16_t(std::lround(hdrer::display::clamp(v)*65535)),2);
            le(row,render.mask[size_t(py)*render.w+px]?65535:0,2);
        }emit(out,row);
    }
}
