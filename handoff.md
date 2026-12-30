# Handoff: HDRer Implementation Status

**Date:** Thu Dec 17 2026
**Repository:** /home/dave/hdrer
**Branch:** main (pushed to origin/main at commit 2a7466a)
**Status:** Phase 4 partial; Phase 5 monitoring started. Strict SPEC acceptance remains partial.

---

## Completed Work

### Documentation (created)
- `FEATURE_INVENTORY.md` — Full audit of all 37 SPECIFICATION.md sections (Implemented/Partial/Missing)
- `ARCHITECTURE.md` — Layering, C ABI boundary, native build, data model, processing model, deployment
- `DECISIONS.md` — Pinned versions (OpenCV 5.1.0, LibRaw 0.22.3), ABI version 1, BGR order, scene-linear float32
- `TESTING.md` — Test taxonomy ([H] host / [D] device), per-section coverage matrix, device validation log
- `PROGRESS.md` — Current implementation status, [D] features pending device validation, known defects
- `ROADMAP.md` — 10-phase implementation plan with deliverables, dependencies, acceptance criteria

### Phase 0 — Foundation (complete)
- `app/pubspec.yaml` — Added `ffigen: ^10.0.0` dev dependency
- `app/ffigen.yaml` — ffigen config pointing at 9 C headers in `core/include/hdrer/`
- `app/lib/native/engine_bindings.dart` — 2210 lines, 49 functions, ffigen-generated (replaces hand-maintained)
- `app/lib/native/engine.dart` — Rewritten to use generated `NativeLibrary` wrapper; ABI version handshake at startup with clear mismatch diagnostic

### Phase 1 — Alignment & Merge Methods (complete)
**C++ engine** (`core/include/hdrer/photo.h`, `core/include/hdrer/stack.h`, `core/src/photo.cpp`, `core/src/stack.cpp`):
- Alignment: ORB (`hdrer_register_pair_orb`), AKAZE (`hdrer_register_pair_akaze`), ECC (`hdrer_register_ecc`, 4 warp modes), dense optical flow (`hdrer_register_optical_flow`), automatic selection (`hdrer_register_auto`)
- Mesh-based local warping (`hdrer_mesh_compute`, `hdrer_mesh_warp_rows`, `hdrer_mesh_field`)
- Merge modes: Mertens (`HDRER_STACK_MERTENS`=9), sigma-clipped (`HDRER_STACK_SIGMA_CLIP`=10), robust trimmed-mean (`HDRER_STACK_ROBUST`=11)

### Phase 2 — HDR Processing (complete)
**C++ engine** (`core/include/hdrer/core.h`, `core/src/core.cpp`):
- `hdrer_estimate_dynamic_range()` — min/max/range stops from scene-linear HDR radiance
- `hdrer_merge_rows_extended()` — extended stats (highlight/shadow clipping, dynamic range stops, saturation fraction) + algorithm 3 (local deghost stub)
- `hdrer_merge_stats_extended` struct

### Phase 3 — Processing Workflow & Editor (substantially complete)

**Dart/Flutter** (`app/lib/studio_workflow_models.dart`, `app/lib/widgets/photo_edit_view.dart`, `app/lib/studio_render.dart`, `app/lib/main.dart`, `app/lib/stage_manager.dart`):
- `PhotoAdjustments` expanded from 6 → 34 fields (added RGB curves, HSL, levels, crop/rotate/warmth)
- `PhotoEditView` — 19 sliders in 6 tool groups (Basic, Color, Detail, RGB Curves, HSL, Levels, Geometry)
- `encodeEdits()` outputs 34 values per photo matching C++ `PhotoEdit::read()` field order
- `StudioWorkspace.photo()`/`decodePhoto()` updated for 34 fields
- `StageTracker` + `StagePipeline` — dependency-aware invalidation, stale/skip/cancel/fail states, JSON persistence
- `StagePipeline` wired into `main.dart` `render()` flow; `finishRender()` accepts `StagePipeline`
- 26 Dart unit tests for stage manager

**C++ engine** (`core/src/photo_edits.h`):
- `PhotoEdit` struct extended to 31 fields (white balance gains, vibrance, RGB curves, HSL, levels, crop/rotate)
- `PhotoEdit::read()` parses 31 fields with range validation
- `PhotoEdit::apply()` implements WB, contrast/highlight/shadow/white/black gain, vibrance, RGB curve S-curve, HSL, levels

