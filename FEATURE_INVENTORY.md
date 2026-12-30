# HDRer Feature Inventory

Baseline inventory produced by auditing the repository against `SPECIFICATION.md`.
Status per spec section: **Implemented**, **Partial**, or **Missing**.

This document is the first deliverable required by SPEC §29 (repository audit → feature inventory). It records what exists, what is partial, and what is missing, plus technical limitations, architectural problems, platform constraints, and testing gaps.

---

## 1. Architectural requirements

| Spec item | Status | Detail |
|---|---|---|
| §1.1 General — audit, preserve compatibility, offline operation | Partial | Audit done here. Offline core honored (no network in engine). Existing project formats (HDRER1/HDRER2 project.txt, workspace.json) partially preserved. |
| §1.2 Layering — Flutter / Dart / native / C++ engines | Partial | Layers exist but boundaries are incomplete. C++ core has no Flutter/Dart dependency. Flutter FFI binding is hand-maintained (not ffigen-generated). |
| §1.3 Engine boundary — versioned C ABI, ffigen, version negotiation, progress/cancellation, buffer/file data | Partial | Versioned C ABI (`HDRER_CORE_ABI_VERSION = 2`; additive status codes appended), ffigen-generated bindings (`app/lib/native/engine_bindings.dart`), startup ABI-version negotiation with mismatch diagnostic. Cancellation: atomic token (`hdrer_project_run_v2`) checked at strip/tile checkpoints, `.flutter-cancel` file as Dart fallback. Still missing: resumable jobs beyond stage checkpointing. |
| §1.4 Platform services — camera/codec/library behind common Dart interface | Partial | Camera2 (Android) / AVFoundation (iOS) behind Dart interfaces. Scoped storage partially used. |
| §1.5 Native build — OpenCV 5.x, LibRaw, Android NDK arm64, iOS xcframework, size budget | Partial | OpenCV 5.1 pinned in CMake. LibRaw 0.22.3 vendored. Cross-compile workflows exist (libraries, not APKs/IPAs). No per-ABI binary size budget or regression check. No DECISIONS.md recording versions/licenses/build flags. |
| §1.6 Legacy code — Python/Termux as oracle only | Implemented | Python/Termux retained as reference oracle; Flutter app does not depend on it. |

**Required docs missing (§1.6, §29):** `DECISIONS.md`, `TESTING.md`, `ARCHITECTURE.md`, `PROGRESS.md`, top-level `ROADMAP.md` do not exist.

---

## 2. Professional camera system

| Spec item | Status | Detail |
|---|---|---|
| §2 — ISO, shutter, EV, aperture, manual focus, AF modes, WB, temp/tint, metering, AE/AF/AWB locks, flash/torch, zoom, lens selection, stabilization | Partial | `app/lib/pro_camera.dart` / `pro_video.dart`: Camera2 + AVFoundation. Manual ISO, shutter, fixed EV brackets, custom uneven/unordered exposures, ISO sequences, JPEG or Bayer DNG, torch. Additional photo hardware: Android focus bracketing (JPEG or Bayer DNG): capability-gated manual lens positions (0 near, 1 far), fixed ISO/shutter and WB across the set, validates reported stationary lens state and target within half a percent of lens travel before each still, checks still metadata again, and preserves originals/sidecars even on incomplete capture. Focus-bracket folders are export-only until a real focus-stacking stage exists; they are not imported automatically or selectable as HDR angles. iOS focus bracketing not implemented. Both platforms expose native JPEG digital zoom using advertised range, reset to 1× each session; RAW is uncropped. Android optional hardware OIS uses advertised native modes, with requested and actual mode in sidecars; iOS does not advertise manual OIS. Device-level crop, lens quantization, settling and OIS verification pending. Missing/partial: metering modes, independent AE/AF locks, optical zoom and broader physical-lens combinations. Configurable increments, manual value entry, presets, reset not fully implemented. |

---

## 3. Photography modes

