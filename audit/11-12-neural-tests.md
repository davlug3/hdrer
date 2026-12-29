# Stage-by-Stage Code Audit — Pillars 11, 12 (Neural Primitives, Degradation, Determinism & Test/Telemetry)

Direct audit of `core/include/hdrer/*.h`, `core/tests/*.{cpp,c}`, `core/CMakeLists.txt`, `CMakeLists.txt`, `app/pubspec.yaml`, `app/lib/native/*`, `app/lib/studio_*.dart`, `app/lib/diagnostic_log.dart`, `app/lib/widgets/diagnostics_screen.dart`, `app/test/*` (24 Dart tests), `app/platform/android/RenderForegroundService.kt`.

## 11. Hybrid On-Device Neural Primitives — **1.0 / 10**

| Requirement | Status | Refs | Finding |
|---|---|---|---|
| LiteRT / TFLite GPU Delegate (Android) | **MISSING** | `app/pubspec.yaml:1-22`, `app/android/app/build.gradle.kts:1-59`, `core/CMakeLists.txt:1-116` | No `litert-tflite`, `tflite_flutter`, `litertlm`, or native LiteRT C API dependency; no `.tflite`/`.litertlm` assets. |
| CoreML / BNNS (iOS) | **MISSING** | `HDRerCore.podspec:1-28`, `ios/project.yml`, `app/platform/ios/ProCamera.swift:1-5` | Podspec frameworks list has no `CoreML`, `BNNS`, or `Vision`; `s.source_files` has no `.mlmodel`/`.mlpackage` compilation. |
| Proxy-resolution (512×384) semantic segmentation (skin/sky/foliage) | **MISSING** | `core/src/analyze.cpp`, `core/src/photo.cpp`, `core/src/core.cpp` | Proxy registration/stitching runs at reduced resolution, but there is no semantic inference stage or mask plumbing to merge/tone-map stages. |
| Extreme low-light learned RAW-to-RAW / linear-RGB denoiser fallback | **MISSING** | `core/include/hdrer/sensor_profile.h`, `core/src/stack.cpp`, `core/src/core.cpp` | `sensor_profile.h` provides a **classical** calibrated `noise_variance()` model (shot gain + read variance), and `core/tests/sensor_profile_test.cpp:20-29` verifies it; no ISO-threshold trigger to a learned denoiser. |
| Privacy / offline posture | **PRESENT** | entire active tree | Zero network libraries, zero cloud endpoints in `app/`, `core/`, `mobile/`, `ios/`. Neural additions must preserve this. |

**Integration points for Phase 11 (concrete):** insert a `hdrer_semantic_proxy_v1(const float* bgr_proxy, uint32_t w, uint32_t h, uint8_t* labels)` C ABI hook called from stage 0 (`register`) at 512×384, feeding (a) skin ROI → reduced local-contrast/sharpening gain in `core/src/local_grade.h`, (b) sky ROI → chroma-noise suppression strength, (c) foliage ROI → relaxed ghost/tukey threshold in `core/src/core.cpp` merge; and a `hdrer_neutral_denoise_v1` fallback triggered when `ISO > calibrated_iso_max` from `sensor_profile.h`, executed on LiteRT GPU delegate (Android) / CoreML BNNS (iOS) over linear float32 tiles.

## 12. Graceful Degradation, Determinism & Native Test/Telemetry — **6.0 / 10**

### 12.1 Diagnostic error codes & structured fallbacks

**Status enum (`core/include/hdrer/core.h:16-19`)** — only 4 values:
`HDRER_OK = 0`, `HDRER_INVALID_ARGUMENT = 1`, `HDRER_OUT_OF_MEMORY = 2`, `HDRER_NUMERIC_ERROR = 3`.

**Thread-local diagnostics (non-structured strings):**
- `hdrer_project_create_error_v1()` — `core/include/hdrer/project.h:28`, read by `app/lib/native/engine.dart:400-405` and `ios/HDRer/Bridge.mm`.
- `hdrer_analysis_error_v1()` — `core/include/hdrer/analyze.h:20`, read by `app/lib/native/engine.dart:305-310`.

**UI-side mapping** — `app/lib/native/engine.dart:560-571` maps a failed stage index to a generic hint string + `(native status $code)`; `app/lib/widgets/friendly_error_view.dart`, `app/lib/widgets/diagnostics_screen.dart`, `app/lib/diagnostic_log.dart` present/t log those exceptions. Android `hdrer/diagnostics` channel (`app/platform/android/ProCamera.kt:67-83`) reads `getHistoricalProcessExitReasons` (reason, status, PSS, RSS, importance) for crash telemetry; `hdrer/resources` (`:84-104`) reports CPU ms, free/total storage, total/available RAM, native heap, lowMemory, GPU busy; iOS equivalents at `app/platform/ios/ProCamera.swift:13-29, 486-511`.

