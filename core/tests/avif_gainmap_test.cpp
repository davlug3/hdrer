#include "hdrer/avif_gainmap.h"
#include <avif/avif.h>
#include <cmath>
#include <cstdio>
#include <vector>

int main() {
    constexpr uint32_t w = 64, h = 48;
    std::vector<uint8_t> sdr(size_t(w) * h * 3), gain(size_t(w / 4) * (h / 4), 128);
    for (uint32_t y = 0; y < h; ++y)
        for (uint32_t x = 0; x < w; ++x)
            for (int c = 0; c < 3; ++c)
                sdr[(size_t(y) * w + x) * 3 + c] = uint8_t((x * 4 + y * 2 + c * 30) % 256);
    size_t need = 0;
    hdrer_status st = hdrer_avif_write_gainmap_v1(sdr.data(), gain.data(), w, h,
                                                  w / 4, h / 4, 2.0, nullptr, 0, &need);
    if (st != HDRER_OK || need == 0) { std::fprintf(stderr, "query st=%d need=%zu\n", int(st), need); return 1; }
    std::vector<uint8_t> encoded(need);
    st = hdrer_avif_write_gainmap_v1(sdr.data(), gain.data(), w, h, w / 4, h / 4,
                                     2.0, encoded.data(), encoded.size(), &need);
    if (st != HDRER_OK) { std::fprintf(stderr, "encode st=%d\n", int(st)); return 2; }
    // Decode: gain map must survive and applying it (headroom 2) must
    // brighten the base by roughly 2x in linear light.
    avifDecoder* dec = avifDecoderCreate();
    if (!dec || avifDecoderSetIOMemory(dec, encoded.data(), encoded.size()) != AVIF_RESULT_OK) return 3;
    dec->imageContentToDecode = AVIF_IMAGE_CONTENT_COLOR_AND_ALPHA | AVIF_IMAGE_CONTENT_GAIN_MAP;
    if (avifDecoderParse(dec) != AVIF_RESULT_OK || avifDecoderNextImage(dec) != AVIF_RESULT_OK) return 4;
    avifImage* img = dec->image;
    if (!img || !img->gainMap || !img->gainMap->image) {
        std::fprintf(stderr, "gain map missing after decode\n");
        return 5;
    }
    if (img->gainMap->image->width != w / 4 || img->gainMap->image->height != h / 4) return 6;
    avifRGBImage base_rgb{};
    avifRGBImageSetDefaults(&base_rgb, img);
    base_rgb.format = AVIF_RGB_FORMAT_RGB;
    std::vector<uint8_t> base_px(size_t(w) * h * 3);
    base_rgb.pixels = base_px.data();
    base_rgb.rowBytes = size_t(w) * 3;
    if (avifImageYUVToRGB(img, &base_rgb) != AVIF_RESULT_OK) return 7;
    avifRGBImage hdr_rgb{};
    avifRGBImageSetDefaults(&hdr_rgb, img);
    hdr_rgb.format = AVIF_RGB_FORMAT_RGB;
    hdr_rgb.depth = 8;
    std::vector<uint8_t> hdr_px(size_t(w) * h * 3);
    hdr_rgb.pixels = hdr_px.data();
    hdr_rgb.rowBytes = size_t(w) * 3;
    avifDiagnostics diag{};
    if (avifRGBImageApplyGainMap(&base_rgb, AVIF_COLOR_PRIMARIES_BT709,
                                 AVIF_TRANSFER_CHARACTERISTICS_SRGB, img->gainMap, 2.0f,
                                 AVIF_COLOR_PRIMARIES_BT709,
                                 AVIF_TRANSFER_CHARACTERISTICS_SRGB, &hdr_rgb, nullptr, &diag) != AVIF_RESULT_OK)
        return 8;
    // Gain value 128/255 over [0,2] stops ~= 2.005x linear; after sRGB
    // encode the 8-bit values should be clearly brighter (sample center).
    const size_t mid = (size_t(h / 2) * w + w / 2) * 3;
    const double ratio = double(hdr_px[mid]) / std::max(1, int(base_px[mid]));
    std::printf("avif gainmap round trip: base=%d hdr=%d ratio=%.2f\n",
                base_px[mid], hdr_px[mid], ratio);
    if (!(hdr_px[mid] > base_px[mid])) return 9;
    avifDecoderDestroy(dec);
    // Invalid inputs rejected.
    if (hdrer_avif_write_gainmap_v1(nullptr, gain.data(), w, h, 16, 12, 2.0,
                                    encoded.data(), encoded.size(), &need) != HDRER_INVALID_ARGUMENT)
        return 10;
    std::printf("AVIF gain map test passed\n");
    return 0;
}