| Spec item | Status | Detail |
|---|---|---|
| §3 — single-shot, burst, continuous, exposure/focus/ISO/WB bracketing, HDR, exposure fusion, panorama, HDR panorama, focus stacking, pixel-shift, MFNR, long exposure, light trails, interval, time-lapse, custom sequences | Partial | Flutter mode picker covers still/bracket/merge/panorama/time/video groups. Actual capture implementation: single shot, regular EV brackets, custom uneven exposures, ISO bracket, burst (sequential, not high-speed). Android focus bracket capture is implemented and export-only pending focus stacking; iOS focus bracketing remains unavailable. Missing: WB bracketing, HDR capture mode, exposure-fusion capture, panorama capture, focus stacking, pixel-shift, MFNR, long exposure, light trails, interval/time-lapse, custom capture sequences combining parameters. |

---

## 4. Image capture formats

| Spec item | Status | Detail |
|---|---|---|
| §4 — JPEG, PNG, HEIF/HEIC, TIFF, RAW/DNG, RAW+JPEG, RAW+HEIF, ProRAW, AVIF, OpenEXR, Radiance HDR, JPEG XL | Partial | JPEG/PNG capture supported. RAW/DNG capture (Bayer DNG) experimental. HEIF/HEIC, TIFF, RAW+JPEG, RAW+HEIF, ProRAW, AVIF, OpenEXR capture, Radiance HDR capture, JPEG XL missing. Supported resolutions/aspect ratios/compression/bit depths/color spaces/transfer functions/chroma subsampling/lossless-lossy options not exposed. Native capture vs subsequent conversion not clearly distinguished in UI. |

---

## 5. Professional video system

| Spec item | Status | Detail |
|---|---|---|
| §5 — H.264/H.265/AV1/ProRes/RAW video, resolution/fps/bitrate/CBR-VBR/GOP/profiles/levels/bit depth/chroma subsampling/SDR-HDR/HLG/PQ/Log/color primaries/shutter angle/stabilization/slow-mo/orientation/anamorphic/audio in/gain/codec/sample rate/channels/bitrate, MP4/MOV/MKV, config validation | Partial | `pro_video.dart`: independent native platform view. Android: Camera2 + MediaRecorder MP4; iOS: AVFoundation MovieFileOutput MOV. H.264/HEVC offered where encoder advertises config. ProRes mentioned as possible on iOS. Audio off by default; mic gain/codec/sample rate/channels/bitrate not exposed. CBR/VBR, GOP/keyframe, HLG/PQ/Log, shutter angle, anamorphic desqueeze, RAW video, MKV missing. Whole-configuration validation partially implemented (profile validation tests in `capture_plan_test.dart`). |

---

## 6. Professional monitoring tools

| Spec item | Status | Detail |
|---|---|---|
| §6 — RGB/luminance histogram, waveform, RGB parade, vectorscope, false color, zebra, focus peaking, focus magnification, clipping indicators, exposure meter, electronic level, horizon, composition grids, frame guides, safe-area overlays, preview LUTs, audio meters, remaining time, battery/storage/thermal | **Partial** | Android photo/video standby: optional bounded 128-pixel SDR preview RGB readback (up to 2 Hz), RGB/luma histogram, luma waveform, RGB parade, vectorscope, false-color/zebra/edge maps, preview clipping and battery/storage/thermal telemetry. No extra camera output; polling pauses during capture/recording or when collapsed, pixel sampling suspends at severe Android thermal status. iOS reports battery/storage/thermal only, with explicit scope-unavailable reason. Scope values are approximate display-referred 8-bit codes, not RAW/HDR or calibrated sensor measurements. Maps are separate from viewfinder and never embedded. Device validation and further professional controls remain pending. |

---

## 7. Device capability detection

| Spec item | Status | Detail |
|---|---|---|
| §7 — dynamic hardware capability registry (cameras, sensors, exposures, resolutions, focus modes, RAW, codecs, frame rates, encoder limits, bit depths, HDR/Log, stabilization, stream combos, thermal/memory), capability-driven UI, unsupported disabled with reason | Partial | `capture_plan.dart` exposes `SensorLimits` (ISO range, shutter range, focus, etc.) and unit tests validate bracket planning. No dynamic registry, no capability-driven UI rendering, no "Unverified" state, no device capability report export. |