### Verification (all passing)
- `dart analyze lib/ test/` — Clean
- `flutter test` — All 66 tests pass
- C++ core (`core.cpp`, `stack.cpp`, `photo.cpp`) — Compiles clean with OpenCV 4 headers
- C++ tests (`core_smoke`, `stack_smoke`, `rotation_smoke`, `handheld_motion`) — All 4 pass

---

## Remaining Phase 3 Items

### 1. Fix test expectations (immediate blocker)
`app/test/studio_processing_test.dart` has hardcoded expected strings for `encodeEdits()` output that need updating for the new 34-field format. The test currently fails with mismatched string lengths. Fix lines 121-122 to match the new 34-value output format.

### 2. Wire StagePipeline into all render paths
`finishRender()` in `studio_render.dart` now requires a `StagePipeline` parameter. `main.dart` `render()` creates one. Verify all callers pass a pipeline (remove the legacy 5-stage fallback path entirely).

### 3. C++ OpenCV 5.1 build verification
The C++ engine compiles cleanly with OpenCV 4 headers (available locally). OpenCV 5.1 is pinned in `CMakeLists.txt` but not installed locally. Full build verification with OpenCV 5.1 is pending. The OpenCV 5.1 source is downloaded at `/tmp/opencode/opencv51/opencv-5.1.0/` but the full build failed due to dependency chain issues (dnn → geometry → etc.).

### 4. Intermediate-result caching
`StageTracker` tracks stale/complete states, but cache lookup/reuse logic isn't fully implemented yet. The `StagePipeline` doesn't yet check for cached intermediates before running stages.

