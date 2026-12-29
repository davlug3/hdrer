# Pillars 6 & 10 Audit: Radiance Integrity, Panorama, DNG/EXR Codecs, Color Science, Local Tone Mapping, Ultra HDR

**Source:** parallel subagent `explore` (read-only file-search mandate; report saved here by the orchestrator).
**Scope:** active native sources only — `core/src/*.{cpp,h,inc}` and `core/include/hdrer/*.h`. Root-level `*.py` and all Markdown documentation excluded. No source files were modified.
**Status legend:** `PRESENT` = implemented and exercised by the active pipeline; `PARTIAL` = implemented with material gaps or restrictions; `MISSING` = no implementation in scope; `BUGGY` = implemented but defective or a no-op.

---

## Executive Summary

The engine has a genuinely strong scene-linear core: `float32` BGR radiance > 1.0 is carried without pre-tonemapping through response calibration, bracket merge, spherical/cylindrical warping, graph-cut seam ownership, and a float64-accumulated undecimated Laplacian composite, then written to Radiance RGBE or float32 OpenEXR with chromaticity metadata. Color management for *display* output is well built (Bradford adaptation, sRGB/Display P3/Rec.2020/ACEScg primaries, exact sRGB OETF, ICC embedding, PQ/HLG declarations).

The gaps are concentrated at the **camera-to-DNG delivery boundary** and the **consumer HDR image formats**: there is no DNG writer and none of the required DNG color/shading tags exist anywhere in scope; there is no CCT-driven ColorMatrix1/2 or CalibrationTransform1/2 interpolation; there is no Ultra HDR JPEG gain map (ISO 21496-1) or Apple Adaptive HDR support; EXR offers no half-precision option; and "local tone mapping" is a documented 64-cell coarse-grid approximation rather than a Fast Bilateral Grid, Local Laplacian, ACES RRT+ODT, or AgX implementation. One explicit `BUGGY` defect exists in the extended merge: algorithm 3's `if`/`else` branches are byte-identical.

---

## Pillar 6 — Radiance, Panorama, and Codecs

### 6.1 float32 > 1.0 radiance preservation end-to-end