---

## 8. RAW processing engine

| Spec item | Status | Detail |
|---|---|---|
| §8 — RAW decode, black level, white level, bad-pixel, demosaicing, WB, highlight recovery, color profile, lens shading, CA, distortion, noise reduction, exposure, color management; LibRaw; preserve originals/sensor metadata/scene-linear | Partial | `native/raw_decode.cpp`: LibRaw linear 16-bit decode, fixed camera daylight WB, no auto-bright, no synthetic highlight recovery, AHD demosaic / 3-pass X-Trans (per app README). Flutter RAW import experimental (DNG/NEF/ARW/CR2/CR3/RAF), one format per project. Missing: black/white level, bad-pixel, highlight recovery, camera color profile (DCP/ICC), lens shading, CA, distortion correction, noise reduction, exposure/color management controls. |

---

## 9. Image alignment

| Spec item | Status | Detail |
|---|---|---|
| §9 — phase correlation, ECC, feature-based, ORB, AKAZE, SIFT, affine, homography, optical flow, dense optical flow, mesh warping; robust estimation, outlier rejection, multiscale, automatic selection; shake/rotation/translation/perspective/distortion/parallax/moving objects/unequal exposures/partial overlap | Partial | RootSIFT + mutual ratio matching, similarity/affine/homography selection, phase-translation fallback, validity masks, reference candidates, ECC refinement bounded. Missing: ORB, SIFT, optical flow, dense optical flow, mesh-based local warping (bounded residual mesh exists in Python/docs but not fully in C ABI), multiscale alignment, automatic algorithm selection. Handheld robustness partially addressed (docs/handheld-brackets.md). |

---

## 10. Multi-image merging engine

| Spec item | Status | Detail |
|---|---|---|
| §10 — radiance HDR, exposure fusion, Mertens, weighted averaging, mean, median, additive, max, min, sigma-clipped, robust, MFNR, focus stacking, long exposure, super-resolution, custom weighted; parameters documented; scene-linear vs display-referred distinguished; no silent normalize/clip/tone-map | Partial | C ABI `hdrer_merge_rows` does radiance-based HDR merge with response LUT and motion rejection. `stack.h` has average/majority/clean plate/add/lighten/darken/median/well-exposed/screen for SDR stacks. Mertens exposure fusion, sigma-clipped, robust statistical, MFNR, focus stacking, long exposure, super-resolution missing. Scene-linear vs display-referred distinction documented in code comments but not per-method in UI. Additive results can exceed 1 (float EXR preserves), PNG/TIFF clamp explicitly — consistent with spec. |

---

## 11. HDR processing

| Spec item | Status | Detail |
|---|---|---|
| §11 — scene-linear radiance, exposure normalization, unequal intervals, response estimation, exposure weighting, highlight/shadow recovery, noise-aware weighting, local/global deghosting, moving-object rejection, reference-frame selection, saturation-aware merging, dynamic-range estimation; floating-point internal; no silent HDR→SDR | Partial | Scene-linear float32 merge, Debevec response calibration, unequal shutter intervals supported, exposure weighting, noise/saturation-aware weights, reference-first motion rejection, deghosting (reference deghost, consensus deghost, static weighted). Missing: full local deghosting, dynamic-range estimation, saturation-aware merging documented. No silent HDR→SDR honored. |

---

## 12. Panorama stitching

| Spec item | Status | Detail |
|---|---|---|
| §12 — feature detection/matching, camera estimation, bundle adjustment, focal estimation, lens distortion, cylindrical/spherical/equirectangular/rectilinear, exposure/WB compensation, seam optimization, multiband blending, parallax correction, ghost reduction, auto-cropping, transparent boundary; horizontal/vertical/multi-row/360/HDR/mixed-exposure/handheld; manual correction | Partial | Planar graph, global rotational bundle adjustment, cylindrical/partial spherical output, optional horizon correction, graph-cut seam masks, masked float Laplacian multiband blending, 360 horizontal rings with wraparound halos. Missing: equirectangular projection, full bundle adjustment (feature-level refinement only, no focal/distortion/translation/depth), automatic focal calibration (experimental only), full 360 pole-to-pole, multi-row validation, HDR panorama, mixed-exposure groups, manual placement/control-point/seam/projection/crop correction. |