| Requirement | Status | Refs | Finding |
|---|---|---|---|
| Deterministic fallback when alignment coherence fails (>50% rejected tiles) | **PARTIAL** | `core/include/hdrer/core.h:29-34, 66-75`, `core/src/core.cpp`, `core/include/hdrer/project.h:10-11` | `hdrer_merge_stats` / `hdrer_merge_stats_extended` expose `no_coherent_pixels`, `motion_pixels`, `covered_pixels`; `hdrer_merge_rows_extended` algorithms 0–3 include reference fallback (`core/include/hdrer/core.h:77-80`, `core/src/stack.cpp:57-58, 67, 150, 168`). But **no explicit >50%-rejected-tile coherence gate** or structured error code back to Flutter; Flutter only sees stage failure 1–3 + `native status 1..3`. |
| Deterministic fallback when rotational panorama solving diverges | **PARTIAL** | `core/include/hdrer/project.h:31-37`, `core/src/rotation_solve.cpp`, `core/src/project.cpp` | `hdrer_project_create_rotational` explicitly documents *"No automatic fallback to planar"* (`:35-36`). Divergence returns `HDRER_NUMERIC_ERROR`/`HDRER_INVALID_ARGUMENT` with optional thread-local message — deterministic and honest, but no graceful planar/review fallback path. |
| RAM / thermal headroom adaptive degradation | **PARTIAL (telemetry only)** | `app/platform/android/ProCamera.kt:1179-1198`, `app/platform/ios/ProCamera.swift:497-505`, `app/lib/native/background_render.dart:49-55` | Thermal state suspends preview scopes (`ProCamera.kt:1195-1198`) and `RenderForegroundService` can request cancellation by writing the `.flutter-cancel` flag (`background_render.dart:49-53`). **No adaptive tile size, thread budget, or proxy resolution adjustment in `core/` based on RAM/thermal telemetry.** |
| Structured error codes to Flutter | **MISSING** | `core/include/hdrer/core.h:16-19`, `engine.dart:560-571` | No typed error enum for `ALIGNMENT_COHERENCE_FAILURE`, `ROTATION_SOLVE_DIVERGED`, `THERMAL_THROTTLED`, `MEMORY_PRESSURE`, `UNSUPPORTED_EXPOSURE_METADATA`; only 4 generic numeric statuses + free-form hint strings. |
| Determinism | **PRESENT (strong)** | `core/include/hdrer/photo.h:145-149`, `core/src/project.cpp:82-106, 129-136`, `app/lib/native/engine.dart:49-51` | `hdrer_calibrate_response` uses deterministic uniform-rank sampling (`:146-147`), `.lock` via `flock` (`project.cpp:129-136`), atomic `.flutter-status.tmp` → rename publish (`:91-104`), checkpointed 5-stage pipeline with stage invalidation (`project.h:68-78`), originals never overwritten (`project.h:11-12`). |
| ctest golden-image bit-exact / PSNR / SSIM regression | **MISSING** | `core/CMakeLists.txt:60-114`, `core/tests/*` | 11 C/C++ tests registered: `sensor_profile_test`, `display_smoke`, `photo_edits_smoke`, `grade_noise_test`, `core_smoke`, `handheld_motion`, `stack_smoke`, `rotation_smoke`, `photo_mesh_test`, `rank_test`. All are synthetic smoke/parity/unit assertions (`rank_test.cpp:125,155` does exact CPU-vs-GPU bit equality; `handheld_motion.cpp:28` strip parity; `grade_noise_test.cpp:17,47` Gaussian noise injection + tolerance). **Zero golden-image PSNR/SSIM tests**, no real-RAW fixture corpus in ctest. |
| Synthetic RAW noise / motion injection tests | **PARTIAL** | `core/tests/grade_noise_test.cpp:7-51`, `core/tests/handheld_motion.cpp:9-88`, `core/tests/sensor_profile_test.cpp:6-36` | Gaussian display-referred noise injection (`grade_noise_test.cpp:17`), handheld transition/strip parity (`handheld_motion.cpp`), shot/read noise variance unit test (`sensor_profile_test.cpp:20-29`). No synthetic **Bayer RAW** noise/motion/rolling-shutter/partial-coverage injection harness. |
| Nanosecond stage profiling (`std::chrono::steady_clock`) | **MISSING (as profiling)** | `core/src/project.cpp:76-89`, `core/tests/display_smoke.cpp:13,82` | `steady_clock` is used for status session IDs and 1 s throttling, and `Stopwatch` in `engine.dart:533` for callback throttling — **no per-stage/per-kernel `steady_clock` timing telemetry** emitted to Flutter or ctest. |
| Peak RSS memory telemetry | **PARTIAL (platform-only)** | `app/platform/android/ProCamera.kt:78-79, 99`, `app/platform/ios/ProCamera.swift:16-22` | Android reports historical exit `pss`/`rss` and `Debug.getNativeHeapAllocatedSize()`; iOS reports `rusage` CPU time and `physicalMemory` total. **No live peak-RSS / cgroup memory.max / Jetsam-footprint sampling around native render stages.** |

### 12.2 Test rigor on Flutter side
`app/test/` contains 24 `flutter_test` files (e.g. `ffi_bindings_test.dart`, `stage_manager_test.dart`, `grade_test.dart`, `studio_processing_test.dart`, `background_render_test.dart`) covering Dart-side logic and binding symbols; these do not exercise native C++ rendering or camera hardware. `core/tests/*.py` and `tests/*.py` are **retired Python parity/test harnesses** and provide no coverage of the active C++ core beyond what is reimplemented in ctest.

### 12.3 Concrete P12 upgrades
1. Extend `hdrer_status` (ABI v2) with typed codes: `HDRER_ALIGNMENT_COHERENCE_FAILURE = 4`, `HDRER_ROTATION_DIVERGED = 5`, `HDRER_THERMAL_LIMIT = 6`, `HDRER_MEMORY_LIMIT = 7`, plus a `hdrer_result_detail_v2()` structured JSON/text diagnostic.
2. Add `struct hdrer_stage_timing { char name[48]; uint64_t min_ns, mean_ns, max_ns; uint64_t peak_rss_kb; }` written to `<root>/telemetry.json` by `StatusReporter` using `std::chrono::steady_clock::now()` and `/proc/self/status` (`VmHWM`) / `task_info` (`resident_size`).
3. Add ctest golden-image regression: synthetic Bayer RAW generator (shot/read noise Poisson-Gaussian, per-frame affine + rolling-shutter skew, partial coverage) → fixed seed → compare merged float32 linear master against golden EXR with PSNR ≥ 42 dB and SSIM ≥ 0.995 plus exact coverage-mask equality.