| Requirement | Status | Evidence |
|---|---|---|
| Caller-owned scene-linear float32 ABI contract | **PRESENT** | `core/include/hdrer/core.h:10-14` ("BGR interleaved, row-major, scene-relative linear float32"; no retained pointers, no I/O, no exceptions across ABI); `core/include/hdrer/codec.h:14-19`. |
| Response calibration and exposure normalization (no per-view tone map) | **PRESENT** | `core/src/project.cpp:478-488` (`calibrate` → `hdrer_response_srgb` at `core/src/response.cpp:25-41` or `hdrer_calibrate_response` at `core/src/photo.cpp:592`); `core/src/core.cpp:29-40` divides linearized LUT by `f.seconds`; `core/src/project.cpp:489-500` writes `hdr.f32` and `mask.u8`; `core/src/raw_project.inc:293-298` linearizes demosaic to `[0,1]` with mask excluding saturated sites (`core/src/raw_project.inc:255-257,290-292`) and `core/src/raw_project.inc:499,555,583` divides by shutter time for consensus — no clamping of HDR master. |
| Non-destructive HDR edits | **PRESENT** | `core/src/photo_edits.h:115-186` explicitly bounds tonal *gain* without capping HDR values (`:120-131`), HSL normalizes to `peak` then restores scale (`:133-163`), levels restore radiance (`:164-172`); `core/src/photo_edits.h:190-272` local development restores `/seconds` (`:271`); `core/src/grade.h:7` "All color transforms operate on a display copy, never merge data"; `core/src/project.cpp:284-295` angle-gain correction checks finiteness and `<= FLT_MAX` without clamping. |
| Spherical / cylindrical projection | **PRESENT** | `core/src/rotation.cpp:21-100`: `HDRER_SPHERICAL`/`HDRER_CYLINDRICAL` at `:26`, ray construction `:40-46`, radial/tangential distortion `:55-62`, bilinear radiance accumulation `:79-93` with finiteness and `p[c] < 0` rejection `:86`, `hdrer::robust_blend` at `:96`. Drivers: `core/src/project.cpp:788-850` (rotation solve + bounds), `:943` full-res `rotational_seamed_rows`, `:744-747` tiled ring rendering. |
| Gain solving / exposure agreement | **PARTIAL** | `core/src/overlap_quality.inc:28-64` (`overlap_gains`): log-ratio medians on linear projected proxies (`:34-46`), SVD least-squares solve with fixed anchor and loop-consistency rejection (`:50-62`), applied to `hdr.f32` at `core/src/project.cpp:894-908` with `exp2` angle gains at `:284-295`. **Root cause of PARTIAL:** gains are per-view scalar triplets capped at `exp(±0.35)` (`:62`) estimated from proxies that were themselves produced by `robust_blend` of unnormalized views (`core/src/overlap_quality.inc:16`, `core/src/rotation.cpp:96`), so gain estimation is coupled to the blend decision; there is no joint global exposure/response refinement. |
| Seam optimization | **PRESENT** | `core/src/project.cpp:668-721` (`optimize_seams`): bounded downscaled proxy (`:677-680`), periodic longitude wrap halo (`:709-710`), OpenCV `GraphCutSeamFinder` with `COST_COLOR_GRAD` (`:711-713`), proxy colors log-compressed **only** for seam costs (`:703`, comment `:668-669`), and uncovered proxy cells fall back to robust compositor (`:717-718`). Called at `core/src/project.cpp:931-937`. |
| Float multiband blending | **PRESENT** | `core/src/multiband.h:8-78`: 4-band undecimated Laplacian with kernels `{1,5,13,33}` (`:41`), `CV_64FC3` sums (`:24,39,54`), explicit coverage/conflict guard (`:26-37,59-67`), `reconstruct` (`:70-77`) rejects negative, NaN/Inf and `> FLT_MAX` and **never clips** — it falls back to the verified baseline radiance. Driven tile-wise by `core/src/project.cpp:724-773` with 16-pixel halo (`:730-737`) and `multiband.txt` at `:959`. |
| RGBE master | **PARTIAL** | `core/src/project.cpp:977-989` streams `merge/hdr.f32` directly to `hdrer_rgbe_write_row`; `core/src/codec.cpp:113-127` shared-exponent RGBE encoding preserves > 1.0 up to `exponent <= 127` (~3.4e38) and rejects `< 2^-128`, negative or non-finite values (`:116,122`). **Root cause of PARTIAL:** 8-bit mantissa gives only ~0.4% relative precision, and values outside `[2^-128, ~3.4e38]` fail the build rather than being scaled or reported with an exposure tag. |
| Extended merge local deghost (algorithm 3) | **BUGGY** | `core/src/core.cpp:366-370` documents an intentionally conservative implementation, and `:394-401` has **identical call arguments in both `if(algorithm==3)` and `else` branches** — algorithm 3 is a no-op relative to the default path, so no spatial-consistency gate exists for moving subjects in the core ABI merge. |

### 6.2 DNG export tags