---

## 13. Per-angle and per-image processing

| Spec item | Status | Detail |
|---|---|---|
| §13 — per-angle/per-image alignment, merge, exposure correction, reference selection, exclusion, replacement, manual weights, crop, NR, deghost, local masks, individual angle reprocessing; global defaults with overrides | Partial | Flutter UI has per-angle merge settings (HDR vs composite, deghost method, local alignment strength, motion tolerance, feathering, output EV). Per-angle/per-image exposure correction, local masks, image replacement, manual weights not fully implemented. Global defaults with overrides partially present. |

---

## 14. Processing workflow

| Spec item | Status | Detail |
|---|---|---|
| §14 — 13 stages (import/capture, metadata analysis, grouping, RAW prep, alignment, merging, NR, panorama registration, seam optimization, stitch/blend, color dev, tone map, export); execute/rerun/skip/cancel/resume; dependency tracking/invalidation; intermediate caching | Partial | Five real native checkpoints exposed in Merge/Stitch: run, confirmed rerun, cancel, resume; reuse verified registration/calibration with geometry-aware cache keys. Import/grouping and export are separate application actions. The remaining spec stages are grouped atomically; they cannot be independently run, skipped or cached yet. |

---

## 15. Image development and editing

| Spec item | Status | Detail |
|---|---|---|
| §15 — exposure/contrast/highlights/shadows/whites/blacks/WB/temp/tint/saturation/vibrance/RGB curves/levels/color wheels/HSL/local contrast/clarity/texture/dehaze/sharpening/luma/chroma NR/lens correction/crop/rotate/perspective/vignette/local/gradient/brush masks; presets, copy, undo/redo, version history | Partial | Shared 34-field format; native exposure/color, curves, HSL, levels, bounded local contrast/detail, luminance/chroma NR, manual radial lens distortion/vignette, per-frame crop mask, rotate. Originals unchanged. Presets, copy/paste, undo/redo, saved adjustment history. Preview approximate; color wheels, perspective, local/gradient/brush masks pending. |

---

## 16. Tone mapping and color management

| Spec item | Status | Detail |
|---|---|---|
| §16 — Reinhard/Drago/Durand/filmic/ACES/local tone mapping; sRGB/P3/Adobe RGB/Rec.709/Rec.2020/ACEScg/ICC/HLG/PQ/LUT import; working vs output vs preview color spaces; preview doesn't modify HDR source | Partial | Six display operators (Durand-style/local approximate); fixed linear Rec.709 working space, selectable six output primaries, EXR chromaticities, 16-bit TIFF with generated or imported RGB matrix/TRC ICC, experimental Rec.2020 HLG/PQ, encoded-domain 3D .cube LUT. HDR source unchanged. Input ICC/CLUT profiles and hardware HDR output verification remain pending. |

---

## 17. Professional image viewer

| Spec item | Status | Detail |
|---|---|---|
| §17 — pinch/pan/fit/actual-pixel/exposure preview/HDR-aware/histogram/focus inspection/pixel inspection/metadata/channel viewing/clipping/before-after/side-by-side/split-view/synchronized zoom-pan | Partial | Native full-resolution sRGB SDR proof, pinch/pan, fit/1:1, exposure, histogram, source-linear pixel sampling, project and supported EXIF/LibRaw metadata, channels, clipping, edge-based focus peaking, linked side-by-side/split and intermediate-angle comparison. Pending hardware HDR/wide-gamut surface, complete EXIF tags, tiled display decode and device validation. |

---

## 18. File management

