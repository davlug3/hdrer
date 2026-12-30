#include "hdrer/avif_gainmap.h"
#include <cstring>
#include <vector>

#ifndef HDRER_WITH_AVIF
extern "C" hdrer_status hdrer_avif_write_gainmap_v1(const uint8_t*, const uint8_t*,
    uint32_t, uint32_t, uint32_t, uint32_t, double, uint8_t*, size_t, size_t*) {
    return HDRER_UNSUPPORTED;
}
#else
#include <avif/avif.h>
#include <cmath>

namespace {
struct ImageGuard {
    avifImage* p = nullptr;
    ~ImageGuard() { if (p) avifImageDestroy(p); }
};
struct GainGuard {
    avifGainMap* p = nullptr;
    ~GainGuard() { if (p) avifGainMapDestroy(p); }
};
struct EncoderGuard {
    avifEncoder* p = nullptr;
    ~EncoderGuard() { if (p) avifEncoderDestroy(p); }
};
bool frac(double v, avifSignedFraction& f) { return avifDoubleToSignedFraction(v, &f) == AVIF_TRUE; }
bool ufrac(double v, avifUnsignedFraction& f) { return avifDoubleToUnsignedFraction(v, &f) == AVIF_TRUE; }
} // namespace

extern "C" hdrer_status hdrer_avif_write_gainmap_v1(const uint8_t* sdr_rgb8,
    const uint8_t* gain8, uint32_t width, uint32_t height,
    uint32_t gain_width, uint32_t gain_height, double headroom_stops,
    uint8_t* out, size_t capacity, size_t* out_len) {
    if (!sdr_rgb8 || !gain8 || !width || !height || !gain_width || !gain_height ||
        !std::isfinite(headroom_stops) || headroom_stops <= 0 || headroom_stops > 8 ||
        width > 32766 || height > 32766 || gain_width > width || gain_height > height)
        return HDRER_INVALID_ARGUMENT;
    ImageGuard base;
    base.p = avifImageCreate(width, height, 8, AVIF_PIXEL_FORMAT_YUV420);
    if (!base.p || avifImageAllocatePlanes(base.p, AVIF_PLANES_YUV) != AVIF_RESULT_OK)
        return HDRER_OUT_OF_MEMORY;
    base.p->colorPrimaries = AVIF_COLOR_PRIMARIES_BT709;
    base.p->transferCharacteristics = AVIF_TRANSFER_CHARACTERISTICS_SRGB;
    base.p->matrixCoefficients = AVIF_MATRIX_COEFFICIENTS_BT709;
    base.p->yuvRange = AVIF_RANGE_FULL;
    {
        avifRGBImage rgb;
        avifRGBImageSetDefaults(&rgb, base.p);
        rgb.format = AVIF_RGB_FORMAT_RGB;
        rgb.depth = 8;
        rgb.pixels = const_cast<uint8_t*>(sdr_rgb8);
        rgb.rowBytes = size_t(width) * 3;
        if (avifImageRGBToYUV(base.p, &rgb) != AVIF_RESULT_OK)
            return HDRER_NUMERIC_ERROR;
    }
    GainGuard gain;
    gain.p = avifGainMapCreate();
    if (!gain.p) return HDRER_OUT_OF_MEMORY;
    ImageGuard gimg;
    gimg.p = avifImageCreate(gain_width, gain_height, 8, AVIF_PIXEL_FORMAT_YUV444);
    if (!gimg.p || avifImageAllocatePlanes(gimg.p, AVIF_PLANES_YUV) != AVIF_RESULT_OK)
        return HDRER_OUT_OF_MEMORY;
    gimg.p->colorPrimaries = AVIF_COLOR_PRIMARIES_UNSPECIFIED;
    gimg.p->transferCharacteristics = AVIF_TRANSFER_CHARACTERISTICS_UNSPECIFIED;
    gimg.p->matrixCoefficients = AVIF_MATRIX_COEFFICIENTS_IDENTITY;
    gimg.p->yuvRange = AVIF_RANGE_FULL;
    for (uint32_t y = 0; y < gain_height; ++y)
        std::memcpy(gimg.p->yuvPlanes[0] + size_t(y) * gimg.p->yuvRowBytes[0],
                    gain8 + size_t(y) * gain_width, gain_width);
    gain.p->image = gimg.p;
    gimg.p = nullptr; // owned by gainMap now
    for (int c = 0; c < 3; ++c) {
        if (!frac(0.0, gain.p->gainMapMin[c]) || !frac(headroom_stops, gain.p->gainMapMax[c]) ||
            !ufrac(1.0, gain.p->gainMapGamma[c]) || !frac(0.0, gain.p->baseOffset[c]) ||
            !frac(0.0, gain.p->alternateOffset[c]))
            return HDRER_NUMERIC_ERROR;
    }
    if (!ufrac(0.0, gain.p->baseHdrHeadroom) || !ufrac(headroom_stops, gain.p->alternateHdrHeadroom))
        return HDRER_NUMERIC_ERROR;
    gain.p->useBaseColorSpace = AVIF_TRUE;
    gain.p->altColorPrimaries = AVIF_COLOR_PRIMARIES_BT709;
    gain.p->altTransferCharacteristics = AVIF_TRANSFER_CHARACTERISTICS_LINEAR;
    gain.p->altMatrixCoefficients = AVIF_MATRIX_COEFFICIENTS_BT709;
    gain.p->altYUVRange = AVIF_RANGE_FULL;
    gain.p->altDepth = 8;
    gain.p->altPlaneCount = 3;
    base.p->gainMap = gain.p;
    gain.p = nullptr; // owned by base image now
    EncoderGuard enc;
    enc.p = avifEncoderCreate();
    if (!enc.p) return HDRER_OUT_OF_MEMORY;
    enc.p->maxThreads = 1;
    enc.p->speed = 6;
    enc.p->quality = 90;
    enc.p->qualityAlpha = 100;
    enc.p->qualityGainMap = 90;
    avifRWData encoded{nullptr, 0};
    const avifResult res = avifEncoderWrite(enc.p, base.p, &encoded);
    if (res != AVIF_RESULT_OK) {
        if (encoded.data) avifRWDataFree(&encoded);
        return HDRER_NUMERIC_ERROR;
    }
    if (out_len) *out_len = encoded.size;
    if (!out) {
        avifRWDataFree(&encoded);
        return HDRER_OK;
    }
    if (capacity < encoded.size) {
        avifRWDataFree(&encoded);
        return HDRER_INVALID_ARGUMENT;
    }
    std::memcpy(out, encoded.data, encoded.size);
    avifRWDataFree(&encoded);
    return HDRER_OK;
}
#endif