| Requirement | Status | Evidence / Root cause |
|---|---|---|
| DNG writer | **MISSING** | No DNG/TIFF-EP encoder exists. Only `hdrer_recover_dng_exposure` (`core/src/raw_metadata.h:8-38`) reads exposure tags from *input* DNGs (IFD0 tags at `:19-38`); `raw_project.inc:18-24` only uses `d.idata.dng_version` as a decoder cache key. `quality_export.inc:66-98` writes a classic 13-entry uncompressed 16-bit TIFF, and `display_project.inc:141-168` writes a 15-entry display TIFF with only standard baseline tags (`:153-156`). |
| Little-endian tag packing (DNG) | **PARTIAL** | Generic little-endian TIFF packing is present (`quality_export.inc:23,70-78`; `display_project.inc:102,151-158`; `core/src/metadata.cpp:8-21` for reading), but no DNG-specific IFD/entry packing exists (grep for `50706`, `50714`, `50715`, `50721-50723`, `50734`, `50778`, `50931`, `50932`, `33421`, `33422`, `34675` matches only `34675` ICC in `display_project.inc:156`). |
| `ACTIVE_ARRAY_SIZE` | **MISSING** | Zero occurrences in scope; sensor geometry is only read from LibRaw (`core/src/raw_project.inc:222-224,240-250`). |
| `ColorMatrix1` / `ColorMatrix2` | **MISSING** | Zero occurrences. `RawProfile::rgb` loads `d.color.rgb_cam` (`core/src/raw_project.inc:87`) and `white_balance()` serializes `cam_mul`/`pre_mul` (`:83,92,123`), but those camera colorimetry values are never emitted as DNG tags; linearization relies on LibRaw's internal sRGB conversion (`:294`). |
| `ForwardMatrix1` / `ForwardMatrix2` | **MISSING** | Zero occurrences; no DNG PCS-to-reference matrix path. |
| `LensShadingMap` | **MISSING** | Zero occurrences; only a post-hoc `lensVignette` gain in `core/src/photo_edits.h:225-229`, not a camera shading map. |
| `BaselineExposure` | **MISSING** | Zero occurrences; `d.other.shutter`/`iso_speed`/`aperture` are recovered for exposure normalization only (`core/src/raw_metadata.h:8-38`, `core/src/raw_project.inc:177,221`). |

### 6.3 OpenEXR / RGBE chromaticity metadata

| Requirement | Status | Evidence |
|---|---|---|
| EXR float32 HDR | **PRESENT** | `core/src/quality_export.inc:32-65` writes OpenEXR 2.0 uncompressed scanlines (`:34,39`), `chlist` with `A,B,G,R` all pixel type `2` = float (`:35-38`), `dataWindow`/`displayWindow` (`:40-41`), `chromaticities` (`:45-49`), 64-bit scanline offsets (`:50-51`), and per-scanline float data (`:54-64`). Entry points: `core/src/project.cpp:1354` (`hdrer_project_export_v1`), `:1512` (`hdrer_project_export_v2`). |
| EXR half (16-bit float) option | **MISSING** | `core/src/quality_export.inc:36` hardcodes pixel type `2` for every channel; `row_bytes = crop.w * 16` (`:50`). No half encoder or API parameter exists (`core/src/project.cpp:1340-1342,1497-1501`). |
| EXR chromaticity metadata | **PARTIAL** | `core/src/quality_export.inc:45-49` writes the 8 required floats from `hdrer::display::spaces[space]` (sRGB, Display P3, Adobe RGB, Rec.709, Rec.2020, ACEScg D60 — `core/src/display_color.h:17-24`), and `:48,60` converts internal Rec.709 radiance into the declared primaries with `hdrer::display::conversion(0,space)` — self-consistent. **Root cause of PARTIAL:** no `whiteLuminance` attribute (exposure/absolute scale is undeclared), `compression` is always `NO_COMPRESSION` (`:39`), and `hdrer_project_export_v2` rejects any `ev`, LUT, or ICC for EXR (`core/src/project.cpp:1500`). |
| EXR coverage/alpha | **PRESENT** | `core/src/quality_export.inc:58-60` sets `A = float(valid)` and zeros invalid RGB; `covered_rectangle` (`:5-21`) supports crop-to-covered. |
| RGBE chromaticity / exposure metadata | **MISSING** | `core/src/codec.cpp:177` emits only `#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y h +X w\n` — no `PRIMARIES`, `WHITE-POINT`, `EXPOSURE`, or XMP. The reader (`core/src/codec.cpp:51-60`) parses and **discards** every header line except `FORMAT=`. Root cause: the RGBE ABI contract (`core/include/hdrer/codec.h:14-19`) defines only width/height and BGR row buffers, so colorimetric metadata has no representation in the C API. |
| 16-bit TIFF / PNG display exports | **PARTIAL** | `core/src/quality_export.inc:66-98` writes 16-bit uncompressed TIFF: with `hdr == true` it tone maps via `hdrer_exposure_key` + `hdrer_tone_u16` (`:79,84`, `core/src/core.cpp:303-331`), otherwise clamps `v*exp2(ev)` to `[0,1]` and applies sRGB OETF (`:87-88`). `core/src/project.cpp:1389,1441,1569,1664` write only 8/16-bit PNG/JPEG derivatives. None is a lossless HDR interchange format. |