| Spec item | Status | Detail |
|---|---|---|
| §18 — folder nav, rename, copy, move, duplicate, delete, recycle bin, multi-selection, batch, search, filter, sort, drag-and-drop, conflict resolution, checksum, duplicate detection, storage analysis; internal/external/SD/USB/providers/photo library | **Missing** | No file manager implemented. Flutter uses file_picker for import/export only. |

---

## 19. Media library

| Spec item | Status | Detail |
|---|---|---|
| §19 — grid/list/thumbnail/filmstrip, albums, collections, smart collections, favorites, ratings, tags, color labels, search, metadata filters, RAW/HDR previews, video playback, thumbnail caching, virtualized lists, incremental indexing, SQLite | **Missing** | No media library or SQLite catalog implemented. |

---

## 20. Metadata management

| Spec item | Status | Detail |
|---|---|---|
| §20 — EXIF/XMP/IPTC/GPS/camera-lens/exposure/timestamps/orientation/bracket/codec/color profile/bit depth/processing history; XMP sidecars; batch ops; no destructive RAW modification | Partial | `photo.h`: EXIF shutter/aperture/ISO/make/model/lens/focal/WB/color/orientation parsing (JPEG APP1 / PNG eXIf), no external process, missing tags not inferred. XMP/IPTC/GPS/sidecars/batch ops missing. Originals preserved (read-only). |

---

## 21. Project management

| Spec item | Status | Detail |
|---|---|---|
| §21 — sources, imports, sequences, bracket groups, angle groups, params, intermediates, outputs, notes, version history, processing history, dependencies, export configs; managed/referenced; duplication/archiving/restoration/relocation/relinking; never overwrite originals | Partial | Flutter `StudioWorkspace`: project.txt + workspace.json, imported copies, angle groups, processing params, intermediates, outputs, version history partial. Managed files only (copies into app-owned workspace); referenced files not supported. Duplication/archiving/restoration/relocation/relinking missing. Originals never overwritten honored. |

---

## 22. Import and export

| Spec item | Status | Detail |
|---|---|---|
| §22 — files/folders, camera roll, native pickers, share sheets, external storage, batch import, project archives, batch export, export presets, custom naming, configurable destinations, metadata preserve/remove, resize/compression; separate exports for scene-linear HDR/tone-mapped SDR/HDR display-referred/original RAW/high-bit/web-ready/archival; no silent downgrade | Partial | Import via file_picker (jpg/jpeg/png + RAW extensions), camera/saved captures. Export: OpenEXR 32-bit float linear, 16-bit TIFF display, preview PNG, master HDR/PNG/stack; crop = largest covered rectangle; destination-must-not-exist guard. Missing: camera roll, share sheets, external storage, project archives, batch export, custom naming, separate export presets for all spec targets, metadata preserve/remove presets. No silent downgrade honored. |

---

## 23. Backup and recovery

| Spec item | Status | Detail |
|---|---|---|
| §23 — auto-save, crash recovery, interrupted-job recovery, incremental backups, project archives, backup verification, external backups, optional cloud sync, conflict management | Partial | Auto-save (workspace persistence), crash recovery partial (reopen/resume), interrupted-job recovery partial (checkpoint resume). Incremental backups, archives, verification, external backups, cloud sync missing. Cloud optional rule not yet applicable. |

---

## 24. Performance and resource management

| Spec item | Status | Detail |
|---|---|---|
| §24 — GPU acceleration, tiled processing, memory-mapped files, streaming, multiresolution pyramids, bounded worker pools, background processing, async, intermediate caching, configurable memory budgets, storage-backed processing, cancellation, thermal monitoring; no unnecessary full-res in memory; no silent resolution reduction | Partial | Strip/tile processing (128-row strips), disk-backed full-res arrays on disk, adaptive strip buffers, cgroup/memory-aware targets, worker thread bounds, cancellation. Missing: GPU acceleration, memory-mapped files, multiresolution pyramids, configurable memory budgets exposed to user, thermal monitoring, storage-backed processing beyond scratch. No silent downscaling honored (explicit compromise dialog per UX). |

---

