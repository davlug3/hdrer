#ifndef HDRER_DNG_H
#define HDRER_DNG_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Little-endian DNG 1.4 / TIFF-EP writer for unpacked 16-bit Bayer CFA data.
 * raw16 is caller-owned, width * height * 2 bytes, row-major, little-endian.
 * The output path must not exist (originals are never overwritten).
 *
 * The CFA pattern is always 2x2 (cfa[4] in row-major order at the top-left of
 * the ActiveArea). Per-channel BlackLevel is emitted with BlackLevelRepeatDim
 * 2x2. DNG only supports a single WhiteLevel for CFA data, so the caller must
 * supply identical white[0..3] values (or obtain a single sensor white level);
 * ambiguous per-channel saturation is rejected with error 4 rather than
 * silently averaged.
 *
 * Return codes: 0 ok, 1 invalid arguments/metadata, 2 I/O or output exists,
 * 3 invalid black/white levels, 4 differing per-channel WhiteLevel.
 * Metadata fields equal to zero are omitted except width, height, black/white,
 * ActiveArea and cfa, which are required.
 */
typedef struct hdrer_dng_meta {
    uint32_t width, height;
    uint8_t cfa[4];              /* 0=R, 1=G, 2=B in row-major 2x2 order */
    uint32_t active_top, active_left, active_bottom, active_right;
    float black[4];              /* per CFA channel, in raw code values */
    float white[4];              /* must be equal across CFA channels */
    float color_matrix1[9];      /* XYZ -> reference camera, row-major; zero = omit */
    float calibration1[9];       /* reference -> device camera, row-major; zero = omit */
    float forward_matrix1[9];    /* white-balanced reference camera -> XYZ D50; zero = omit */
    float color_matrix2[9];      /* second illuminant, all zero = omit */
    float calibration2[9];
    float forward_matrix2[9];
    float as_shot_neutral[3];    /* all zero = omit */
    float exposure_s;
    float iso;
    float aperture;
    float focal_length_mm;
    float baseline_exposure;     /* stops; written if finite */
    int32_t orientation;         /* TIFF orientation 1..8 */
    int32_t calibration_illuminant1; /* EXIF LightSource value; 0 = omit matrices */
    int32_t calibration_illuminant2; /* EXIF LightSource value; 0 = omit illuminant 2 */
    /* NoiseProfile: S,O pairs in CFAPlaneColor order (R,G,B), count 0/2/6.
     * S must be > 0 and O >= 0; invalid values are rejected (error 3). */
    double noise_profile[6];
    uint32_t noise_profile_count;
    /* Optional already-encoded DNG opcode lists (OpcodeList2/3). The caller
     * owns the bytes for the duration of hdrer_dng_write; NULL/0 omits. */
    const uint8_t* opcode_list2;
    size_t opcode_list2_size;
    const uint8_t* opcode_list3;
    size_t opcode_list3_size;
    char make[64];
    char model[64];
    char software[64];
    char date_time[32];
} hdrer_dng_meta;

int hdrer_dng_write(const uint8_t* raw16, size_t raw_bytes,
                    const hdrer_dng_meta* meta, const char* path);

/* Portable wire-format entry point for language bridges (JNI/Dart) that need
 * a flat, pointer-free metadata representation.
 *
 * Wire v1 is little-endian: a fixed 432-byte header followed by an arbitrary
 * payload. All offsets are absolute byte offsets into the wire buffer and must
 * point at or after byte 432. Strings are UTF-8/ASCII without a terminator and
 * are truncated to 63 bytes (31 for date_time) if longer.
 *
 * Header layout (offset: field):
 *   0 magic u32 0x31474E44 ("DNG1")    116 cfa[4] u8
 *   4 version u32 = 1                  120 black[4] f32
 *   8 width u32, 12 height u32         136 white[4] f32
 *  16 active_top, 20 active_left        152 color_matrix1[9] f32
 *  24 active_bottom, 28 active_right    188 calibration1[9] f32
 *  32 orientation u32                   224 forward_matrix1[9] f32
 *  36 cal_illuminant1 u32               260 color_matrix2[9] f32
 *  40 cal_illuminant2 u32               296 calibration2[9] f32
 *  44 noise_profile_count u32           332 forward_matrix2[9] f32
 *  48 exposure_s f32                     368 as_shot_neutral[3] f32
 *  52 iso f32                            380 noise_profile[6] f64
 *  56 aperture f32                      428 reserved u32 (0)
 *  60 focal_length_mm f32
 *  64 baseline_exposure f32
 *  68 opcode2_offset u32, 72 opcode2_size u32
 *  76 opcode3_offset u32, 80 opcode3_size u32
 *  84 make_offset u32, 88 make_size u32
 *  92 model_offset u32, 96 model_size u32
 * 100 software_offset u32, 104 software_size u32
 * 108 date_time_offset u32, 112 date_time_size u32
 *
 * Returns the same codes as hdrer_dng_write.
 */
int hdrer_dng_write_wire(const uint8_t* raw16, size_t raw_bytes,
                         const uint8_t* wire, size_t wire_bytes,
                         const char* path);

#ifdef __cplusplus
}
#endif
#endif