---

## Pillar 10 — Color Science, Local Tone Mapping, Ultra HDR

### 10.1 CCT interpolation, ColorMatrix1/2, CalibrationTransform1/2

| Requirement | Status | Evidence / Root cause |
|---|---|---|
| CCT / Kelvin-driven color matrix interpolation | **MISSING** | No CCT or correlated-color-temperature code exists in `core/src`. `core/src/photo_edits.h:108-112` derives white balance from a unitless `temperature` and `tint` control: `red = exp2((temperature + warmth) * .5)`, `blue = 1/red`, `green = exp2(tint * .5)` — a scalar R/B gain pair, not Planckian or DNG illuminant interpolation. |
| `ColorMatrix1` / `ColorMatrix2` interpolation | **MISSING** | No DNG tag writer and no illuminant-pair interpolation (`core/src/raw_project.inc:83-92` only reads `cam_mul`, `pre_mul`, `rgb_cam` for LibRaw development). |
| `CalibrationTransform1` / `CalibrationTransform2` | **MISSING** | Zero occurrences in scope; no camera-to-PCS calibration transform machinery exists outside generic `hdrer::display::conversion` (`core/src/display_color.h:52-56`). |

### 10.2 Bradford chromatic adaptation

| Requirement | Status | Evidence |
|---|---|---|
| Bradford adaptation | **PRESENT** | `core/src/display_color.h:47-50` implements the Bradford cone-response matrix `br`, diagonal von Kries scaling, and inverse: `adapt(from,to)`. Used in `conversion` (`:52-56`) for white-point adaptation between working spaces, in `IccMatrix` D50 mapping (`core/src/icc_matrix.h:68`), and in generated ICC `wtpt`/`rXYZ`/`gXYZ`/`bXYZ`/`chad` tags (`core/src/display_project.inc:106-117`, D50 `{.9642,1,.8249}` at `:109`). |
| Bradford on camera RAW colorimetry | **MISSING** | `core/src/raw_project.inc:294` relies on LibRaw's camera-to-linear-sRGB conversion; Bradford in scope only adapts between *display* white points (D65/D60→D50), never camera illuminant→D50 with DNG ColorMatrix1/2. |

### 10.3 Rec.2020 / Display P3 working spaces

| Requirement | Status | Evidence |
|---|---|---|
| Rec.2020 / Display P3 primaries | **PRESENT** | `core/src/display_color.h:17-24`: Display P3 `{.68,.32,.265,.69,.15,.06,.3127,.3290}` at `:19` (D65 white, sRGB OETF = Display P3), Rec.2020 `{.708,.292,.170,.797,.131,.046,.3127,.3290}` at `:22`, ACEScg AP1 D60 at `:23`. Names and transfer labels at `core/src/display_project.inc:121-123`. Space selection validated at `core/src/project.cpp:1499` (`space 0..5`), PQ/HLG gated to Rec.2020 at `:1501`. |
| Rec.2020 / P3 as *HDR compositing working space* | **PARTIAL** | `core/src/display_color.h:2-3` fixes internal storage to linear sRGB/Rec.709 primaries; Rec.2020/P3 are output/display conversions only (`core/src/display_project.inc:48-49,96-99`; `core/src/quality_export.inc:46,48,60`). There is no P3/Rec.2020 working-space option for the merge or multiband stage. |