## 25. Background task management

| Spec item | Status | Detail |
|---|---|---|
| §25 — centralized queue, stage/per-image/overall progress, elapsed/ETA, CPU/GPU/memory/temp storage, logs, warnings/errors; cancellation/retry/prioritization/resumable | Partial | `task()` wrapper with progress sampling, RSS logging, haptics, status. No centralized queue UI, no per-image expandable progress, no ETA, no CPU/GPU/temp storage, no prioritization. Retry/resumable partial (stage resume). |

---

## 26. User interface and experience

| Spec item | Status | Detail |
|---|---|---|
| §26 — 8 destinations (Camera, Library, Files, Projects, Processing, Editor, Task Queue, Settings), adaptive layouts, Basic/Advanced modes, contextual explanations/tooltips/defaults, no clutter, every control real function | Partial | Flutter 5-window workspace (Projects, Import, Merge, Stitch, Export) — not the spec's 8 destinations. Adaptive breakpoints (compact/medium/expanded) in `studioBreakpointForWidth`. Bottom nav on mobile, segmented buttons on desktop/tablet. Basic/Advanced modes not implemented (UI is effectively advanced-only). Tooltips/defaults partial. |

---

## 27. Platform integration

| Spec item | Status | Detail |
|---|---|---|
| §27 — Android Camera2/CameraX/MediaCodec/MediaMuxer/MediaStore/SAF/Vulkan; iOS AVFoundation/VideoToolbox/Core Media/Core Image/Metal/PhotoKit/Files; platform channels/FFI/plugins | Partial | Camera2 (Android) and AVFoundation (iOS) for still capture. MediaCodec/MediaRecorder for video on Android; AVFoundation MovieFileOutput on iOS. MediaStore/SAF/PhotoKit/Files integration partial. FFI used for engine; platform channels not evident. Vulkan/Metal/Core Image not used. |

---

## 28. Testing and QA

| Spec item | Status | Detail |
|---|---|---|
| §28 — tests for capability detection, param validation, RAW decode, exposure normalization, alignment, HDR, merging, panorama, metadata, color conversion, file ops, project persistence, crash recovery, memory, UI; regression dataset (tripod, handheld, moving, low-light, high-contrast, unequal EV, partial overlap, perspective, multiple RAW, large panoramas); objective metrics + visual inspection; compilation ≠ correctness | Partial | Dart unit/widget tests (`app/test/`): capture plan, diagnostic log, lens profile, merge settings, raw formats, studio processing, theme, widget, video plan. C++ smoke + parity tests (`core/tests/`): core, stack, rotation, handheld motion, parity.py, photo_parity.py, panorama_parity.py, rotation_solve.py, raw_project.py, raw_camera.py. Regression dataset and objective metrics not established. Device validation pending. |

---

## 29. Development workflow

| Spec item | Status | Detail |
|---|---|---|
| §29 — audit, feature inventory, roadmap, maintain README/AGENTS/SPEC/ARCHITECTURE/ROADMAP/PROGRESS/DECISIONS/TESTING, incremental implementation, official docs/stable dependencies, verified vs device-tested distinction | Partial | Audit + this inventory done. README/AGENTS/SPEC exist. ARCHITECTURE/ROADMAP(top-level)/PROGRESS/DECISIONS/TESTING missing. docs/roadmap.md exists (P0-P8) but is not the spec-required top-level ROADMAP.md. |

---

## 30. Calibration and astro stacking

| Spec item | Status | Detail |
|---|---|---|
| §30 — calibration frame library, astro stacking, ColorChecker profiling | **Missing** | None implemented. |

---

## 31. Capture automation

| Spec item | Status | Detail |
|---|---|---|
| §31 — intervalometer w/ ramping, gyro-guided panorama, remote triggers, tethering, live merge preview, multi-camera capture | Partial | Gyro capture implemented on both platforms (sidecar schema v2 windows) and consumed by the core (rolling-shutter unwarp + rotation prior with image verification and divergent reporting). Gyro-guided panorama UI, intervalometer ramping, remote triggers/tethering, and multi-camera capture remain missing. |