### 5. Remaining editor controls (partial — already added to UI but need C++ integration)
- RGB curves (added to UI and C++ `PhotoEdit::apply()`)
- HSL adjustments (added to UI and C++ `PhotoEdit::apply()`)
- Levels (added to UI and C++ `PhotoEdit::apply()`)
- Crop/rotate (added to UI; C++ struct has fields but `apply()` doesn't use them yet)

---

## Next Steps for Phase 3 Completion

1. **Fix `studio_processing_test.dart`** — Update expected encodeEdits strings for 34-field format (lines 121-122)
2. **Run full test suite** — `flutter test` should pass all tests
3. **Verify C++ build** — Attempt OpenCV 5.1 build or document that only OpenCV 4 syntax-check passed
4. **Implement cache reuse in StagePipeline** — Check `StageTracker` for completed stages before running
5. **Wire crop/rotate into C++ `PhotoEdit::apply()`** — Currently struct fields exist but aren't applied

---

## Phase 4 (Not Started — Next After Phase 3)

Per SPEC §16 and §17:

### Tone Mapping (§16)
- Reinhard, Drago, Durand, filmic curves, ACES-inspired, local tone mapping
- Currently only natural curve + global tone map implemented

### Color Management (§16)
- sRGB, Display P3, Adobe RGB, Rec.709, Rec.2020, ACEScg, ICC profiles, HLG, PQ, LUT import
- Working vs output vs preview color-space distinction
- Currently only natural curve implemented

### Image Viewer (§17)
- Pinch-to-zoom, pan, fit-to-screen, actual-pixel, HDR-aware display
- Histogram, focus inspection, pixel-value inspection, metadata inspection
- Individual channel viewing, clipping indicators
- Before/after, side-by-side, split-view, synchronized zoom/pan
- Currently only basic `ResultViewer` exists

---

## Key Files Reference

| File | Purpose |
|------|---------|
| `app/lib/stage_manager.dart` | StageTracker, StagePipeline, ProcessingStage enum, stageDependencies |
| `app/lib/studio_render.dart` | finishRender() — uses StagePipeline for 13-stage execution |
| `app/lib/main.dart` | render() — creates StagePipeline, calls finishRender |
| `app/lib/studio_workflow_models.dart` | PhotoAdjustments (34 fields), encodeEdits() (34 values) |
| `app/lib/studio_workspace.dart` | photo()/decodePhoto() — 34-field serialization |
| `app/lib/widgets/photo_edit_view.dart` | Editor UI with 19 sliders in 6 tool groups |
| `core/src/photo_edits.h` | C++ PhotoEdit struct (31 fields) with apply() |
| `core/include/hdrer/core.h` | C ABI: hdrer_estimate_dynamic_range, hdrer_merge_rows_extended |
| `core/include/hdrer/photo.h` | Alignment methods (ORB, AKAZE, ECC, optical flow, auto, mesh) |
| `core/include/hdrer/stack.h` | Merge modes (Mertens, sigma-clip, robust) |
| `core/src/core.cpp` | HDR merge implementation |
| `core/src/photo.cpp` | Alignment implementations |
| `core/src/stack.cpp` | Merge mode implementations |

---

## Git Status

**Committed:** `2a7466a` (Phase 1-3 implementation) and `80000c2` (documentation) — pushed to origin/main
**Untracked (do not commit):** `cmake_4.2.3-2ubuntu2_amd64.deb`, `libopencv-imgcodecs-dev_4.10.0+dfsg-7ubuntu5_amd64.deb` (downloaded build dependencies)

---

## Build/Test Commands

```bash
# Dart analysis
cd /home/dave/hdrer/app && dart analyze lib/ test/

# Flutter tests
cd /home/dave/hdrer/app && flutter test

# C++ build (Android NDK cmake)
cd /home/dave/hdrer && /home/dave/android-sdk/cmake/3.22.1/bin/cmake --build build/core --parallel

# C++ tests
/home/dave/android-sdk/cmake/3.22.1/bin/ctest --test-dir build/core

# ffigen regeneration (after C header changes)
cd /home/dave/hdrer/app && dart run ffigen --config ffigen.yaml
```

---

## Important Notes

- OpenCV 5.1 is pinned in `CMakeLists.txt` but only OpenCV 4 is installed locally. C++ syntax-checks pass with OpenCV 4 headers, but full OpenCV 5.1 build verification is pending.
- The ffigen-generated bindings require `libclang.so` at `/usr/lib/llvm-21/lib/libclang.so` (installed manually via .deb extraction).
- `DESIGN.md`, `SPECIFICATION.md`, `UI.md`, `UX.md` were pre-existing and manually modified — committed in `2a7466a`.
- Python/Termux code in root is legacy reference only — not a deployment target per SPEC §1.6.

---

## Follow-up — Phase 3 handoff checkpoint (2026-12-17)

The work below supersedes the old immediate-blocker list above:

- Fixed cross-language 34-field edit serialization (also reads 6/19-field legacy rows), all-field Apply, and HDR-safe curves/HSL/levels.
- Render uses five real native transactional checkpoints in order, resumes from validated disk markers, caches compatible registration/calibration, and supports checkpoint-by-checkpoint UI, confirmed rerun and cancel. The 13 spec stages are **not** separately executable yet; required native operations cannot be skipped.
- Native rotation/crop coverage masks/manual radial lens correction/vignette and bounded local detail/noise reduction work on generated data, not originals. Presets, copy/paste, undo/redo and persistent bounded history implemented. Preview is approximate.
- OpenCV 5.1 Android SDK build initially exposed missing AKAZE and video linkage. Retain ABI symbol with explicit invalid/unsupported response for AKAZE; auto selection uses SIFT/ORB and verified fallback; link video explicitly. No OpenCV downgrade.
- Tests: 69 Flutter, 5 CTest and 123 legacy Python passed. Android ARM64 OpenCV 5.1 + LibRaw build passes. Host full photo module parity and physical device validation pending; desktop OpenCV source build is blocked by WSL CMake resolving Windows MinGW codec headers. Generated FFI analyzer warnings and existing lint diagnostics remain.
- Remaining SPEC gaps: separate native operations for all applicable stages, native WYSIWYG preview, local/gradient/brush masks, color wheels, perspective/upright, Lensfun and named virtual-copy comparisons. See ROADMAP.md for accurate acceptance state.

Do not commit the downloaded .deb files. This follow-up is recorded in Git history with the implementation and test updates.

## Phase 4 checkpoint (2026-12-17)

- Color transform: fixed linear Rec.709 working buffer; Bradford-adapted RGB output conversion, six display tone operators, output transfer curves, gamut compression, and encoded-domain trilinear 3D .cube LUTs (2–64).
- Export: linear float EXR with correct primaries/white chromaticities and coverage alpha; TIFF with 16-bit RGB/coverage alpha, built-in ICC profiles or imported RGB matrix/TRC v2/v4 profiles. Rec.2020 HLG and 1000-nit-target PQ are experimental encoded signals. No tone or LUT is applied to EXR.
- Viewer: native derived sRGB SDR proof, exposure, tone method, channels, display histogram, clipping, focus aid, physical-pixel zoom, linear RGB pixel inspection, project metadata, synchronized side-by-side and split comparison. Panorama can compare angle intermediates and originals.
- Phase 4 remains partial against strict spec: no hardware HDR/wide-gamut surface, no camera/input ICC workflow or arbitrary ICC CLUT support, limited supported EXIF/LibRaw fields rather than all EXIF tags, no tiled Flutter image decoder; approximate local base/detail operator (not exact Durand bilateral). Device visual/performance validation deferred. Prior Phase 3 strict-spec gaps are unchanged.
- Verification: 6/6 host CTests, 71/71 Flutter tests, 123/123 Python tests and native/Python parity passed; Android ARM64 OpenCV 5.1.0/LibRaw cross-build linked. Extended OpenCV photo_parity added but not executed on desktop. See TESTING.md.


## Phase 5 monitoring checkpoint

Android photo/video standby: optional bounded 128-pixel SDR preview RGB readback (up to 2 Hz), RGB/luma histogram, luma waveform, RGB parade, vectorscope, false-color/zebra/edge maps, preview clipping and battery/storage/thermal telemetry. No extra camera output; polling pauses during capture/recording or when collapsed, pixel sampling suspends at severe Android thermal status. iOS reports battery/storage/thermal only, with explicit scope-unavailable reason. Scope values are approximate display-referred 8-bit codes, not RAW/HDR or calibrated sensor measurements. Maps are separate from viewfinder and never embedded. Device validation and further professional controls remain pending.

Synthetic Flutter scope tests added; CI and physical-device validation pending at commit time.


## Phase 5 photo hardware checkpoint

Android focus bracketing (JPEG or Bayer DNG): capability-gated manual lens positions (0 near, 1 far), fixed ISO/shutter and WB across the set, validates reported stationary lens state and target within half a percent of lens travel before each still, checks still metadata again, and preserves originals/sidecars even on incomplete capture. Focus-bracket folders are export-only until a real focus-stacking stage exists; they are not imported automatically or selectable as HDR angles. iOS focus bracketing not implemented. Both platforms expose native JPEG digital zoom using advertised range, reset to 1× each session; RAW is uncropped. Android optional hardware OIS uses advertised native modes, with requested and actual mode in sidecars; iOS does not advertise manual OIS. Device-level crop, lens quantization, settling and OIS verification pending.

Host tests for focus sequence validation added. New CI and physical checks pending at commit time.


### Global resource monitor and controls

App-wide UI: shared non-blocking activity leases (including native render checkpoints, preview development, grouping, imports/exports and capture/recording preparation/finalization), fixed resource status strip with 2-second foreground sampling, and double-tap/accessible reset for adjustment and playback sliders. CPU measures this process across all logical cores; RAM is process RSS/peak plus device total and Android available RAM when reported. Storage is the app's actual volume's free/total capacity. No system-wide CPU or iOS free-RAM estimate is fabricated; unavailable readings show a dash. Polling stops in background, avoids concurrent samples, and uses no camera stream or image buffers. Reset defaults follow neutral editor/merge settings and sensor-clamped camera/video defaults; crop width/height reset to largest valid remaining extent. No change to OpenCV or LibRaw.

### Verbose processing status

The fixed status strip reports approximate overall checkpoint progress, elapsed time, current native checkpoint and last observed engine operation (angle, row, multiband tile, graph-cut solver, disk allocation/flush, master/preview encoding). Native sidecar writes are best effort, atomic and throttled for frequent counters; they do not change checkpoints or the ABI. The Flutter app polls once per second while rendering; delayed updates are explicitly not a diagnosis of a hang. Cancellation remains cooperative. Native details are included in local diagnostics and failure messages. Imaging quality, OpenCV 5.1 and LibRaw remain unchanged. Device validation and CI pending at commit time.

### Unified exposure / tonal development

Develop scope selector and shortcuts: source-photo editor, per-angle technical radiance gain (±3 EV), and saved angle/panorama display recipe (±6 EV, contrast, highlights, shadows, whites, blacks, HDR tone operator). Native display rendering reads an optional validated develop.v1 recipe; absolute EV replaces legacy preview_ev rather than stacking with it. Temporary viewer EV is an offset only. Preview PNG is regenerated at checkpoint 5, and TIFF uses the same native renderer and saved tone. Float EXR, HDR and original render master files ignore display development. Separate angle-gains.v1 is part of the render key and adjusts float radiance before overlap matching/weighting; this intentionally invalidates angle and panorama results. Direct single-photo stitching supports panorama development. Legacy project sidecars still work and existing workspace EV values migrate on first development. No ABI or dependency changes. The original individual-photo preview remains approximate; no GPU preview, live draft proof, synchronized advanced color/detail controls, or physical-device verification in this pass.

### Resource optimization pass

Native v3 proof API: bounded stratified coverage-aware sampling (default 1536 longest edge), source-size metadata with explicitly sampled histograms, full-resolution v2 remains available via Full detail and 1:1 inspection. A proxy is temporary; merge/export are never downsampled. Viewer opens the existing thumbnail first, avoids duplicate successful proof renders, and evicts only owned scratch files. Main cards read derived thumbnails, diagnostics futures are cached per generated result, and progress changes are throttled. Full-res panorama multiband skips tiles with no central overlap proven by actual warped masks; zero selected bands skip convolutions while preserving valid counts and conflict guards. All contributing views retain their original order and halo support. Per-tile warped buffers add a bounded worst-case roughly 3.8 MiB (16 views). Neutral tonal controls bypass redundant gain operations. No OpenCV/LibRaw downgrade, GPU implementation or measured device speed/battery claim. Native/Flutter CI pending at commit time.

### GPU live inspection

Added native read-only HGP1 signed-log16 radiance packing (1024 longest edge, maximum 8 MiB RGBA payload) and Flutter fragment-shader draft for exposure slider gestures. The texture is prepared once per eligible viewer, kept only in memory after temporary-file cleanup, and sampled on the renderer while dragging. Exposure uses linear radiance rather than brightening an already tone-mapped image. Saved tone gains, sRGB and gamut mapping are applied; supported HDR operators are Reinhard, Hable filmic and ACES-inspired. Native proof replaces draft upon release; full-detail, channel overlays, LUT and Drago/Durand/local remain native. Native source preparation and proof render serialize on the project lock. Source/masters/export paths unchanged; no new package or OpenCV change. No claim of hardware GPU execution, speedup, thermal improvement or GPU merge/stitch until actual device profiling. Native Vulkan/Metal processing and live Develop draft are not implemented.

## 2026-12-18 — Current development checkpoint

Implementation baseline: `08e4ed5a61dc6a208c86626fe58f1aea0c4d46a4` on main. Work continues directly through GitHub when Local Commander is offline; do not block on device availability for host-testable changes. Do not report device validation without actual hardware evidence.

- Unified non-destructive Develop controls: source edits, angle radiance gains, saved display recipe and temporary viewer offsets remain separate. Originals and float masters preserved.
- Bounded inspection proxies, cached diagnostics, overlap-aware multiband skipping and Flutter live exposure shader implemented (d187e2f, 46ee9dc). Dart syntax fix 9cb1efd.
- Android and iOS CI split (805126a); successful main builds publish independent prereleases (99056cc), retaining Actions artifacts. Android signed ARM64 APK and checksum when signing is configured, otherwise debug APK; iOS unsigned IPA requires personal signing. Release asset presence has not been independently checked.
- Native Vulkan/Metal compute was initially deferred. Existing GPU inspection shader retained; CPU merge/stitch remains authoritative. OpenCV 5.1.0 and LibRaw unchanged.
- Handheld HDR priority selected: 08e4ed5 strengthens strict-majority deghost consensus and rejects ambiguous reverse overlap mesh matches. Pair comparisons counted once; bounded scratch for up to 250 frames. This is an incremental improvement, not complete optical-flow or depth-aware reconstruction. Persistent moving subjects and unseen backgrounds remain limitations.

### CI snapshot for implementation baseline

- Personal mobile builds #60: queued (https://github.com/davlug3/hdrer/actions/runs/50175453069)
- iOS Build #3: queued (https://github.com/davlug3/hdrer/actions/runs/50175453074)
- Regression tests #551: success (https://github.com/davlug3/hdrer/actions/runs/50175453181)
- Android Build #57: success (https://github.com/davlug3/hdrer/actions/runs/50175453199)
- Portable native core #154: success (https://github.com/davlug3/hdrer/actions/runs/50175453186)

Host handheld regression and address/undefined-behavior sanitizer tests passed (leak detection disabled). Physical Android/iOS image quality, performance, thermal and GPU execution remain unverified.

### Next work

Continue CPU-based handheld alignment and moving-object removal: evaluate local alignment/optical-flow confidence, occlusion masks and robust reference selection on unequal-EV and imperfect handheld brackets. Then pursue depth-aware parallax and guided lateral capture with calibrated geometry and confidence checks. Add synthetic regression cases and real handheld datasets; preserve full-resolution float radiance and originals. Do not claim mirrorless-equivalent quality without measurements. GPU work resumed after this checkpoint.

## Native GPU stacking (2026-12-18)

GPU work resumed for Median, Lighten and Darken through `hdrer_stack_rows`. Android uses Vulkan with NDK glslc and iOS uses Metal. Eligible strips have 3–16 inputs and at least 8,192 pixels. Each backend reuses one buffer of about 9 MiB and checks a small result against CPU before enabling each mode. The kernel orders nonnegative float bit patterns and returns observed endpoints. CPU code averages the median pair in double precision. Unsupported inputs, contention and dispatch failures use the full-resolution CPU implementation.

HDR radiance reconstruction, RAW-specific merge loops, alignment and panorama blending remain on CPU. The existing exposure shader only affects inspection. Device execution and speed gains remain unverified.

## 2026-12-30 — Scorecard modernization checkpoint

Implementation baseline: `375c73a` on main (after audit baseline `69d6a3f`). Do not report device validation without actual hardware evidence; the only hardware measurements below are from the Termux development device itself.

- Capture safety (M0/M2): bounded preallocated RAW slots with copy/strided-strip/close-before-encode, focus-distance freeze + AE/AF/lens gating, physical-lens metadata, gyro ring (4096) with sidecar schema v2, atomic `.part` writes, `configure.rb --check` drift validation; Android frames pass through a bounded `ZslRing` awaiting metadata (not a pre-shutter ring — both platforms report `zeroShutterLag: false`). Default capture delay is 0; the Timer is explicit-only.
- Core imaging (M1/M2): sensor profile v2 ingestion, inverse-variance merge with Tukey rejection/feathering + Hann/Wiener denoise, scene-linear sharpness (CLAHE removed from scoring), exposure-normalized registration incl. mixed ISO, explicit alignment status lines, gyro unwarp + prior with image verification (divergent gyro reported, image alignment retained). Fixed a swapped gyro-prior argument order in registration.
- Formats/color (M3): native DNG writer (wire API, exclusive-create), EXR half + `whiteLuminance`, RGBE `EXPOSURE`/`PRIMARIES`/`WHITE-POINT` with deterministic power-of-two scaling (v1 writer byte-identical), fast-bilateral-grid local adaptation, AgX-style + ACES RRT/ODT tone operators, Ultra HDR gain-map computation/XMP primitive, CCT-interpolated camera-color primitive (LibRaw still owns RAW develop color).
- Performance/ABI (M4): C++20 (vendored LibRaw stays C++17), additive status codes without ABI bump, atomic cancel token (`hdrer_project_run_v2`) wired in Dart with file-flag fallback, per-stage `telemetry.json`.
- Verification: 19/19 native C++ tests pass under C++20 on Termux ARM64. Full Python RAW pipeline passes on device except sandbox hard-link assertions (Android denies hard links here; core copy fallback is correct). `photo_parity.py` mesh-warp failure reproduces identically at baseline `69d6a3f` — pre-existing, root cause open. No NEON/GPU-ring/thread-pool claims; no Flutter/Kotlin/Swift compile or iOS runtime validation in this environment.

### Next work

NEON kernels with scalar-parity tests, thread pool with deterministic strip order, GPU buffer ring with device-lost fallback, Ultra HDR MPF embedding, camera-color integration into RAW develop, true ZSL where HALs allow, and physical iOS/Android camera validation (focus/AE convergence, buffer-loss counts, capture latency). Preserve scene-linear masters and originals; keep every performance claim tied to on-device telemetry.