### 10.4 Local tone mapping and transfer functions

| Requirement | Status | Evidence |
|---|---|---|
| Exact sRGB / Display P3 OETF | **PRESENT** | `core/src/display_color.h:61-72`, case 0 `:64`: `x <= .0031308 ? 12.92*x : 1.055*x^(1/2.4) - .055`, exact IEC 61966-2-1; decode case 0 `:76` exact inverse. Display P3 uses the same sRGB OETF; case 1 `:65` provides gamma `256/563 = 2.19921875`. Also Rec.709 `:66`, HLG OETF `:67`, ST2084 PQ `:68`, linear `:69`. Preview path `core/src/core.cpp:326` uses the same exact sRGB constants. |
| Fast Bilateral Grid | **MISSING** | No bilateral grid in scope. `core/src/display_project.inc:2-4` explicitly documents the 64-cell coarse log-luminance grid (`:40,53-62`) and range-weighted bilinear interpolation (`:67-79`) as "an approximation using range-weighted grid interpolation, not a pixel-domain bilateral Durand reference port." |
| Local Laplacian | **MISSING** | No Local Laplacian tone operator. `core/src/multiband.h:8-78` is a 4-band undecimated Laplacian **blender** (seam reconstruction), not a tone mapper; `core/src/grade.h:88-154` is a 5×5 joint bilateral / multi-scale unsharp local-detail filter (`:105-145`); `core/src/photo_edits.h:194-224` is a 3×3 edge-aware local develop filter; `core/src/photo_edits.h:248-262` computes local adaptation from a 3×3 sampled grid at `step = max(1, min(w,h)/50)`. |
| Filmic ACES / AgX | **PARTIAL** | `core/src/display_color.h:93` Hable filmic approximation and `:94` `x*(2.51*x+.03)/(x*(2.43*x+.59)+.14)` — the Narkowicz ACES-*inspired* rational fit (comment `:86`), not the full ACES RRT+ODT with input/output matrices and red modifier. **AgX: MISSING** (zero occurrences in scope). Other operators: Reinhard `:90`, Drago `:91`, Durand-style base/detail `:92`, local adaptive Reinhard `:95`; display-only application at `core/src/display_project.inc:88-90` and `core/src/display_color.h:133-140`. |
| ICC colorimetry for display TIFF | **PRESENT** | `core/src/display_project.inc:106-140` writes v4 `mntrRGB XYZ` profile with D50 `wtpt`, Bradford-adapted `rXYZ/gXYZ/bXYZ` and `chad` (`:109-117`), 4096-entry `rTRC/gTRC/bTRC` from `decode` (`:118-120`), `desc`/`cprt`, embedded as tag `34675` (`:156`). PQ is scaled to a 1000 cd/m² target (`:119,144`), HLG explicitly declared "scene signal; display OOTF not baked in" (`:145`). |

### 10.5 Ultra HDR JPEG gain map / Apple Adaptive HDR

| Requirement | Status | Evidence / Root cause |
|---|---|---|
| ISO 21496-1 Ultra HDR JPEG gain map | **MISSING** | Zero occurrences of `gainmap`, `21496`, `Ultra HDR`, XMP gain-map metadata, or MP/ISOj containers in `core/src`. The only JPEG outputs are `cv::imwrite` display derivatives (`core/src/project.cpp:1389,1441,1569`) with 8/16-bit SDR pixels. |
| Apple Adaptive HDR readiness | **MISSING** | No Apple Adaptive HDR / gain-map metadata, no paired SDR+gain-map encoding, no absolute-luminance / EDR headroom tags. `core/src/display_project.inc:143-146` declares relative scene tone mapping and PQ 1000-nit target in TIFF `ImageDescription` only; `core/src/quality_export.inc:79,84` and `core/src/core.cpp:303-331` normalize against median exposure key rather than absolute nits. |

---

