#include <libraw/libraw.h>
#include <iostream>
#include <fstream>
#include <filesystem>

int main(int argc, char** argv) {
    if (argc != 3) {
        std::cerr << "usage: hdrer-raw-decode input.raw output.ppm\n";
        return 2;
    }
    if (std::filesystem::exists(argv[2])) {
        std::cerr << "Output already exists\n";
        return 2;
    }
    LibRaw raw;
    int rc=raw.open_file(argv[1]);
    if (rc == LIBRAW_SUCCESS) rc=raw.unpack();
    if (rc != LIBRAW_SUCCESS) {
        std::cerr << libraw_strerror(rc) << "\n";
        return 1;
    }
    auto& p=raw.imgdata.params;
    p.output_bps=16;
    p.output_color=1; // linear sRGB primaries
    p.gamm[0]=p.gamm[1]=1.0;
    p.no_auto_bright=1;
    p.adjust_maximum_thr=0;
    p.use_auto_wb=0;
    p.use_camera_wb=0; // fixed camera daylight coefficients
    p.highlight=0; // no synthetic highlight reconstruction
    p.user_qual=3;
    p.output_tiff=0;
    rc=raw.dcraw_process();
    if (rc==LIBRAW_SUCCESS) rc=raw.dcraw_ppm_tiff_writer(argv[2]);
    if (rc!=LIBRAW_SUCCESS) {
        std::cerr << libraw_strerror(rc) << "\n";
        return 1;
    }
    return 0;
}