---

## 32. Analysis and culling

| Spec item | Status | Detail |
|---|---|---|
| §32 — automatic grouping, frame quality scoring, stack quality report | Partial | `analyze.py` grouping (EXIF, exposure variation, similarity, duplicates). Flutter Organize modal. Quality scoring partial (sharpness/exposure scoring in docs). Stack quality report partial. Not wired end-to-end in Flutter. |

---

## 33. Editing additions

| Spec item | Status | Detail |
|---|---|---|
| §33 — lens profiles, automatic upright, segmentation masks, healing/clone, film emulation, virtual copies/snapshots, optional ML modules | Partial | Lens profiles, presets, local mask layers (radial/linear/luminance/color-range/brush/HSL qualifier with combine operations), film grain/halation, and per-photo virtual copies (named DevelopmentSettings snapshots in Develop) implemented. Manual perspective keystone (vertical/horizontal, input geometry) and clone-spot healing (single-photo editor) implemented; automatic upright detection, semantic segmentation masks, and ML modules remain missing. |

---

## 34. Output and delivery additions

| Spec item | Status | Detail |
|---|---|---|
| §34 — gain-map HDR (Ultra HDR/ISO 21496-1), merged linear DNG, multi-layer OpenEXR, GPano + 360 viewer + tiled deep-zoom, C2PA, metadata scrub | Partial | Native DNG writer (wire format, exclusive-create) and EXR float/half with `whiteLuminance` implemented; Ultra HDR gain-map computation, `hdrgm` XMP, MPF assembly, and project export format 3 implemented (reader/device compatibility unverified). HEIF pairing and AVIF app-build vendoring (optional libavif module exists, default off), multi-layer EXR, 360 viewer, and C2PA remain missing; GPano XMP stamping and JPEG metadata scrub helpers are implemented. |

---

## 35. Pipeline and infrastructure

| Spec item | Status | Detail |
|---|---|---|
| §35 — versioned JSON recipes, headless CLI harness, companion offload, plugin API, system integration (intents/share/widgets), device capability report, WebDAV/SMB export | **Missing** | None implemented. |

---

## 36-37. Acceptance gate and non-negotiable requirements

| Requirement | Status |
|---|---|
| Each feature has automated test or documented device test | Partial |
| [D] features unverified until hardware validated | Applies going forward |
| No feature complete on compilation alone | Honored in docs |
| Preserve originals / no silent quality downgrade / no simulated hardware / non-destructive / reproducible / clear diagnostics / offline core | Honored in existing implementation |

---

## Summary of major gaps

1. **Required documentation missing:** `ARCHITECTURE.md`, `ROADMAP.md` (top-level), `PROGRESS.md`, `DECISIONS.md`, `TESTING.md`.
2. **Monitoring overlays (§6):** none implemented — a large, spec-mandated camera feature.
3. **File manager (§18) and media library (§19):** none implemented — core DAM features absent.
4. **Camera/video controls (§2, §5):** aperture, metering, locks, zoom, lens selection, stabilization, CBR/VBR, HLG/PQ/Log, full audio controls missing.
5. **Color management & tone mapping (§16):** output profiles, LUTs and six display operators implemented; input/CLUT ICC and hardware HDR display pending.
6. **Editing toolset (§15, §33):** only 6 basic sliders; curves, HSL, masks, healing, presets, undo/redo missing.
7. **Panorama (§12):** planar/partial spherical/cylindrical only; no equirectangular, full bundle adjustment, HDR panorama, manual correction.
8. **Pipeline/infrastructure (§34, §35):** recipes, headless CLI, plugin API, gain-map HDR, linear DNG, multi-layer EXR, GPano, C2PA all missing.
9. **Calibration/astro (§30) and capture automation (§31):** entirely missing.
10. **Bindings & ABI:** ffigen-generated bindings with startup ABI-version negotiation (see §1.3); hand-written `lookupFunction` fallbacks remain for newly added symbols until bindings are regenerated.