## Top 5 Critical Findings

1. **No DNG writer and none of the required DNG tags (P6, MISSING).** `ACTIVE_ARRAY_SIZE`, `ColorMatrix1/2`, `ForwardMatrix1/2`, `LensShadingMap`, and `BaselineExposure` have zero occurrences in `core/src`; the only DNG code is *input* exposure recovery (`core/src/raw_metadata.h:8-38`). Camera colorimetry loaded from LibRaw (`core/src/raw_project.inc:83-92,294`) is discarded after linearization, so the full-resolution HDR master cannot be delivered as a calibrated DNG.
2. **No Ultra HDR / ISO 21496-1 gain map or Apple Adaptive HDR path (P10, MISSING).** Every non-EXR/RGBE export is a clamped or tone-mapped 16/8-bit display image (`core/src/quality_export.inc:66-98`, `core/src/display_project.inc:141-168`, `core/src/project.cpp:1389,1441`), so consumer HDR display renditions are impossible from this native core.
3. **CCT-interpolated camera matrices and CalibrationTransform1/2 are absent (P10, MISSING).** White balance is a unitless scalar red/blue gain (`core/src/photo_edits.h:108-112`), not Kelvin/CCT-based interpolation between illuminant-matched DNG matrices; no calibration transform exists to map camera RGB into a DNG reference space.
4. **Local tone mapping is a coarse approximation; no FBG, Local Laplacian, or AgX (P10, PARTIAL/MISSING).** The 64-cell log-luminance grid and range-weighted bilinear interpolation are explicitly documented as an approximation (`core/src/display_project.inc:2-4,40,53-79`); local detail is a 5×5 joint bilateral (`core/src/grade.h:105-145`); "ACES" is only the Narkowicz rational fit (`core/src/display_color.h:94`); AgX is absent.
5. **HDR interchange metadata is incomplete and algorithm-3 local deghost is a no-op (P6, PARTIAL/BUGGY).** EXR supports only uncompressed float32 with `chromaticities` but no `whiteLuminance` or half option (`core/src/quality_export.inc:32-65`); RGBE emits and parses no chromaticity/exposure metadata (`core/src/codec.cpp:51-60,177`); and `core/src/core.cpp:394-401` calls `reconstruct` with identical arguments in both branches of `if(algorithm==3)`, leaving the documented spatial-consistency gate (`core/src/core.cpp:366-370`) unimplemented.

---

## Additional Defects and Limitations (Non-Top-5)

- `core/src/core.cpp:394-401`: duplicate `if(algorithm==3)` / `else` branch — `BUGGY`, as above.
- `core/src/overlap_quality.inc:28-64`: per-view scalar gain solve is anchored to view 0, hard-clamped to `exp(±0.35)` per channel, and reuses proxies produced by a relative-distance consensus gate (`core/src/blend_policy.h:15-22`) — can lock in a residual color/exposure offset when all overlaps are consistent with a biased view.
- `core/src/blend_policy.h:15-22`: consensus distance is relative to channel max with a 0.30-stop transition band; a bright source and a dim source disagreeing by > 0.30 are hard-selected rather than blended, which can discard valid > 1.0 radiance in partial-coverage motion regions.
- `core/src/codec.cpp:113-127`: RGBE encode fails with `HDRER_NUMERIC_ERROR` on radiance `> ~3.4e38` or `< 2^-128`, with no exposure rescaling or diagnostic report of the offending range.
- `core/src/display_project.inc:122,144-145`: HLG/PQ ICC `curv` TRC describes an inverse electro-optical curve; an ICC matrix/TRC profile cannot encode HLG's display OOTF/system gamma, so the embedded profile is approximate for HLG despite the explicit `ImageDescription`.
- `core/src/display_color.h:58,62,74`: `clamp(x)` to `[0,1]` in `encode`/`decode` is correct for display-referred values only; callers must keep master radiance separate (`core/src/display_project.inc:1`, `core/src/grade.h:7`).
